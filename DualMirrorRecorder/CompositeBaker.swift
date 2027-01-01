import Foundation
@preconcurrency import AVFoundation
import CoreImage
import UIKit
import Photos

/// 单次编码合成器：把「后置主画面 + 前置人像」两路视频，连同美颜 / 滤镜、
/// 字幕烧录、水印，一并烘进一个 AVAssetWriter 会话，一次编码直接产出成片。
///
/// 替代原先「先 EffectBaker 烘自拍路 → 再 VideoCompositor 用 AVAssetExportSession 合成
/// → 可能再叠一层水印」的多次编码，避免同一素材被反复重编码带来的画质损失与耗时。
///
/// 采用 AVAssetReader(×2) → CIImage(逐帧合成) → AVAssetWriter 手动管线，
/// 因为 AVAssetExportSession 无法逐帧施加 CoreImage 效果。音频取自后置主画面轨，直通重编码为 AAC。
enum CompositeBakerError: Error, LocalizedError {
    case noVideoTrack
    case readerFailed(String)
    case writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack:       return "没有可处理的视频轨道"
        case .readerFailed(let r): return "读取失败: \(r)"
        case .writerFailed(let r): return "写入失败: \(r)"
        }
    }
}

struct CompositeBaker {

    /// 与预览 / 旧合成器一致的双画面布局。
    enum Layout {
        case pictureInPicture   // 主画面铺满，人像为右上角小窗
        case splitHorizontal    // 左右分屏：主画面左、人像右
        case splitVertical      // 上下分屏：人像上、主画面下（对齐旧 VideoCompositor）
    }

    /// 需要一并烘进成片的水印描述。
    struct Watermark {
        var text: String
        var showTime: Bool
        var position: WatermarkPosition
        var startTime: Date?
    }

    typealias ProgressHandler = @Sendable (Double) -> Void

    /// 单次编码产出合成成片。
    /// - Parameters:
    ///   - mainURL: 后置主画面（铺满 / 底图，不施美颜）
    ///   - overlayURL: 前置人像路（施加美颜 / 滤镜，作为小窗或分屏）
    ///   - layout: 布局
    ///   - outputSize: 目标分辨率（应已为偶数）
    ///   - settings: 人像路要烘入的美颜 / 滤镜 / 背景快照
    ///   - applyEffects: 是否对人像施加成片效果（关闭则直接叠原始人像）
    ///   - captions: 需要烧录的字幕（可空）
    ///   - watermark: 需要叠加的水印（可空）
    ///   - showBranding: 免费用户的右下角 "DualMirror" 角标
    ///   - outputURL: 输出文件（建议放 Documents，供本地影集引用）
    static func compose(
        mainURL: URL,
        overlayURL: URL,
        layout: Layout,
        frame: PiPFrameStyle = .classic,
        frameColor: PiPFrameColor = .original,
        pipCorner: DualPreviewContainer.PiPCorner = .topRight,
        pipAnchor: CGPoint? = nil,
        outputSize: CGSize,
        settings: BeautyFilterManager.Settings,
        applyEffects: Bool,
        captions: [CaptionSegment],
        watermark: Watermark?,
        showBranding: Bool,
        outputURL: URL,
        progress: @escaping ProgressHandler
    ) async throws -> URL {

        let mainAsset = AVURLAsset(url: mainURL)
        let overlayAsset = AVURLAsset(url: overlayURL)

        guard let mainTrack = try await mainAsset.loadTracks(withMediaType: .video).first else {
            throw CompositeBakerError.noVideoTrack
        }
        guard let overlayTrack = try await overlayAsset.loadTracks(withMediaType: .video).first else {
            throw CompositeBakerError.noVideoTrack
        }

        let mainTransform = try await mainTrack.load(.preferredTransform)
        let overlayTransform = try await overlayTrack.load(.preferredTransform)
        // 真机 AVAssetReader 输出的 BGRA 缓冲不携带色彩附件（宿主 macOS 会带），
        // CIImage(cvPixelBuffer:) 得到的 colorSpace 为 nil → CI 把 HLG 数值当工作空间线性值，
        // 渲染到 sRGB 时整体被提亮发白（实测成片 meanLuma 238 vs 正确 SDR ~155）。
        // 从轨道 format description 读源传输函数，显式挂到 CIImage 上，让 CI 正常做 HLG→sRGB。
        let mainSourceColorSpace = await CompositeBaker.sourceColorSpace(of: mainTrack)
        let overlaySourceColorSpace = await CompositeBaker.sourceColorSpace(of: overlayTrack)
        let mainDuration = try await mainAsset.load(.duration)
        let overlayDuration = try await overlayAsset.load(.duration)

        // 有效时长取两路较短者，避免某路提前耗尽导致悬空帧。
        let duration = CMTimeMinimum(mainDuration, overlayDuration)
        let timeRange = CMTimeRange(start: .zero, duration: duration)
        let totalSeconds = duration.seconds

        // 输出画布（偶数对齐）
        var outW = max(2, Int(outputSize.width.rounded()))
        var outH = max(2, Int(outputSize.height.rounded()))
        outW -= outW % 2
        outH -= outH % 2
        let canvas = CGSize(width: outW, height: outH)

        // MARK: Readers
        let bgra: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let mainReader = try AVAssetReader(asset: mainAsset)
        mainReader.timeRange = timeRange
        let mainOut = AVAssetReaderTrackOutput(track: mainTrack, outputSettings: bgra)
        mainOut.alwaysCopiesSampleData = false
        guard mainReader.canAdd(mainOut) else { throw CompositeBakerError.readerFailed("无法添加主画面输出") }
        mainReader.add(mainOut)

        let overlayReader = try AVAssetReader(asset: overlayAsset)
        overlayReader.timeRange = timeRange
        let overlayOut = AVAssetReaderTrackOutput(track: overlayTrack, outputSettings: bgra)
        // 人像帧可能跨多帧主画面持有（帧率不一致时保持上一帧），须拷贝以保活像素缓冲。
        overlayOut.alwaysCopiesSampleData = true
        guard overlayReader.canAdd(overlayOut) else { throw CompositeBakerError.readerFailed("无法添加人像输出") }
        overlayReader.add(overlayOut)

        // 音频：取后置主画面轨，读为线性 PCM 后重编码为 AAC。
        let audioTrack = try await mainAsset.loadTracks(withMediaType: .audio).first
        var audioOut: AVAssetReaderTrackOutput?
        var audioParams = (sampleRate: 44100.0, channels: 1)
        if let audioTrack = audioTrack {
            let fds = try await audioTrack.load(.formatDescriptions)
            audioParams = audioFormat(from: fds) ?? audioParams
            let ao = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: audioParams.sampleRate,
                AVNumberOfChannelsKey: audioParams.channels
            ])
            if mainReader.canAdd(ao) {
                mainReader.add(ao)
                audioOut = ao
            }
        }

        // MARK: Writer
        try? FileManager.default.removeItem(at: outputURL)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let bitrate = estimateBitrate(width: outW, height: outH)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH,
            // 成片固定 SDR BT.709：渲染端已转 SDR（见 renderForExport），这里显式打标签，避免播放器误判色域。
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoExpectedSourceFrameRateKey: 30
            ]
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = .identity   // 方向已烘进像素
        guard writer.canAdd(videoInput) else { throw CompositeBakerError.writerFailed("无法添加视频输入") }
        writer.add(videoInput)

        let pixelAdvisory: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: outW,
            kCVPixelBufferHeightKey as String: outH,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let pixelAdapter = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: pixelAdvisory
        )

        var audioInput: AVAssetWriterInput?
        if audioOut != nil {
            let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: audioParams.sampleRate,
                AVNumberOfChannelsKey: audioParams.channels,
                AVEncoderBitRateKey: 128_000
            ])
            ai.expectsMediaDataInRealTime = false
            if writer.canAdd(ai) {
                writer.add(ai)
                audioInput = ai
            }
        }

        // 导出专用美颜实例（独立检测态，兼作合成渲染上下文）
        let beauty = BeautyFilterManager()
        guard await waitForWarmup(beauty) else {
            try? FileManager.default.removeItem(at: outputURL)
            throw CompositeBakerError.writerFailed("渲染上下文未就绪")
        }
        // 该实例仅在下方单一串行 videoQueue 上访问，用受控容器传递给 @Sendable 回调。
        let renderer = ExportRendererBox(beauty)

        guard mainReader.startReading() else {
            let msg = mainReader.error?.localizedDescription ?? "主画面读取器启动失败"
            try? FileManager.default.removeItem(at: outputURL)
            throw CompositeBakerError.readerFailed(msg)
        }
        guard overlayReader.startReading() else {
            let msg = overlayReader.error?.localizedDescription ?? "人像读取器启动失败"
            mainReader.cancelReading()
            try? FileManager.default.removeItem(at: outputURL)
            throw CompositeBakerError.readerFailed(msg)
        }
        guard writer.startWriting() else {
            let msg = writer.error?.localizedDescription ?? "未知"
            mainReader.cancelReading()
            overlayReader.cancelReading()
            try? FileManager.default.removeItem(at: outputURL)
            throw CompositeBakerError.writerFailed(msg)
        }
        writer.startSession(atSourceTime: .zero)

        let needsProcessing = applyEffects && BeautyFilterManager.needsProcessing(settings)
        let hasCaptions = !captions.isEmpty
        let hasWatermark = watermark != nil || showBranding
        let runState = CompositeRunState()
        let overallTimeout = max(60.0, min(totalSeconds * 3.0 + 60.0, 1800.0))

        // 采用 requestMediaDataWhenReady 双流（对齐 EffectBaker 成熟写法）：
        // 视频队列驱动「主画面逐帧 + 人像按时间对齐 + 合成 + 烘字幕/水印」，
        // 音频队列独立直通重编。两路都完成后 endSession + finishWriting。
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let group = DispatchGroup()
                let videoQueue = DispatchQueue(label: "compositebaker.video")
                let audioQueue = DispatchQueue(label: "compositebaker.audio")
                let finishQueue = DispatchQueue(label: "compositebaker.finish")

                let videoPipeline = CompositeVideoPipeline(
                    videoInput: videoInput,
                    mainReader: mainReader,
                    mainOut: mainOut,
                    overlayReader: overlayReader,
                    overlayOut: overlayOut,
                    pixelAdapter: pixelAdapter,
                    group: group,
                    runState: runState,
                    renderer: renderer,
                    mainTransform: mainTransform,
                    overlayTransform: overlayTransform,
                    mainSourceColorSpace: mainSourceColorSpace,
                    overlaySourceColorSpace: overlaySourceColorSpace,
                    duration: duration,
                    layout: layout,
                    frame: frame,
                    frameColor: frameColor,
                    pipCorner: pipCorner,
                    pipAnchor: pipAnchor,
                    canvas: canvas,
                    settings: settings,
                    needsProcessing: needsProcessing,
                    hasCaptions: hasCaptions,
                    hasWatermark: hasWatermark,
                    captions: captions,
                    watermark: watermark,
                    showBranding: showBranding,
                    totalSeconds: totalSeconds,
                    progress: progress
                )

                // ---- 视频逐帧（主画面为时间轴基准）----
                group.enter()
                videoInput.requestMediaDataWhenReady(on: videoQueue) {
                    videoPipeline.run()
                }

                // ---- 音频直通重编（与主画面同一 reader 的音频轨，独立队列）----
                if let ai = audioInput, let ao = audioOut {
                    group.enter()
                    let audioPipeline = CompositeAudioPipeline(
                        audioInput: ai,
                        audioOutput: ao,
                        mainReader: mainReader,
                        group: group,
                        runState: runState
                    )
                    ai.requestMediaDataWhenReady(on: audioQueue) {
                        audioPipeline.run()
                    }
                }

                // ---- 收尾 ----
                let finishContext = CompositeFinishContext(
                    mainReader: mainReader,
                    overlayReader: overlayReader,
                    writer: writer,
                    runState: runState,
                    duration: duration
                )
                group.notify(queue: finishQueue) {
                    finishContext.finish(cont: cont)
                }

                // 整体超时看门狗：防止 reader/writer 卡住导致 continuation 永不 resume。
                finishQueue.asyncAfter(deadline: .now() + overallTimeout) {
                    finishContext.timeout(cont: cont)
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }

        progress(1.0)
        return outputURL
    }

    // MARK: - Composite geometry

    /// 依据布局把主画面 / 人像叠到输出画布上（CIImage，原点在左下）。
    static func buildComposite(
        main: CIImage, overlay: CIImage?, layout: Layout, frame: PiPFrameStyle = .classic,
        frameColor: PiPFrameColor = .original, canvas: CGSize,
        pipCorner: DualPreviewContainer.PiPCorner = .topRight,
        pipAnchor: CGPoint? = nil
    ) -> CIImage {
        let rects = layoutRects(for: layout, frame: frame, canvas: canvas, pipCorner: pipCorner, pipAnchor: pipAnchor)
        let mainLayer = aspectFill(main, into: toCIRect(rects.main, canvas: canvas))
        guard let ovl = overlay, let tl = rects.overlay else { return mainLayer }
        // 贴纸相框：人像铺满边框内的照片区（保持源比例零裁切，脸部完整），再叠整窗的边环 + 装饰位图
        if layout == .pictureInPicture, frame.isSticker {
            let g = frame.frameLayout(in: tl)
            var overlayLayer = aspectFill(ovl, into: toCIRect(g.photo, canvas: canvas))
            if let art = frameArtImage(for: frame, size: tl.size, color: frameColor) {
                let origin = toCIRect(tl, canvas: canvas).origin
                let artCI = CIImage(cgImage: art)
                    .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
                overlayLayer = artCI.composited(over: overlayLayer)
            }
            return overlayLayer.composited(over: mainLayer)
        }
        var overlayLayer = aspectFill(ovl, into: toCIRect(tl, canvas: canvas))
        // 纯色/双线相框：人像按圆角 mask 裁形，再叠描边（经典/无框维持现状直角）
        if layout == .pictureInPicture, frame.bakesFrame {
            let origin = toCIRect(tl, canvas: canvas).origin
            if let mask = frameMaskImage(for: frame, size: tl.size) {
                let maskCI = CIImage(cgImage: mask)
                    .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
                overlayLayer = overlayLayer.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputMaskImageKey: maskCI,
                    kCIInputBackgroundImageKey: CIImage.empty()
                ])
            }
            if let border = frameBorderImage(for: frame, size: tl.size, color: frameColor) {
                let borderCI = CIImage(cgImage: border)
                    .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
                overlayLayer = borderCI.composited(over: overlayLayer)
            }
        }
        return overlayLayer.composited(over: mainLayer)
    }

    // MARK: - PiP frame bitmaps (mask / border, cached per style+size)

    private static var frameImageCache: [String: CGImage] = [:]
    private static let frameCacheLock = NSLock()

    private static func cachedFrameImage(key: String, _ make: () -> CGImage?) -> CGImage? {
        frameCacheLock.lock()
        defer { frameCacheLock.unlock() }
        if let hit = frameImageCache[key] { return hit }
        guard let img = make() else { return nil }
        frameImageCache[key] = img
        return img
    }

    /// 贴纸相框整窗位图（边环 + 外伸装饰 + 白色内细线，中间镂空）
    static func frameArtImage(for style: PiPFrameStyle, size: CGSize, color: PiPFrameColor = .original) -> CGImage? {
        let key = "art|\(style.rawValue)|\(color.rawValue)|\(Int(size.width))x\(Int(size.height))"
        return cachedFrameImage(key: key) {
            PiPFrameArt.renderImage(style: style, color: style.borderUIColor(color), size: size, scale: 1)
        }
    }

    static func frameMaskImage(for style: PiPFrameStyle, size: CGSize) -> CGImage? {
        let key = "mask|\(style.rawValue)|\(Int(size.width))x\(Int(size.height))"
        return cachedFrameImage(key: key) {
            guard let ctx = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height),
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            // 位图上下文是左下原点，路径按左上原点设计 → 翻转一次保持与预览同向
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.addPath(style.path(in: CGRect(origin: .zero, size: size)))
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillPath()
            return ctx.makeImage()
        }
    }

    static func frameBorderImage(for style: PiPFrameStyle, size: CGSize, color: PiPFrameColor = .original) -> CGImage? {
        let key = "border|\(style.rawValue)|\(color.rawValue)|\(Int(size.width))x\(Int(size.height))"
        return cachedFrameImage(key: key) {
            guard let ctx = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height),
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            let line = style.borderLineWidth(for: size.width)
            ctx.setStrokeColor(style.borderUIColor(color).cgColor)
            ctx.setLineWidth(line)
            ctx.setLineJoin(.round)
            ctx.addPath(style.path(in: CGRect(origin: .zero, size: size).insetBy(dx: line / 2, dy: line / 2)))
            ctx.strokePath()
            if let inner = style.doubleLineInnerPath(in: CGRect(origin: .zero, size: size)) {
                ctx.setLineWidth(max(1.5, line * 0.5))
                ctx.addPath(inner)
                ctx.strokePath()
            }
            return ctx.makeImage()
        }
    }

    /// 在「左上原点」的直觉坐标里给出主画面 / 人像的目标矩形（视频合成与拍照共用同一套几何）。
    static func layoutRects(for layout: Layout, frame: PiPFrameStyle = .classic, canvas: CGSize,
                            pipCorner: DualPreviewContainer.PiPCorner = .topRight,
                            pipAnchor: CGPoint? = nil) -> (main: CGRect, overlay: CGRect?) {
        switch layout {
        case .pictureInPicture:
            let pipW = canvas.width * frame.pipWidthRatio
            // 贴纸款整窗含装饰外伸；其余款式 = 16:9
            let pipH = frame.frameHeight(forWidth: pipW)
            let margin: CGFloat = 20
            // 自由锚点：预览小窗中心比例直接映射到画布中心，再夹回边距内；nil 回退四角摆放。
            let px: CGFloat, py: CGFloat
            if let anchor = pipAnchor, canvas.width > pipW + 2 * margin, canvas.height > pipH + 2 * margin {
                px = min(max(anchor.x * canvas.width - pipW / 2, margin), canvas.width - pipW - margin)
                py = min(max(anchor.y * canvas.height - pipH / 2, margin), canvas.height - pipH - margin)
            } else {
                px = (pipCorner == .topLeft || pipCorner == .bottomLeft) ? margin : canvas.width - pipW - margin
                py = (pipCorner == .bottomLeft || pipCorner == .bottomRight) ? canvas.height - pipH - margin : margin
            }
            return (CGRect(origin: .zero, size: canvas),
                    CGRect(x: px, y: py, width: pipW, height: pipH))
        case .splitHorizontal:
            let half = canvas.width / 2
            return (CGRect(x: 0, y: 0, width: half, height: canvas.height),
                    CGRect(x: half, y: 0, width: half, height: canvas.height))
        case .splitVertical:
            let half = canvas.height / 2
            return (CGRect(x: 0, y: half, width: canvas.width, height: half),   // 主画面在下半
                    CGRect(x: 0, y: 0, width: canvas.width, height: half))      // 人像在上半
        }
    }

    /// 等比铺满目标矩形（aspect-fill + 居中裁切），结果裁剪到目标矩形内。
    static func aspectFill(_ image: CIImage, into rect: CGRect) -> CIImage {
        // 归一化到原点，保证后续「缩放 + 居中平移」以 (0,0) 为基准。
        let ext = image.extent
        let src = ext.size
        guard src.width > 0, src.height > 0, rect.width > 0, rect.height > 0 else {
            return image.cropped(to: rect)
        }
        let base = (ext.origin.x != 0 || ext.origin.y != 0)
            ? image.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
            : image
        let scale = max(rect.width / src.width, rect.height / src.height)
        let scaledW = src.width * scale
        let scaledH = src.height * scale
        var out = base.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = rect.minX + (rect.width - scaledW) / 2
        let dy = rect.minY + (rect.height - scaledH) / 2
        out = out.transformed(by: CGAffineTransform(translationX: dx, y: dy))
        return out.cropped(to: rect)
    }

    /// 把「左上原点」矩形转换为 CIImage 的「左下原点」矩形。
    static func toCIRect(_ tl: CGRect, canvas: CGSize) -> CGRect {
        CGRect(x: tl.minX, y: canvas.height - tl.maxY, width: tl.width, height: tl.height)
    }

    // MARK: - Frame helpers

    /// 把原始（未旋转）像素缓冲转换为直立、原点对齐的 CIImage。
    ///
    /// `preferredTransform` 是 AVFoundation 在「左上原点、Y 向下」坐标系里定义的，而
    /// CIImage 是「左下原点、Y 向上」。直接把 preferredTransform 套到 CIImage 上并不等价，
    /// 竖屏（90°）素材会整体旋转 180°——预览正常、成片却倒立。这里先换算到 CI 坐标系。
    /// `sourceColorSpace` 非 nil 时显式标注源帧色域（真机 AVAssetReader 缓冲不带色彩附件）。
    private static func uprightCIImage(
        from buffer: CVImageBuffer,
        transform: CGAffineTransform,
        sourceColorSpace: CGColorSpace? = nil
    ) -> CIImage? {
        let ci: CIImage
        if let sourceColorSpace = sourceColorSpace {
            ci = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: sourceColorSpace])
        } else {
            ci = CIImage(cvPixelBuffer: buffer)
        }
        let size = ci.extent.size
        guard size.width > 0, size.height > 0 else { return nil }
        let oriented = transform.isIdentity
            ? ci
            : ci.transformed(by: ciSpaceTransform(from: transform, bufferSize: size))
        let origin = oriented.extent.origin
        if origin.x != 0 || origin.y != 0 {
            return oriented.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
        }
        return oriented
    }

    /// 从轨道 format description 解析源色彩空间：设备录制的 H.264 是 HLG（BT.2020/arib-std-b67），
    /// 需要以 CGColorSpace.itur_2100_HLG 显式标注；SDR 轨道返回 nil（沿用默认）。
    static func sourceColorSpace(of track: AVAssetTrack) async -> CGColorSpace? {
        guard let fds = try? await track.load(.formatDescriptions),
              let fd = fds.first as CMFormatDescription? else { return nil }
        let ext = CMFormatDescriptionGetExtensions(fd) as? [String: Any]
        let tf = ext?[kCVImageBufferTransferFunctionKey as String] as? String
        if tf == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) {
            return CGColorSpace(name: CGColorSpace.itur_2100_HLG)
        }
        return nil
    }

    /// 把 AVFoundation 的 `preferredTransform`（Y 向下）换算为等价的 CIImage 变换（Y 向上）：
    /// `flipY ∘ preferredTransform ∘ flipY`。
    static func ciSpaceTransform(from preferred: CGAffineTransform, bufferSize: CGSize) -> CGAffineTransform {
        let displayRect = CGRect(origin: .zero, size: bufferSize).applying(preferred)
        let orientedHeight = abs(displayRect.height)
        let toYDown = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bufferSize.height)
        let toYUp = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: orientedHeight)
        return toYDown.concatenating(preferred).concatenating(toYUp)
    }

    private static func allocateBuffer(from adapter: AVAssetWriterInputPixelBufferAdaptor) -> CVPixelBuffer? {
        guard let pool = adapter.pixelBufferPool else { return nil }
        var out: CVPixelBuffer? = nil
        return CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess ? out : nil
    }

    // MARK: - Overlay drawing (captions + watermark)

    private static func drawOverlays(
        seconds: Double,
        captions: [CaptionSegment],
        watermark: Watermark?,
        showBranding: Bool,
        into buffer: CVPixelBuffer,
        size: CGSize
    ) {
        let flags: CVPixelBufferLockFlags = []
        CVPixelBufferLockBaseAddress(buffer, flags)
        defer { CVPixelBufferUnlockBaseAddress(buffer, flags) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard let ctx = CGContext(
            data: base,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        ) else { return }

        // 翻转到「左上原点」，文本按直觉坐标绘制。
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)

        // UIKit 文本绘制只作用于栈顶的 UIGraphics 上下文；不 push 会静默丢弃绘制。
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        // 字幕（底部居中）
        if let seg = captions.first(where: { seconds >= $0.start && seconds < $0.end }), !seg.text.isEmpty {
            drawCenteredText(
                seg.text,
                fontSize: max(18.0, size.width * 0.045),
                weight: .semibold,
                centerX: size.width / 2,
                bottomY: size.height * 0.92,
                maxWidth: size.width * 0.9,
                ctx: ctx, canvas: size
            )
        }

        // 自定义水印（按位置）
        if let wm = watermark {
            let text = WatermarkRenderer.buildDisplayText(text: wm.text, showTime: wm.showTime, recordingStartTime: wm.startTime)
            if !text.isEmpty {
                let fontSize = max(size.width / 30, 20)
                drawWatermarkText(text, position: wm.position, fontSize: fontSize, ctx: ctx, canvas: size)
            }
        }

        // 免费用户角标（右下）
        if showBranding {
            drawWatermarkText("DualView", position: .bottomRight, fontSize: max(size.width / 40, 16), ctx: ctx, canvas: size, alpha: 0.4)
        }

        ctx.flush()
    }

    private static func drawCenteredText(
        _ string: String, fontSize: CGFloat, weight: UIFont.Weight,
        centerX: CGFloat, bottomY: CGFloat, maxWidth: CGFloat,
        ctx: CGContext, canvas: CGSize
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: weight),
            .paragraphStyle: style,
            .foregroundColor: UIColor.white
        ]
        let attr = NSAttributedString(string: string, attributes: attrs)
        let bounds = attr.boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
        )
        let w = ceil(bounds.width), h = ceil(bounds.height)
        let x = centerX - w / 2
        let y = bottomY - h
        ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3.0, color: UIColor.black.withAlphaComponent(0.85).cgColor)
        attr.draw(with: CGRect(x: x, y: max(0, y), width: w, height: h),
                  options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }

    static func drawWatermarkText(
        _ string: String, position: WatermarkPosition, fontSize: CGFloat,
        ctx: CGContext, canvas: CGSize, alpha: CGFloat = 0.8
    ) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: UIColor.white.withAlphaComponent(alpha)
        ]
        let attr = NSAttributedString(string: string, attributes: attrs)
        let size = attr.size()
        let textW = ceil(size.width) + 16, textH = ceil(size.height) + 8
        let margin: CGFloat = 12
        let x: CGFloat, y: CGFloat
        switch position {
        case .topLeft:     x = margin;                              y = margin
        case .topRight:    x = canvas.width - textW - margin;       y = margin
        case .bottomLeft:  x = margin;                              y = canvas.height - textH - margin
        case .bottomRight: x = canvas.width - textW - margin;       y = canvas.height - textH - margin
        }
        ctx.setShadow(offset: CGSize(width: 1, height: 1), blur: 2.0, color: UIColor.black.withAlphaComponent(0.7).cgColor)
        attr.draw(with: CGRect(x: x, y: y, width: textW, height: textH), options: [.usesLineFragmentOrigin], context: nil)
    }

    // MARK: - Helpers

    private static func audioFormat(from formatDescriptions: [CMFormatDescription]) -> (sampleRate: Double, channels: Int)? {
        guard let desc = formatDescriptions.first else { return nil }
        guard let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else { return nil }
        let asbd = asbdPtr.pointee
        let rate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 44100
        let ch = asbd.mChannelsPerFrame > 0 ? Int(asbd.mChannelsPerFrame) : 1
        return (rate, min(max(ch, 1), 2))
    }

    private static func estimateBitrate(width: Int, height: Int) -> Int {
        let pixels = width * height
        let bps = Double(pixels) * 30.0 * 0.10
        return max(2_000_000, min(Int(bps), 24_000_000))
    }

    private static func waitForWarmup(_ beauty: BeautyFilterManager) async -> Bool {
        for _ in 0..<400 {
            if beauty.isWarmedUp { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return beauty.isWarmedUp
    }

    /// 人像（overlay）帧对齐状态机：维护「当前持有帧 + 单帧前瞻」，按主画面时间轴推进。
    /// 两路帧率不同时取「不晚于主画面当前时刻的最近一帧」；时间按各自首帧 PTS 归一化后比较，
    /// 消除两路文件起始偏移。抽成纯逻辑结构以便单测覆盖，防止前瞻帧被重复返回导致人像定格。
    /// 仅由合成视频串行队列访问，非线程安全。
    struct OverlayFrameSequencer<Frame> {
        private(set) var held: (frame: Frame, pts: CMTime)?
        private var lookAhead: (frame: Frame, pts: CMTime)?
        private var firstOverlayPTS: CMTime?
        private var exhausted = false

        /// 喂入主画面当前时间（相对主画面首帧），按需通过 `next` 拉取后续人像帧。
        /// `next` 每返回一帧就会被消费一次；返回 nil 表示人像帧已读完，此后保持最后一帧不再拉取。
        mutating func advance(mainTime: CMTime, next: () -> (frame: Frame, pts: CMTime)?) {
            if lookAhead == nil, !exhausted {
                lookAhead = next()
                if lookAhead == nil { exhausted = true }
            }
            if firstOverlayPTS == nil { firstOverlayPTS = lookAhead?.pts }
            while let la = lookAhead {
                let rel = CMTimeSubtract(la.pts, firstOverlayPTS ?? .zero)
                guard CMTimeCompare(rel, mainTime) <= 0 else { break }
                held = la
                lookAhead = next()
                if lookAhead == nil { exhausted = true }
            }
        }
    }

    /// 视频合成管线：持有 reader/writer 等非 Sendable 对象，仅在单一串行 videoQueue 上运行。
    private final class CompositeVideoPipeline: @unchecked Sendable {
        private let videoInput: AVAssetWriterInput
        private let mainReader: AVAssetReader
        private let mainOut: AVAssetReaderTrackOutput
        private let overlayReader: AVAssetReader
        private let overlayOut: AVAssetReaderTrackOutput
        private let pixelAdapter: AVAssetWriterInputPixelBufferAdaptor
        private let group: DispatchGroup
        private let runState: CompositeRunState
        private let renderer: ExportRendererBox
        private let mainTransform: CGAffineTransform
        private let overlayTransform: CGAffineTransform
        private let mainSourceColorSpace: CGColorSpace?
        private let overlaySourceColorSpace: CGColorSpace?
        private let duration: CMTime
        private let layout: Layout
        private let frame: PiPFrameStyle
        private let frameColor: PiPFrameColor
        private let pipCorner: DualPreviewContainer.PiPCorner
        private let pipAnchor: CGPoint?
        private let canvas: CGSize
        private let settings: BeautyFilterManager.Settings
        private let needsProcessing: Bool
        private let hasCaptions: Bool
        private let hasWatermark: Bool
        private let captions: [CaptionSegment]
        private let watermark: Watermark?
        private let showBranding: Bool
        private let totalSeconds: Double
        private let progress: ProgressHandler
        // 主画面首帧 PTS（用于时间归一化）与人像帧对齐状态（仅视频串行队列访问，无需加锁）。
        private var firstMainPTS: CMTime?
        private var overlaySequencer = OverlayFrameSequencer<CIImage>()
        private var videoDone = false

        init(
            videoInput: AVAssetWriterInput,
            mainReader: AVAssetReader,
            mainOut: AVAssetReaderTrackOutput,
            overlayReader: AVAssetReader,
            overlayOut: AVAssetReaderTrackOutput,
            pixelAdapter: AVAssetWriterInputPixelBufferAdaptor,
            group: DispatchGroup,
            runState: CompositeRunState,
            renderer: ExportRendererBox,
            mainTransform: CGAffineTransform,
            overlayTransform: CGAffineTransform,
            mainSourceColorSpace: CGColorSpace?,
            overlaySourceColorSpace: CGColorSpace?,
            duration: CMTime,
            layout: Layout,
            frame: PiPFrameStyle,
            frameColor: PiPFrameColor,
            pipCorner: DualPreviewContainer.PiPCorner,
            pipAnchor: CGPoint?,
            canvas: CGSize,
            settings: BeautyFilterManager.Settings,
            needsProcessing: Bool,
            hasCaptions: Bool,
            hasWatermark: Bool,
            captions: [CaptionSegment],
            watermark: Watermark?,
            showBranding: Bool,
            totalSeconds: Double,
            progress: @escaping ProgressHandler
        ) {
            self.videoInput = videoInput
            self.mainReader = mainReader
            self.mainOut = mainOut
            self.overlayReader = overlayReader
            self.overlayOut = overlayOut
            self.pixelAdapter = pixelAdapter
            self.group = group
            self.runState = runState
            self.renderer = renderer
            self.mainTransform = mainTransform
            self.overlayTransform = overlayTransform
            self.mainSourceColorSpace = mainSourceColorSpace
            self.overlaySourceColorSpace = overlaySourceColorSpace
            self.duration = duration
            self.layout = layout
            self.frame = frame
            self.frameColor = frameColor
            self.pipCorner = pipCorner
            self.pipAnchor = pipAnchor
            self.canvas = canvas
            self.settings = settings
            self.needsProcessing = needsProcessing
            self.hasCaptions = hasCaptions
            self.hasWatermark = hasWatermark
            self.captions = captions
            self.watermark = watermark
            self.showBranding = showBranding
            self.totalSeconds = totalSeconds
            self.progress = progress
        }

        /// 从 overlay reader 读取下一帧（只从 reader 拉取新帧，不触碰任何缓存）。
        private func nextOverlayFrame() -> (frame: CIImage, pts: CMTime)? {
            while overlayReader.status == .reading, let s = overlayOut.copyNextSampleBuffer() {
                let t = CMSampleBufferGetPresentationTimeStamp(s)
                if let ib = CMSampleBufferGetImageBuffer(s),
                   let ci = CompositeBaker.uprightCIImage(from: ib, transform: overlayTransform,
                                                          sourceColorSpace: overlaySourceColorSpace) {
                    return (frame: ci, pts: t)
                }
            }
            return nil
        }

        func run() {
            while !videoDone, videoInput.isReadyForMoreMediaData {
                // 必须逐帧排空 autorelease 池：本循环跑在自建串行队列上，
                // 不排空则逐帧 CoreImage/物化中间产物在线程上累积，
                // 实测合成期常驻可涨到 3.4GB，触发 Jetsam per-process-limit 杀进程。
                let keepGoing = autoreleasepool { step() }
                if !keepGoing { return }
            }
        }

        private func step() -> Bool {
            guard !runState.timedOut, mainReader.status == .reading else {
                finishVideo()
                return false
            }
            guard let m = mainOut.copyNextSampleBuffer() else {
                finishVideo()
                return false
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(m)
            if firstMainPTS == nil { firstMainPTS = pts }
            if CMTimeCompare(pts, duration) > 0 {
                finishVideo()
                return false
            }
            guard let mib = CMSampleBufferGetImageBuffer(m),
                  let mainCI = CompositeBaker.uprightCIImage(from: mib, transform: mainTransform,
                                                             sourceColorSpace: mainSourceColorSpace) else { return true }
            // 真机实测：mainCI 标了 HLG 但 buildComposite 后 composited.colorSpace 变 nil，
            // renderForExport 的 sRGB 输出不再触发 HLG→sRGB 转换（成片偏亮 outLuma 165 vs 正确 ~105）。
            // 合成前先把每路源帧物化成 sRGB，合成图即恒为 sRGB。
            let mainSDR = renderer.manager.materializeForExport(mainCI)

            // 推进人像到 <= pts 的最近一帧（两路帧率不一致时保持上一帧）。
            overlaySequencer.advance(mainTime: CMTimeSubtract(pts, firstMainPTS ?? .zero)) {
                nextOverlayFrame()
            }

            let overlayCI: CIImage?
            if let h = overlaySequencer.held {
                overlayCI = needsProcessing
                    ? renderer.manager.processImageForExport(h.frame, settings: settings)
                    : h.frame
            } else {
                overlayCI = nil
            }
            let overlaySDR = overlayCI.map { renderer.manager.materializeForExport($0) }

            let composited = CompositeBaker.buildComposite(
                main: mainSDR, overlay: overlaySDR, layout: layout, frame: frame, frameColor: frameColor, canvas: canvas,
                pipCorner: pipCorner, pipAnchor: pipAnchor
            )
            guard let outPB = CompositeBaker.allocateBuffer(from: pixelAdapter) else { return true }
            renderer.manager.renderForExport(composited.cropped(to: CGRect(origin: .zero, size: canvas)), to: outPB)

            let seconds = CMTimeGetSeconds(pts)
            if hasCaptions || hasWatermark {
                CompositeBaker.drawOverlays(
                    seconds: seconds,
                    captions: hasCaptions ? captions : [],
                    watermark: watermark,
                    showBranding: showBranding,
                    into: outPB,
                    size: canvas
                )
            }
            if !pixelAdapter.append(outPB, withPresentationTime: pts) {
                runState.markAppendFailed()
                finishVideo()
                return false
            }
            runState.recordLastTime(pts)

            if totalSeconds > 0 {
                progress(min(1.0, max(0, seconds / totalSeconds)))
            }
            return true
        }

        private func finishVideo() {
            videoDone = true
            videoInput.markAsFinished()
            group.leave()
        }
    }

    /// 音频直通重编管线：仅在单一串行 audioQueue 上运行。
    private final class CompositeAudioPipeline: @unchecked Sendable {
        private let audioInput: AVAssetWriterInput
        private let audioOutput: AVAssetReaderTrackOutput
        private let mainReader: AVAssetReader
        private let group: DispatchGroup
        private let runState: CompositeRunState
        private var audioDone = false

        init(
            audioInput: AVAssetWriterInput,
            audioOutput: AVAssetReaderTrackOutput,
            mainReader: AVAssetReader,
            group: DispatchGroup,
            runState: CompositeRunState
        ) {
            self.audioInput = audioInput
            self.audioOutput = audioOutput
            self.mainReader = mainReader
            self.group = group
            self.runState = runState
        }

        func run() {
            while !audioDone, audioInput.isReadyForMoreMediaData {
                guard !runState.timedOut, mainReader.status == .reading,
                      let s = audioOutput.copyNextSampleBuffer() else {
                    finishAudio()
                    return
                }
                if !audioInput.append(s) {
                    runState.markAppendFailed()
                    finishAudio()
                    return
                }
            }
        }

        private func finishAudio() {
            audioDone = true
            audioInput.markAsFinished()
            group.leave()
        }
    }

    /// 收尾/超时上下文：统一管理 writer、reader 的完成与取消，避免 @Sendable 闭包直接捕获非 Sendable 对象。
    private final class CompositeFinishContext: @unchecked Sendable {
        private let mainReader: AVAssetReader
        private let overlayReader: AVAssetReader
        private let writer: AVAssetWriter
        private let runState: CompositeRunState
        private let duration: CMTime

        init(
            mainReader: AVAssetReader,
            overlayReader: AVAssetReader,
            writer: AVAssetWriter,
            runState: CompositeRunState,
            duration: CMTime
        ) {
            self.mainReader = mainReader
            self.overlayReader = overlayReader
            self.writer = writer
            self.runState = runState
            self.duration = duration
        }

        private func cancelAll() {
            mainReader.cancelReading()
            overlayReader.cancelReading()
            writer.cancelWriting()
        }

        func finish(cont: CheckedContinuation<Void, Error>) {
            guard runState.claimCompletion() else { return }
            if mainReader.status == .failed || overlayReader.status == .failed || runState.appendFailed {
                cancelAll()
                let detail = mainReader.error?.localizedDescription
                    ?? overlayReader.error?.localizedDescription
                    ?? (runState.appendFailed ? "写入帧失败" : "读取过程中失败")
                cont.resume(throwing: CompositeBakerError.readerFailed(detail))
                return
            }
            let lastTime = runState.lastTime()
            let endTime = CMTimeCompare(lastTime, .zero) == 0 ? duration : CMTimeAdd(lastTime, CMTime(value: 1, timescale: 300))
            let finishFlag = OnceFlag()
            writer.endSession(atSourceTime: endTime)
            writer.finishWriting {
                guard finishFlag.claim() else { return }
                switch self.writer.status {
                case .completed:
                    cont.resume()
                case .failed:
                    cont.resume(throwing: CompositeBakerError.writerFailed(self.writer.error?.localizedDescription ?? "未知"))
                default:
                    cont.resume(throwing: CompositeBakerError.writerFailed("写入状态异常"))
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
                if finishFlag.claim() {
                    self.writer.cancelWriting()
                    cont.resume(throwing: CompositeBakerError.writerFailed("结束写入超时"))
                }
            }
        }

        func timeout(cont: CheckedContinuation<Void, Error>) {
            if runState.claimTimeout() {
                cancelAll()
                cont.resume(throwing: CompositeBakerError.writerFailed("合成处理超时"))
            }
        }
    }

    /// 受控传递导出渲染器：实例仅在单一串行队列上使用，因此标记 @unchecked Sendable。
    private final class ExportRendererBox: @unchecked Sendable {
        let manager: BeautyFilterManager
        init(_ manager: BeautyFilterManager) { self.manager = manager }
    }

    /// 跨队列共享的运行状态：video 队列写 lastTime，finishQueue 读；看门狗/render 回调竞争 resume 权。
    private final class CompositeRunState: @unchecked Sendable {
        private let lock = NSLock()
        private var lastTimeValue = CMTime.zero
        private var completed = false
        private var timedOutValue = false
        private var appendFailedValue = false

        var timedOut: Bool {
            lock.lock(); defer { lock.unlock() }
            return timedOutValue
        }

        var appendFailed: Bool {
            lock.lock(); defer { lock.unlock() }
            return appendFailedValue
        }

        func recordLastTime(_ time: CMTime) {
            lock.lock(); lastTimeValue = time; lock.unlock()
        }

        func lastTime() -> CMTime {
            lock.lock(); defer { lock.unlock() }
            return lastTimeValue
        }

        func markAppendFailed() {
            lock.lock(); appendFailedValue = true; lock.unlock()
        }

        func claimCompletion() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if completed || timedOutValue { return false }
            completed = true
            return true
        }

        func claimTimeout() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if completed || timedOutValue { return false }
            completed = true
            timedOutValue = true
            return true
        }
    }

    private final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
    }
}

// MARK: - pendingOverlay 辅助（顶层自由函数以便在闭包内便捷调用）


// MARK: - 双摄拍照合成器

/// 把两路摄像头最近一帧按当前布局合成为一张照片（可叠加人像美颜 / 滤镜 / 精修、
/// 自定义水印与免费角标），并保存到系统相册。几何与绘制复用 CompositeBaker，保证照片与成片一致。
enum PhotoComposer {

    enum SaveError: Error {
        case permissionDenied
        case saveFailed
    }

    /// 照片输出尺寸，与合成视频的三档分辨率一致（竖屏）。
    static func outputSize(for resolution: VideoResolution) -> CGSize {
        switch resolution {
        case .r4K:    return CGSize(width: 2160, height: 3840)
        case .r2_7K:  return CGSize(width: 1440, height: 2560)
        case .r1080P: return CGSize(width: 1080, height: 1920)
        }
    }

    static func compositeLayout(for layout: RecordingLayout) -> CompositeBaker.Layout {
        switch layout {
        case .pictureInPicture:   return .pictureInPicture
        case .splitScreen:        return .splitHorizontal
        case .splitScreenVertical: return .splitVertical
        }
    }

    /// 左上原点坐标系下主画面 / 人像的目标矩形（直接复用 CompositeBaker 的布局几何）。
    static func layoutRects(layout: RecordingLayout, frame: PiPFrameStyle = .classic, canvas: CGSize,
                            pipCorner: DualPreviewContainer.PiPCorner = .topRight,
                            pipAnchor: CGPoint? = nil) -> (main: CGRect, overlay: CGRect?) {
        CompositeBaker.layoutRects(for: compositeLayout(for: layout), frame: frame, canvas: canvas,
                                   pipCorner: pipCorner, pipAnchor: pipAnchor)
    }

    private static let renderContext: CIContext = CIContext(options: nil)

    private static func normalized(_ buffer: CVPixelBuffer) -> CIImage {
        let ci = CIImage(cvPixelBuffer: buffer)
        let origin = ci.extent.origin
        if origin.x != 0 || origin.y != 0 {
            return ci.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
        }
        return ci
    }

    /// 合成一帧照片。应在 videoProcessingQueue 上调用，避免与实时美颜管线并发访问同一个
    /// BeautyFilterManager。传入的 pixelBuffer 需在调用期间保持存活。
    static func renderPhoto(
        rear: CVPixelBuffer,
        selfie: CVPixelBuffer,
        layout: RecordingLayout,
        swapped: Bool,
        canvas: CGSize,
        applyEffects: Bool,
        beautySettings: BeautyFilterManager.Settings,
        beauty: BeautyFilterManager,
        watermark: CompositeBaker.Watermark?,
        showBranding: Bool,
        frame: PiPFrameStyle = .classic,
        frameColor: PiPFrameColor = .original,
        pipCorner: DualPreviewContainer.PiPCorner = .topRight,
        pipAnchor: CGPoint? = nil
    ) -> CGImage? {
        guard canvas.width >= 1, canvas.height >= 1 else { return nil }

        // 两路数据输出的连接均已设为竖屏直立（自拍路镜像），缓冲直接可用。
        let rearImage = normalized(rear)
        var selfieImage = normalized(selfie)

        if applyEffects {
            // processImageForExport 会改写共享实例的设置，结束后恢复，避免影响实时预览。
            let previous = beauty.currentSettings()
            selfieImage = beauty.processImageForExport(selfieImage, settings: beautySettings)
            beauty.updateSettings(previous)
        }

        let mainImage = swapped ? selfieImage : rearImage
        let overlayImage = swapped ? rearImage : selfieImage
        let composite = CompositeBaker.buildComposite(
            main: mainImage,
            overlay: overlayImage,
            layout: compositeLayout(for: layout),
            frame: frame,
            frameColor: frameColor,
            canvas: canvas,
            pipCorner: pipCorner,
            pipAnchor: pipAnchor
        )

        let width = Int(canvas.width.rounded())
        let height = Int(canvas.height.rounded())
        guard let flat = renderContext.createCGImage(
            composite, from: CGRect(x: 0, y: 0, width: width, height: height)
        ) else { return nil }

        return finishImage(flat: flat, canvas: canvas, watermark: watermark, showBranding: showBranding)
    }

    /// Render a single-camera photo: optional effects + optional aspect-ratio crop + overlays.
    /// 应在 videoProcessingQueue 上调用，避免与实时美颜管线并发访问同一个 BeautyFilterManager。
    static func renderSinglePhoto(
        source: CVPixelBuffer,
        cropTemplate: AspectRatioTemplate,
        applyEffects: Bool,
        beautySettings: BeautyFilterManager.Settings,
        beauty: BeautyFilterManager,
        watermark: CompositeBaker.Watermark?,
        showBranding: Bool
    ) -> CGImage? {
        var image = normalized(source)
        if applyEffects {
            let previous = beauty.currentSettings()
            image = beauty.processImageForExport(image, settings: beautySettings)
            beauty.updateSettings(previous)
        }

        let extent = image.extent
        let sourceSize = extent.size
        guard sourceSize.width >= 1, sourceSize.height >= 1 else { return nil }

        if cropTemplate != .original {
            let rect = cropTemplate.cropRect(for: sourceSize)
            guard rect.width >= 1, rect.height >= 1 else { return nil }
            let ciRect = CGRect(
                x: extent.minX + rect.minX,
                y: extent.minY + (extent.height - rect.maxY),
                width: rect.width,
                height: rect.height
            )
            image = image.cropped(to: ciRect)
            image = image.transformed(by: CGAffineTransform(translationX: -ciRect.origin.x, y: -ciRect.origin.y))
        } else if extent.origin != .zero {
            image = image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        }

        let outExtent = image.extent
        let width = max(1, Int(outExtent.width.rounded()))
        let height = max(1, Int(outExtent.height.rounded()))
        guard let flat = renderContext.createCGImage(
            image, from: CGRect(x: 0, y: 0, width: width, height: height)
        ) else { return nil }

        let canvas = CGSize(width: width, height: height)
        return finishImage(flat: flat, canvas: canvas, watermark: watermark, showBranding: showBranding)
    }

    /// Draw the rendered frame into a CGContext and overlay watermark / free branding.
    private static func finishImage(
        flat: CGImage,
        canvas: CGSize,
        watermark: CompositeBaker.Watermark?,
        showBranding: Bool
    ) -> CGImage? {
        let width = Int(canvas.width.rounded())
        let height = Int(canvas.height.rounded())
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        ) else { return nil }

        // 先按默认的「左下原点」绘制照片本体（CGImage 会正向绘制）。
        ctx.draw(flat, in: CGRect(x: 0, y: 0, width: width, height: height))

        var watermarkText: String? = nil
        var watermarkPosition: WatermarkPosition = .bottomRight
        if let wm = watermark {
            let text = WatermarkRenderer.buildDisplayText(
                text: wm.text, showTime: wm.showTime, recordingStartTime: wm.startTime
            )
            if !text.isEmpty {
                watermarkText = text
                watermarkPosition = wm.position
            }
        }

        if watermarkText != nil || showBranding {
            // 翻转到「左上原点」，与视频合成的水印绘制保持同一坐标约定。
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            defer { UIGraphicsPopContext() }

            if let text = watermarkText {
                CompositeBaker.drawWatermarkText(
                    text,
                    position: watermarkPosition,
                    fontSize: max(canvas.width / 30, 20),
                    ctx: ctx,
                    canvas: canvas
                )
            }
            if showBranding {
                CompositeBaker.drawWatermarkText(
                    "DualView",
                    position: .bottomRight,
                    fontSize: max(canvas.width / 40, 16),
                    ctx: ctx,
                    canvas: canvas,
                    alpha: 0.4
                )
            }
        }
        ctx.flush()
        return ctx.makeImage()
    }

    /// 直接把 ISP 原始 JPEG 数据写入系统相册（保留 Display P3 / EXIF 方向，不经重编码）。
    static func savePhotoDataToLibrary(_ data: Data, completion: @escaping (Result<Void, Error>) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(.failure(SaveError.permissionDenied))
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            }) { success, error in
                if success {
                    completion(.success(()))
                } else {
                    completion(.failure(error ?? SaveError.saveFailed))
                }
            }
        }
    }

    /// 仅申请「添加照片」权限并把照片写入系统相册。
    static func saveToPhotoLibrary(_ image: CGImage, completion: @escaping (Result<Void, Error>) -> Void) {
        let uiImage = UIImage(cgImage: image)
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(.failure(SaveError.permissionDenied))
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: uiImage)
            }) { success, error in
                if success {
                    completion(.success(()))
                } else {
                    completion(.failure(error ?? SaveError.saveFailed))
                }
            }
        }
    }
}

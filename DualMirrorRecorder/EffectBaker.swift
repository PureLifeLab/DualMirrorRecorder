import Foundation
@preconcurrency import AVFoundation
import CoreImage
import UIKit

/// 把美颜 / 滤镜 / 字幕「烘」进已录制的视频文件。
///
/// 采用 AVAssetReader → CIImage(逐帧处理) → AVAssetWriter 手动管线，
/// 因为 AVAssetExportSession 无法提供逐帧 CoreImage 控制。音频直通拷贝。
///
/// 仅在录制结束后的导出阶段调用，非实时；运行在后台串行队列。
enum EffectBakerError: Error, LocalizedError {
    case noVideoTrack
    case readerFailed(String)
    case writerFailed(String)
    case rendererNotReady
    case timedOut

    var errorDescription: String? {
        switch self {
        case .noVideoTrack:      return "没有可处理的视频轨道"
        case .readerFailed(let r): return "读取失败: \(r)"
        case .writerFailed(let r): return "写入失败: \(r)"
        case .rendererNotReady:  return "渲染上下文未就绪"
        case .timedOut:          return "效果烘焙超时"
        }
    }
}

struct EffectBaker {

    /// 处理进度回调（0~1）
    typealias ProgressHandler = @Sendable (Double) -> Void

    /// 对输入视频逐帧烘入效果并写出到新文件。
    /// - Parameters:
    ///   - inputURL: 源视频（前置/美颜那一路）
    ///   - settings: 需要烘入的美颜/滤镜/背景快照
    ///   - captions: 需要烧录的字幕（可空）
    ///   - outputURL: 输出文件（.mov / .mp4）
    ///   - progress: 进度回调
    static func bake(
        inputURL: URL,
        settings: BeautyFilterManager.Settings,
        captions: [CaptionSegment],
        outputURL: URL,
        progress: @escaping ProgressHandler
    ) async throws -> URL {

        let asset = AVURLAsset(url: inputURL)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw EffectBakerError.noVideoTrack
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        // 与 CompositeBaker 同因：真机 AVAssetReader 的 BGRA 缓冲不带色彩附件，需从轨道
        // format description 读源色域（HLG）显式标注，否则烘焙成片整体发白。
        let sourceColorSpace = await CompositeBaker.sourceColorSpace(of: videoTrack)
        let assetDuration = try await asset.load(.duration)
        let timeRange = CMTimeRange(start: .zero, duration: assetDuration)

        // 计算 upright（应用变换后）尺寸，用于输出分辨率
        let uprightRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        var renderWidth = abs(Int(uprightRect.width))
        var renderHeight = abs(Int(uprightRect.height))
        // 偶数对齐（编码器要求）
        renderWidth = max(2, renderWidth - renderWidth % 2)
        renderHeight = max(2, renderHeight - renderHeight % 2)

        // MARK: Reader
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = timeRange
        // 不指定 width/height：reader 按轨道原始（未旋转）尺寸出帧，
        // 旋转交由 preferredTransform 在 CIImage 层完成，避免非等比拉伸。
        let videoSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: videoSettings)
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw EffectBakerError.readerFailed("无法添加视频输出")
        }
        reader.add(videoOutput)

        // 音频（可选）：按源轨真实格式读取 PCM，避免硬编码采样率/声道造成错配。
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        var audioOutput: AVAssetReaderTrackOutput?
        var audioParams = (sampleRate: 44100.0, channels: 1)
        if let audioTrack = audioTrack {
            let fds = try? await audioTrack.load(.formatDescriptions)
            audioParams = Self.audioFormat(from: fds ?? []) ?? audioParams
            let ao = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM
            ])
            if reader.canAdd(ao) {
                reader.add(ao)
                audioOutput = ao
            }
        }

        // MARK: Writer
        try? FileManager.default.removeItem(at: outputURL)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)

        let bitrate = estimateBitrate(width: renderWidth, height: renderHeight)
        let writerVideoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: renderWidth,
            AVVideoHeightKey: renderHeight,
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
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: writerVideoSettings)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = .identity   // 旋转已烘进像素
        guard writer.canAdd(videoInput) else {
            throw EffectBakerError.writerFailed("无法添加视频输入")
        }
        writer.add(videoInput)

        let pixelAdvisory: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: renderWidth,
            kCVPixelBufferHeightKey as String: renderHeight,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let pixelAdapter = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: pixelAdvisory
        )

        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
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

        // 导出专用美颜实例（避免与实时预览共享检测状态）
        let beauty = BeautyFilterManager()
        // 等待后台 configure 完成（ciContext 就绪）；超时直接失败，避免输出黑帧。
        guard await waitForWarmup(beauty) else {
            try? FileManager.default.removeItem(at: outputURL)
            throw EffectBakerError.rendererNotReady
        }
        // 该实例仅在下方单一串行 videoQueue 上访问，用受控容器传递给 @Sendable 回调。
        let renderer = ExportRendererBox(beauty)
        guard reader.startReading() else {
            let msg = reader.error?.localizedDescription ?? "未知"
            try? FileManager.default.removeItem(at: outputURL)
            throw EffectBakerError.readerFailed(msg)
        }
        guard writer.startWriting() else {
            let msg = writer.error?.localizedDescription ?? "未知"
            reader.cancelReading()
            try? FileManager.default.removeItem(at: outputURL)
            throw EffectBakerError.writerFailed(msg)
        }
        writer.startSession(atSourceTime: .zero)

        let totalSeconds = assetDuration.seconds
        let hasEffects = BeautyFilterManager.needsProcessing(settings)
        let hasCaptions = !captions.isEmpty

        let group = DispatchGroup()
        let videoQueue = DispatchQueue(label: "effectbaker.video")
        let audioQueue = DispatchQueue(label: "effectbaker.audio")
        let finishQueue = DispatchQueue(label: "effectbaker.finish")
        let runState = BakeRunState()

        // ---- 视频逐帧 ----
        group.enter()
        let videoPipeline = EffectVideoPipeline(
            videoInput: videoInput,
            reader: reader,
            videoOutput: videoOutput,
            pixelAdapter: pixelAdapter,
            group: group,
            runState: runState,
            renderer: renderer,
            settings: settings,
            preferredTransform: preferredTransform,
            sourceColorSpace: sourceColorSpace,
            hasEffects: hasEffects,
            hasCaptions: hasCaptions,
            captions: captions,
            renderWidth: renderWidth,
            renderHeight: renderHeight,
            totalSeconds: totalSeconds,
            progress: progress
        )
        videoInput.requestMediaDataWhenReady(on: videoQueue) {
            videoPipeline.run()
        }

        // ---- 音频直通 ----
        if let audioInput = audioInput, let audioOutput = audioOutput {
            group.enter()
            let audioPipeline = EffectAudioPipeline(
                audioInput: audioInput,
                audioOutput: audioOutput,
                reader: reader,
                group: group,
                runState: runState
            )
            audioInput.requestMediaDataWhenReady(on: audioQueue) {
                audioPipeline.run()
            }
        }

        // 等待视频（和音频）完成：用 continuation + 看门狗替代同步 group.wait()，避免永久挂死。
        let overallTimeout = max(60.0, min(totalSeconds * 3.0 + 60.0, 1800.0))
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            group.notify(queue: finishQueue) {
                if runState.claimCompletion() { cont.resume() }
            }
            finishQueue.asyncAfter(deadline: .now() + overallTimeout) {
                if runState.claimTimeout() { cont.resume() }
            }
        }

        if runState.timedOut {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            throw EffectBakerError.timedOut
        }
        if runState.appendFailed {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            throw EffectBakerError.writerFailed("写入帧失败")
        }

        // 结束会话，裁剪到实际视频时长
        let lastProcessedTime = runState.lastPTS()
        let endTime = CMTimeCompare(lastProcessedTime, .zero) == 0 ? assetDuration : lastProcessedTime
        writer.endSession(atSourceTime: endTime)

        let finishFlag = OnceFlag()
        let finishTimedOut = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            writer.finishWriting {
                if finishFlag.claim() { cont.resume(returning: false) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
                if finishFlag.claim() { cont.resume(returning: true) }
            }
        }
        if finishTimedOut || writer.status != .completed {
            if finishTimedOut { writer.cancelWriting() }
            let msg = writer.error?.localizedDescription ?? (finishTimedOut ? "结束写入超时" : "写入状态异常")
            try? FileManager.default.removeItem(at: outputURL)
            throw EffectBakerError.writerFailed(msg)
        }
        if reader.status == .failed {
            let msg = reader.error?.localizedDescription ?? "未知"
            try? FileManager.default.removeItem(at: outputURL)
            throw EffectBakerError.readerFailed(msg)
        }

        progress(1.0)
        return outputURL
    }

    // MARK: - Frame processing

    /// 把原始（未旋转）像素缓冲转换为直立、原点对齐的 CIImage。
    /// preferredTransform 定义在 Y 向下的 AVFoundation 坐标系，需换算到 CIImage 的 Y 向上坐标系，
    /// 否则竖屏素材会被多翻一次、成片倒立 180°。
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
            : ci.transformed(by: CompositeBaker.ciSpaceTransform(from: transform, bufferSize: size))
        // 旋转可能把原点推到负值或非零值，平移到 (0,0)
        let origin = oriented.extent.origin
        if origin.x != 0 || origin.y != 0 {
            return oriented.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
        }
        return oriented
    }

    /// 从 writer 的像素缓冲池申请一块输出缓冲。
    private static func allocateBuffer(from adapter: AVAssetWriterInputPixelBufferAdaptor) -> CVPixelBuffer? {
        guard let pool = adapter.pixelBufferPool else { return nil }
        var out: CVPixelBuffer? = nil
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        return status == kCVReturnSuccess ? out : nil
    }

    // MARK: - Caption burn-in

    /// 把当前时刻生效的字幕绘制进像素缓冲（居中底部，带描边保证可读）。
    private static func drawCaptions(
        seconds: Double,
        segments: [CaptionSegment],
        into buffer: CVPixelBuffer,
        size: CGSize
    ) {
        guard let seg = segments.first(where: { seconds >= $0.start && seconds < $0.end }),
              !seg.text.isEmpty else { return }

        let flags: CVPixelBufferLockFlags = []
        CVPixelBufferLockBaseAddress(buffer, flags)
        defer { CVPixelBufferUnlockBaseAddress(buffer, flags) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: base,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        ) else { return }

        // CGContext 原点在左下；文本按 UIKit 习惯绘制，翻转到顶部
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)

        // UIKit 文本绘制只作用于栈顶的 UIGraphics 上下文；不 push 会静默丢弃绘制。
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        let fontSize = max(18.0, size.width * 0.045)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let maxWidth = size.width * 0.9
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: style,
            .foregroundColor: UIColor.white
        ]
        let attr = NSAttributedString(string: seg.text, attributes: attributes)
        let bounds = attr.boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let textWidth = ceil(bounds.width)
        let textHeight = ceil(bounds.height)
        let x = (size.width - textWidth) / 2
        let y = size.height - textHeight - size.height * 0.08  // 距底部 8%

        // 描边（阴影 + 多次绘制）增强可读性
        ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3.0,
                      color: UIColor.black.withAlphaComponent(0.85).cgColor)
        attr.draw(with: CGRect(x: x, y: y, width: textWidth, height: textHeight),
                  options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)

        ctx.flush()
    }

    // MARK: - Helpers

    private static func estimateBitrate(width: Int, height: Int) -> Int {
        let pixels = width * height
        // ~0.1 bit/pixel/frame @30fps，落在常见 H.264/HEVC 合理区间
        let bps = Double(pixels) * 30.0 * 0.10
        return max(2_000_000, min(Int(bps), 24_000_000))
    }

    private static func waitForWarmup(_ beauty: BeautyFilterManager) async -> Bool {
        for _ in 0..<400 {
            if beauty.isWarmedUp { return true }
            try? await Task.sleep(nanoseconds: 25_000_000) // 25ms
        }
        return beauty.isWarmedUp
    }

    /// 从源音轨格式描述读取采样率/声道，用于音频重编码参数。
    private static func audioFormat(from formatDescriptions: [CMFormatDescription]) -> (sampleRate: Double, channels: Int)? {
        guard let desc = formatDescriptions.first,
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else { return nil }
        let asbd = asbdPtr.pointee
        let rate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 44100
        let ch = asbd.mChannelsPerFrame > 0 ? Int(asbd.mChannelsPerFrame) : 1
        return (rate, min(max(ch, 1), 2))
    }

    /// 视频逐帧管线：持有 AVAssetReader/Writer 等非 Sendable 对象，仅在单一串行 videoQueue 上运行。
    private final class EffectVideoPipeline: @unchecked Sendable {
        private let videoInput: AVAssetWriterInput
        private let reader: AVAssetReader
        private let videoOutput: AVAssetReaderTrackOutput
        private let pixelAdapter: AVAssetWriterInputPixelBufferAdaptor
        private let group: DispatchGroup
        private let runState: BakeRunState
        private let renderer: ExportRendererBox
        private let settings: BeautyFilterManager.Settings
        private let preferredTransform: CGAffineTransform
        private let sourceColorSpace: CGColorSpace?
        private let hasEffects: Bool
        private let hasCaptions: Bool
        private let captions: [CaptionSegment]
        private let renderWidth: Int
        private let renderHeight: Int
        private let totalSeconds: Double
        private let progress: ProgressHandler
        private var firstPTS: CMTime?
        private var videoDone = false

        init(
            videoInput: AVAssetWriterInput,
            reader: AVAssetReader,
            videoOutput: AVAssetReaderTrackOutput,
            pixelAdapter: AVAssetWriterInputPixelBufferAdaptor,
            group: DispatchGroup,
            runState: BakeRunState,
            renderer: ExportRendererBox,
            settings: BeautyFilterManager.Settings,
            preferredTransform: CGAffineTransform,
            sourceColorSpace: CGColorSpace?,
            hasEffects: Bool,
            hasCaptions: Bool,
            captions: [CaptionSegment],
            renderWidth: Int,
            renderHeight: Int,
            totalSeconds: Double,
            progress: @escaping ProgressHandler
        ) {
            self.videoInput = videoInput
            self.reader = reader
            self.videoOutput = videoOutput
            self.pixelAdapter = pixelAdapter
            self.group = group
            self.runState = runState
            self.renderer = renderer
            self.settings = settings
            self.preferredTransform = preferredTransform
            self.sourceColorSpace = sourceColorSpace
            self.hasEffects = hasEffects
            self.hasCaptions = hasCaptions
            self.captions = captions
            self.renderWidth = renderWidth
            self.renderHeight = renderHeight
            self.totalSeconds = totalSeconds
            self.progress = progress
        }

        func run() {
            while !videoDone, videoInput.isReadyForMoreMediaData {
                // 必须逐帧排空 autorelease 池：不排空则逐帧 CoreImage 中间产物在
                // 串行队列线程上累积，会涨到 Jetsam per-process-limit 杀进程。
                let keepGoing = autoreleasepool { step() }
                if !keepGoing { return }
            }
        }

        private func step() -> Bool {
            guard !runState.timedOut, reader.status == .reading,
                  let sample = videoOutput.copyNextSampleBuffer() else {
                finishVideo()
                return false
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if firstPTS == nil { firstPTS = pts }
            runState.recordLastPTS(pts)
            let seconds = CMTimeGetSeconds(pts - (firstPTS ?? .zero))

            guard let ib = CMSampleBufferGetImageBuffer(sample) else { return true }

            // 原始（未旋转）像素 → 应用 preferredTransform 得到直立 CIImage
            guard let upright = EffectBaker.uprightCIImage(from: ib, transform: preferredTransform,
                                                           sourceColorSpace: sourceColorSpace) else { return true }

            // 与 CompositeBaker 同因：合成/渲染前先物化成 sRGB，避免真机 HLG 源帧渲染不转换。
            let processed = renderer.manager.materializeForExport(
                hasEffects
                    ? renderer.manager.processImageForExport(upright, settings: settings)
                    : upright
            )

            guard let outPB = EffectBaker.allocateBuffer(from: pixelAdapter) else { return true }
            renderer.manager.renderForExport(processed, to: outPB)

            if hasCaptions {
                EffectBaker.drawCaptions(seconds: seconds, segments: captions,
                                         into: outPB, size: CGSize(width: renderWidth, height: renderHeight))
            }
            if !pixelAdapter.append(outPB, withPresentationTime: pts) {
                runState.markAppendFailed()
                finishVideo()
                return false
            }

            if totalSeconds > 0 {
                progress(min(1.0, seconds / totalSeconds))
            }
            return true
        }

        private func finishVideo() {
            videoDone = true
            videoInput.markAsFinished()
            group.leave()
        }
    }

    /// 音频直通管线：仅在单一串行 audioQueue 上运行。
    private final class EffectAudioPipeline: @unchecked Sendable {
        private let audioInput: AVAssetWriterInput
        private let audioOutput: AVAssetReaderTrackOutput
        private let reader: AVAssetReader
        private let group: DispatchGroup
        private let runState: BakeRunState
        private var audioDone = false

        init(
            audioInput: AVAssetWriterInput,
            audioOutput: AVAssetReaderTrackOutput,
            reader: AVAssetReader,
            group: DispatchGroup,
            runState: BakeRunState
        ) {
            self.audioInput = audioInput
            self.audioOutput = audioOutput
            self.reader = reader
            self.group = group
            self.runState = runState
        }

        func run() {
            while !audioDone, audioInput.isReadyForMoreMediaData {
                guard !runState.timedOut, reader.status == .reading,
                      let sample = audioOutput.copyNextSampleBuffer() else {
                    finishAudio()
                    return
                }
                if !audioInput.append(sample) {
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

    /// 受控传递导出渲染器：实例仅在单一串行队列上使用，因此标记 @unchecked Sendable。
    private final class ExportRendererBox: @unchecked Sendable {
        let manager: BeautyFilterManager
        init(_ manager: BeautyFilterManager) { self.manager = manager }
    }

    /// 跨队列共享的运行状态（video 队列写 lastPTS，finishQueue 读；看门狗与回调竞争领取 resume 权）。
    private final class BakeRunState: @unchecked Sendable {
        private let lock = NSLock()
        private var lastPTSValue = CMTime.zero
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

        func recordLastPTS(_ time: CMTime) {
            lock.lock(); lastPTSValue = time; lock.unlock()
        }

        func lastPTS() -> CMTime {
            lock.lock(); defer { lock.unlock() }
            return lastPTSValue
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

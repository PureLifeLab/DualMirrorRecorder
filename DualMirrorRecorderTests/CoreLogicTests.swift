import XCTest
import AVFoundation
import CoreGraphics
@testable import DualMirrorRecorder

/// 纯函数与几何计算回归测试：裁剪比例、水印文本、合成变换、缩放钳制、CI 坐标换算等。
final class CoreLogicTests: XCTestCase {

    // MARK: - AspectRatioTemplate.cropRect

    func testCropRectZeroSizeReturnsZero() {
        for template in AspectRatioTemplate.allCases {
            XCTAssertEqual(template.cropRect(for: .zero), .zero, "\(template) zero size")
            XCTAssertEqual(template.cropRect(for: CGSize(width: 0, height: 1080)), .zero, "\(template) zero width")
            XCTAssertEqual(template.cropRect(for: CGSize(width: 1920, height: 0)), .zero, "\(template) zero height")
        }
    }

    func testCropRectOriginalReturnsFullSize() {
        let size = CGSize(width: 1920, height: 1080)
        let rect = AspectRatioTemplate.original.cropRect(for: size)
        XCTAssertEqual(rect, CGRect(origin: .zero, size: size))
    }

    func testCropRectKnownCases() {
        // 16:9 video cropped to 9:16 -> height kept, width = h * 9/16 (even)
        let portrait = AspectRatioTemplate.r9_16.cropRect(for: CGSize(width: 1920, height: 1080))
        XCTAssertEqual(portrait.width, 606)
        XCTAssertEqual(portrait.height, 1080)
        XCTAssertEqual(portrait.minX, (1920 - 606) / 2)
        XCTAssertEqual(portrait.minY, 0)

        // 9:16 video cropped to 16:9 -> width kept, height = w * 9/16 (even)
        let landscape = AspectRatioTemplate.r16_9.cropRect(for: CGSize(width: 1080, height: 1920))
        XCTAssertEqual(landscape.width, 1080)
        XCTAssertEqual(landscape.height, 606)
        XCTAssertEqual(landscape.minX, 0)
        XCTAssertEqual(landscape.minY, (1920 - 606) / 2)

        // Square video cropped to 1:1 -> centered, full height
        let square = AspectRatioTemplate.r1_1.cropRect(for: CGSize(width: 1920, height: 1080))
        XCTAssertEqual(square, CGRect(x: 420, y: 0, width: 1080, height: 1080))

        // 4:5 target on a square input -> width cropped to 800, centered
        let fourFive = AspectRatioTemplate.r4_5.cropRect(for: CGSize(width: 1000, height: 1000))
        XCTAssertEqual(fourFive, CGRect(x: 100, y: 0, width: 800, height: 1000))
    }

    func testCropRectInvariantsForAllTemplates() {
        let inputs = [
            CGSize(width: 3840, height: 2160),
            CGSize(width: 2160, height: 3840),
            CGSize(width: 1920, height: 1080),
            CGSize(width: 1080, height: 1920),
            CGSize(width: 1001, height: 1001),
            CGSize(width: 1441, height: 1081)
        ]
        for size in inputs {
            for template in AspectRatioTemplate.allCases {
                let rect = template.cropRect(for: size)
                XCTAssertGreaterThan(rect.width, 0, "\(template) on \(size)")
                XCTAssertGreaterThan(rect.height, 0, "\(template) on \(size)")
                XCTAssertLessThanOrEqual(rect.minX, size.width - rect.width + 0.001, "\(template) on \(size)")
                XCTAssertLessThanOrEqual(rect.minY, size.height - rect.height + 0.001, "\(template) on \(size)")
                // `.original` keeps the source dimensions untouched (odd sizes included);
                // only fixed-ratio templates normalize to even pixel counts for encoders.
                if template != .original {
                    XCTAssertEqual(rect.width.truncatingRemainder(dividingBy: 2), 0, "odd width for \(template) on \(size)")
                    XCTAssertEqual(rect.height.truncatingRemainder(dividingBy: 2), 0, "odd height for \(template) on \(size)")
                }
                XCTAssertFalse(rect.width.isNaN || rect.height.isNaN)
                if let ratio = template.ratio {
                    XCTAssertEqual(rect.width / rect.height, ratio, accuracy: 0.01, "\(template) on \(size)")
                } else {
                    XCTAssertEqual(rect.size, size, "original template on \(size)")
                }
            }
        }
    }

    // MARK: - CompositeBaker.ciSpaceTransform

    func testCISpaceTransformIdentityIsIdentity() {
        let size = CGSize(width: 100, height: 200)
        let t = CompositeBaker.ciSpaceTransform(from: .identity, bufferSize: size)
        XCTAssertEqual(t.a, 1, accuracy: 1e-9)
        XCTAssertEqual(t.b, 0, accuracy: 1e-9)
        XCTAssertEqual(t.c, 0, accuracy: 1e-9)
        XCTAssertEqual(t.d, 1, accuracy: 1e-9)
        XCTAssertEqual(t.tx, 0, accuracy: 1e-9)
        XCTAssertEqual(t.ty, 0, accuracy: 1e-9)
    }

    func testCISpaceTransformMatchesDisplaySizeForRotations() {
        let size = CGSize(width: 100, height: 200)
        let rotations: [CGFloat] = [.pi / 2, -.pi / 2, .pi]
        for angle in rotations {
            let preferred = CGAffineTransform(rotationAngle: angle)
            let displayRect = CGRect(origin: .zero, size: size).applying(preferred)
            let t = CompositeBaker.ciSpaceTransform(from: preferred, bufferSize: size)
            let mapped = CGRect(origin: .zero, size: size).applying(t)
            XCTAssertEqual(abs(mapped.width), abs(displayRect.width), accuracy: 1e-6, "angle \(angle)")
            XCTAssertEqual(abs(mapped.height), abs(displayRect.height), accuracy: 1e-6, "angle \(angle)")
            XCTAssertTrue(t.isFiniteFixture, "transform should not contain NaN/inf for angle \(angle)")
        }
    }

    // MARK: - VideoCompositor.fillTransform

    func testFillTransformGuardsDegenerateSizes() {
        let compositor = VideoCompositor()
        let source = CGAffineTransform(rotationAngle: .pi / 2)
        let target = CGRect(x: 0, y: 0, width: 1080, height: 1920)

        XCTAssertEqual(
            compositor.fillTransform(naturalSize: .zero, sourceTransform: source, actualSize: .zero, targetRect: target),
            source
        )
        XCTAssertEqual(
            compositor.fillTransform(
                naturalSize: CGSize(width: 1920, height: 1080), sourceTransform: source,
                actualSize: CGSize(width: 1920, height: 0), targetRect: target
            ),
            source
        )
        XCTAssertEqual(
            compositor.fillTransform(
                naturalSize: CGSize(width: 1920, height: 1080), sourceTransform: source,
                actualSize: CGSize(width: 1920, height: 1080), targetRect: .zero
            ),
            source
        )
    }

    func testFillTransformCentersAndFillsTarget() {
        let compositor = VideoCompositor()
        let actual = CGSize(width: 1920, height: 1080)
        let target = CGRect(x: 0, y: 0, width: 1080, height: 1920)

        let t = compositor.fillTransform(
            naturalSize: actual, sourceTransform: .identity, actualSize: actual, targetRect: target
        )
        let mapped = CGRect(origin: .zero, size: actual).applying(t)

        // Aspect fill: scale = max(1080/1920, 1920/1080) = 16/9
        XCTAssertEqual(mapped.width, 1920 * 16.0 / 9.0, accuracy: 0.01)
        XCTAssertEqual(mapped.height, 1920, accuracy: 0.01)
        // Centered horizontally, flush vertically
        XCTAssertEqual(mapped.midX, target.midX, accuracy: 0.01)
        XCTAssertEqual(mapped.midY, target.midY, accuracy: 0.01)
    }

    func testFillTransformTargetRectOffset() {
        let compositor = VideoCompositor()
        let actual = CGSize(width: 100, height: 100)
        let target = CGRect(x: 540, y: 0, width: 540, height: 1920)

        let t = compositor.fillTransform(
            naturalSize: actual, sourceTransform: .identity, actualSize: actual, targetRect: target
        )
        let mapped = CGRect(origin: .zero, size: actual).applying(t)

        XCTAssertEqual(mapped.midX, target.midX, accuracy: 0.01)
        XCTAssertEqual(mapped.midY, target.midY, accuracy: 0.01)
        XCTAssertEqual(mapped.height, 1920, accuracy: 0.01)
        XCTAssertEqual(mapped.width, 1920, accuracy: 0.01)
    }

    // MARK: - CameraManager.clampZoom

    func testClampZoom() {
        XCTAssertEqual(CameraManager.clampZoom(0.5, max: 10), 1.0)
        XCTAssertEqual(CameraManager.clampZoom(1.0, max: 10), 1.0)
        XCTAssertEqual(CameraManager.clampZoom(3.5, max: 10), 3.5)
        XCTAssertEqual(CameraManager.clampZoom(10, max: 10), 10.0)
        XCTAssertEqual(CameraManager.clampZoom(15, max: 10), 10.0)
        XCTAssertEqual(CameraManager.clampZoom(.nan, max: 10), 1.0)
        XCTAssertEqual(CameraManager.clampZoom(.infinity, max: 10), 1.0)
        XCTAssertEqual(CameraManager.clampZoom(-3, max: 10), 1.0)
        // Degenerate max below 1 must still produce a usable lower bound of 1
        XCTAssertEqual(CameraManager.clampZoom(5, max: 0.5), 1.0)
    }

    // MARK: - WatermarkRenderer

    func testWatermarkBuildDisplayText() {
        XCTAssertEqual(WatermarkRenderer.buildDisplayText(text: "", showTime: false), "")
        XCTAssertEqual(WatermarkRenderer.buildDisplayText(text: "Hello", showTime: false), "Hello")

        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 25
        comps.hour = 9
        comps.minute = 5
        comps.second = 7
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let date = cal.date(from: comps)!

        XCTAssertEqual(
            WatermarkRenderer.buildDisplayText(text: "Cam", showTime: true, recordingStartTime: date),
            "Cam | 2026-12-25 09:05:07"
        )
        XCTAssertEqual(
            WatermarkRenderer.buildDisplayText(text: "", showTime: true, recordingStartTime: date),
            "2026-12-25 09:05:07"
        )
    }

    @MainActor
    func testPreviewWatermarkLayerBasics() {
        let layer = WatermarkRenderer.createPreviewWatermarkLayer(
            text: "DualView",
            showTime: false,
            position: .topLeft,
            containerSize: CGSize(width: 400, height: 800)
        )
        XCTAssertEqual(layer.string as? String, "DualView")
        XCTAssertEqual(layer.alignmentMode, .natural)
        XCTAssertGreaterThan(layer.contentsScale, 0)
        XCTAssertGreaterThan(layer.frame.width, 0)
        XCTAssertEqual(layer.frame.minX, 12, accuracy: 0.01)
        XCTAssertEqual(layer.frame.minY, 12, accuracy: 0.01)
        XCTAssertLessThanOrEqual(layer.frame.maxX, 400)
    }

    func testWatermarkPositionsCount() {
        XCTAssertEqual(WatermarkPosition.allCases.count, 4)
    }

    // MARK: - CaptionLanguage

    func testCaptionLanguageResolvedLocale() {
        XCTAssertEqual(CaptionLanguage.auto.resolvedLocaleIdentifier(systemPreferred: "zh-Hant-TW"), "zh-Hant-TW")
        XCTAssertEqual(CaptionLanguage.zh.resolvedLocaleIdentifier(systemPreferred: "en-US"), "zh-CN")
        XCTAssertEqual(CaptionLanguage.en.resolvedLocaleIdentifier(systemPreferred: "zh-CN"), "en-US")
    }

    // MARK: - Video settings enums

    func testVideoSettingsEnums() {
        XCTAssertEqual(VideoResolution.r4K.dimensions.width, 3840)
        XCTAssertEqual(VideoResolution.r4K.dimensions.height, 2160)
        XCTAssertEqual(VideoResolution.r1080P.dimensions.width, 1920)
        XCTAssertEqual(VideoFrameRate.allCases.map(\.rawValue), [24, 30, 60])
        XCTAssertEqual(VideoCodec.h264.avCodecType, .h264)
        XCTAssertEqual(VideoCodec.h265.avCodecType, .hevc)
        XCTAssertGreaterThan(VideoBitrate.high.bitrate, VideoBitrate.medium.bitrate)
        XCTAssertGreaterThan(VideoBitrate.medium.bitrate, VideoBitrate.low.bitrate)
    }

    // MARK: - CompositeBaker.OverlayFrameSequencer

    /// 以 1/30 秒为步进构造人像帧读取闭包，返回 (frameID, next 调用次数计数器)。
    private func makeOverlayFeed(
        count: Int,
        startTick: Int64 = 0,
        stepTick: Int64 = 1
    ) -> (next: () -> (frame: Int, pts: CMTime)?, calls: () -> Int) {
        var index = 0
        var calls = 0
        let next: () -> (frame: Int, pts: CMTime)? = {
            calls += 1
            guard index < count else { return nil }
            let frame = index
            let tick = startTick + Int64(index) * stepTick
            index += 1
            return (frame: frame, pts: CMTime(value: tick, timescale: 30))
        }
        return (next, { calls })
    }

    private func mainTime(_ tick: Int64) -> CMTime {
        CMTime(value: tick, timescale: 30)
    }

    /// 回归：主/副同为 30fps 时，人像必须逐帧推进，不得定格在某一帧。
    func testOverlaySequencerAdvancesEveryMainFrame() {
        var seq = CompositeBaker.OverlayFrameSequencer<Int>()
        let feed = makeOverlayFeed(count: 30)
        var held: [Int?] = []
        for i in 0..<8 {
            seq.advance(mainTime: mainTime(Int64(i)), next: feed.next)
            held.append(seq.held?.frame)
        }
        XCTAssertEqual(held, [0, 1, 2, 3, 4, 5, 6, 7])
    }

    /// 副路帧率高于主路（60fps vs 30fps）：每次主帧推进应取不晚于主时间的最近一帧（丢帧但不定格）。
    func testOverlaySequencerDropsFramesWhenOverlayIsFaster() {
        var seq = CompositeBaker.OverlayFrameSequencer<Int>()
        // 60fps：帧号 k 的 PTS = (k/60)s = k/2 个 1/30 tick；用 timescale 60 构造。
        var index = 0
        let count = 40
        let next: () -> (frame: Int, pts: CMTime)? = {
            guard index < count else { return nil }
            defer { index += 1 }
            return (frame: index, pts: CMTime(value: Int64(index), timescale: 60))
        }
        var held: [Int?] = []
        for i in 0..<4 {
            seq.advance(mainTime: mainTime(Int64(i)), next: next)
            held.append(seq.held?.frame)
        }
        XCTAssertEqual(held, [0, 2, 4, 6])
    }

    /// 副路帧率低于主路（15fps vs 30fps）：主帧间应保持上一帧，新帧到点后切换。
    func testOverlaySequencerHoldsFrameWhenOverlayIsSlower() {
        var seq = CompositeBaker.OverlayFrameSequencer<Int>()
        // 15fps：帧号 k 的 PTS = (k/15)s = 2k 个 1/30 tick。
        var index = 0
        let count = 10
        let next: () -> (frame: Int, pts: CMTime)? = {
            guard index < count else { return nil }
            defer { index += 1 }
            return (frame: index, pts: CMTime(value: Int64(2 * index), timescale: 30))
        }
        var held: [Int?] = []
        for i in 0..<5 {
            seq.advance(mainTime: mainTime(Int64(i)), next: next)
            held.append(seq.held?.frame)
        }
        XCTAssertEqual(held, [0, 0, 1, 1, 2])
    }

    /// 两路文件起始 PTS 不同（人像首帧 PTS 晚 5 tick）：归一化后仍应逐帧对齐，而非长时间停在首帧。
    func testOverlaySequencerNormalizesStartOffset() {
        var seq = CompositeBaker.OverlayFrameSequencer<Int>()
        let feed = makeOverlayFeed(count: 10, startTick: 5)
        var held: [Int?] = []
        for i in 0..<4 {
            seq.advance(mainTime: mainTime(Int64(i)), next: feed.next)
            held.append(seq.held?.frame)
        }
        XCTAssertEqual(held, [0, 1, 2, 3])
    }

    /// 人像帧耗尽后保持最后一帧，且不再反复调用 next 拉取。
    func testOverlaySequencerHoldsLastFrameAfterExhaustion() {
        var seq = CompositeBaker.OverlayFrameSequencer<Int>()
        let feed = makeOverlayFeed(count: 3)
        var held: [Int?] = []
        for i in 0..<8 {
            seq.advance(mainTime: mainTime(Int64(i)), next: feed.next)
            held.append(seq.held?.frame)
        }
        XCTAssertEqual(held, [0, 1, 2, 2, 2, 2, 2, 2])
        // 3 次成功读取 + 1 次返回 nil 的耗尽探测，此后不应再调用。
        XCTAssertEqual(feed.calls(), 4)
    }

    /// 主画面时间前跳（如暂停/恢复后的 PTS 间断）：应一次追到不晚于当前主时间的最近帧。
    func testOverlaySequencerCatchesUpAfterMainTimeJump() {
        var seq = CompositeBaker.OverlayFrameSequencer<Int>()
        let feed = makeOverlayFeed(count: 30)
        seq.advance(mainTime: mainTime(0), next: feed.next)
        XCTAssertEqual(seq.held?.frame, 0)
        seq.advance(mainTime: mainTime(9), next: feed.next)
        XCTAssertEqual(seq.held?.frame, 9)
        seq.advance(mainTime: mainTime(10), next: feed.next)
        XCTAssertEqual(seq.held?.frame, 10)
    }

    /// 人像一路没有任何可解码帧时不崩溃，held 保持 nil（成片退化为仅主画面）。
    func testOverlaySequencerHandlesEmptyOverlay() {
        var seq = CompositeBaker.OverlayFrameSequencer<Int>()
        var calls = 0
        let next: () -> (frame: Int, pts: CMTime)? = {
            calls += 1
            return nil
        }
        for i in 0..<5 {
            seq.advance(mainTime: mainTime(Int64(i)), next: next)
            XCTAssertNil(seq.held?.frame)
        }
        XCTAssertEqual(calls, 1)
    }

    // MARK: - CompositeBaker.compose 端到端（两路人像不得定格）

    /// 合成素材写入状态（跨 requestMediaDataWhenReady 回调共享）。
    private final class SyntheticWriterState: @unchecked Sendable {
        var index = 0
        var failed = false
        var failureReason = ""
    }

    /// 生成一条纯灰逐帧变化的 H.264 小视频，帧 k 的灰度由 grayForFrame(k) 决定。
    private func makeSyntheticVideo(
        at url: URL,
        width: Int = 160,
        height: Int = 90,
        frameCount: Int = 30,
        fps: Int32 = 30,
        grayForFrame: @escaping (Int) -> UInt8
    ) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 800_000,
                AVVideoMaxKeyFrameIntervalKey: 1
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let bufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input, sourcePixelBufferAttributes: bufferAttrs
        )
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let state = SyntheticWriterState()
        let queue = DispatchQueue(label: "test.synthetic.video")
        let done = DispatchSemaphore(value: 0)
        input.requestMediaDataWhenReady(on: queue) {
            while input.isReadyForMoreMediaData, state.index < frameCount, !state.failed {
                let g = grayForFrame(state.index)
                var pb: CVPixelBuffer?
                let status = CVPixelBufferCreate(
                    kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                    [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &pb
                )
                guard status == kCVReturnSuccess, let buffer = pb else {
                    state.failed = true
                    state.failureReason = "CVPixelBufferCreate status=\(status)"
                    break
                }
                CVPixelBufferLockBaseAddress(buffer, [])
                guard let base = CVPixelBufferGetBaseAddress(buffer) else {
                    CVPixelBufferUnlockBaseAddress(buffer, [])
                    state.failed = true
                    state.failureReason = "CVPixelBufferGetBaseAddress 为 nil"
                    break
                }
                let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                for y in 0..<height {
                    for x in 0..<width {
                        let o = y * bytesPerRow + x * 4
                        ptr[o] = g; ptr[o + 1] = g; ptr[o + 2] = g; ptr[o + 3] = 255
                    }
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                let pts = CMTime(value: Int64(state.index), timescale: fps)
                if !adaptor.append(buffer, withPresentationTime: pts) {
                    state.failed = true
                    state.failureReason = "append 失败 index=\(state.index) writer.status=\(writer.status.rawValue) err=\(String(describing: writer.error))"
                    break
                }
                state.index += 1
            }
            if state.index >= frameCount || state.failed {
                input.markAsFinished()
                done.signal()
            }
        }

        XCTAssertEqual(done.wait(timeout: .now() + 30), .success, "写入测试素材超时")
        XCTAssertFalse(state.failed, "写入测试素材失败：\(state.failureReason)")
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        XCTAssertEqual(finished.wait(timeout: .now() + 30), .success, "结束测试素材写入超时")
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
    }

    /// 读取 CGImage 中 (centerX, centerY) 附近 5×5 区域的平均亮度（0–255）。
    private func meanGray(of image: CGImage, centerX: Int, centerY: Int) -> Double {
        let w = image.width
        let h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: colorSpace, bitmapInfo: info
            ) else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var sum = 0.0
        var n = 0.0
        for dy in -2...2 {
            for dx in -2...2 {
                let x = min(max(centerX + dx, 0), w - 1)
                let y = min(max(centerY + dy, 0), h - 1)
                let o = (y * w + x) * 4
                sum += (Double(buf[o]) + Double(buf[o + 1]) + Double(buf[o + 2])) / 3.0
                n += 1
            }
        }
        return sum / n
    }

    /// 端到端回归：左右分屏合成后，左半（主画面）与右半（人像）都必须随帧变化。
    /// 修复前人像定格在第 2 帧，右半亮度恒定，本用例会失败。
    func testCompositeComposeAdvancesBothStreams() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("composite-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainURL = dir.appendingPathComponent("main.mov")
        let overlayURL = dir.appendingPathComponent("overlay.mov")
        let outputURL = dir.appendingPathComponent("out.mp4")

        let frameCount = 30
        // 主画面 20 → 223 递增；人像 230 → 27 递减。两路都逐帧变化且方向相反，便于分辨。
        try makeSyntheticVideo(at: mainURL, frameCount: frameCount) { UInt8(clamping: 20 + 7 * $0) }
        try makeSyntheticVideo(at: overlayURL, frameCount: frameCount) { UInt8(clamping: 230 - 7 * $0) }

        let out = try await CompositeBaker.compose(
            mainURL: mainURL,
            overlayURL: overlayURL,
            layout: .splitHorizontal,
            outputSize: CGSize(width: 320, height: 180),
            settings: BeautyFilterManager.Settings(),
            applyEffects: false,
            captions: [],
            watermark: nil,
            showBranding: false,
            outputURL: outputURL,
            progress: { _ in }
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))

        let asset = AVURLAsset(url: out)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 1.0, accuracy: 0.15, "成片时长应约 1s")

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let sampledFrames = [3, 10, 18, 25]
        var leftValues: [Double] = []
        var rightValues: [Double] = []
        for k in sampledFrames {
            // 落在第 k 帧正中的时刻：(k + 0.5) / 30 s
            let t = CMTime(value: Int64(k) * 2 + 1, timescale: 60)
            let (image, actual) = try await generator.image(at: t)
            let actualFrame = min(frameCount - 1, max(0, Int((actual.seconds * 30).rounded())))
            let w = image.width
            let h = image.height
            let left = meanGray(of: image, centerX: w / 4, centerY: h / 2)
            let right = meanGray(of: image, centerX: w * 3 / 4, centerY: h / 2)
            leftValues.append(left)
            rightValues.append(right)

            let expectedMain = Double(20 + 7 * actualFrame)
            let expectedOverlay = Double(230 - 7 * actualFrame)
            // H.264 编解码与渲染管线的色彩空间往返会带来系统性偏亮（实测最大 ~22），用宽容差；
            // 若人像定格，偏差会达到 50 以上（固定在第 2 帧 223 附近），仍会被拦下。
            XCTAssertEqual(left, expectedMain, accuracy: 30, "第 \(actualFrame) 帧左半（主画面）亮度不符")
            XCTAssertEqual(right, expectedOverlay, accuracy: 30, "第 \(actualFrame) 帧右半（人像）亮度不符：疑定格")
        }
        for i in 1..<sampledFrames.count {
            XCTAssertGreaterThan(leftValues[i], leftValues[i - 1] + 20, "左半主画面应随帧变化")
            XCTAssertLessThan(rightValues[i], rightValues[i - 1] - 20, "右半人像应随帧变化（回归：旧实现定格）")
        }
    }

    // MARK: - PhotoComposer（双摄拍照）

    func testPhotoComposerOutputSizeMatchesVideoResolutions() {
        XCTAssertEqual(PhotoComposer.outputSize(for: .r1080P), CGSize(width: 1080, height: 1920))
        XCTAssertEqual(PhotoComposer.outputSize(for: .r2_7K), CGSize(width: 1440, height: 2560))
        XCTAssertEqual(PhotoComposer.outputSize(for: .r4K), CGSize(width: 2160, height: 3840))
    }

    func testPhotoComposerLayoutMappingMatchesRecordingLayout() {
        XCTAssertTrue(PhotoComposer.compositeLayout(for: .pictureInPicture) == .pictureInPicture)
        XCTAssertTrue(PhotoComposer.compositeLayout(for: .splitScreen) == .splitHorizontal)
        XCTAssertTrue(PhotoComposer.compositeLayout(for: .splitScreenVertical) == .splitVertical)
    }

    func testPhotoComposerLayoutRectsMatchVideoCompositeGeometry() throws {
        let canvas = CGSize(width: 1080, height: 1920)

        let pip = PhotoComposer.layoutRects(layout: .pictureInPicture, canvas: canvas)
        XCTAssertEqual(pip.main, CGRect(origin: .zero, size: canvas))
        let pipOverlay = try XCTUnwrap(pip.overlay)
        XCTAssertEqual(pipOverlay.width, 324, accuracy: 0.001)
        XCTAssertEqual(pipOverlay.height, 576, accuracy: 0.001)
        XCTAssertEqual(pipOverlay.minX, 1080 - 324 - 20, accuracy: 0.001)
        XCTAssertEqual(pipOverlay.minY, 20, accuracy: 0.001)

        let horizontal = PhotoComposer.layoutRects(layout: .splitScreen, canvas: canvas)
        XCTAssertEqual(horizontal.main, CGRect(x: 0, y: 0, width: 540, height: 1920))
        XCTAssertEqual(horizontal.overlay, CGRect(x: 540, y: 0, width: 540, height: 1920))

        let vertical = PhotoComposer.layoutRects(layout: .splitScreenVertical, canvas: canvas)
        XCTAssertEqual(vertical.main, CGRect(x: 0, y: 960, width: 1080, height: 960))
        XCTAssertEqual(vertical.overlay, CGRect(x: 0, y: 0, width: 1080, height: 960))
    }

    func testPhotoComposerRendersBothCamerasByLayout() throws {
        // 后置纯红、自拍纯蓝（BGRA 排列）。
        let rear = try makeSolidPixelBuffer(width: 64, height: 64, b: 0, g: 0, r: 255)
        let selfie = try makeSolidPixelBuffer(width: 64, height: 64, b: 255, g: 0, r: 0)
        let canvas = CGSize(width: 108, height: 192)

        func render(layout: RecordingLayout, swapped: Bool) throws -> CGImage {
            try XCTUnwrap(PhotoComposer.renderPhoto(
                rear: rear,
                selfie: selfie,
                layout: layout,
                swapped: swapped,
                canvas: canvas,
                applyEffects: false,
                beautySettings: BeautyFilterManager.Settings(),
                beauty: BeautyFilterManager(),
                watermark: nil,
                showBranding: false
            ))
        }

        // 左右分屏：不交换 → 左半红（后置主画面），右半蓝（自拍）
        let horizontal = try render(layout: .splitScreen, swapped: false)
        XCTAssertEqual(horizontal.width, 108)
        XCTAssertEqual(horizontal.height, 192)
        let hLeft = rgb(of: horizontal, x: 20, y: 96)
        let hRight = rgb(of: horizontal, x: 88, y: 96)
        XCTAssertGreaterThan(hLeft.r, 200, "左半应为后置主画面（红）")
        XCTAssertLessThan(hLeft.b, 60)
        XCTAssertGreaterThan(hRight.b, 200, "右半应为自拍画面（蓝）")
        XCTAssertLessThan(hRight.r, 60)

        // 交换机位 → 左半变蓝（自拍成为主画面），右半变红
        let swapped = try render(layout: .splitScreen, swapped: true)
        let sLeft = rgb(of: swapped, x: 20, y: 96)
        let sRight = rgb(of: swapped, x: 88, y: 96)
        XCTAssertGreaterThan(sLeft.b, 200, "交换后左半应为主画面（自拍，蓝）")
        XCTAssertGreaterThan(sRight.r, 200, "交换后右半应为后置（红）")

        // 画中画：右上角小窗为自拍（蓝），其余区域为后置主画面（红）
        let pip = try render(layout: .pictureInPicture, swapped: false)
        let pipOverlay = rgb(of: pip, x: 80, y: 44)
        XCTAssertGreaterThan(pipOverlay.b, 200, "右上角小窗应为自拍画面（蓝）")
        let pipMain = rgb(of: pip, x: 20, y: 150)
        XCTAssertGreaterThan(pipMain.r, 200, "主区域应为后置主画面（红）")

        // 上下分屏：上半自拍（蓝），下半后置主画面（红）
        let vertical = try render(layout: .splitScreenVertical, swapped: false)
        let vTop = rgb(of: vertical, x: 54, y: 48)
        let vBottom = rgb(of: vertical, x: 54, y: 144)
        XCTAssertGreaterThan(vTop.b, 200, "上半应为自拍画面（蓝）")
        XCTAssertGreaterThan(vBottom.r, 200, "下半应为后置主画面（红）")
    }

    /// 生成一张纯色 BGRA 像素缓冲。
    private func makeSolidPixelBuffer(width: Int, height: Int, b: UInt8, g: UInt8, r: UInt8) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &pb
        )
        let buffer = try XCTUnwrap(pb, "CVPixelBufferCreate status=\(status)")
        XCTAssertEqual(status, kCVReturnSuccess)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let o = y * bytesPerRow + x * 4
                ptr[o] = b; ptr[o + 1] = g; ptr[o + 2] = r; ptr[o + 3] = 255
            }
        }
        return buffer
    }

    // MARK: - Beauty defaults & preset Pro gating

    func testBeautyDefaultsAreEnabledAndModerate() {
        XCTAssertTrue(BeautyFilterManager.defaultBeautyEnabled)
        XCTAssertEqual(BeautyFilterManager.defaultBeautyIntensity, 0.4, accuracy: 0.0001)
        // 默认强度必须与设置页 Slider 的 step: 0.1 对齐，避免首次打开显示非整十百分比。
        let scaled = BeautyFilterManager.defaultBeautyIntensity * 10
        XCTAssertEqual(scaled, scaled.rounded(), accuracy: 0.0001)
    }

    func testNeedsProcessingReflectsBeautyAndProItems() {
        XCTAssertFalse(BeautyFilterManager.needsProcessing(BeautyFilterManager.Settings()))
        XCTAssertTrue(BeautyFilterManager.needsProcessing(
            BeautyFilterManager.Settings(beautyEnabled: true, beautyIntensity: 0.4)
        ))

        var filter = BeautyFilterManager.Settings()
        filter.filterEnabled = true
        XCTAssertTrue(BeautyFilterManager.needsProcessing(filter))

        var retouch = BeautyFilterManager.Settings()
        retouch.eyeBrightenEnabled = true
        XCTAssertTrue(BeautyFilterManager.needsProcessing(retouch))

        var background = BeautyFilterManager.Settings()
        background.backgroundMode = .blur
        XCTAssertTrue(BeautyFilterManager.needsProcessing(background))
    }

    func testRecordingPresetDefaultsEnableBasicBeautyWithoutProRequirement() {
        let preset = RecordingPreset(
            name: "free",
            resolution: .r1080P,
            frameRate: .fps30,
            codec: .h264,
            bitrate: .medium,
            stabilizeVideo: false,
            showWatermark: false,
            watermarkText: ""
        )
        XCTAssertTrue(preset.beautyEnabled)
        XCTAssertEqual(preset.beautyIntensity, BeautyFilterManager.defaultBeautyIntensity, accuracy: 0.0001)
        // 仅启用基础美颜的预设不应再要求 Pro。
        XCTAssertFalse(preset.requiresPro)

        let filterPreset = RecordingPreset(name: "filter", stabilizeVideo: false, naturalFilterEnabled: true)
        XCTAssertTrue(filterPreset.requiresPro)
    }

    // MARK: - Test-build Pro unlock

    @MainActor
    func testTestBuildUnlockEnvironmentInDebug() {
        // 单测以 Debug 配置运行，应视为测试构建并允许点击购买直接解锁。
        XCTAssertTrue(PurchaseManager.allowsTestUnlock)
        // 模拟器上的调试包不携带 TestFlight / 开发描述文件，不应被识别为对应真机包。
        XCTAssertFalse(PurchaseManager.isTestFlightBuild)
        XCTAssertFalse(PurchaseManager.isDevelopmentSignedBuild)
    }

    @MainActor
    func testPurchaseUnlocksProDirectlyInTestBuild() async {
        let manager = PurchaseManager.shared
        let defaults = UserDefaults.standard
        let previousIsPro = manager.isPro
        let previousStored = defaults.bool(forKey: "isPro")
        defer {
            manager.isPro = previousIsPro
            defaults.set(previousStored, forKey: "isPro")
        }

        manager.isPro = false
        manager.purchaseError = nil
        defaults.set(false, forKey: "isPro")

        await manager.purchase()

        // 测试版点击购买：不依赖 StoreKit 商品，直接进入真实购买成功后的 Pro 状态。
        XCTAssertTrue(manager.isPro)
        XCTAssertTrue(defaults.bool(forKey: "isPro"))
        XCTAssertNil(manager.purchaseError)
        XCTAssertFalse(manager.isLoading)
        // 测试解锁不伪造支付金额。
        XCTAssertNil(manager.paidPrice)
    }

    // MARK: - OnboardingState（首次安装引导只显示一次）

    func testOnboardingShowsOnceUntilCompletedOrReset() throws {
        let suiteName = "OnboardingStateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 全新安装：尚未有完成标记 → 应展示引导。
        XCTAssertNil(defaults.object(forKey: OnboardingState.completedKey))
        XCTAssertTrue(OnboardingState.shouldShow(defaults: defaults))

        // 点击「跳过」/「开始使用」后标记完成 → 不再展示。
        OnboardingState.markCompleted(defaults: defaults)
        XCTAssertEqual(defaults.bool(forKey: OnboardingState.completedKey), true)
        XCTAssertFalse(OnboardingState.shouldShow(defaults: defaults))
        // 持久化到同一 suite（重新取实例仍为已完成）。
        let reread = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        XCTAssertFalse(OnboardingState.shouldShow(defaults: reread))

        // 重复标记是幂等的。
        OnboardingState.markCompleted(defaults: defaults)
        XCTAssertFalse(OnboardingState.shouldShow(defaults: defaults))

        // 重置后恢复为首次状态，且键被真正移除。
        OnboardingState.reset(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: OnboardingState.completedKey))
        XCTAssertTrue(OnboardingState.shouldShow(defaults: defaults))
    }

    /// 读取 CGImage 中 (x, y)（左上原点）像素的 RGB 值。
    private func rgb(of image: CGImage, x: Int, y: Int) -> (r: Int, b: Int) {
        let w = image.width
        let h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let cx = min(max(x, 0), w - 1)
        let cy = min(max(y, 0), h - 1)
        let o = (cy * w + cx) * 4
        return (r: Int(buf[o]), b: Int(buf[o + 2]))
    }
}

private extension CGAffineTransform {
    /// True when all six components are finite numbers (no NaN / inf).
    var isFiniteFixture: Bool {
        a.isFinite && b.isFinite && c.isFinite && d.isFinite && tx.isFinite && ty.isFinite
    }
}

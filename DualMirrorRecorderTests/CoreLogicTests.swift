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
        XCTAssertEqual(CameraManager.clampZoom(0.5, min: 0.5, max: 10), 0.5)
        XCTAssertEqual(CameraManager.clampZoom(0.25, min: 0.5, max: 10), 0.5)
    }

    // MARK: - Single-mode lens, flash, exposure and level helpers

    func testSingleLensRawValuesAndLabels() {
        XCTAssertEqual(SingleLens.ultraWide.rawValue, "0.5")
        XCTAssertEqual(SingleLens.wide.rawValue, "1")
        XCTAssertEqual(SingleLens.double.rawValue, "2")
        XCTAssertEqual(SingleLens.telephoto.rawValue, "tele")
        XCTAssertEqual(SingleLens.ultraWide.displayLabel, "0.5×")
        XCTAssertEqual(SingleLens.wide.displayLabel, "1×")
        XCTAssertEqual(SingleLens.double.displayLabel, "2×")
        XCTAssertEqual(SingleLens.label(for: .telephoto, telephotoFactor: 5), "5×")
        XCTAssertEqual(SingleLens.label(for: .telephoto, telephotoFactor: 3), "3×")
        XCTAssertEqual(SingleLens.ultraWide.displayFactor, 0.5)
        XCTAssertEqual(SingleLens.wide.displayFactor, 1)
        XCTAssertEqual(SingleLens.double.displayFactor, 2)
    }

    func testSingleLensVirtualDeviceZoomMapping() {
        // Triple camera: min factor 1.0 is ultra-wide (0.5×), first switch-over
        // factor 2.0 is wide (1×), and 2× is a 2x crop of wide.
        let tripleType = AVCaptureDevice.DeviceType.builtInTripleCamera
        XCTAssertEqual(
            CameraManager.singleZoomFactor(for: .ultraWide, deviceType: tripleType, minZoom: 1.0, switchOverFactors: [2.0, 6.0]),
            1.0
        )
        XCTAssertEqual(
            CameraManager.singleZoomFactor(for: .wide, deviceType: tripleType, minZoom: 1.0, switchOverFactors: [2.0, 6.0]),
            2.0
        )
        XCTAssertEqual(
            CameraManager.singleZoomFactor(for: .double, deviceType: tripleType, minZoom: 1.0, switchOverFactors: [2.0, 6.0]),
            4.0
        )
        XCTAssertEqual(
            CameraManager.singleZoomFactor(for: .telephoto, deviceType: tripleType, minZoom: 1.0, switchOverFactors: [2.0, 6.0]),
            6.0
        )
        XCTAssertEqual(
            CameraManager.singleZoomFactor(for: .telephoto, deviceType: tripleType, minZoom: 1.0, switchOverFactors: [2.0, 10.0]),
            10.0
        )
        XCTAssertEqual(
            CameraManager.telephotoDisplayFactor(deviceType: tripleType, minZoom: 1.0, switchOverFactors: [2.0, 10.0]),
            5.0
        )
        XCTAssertEqual(
            CameraManager.telephotoDisplayFactor(deviceType: tripleType, minZoom: 1.0, switchOverFactors: [2.0, 6.0]),
            3.0
        )
        XCTAssertNil(
            CameraManager.telephotoDisplayFactor(deviceType: tripleType, minZoom: 1.0, switchOverFactors: [2.0])
        )

        let dualWideType = AVCaptureDevice.DeviceType.builtInDualWideCamera
        XCTAssertEqual(
            CameraManager.singleZoomFactor(for: .ultraWide, deviceType: dualWideType, minZoom: 1.0, switchOverFactors: [2.0]),
            1.0
        )
        XCTAssertEqual(
            CameraManager.singleZoomFactor(for: .wide, deviceType: dualWideType, minZoom: 1.0, switchOverFactors: [2.0]),
            2.0
        )
        XCTAssertEqual(
            CameraManager.singleZoomFactor(for: .double, deviceType: dualWideType, minZoom: 1.0, switchOverFactors: [2.0]),
            4.0
        )
        XCTAssertNil(
            CameraManager.telephotoDisplayFactor(deviceType: dualWideType, minZoom: 1.0, switchOverFactors: [2.0])
        )

        // Devices without ultra-wide fall back to the physical wide camera.
        let wideType = AVCaptureDevice.DeviceType.builtInWideAngleCamera
        XCTAssertEqual(
            CameraManager.singleZoomFactor(for: .wide, deviceType: wideType, minZoom: 1.0, switchOverFactors: []),
            1.0
        )
        XCTAssertEqual(
            CameraManager.singleZoomFactor(for: .double, deviceType: wideType, minZoom: 1.0, switchOverFactors: []),
            2.0
        )
    }

    func testFlashModeCycleAndMapping() {
        XCTAssertEqual(FlashMode.off.next, .auto)
        XCTAssertEqual(FlashMode.auto.next, .on)
        XCTAssertEqual(FlashMode.on.next, .off)
        XCTAssertFalse(FlashMode.off.isActive)
        XCTAssertTrue(FlashMode.auto.isActive)
        XCTAssertTrue(FlashMode.on.isActive)
        XCTAssertEqual(FlashMode.off.photoFlashMode, .off)
        XCTAssertEqual(FlashMode.auto.photoFlashMode, .auto)
        XCTAssertEqual(FlashMode.on.photoFlashMode, .on)
        XCTAssertFalse(FlashMode.off.iconName.isEmpty)
        XCTAssertFalse(FlashMode.auto.iconName.isEmpty)
        XCTAssertFalse(FlashMode.on.iconName.isEmpty)
    }

    func testClampExposureBias() {
        XCTAssertEqual(CameraManager.clampExposureBias(-2, lower: -2, upper: 2), -2)
        XCTAssertEqual(CameraManager.clampExposureBias(0.5, lower: -2, upper: 2), 0.5)
        XCTAssertEqual(CameraManager.clampExposureBias(3, lower: -2, upper: 2), 2)
        XCTAssertEqual(CameraManager.clampExposureBias(-9, lower: -2, upper: 2), -2)
        XCTAssertEqual(CameraManager.clampExposureBias(.nan, lower: -2, upper: 2), 0)
        XCTAssertEqual(CameraManager.clampExposureBias(.infinity, lower: -2, upper: 2), 0)
        // Device-reported range can be tighter than the UI range.
        XCTAssertEqual(CameraManager.clampExposureBias(1.5, lower: -1, upper: 1), 1)
    }

    func testLevelRollDegrees() {
        XCTAssertEqual(LevelDetector.rollDegrees(gravityX: 0, gravityY: -1), 0, accuracy: 0.001)
        XCTAssertEqual(LevelDetector.rollDegrees(gravityX: 0.5, gravityY: -0.866), 30, accuracy: 0.1)
        XCTAssertEqual(LevelDetector.rollDegrees(gravityX: -0.5, gravityY: -0.866), -30, accuracy: 0.1)
        XCTAssertEqual(LevelDetector.rollDegrees(gravityX: 0, gravityY: 0), 0)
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

    func testStickerFrameKeepsPhotoAspectAndDecorPadding() {
        // 贴纸相框：照片区保持 16:9 竖幅（脸部零裁切），装饰留白在整窗外伸
        let canvas = CGSize(width: 1080, height: 1920)
        for style in PiPFrameStyle.allCases where style.isSticker {
            let pipW = canvas.width * style.pipWidthRatio
            let pipH = style.frameHeight(forWidth: pipW)
            let g = style.frameLayout(in: CGRect(x: 0, y: 0, width: pipW, height: pipH))
            XCTAssertEqual(g.photo.width / g.photo.height, 9.0 / 16.0, accuracy: 0.0001, "\(style.rawValue) 照片区比例应为 9:16")
            XCTAssertTrue(g.bounds.contains(g.photo), "\(style.rawValue) 照片区应在整窗内")
            XCTAssertGreaterThan(style.decoInsets(forWidth: pipW).top, 0, "\(style.rawValue) 应有外伸装饰留白")
            XCTAssertGreaterThan(g.body.height, g.photo.height, "\(style.rawValue) 应有边框环")
        }
        // 非贴纸款整窗仍为 16:9（画中画几何不变）
        for style in [PiPFrameStyle.classic, .frameless, .solid, .doubleLine] {
            let w: CGFloat = 259.2
            XCTAssertEqual(style.frameHeight(forWidth: w), w * 16.0 / 9.0, accuracy: 0.001)
        }
    }

    func testPhotoComposerLayoutRectsMatchVideoCompositeGeometry() throws {
        let canvas = CGSize(width: 1080, height: 1920)

        let pip = PhotoComposer.layoutRects(layout: .pictureInPicture, canvas: canvas)
        XCTAssertEqual(pip.main, CGRect(origin: .zero, size: canvas))
        let pipOverlay = try XCTUnwrap(pip.overlay)
        XCTAssertEqual(pipOverlay.width, 259.2, accuracy: 0.001)
        XCTAssertEqual(pipOverlay.height, 460.8, accuracy: 0.001)
        XCTAssertEqual(pipOverlay.minX, 1080 - 259.2 - 20, accuracy: 0.001)
        XCTAssertEqual(pipOverlay.minY, 20, accuracy: 0.001)

        // 1.5.0：拖动/点按换角后，合成必须按当前角落摆窗（左上原点坐标系）
        let bl = PhotoComposer.layoutRects(layout: .pictureInPicture, canvas: canvas, pipCorner: .bottomLeft)
        let blOverlay = try XCTUnwrap(bl.overlay)
        XCTAssertEqual(blOverlay.minX, 20, accuracy: 0.001)
        XCTAssertEqual(blOverlay.minY, 1920 - 460.8 - 20, accuracy: 0.001)
        let tr = PhotoComposer.layoutRects(layout: .pictureInPicture, canvas: canvas, pipCorner: .topRight)
        XCTAssertEqual(tr.overlay?.origin, pipOverlay.origin)

        // 1.5.0：自由拖拽锚点 = 中心比例映射到画布中心，越界夹回 20 边距
        let free = PhotoComposer.layoutRects(layout: .pictureInPicture, canvas: canvas, pipAnchor: CGPoint(x: 0.5, y: 0.5))
        let freeOverlay = try XCTUnwrap(free.overlay)
        XCTAssertEqual(freeOverlay.midX, 540, accuracy: 0.001)
        XCTAssertEqual(freeOverlay.midY, 960, accuracy: 0.001)
        let clamped = PhotoComposer.layoutRects(layout: .pictureInPicture, canvas: canvas, pipAnchor: CGPoint(x: 0.01, y: 0.01))
        let clampedOverlay = try XCTUnwrap(clamped.overlay)
        XCTAssertEqual(clampedOverlay.minX, 20, accuracy: 0.001)
        XCTAssertEqual(clampedOverlay.minY, 20, accuracy: 0.001)

        let horizontal = PhotoComposer.layoutRects(layout: .splitScreen, canvas: canvas)
        XCTAssertEqual(horizontal.main, CGRect(x: 0, y: 0, width: 540, height: 1920))
        XCTAssertEqual(horizontal.overlay, CGRect(x: 540, y: 0, width: 540, height: 1920))

        let vertical = PhotoComposer.layoutRects(layout: .splitScreenVertical, canvas: canvas)
        XCTAssertEqual(vertical.main, CGRect(x: 0, y: 960, width: 1080, height: 960))
        XCTAssertEqual(vertical.overlay, CGRect(x: 0, y: 0, width: 1080, height: 960))
    }

    /// 合成/烘片的逐帧视频循环必须逐帧排空 autorelease 池：两循环跑在自建串行队列上，
    /// 不排空则逐帧 CoreImage 中间产物在线程上累积，实测合成期常驻涨到 3.4GB，
    /// 被 Jetsam per-process-limit 杀掉（2026-12-31 17:56 合成一半闪退）。
    func testBakeVideoLoopsDrainAutoreleasePool() throws {
        let root = #filePath.replacingOccurrences(of: "DualMirrorRecorderTests/CoreLogicTests.swift",
                                                  with: "DualMirrorRecorder/")
        for file in ["CompositeBaker.swift", "EffectBaker.swift"] {
            let path = root + file
            guard FileManager.default.fileExists(atPath: path) else {
                throw XCTSkip("\(file) source is not reachable here")
            }
            let source = try String(contentsOfFile: path, encoding: .utf8)
            XCTAssertTrue(source.contains("autoreleasepool { step() }"),
                          "\(file) 的逐帧视频循环必须逐帧排空 autorelease 池")
        }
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

    func testCaptureModeDisplayNamesAndRawValues() {
        XCTAssertEqual(CaptureMode.dual.rawValue, "dual")
        XCTAssertEqual(CaptureMode.single.rawValue, "single")
        XCTAssertFalse(CaptureMode.dual.displayName.isEmpty)
        XCTAssertFalse(CaptureMode.single.displayName.isEmpty)
        XCTAssertNotEqual(CaptureMode.dual.displayName, CaptureMode.single.displayName)
    }

    func testSinglePhotoRenderAppliesAspectCropAndPreservesSourceWhenOriginal() throws {
        let source = try makeSolidPixelBuffer(width: 40, height: 60, b: 20, g: 120, r: 220)
        func render(_ template: AspectRatioTemplate) throws -> CGImage {
            try XCTUnwrap(PhotoComposer.renderSinglePhoto(
                source: source,
                cropTemplate: template,
                applyEffects: false,
                beautySettings: BeautyFilterManager.Settings(),
                beauty: BeautyFilterManager(),
                watermark: nil,
                showBranding: false
            ), "\(template) render failed")
        }

        let original = try render(.original)
        XCTAssertEqual(original.width, 40)
        XCTAssertEqual(original.height, 60)

        let square = try render(.r1_1)
        XCTAssertEqual(square.width, 40)
        XCTAssertEqual(square.height, 40)

        let wide = try render(.r16_9)
        XCTAssertEqual(wide.width, 40)
        XCTAssertEqual(wide.height, 22)

        let tall = try render(.r9_16)
        XCTAssertEqual(tall.width, 32)
        XCTAssertEqual(tall.height, 60)

        // 纯色源经过裁剪后仍保持原色，确保 CI 坐标换算没有把画面裁到黑边。
        let sample = rgb(of: square, x: 20, y: 20)
        XCTAssertGreaterThan(sample.r, 180)
        XCTAssertGreaterThan(sample.b, 10)
        XCTAssertLessThan(sample.b, 80)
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

    func testBeautyDefaultsAreDisabledAndModerate() {
        XCTAssertFalse(BeautyFilterManager.defaultBeautyEnabled,
                       "1.4.0 起首次安装默认关闭美颜，文案与实际一致；老用户沿用持久化状态")
        XCTAssertEqual(BeautyFilterManager.defaultBeautyIntensity, 0.6, accuracy: 0.0001)
        // 默认强度必须与设置页 Slider 的 step: 0.1 对齐，避免首次打开显示非整十百分比。
        let scaled = BeautyFilterManager.defaultBeautyIntensity * 10
        XCTAssertEqual(scaled, scaled.rounded(), accuracy: 0.0001)
    }

    /// 存量强度迁移的边界：只把「没亲手拖过滑杆 + 存的仍是旧默认 0.4」的老用户抬到新默认，
    /// 其余一律尊重持久化值。前者不迁移＝这批人升级后看不到本轮增强（免费用户根本改不了滑杆）；
    /// 后者被覆盖＝越权改写用户的选择。
    func testBeautyIntensityMigrationOnlyTouchesLegacyDefault() {
        XCTAssertEqual(BeautyFilterManager.legacyDefaultBeautyIntensity, 0.4, accuracy: 0.0001)
        let fresh = BeautyFilterManager.migratedBeautyIntensity(storedValue: nil, userDidChoose: false)
        XCTAssertEqual(fresh, BeautyFilterManager.defaultBeautyIntensity, accuracy: 0.0001, "全新安装走新默认")

        XCTAssertEqual(BeautyFilterManager.migratedBeautyIntensity(storedValue: 0.4, userDidChoose: false),
                       BeautyFilterManager.defaultBeautyIntensity, accuracy: 0.0001,
                       "老用户没碰过滑杆 → 吃到新默认")
        XCTAssertEqual(BeautyFilterManager.migratedBeautyIntensity(storedValue: 0.4, userDidChoose: true),
                       0.4, accuracy: 0.0001, "亲手改过就必须保留，哪怕是同一个值")

        for value in [Float(0), 0.2, 0.3, 0.5, 0.6, 0.8, 1.0] {
            XCTAssertEqual(BeautyFilterManager.migratedBeautyIntensity(storedValue: value, userDidChoose: false),
                           value, accuracy: 0.0001, "非旧默认值 \(value) 不得被覆盖")
        }
        // 幂等：迁移过一次再跑仍是新默认
        let once = BeautyFilterManager.migratedBeautyIntensity(storedValue: 0.4, userDidChoose: false)
        XCTAssertEqual(BeautyFilterManager.migratedBeautyIntensity(storedValue: once, userDidChoose: false),
                       once, accuracy: 0.0001)
    }

    func testNeedsProcessingReflectsBeautyAndProItems() {
        XCTAssertFalse(BeautyFilterManager.needsProcessing(BeautyFilterManager.Settings()))
        XCTAssertTrue(BeautyFilterManager.needsProcessing(
            BeautyFilterManager.Settings(beautyEnabled: true, beautyIntensity: 0.4)
        ))

        var filter = BeautyFilterManager.Settings()
        filter.filterStyleID = FilterStyle.fresh.rawValue
        XCTAssertTrue(BeautyFilterManager.needsProcessing(filter))

        var retouch = BeautyFilterManager.Settings()
        retouch.lipTintEnabled = true
        XCTAssertTrue(BeautyFilterManager.needsProcessing(retouch))
    }

    func testRecordingPresetDefaultsStayProFree() throws {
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
        XCTAssertFalse(preset.beautyEnabled, "预设默认值跟随美颜默认关闭")
        XCTAssertEqual(preset.beautyIntensity, BeautyFilterManager.defaultBeautyIntensity, accuracy: 0.0001)
        // 默认预设（美颜关、无进阶项）不应要求 Pro。
        XCTAssertFalse(preset.requiresPro)

        let filterPreset = RecordingPreset(name: "filter", stabilizeVideo: false, naturalFilterEnabled: true)
        XCTAssertTrue(filterPreset.requiresPro)
        // 旧布尔开关必须被归一成「自然」风格，否则老用户的预设会静默变成原相机
        XCTAssertEqual(filterPreset.effectiveStyleID, FilterStyle.natural.rawValue)

        // 已删除的档位：既不崩，也不该再弹付费墙（apply 时会回退成中性档）
        let removedStyle = RecordingPreset(name: "legacy", stabilizeVideo: false, filterStyleID: "coolWhite")
        XCTAssertEqual(removedStyle.effectiveStyleID, FilterStyle.original.rawValue)
        XCTAssertFalse(removedStyle.requiresPro)
        // 1.5.0 删掉虚拟背景后，旧预设 JSON 里的 backgroundModeRaw 键必须被忽略而不是解码失败
        var legacyJSON = String(data: try JSONEncoder().encode(RecordingPreset(name: "legacybg", stabilizeVideo: false)), encoding: .utf8) ?? ""
        XCTAssertTrue(legacyJSON.hasSuffix("}"))
        legacyJSON.removeLast()
        legacyJSON += ",\"backgroundModeRaw\":\"blur\"}"
        let legacyBG = try JSONDecoder().decode(RecordingPreset.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(legacyBG.requiresPro)

        // 新预设不再序列化废弃键（可选字段为 nil 时 JSONEncoder 会跳过）
        let encoded = try JSONEncoder().encode(RecordingPreset(name: "fresh", stabilizeVideo: false))
        let json = String(data: encoded, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("naturalFilterEnabled"), "废弃键不该再写进预设 JSON")
        XCTAssertFalse(json.contains("eyeBrightenEnabled"))
        XCTAssertFalse(json.contains("teethWhitenEnabled"))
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

// MARK: - BeautyGeometry（美颜强度/遮罩几何纯函数）

/// 覆盖美颜管线的纯计算部分。这些数字直接决定「预览里的观感能不能带进出片」，
/// 一旦有人把规范空间相关参数改回固定像素 sigma，这里会先红。
final class BeautyGeometryTests: XCTestCase {

    private typealias G = BeautyFilterManager.BeautyGeometry

    // MARK: 规范空间缩放

    func testCanonicalScaleNeverUpscales() {
        XCTAssertEqual(G.canonicalScale(frameHeight: 720), 1.0, accuracy: 1e-12)
        XCTAssertEqual(G.canonicalScale(frameHeight: 480), 1.0, accuracy: 1e-12, "小图不放大，避免噪声被糊开")
        XCTAssertEqual(G.canonicalScale(frameHeight: 1080), 720.0 / 1080.0, accuracy: 1e-12)
        XCTAssertEqual(G.canonicalScale(frameHeight: 2160), 720.0 / 2160.0, accuracy: 1e-12)
        XCTAssertEqual(G.canonicalScale(frameHeight: 0), 1.0, accuracy: 1e-12, "非法高度退化为不缩放")
    }

    func testCanonicalFaceHeightFollowsFrameScale() {
        XCTAssertEqual(G.canonicalFaceHeight(faceHeight: 324, frameHeight: 720), 324, accuracy: 1e-9)
        XCTAssertEqual(G.canonicalFaceHeight(faceHeight: 486, frameHeight: 1080), 324, accuracy: 1e-9)
        XCTAssertEqual(G.canonicalFaceHeight(faceHeight: 972, frameHeight: 2160), 324, accuracy: 1e-9)
    }

    func testFaceScaleClampedToSafeRange() {
        let standard = G.canonicalHeight * G.referenceFaceHeightRatio   // 324 @720p
        XCTAssertEqual(G.faceScale(faceHeightInCanonical: standard), 1.0, accuracy: 1e-9)
        XCTAssertEqual(G.faceScale(faceHeightInCanonical: standard * 0.2), G.faceScaleRange.lowerBound, accuracy: 1e-9)
        XCTAssertEqual(G.faceScale(faceHeightInCanonical: standard * 5), G.faceScaleRange.upperBound, accuracy: 1e-9)
        XCTAssertEqual(G.faceScale(faceHeightInCanonical: 0), 1.0, accuracy: 1e-12, "无脸时不动强度")
    }

    /// 核心回归：同一 intensity 下，脸随画面等比放大时 sigma 必须一致。
    /// 旧实现在原始分辨率上直接用固定像素 sigma，宿主机实测 1080p 只剩预览约 59% 的力度、
    /// 4K 只剩约 18%，用户侧表现就是「预览好看、成片没美颜」。
    func testWrinkleSigmaIsResolutionIndependent() {
        for intensity in stride(from: Float(0.1), through: 1.0, by: 0.1) {
            let at720 = G.wrinkleSigma(intensity: intensity, faceHeight: 324, frameHeight: 720)
            let at1080 = G.wrinkleSigma(intensity: intensity, faceHeight: 486, frameHeight: 1080)
            let at2160 = G.wrinkleSigma(intensity: intensity, faceHeight: 972, frameHeight: 2160)
            XCTAssertEqual(at720, at1080, accuracy: 1e-9, "intensity=\(intensity)")
            XCTAssertEqual(at720, at2160, accuracy: 1e-9, "intensity=\(intensity)")
            XCTAssertTrue(at720.isFinite && at720 > 0)
        }
    }

    func testWrinkleSigmaMonotonicInIntensity() {
        let samples = [Float(0.0), 0.2, 0.4, 0.6, 0.8, 1.0]
            .map { G.wrinkleSigma(intensity: $0, faceHeight: 324, frameHeight: 720) }
        for pair in zip(samples, samples.dropFirst()) {
            XCTAssertLessThanOrEqual(pair.0, pair.1, "淡皱半径应随滑杆单调递增")
        }
        XCTAssertGreaterThan(samples.last!, samples.first!)
    }

    func testWrinkleSigmaGrowsWithFaceButStaysBounded() {
        let intensity: Float = 0.6
        let small = G.wrinkleSigma(intensity: intensity, faceHeight: 120, frameHeight: 720)
        let big = G.wrinkleSigma(intensity: intensity, faceHeight: 648, frameHeight: 720)
        XCTAssertGreaterThan(big, small)
        // 上限 = 强度曲线基准 × 人脸系数上限（Float→CGFloat 有精度损失，留 1e-5 余量）
        let i = pow(CGFloat(intensity), 0.85)
        let ceiling = (7.0 + i * 5.0) * G.canonicalCompensation * G.faceScaleRange.upperBound
        XCTAssertLessThanOrEqual(big, ceiling + 1e-5)
    }

    /// 半径必须落在「皱纹/痘印」尺度而不是毛孔尺度：下限保证能盖住一条 3~5px 宽的暗线，
    /// 上限保证不会大到把整张脸的明暗结构一起抹平。
    func testWrinkleSigmaTargetsWrinkleScaleNotPoreScale() {
        let minSigma = G.wrinkleSigma(intensity: 0.01, faceHeight: 324, frameHeight: 720)
        let maxSigma = G.wrinkleSigma(intensity: 1.0, faceHeight: 324, frameHeight: 720)
        XCTAssertGreaterThanOrEqual(minSigma, 5.0, "小于 5 盖不住皱纹尺度（宿主机 beauty_tune3 扫参）")
        XCTAssertLessThanOrEqual(maxSigma, 12.0, "超过 12 会把正常面部明暗一起抬平")
    }

    /// 补偿系数一旦被改回 1.0，缩-糊-放会过磨（实测约 120% 高频抑制），这里钉住调参区间。
    func testCanonicalCompensationStaysInCalibratedBand() {
        XCTAssertGreaterThan(G.canonicalCompensation, 0.8)
        XCTAssertLessThanOrEqual(G.canonicalCompensation, 0.95)
    }

    // MARK: 强度曲线（美白 / 淡皱）

    /// 淡皱强度：build 34 起为 0.30~0.82（封顶 0.78 → 0.82）。
    ///
    /// 历史（保留否决依据，别照原文改回去）：max(模糊, 原图) 会把脸内**所有**比局部均值暗的
    /// 东西抬平，包括眉毛、眼线、鼻侧影。早期只能压到 0.78，是因为保护暗结构唯一的手段就是强度；
    /// 门控收到皮肤椭圆 + 眉框挖洞后，暗结构改由几何保护，才允许把上限放宽到 0.90。
    ///
    /// build 30 实测（.tmp/color/beauty_env9.swift 第十四节，i=0.6）：liftAlpha=0.7591 时
    /// 皱纹残留 69.42%、眉毛对比保留 98.09%、皮肤纹理 92.67%。
    /// build 31 按用户「淡纹再优化一下」把斜率抬到 0.52（默认档 0.8370），宿主机重测
    /// （`.tmp/color/beauty_tone.swift` §廿八之2/之3/之4）：皱纹残留 59.98%、法令纹 79.53%，
    /// 眉条 94.38%、纹理 89.57%。
    /// build 31 当时判断「封顶必须留在 0.90」，**该结论已被 build 33 推翻**：真机截图复盘
    /// （`.tmp/color/shot_probe4.py`）额头「无特征占比」从 26.5% 涨到 53.9%，过半额头变平板
    /// ＝用户说的「假」。build 33 定档 0.26+0.58i、封顶 0.78（默认档 0.6358）。
    /// build 33 的「轻」**又被 build 34 推翻**：深度保护落地后真机实测用户仍报「没达到轻度
    /// 美颜」——低 α 只是把失真按比例缩小。失真现在由保护带把守（见
    /// shadingProtectFloor/Ceil），浅带峰值重建为 0.30+0.72i、封顶 0.82（默认档 0.7668）。
    /// 量具 .tmp/protect_verify.swift：软边浅带淡 45.9~52.3%、中度皱纹 28~43%、
    /// 深锐结构保留 ≥91.8%、宽斑/形影 ≥99.2%。
    /// 已知取舍：i≈0.68 起撞封顶（0.30+0.72=1.02 > 0.82），滑杆高位行程靠低段斜率体现；
    /// 高位差异本就有限（build 33 实测 i=0.8 与 1.0 的皱纹残留只差 1 点）。
    func testLiftAlphaCoversWrinklesAndMonotonic() {
        XCTAssertEqual(G.liftAlpha(intensity: 0), 0.30, accuracy: 1e-9)
        XCTAssertLessThan(G.liftAlpha(intensity: 0.3), G.liftAlpha(intensity: 0.6))
        for k in 0...20 {
            let intensity = Float(k) / 20        // 不用 stride(0...1, by 0.05)：末端浮点会溢出到 1.0000001
            let a = G.liftAlpha(intensity: intensity)
            XCTAssertTrue(a >= 0.30 - 1e-9 && a <= 0.82 + 1e-9, "liftAlpha 越界: \(a)")
        }
        // 默认档按 build 34 定档（.tmp/protect_verify.swift 软边电池）：浅带淡 ≥45%，
        // 深锐结构保留 ≥91% —— 失真由保护带把守，不再靠压低 α
        let d = G.liftAlpha(intensity: BeautyFilterManager.defaultBeautyIntensity)
        XCTAssertEqual(d, 0.7668, accuracy: 0.002, "默认档淡纹强度按 build 34 定档")
        XCTAssertLessThan(d, 0.82 - 1e-6, "默认档不得顶到封顶，否则滑杆高位失去意义")
        XCTAssertGreaterThan(G.liftAlpha(intensity: 0.8), 0.82 - 1e-6,
                             "i=0.8 撞封顶是 build 34 已知取舍（见注释），若未撞说明曲线被改")
        XCTAssertEqual(G.liftAlpha(intensity: 1.0), 0.82, accuracy: 0.005,
                       "满档封在 0.82：深度保护之下允许高于 build 33 的 0.78，但不得回到 0.90")
        XCTAssertGreaterThan(G.liftAlpha(intensity: 1.0) - G.liftAlpha(intensity: 0.3), 0.08,
                             "默认档以下要有可见行程（0.3→0.6：0.564→0.767）")
    }

    func testToneLiftIsVisibleButNotGhost() {
        XCTAssertEqual(G.toneLift(intensity: 0), 0.020, accuracy: 1e-9)
        XCTAssertEqual(G.toneLift(intensity: 1), 0.110, accuracy: 0.005)
        let d = G.toneLift(intensity: BeautyFilterManager.defaultBeautyIntensity)
        XCTAssertEqual(d, 0.0783, accuracy: 0.002,
                       "默认档 build 36 抬档（.tmp/replica_probe2.swift：中亮位 Δluma +25~35%）")
        // build 35 曲线高光段斜率 = 1 − lift/0.16（锚点 0.84 → (1,1)）；
        // 0.495 是 build 33 实测「额头油光局部对比腰斩」的危险线
        XCTAssertGreaterThan((0.16 - d) / 0.16, 0.49,
                             "默认档高光段斜率不得低于 build 33 实测腰斩纹理的 0.495")
        XCTAssertGreaterThan(G.toneLift(intensity: 1) - d, 0.015, "滑杆高位仍要有可见的美白台阶")
        XCTAssertLessThan(G.toneLift(intensity: 0.3), G.toneLift(intensity: 0.8))
    }

    /// build 33 的双向护栏：同强度下美白与淡纹**都**要比 build 32 更弱（用户报「效果很假，
    /// 轻度美颜」），但都不能归零——归零就等于把「美白淡纹」这个卖点删了。
    /// 数值来自 `.tmp/color/beauty_light.swift` §十二/§十三（light6.log、light7.log）。
    func testWhiteningRetreatedWhileDerinkleStrengthened() {
        let ship32Tone: (Float) -> CGFloat = { 0.030 + pow(CGFloat($0), 0.85) * 0.11 }
        let ship32Lift: (Float) -> CGFloat = { min(0.90, 0.50 + pow(CGFloat($0), 0.85) * 0.52) }
        for k in 1...20 {
            let i = Float(k) / 20
            XCTAssertLessThan(G.toneLift(intensity: i), ship32Tone(i), "i=\(i) 美白必须比 build 32 更弱")
            XCTAssertLessThan(G.liftAlpha(intensity: i), ship32Lift(i), "i=\(i) 磨平必须比 build 32 更轻")
            XCTAssertGreaterThan(G.toneLift(intensity: i), 0.019, "i=\(i) 美白不得归零")
            XCTAssertGreaterThan(G.liftAlpha(intensity: i), 0.25, "i=\(i) 淡纹不得归零")
        }
        // 满档仍要比默认档强（滑杆有意义），但不许回到 build 32 的 0.90
        XCTAssertGreaterThan(G.liftAlpha(intensity: 1), G.liftAlpha(intensity: 0.6))
        XCTAssertLessThan(G.liftAlpha(intensity: 1), 0.84, "封顶从 0.90 砍到 0.78，不许偷偷抬回去")
    }

    /// 深阴影保护（「水彩晕染」失真复盘）：浅暗部全额淡纹、深结构全额保护，过渡线性单调。
    /// 阈值语义（线性空间）：floor 0.02 ≈ sRGB ~5/255 的浅暗点；ceil 0.14 ≈ sRGB ~35/255 的
    /// 眼窝/鼻侧影级深结构。floor 过大细纹淡不掉，ceil 过小则结构又被抹平（失真回归）。
    func testShadingProtectKeepsDeepStructure() {
        XCTAssertEqual(G.shadingProtectWeight(deviation: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(G.shadingProtectWeight(deviation: G.shadingProtectFloor), 0, accuracy: 1e-9)
        XCTAssertEqual(G.shadingProtectWeight(deviation: G.shadingProtectCeil), 1, accuracy: 1e-9)
        XCTAssertEqual(G.shadingProtectWeight(deviation: 1), 1, accuracy: 1e-9)
        let mid = G.shadingProtectWeight(deviation: (G.shadingProtectFloor + G.shadingProtectCeil) / 2)
        XCTAssertEqual(mid, 0.5, accuracy: 1e-9, "过渡段中点必须落在 0.5（线性）")
        var last = CGFloat(-0.01)
        for k in 0...20 {
            let d = G.shadingProtectFloor + (G.shadingProtectCeil - G.shadingProtectFloor) * CGFloat(k) / 20
            let w = G.shadingProtectWeight(deviation: d)
            XCTAssertGreaterThanOrEqual(w, last, "保护权重必须单调不减: k=\(k)")
            last = w
        }
        XCTAssertGreaterThan(G.shadingProtectFloor, 0.005, "floor 过小 → 每个毛孔暗点都被抬，纹理塑料化")
        XCTAssertLessThan(G.shadingProtectFloor, 0.03, "floor 过大 → 细纹不被淡")
        XCTAssertGreaterThan(G.shadingProtectCeil, 0.10, "ceil 过小 → 眼窝/鼻侧影被抹平（失真回归）")
        XCTAssertLessThan(G.shadingProtectCeil, 0.25, "ceil 过大 → 深法令纹/痘印不再被淡")
    }

    /// 深度感知 lift mask 的 (slope, bias) 必须与「分段线性 + [0, liftAlpha] 收口」逐位等价：
    /// deviation ≤ floor → mask=liftAlpha（全额淡纹），≥ ceil → 0（全额保护）。
    func testDepthLiftMaskParamsMatchPiecewiseLinear() {
        let alpha: CGFloat = 0.636
        let (slope, bias) = G.depthLiftMaskSlopeAndBias(liftAlpha: alpha)
        func mask(_ d: CGFloat) -> CGFloat { min(alpha, max(0, slope * d + bias)) }
        XCTAssertEqual(mask(G.shadingProtectFloor - 0.01), alpha, accuracy: 1e-9, "浅于 floor 全额淡纹")
        XCTAssertEqual(mask(G.shadingProtectFloor), alpha, accuracy: 1e-9)
        XCTAssertEqual(mask((G.shadingProtectFloor + G.shadingProtectCeil) / 2), alpha * 0.5, accuracy: 1e-9)
        XCTAssertEqual(mask(G.shadingProtectCeil), 0, accuracy: 1e-9, "深于 ceil 全额保护")
        XCTAssertEqual(mask(G.shadingProtectCeil + 0.05), 0, accuracy: 1e-9)
        XCTAssertEqual(mask(-0.05), alpha, accuracy: 1e-9, "亮于均值的像素（diff<0）按全额淡纹收口")
    }

    /// 美白的亮度自适应增益（亮环境「死白面具」复盘，见 toneLiftScale 注释）：
    /// 暗脸全额生效、亮脸收力到 0.25、未采样（0）保持旧行为，全程单调不增。
    func testToneLiftScaleAdaptsToFaceBrightness() {
        XCTAssertEqual(G.toneLiftScale(faceMeanLuma: 0), 1, accuracy: 1e-9,
                       "未采样到亮度（启动/无人脸）→ 全额增益 = 旧行为")
        XCTAssertEqual(G.toneLiftScale(faceMeanLuma: 0.30), 1, accuracy: 1e-9, "暗脸全额美白")
        XCTAssertLessThan(G.toneLiftScale(faceMeanLuma: 0.55), 1, "正常偏亮的室内就要开始收力")
        XCTAssertGreaterThan(G.toneLiftScale(faceMeanLuma: 0.55), 0.6, "收力要有渐变，不许一步跳到底")
        XCTAssertEqual(G.toneLiftScale(faceMeanLuma: 0.90), 0.25, accuracy: 1e-9, "亮脸只留底噪")
        XCTAssertEqual(G.toneLiftScale(faceMeanLuma: 1.2), 0.25, accuracy: 1e-9, "越界输入也要夹到下限")
        var last = CGFloat(1.01)
        for k in 0...24 {
            let s = G.toneLiftScale(faceMeanLuma: CGFloat(k) / 20)
            XCTAssertLessThanOrEqual(s, last + 1e-9, "增益必须单调不增: k=\(k), s=\(s)")
            XCTAssertGreaterThanOrEqual(s, 0.25 - 1e-9, "增益不得低于下限（滑杆要有可见台阶）")
            XCTAssertGreaterThan(s, 0, "增益为 0 会让亮暗场景切换时美白观感跳变")
            last = s
        }
    }

    /// 美白的「原始真实感」护栏：皮肤带斜率恒 1（R−B 不被压缩）+ 两端锚死 + 高光回拢。
    ///
    /// 实测依据（build 35 重写；量具 .tmp/replica_probe.swift = 真机关美颜截图 × 管线 1:1 复刻，
    /// 配对像素逐 bin）：
    ///   build 33 护黑曲线 → 段斜率 1.15/1.06/0.956 各异，CIToneCurve 在 gamma 域逐通道映射，
    ///     亮区 ΔR−B = −0.007…−0.016、Δsat = −0.020…−0.028 —— 白了但发灰发冷（用户反馈「变灰失真」）；
    ///   皮肤带斜率恒 1（现） → 带内三通道抬升一致，复刻亮区 ΔR−B 收窄到 ±0.008；
    ///     加性平移的物理饱和代价由 Step 8.5 skinSatRestore 门控回补，最终 Δsat ≈ 0、ΔR−B ≥ 0。
    /// 所以锁死的是「皮肤带内三控制点共线 y = x + lift + 两端锚死」这个形态，不是某个具体系数。
    /// 另：CIToneCurve 缺 inputPoint4 时输出全 0（.tmp/probe_curve.swift 探针实证），
    /// 五点一个都不能少 —— 计数断言就是防回归哨兵。
    func testToneCurveProtectsBlackFloor() {
        // 前三项就是曲线的全程实际取值（toneLift(0)=0.020、默认档 0.0783、满档 0.110）；
        // 0.205 是被否掉的更早上限，留着是为了证明「护栏管的是形态，不是某个数」。
        for lift in [CGFloat(0.020), 0.0783, 0.110, 0.205] {
            let p = G.toneCurvePoints(lift: lift)
            XCTAssertEqual(p.count, 5, "CIToneCurve 必须五点齐备，缺 inputPoint4 输出全 0（probe_curve 探针）")
            XCTAssertEqual(p["inputPoint0"]!.y, 0, accuracy: 1e-9, "黑场必须锚住，否则整脸起灰雾")
            XCTAssertEqual(p["inputPoint4"]!.y, 1, accuracy: 1e-9, "白场必须锚住，否则高光被压成死白")
            // 皮肤带（0.26…0.84）三控制点共线 y = x + lift：带内斜率恒 1 → 三通道抬升一致 → R−B 不变
            for (x, key) in [(CGFloat(0.26), "inputPoint1"),
                             (CGFloat(0.55), "inputPoint2"),
                             (CGFloat(0.84), "inputPoint3")] {
                XCTAssertEqual(p[key]!.x, x, accuracy: 1e-9, "带内锚点 x 不得移动: \(key)")
                XCTAssertEqual(p[key]!.y, min(0.999, x + lift), accuracy: 1e-9,
                               "带内必须均匀平移 +lift（R−B 保持的前提）: \(key)")
            }
            // 高光段 0.84→1 的斜率必须 < 皮肤带斜率：亮环境把高光拉回来，防死白
            let highSlope = (1 - p["inputPoint3"]!.y) / (1 - p["inputPoint3"]!.x)
            let bandSlope = (p["inputPoint2"]!.y - p["inputPoint1"]!.y) / (p["inputPoint2"]!.x - p["inputPoint1"]!.x)
            XCTAssertLessThan(highSlope, bandSlope + 1e-9, "高光段不得比皮肤带抬得更狠，否则亮环境死白")
            // 单调不减（曲线打结会出反色带）
            let ys = (0...4).map { p["inputPoint\($0)"]!.y }
            for k in 1..<ys.count {
                XCTAssertGreaterThanOrEqual(ys[k], ys[k - 1] - 1e-9, "曲线必须单调: \(ys)")
            }
        }
    }

    // MARK: 遮罩几何

    func testExpandedRectGrowsAsymmetrically() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 300)
        let e = G.expanded(rect, side: 0.15, top: 0.35, bottom: 0.10)
        XCTAssertEqual(e.minX, 70, accuracy: 1e-9)
        XCTAssertEqual(e.width, 260, accuracy: 1e-9)
        XCTAssertEqual(e.minY, 70, accuracy: 1e-9, "bottom-left 坐标系：下巴向下扩")
        XCTAssertEqual(e.height, 435, accuracy: 1e-9, "额头向上扩 35%")
        XCTAssertEqual(e.maxX, rect.maxX + 30, accuracy: 1e-9)
    }

    func testEllipseTransformIsPureScalePlusTranslation() {
        let t = G.ellipseTransform(center: CGPoint(x: 50, y: 60), rx: 10, ry: 20)
        XCTAssertEqual(t.a, 10, accuracy: 1e-12)
        XCTAssertEqual(t.d, 20, accuracy: 1e-12)
        XCTAssertEqual(t.b, 0, accuracy: 1e-12)
        XCTAssertEqual(t.c, 0, accuracy: 1e-12)
        XCTAssertEqual(t.tx, 50, accuracy: 1e-12)
        XCTAssertEqual(t.ty, 60, accuracy: 1e-12)
        XCTAssertTrue(t.isFiniteFixture)
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1).applying(t)
        XCTAssertEqual(unit, CGRect(x: 50, y: 60, width: 10, height: 20))
    }

    // MARK: 多脸选择

    func testSelectFaceIndicesEmptyAndDegenerate() {
        XCTAssertEqual(G.selectFaceIndices(areas: []), [])
        XCTAssertEqual(G.selectFaceIndices(areas: [0, 0, 0]), [], "零面积框一律丢弃")
        XCTAssertEqual(G.selectFaceIndices(areas: [-1, 0]), [])
    }

    func testSelectFaceIndicesOrdersByAreaDescending() {
        XCTAssertEqual(G.selectFaceIndices(areas: [1, 10, 5]), [1, 2, 0])
        XCTAssertEqual(G.selectFaceIndices(areas: [7]).count, 1)
    }

    func testSelectFaceIndicesCapsAtMaxFaces() {
        let areas: [CGFloat] = [60, 50, 40, 30, 20, 10]
        let picked = G.selectFaceIndices(areas: areas)
        XCTAssertEqual(picked, [0, 1, 2, 3])
        XCTAssertEqual(picked.count, G.maxFaces)
        XCTAssertEqual(G.selectFaceIndices(areas: areas, maxFaces: 1), [0])
    }

    func testSelectFaceIndicesDropsTinySecondaryFaces() {
        // 主脸 1.0，次脸 0.5 通过（≥6%），0.02 太小被丢弃
        XCTAssertEqual(G.selectFaceIndices(areas: [1.0, 0.5, 0.02]), [0, 1])
        // 边界：正好等于阈值时保留
        let edge = G.minSecondaryAreaRatio
        XCTAssertEqual(G.selectFaceIndices(areas: [1.0, edge]), [0, 1])
    }

    // MARK: 逐帧平滑

    func testSmoothRectsFallsBackToCurrentWhenCountsDiffer() {
        let a = CGRect(x: 0, y: 0, width: 10, height: 20)
        let b = CGRect(x: 30, y: 40, width: 10, height: 20)
        XCTAssertEqual(G.smoothRects(previous: [], current: [a, b], alpha: 0.3), [a, b])
        XCTAssertEqual(G.smoothRects(previous: [a], current: [a, b], alpha: 0.3), [a, b],
                     "脸数变化时直接采用新值，避免遮罩套到别的脸上")
    }

    func testSmoothRectsBlendsElementWise() {
        let old = CGRect(x: 0, y: 0, width: 100, height: 100)
        let new = CGRect(x: 10, y: 20, width: 120, height: 80)
        let out = G.smoothRects(previous: [old], current: [new], alpha: 0.5)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0], CGRect(x: 5, y: 10, width: 110, height: 90))
    }

    func testSmoothRectFromZeroSnapsToNew() {
        let new = CGRect(x: 7, y: 9, width: 40, height: 50)
        XCTAssertEqual(G.smoothRect(.zero, new, 0.3), new)
    }

    // MARK: 次脸五官近似

    func testApproximateFeaturesLandInsideFaceBox() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 200)
        let f = G.approximateFeatures(faceRect: rect)
        XCTAssertEqual(f.leftEye, CGPoint(x: 30, y: 124))
        XCTAssertEqual(f.rightEye, CGPoint(x: 70, y: 124))
        XCTAssertEqual(f.mouth, CGPoint(x: 50, y: 40))
        for p in [f.leftEye, f.rightEye, f.mouth] {
            XCTAssertTrue(rect.contains(p), "五官近似点必须落在人脸框内: \(p)")
        }
        XCTAssertLessThan(f.mouth.y, f.leftEye.y, "bottom-left 坐标系：嘴在眼睛下方")
    }

    func testApproximateFeaturesFollowOffsetRect() {
        let rect = CGRect(x: 200, y: 100, width: 80, height: 160)
        let f = G.approximateFeatures(faceRect: rect)
        XCTAssertEqual(f.leftEye.x, 224, accuracy: 1e-9)
        XCTAssertEqual(f.mouth.x, rect.midX, accuracy: 1e-9)
        XCTAssertEqual(f.mouth.y, 132, accuracy: 1e-9)
    }

    // MARK: 节流与清理常量

    func testDetectionAndStaleConstantsStayReasonable() {
        XCTAssertGreaterThan(G.warmupFrames, 0)
        XCTAssertLessThan(G.warmupFrames, 35, "启动期无美颜的窗口不能比旧实现更长")
        XCTAssertEqual(G.detectionStride, 3)
        XCTAssertGreaterThan(G.staleFaceThreshold, 0)
        XCTAssertLessThanOrEqual(G.staleFaceThreshold * G.detectionStride, 15,
                                 "丢脸后遮罩残留应远快于旧实现的 10 次检测")
    }

    // MARK: 运动自适应跟踪（治「快速移动会有光圈」）

    /// 自适应 α 必须有界、单调，且**静止时恰好等于旧实现的 0.30**——
    /// 静止防抖一点不能变（否则遮罩边缘会重新呼吸），只有动起来才贴紧。
    func testAdaptiveAlphaIsBoundedAndMonotonic() {
        let face = CGRect(x: 200, y: 300, width: 230, height: 300)
        XCTAssertEqual(G.trackAlphaMin, 0.30, accuracy: 1e-9)
        XCTAssertLessThan(G.trackAlphaMax, 1.0, "上限不给到 1：关键点本身有 ±1px 抖动，瞬移等于把抖动透到遮罩上")
        XCTAssertEqual(G.adaptiveAlpha(from: face, to: face), G.trackAlphaMin, accuracy: 1e-9,
                       "静止时的平滑强度必须与旧实现一致")

        var previous = G.trackAlphaMin
        var px = 0.0
        while px <= 120 {
            let a = G.adaptiveAlpha(from: face, to: face.offsetBy(dx: px, dy: 0))
            XCTAssertTrue((G.trackAlphaMin...G.trackAlphaMax).contains(a), "α 越界: \(a) @\(px)px")
            XCTAssertGreaterThanOrEqual(a, previous, "位移越大必须贴得越紧: \(px)px")
            previous = a
            px += 6
        }
        XCTAssertEqual(G.adaptiveAlpha(from: face, to: face.offsetBy(dx: 120, dy: 0)),
                       G.trackAlphaMax, accuracy: 1e-9, "位移超满程阈值应取满 α")
        // 人凑近镜头（尺寸突变，中心没动）同样要贴住，不能只认平移
        XCTAssertGreaterThan(G.adaptiveAlpha(from: face, to: CGRect(x: face.minX - 34, y: face.minY - 45,
                                                                   width: 298, height: 390)),
                             G.trackAlphaMin + 0.2, "缩放位移也必须触发高 α")
    }

    /// `advance` 的 snap 死区：静止时不产生位移、不标脏遮罩缓存（否则白重建渐变遮罩）。
    func testAdvanceHasSnapDeadband() {
        let face = CGRect(x: 200, y: 300, width: 230, height: 300)
        XCTAssertTrue(G.advance(face, toward: face).0.equalTo(face))
        XCTAssertFalse(G.advance(face, toward: face).1, "已对齐不许再标脏缓存")
        XCTAssertFalse(G.advance(face, toward: face.offsetBy(dx: 0.1, dy: 0)).1,
                       "亚像素级抖动应被死区吃掉")
        XCTAssertFalse(G.advance(face, toward: .zero).1, "没有目标就不动")
        let big = G.advance(face, toward: face.offsetBy(dx: 40, dy: 0))
        XCTAssertTrue(big.1)
        XCTAssertGreaterThan(big.0.midX, face.midX)
        XCTAssertLessThan(big.0.midX, face.midX + 40, "必须是一步收敛，不是瞬移")
    }

    /// 节流随位移降级：静止 3 帧一检（省算力），一动就逐帧检；复检触发必须早于贴满 α。
    func testStrideDropsTo1DuringFastMotion() {
        XCTAssertEqual(G.stride(forMotion: 0), G.detectionStride)
        XCTAssertEqual(G.stride(forMotion: G.fastMotionRatio * 0.9), G.detectionStride)
        XCTAssertEqual(G.stride(forMotion: G.fastMotionRatio), 1)
        XCTAssertEqual(G.stride(forMotion: 0.9), 1)
        XCTAssertLessThan(G.fastMotionRatio, G.trackFullMotionRatio,
                          "「该复检」要比「贴满 α」更早触发，否则目标本身就过时了")
    }

    /// 退路门控（关键点掉线时用的矩形脸框）必须完全落在检测框内，否则软边亮弧会压在
    /// 背景和头发上 = 用户报的「光圈」。宿主机实测：旧参数 8524 个环境像素被改、峰值差 52/255。
    func testFallbackGateStaysInsideFaceBox() {
        let rect = CGRect(x: 100, y: 200, width: 200, height: 300)
        guard let gate = G.gateSpec(for: BeautyFilterManager.TrackedFace(rect: rect)) else {
            return XCTFail("退路门控不应为空")
        }
        XCTAssertEqual(G.faceExpand.side, 0, accuracy: 1e-9, "左右一律不外扩：脸框两侧就是背景/耳朵")
        XCTAssertLessThanOrEqual(G.faceExpand.bottom, 0.02, "下巴以下不外扩，避免抬脖子")
        XCTAssertLessThan(G.faceGateOuter, 1.0, "软边外沿必须在脸框以内，否则亮边糊到环境")
        XCTAssertGreaterThan(G.faceGateOuter, G.faceGateInner, "保留软边带宽，不许退化成硬边割脸")
        // 实际几何：左右外沿不超出脸框，上方外扩不超过 30% 脸框高（旧值是 36% + 左右 12%）
        let rx = gate.rect.width / 2 * gate.outer
        XCTAssertLessThanOrEqual(rx, rect.width / 2 + 1e-6, "退路椭圆左右不得越过脸框")
        let reach = (gate.rect.midY + gate.rect.height / 2 * gate.outer - rect.maxY) / rect.height
        XCTAssertLessThanOrEqual(reach, 0.30 + 1e-6, "退路上沿外扩 \(reach) 超过 0.30 会吃到头发")
    }

    /// 滞后回归：仿真 450 px/s 的镜头平移（30 fps、脸高 300 px），
    /// 比较三种口径的稳态滞后。宿主机量算（.tmp/color/beauty_lag.swift）：
    /// 现装 120 px / 每帧推进 50 px / 定稿（每帧推进 + 自适应 α + 快移逐帧检）19 px。
    func testTrackingLagStaysBelowHaloThreshold() {
        let w: CGFloat = 230, h: CGFloat = 300
        func lag(_ mode: Int) -> CGFloat {
            var cur = CGRect(x: 0, y: 0, width: w, height: h)
            var lastDetected = cur
            var sum: CGFloat = 0, n: CGFloat = 0
            for frame in 0..<240 {
                let target = CGRect(x: CGFloat(frame) * 15, y: 0, width: w, height: h)
                let need = frame % 3 == 0 || (mode == 2 && G.motionAmount(lastDetected, target) >= G.fastMotionRatio)
                if need { lastDetected = target }
                switch mode {
                case 0:  // 现装：只在检测帧更新，固定 α
                    if frame % 3 == 0 { cur = G.smoothRect(cur, lastDetected, G.trackAlphaMin) }
                case 1:  // 只加「每帧推进」
                    cur = G.smoothRect(cur, lastDetected, G.trackAlphaMin)
                default:  // 定稿
                    cur = G.advance(cur, toward: lastDetected).0
                }
                if frame > 30 { sum += abs(cur.midX - target.midX); n += 1 }
            }
            return n > 0 ? sum / n : 0
        }
        let legacy = lag(0), perFrame = lag(1), fixed = lag(2)
        XCTAssertGreaterThan(legacy, h * 0.2, "仿真若不再复现旧滞后（实测 120 px），这条回归已失去意义")
        XCTAssertLessThanOrEqual(fixed, h * 0.08, "稳态滞后 \(fixed) px 会把提亮区留在脸后 → 光圈")
        XCTAssertLessThanOrEqual(fixed * 4, legacy, "定稿必须比旧口径至少好 4 倍")
        XCTAssertLessThan(fixed, perFrame, "自适应 α + 快移逐帧检要在「每帧推进」之上再降一截")
    }

    /// 遮罩缓存以 [TrackedFace] 为键，相等性算错就会串帧。
    func testTrackedFaceEqualityCoversRectAndLandmarks() {
        typealias Face = BeautyFilterManager.TrackedFace
        let a = Face(rect: CGRect(x: 1, y: 2, width: 3, height: 4),
                    leftEye: CGPoint(x: 2, y: 3),
                    rightEye: CGPoint(x: 4, y: 3),
                    mouth: CGPoint(x: 3, y: 1),
                    hasLandmarks: true)
        XCTAssertEqual(a, a)
        var b = a
        b.rect = b.rect.offsetBy(dx: 1, dy: 0)
        XCTAssertNotEqual(a, b, "人脸框移动必须让缓存失效")
        var c = a
        c.mouth = CGPoint(x: 3, y: 2)
        XCTAssertNotEqual(a, c, "五官点位变化必须让缓存失效")
        var d = a
        d.hasLandmarks = false
        XCTAssertNotEqual(a, d)
    }
}

// MARK: - 分享不收费（传播优先）回归护栏

/// 分享和导出是这款 App 唯一的自然传播链路，历史上曾被当成 Pro 卖点拦过一次，
/// 但那把锁既拦不住分享（成片本来就会自动存进系统相册），又把用户最想发出去
/// 的那一刻变成了付费墙。这里用源码断言钉住「输出内容不收费」这条线。
final class ShareAccessTests: XCTestCase {

    private func source(replacing suffix: String, with relative: String) throws -> String {
        let path = #filePath.replacingOccurrences(of: suffix, with: relative)
        guard FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("\(relative) source is not reachable here")
        }
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    /// 播放页操作栏里不允许再出现 Pro 判定、弹付费墙或锁角标。
    func testActionBarHasNoProGate() throws {
        let source = try source(
            replacing: "DualMirrorRecorderTests/CoreLogicTests.swift",
            with: "DualMirrorRecorder/VideoPlayerView.swift"
        )
        guard let start = source.range(of: "private var actionBar: some View"),
              let end = source.range(of: "// MARK: - Actions",
                                     range: start.upperBound..<source.endIndex) else {
            return XCTFail("actionBar 结构变了，需要同步更新这条护栏")
        }
        let actionBar = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertFalse(actionBar.contains("isPro"), "分享/导出到相册不能再用 Pro 状态拦截")
        XCTAssertFalse(actionBar.contains("showPaywall"), "点分享不应弹付费墙")
        XCTAssertFalse(actionBar.contains("lock.fill"), "操作按钮不应再显示锁角标")
        XCTAssertTrue(actionBar.contains("showShareSheet = true"), "分享按钮应直接打开系统分享面板")
        XCTAssertTrue(actionBar.contains("exportToPhotos()"), "导出相册按钮应直接写相册")
    }

    /// 不拦截不等于放弃转化：播放页要留一条免费用户可见、需要主动点击的升级提示。
    func testPlayerKeepsNonBlockingUpsell() throws {
        let source = try source(
            replacing: "DualMirrorRecorderTests/CoreLogicTests.swift",
            with: "DualMirrorRecorder/VideoPlayerView.swift"
        )
        XCTAssertTrue(source.contains("L10n.proUpsellHint"), "播放页应保留升级提示")
        XCTAssertTrue(source.contains("if !purchaseManager.isPro"), "提示只应对免费用户展示")
        XCTAssertTrue(source.contains("showPaywall = true"), "提示点击后仍要能进入付费墙")
    }

    /// 提示文案 11 语种齐全，且只承诺已验证的真实差异（品牌水印 / 4K / 时长上限）。
    func testProUpsellHintCoversAllLanguages() throws {
        let source = try source(
            replacing: "DualMirrorRecorderTests/CoreLogicTests.swift",
            with: "DualMirrorRecorder/Localization.swift"
        )
        guard let line = source.split(separator: "\n")
            .first(where: { $0.contains("static let proUpsellHint = t(") }) else {
            return XCTFail("proUpsellHint 未定义")
        }
        let labels = ["zh", "zhHant", "en", "de", "fr", "ja", "ko", "ar", "es", "pt", "th"]
        var values: [String: String] = [:]
        for label in labels {
            guard let head = line.range(of: "\(label): \"") else {
                XCTFail("proUpsellHint 缺少 \(label) 语种")
                continue
            }
            let rest = line[head.upperBound...]
            guard let close = rest.firstIndex(of: "\"") else {
                XCTFail("proUpsellHint/\(label) 字符串未闭合")
                continue
            }
            values[label] = String(rest[..<close])
        }
        XCTAssertEqual(values.count, labels.count)
        for label in labels {
            let value = values[label] ?? ""
            XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "proUpsellHint/\(label) 为空")
            XCTAssertTrue(value.contains("4K"), "proUpsellHint/\(label) 应提到 4K：\(value)")
        }
        XCTAssertTrue(values["zh"]?.contains("水印") == true, "中文应说明去水印")
        XCTAssertTrue(values["en"]?.lowercased().contains("watermark") == true, "英文应说明去水印")
        XCTAssertFalse(L10n.proUpsellHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

// MARK: - 「美颜效果持续优化」口径护栏

/// 美颜是端侧算法，效果会随版本继续调整。为避免把当前效果当成永久承诺，
/// 引导页第 2 页、设置→美颜 说明、更新卡片美颜说明三处都要写明「持续优化」。
final class BeautyOngoingNoteTests: XCTestCase {

    private func localizationLine(for key: String) throws -> Substring {
        let path = #filePath.replacingOccurrences(
            of: "DualMirrorRecorderTests/CoreLogicTests.swift",
            with: "DualMirrorRecorder/Localization.swift"
        )
        guard FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("Localization.swift source is not reachable here")
        }
        let source = try String(contentsOfFile: path, encoding: .utf8)
        guard let line = source.split(separator: "\n")
            .first(where: { $0.contains("static let \(key) = t(") }) else {
            XCTFail("\(key) 未定义")
            return ""
        }
        return line
    }

    private func value(ofLabel label: String, in line: Substring) -> String? {
        guard let head = line.range(of: "\(label): \"") else { return nil }
        let rest = line[head.upperBound...]
        guard let close = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<close])
    }

    /// 三处入口、11 语种，每种语言都必须带上「持续优化」的说法。
    func testOngoingOptimizationNoteCoversAllPlacementsAndLanguages() throws {
        let markers: [(String, String)] = [
            ("zh", "持续优化"),
            ("zhHant", "持續優化"),
            ("en", "improving"),
            ("de", "verbessert"),
            ("fr", "s'améliorer"),
            ("ja", "改善"),
            ("ko", "개선"),
            ("ar", "التحسين"),
            ("es", "mejorando"),
            ("pt", "melhorando"),
            ("th", "ดีขึ้น")
        ]
        for key in ["onboardingPage2Body", "beautyDescription"] {
            let line = try localizationLine(for: key)
            for (label, marker) in markers {
                guard let value = value(ofLabel: label, in: line) else {
                    XCTFail("\(key) 缺少 \(label) 语种")
                    continue
                }
                XCTAssertTrue(value.contains(marker),
                              "\(key)/\(label) 未写明美颜持续优化（应含「\(marker)」）：\(value)")
            }
        }
    }

    /// 运行时取值也要带上这句（防止只改了源文件、当前语言却漏配）。
    func testOngoingOptimizationNoteIsLiveInCurrentLanguage() {
        let runtime: [String] = [
            L10n.onboardingPage2Body,
            L10n.beautyDescription
        ]
        let latinMarkers = ["improving", "verbessert", "s'améliorer", "mejorando", "melhorando"]
        let cjkMarkers = ["持续优化", "持續優化", "改善", "개선"]
        let otherMarkers = ["التحسين", "ดีขึ้น"]
        let allMarkers = latinMarkers + cjkMarkers + otherMarkers
        for body in runtime {
            XCTAssertTrue(allMarkers.contains { body.contains($0) },
                          "当前语言的美颜说明缺少持续优化口径：\(body)")
        }
    }
}

private extension CGAffineTransform {
    /// True when all six components are finite numbers (no NaN / inf).
    var isFiniteFixture: Bool {
        a.isFinite && b.isFinite && c.isFinite && d.isFinite && tx.isFinite && ty.isFinite
    }
}

// MARK: - 美颜管线形态（美白 + 淡化皱纹为主，不许退回整脸糊皮）

/// 源码级护栏：美颜管线的「做法」比数值更容易被顺手改回去（例如又把 screen 白叠加或
/// 高比例磨皮加回来），这里直接钉住管线形态，与 BeautyGeometryTests 的曲线断言互补。
final class BeautyPipelineShapeTests: XCTestCase {

    /// 门控几何断言与源码护栏写在同一处，共用 BeautyGeometry 简写（另见 BeautyGeometryTests）。
    private typealias G = BeautyFilterManager.BeautyGeometry

    private var managerSource: String {
        get throws {
            let path = #filePath.replacingOccurrences(
                of: "DualMirrorRecorderTests/CoreLogicTests.swift",
                with: "DualMirrorRecorder/BeautyFilterManager.swift")
            guard FileManager.default.fileExists(atPath: path) else {
                throw XCTSkip("BeautyFilterManager.swift source is not reachable here")
            }
            return try String(contentsOfFile: path, encoding: .utf8)
        }
    }

    /// 取 applyVideoBeauty 函数体（到下一个 MARK 为止）。
    private func pipelineBody() throws -> String {
        let source = try managerSource
        guard let start = source.range(of: "private func applyVideoBeauty(to "),
              let end = source.range(of: "// MARK: - Face Detection",
                                     range: start.upperBound..<source.endIndex) else {
            XCTFail("applyVideoBeauty 结构变了，需要同步更新这条护栏")
            return ""
        }
        return String(source[start.lowerBound..<end.lowerBound])
    }

    /// 剔除整行注释后再做计数：build 32 删步骤时留下的说明注释里会提到被删滤镜的名字
    /// （例如「曾经的 CIMaximumCompositing 高光护栏」），直接 count 会把它算成一处代码。
    private func codeOnly(_ body: String) -> String {
        body.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    func testWhiteningUsesToneCurveNotScreenOverlay() throws {
        let body = try pipelineBody()
        XCTAssertTrue(body.contains("CIToneCurve"), "美白必须走 CIToneCurve（两端锚定，不产生灰雾）")
        XCTAssertTrue(body.contains("BeautyGeometry.toneCurvePoints"),
                      "曲线控制点必须取自 toneCurvePoints，避免正式链路和预热/单测各写一份")
        XCTAssertFalse(body.contains("CIScreenBlendMode"),
                       "不许退回 screen 白叠加：实测会把 P5 暗部一起抬 8 点，整脸发灰起雾")
    }

    /// 曝光自适应护栏：美白抬升必须真的乘上亮度增益、亮度采样必须存在。
    /// 否则下次调参把乘法删掉，亮环境会静默退回「死白面具」（真机截图复盘的回归项）。
    func testWhiteningIsExposureAdaptive() throws {
        let body = try pipelineBody()
        XCTAssertTrue(body.contains("toneLiftScale"),
                      "美白抬升必须乘以 BeautyGeometry.toneLiftScale（亮度自适应增益）")
        XCTAssertTrue(body.contains("lastSampledFaceLuma"),
                      "增益必须来自采样缓存 lastSampledFaceLuma")
        XCTAssertTrue(try managerSource.contains("CIAreaAverage"),
                      "脸部亮度采样（CIAreaAverage）必须存在")
    }

    /// 失真护栏：淡皱必须带「深阴影保护」（按暗部深度衰减混合）。
    /// 真机截图复盘：max-lift 分不清细纹与眼窝/鼻侧影，常数 liftMask 把结构暗部一起
    /// 往均值抬（build 32 α=0.837 抬 84%），近景顺光就是「水彩晕染」——
    /// 回退成常数 liftMask（哪怕 α 调轻）都会复现失真。
    func testDerinkleProtectsDeepShading() throws {
        let body = try pipelineBody()
        XCTAssertTrue(body.contains("CISubtractBlendMode"),
                      "必须用 toned−blurred（CISubtractBlendMode）计算暗部深度")
        XCTAssertTrue(body.contains("depthLiftMaskSlopeAndBias"),
                      "lift mask 必须由深度保护曲线 depthLiftMaskSlopeAndBias 驱动")
        XCTAssertTrue(body.contains("CIColorClamp"),
                      "深度 mask 需要 CIColorClamp 收口到 [0, liftAlpha]")
        XCTAssertFalse(body.contains("CIColor(red: liftAlpha"),
                       "不许退回常数 liftMask（失真根源）")
    }

    /// 真实色彩护栏一：提亮只作用于皮肤区。
    /// 不门控时宿主机实测唇 L* +13.7、眼白 L* +7.3，真机截图里唇/颊 a* 比掉到 1.12（正常 ≥1.5），
    /// 用户侧表现就是「嘴唇发白、整脸像面具」。
    func testWhiteningIsGatedToSkinArea() throws {
        let body = try pipelineBody()
        XCTAssertTrue(body.contains("masks.toneMask"),
                      "美白必须用 toneMask（脸部 ∩ 皮肤）门控，唇/眼/鼻要保留原始色彩")
        XCTAssertTrue(try managerSource.contains("CIMinimumCompositing"),
                      "toneMask 必须由 faceMask ∩ skinMask 得到")
    }

    /// 真实色彩护栏二：加性美白的物理饱和损失必须有门控回补。
    /// 皮肤带斜率恒 1（build 35）= 加性平移，Δsat = −lift/(R+lift) 是物理代价
    /// （.tmp/replica_probe.swift 复刻 A/B 实测亮区 −0.012…−0.021）；
    /// build 36 美白抬档后代价变大，回补 1.06 → 1.07（1.07 实测收到 −0.005…−0.018；
    /// 1.08 的 ΔR−B 转入 +0.020 以上偏粉妆感）。删掉这步 = 静默退回「白了但发灰」。
    func testSaturationRestoreIsPresentAndGated() throws {
        let body = try pipelineBody()
        XCTAssertTrue(body.contains("BeautyGeometry.skinSatRestore"),
                      "美白后必须接 skinSatRestore 门控回补（加性平移的物理饱和代价）")
        XCTAssertTrue(body.contains("CIColorControls"),
                      "回补必须走 CIColorControls（hue 不动的等比通道差放大）")
        XCTAssertEqual(G.skinSatRestore, 1.07, accuracy: 1e-9,
                       "build 36 定档：与美白系数 0.090 配套，见 BeautyGeometry 注释")
    }

    // MARK: - build 36: Step 8.6 眼下提亮 + 气色腮红

    /// Step 8.6 的真实护栏：偏移必须是「线性域加性 bias + 局部椭圆门控」，不得变成全局色彩节点。
    /// 量化口径（.tmp/replica_probe2.swift，真机**关**美颜截图配对像素，i=0.6）：
    /// 眼下区 Δluma +0.025；颊区 ΔR−B +0.034、把磨皮美白的颊区 Δsat −0.025 拉回 −0.004。
    func testStep86UnderEyeAndCheekAreWiredAndGated() throws {
        let body = try pipelineBody()
        XCTAssertTrue(body.contains("BeautyGeometry.underEyeBias")
                      && body.contains("BeautyGeometry.cheekBias"),
                      "偏移量必须取自 BeautyGeometry 常量，不得内联魔法数")
        XCTAssertTrue(body.contains("underEyeGate") && body.contains("cheekGate"),
                      "两步偏移都必须有局部椭圆门控（resolvedRetouchGates 构建）")
        let src = try managerSource
        guard let gateFn = src.range(of: "private func resolvedRetouchGates(") else {
            XCTFail("resolvedRetouchGates 必须存在（门控与三张主遮罩同缓存同失效）")
            return
        }
        let gateEnd = src.index(gateFn.upperBound, offsetBy: 1200, limitedBy: src.endIndex) ?? src.endIndex
        let gateBody = String(src[gateFn.lowerBound..<gateEnd])
        XCTAssertTrue(gateBody.contains("CIMinimumCompositing"),
                      "gate 必须 ∩ toneMask（不越出皮肤区、不碰五官洞），不得旁路")
        guard let s86 = body.range(of: "Step 8.6"),
              let s9 = body.range(of: "Step 9:", range: s86.upperBound..<body.endIndex) else {
            XCTFail("Step 8.6/9 结构变了，需要同步更新这条护栏")
            return
        }
        let block = String(body[s86.lowerBound..<s9.lowerBound])
        let code = codeOnly(block)
        XCTAssertEqual(code.components(separatedBy: "inputBiasVector").count - 1, 2,
                       "Step 8.6 = 眼下 + 腮红两次 CIColorMatrix 偏移")
        // 两处 bias 向量的 w 都必须 = 0（w=1 → alpha 2.0 → 预乘解算毁图，探针 P2/P3 首轮实测）；
        // 表达式可能跨行，以 inputBiasVector 起点取 120 字符窗口内必现 "w: 0"
        var windows: [Substring] = []
        var idx = code.startIndex
        while let r = code.range(of: "inputBiasVector", range: idx..<code.endIndex) {
            let wEnd = code.index(r.lowerBound, offsetBy: 120, limitedBy: code.endIndex) ?? code.endIndex
            windows.append(code[r.lowerBound..<wEnd])
            idx = r.upperBound
        }
        XCTAssertEqual(windows.count, 2, "两处 bias 向量都要检查 w 通道")
        for w in windows {
            XCTAssertTrue(w.contains("w: 0"),
                          "bias 向量 w 必须 = 0（w=1 → alpha 2.0 → 预乘解算毁图）: \(w.prefix(60))…")
        }
        XCTAssertTrue(block.contains("retouchBiasScale"),
                      "偏移量必须随强度走 retouchBiasScale（与美白同曲线，低强度不喧宾夺主）")
    }

    /// Step 8.6 几何标定：眼下椭圆锚眼点下方 1.5·eyeRy（避开眼洞），颊椭圆锚颧骨。
    /// 真机截图标定（@ rect.width 165、眼点 y 359）：眼下中心 ≈(155/240, 326.8)、
    /// 颊中心 ≈(144.9/250.1, 311.8)，与探针 hand-drawn 几何（replica_probe2）同位。
    func testStep86RegionGeometryAnchorsOnEyes() {
        var face = BeautyFilterManager.TrackedFace()
        face.rect = CGRect(x: 115, y: 207, width: 165, height: 247)
        face.leftEye = CGPoint(x: 155, y: 359)
        face.rightEye = CGPoint(x: 240, y: 359)
        face.hasLandmarks = true

        let under = G.underEyeRegions(for: face)
        XCTAssertEqual(under.count, 2)
        let eyeRy = CGFloat(165 * 0.13), eyeRx = CGFloat(165 * 0.18)
        for (u, eye) in zip(under, [face.leftEye, face.rightEye]) {
            XCTAssertEqual(u.center.x, eye.x, accuracy: 0.01, "眼下区必须正对眼睛下方")
            XCTAssertEqual(u.center.y, eye.y - eyeRy * 1.5, accuracy: 0.01,
                           "中心在眼点下方 1.5·eyeRy：上缘不压进被挖掉的眼洞")
            XCTAssertEqual(u.rx, eyeRx * 0.9, accuracy: 0.01)
            XCTAssertEqual(u.ry, eyeRy * 0.45, accuracy: 0.01)
        }

        let cheek = G.cheekRegions(for: face)
        XCTAssertEqual(cheek.count, 2)
        let dx = CGFloat(85) / 2 + 165 * 0.18 * 0.34
        let dy = 165 * 0.13 * 2.2
        XCTAssertEqual(cheek[0].center.x, 197.5 - dx, accuracy: 0.01, "左颊在眼外角外侧")
        XCTAssertEqual(cheek[1].center.x, 197.5 + dx, accuracy: 0.01, "右颊在眼外角外侧")
        for c in cheek {
            XCTAssertEqual(c.center.y, 359 - dy, accuracy: 0.01, "颧骨高度 = 眼点下方 2.2·eyeRy")
            XCTAssertEqual(c.rx, 165 * 0.12, accuracy: 0.01)
            XCTAssertEqual(c.ry, 165 * 0.085, accuracy: 0.01)
        }
    }

    /// 无关键点的次脸走近似眼点（同五官洞策略）；脸框无效 / 眼点缺失时整步跳过。
    func testStep86RegionsFallbackAndBailOut() {
        var face = BeautyFilterManager.TrackedFace()
        face.rect = CGRect(x: 0, y: 0, width: 200, height: 300)
        // hasLandmarks = false → approximateFeatures：眼在 0.30/0.70 宽、0.62 高
        let under = G.underEyeRegions(for: face)
        XCTAssertEqual(under.count, 2)
        XCTAssertEqual(under[0].center.x, 200 * 0.30, accuracy: 0.01)
        XCTAssertEqual(under[1].center.x, 200 * 0.70, accuracy: 0.01)
        XCTAssertEqual(under[0].center.y, 300 * 0.62 - 200 * 0.13 * 1.5, accuracy: 0.01)
        XCTAssertEqual(G.cheekRegions(for: face).count, 2)

        var broken = face
        broken.rect = .zero
        XCTAssertTrue(G.underEyeRegions(for: broken).isEmpty, "脸框无效必须跳过，不得生成越界椭圆")
        XCTAssertTrue(G.cheekRegions(for: broken).isEmpty)

        var noEyes = face
        noEyes.hasLandmarks = true   // 标了「有关键点」但眼点全空（Vision 关键点缺失）
        XCTAssertTrue(G.underEyeRegions(for: noEyes).isEmpty)
        XCTAssertTrue(G.cheekRegions(for: noEyes).isEmpty)
    }

    /// 偏移强度曲线与探针标定对齐：默认档 = 1.00（探针在 i=0.6 标定）、零强度归零、单调递增。
    func testRetouchBiasScaleCalibratedToProbe() {
        XCTAssertEqual(G.retouchBiasScale(intensity: 0.6), 1.0, accuracy: 0.01,
                       "归一锚点 = pow(0.6, 0.85)：探针标定值在默认档原样生效")
        XCTAssertEqual(G.retouchBiasScale(intensity: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(G.retouchBiasScale(intensity: 1), 1.543, accuracy: 0.01)
        for k in 1..<20 {
            XCTAssertLessThan(G.retouchBiasScale(intensity: Float(k) / 20),
                              G.retouchBiasScale(intensity: Float(k + 1) / 20),
                              "偏移强度必须随滑杆单调递增")
        }
    }

    /// 偏移量定值 pin（探针标定值；改之前先重跑 .tmp/replica_probe2.swift 拿新量化数据）。
    func testStep86BiasValues() {
        XCTAssertEqual(G.underEyeBias, 0.035, accuracy: 1e-9)
        XCTAssertEqual(G.cheekBias.r, 0.020, accuracy: 1e-9)
        XCTAssertEqual(G.cheekBias.g, 0.0, accuracy: 1e-9)
        XCTAssertEqual(G.cheekBias.b, -0.008, accuracy: 1e-9)
    }

    /// 真实色彩护栏二：不许再加全局降饱和「去黄」。
    /// 宿主机实测：降饱和 0.12 让肤色 ΔC* 从 −3.24 掉到 −5.09、唇色 ΔC* 从 −1.40 掉到 −4.28，
    /// 色偏反而从 3.51 涨到 5.25——纯粹是把脸洗灰。
    /// 灰雾护栏：色彩步骤不得出现「一刀切降饱和」。
    /// 宿主机实测：全局降饱和只会让肤色和唇色一起发灰（build 31 之前的老坑）。
    /// 唯一允许的 CIColorControls 是 Step 8.5 的皮肤门控饱和**回补**（skinSatRestore = 1.07 > 1，
    /// hue 不动的通道差放大，抵消加性美白的物理饱和损失，见 testSaturationRestoreIsPresentAndGated）；
    /// 一旦有人把它改成 < 1 的降饱和或另起一刀切节点，这条会直接报警。
    func testNoGlobalDesaturationInBeautyChain() throws {
        let body = codeOnly(try pipelineBody())
        let satLines = body.split(separator: "\n").filter { $0.contains("inputSaturation") }
        XCTAssertEqual(satLines.count, 1,
                       "inputSaturation 只允许出现一次（Step 8.5 门控回补），不得另起色彩节点")
        XCTAssertTrue(satLines[0].contains("BeautyGeometry.skinSatRestore"),
                      "inputSaturation 必须取自 skinSatRestore，不得内联魔法数")
        XCTAssertEqual(body.components(separatedBy: "CIColorControls").count - 1, 1,
                       "CIColorControls 只允许 Step 8.5 这一处")
        XCTAssertGreaterThan(G.skinSatRestore, 1, "回补必须是放大通道差（>1）；< 1 就是当年的全局降饱和老坑")
        XCTAssertLessThanOrEqual(G.skinSatRestore, 1.08, "过强回补会 Δsat 转正、暖度 +0.02 以上，出现粉妆感（复刻 A/B 实测 1.10 过冲）")
    }

    /// 灰雾护栏：磨皮/淡皱遮罩必须把眉毛挖洞。
    /// max(模糊, 原图) 只会「把暗的抬到局部均值」，分不清皱纹与眉毛；宿主机实测
    /// 不挖眉毛时眉毛对比只剩 85.5%，挖后回到 91.0%——「眉毛眼线变灰」是用户
    /// 说「灰蒙蒙」最直接的来源，回退成不挖就会重现。
    func testSkinMaskPunchesBrowHoles() throws {
        let src = try managerSource
        XCTAssertTrue(src.contains("leftEyebrow"), "必须取 Vision 眉毛关键点")
        XCTAssertTrue(src.contains("rightEyebrow"), "必须取 Vision 眉毛关键点")
        guard let start = src.range(of: "private func createSkinOnlyMask"),
              let end = src.range(of: "// MARK: - Filter Style",
                                  range: start.upperBound..<src.endIndex) else {
            XCTFail("createSkinOnlyMask 结构变了，需要同步更新这条护栏"); return
        }
        let body = String(src[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(body.contains("leftBrow") && body.contains("rightBrow"),
                      "皮肤遮罩必须按眉毛包围框挖洞，否则淡皱会把眉毛抬灰")
        XCTAssertTrue(body.contains("multiplyHole"), "眉毛保护区沿用 multiplyHole 软边")
    }

    // MARK: 门控几何（重点增强脸部 + 环境不受影响）

    /// 「真实下巴/眉线」推导皮肤范围：Vision 只提供 faceContour（颊→下巴→颊）与眉框，
    /// **没有** faceOval / forehead 区域，额头只能按三分法估算。这条锁死三条边界：
    /// 额头必须被纳入（否则额纹所在地上不到美白），下沿不得远超真实下巴，
    /// 左右不得超出脸颊（超出就是背景 —— 那是「对环境虚化」的根因）。
    func testSkinOvalCoversForeheadButStaysInsideCheeks() {
        let rect = CGRect(x: 100, y: 200, width: 200, height: 300)      // bottom-left：下巴 200，眉线 500
        let contour = CGRect(x: 95, y: 195, width: 210, height: 200)
        let brows = [CGRect(x: 120, y: 480, width: 60, height: 18),
                     CGRect(x: 220, y: 478, width: 60, height: 20)]
        let oval = G.skinOval(faceRect: rect, contour: contour, brows: brows)
        let browTop = brows.map { $0.maxY }.max()!
        let chinY = contour.minY
        let span = browTop - chinY

        XCTAssertGreaterThan(oval.maxY, browTop, "额头（额纹所在地）必须在皮肤范围内")
        XCTAssertEqual(oval.maxY - browTop, span * G.foreheadRatio, accuracy: 1e-6,
                       "发际只能估算，比例必须锁住：再大会把头顶头发卷进美白区")
        XCTAssertEqual(oval.minY, chinY - span * G.chinDropRatio, accuracy: 1e-6,
                       "下沿只让一点点，避免把脖子/衣领当皮肤")
        XCTAssertEqual(oval.width, contour.width * G.contourSideOutRatio, accuracy: 1e-6,
                       "轮廓可信（≥脸框宽一半）时以轮廓定宽：Vision bbox 含头发，bbox 定宽会把鬓角卷进美白区")
        XCTAssertEqual(oval.midX, rect.midX, accuracy: 1e-6, "必须与脸同轴，不能偏到耳朵")
        XCTAssertGreaterThan(oval.height, rect.height, "含额头的皮肤范围必须比矩形脸框高")
        XCTAssertTrue(G.sideOutRatio <= 1.10, "侧向最多外扩 10%，否则背景又会被卷进门控")
        // 发际只能估算，所以这个值由泄漏实验定档（.tmp/color/beauty_env3.swift 五/六节）：
        // 0.40 椭圆顶 786.16 够不到真值发际 819.20（额只 +5.94）；0.50 顶到 822.20（额 +10.73，
        // 满档头发 ΔL* 仍 +0.00）；0.56 起头发 ΔL* +0.09、高频掉到 99.37% —— 已经摸到头发了。
        XCTAssertEqual(G.foreheadRatio, 0.50, accuracy: 1e-9, "定档值变动必须重跑 env3 扫描")
        XCTAssertLessThanOrEqual(G.foreheadRatio, 0.52, "再大就会把额头以上的头发抬亮")
        XCTAssertGreaterThanOrEqual(G.foreheadRatio, 0.45, "再小就盖不住额头，额纹所在地白不了")
    }

    /// 关键点缺失时的退化必须是「仍以脸框为准」，而不是返回零矩形把美颜关掉。
    func testSkinOvalFallsBackToFaceRect() {
        let rect = CGRect(x: 100, y: 200, width: 200, height: 300)
        let bare = G.skinOval(faceRect: rect, contour: nil, brows: [])
        XCTAssertEqual(bare.maxY, rect.maxY + rect.height * G.foreheadRatio, accuracy: 1e-6)
        XCTAssertEqual(bare.minY, rect.minY - rect.height * G.chinDropRatio, accuracy: 1e-6)
        XCTAssertEqual(bare.width, rect.width * G.sideOutRatio, accuracy: 1e-6)
        XCTAssertEqual(G.skinOval(faceRect: .zero, contour: rect, brows: [rect]), .zero,
                       "没有脸框就没有皮肤范围，返回 .zero 让门控走矩形退路")
    }

    /// 灰环修复（真机截图量化，.tmp/ring v3）：实测发际优先于固定 0.50·span。
    /// B 图固定比例把椭圆顶推到 td 249（真发际 533），遮罩软边盖住头发后被
    /// CIToneCurve 抬亮 +8~20/255 形成灰圈；hairline 模式下发带 Δluma 全部 → 0。
    func testSkinOvalPrefersValidHairlineOverFixedRatio() {
        let rect = CGRect(x: 100, y: 200, width: 200, height: 300)
        let contour = CGRect(x: 95, y: 195, width: 210, height: 200)
        let brows = [CGRect(x: 120, y: 480, width: 60, height: 18),
                     CGRect(x: 220, y: 478, width: 60, height: 20)]
        let browTop = brows.map { $0.maxY }.max()!
        let chinY = contour.minY
        let span = max(browTop - chinY, rect.height * 0.5)

        // 有效发际：眉顶上方 0.30·span —— 椭圆顶必须落在实测值上
        let hairline = browTop + span * 0.30
        let oval = G.skinOval(faceRect: rect, contour: contour, brows: brows, hairlineY: hairline)
        XCTAssertEqual(oval.maxY, hairline, accuracy: 1e-6,
                       "实测发际有效时椭圆顶用它，不得再冲进头发")

        // 发际低于眉顶（扫描异常）→ 回退固定比例
        let belowBrow = G.skinOval(faceRect: rect, contour: contour, brows: brows,
                                   hairlineY: browTop - 5)
        XCTAssertEqual(belowBrow.maxY, browTop + span * G.foreheadRatio, accuracy: 1e-6)

        // 发际高过 0.75·span（已越过头顶，量错了）→ 回退固定比例
        let tooHigh = G.skinOval(faceRect: rect, contour: contour, brows: brows,
                                 hairlineY: browTop + span * 0.80)
        XCTAssertEqual(tooHigh.maxY, browTop + span * G.foreheadRatio, accuracy: 1e-6)

        // nil → 与旧公式逐位一致（扫描失败 = 旧行为）
        let fallback = G.skinOval(faceRect: rect, contour: contour, brows: brows, hairlineY: nil)
        let legacy = G.skinOval(faceRect: rect, contour: contour, brows: brows)
        XCTAssertTrue(fallback.equalTo(legacy), "扫描失败必须逐位回退旧公式")
    }

    /// 轮廓宽度可信度门槛：轮廓 ≥ 0.5·脸框宽才定宽（×1.02），过窄（运动模糊/侧脸只扫到
    /// 一半轮廓）退回 max(脸框, 轮廓) × 1.04 —— 不能让一条残缺轮廓把椭圆缩得盖不住脸颊。
    func testSkinOvalContourWidthPreference() {
        let rect = CGRect(x: 100, y: 200, width: 200, height: 300)
        let brows = [CGRect(x: 120, y: 480, width: 60, height: 18),
                     CGRect(x: 220, y: 478, width: 60, height: 20)]

        let wideContour = CGRect(x: 95, y: 195, width: 210, height: 200)
        let wide = G.skinOval(faceRect: rect, contour: wideContour, brows: brows)
        XCTAssertEqual(wide.width, wideContour.width * G.contourSideOutRatio, accuracy: 1e-6)

        let narrowContour = CGRect(x: 150, y: 195, width: 80, height: 200)
        let narrow = G.skinOval(faceRect: rect, contour: narrowContour, brows: brows)
        XCTAssertEqual(narrow.width, max(rect.width, narrowContour.width) * G.sideOutRatio,
                       accuracy: 1e-6, "残缺轮廓不得收窄椭圆")

        XCTAssertEqual(G.contourSideOutRatio, 1.02, accuracy: 1e-9,
                       "定档值变动必须重跑 .tmp/ring v3 量化（1.00/1.02/1.04 已比过）")
    }

    // MARK: 发际扫描（双判据）

    /// 构造 det 尺度合成缓冲：row < boundaryRow 为中性暗发（R≈G≈B），
    /// 否则为亮暖皮肤（R−B ≈ 0.235）。行内均匀 → std≈0，暖判据独立起作用。
    private func makeHairlineBuffer(detW: Int, detH: Int, hairBoundaryRow: Int?) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: detW * detH * 4)
        for row in 0..<detH {
            let isHair = hairBoundaryRow.map { row < $0 } ?? false
            let r: UInt8 = isHair ? 90 : 200
            let g: UInt8 = isHair ? 88 : 170
            let b: UInt8 = isHair ? 86 : 140
            for x in 0..<detW {
                let i = (row * detW + x) * 4
                px[i] = r; px[i + 1] = g; px[i + 2] = b; px[i + 3] = 255
            }
        }
        return px
    }

    /// 合成「皮肤在下、头发在上」缓冲：扫描必须命中真实边界（含 0.04·span 余量后），
    /// 且三条竖带的 CI-min 采纳不越界。真机截图实测（B/A）：边界误差 ≤ 5 px(det)。
    func testDetectHairlineYFindsSkinHairBoundary() {
        let detW = 120, detH = 240
        let spanDet: CGFloat = 150, browTopDet: CGFloat = 170
        // 真发际在眉顶上方 0.25·span（detY 207.5 → row 32.5，row<32 是头发）
        let px = makeHairlineBuffer(detW: detW, detH: detH, hairBoundaryRow: 32)
        let y = G.detectHairlineY(px: px, detW: detW, detH: detH,
                                  browTopDet: browTopDet, spanDet: spanDet,
                                  faceMidXDet: 60, faceWidthDet: 100)
        guard let y else { return XCTFail("明暗边界必须被检出") }
        let expectedRaw = CGFloat(detH) - 32          // 触发带顶端
        XCTAssertEqual(y, expectedRaw + spanDet * G.HairlineScan.marginRatio, accuracy: 3,
                       "检出值 = 边界 ± 几行（含余量）；实际 \(y) vs 期望 \(expectedRaw + spanDet * G.HairlineScan.marginRatio)")
        // 必须落在 skinOval 的有效区间，否则会被固定比例覆盖
        XCTAssertGreaterThan(y, browTopDet + spanDet * G.HairlineScan.minValidity)
        XCTAssertLessThan(y, browTopDet + spanDet * G.HairlineScan.scanRange)
    }

    /// 全皮肤（无头发）必须返回 nil —— 顶上没有暗/乱纹理就不该有发际，
    /// 返回值会把椭圆顶压低、额头失去美白。
    func testDetectHairlineYReturnsNilForAllSkin() {
        let detW = 120, detH = 240
        let px = makeHairlineBuffer(detW: detW, detH: detH, hairBoundaryRow: nil)
        XCTAssertNil(G.detectHairlineY(px: px, detW: detW, detH: detH,
                                       browTopDet: 170, spanDet: 150,
                                       faceMidXDet: 60, faceWidthDet: 100))
    }

    /// 全暗均匀画面同样返回 nil：暖判据被 warmRefFloor 关掉，均匀行 std≈0 不触发。
    func testDetectHairlineYReturnsNilForUniformDark() {
        let detW = 120, detH = 240
        let px = [UInt8](repeating: 40, count: detW * detH * 4)
        XCTAssertNil(G.detectHairlineY(px: px, detW: detW, detH: detH,
                                       browTopDet: 170, spanDet: 150,
                                       faceMidXDet: 60, faceWidthDet: 100))
    }

    /// 眉顶附近的亮纹理噪声（反光碎发/额纹）不得触发：D1 后有两道防线——
    /// ① std 判据的暗度门槛（噪声行均亮度 129.6 高于暗度门槛 122.9，std 不再爆触发）；
    /// ② 0.14·span 有效下界（噪声带在眉顶上方 0.027·span，即使触发也落在有效区外）。
    /// 任一生效都整带 nil → 回退固定比例。真机 A 图实测：旧判据两条竖带在反光
    /// 发丝处假早触发（td 386/394 vs 真值 465）。
    func testDetectHairlineYRejectsCandidatesTooCloseToBrows() {
        let detW = 120, detH = 240
        let spanDet: CGFloat = 150, browTopDet: CGFloat = 170
        var px = makeHairlineBuffer(detW: detW, detH: detH, hairBoundaryRow: nil)
        // 眉顶 row 70；row 64..66（眉顶上方 ~0.03·span）行内高频噪声
        for row in 64...66 {
            for x in 0..<detW {
                let i = (row * detW + x) * 4
                if x % 2 == 0 {
                    px[i] = 230; px[i + 1] = 200; px[i + 2] = 150
                } else {
                    px[i] = 60; px[i + 1] = 55; px[i + 2] = 50
                }
            }
        }
        let y = G.detectHairlineY(px: px, detW: detW, detH: detH,
                                  browTopDet: browTopDet, spanDet: spanDet,
                                  faceMidXDet: 60, faceWidthDet: 100)
        XCTAssertNil(y, "0.06·span 内的候选是反光假触发，必须整带拒收")
    }

    // MARK: 发际扫描 D1 修复护栏（.tmp/face 真机灰斑量化）

    /// 灰斑机理①：明亮暖色皮肤上的额纹（std 爆但不比参考带暗）被旧 std 判据当发际。
    /// 暗帧模拟实测在眉上 0.04·span 触发（pip1 带0 行 luma 175 vs 参考 172、std 29.5），
    /// 距旧 0.06 窗口一线之隔 → 间歇性灰斑。修复：std 触发须「明显暗于参考带中位
    /// max(0.10, 0.30·refLuma)」。护栏：亮纹理带落在有效区中段 0.29·span —— 没有暗度
    /// 门槛这里必被采纳（非 nil），有门槛必须整带 nil 回退固定比例。
    func testDetectHairlineYIgnoresBrightTexturedSkin() {
        let detW = 120, detH = 240
        let spanDet: CGFloat = 150, browTopDet: CGFloat = 150
        var px = makeHairlineBuffer(detW: detW, detH: detH, hairBoundaryRow: nil)
        // 眉顶上方 0.29–0.31·span（row 44..46）注入亮暖高频纹理：行均亮度 184
        // 高于暗度门槛 122.9（参考中位 175.5）、std 38.9 —— 旧判据必触发。
        for row in 44...46 {
            for x in 0..<detW {
                let i = (row * detW + x) * 4
                if x % 2 == 0 { px[i] = 250; px[i + 1] = 220; px[i + 2] = 170 }
                else          { px[i] = 170; px[i + 1] = 140; px[i + 2] = 110 }
            }
        }
        XCTAssertNil(G.detectHairlineY(px: px, detW: detW, detH: detH,
                                       browTopDet: browTopDet, spanDet: spanDet,
                                       faceMidXDet: 60, faceWidthDet: 100),
                     "额纹（std 爆但不暗于参考带）不是发际，暗度门槛必须拦住")
    }

    /// 暗度门槛不得误伤真发际：冷光场景（参考带暖度 0.039 < warmRefFloor，暖判据
    /// 全程停用）里，眉顶上方 0.29·span 的暗色高频碎发必须靠「std 爆 + 明显暗于
    /// 参考带」检出。
    func testDetectHairlineYStillFindsDarkHairInColdScene() {
        let detW = 120, detH = 240
        let spanDet: CGFloat = 150, browTopDet: CGFloat = 150
        var px = [UInt8](repeating: 0, count: detW * detH * 4)
        for row in 0..<detH {
            for x in 0..<detW {
                let i = (row * detW + x) * 4
                px[i] = 165; px[i + 1] = 160; px[i + 2] = 155; px[i + 3] = 255
            }
        }
        // row 44..46 暗色高频碎发：行均亮度 67 远暗于门槛 112.6（参考中位 160.9）、
        // std 28.8；触发候选 = detH-(44+2) = 194 → 0.29·span，有效区内必须采纳。
        for row in 44...46 {
            for x in 0..<detW {
                let i = (row * detW + x) * 4
                if x % 2 == 0 { px[i] = 100; px[i + 1] = 95; px[i + 2] = 90 }
                else          { px[i] = 40;  px[i + 1] = 38; px[i + 2] = 36 }
            }
        }
        let y = G.detectHairlineY(px: px, detW: detW, detH: detH,
                                  browTopDet: browTopDet, spanDet: spanDet,
                                  faceMidXDet: 60, faceWidthDet: 100)
        guard let y else { return XCTFail("冷光场景真发际必须靠 std+暗度判据检出") }
        XCTAssertEqual(y, CGFloat(detH) - 46 + spanDet * G.HairlineScan.marginRatio, accuracy: 3)
        XCTAssertGreaterThan(y, browTopDet + spanDet * G.HairlineScan.minValidity)
    }

    /// 灰斑机理②（下界 0.06→0.14）：眉顶上方 0.13·span 的真暗带候选落在旧窗口
    /// (0.06, 0.14) 内、新下界之外 —— 旧判据会采纳、新判据必须整带拒收回退固定比例；
    /// 同一几何把发际抬到 0.19·span 则必须正常检出，证明拒收来自新下界而非判据失明。
    /// .tmp/face：修复后椭圆顶 pip1 td252→229、pip2 241→212（贴回真发际）。
    func testDetectHairlineYRejectsCandidatesBelowNewLowerBound() {
        let detW = 120, detH = 240
        let spanDet: CGFloat = 150, browTopDet: CGFloat = 150
        func buffer(hairBoundaryRow: Int) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: detW * detH * 4)
            for row in 0..<detH {
                let isHair = row < hairBoundaryRow
                for x in 0..<detW {
                    let i = (row * detW + x) * 4
                    px[i] = isHair ? 90 : 200
                    px[i + 1] = isHair ? 88 : 170
                    px[i + 2] = isHair ? 86 : 140
                    px[i + 3] = 255
                }
            }
            return px
        }
        // 边界 row 71：触发 row 68 → 候选 170 → 偏移 0.133·span < 0.14，拒收。
        // 参考带 row 60..83 含 11 行头发，中位数仍取皮肤（13/24）→ 判据不受污染。
        XCTAssertNil(G.detectHairlineY(px: buffer(hairBoundaryRow: 71), detW: detW, detH: detH,
                                       browTopDet: browTopDet, spanDet: spanDet,
                                       faceMidXDet: 60, faceWidthDet: 100),
                     "0.13·span 的候选低于 0.14 下界，必须整带拒收")
        // 边界 row 60：触发 row 57 → 候选 181 → 偏移 0.207·span，必须检出。
        let y = G.detectHairlineY(px: buffer(hairBoundaryRow: 60), detW: detW, detH: detH,
                                  browTopDet: browTopDet, spanDet: spanDet,
                                  faceMidXDet: 60, faceWidthDet: 100)
        guard let y else { return XCTFail("0.21·span 的真发际必须检出") }
        XCTAssertEqual(y, CGFloat(detH) - 59 + spanDet * G.HairlineScan.marginRatio, accuracy: 3)
    }

    /// 灰斑机理③（min→median 聚合）：旧 min-CI 把椭圆顶系统性钉在最早触发的单带上
    /// （真机实测停在发际阴影带下缘 0.23·span，真发际 0.44~0.52·span，额头常年欠
    /// 提亮 → 暗光灰斑）。护栏：三条竖带发际错开（边界 row 52/48/44 → 候选
    /// 189/193/197），必须采纳中位 193；旧 min 会采纳 189（差 4 > accuracy）。
    func testDetectHairlineYAdoptsMedianOfStrips() {
        let detW = 120, detH = 240
        let spanDet: CGFloat = 150, browTopDet: CGFloat = 150
        var px = [UInt8](repeating: 0, count: detW * detH * 4)
        // 三条竖带的 x 区间（faceMidX 60、faceWidth 100、偏移 ±0.22、半宽 10）
        let zones: [(x: ClosedRange<Int>, boundary: Int)] = [
            (28...48, 52), (50...70, 48), (72...92, 44),
        ]
        for row in 0..<detH {
            for x in 0..<detW {
                let isHair = zones.contains { $0.x.contains(x) && row < $0.boundary }
                let i = (row * detW + x) * 4
                px[i] = isHair ? 90 : 200
                px[i + 1] = isHair ? 88 : 170
                px[i + 2] = isHair ? 86 : 140
                px[i + 3] = 255
            }
        }
        let y = G.detectHairlineY(px: px, detW: detW, detH: detH,
                                  browTopDet: browTopDet, spanDet: spanDet,
                                  faceMidXDet: 60, faceWidthDet: 100)
        guard let y else { return XCTFail("三条带各自命中真发际，必须采纳中位") }
        XCTAssertEqual(y, 193 + spanDet * G.HairlineScan.marginRatio, accuracy: 2,
                       "必须取三带中位（193+余量），旧 min 聚合会采纳最早的 189")
    }

    /// build 37「头顶亮光下光晕反复出现」三件套的钉子（量化依据见 BeautyGeometry 注释）。
    /// ① 采纳上限 0.75→0.62·span：顶灯/逆光把发际上缘打成高亮光滑带后，扫描要么 nil
    ///   （回退 0.50 = 老灰圈位置）要么在灯带边界误触发，两种结果逐检测帧交替 =
    ///   光晕反复出现；误触发值几乎都落在 0.6·span 以上的头顶区。
    /// ② 顶光合成缓冲复现：发际上方是「高亮光滑的边缘光头发 + 冷色灯带」时，双判据
    ///   （暖度塌/纹理爆）全部失明，扫描爬到灯带边界才触发 —— 候选 0.673·span，旧上限
    ///   0.75 会采纳（遮罩顶冲进灯带 26px），0.62 拒收后回退 0.50·span = 恰好真发际。
    /// ③ 时域滤波：失败沿用上次采纳值（钉稳椭圆顶）、单次突跳拒收、连续 3 次才采纳。
    func testHairlineUnderTopLightCapsAndFilters() {
        XCTAssertEqual(G.HairlineScan.scanRange, 0.62, accuracy: 1e-9,
                       "0.75→0.62：灯带误触发候选落在 0.6·span 以上的头顶区，必须挡在采纳之外")

        // 顶光合成缓冲：row 0..29 冷色灯带（亮、光滑、R<B）、30..55 边缘光头发
        // （亮 215、暖 0.27、std 3 —— 双判据全部失明）、56..130 前额皮肤。
        // 真发际 row 55（= 眉顶上方 0.50·span）。detW=120, detH=240。
        let detW = 120, detH = 240
        var px = [UInt8](repeating: 0, count: detW * detH * 4)
        for row in 0..<detH {
            let rgb: (UInt8, UInt8, UInt8)
            if row < 30 {        rgb = (225, 230, 235)   // 灯带：亮、冷、光滑
            } else if row < 56 { rgb = (215, 196, 156)   // 边缘光头发：亮、暖、光滑
            } else {             rgb = (200, 170, 140)   // 前额皮肤
            }
            for x in 0..<detW {
                let i = (row * detW + x) * 4
                px[i] = rgb.0; px[i + 1] = rgb.1; px[i + 2] = rgb.2; px[i + 3] = 255
            }
        }
        // 眉顶 det-y 110（row 130）、span 150：灯带边界 det-y 210 → 候选偏移 0.673·span。
        // 0.62 上限下必须拒收（返回 nil → 回退固定 0.50·span = 恰好真发际）。
        XCTAssertNil(G.detectHairlineY(px: px, detW: detW, detH: detH,
                                       browTopDet: 110, spanDet: 150,
                                       faceMidXDet: 60, faceWidthDet: 100),
                     "灯带边界候选 0.673·span 超过 0.62 上限，必须整带拒收")
    }

    /// 发际偏移时域滤波的状态机（头顶亮光下「反复出现光晕」的直接解药）：
    /// 失败沿用上次值、小抖动 EMA、单次突跳拒收、连续 3 次才采纳。
    func testHairlineOffsetFilterStateMachine() {
        // 首次候选直接采纳
        let first = G.filteredHairlineOffset(candidate: 0.50, previous: nil, anomalyStreak: 0)
        XCTAssertEqual(first.offset!, 0.50, accuracy: 1e-9)
        XCTAssertEqual(first.anomalyStreak, 0)

        // 扫描失败沿用上次采纳值 —— 把椭圆顶钉住，不再在「失败回退 0.50」与
        // 「误触发值」之间来回跳
        let held = G.filteredHairlineOffset(candidate: nil, previous: 0.50, anomalyStreak: 1)
        XCTAssertEqual(held.offset!, 0.50, accuracy: 1e-9)
        XCTAssertEqual(held.anomalyStreak, 1, "失败帧不改异常计数")

        // 小抖动按 0.5 EMA 收敛
        let smooth = G.filteredHairlineOffset(candidate: 0.52, previous: 0.50, anomalyStreak: 0)
        XCTAssertEqual(smooth.offset!, 0.51, accuracy: 1e-9)
        XCTAssertEqual(smooth.anomalyStreak, 0)

        // 单次突跳（灯带误触发）拒收
        let rejected = G.filteredHairlineOffset(candidate: 0.70, previous: 0.50, anomalyStreak: 0)
        XCTAssertEqual(rejected.offset!, 0.50, accuracy: 1e-9)
        XCTAssertEqual(rejected.anomalyStreak, 1)

        // 连续 3 次突跳才采纳：真实的低头/抬头会持续给出新偏移
        let streak2 = G.filteredHairlineOffset(candidate: 0.70, previous: 0.50, anomalyStreak: 1)
        XCTAssertEqual(streak2.offset!, 0.50, accuracy: 1e-9)
        XCTAssertEqual(streak2.anomalyStreak, 2)
        let adopted = G.filteredHairlineOffset(candidate: 0.70, previous: 0.50, anomalyStreak: 2)
        XCTAssertEqual(adopted.offset!, 0.70, accuracy: 1e-9)
        XCTAssertEqual(adopted.anomalyStreak, 0, "采纳后计数归零")
    }

    /// 主路径门控：有皮肤椭圆就用它，且**必须比旧门控 (0.15, 0.35, 0.10) 小**——
    /// 旧椭圆四个角落在背景上，宿主机实测（.tmp/color/beauty_env2.swift V0 行）
    /// 环带被改 2.98/255、高频掉 8%、黑点抬 1.81 倍。
    func testGatePrefersSkinOvalAndIsSmallerThanLegacyGate() {
        let rect = CGRect(x: 100, y: 200, width: 200, height: 300)
        let oval = CGRect(x: 90, y: 174, width: 218, height: 445)
        let face = BeautyFilterManager.TrackedFace(rect: rect, oval: oval)
        guard let gate = G.gateSpec(for: face) else { return XCTFail("主路径门控不应为空") }

        XCTAssertEqual(gate.inner, G.ovalGateInner, accuracy: 1e-9)
        XCTAssertEqual(gate.outer, G.ovalGateOuter, accuracy: 1e-9)
        XCTAssertEqual(gate.rect.midX, oval.midX, accuracy: 1e-6, "门控与皮肤椭圆同轴")
        XCTAssertLessThan(gate.rect.width, oval.width, "side 取负值是有意的：留安全边不吃背景")
        let legacy = G.expanded(rect, side: 0.15, top: 0.35, bottom: 0.10)
        XCTAssertLessThan(gate.rect.width * gate.rect.height, legacy.width * legacy.height,
                          "门控面积必须小于旧值，否则环境又会一起被美颜")
        XCTAssertGreaterThan(gate.rect.minY, legacy.minY - 1,
                             "下沿不得比旧门控更低，否则颈部/衣领会被提亮")
    }

    /// 退路门控（CIDetector / 关键点未就绪）也必须收紧，且软边参数取自常量而非散落在遮罩函数里。
    func testGateFallsBackToTightenedRect() {
        let rect = CGRect(x: 100, y: 200, width: 200, height: 300)
        let face = BeautyFilterManager.TrackedFace(rect: rect)
        guard let gate = G.gateSpec(for: face) else { return XCTFail("退路门控不应为空") }
        let expected = G.expanded(rect, side: G.faceExpand.side, top: G.faceExpand.top,
                                  bottom: G.faceExpand.bottom)
        XCTAssertTrue(gate.rect.equalTo(expected), "退路门控必须就是收紧后的脸框椭圆：\(gate.rect)")
        XCTAssertEqual(gate.inner, G.faceGateInner, accuracy: 1e-9)
        XCTAssertGreaterThan(G.faceExpand.top, G.ovalGateExpand.top,
                             "矩形脸框不含额头，退路只能靠加大上方扩张凑，面积仍应小于旧值")
        let legacy = G.expanded(rect, side: 0.15, top: 0.35, bottom: 0.10)
        XCTAssertLessThan(gate.rect.width * gate.rect.height, legacy.width * legacy.height)
        XCTAssertNil(G.gateSpec(for: BeautyFilterManager.TrackedFace()), "没有脸就不该有门控")
    }

    /// 皮肤门控（再挖五官洞）必须以同一份几何为基准，且不比脸部门控小 —— 否则美白圈会漏出磨皮区。
    func testSkinGateWrapsFaceGate() {
        let rect = CGRect(x: 100, y: 200, width: 200, height: 300)
        let face = BeautyFilterManager.TrackedFace(rect: rect,
                                                   oval: CGRect(x: 90, y: 174, width: 218, height: 445))
        guard let g = G.gateSpec(for: face), let s = G.skinSpec(for: face) else {
            return XCTFail("门控几何不应为空"); }
        XCTAssertGreaterThan(s.rect.width * s.rect.height, g.rect.width * g.rect.height,
                             "皮肤区要比脸部区大，五官洞是在大椭圆上挖的")
    }

    /// Step 5 的模糊作用盒必须与门控**同源**：盒比门控大就会重新去糊背景，
    /// 盒比门控小则边缘糊不到。两处都取自 gateSpec，这条锁死这个不变量。
    func testBlurBoxEqualsGateRect() {
        let a = BeautyFilterManager.TrackedFace(rect: CGRect(x: 40, y: 60, width: 120, height: 180),
                                                oval: CGRect(x: 36, y: 52, width: 130, height: 250))
        let b = BeautyFilterManager.TrackedFace(rect: CGRect(x: 300, y: 100, width: 90, height: 140))
        let boxes = G.blurBoxes(for: [a, b])
        XCTAssertEqual(boxes.count, 2, "零尺寸的脸才被打掉，两张脸都要有盒子")
        XCTAssertTrue(boxes[0].equalTo(G.gateSpec(for: a)?.rect ?? .zero),
                      "模糊盒必须与脸部门控同源，否则糊到背景或糊不到边缘")
        XCTAssertTrue(boxes[1].equalTo(G.gateSpec(for: b)?.rect ?? .zero))
        XCTAssertTrue(G.blurBoxes(for: [BeautyFilterManager.TrackedFace()]).isEmpty)
    }

    /// 皮肤椭圆逐帧平滑：本帧没关键点时沿用上帧，避免门控在两套几何之间反复跳（可见的边缘突跳）。
    func testSmoothOvalsKeepsLastKnownWhenMissing() {
        let old = CGRect(x: 90, y: 174, width: 218, height: 445)
        let new = CGRect(x: 100, y: 180, width: 220, height: 450)
        XCTAssertTrue(G.smoothOvals(previous: [old], current: [new], alpha: 0.30).first!
                          .equalTo(G.smoothRect(old, new, 0.30)),
                      "皮肤椭圆同样要逐帧 alpha 追平，否则门控每 3 帧抖一次")
        XCTAssertEqual(G.smoothOvals(previous: [old], current: [.zero], alpha: 0.30).first!, old,
                       "拿不到轮廓时沿用上帧，不要退回矩形退路")
        XCTAssertEqual(G.smoothOvals(previous: [old], current: [new, new], alpha: 0.30).count, 2,
                       "脸数变化时直接采用新值，避免错位")
    }

    /// 源码护栏：遮罩构造不许再各写一份椭圆参数（旧实现里 faceMask 用 0.85/1.0、
    /// skinMask 用 0.70/1.10 写死在函数里，与 Step 5 的模糊范围毫无关系，才会两边漂移）。
    func testMaskBuildersUseSharedGateGeometry() throws {
        let src = try managerSource
        guard let start = src.range(of: "private func createFaceOnlyMask"),
              let end = src.range(of: "// MARK: - Filter Style",
                                  range: start.upperBound..<src.endIndex) else {
            XCTFail("遮罩构造函数结构变了，需要同步更新这条护栏"); return
        }
        let body = String(src[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(body.contains("BeautyGeometry.gateSpec"),
                      "脸部遮罩必须走统一门控几何（有皮肤椭圆就用它）")
        XCTAssertTrue(body.contains("BeautyGeometry.skinSpec"), "皮肤遮罩同上，两者必须同源")
        XCTAssertFalse(body.contains("inner: 0.85"), "软边参数不许再硬编码在遮罩函数里")
        XCTAssertFalse(body.contains("inner: 0.70"), "同上")
        XCTAssertFalse(body.contains("faceExpand"), "两张遮罩都不该再自己读矩形扩张比例")
        XCTAssertFalse(body.contains("skinExpand"), "同上")
    }

    /// 源码护栏：门控之外必须回到**完全未处理的原图**（Step 9 的 background 是 image，
    /// 不是 toned / beautyResult）——这是「环境不受影响」唯一真正的保障。
    func testOutsideFaceBlendsBackToOriginalPixels() throws {
        let body = try pipelineBody()
        guard let step9 = body.range(of: "Step 9") else {
            return XCTFail("Step 9（非脸部保留原图）被删掉了，环境会整片被美颜")
        }
        let tail = String(body[step9.lowerBound..<body.endIndex])
        XCTAssertTrue(tail.contains("kCIInputBackgroundImageKey: image"),
                      "最后一道混合的背景必须是未处理的原图 image，不能是 toned/beautyResult")
        XCTAssertTrue(tail.contains("masks.faceMask"), "最后一道混合必须用脸部门控")
        XCTAssertTrue(body.contains("boxes: BeautyGeometry.blurBoxes"),
                      "Step 5 要按门控盒只重采样脸这一块（4K 省时间，且与遮罩同源）")
    }

    /// 淡皱是管线里唯一保留的 max-lift 步骤。build 32 同时删掉了两处无效代码：
    /// - Step 3b「高光护栏」`CIMaximumCompositing(lightened, original)`：toneCurvePoints 的
    ///   控制点 y 恒 ≥ x，max() 数学上恒等于 lightened —— 量具 `.tmp/color/beauty_cut.swift`
    ///   §廿九之F 在 i=0.2/0.6/1.0 三档实测去掉后都是 **0 像素改动、Δ0**。
    /// - Step 7「轻度磨皮」（smoothAlpha 驱动）：只改动 ≤2/255 的像素（i=0.6 时 17955 px / Δ1），
    ///   却把皮肤纹理再压低 0.49（i=0.6）~1.68（i=1.0）个百分点，与「保留皮肤纹理」的定位相反。
    func testWrinkleStepUsesMaxLift() throws {
        let src = try managerSource
        let body = try pipelineBody()
        XCTAssertTrue(body.contains("wrinkleSigma"), "淡皱半径必须走规范空间曲线")
        XCTAssertTrue(body.contains("liftAlpha"), "淡皱强度必须由 liftAlpha 驱动")
        XCTAssertFalse(body.contains("smoothAlpha"), "独立磨皮已删，不要再混回管线")
        XCTAssertFalse(src.contains("func smoothAlpha("),
                       "smoothAlpha 已随 Step 7 删除（Geometry 里留的曲线记录是注释，可以留）")
        XCTAssertFalse(body.contains("smoothMask"), "管线里不该再有整脸磨皮遮罩")
        XCTAssertFalse(body.contains("highlightGuard") || body.contains("let protected"),
                       "Step 3b 高光护栏实测 0 像素改动，已删，不要退回")
        let maxCount = codeOnly(body).components(separatedBy: "CIMaximumCompositing").count - 1
        XCTAssertEqual(maxCount, 1, "build 32 起管线只保留 max-lift 淡皱这一处 CIMaximumCompositing")
    }

    func testBlurOnlyHappensInCanonicalSpace() throws {
        let body = try pipelineBody()
        XCTAssertTrue(body.contains("blurredInCanonicalSpace("),
                      "模糊必须在规范空间完成，否则 4K 导出只剩预览约 18% 的力度")
        XCTAssertFalse(body.contains("applyingGaussianBlur"),
                       "管线里不许再直接对原始分辨率做高斯模糊")
    }

    /// 美颜是「能力」，强度滑杆属于 Pro；但美白/淡皱的默认档位对免费用户也必须生效。
    /// build 33 口径：默认档要「轻」——看得出变白变干净，但不抹平额头（量具 §十三 V9）。
    func testDefaultBeautyIsLightTouch() throws {
        XCTAssertFalse(BeautyFilterManager.defaultBeautyEnabled, "首次安装默认关闭人像美颜（与文案一致）")
        let d = BeautyFilterManager.defaultBeautyIntensity
        XCTAssertTrue((0.5...0.7).contains(d), "默认强度必须是中档，实测纹理保留 94.26%、眉毛对比 97.23%")
        // 默认档的柔化只有淡皱 max-lift 一处（Step 7 轻度磨皮已删，见 testWrinkleStepUsesMaxLift）
        let lift = BeautyFilterManager.BeautyGeometry.liftAlpha(intensity: d)
        XCTAssertGreaterThan(lift, 0.50, "默认档要能看出皱纹变淡（.tmp/protect_verify.swift 软边浅带淡 45.9~52.3%）")
        XCTAssertLessThan(lift, 0.82, "浅带峰值封顶 0.82；失真由深度保护带把守，不再靠压低 α（见 liftAlpha build 34 注释）")
        let tone = BeautyFilterManager.BeautyGeometry.toneLift(intensity: d)
        XCTAssertGreaterThan(tone, 0.040, "默认档美白必须肉眼可见（build 36 抬档：Δluma +0.042…+0.073）")
        XCTAssertLessThan(tone, 0.081, "默认档不得把高光带顶成白板（高光段斜率 1−lift/0.16 ≥ 0.49，build 33 腰斩线 0.495）")
    }

    // MARK: - build 32 功能删减（配置面收窄）

    /// 取 applyRetouch 函数体（到下一个 MARK 为止）。
    private func retouchBody() throws -> String {
        let source = try managerSource
        guard let start = source.range(of: "private func applyRetouch("),
              let end = source.range(of: "// MARK: - Utility",
                                     range: start.upperBound..<source.endIndex) else {
            XCTFail("applyRetouch 结构变了，需要同步更新这条护栏")
            return ""
        }
        return String(source[start.lowerBound..<end.lowerBound])
    }

    /// 1.5.0 风格模式条把滤镜库扩成「5 组 18 档」：原片 1 档 + 经典苹果 8 档 + 微单/胶片/复古CCD 各 3 档。
    /// 苹果组按 iPhone 机型质感（15 Pro / 13 Pro / XS Max / XR / 8 Plus / SE / 6S / 4S），
    /// 前三档复用 natural/fresh/cream 三个 rawValue，
    /// 存量预设/偏好不会因为改定义而回落；胶片组复用 film 档，另补拍立得 / 电影机。
    func testFilterStyleLibraryIsFiveGroupsOfEighteen() {
        XCTAssertEqual(FilterStyle.allCases.map(\.rawValue), [
            "original",
            "natural", "fresh", "cream", "iphoneXR", "iphone8Plus", "iphoneSE", "iphone6S", "iphone4S",
            "mirrorStandard", "mirrorPortrait", "mirrorSoft",
            "film", "filmPolaroid", "filmCinema",
            "ccdRetro", "ccdCool", "ccdWarm"
        ])
        XCTAssertEqual(FilterGroup.allCases.map(\.rawValue), ["original", "apple", "mirrorless", "film", "ccd"])
        for group in FilterGroup.allCases {
            let expected = group == .original ? 1 : (group == .apple ? 8 : 3)
            XCTAssertEqual(group.styles.count, expected,
                           "组 \(group.rawValue) 的档位数量与模式条胶囊设计不符")
            XCTAssertTrue(group.styles.allSatisfy { $0.group == group })
        }
        XCTAssertEqual(Set(FilterStyle.allCases.map(\.group)), Set(FilterGroup.allCases))
    }

    /// 模式条交互约定：原片免费、其余组是 Pro 卖点（与 `effectiveBeautySnapshot` 的剥离口径一致）；
    /// 每组必须有一个能立即应用的代表档；选中胶囊显示「组 · 子档」，原片只显示组名。
    func testModeStripSemanticsAreConsistent() {
        XCTAssertTrue(FilterGroup.original.isFree)
        for group in [FilterGroup.apple, .mirrorless, .film, .ccd] {
            XCTAssertFalse(group.isFree)
            XCTAssertTrue(group.defaultStyle.group == group)
        }
        XCTAssertEqual(FilterGroup.apple.defaultStyle, .natural)
        XCTAssertEqual(FilterGroup.mirrorless.defaultStyle, .mirrorStandard)
        XCTAssertEqual(FilterGroup.film.defaultStyle, .film)
        XCTAssertEqual(FilterGroup.ccd.defaultStyle, .ccdRetro)
        XCTAssertEqual(FilterStyle.original.stripLabel, L10n.styleGroupOriginal)
        XCTAssertTrue(FilterStyle.mirrorPortrait.stripLabel.contains("·"),
                      "非原片的选中胶囊必须带「组 · 子档」分隔")
    }

    /// CIToneCurve 缺控制点会静默输出全黑（.tmp/probe_curve.swift 探针实证），新加的 8 档里
    /// 有 4 档挂曲线，肉眼在小卡片上根本分不清「全黑」和「没渲染」。这里对中性灰底逐档渲染取均值：
    /// 任何一档把画面打成接近纯黑 = 曲线写崩，立刻红。读数按 bytesPerRow 步进（行距 ≠ 宽×4 时会读飞）。
    func testAllFilterStylesRenderWithoutBlackFrames() {
        let swatch = CGRect(x: 0, y: 0, width: 16, height: 16)
        let base = CIImage(color: CIColor(red: 0.55, green: 0.5, blue: 0.45, alpha: 1)).cropped(to: swatch)
        let context = CIContext()
        for style in FilterStyle.allCases {
            let output = style.apply(to: base)
            guard let cg = context.createCGImage(output, from: swatch, format: .RGBA8,
                                                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB)),
                  let provider = cg.dataProvider,
                  let cf = provider.data else {
                return XCTFail("档位 \(style.rawValue) 渲染失败")
            }
            let bytes = CFDataGetBytePtr(cf)!
            let bpp = cg.bitsPerPixel / 8
            let bpr = cg.bytesPerRow
            var sum = 0.0
            for y in 0..<cg.height {
                for x in 0..<cg.width {
                    let i = y * bpr + x * bpp
                    sum += 0.299 * Double(bytes[i]) + 0.587 * Double(bytes[i + 1]) + 0.114 * Double(bytes[i + 2])
                }
            }
            let meanLuma = sum / Double(cg.width * cg.height) / 255
            XCTAssertGreaterThan(meanLuma, 0.05, "档位 \(style.rawValue) 输出接近纯黑，曲线控制点疑似缺失")
            XCTAssertLessThan(meanLuma, 0.999, "档位 \(style.rawValue) 输出被钳成全白")
        }
    }

    /// 虚拟背景整条功能已在 1.5.0 移除（遮罩 512px 网格 → 1080p 过渡带 20px、4K 39px，
    /// 且奇数帧复用 ≈33ms 一跳，边缘发虚带藏不住，口径见 `.tmp/color/probe_seg.swift`）。
    /// 护栏：Settings 里不得再出现 backgroundMode 字段，防止半途接线复活死代码。
    func testBackgroundFeatureIsFullyRemoved() {
        let mirror = Mirror(reflecting: BeautyFilterManager.Settings())
        XCTAssertNil(mirror.children.first { $0.label == "backgroundMode" },
                     "Settings 里不该再有 backgroundMode 字段")
    }

    /// 删档不能把存量用户炸坏：旧偏好/旧预设里的已删 rawValue 必须解码失败后回落到中性档，
    /// 而不是崩，也不是悄悄生效一个已经不存在的处理分支。
    func testRemovedStyleValuesFallBackSafely() {
        for raw in ["coolWhite", "sunny", "mono", "natural ", "NATURAL", "", "whatever"] {
            XCTAssertNil(FilterStyle(rawValue: raw), "已删滤镜档位 \(raw) 不该还能解析")
        }
        // 消费方一律写成 `?? 中性档`，这里把中性档钉住
        XCTAssertEqual(FilterStyle(rawValue: "coolWhite") ?? .original, .original)
    }

    /// 局部精修只剩唇色：亮眼实测把眼周高频从 77.18% 抬到 88.03%（在承诺柔肤的位置放大毛孔），
    /// 美牙在闭嘴时把唇 Δa* 拉低 1.57、与唇色同开时抵掉约 21% 的唇色收益（§廿九之A）。
    /// 删掉另两项后，「只开唇色也要能检出人脸」这条接线必须还在，否则精修会静默失效。
    func testLipTintIsTheOnlyRetouchItemAndStillDrivesDetection() throws {
        let body = codeOnly(try retouchBody())
        XCTAssertTrue(body.contains("guard settings.lipTintEnabled"), "唇色仍是精修的唯一开关")
        XCTAssertFalse(body.contains("eyeBrighten") || body.contains("hasEyes") || body.contains("leftEye"),
                       "亮眼分支已随能力删除")
        XCTAssertFalse(body.contains("teethWhiten") || body.contains("hasMouth") || body.contains("innerMouth"),
                       "美牙分支已随能力删除")
        XCTAssertTrue(body.contains("landmarks.hasLips") && body.contains("landmarks.lips"),
                      "唇色仍按 outerLips 包围盒定位")

        let src = try managerSource
        XCTAssertTrue(src.contains("let retouchOn = settings.lipTintEnabled"),
                      "只开精修（未开美颜）时仍要独立驱动人脸检测，实时与导出两处都得接上")
        XCTAssertEqual(src.components(separatedBy: "retouchOn = settings.lipTintEnabled").count - 1, 2,
                       "实时 detectIfNeeded 与导出 detectIfNeededForExport 两处都要在")
    }

    /// 旧「自然滤镜」布尔开关是死配置（能力已被 filterStyleID 覆盖），亮眼/美牙偏好键随能力下架。
    /// 读取侧必须做一次性迁移 + 清键，写入侧不许再落盘，否则老用户的「自然」会静默丢失、
    /// 而删掉的能力又能被旧 plist 复活。
    func testLegacyBeautyPreferencesAreMigratedAndCleaned() throws {
        let camera = try source(at: "DualMirrorRecorder/CameraManager.swift")
        guard let start = camera.range(of: "private func restoreBeautySettings()"),
              let end = camera.range(of: "private func persistBeautySettings()",
                                     range: start.upperBound..<camera.endIndex) else {
            return XCTFail("restoreBeautySettings 结构变了，需要同步更新这条护栏")
        }
        let restore = String(camera[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(restore.contains("legacyNatural"), "旧 naturalFilterEnabled 必须迁移成滤镜风格")
        for key in ["naturalFilterEnabled", "eyeBrightenEnabled", "teethWhitenEnabled"] {
            XCTAssertTrue(restore.contains("d.removeObject(forKey: \"\(key)\")"),
                          "废弃偏好键 \(key) 必须在恢复时清除")
            XCTAssertFalse(camera.contains("d.set(\(key)"), "\(key) 不该再被写回偏好")
        }
        let settings = try source(at: "DualMirrorRecorder/RecordingSettingsView.swift")
        XCTAssertFalse(settings.contains("localNaturalFilterEnabled"),
                       "设置页不该再保留 naturalFilter 的本地状态")
        XCTAssertFalse(settings.contains("L10n.eyeBrighten") || settings.contains("L10n.teethWhiten"),
                       "设置页不该再展示亮眼/美牙开关")
    }

    /// 「美颜关 ≠ 系统相机」复盘（2026-12）：根因是拍照抓视频流单帧（视频 ISP），
    /// 而系统相机走照片 ISP（Smart HDR / 多帧降噪 / Deep Fusion）。钉住三处接线：
    /// 会话里两路 PhotoOutput（自拍路镜像与视频流一致）、拍照主路径走照片 ISP、
    /// 视频帧抓帧只许当回退兜底。
    func testDualPhotoCaptureIsWiredToPhotoISP() throws {
        let camera = try source(at: "DualMirrorRecorder/CameraManager.swift")
        guard let setupStart = camera.range(of: "let rearPhotoOutput = AVCapturePhotoOutput()"),
              let setupEnd = camera.range(of: "// Preview layer - for rear camera",
                                         range: setupStart.upperBound..<camera.endIndex) else {
            return XCTFail("双摄 PhotoOutput 配置结构变了，需要同步更新这条护栏")
        }
        let setup = String(camera[setupStart.lowerBound..<setupEnd.lowerBound])
        XCTAssertEqual(setup.components(separatedBy: "AVCapturePhotoOutput()").count - 1, 2,
                       "后置与自拍各一路 PhotoOutput（MultiCamSession 支持多 PhotoOutput）")
        XCTAssertTrue(setup.contains("maxPhotoQualityPrioritization = .quality"),
                      "质量优先才走完整多帧处理（Smart HDR / Deep Fusion 全开）")
        XCTAssertTrue(setup.contains("isHighResolutionCaptureEnabled = true"),
                      "高分辨率拍摄才拿得到照片 ISP 的完整输出")
        XCTAssertEqual(setup.components(separatedBy: "photoConn.isVideoMirrored = backCam.position == .front && mirrorFront").count - 1, 1,
                       "自拍路镜像跟随前置镜像开关")
        XCTAssertEqual(setup.components(separatedBy: "photoConn.isVideoMirrored = frontCam.position == .front && mirrorFront").count - 1, 1,
                       "后置路非镜像（除非主画面切到前置），且同样遵循镜像开关")

        guard let bodyStart = camera.range(of: "func captureDualPhoto()"),
              let bodyEnd = camera.range(of: "private func captureFallbackFromVideoFrames",
                                         range: bodyStart.upperBound..<camera.endIndex) else {
            return XCTFail("captureDualPhoto 结构变了，需要同步更新这条护栏")
        }
        let capture = String(camera[bodyStart.lowerBound..<bodyEnd.lowerBound])
        XCTAssertTrue(capture.contains("captureViaPhotoISP"),
                      "拍照主路径必须先走照片 ISP（与系统相机同一套成像）")
        XCTAssertTrue(capture.contains("photoOutputsConfigured"),
                      "照片输出口未接入时必须有明确判断再回退")
        XCTAssertTrue(camera.contains("photoCaptureAdapters = [adapterRear, adapterSelfie]"),
                      "AVCapturePhotoOutput 不持有 delegate，拍照期间必须强引用适配器")

        guard let fallbackStart = camera.range(of: "private func captureFallbackFromVideoFrames"),
              let fallbackEnd = camera.range(of: "private func captureViaPhotoISP",
                                             range: fallbackStart.upperBound..<camera.endIndex) else {
            return XCTFail("回退路径结构变了，需要同步更新这条护栏")
        }
        let fallback = String(camera[fallbackStart.lowerBound..<fallbackEnd.lowerBound])
        XCTAssertTrue(fallback.contains("photoFrameStore.snapshot()"),
                      "回退路径必须还在：照片回调不来时用最近视频帧兜底，拍照总能出图")
        XCTAssertTrue(fallback.contains("L10n.photoNotReady"),
                      "回退也拿不到帧时保留既有「画面未就绪」提示")
    }

    /// 照片回调适配器：优先取 photo.pixelBuffer，回退 fileDataRepresentation 解码。
    /// 若有人把回退删掉，部分系统版本对压缩格式 pixelBuffer 返回 nil，所有照片都会落空。
    func testPhotoCaptureAdapterHasPixelBufferFallback() throws {
        let camera = try source(at: "DualMirrorRecorder/CameraManager.swift")
        guard let start = camera.range(of: "private final class PhotoCaptureAdapter"),
              let end = camera.range(of: "@MainActor", range: start.upperBound..<camera.endIndex) else {
            return XCTFail("PhotoCaptureAdapter 结构变了，需要同步更新这条护栏")
        }
        let adapter = String(camera[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(adapter.contains("photo.pixelBuffer"),
                      "优先直接拿照片 ISP 输出的像素缓冲")
        XCTAssertTrue(adapter.contains("fileDataRepresentation"),
                      "pixelBuffer 为 nil 时必须回退到压缩数据解码")
        XCTAssertTrue(adapter.contains("kCVPixelFormatType_32BGRA"),
                      "解码结果要落回 BGRA 缓冲，保持与合成管线一致")
    }

    private func source(at relative: String) throws -> String {
        let path = #filePath.replacingOccurrences(
            of: "DualMirrorRecorderTests/CoreLogicTests.swift", with: relative)
        guard FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("\(relative) source is not reachable here")
        }
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    /// 迁移逻辑光有纯函数不够——接线断掉就等于没做。钉住三处：读取时走迁移、
    /// 标记键真的被读、设置页保存真的置位。
    func testBeautyIntensityMigrationIsWired() throws {
        let camera = try source(at: "DualMirrorRecorder/CameraManager.swift")
        guard let start = camera.range(of: "private func restoreBeautySettings()"),
              let end = camera.range(of: "private func persistBeautySettings()",
                                     range: start.upperBound..<camera.endIndex) else {
            XCTFail("restoreBeautySettings 结构变了，需要同步更新这条护栏")
            return
        }
        let restore = String(camera[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(restore.contains("migratedBeautyIntensity("),
                      "恢复强度必须经过迁移，否则存量用户吃不到新默认")
        XCTAssertTrue(restore.contains("beautyIntensityChosenKey"),
                      "迁移必须读「用户亲手改过」标记，否则会覆盖主动选择")
        XCTAssertTrue(camera.contains("func markBeautyIntensityChosen()"),
                      "标记写入入口必须存在")

        let settings = try source(at: "DualMirrorRecorder/RecordingSettingsView.swift")
        guard let applyStart = settings.range(of: "private func applyLocalChanges()"),
              let applyEnd = settings.range(of: "\n    }", range: applyStart.upperBound..<settings.endIndex) else {
            XCTFail("applyLocalChanges 结构变了，需要同步更新这条护栏")
            return
        }
        XCTAssertTrue(String(settings[applyStart.lowerBound..<applyEnd.lowerBound])
                        .contains("markBeautyIntensityChosen()"),
                      "设置页保存必须置位，否则用户的选择会被下一次迁移覆盖")
    }

    /// 接线守护（「快速移动会有光圈」）：纯函数写得再准，没接进管线就等于没修。
    /// 钉住五处：节流按位移降级、非检测帧每帧推进、Vision 记录真值目标、
    /// 拿不到轮廓时椭圆随脸盒平移、清理状态时把真值一起归零。
    func testMotionAdaptiveTrackingIsWired() throws {
        let src = try managerSource

        guard let beautyStart = src.range(of: "private func applyVideoBeauty(to "),
              let beautyEnd = src.range(of: "// MARK: - Face Detection",
                                         range: beautyStart.upperBound..<src.endIndex) else {
            XCTFail("applyVideoBeauty 结构变了，需要同步更新这条护栏"); return
        }
        let pipe = String(src[beautyStart.lowerBound..<beautyEnd.lowerBound])
        XCTAssertTrue(pipe.contains("stride(forMotion: lastMotionRatio)"),
                      "检测节流必须按位移降级，否则快移时目标本身过时 3 帧")
        XCTAssertTrue(pipe.contains("advanceTracking()"),
                      "非检测帧必须把门控往前推，否则提亮区停在脸离开的位置 = 光圈")

        guard let visionStart = src.range(of: "private func runVisionDetectionIfNeeded") else {
            XCTFail("runVisionDetectionIfNeeded 结构变了，需要同步更新这条护栏"); return
        }
        let visionEnd = src.range(of: "\n    // MARK: - Masks", range: visionStart.upperBound..<src.endIndex)
        let visionUpper = visionEnd?.upperBound ?? src.endIndex
        let vision = String(src[visionStart.lowerBound..<visionUpper])
        XCTAssertTrue(vision.contains("detectedRects = currentRects"),
                      "每次检测都要把「真值」存下来，供非检测帧逐帧收敛")
        XCTAssertTrue(vision.contains("detectedOvals = currentOvals"), "皮肤椭圆同样要存真值")
        XCTAssertTrue(vision.contains("smoothRectsAdaptive") && vision.contains("smoothOvalsAdaptive"),
                      "检测帧的平滑也必须用自适应 α")
        XCTAssertTrue(vision.contains("maxMotionRatio(previous:"),
                      "位移比例必须在检测时更新，否则 stride 拿不到依据")
        XCTAssertTrue(vision.contains("offsetBy(dx: dx, dy: dy)"),
                      "本帧拿不到轮廓时椭圆必须随脸盒平移（旧实现把椭圆钉在原地 = 光圈主因）")

        guard let clearStart = src.range(of: "private func clearFaceState()"),
              let clearEnd = src.range(of: "\n    }", range: clearStart.upperBound..<src.endIndex) else {
            XCTFail("clearFaceState 结构变了"); return
        }
        let clear = String(src[clearStart.lowerBound..<clearEnd.lowerBound])
        XCTAssertTrue(clear.contains("detectedRects = []") && clear.contains("detectedOvals = []"),
                      "丢脸后必须连真值一起清掉，否则下一次检测会把旧位置当成目标拽过去")
        XCTAssertTrue(clear.contains("lastMotionRatio = 0"))
        XCTAssertTrue(src.contains("private func advanceTracking()"), "advanceTracking() 必须存在")

        XCTAssertFalse(src.contains("alpha: 0.30") || src.contains("alpha: 0.25"),
                       "遮罩平滑不许再传写死的 α（旧值 0.30/0.25 只能作为 trackAlphaMin 出现一次）")
    }

    /// build 36 移动光晕修复的钉子（量化：.tmp/motion/probe.swift）。
    /// 两个机制：① 运动模糊丢轮廓/眉毛时旧实现走 skinOval 的 bbox 退路——bbox 比轮廓宽
    /// 27%、椭圆顶冲到 bbox 顶上方 0.5·脸高，模糊帧泄漏 71,000 px²、顶越界 524px，
    /// 这就是「左右移动有光晕气泡」；② α 满程阈值 0.30 太钝，150px/s 平移时稳态滞后
    /// ~13px，而椭圆门控外缘只有 ~1% 余量。修复后泄漏峰值 1,692 px²、顶越界 0。
    func testMotionHaloOvalFreezeAndAlphaRamp() throws {
        XCTAssertEqual(G.trackFullMotionRatio, 0.05, accuracy: 1e-9,
                       "α 满程阈值 0.30→0.05：再钝则 150px/s 平移滞后 13px 泄漏到头发")
        XCTAssertEqual(G.fastMotionRatio, 0.03, accuracy: 1e-9,
                       "复检阈值 0.06→0.03：120-240px/s 中等平移必须逐帧检，3 帧过时目标 = 12px 滞后下限")
        let src = try managerSource
        guard let start = src.range(of: "private func runVisionDetectionIfNeeded") else {
            XCTFail("runVisionDetectionIfNeeded 结构变了"); return
        }
        let end = src.range(of: "\n    // MARK: - Masks", range: start.upperBound..<src.endIndex)
        let vision = String(src[start.lowerBound..<(end?.upperBound ?? src.endIndex)])
        XCTAssertTrue(vision.contains("guard let contour = box(of: lm.faceContour), !brows.isEmpty else {"),
                      "轮廓/眉毛缺任一项必须发 .zero 冻结椭圆（bbox 退路椭圆是移动气泡的主因）")
        XCTAssertTrue(vision.contains("currentOvals.append(.zero)"),
                      "冻结椭圆以 append(.zero) 形式落盘，随脸盒平移逻辑兜住运动模糊帧")
        XCTAssertTrue(vision.contains("carried(prev.leftEye)"),
                      "丢关键点的检测帧五官点位要沿用上帧并随脸盒平移，否则眉洞消失眉毛发灰")
    }

}

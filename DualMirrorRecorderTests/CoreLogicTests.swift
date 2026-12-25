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
}

private extension CGAffineTransform {
    /// True when all six components are finite numbers (no NaN / inf).
    var isFiniteFixture: Bool {
        a.isFinite && b.isFinite && c.isFinite && d.isFinite && tx.isFinite && ty.isFinite
    }
}

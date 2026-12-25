import Foundation
import CoreGraphics

enum AspectRatioTemplate: String, CaseIterable, Codable {
    case r16_9 = "16:9"
    case r9_16 = "9:16"
    case r1_1 = "1:1"
    case r4_5 = "4:5"
    case original = "Original"

    var displayName: String {
        return rawValue
    }

    var localizedName: String {
        switch self {
        case .original:
            return L10n.aspectOriginal
        default:
            return rawValue
        }
    }

    /// Returns the aspect ratio as width/height
    var ratio: CGFloat? {
        switch self {
        case .r16_9: return 16.0 / 9.0
        case .r9_16: return 9.0 / 16.0
        case .r1_1: return 1.0
        case .r4_5: return 4.0 / 5.0
        case .original: return nil
        }
    }

    /// Calculate crop rect for given video dimensions
    func cropRect(for size: CGSize) -> CGRect {
        // Degenerate input (e.g. track not loaded yet) — return zero rect instead
        // of dividing by zero and producing NaN dimensions.
        guard size.width > 0, size.height > 0 else {
            return .zero
        }
        guard let targetRatio = ratio else {
            return CGRect(origin: .zero, size: size)
        }

        let videoRatio = size.width / size.height

        var cropWidth: CGFloat
        var cropHeight: CGFloat

        if videoRatio > targetRatio {
            // Video is wider, crop width
            cropHeight = size.height
            cropWidth = cropHeight * targetRatio
        } else {
            // Video is taller, crop height
            cropWidth = size.width
            cropHeight = cropWidth / targetRatio
        }

        // Ensure even dimensions
        cropWidth = floor(cropWidth / 2) * 2
        cropHeight = floor(cropHeight / 2) * 2

        let x = (size.width - cropWidth) / 2
        let y = (size.height - cropHeight) / 2

        return CGRect(x: x, y: y, width: cropWidth, height: cropHeight)
    }

    /// Icon for the template
    var iconName: String {
        switch self {
        case .r16_9: return "rectangle"
        case .r9_16: return "rectangle.portrait"
        case .r1_1: return "square"
        case .r4_5: return "rectangle.portrait"
        case .original: return "viewfinder"
        }
    }
}

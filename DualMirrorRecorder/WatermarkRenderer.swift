import Foundation
import AVFoundation
import UIKit
import CoreGraphics

enum WatermarkPosition: String, CaseIterable, Codable {
    case topLeft = "TopLeft"
    case topRight = "TopRight"
    case bottomLeft = "BottomLeft"
    case bottomRight = "BottomRight"

    var localizedName: String {
        switch self {
        case .topLeft: return L10n.isChinese ? "左上" : "Top Left"
        case .topRight: return L10n.isChinese ? "右上" : "Top Right"
        case .bottomLeft: return L10n.isChinese ? "左下" : "Bottom Left"
        case .bottomRight: return L10n.isChinese ? "右下" : "Bottom Right"
        }
    }
}

/// Manages watermark overlay for both preview and video export
class WatermarkRenderer {

    // MARK: - Preview Watermark Layer

    /// Create a CATextLayer for real-time preview watermark
    static func createPreviewWatermarkLayer(
        text: String,
        showTime: Bool,
        position: WatermarkPosition,
        containerSize: CGSize
    ) -> CATextLayer {
        let layer = CATextLayer()
        let displayText = buildDisplayText(text: text, showTime: showTime)

        layer.string = displayText
        layer.fontSize = 14
        layer.foregroundColor = UIColor.white.withAlphaComponent(0.8).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 1, height: 1)
        layer.shadowOpacity = 0.7
        layer.shadowRadius = 2
        layer.contentsScale = UIScreen.main.scale
        layer.alignmentMode = .natural

        let textSize = estimateTextSize(displayText, fontSize: 14)
        layer.frame = calculateFrame(textSize: textSize, position: position, containerSize: containerSize)

        return layer
    }

    /// Update an existing watermark layer's text (for time updates)
    static func updateWatermarkLayer(
        _ layer: CATextLayer,
        text: String,
        showTime: Bool,
        position: WatermarkPosition,
        containerSize: CGSize
    ) {
        let displayText = buildDisplayText(text: text, showTime: showTime)
        layer.string = displayText

        let textSize = estimateTextSize(displayText, fontSize: 14)
        layer.frame = calculateFrame(textSize: textSize, position: position, containerSize: containerSize)
    }

    // MARK: - Video Export Watermark

    /// Apply watermark to video using AVMutableVideoComposition
    static func applyWatermarkToVideo(
        inputURL: URL,
        outputURL: URL,
        text: String,
        showTime: Bool,
        position: WatermarkPosition,
        recordingStartTime: Date? = nil,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        let asset = AVAsset(url: inputURL)

        guard let videoTrack = asset.tracks(withMediaType: .video).first else {
            completion(.failure(WatermarkError.noVideoTrack))
            return
        }

        let videoSize = videoTrack.naturalSize
        let transform = videoTrack.preferredTransform
        let isPortrait = transform.a == 0
        let renderSize = isPortrait ? CGSize(width: videoSize.height, height: videoSize.width) : videoSize

        // Create text layer for watermark
        let displayText = buildDisplayText(text: text, showTime: showTime, recordingStartTime: recordingStartTime)
        let watermarkLayer = CATextLayer()
        watermarkLayer.string = displayText
        watermarkLayer.fontSize = max(renderSize.width / 30, 20)
        watermarkLayer.foregroundColor = UIColor.white.withAlphaComponent(0.8).cgColor
        watermarkLayer.shadowColor = UIColor.black.cgColor
        watermarkLayer.shadowOffset = CGSize(width: 1, height: 1)
        watermarkLayer.shadowOpacity = 0.7
        watermarkLayer.shadowRadius = 2
        watermarkLayer.contentsScale = UIScreen.main.scale

        let textSize = estimateTextSize(displayText, fontSize: watermarkLayer.fontSize)
        watermarkLayer.frame = calculateFrame(textSize: textSize, position: position, containerSize: renderSize)

        // Parent layer
        let parentLayer = CALayer()
        parentLayer.frame = CGRect(origin: .zero, size: renderSize)

        let videoLayer = CALayer()
        videoLayer.frame = CGRect(origin: .zero, size: renderSize)

        parentLayer.addSublayer(videoLayer)
        parentLayer.addSublayer(watermarkLayer)

        // Video composition
        let composition = AVMutableVideoComposition()
        composition.frameDuration = CMTime(value: 1, timescale: 30)
        composition.renderSize = renderSize
        composition.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parentLayer)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: asset.duration)

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        if isPortrait {
            layerInstruction.setTransform(transform, at: .zero)
        }
        instruction.layerInstructions = [layerInstruction]
        composition.instructions = [instruction]

        // Export
        guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            completion(.failure(WatermarkError.exportFailed))
            return
        }

        exportSession.outputURL = outputURL
        exportSession.outputFileType = .mp4
        exportSession.videoComposition = composition

        exportSession.exportAsynchronously {
            switch exportSession.status {
            case .completed:
                completion(.success(outputURL))
            case .failed:
                completion(.failure(exportSession.error ?? WatermarkError.exportFailed))
            default:
                completion(.failure(WatermarkError.exportFailed))
            }
        }
    }

    // MARK: - Helpers

    /// Build display text for watermark (used by both preview and video export)
    static func buildDisplayText(text: String, showTime: Bool, recordingStartTime: Date? = nil) -> String {
        var parts: [String] = []
        if !text.isEmpty {
            parts.append(text)
        }
        if showTime {
            let formatter = DateFormatter()
            // Use recording start time for video watermark, current time for preview
            let timeToFormat = recordingStartTime ?? Date()
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            parts.append(formatter.string(from: timeToFormat))
        }
        return parts.joined(separator: " | ")
    }

    private static func estimateTextSize(_ text: String, fontSize: CGFloat) -> CGSize {
        let font = UIFont.systemFont(ofSize: fontSize)
        let attributes = [NSAttributedString.Key.font: font]
        let size = (text as NSString).size(withAttributes: attributes)
        return CGSize(width: size.width + 16, height: size.height + 8)
    }

    private static func calculateFrame(textSize: CGSize, position: WatermarkPosition, containerSize: CGSize) -> CGRect {
        let margin: CGFloat = 12

        switch position {
        case .topLeft:
            return CGRect(x: margin, y: margin, width: textSize.width, height: textSize.height)
        case .topRight:
            return CGRect(x: containerSize.width - textSize.width - margin, y: margin, width: textSize.width, height: textSize.height)
        case .bottomLeft:
            return CGRect(x: margin, y: containerSize.height - textSize.height - margin, width: textSize.width, height: textSize.height)
        case .bottomRight:
            return CGRect(x: containerSize.width - textSize.width - margin, y: containerSize.height - textSize.height - margin, width: textSize.width, height: textSize.height)
        }
    }

    enum WatermarkError: Error {
        case noVideoTrack
        case exportFailed
    }
}

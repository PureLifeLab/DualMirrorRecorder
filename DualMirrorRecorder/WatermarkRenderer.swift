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
        case .topLeft: return L10n.watermarkTopLeft
        case .topRight: return L10n.watermarkTopRight
        case .bottomLeft: return L10n.watermarkBottomLeft
        case .bottomRight: return L10n.watermarkBottomRight
        }
    }
}

/// Manages watermark overlay for both preview and video export
class WatermarkRenderer {

    // MARK: - Preview Watermark Layer

    /// Create a CATextLayer for real-time preview watermark
    @MainActor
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
        layer.contentsScale = Self.currentDisplayScale()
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
        Task.detached(priority: .userInitiated) {
            let result: Result<URL, Error>
            do {
                let url = try await renderWatermark(
                    inputURL: inputURL,
                    outputURL: outputURL,
                    text: text,
                    showTime: showTime,
                    position: position,
                    recordingStartTime: recordingStartTime
                )
                result = .success(url)
            } catch {
                try? FileManager.default.removeItem(at: outputURL)
                result = .failure(error)
            }
            await MainActor.run {
                completion(result)
            }
        }
    }

    private static func renderWatermark(
        inputURL: URL,
        outputURL: URL,
        text: String,
        showTime: Bool,
        position: WatermarkPosition,
        recordingStartTime: Date?
    ) async throws -> URL {
        let asset = AVURLAsset(url: inputURL)

        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw WatermarkError.noVideoTrack
        }
        let duration = try await asset.load(.duration)
        let videoSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        // 仅 90/270 度旋转（a 与 d 均为 0）时才交换宽高得到竖屏渲染尺寸
        let isPortrait = transform.a == 0 && transform.d == 0
        let renderSize = isPortrait ? CGSize(width: videoSize.height, height: videoSize.width) : videoSize
        let screenScale = await MainActor.run { Self.currentDisplayScale() }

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
        watermarkLayer.contentsScale = screenScale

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
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        layerInstruction.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        composition.instructions = [instruction]

        // Export
        guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw WatermarkError.exportFailed
        }

        try? FileManager.default.removeItem(at: outputURL)
        exportSession.outputURL = outputURL
        exportSession.outputFileType = .mp4
        exportSession.videoComposition = composition

        await exportSession.export()

        switch exportSession.status {
        case .completed:
            return outputURL
        case .cancelled:
            throw CancellationError()
        default:
            throw exportSession.error ?? WatermarkError.exportFailed
        }
    }

    // MARK: - Helpers

    /// Current screen scale without the deprecated `UIScreen.main`. Falls back to
    /// 2.0 when the trait collection isn't resolved (e.g. off-screen contexts).
    @MainActor
    private static func currentDisplayScale() -> CGFloat {
        let scale = UITraitCollection.current.displayScale
        return scale > 0 ? scale : 2.0
    }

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

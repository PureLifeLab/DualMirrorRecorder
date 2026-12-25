import Foundation
import AVFoundation
import CoreImage
import CoreText
import UIKit

/// Composes two video files (front + back camera) into a single composite video
/// based on the recording layout (PiP, split horizontal, split vertical).
class VideoCompositor {

    enum CompositeLayout {
        case pictureInPicture
        case splitHorizontal  // Left-right
        case splitVertical    // Top-bottom
    }

    enum CompositorError: Error, LocalizedError {
        case noVideoTrack
        case exportFailed(String)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .noVideoTrack: return "No video track found"
            case .exportFailed(let reason): return "Export failed: \(reason)"
            case .cancelled: return "Composition was cancelled"
            }
        }
    }

    /// Compose two videos into one based on specified layout
    /// - Parameters:
    ///   - frontURL: Front camera video URL (displayed as main/left/top)
    ///   - backURL: Back camera video URL (displayed as PiP/right/bottom)
    ///   - layout: How to arrange the two videos
    ///   - outputSize: Target output resolution
    ///   - progressHandler: Progress callback (0.0 - 1.0)
    /// - Returns: URL of the composed video file
    func compose(
        frontURL: URL,
        backURL: URL,
        layout: CompositeLayout,
        outputSize: CGSize,
        progressHandler: @escaping (Double) -> Void
    ) async throws -> URL {
        let frontAsset = AVURLAsset(url: frontURL)
        let backAsset = AVURLAsset(url: backURL)

        // Load tracks
        guard let frontVideoTrack = try await frontAsset.loadTracks(withMediaType: .video).first else {
            throw CompositorError.noVideoTrack
        }
        guard let backVideoTrack = try await backAsset.loadTracks(withMediaType: .video).first else {
            throw CompositorError.noVideoTrack
        }

        // Get durations - use the shorter one
        let frontDuration = try await frontAsset.load(.duration)
        let backDuration = try await backAsset.load(.duration)
        let duration = CMTimeMinimum(frontDuration, backDuration)
        let timeRange = CMTimeRange(start: .zero, duration: duration)

        // Create composition
        let composition = AVMutableComposition()

        guard let compFrontTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CompositorError.noVideoTrack
        }
        guard let compBackTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CompositorError.noVideoTrack
        }

        try compFrontTrack.insertTimeRange(timeRange, of: frontVideoTrack, at: .zero)
        try compBackTrack.insertTimeRange(timeRange, of: backVideoTrack, at: .zero)

        // Add audio from front video (if available)
        if let frontAudioTrack = try await frontAsset.loadTracks(withMediaType: .audio).first {
            if let compAudioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try? compAudioTrack.insertTimeRange(timeRange, of: frontAudioTrack, at: .zero)
            }
        }

        // Get natural sizes
        let frontNaturalSize = try await frontVideoTrack.load(.naturalSize)
        let frontTransform = try await frontVideoTrack.load(.preferredTransform)
        let backNaturalSize = try await backVideoTrack.load(.naturalSize)
        let backTransform = try await backVideoTrack.load(.preferredTransform)

        // Calculate actual video sizes after transform
        let frontSize = appliedSize(naturalSize: frontNaturalSize, transform: frontTransform)
        let backSize = appliedSize(naturalSize: backNaturalSize, transform: backTransform)

        // Create video composition
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = outputSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)

        // Create instruction
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = timeRange

        // Layer instructions based on layout
        let frontLayerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compFrontTrack)
        let backLayerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compBackTrack)

        // Apply transforms based on layout
        let frontFinalTransform = calculateTransform(
            for: .front,
            layout: layout,
            naturalSize: frontNaturalSize,
            sourceTransform: frontTransform,
            actualSize: frontSize,
            outputSize: outputSize
        )
        let backFinalTransform = calculateTransform(
            for: .back,
            layout: layout,
            naturalSize: backNaturalSize,
            sourceTransform: backTransform,
            actualSize: backSize,
            outputSize: outputSize
        )

        frontLayerInstruction.setTransform(frontFinalTransform, at: .zero)
        backLayerInstruction.setTransform(backFinalTransform, at: .zero)

        // Front is background, back is overlay (for PiP: back on top)
        switch layout {
        case .pictureInPicture:
            instruction.layerInstructions = [backLayerInstruction, frontLayerInstruction]
        case .splitHorizontal, .splitVertical:
            instruction.layerInstructions = [backLayerInstruction, frontLayerInstruction]
        }

        videoComposition.instructions = [instruction]

        // Add app watermark for free users
        let isPro = await MainActor.run { PurchaseManager.shared.isPro }
        if !isPro {
            let videoLayer = CALayer()
            videoLayer.frame = CGRect(origin: .zero, size: outputSize)

            let overlayLayer = CALayer()
            overlayLayer.frame = CGRect(origin: .zero, size: outputSize)

            let watermarkLayer = CATextLayer()
            watermarkLayer.string = "DualView"
            // CATextLayer.font expects a CTFont/CGFont; build a CTFont matching the UIFont.
            let uiFont = UIFont.systemFont(ofSize: 16, weight: .medium)
            watermarkLayer.font = CTFontCreateWithName(uiFont.fontName as CFString, 16, nil)
            watermarkLayer.fontSize = 16
            watermarkLayer.foregroundColor = UIColor.white.withAlphaComponent(0.4).cgColor
            watermarkLayer.alignmentMode = .natural
            watermarkLayer.contentsScale = 2.0
            let textWidth: CGFloat = 120
            let textHeight: CGFloat = 24
            watermarkLayer.frame = CGRect(
                x: outputSize.width - textWidth - 20,
                y: 20,  // CALayer Y=0 is bottom in video composition
                width: textWidth,
                height: textHeight
            )
            overlayLayer.addSublayer(watermarkLayer)

            let parentLayer = CALayer()
            parentLayer.frame = CGRect(origin: .zero, size: outputSize)
            parentLayer.addSublayer(videoLayer)
            parentLayer.addSublayer(overlayLayer)

            videoComposition.animationTool = AVVideoCompositionCoreAnimationTool(
                postProcessingAsVideoLayer: videoLayer,
                in: parentLayer
            )
        }

        // Export
        let outputURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("composite_\(Int(Date().timeIntervalSince1970 * 1000))_\(UUID().uuidString.prefix(8)).mov")
        try? FileManager.default.removeItem(at: outputURL)

        guard let exportSession = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CompositorError.exportFailed("Cannot create export session")
        }

        exportSession.outputURL = outputURL
        exportSession.outputFileType = .mov
        exportSession.videoComposition = videoComposition

        // Monitor progress
        let progressTask = Task {
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 200_000_000) // 0.2s
                } catch {
                    break
                }
                let progress = Double(exportSession.progress)
                await MainActor.run { progressHandler(progress) }
            }
        }

        await exportSession.export()
        progressTask.cancel()

        switch exportSession.status {
        case .completed:
            await MainActor.run { progressHandler(1.0) }
            return outputURL
        case .cancelled:
            try? FileManager.default.removeItem(at: outputURL)
            throw CompositorError.cancelled
        default:
            try? FileManager.default.removeItem(at: outputURL)
            let errorMsg = exportSession.error?.localizedDescription ?? "Unknown error"
            throw CompositorError.exportFailed(errorMsg)
        }
    }

    // MARK: - Transform Calculation

    private enum CameraRole {
        case front, back
    }

    private func calculateTransform(
        for role: CameraRole,
        layout: CompositeLayout,
        naturalSize: CGSize,
        sourceTransform: CGAffineTransform,
        actualSize: CGSize,
        outputSize: CGSize
    ) -> CGAffineTransform {
        switch layout {
        case .pictureInPicture:
            return pipTransform(role: role, naturalSize: naturalSize, sourceTransform: sourceTransform, actualSize: actualSize, outputSize: outputSize)
        case .splitHorizontal:
            return splitHorizontalTransform(role: role, naturalSize: naturalSize, sourceTransform: sourceTransform, actualSize: actualSize, outputSize: outputSize)
        case .splitVertical:
            return splitVerticalTransform(role: role, naturalSize: naturalSize, sourceTransform: sourceTransform, actualSize: actualSize, outputSize: outputSize)
        }
    }

    /// PiP: front fills output, back is small window in top-right corner
    /// Matches app preview: pip width = 30% of output, aspect ratio = 9:16, positioned top-right
    private func pipTransform(role: CameraRole, naturalSize: CGSize, sourceTransform: CGAffineTransform, actualSize: CGSize, outputSize: CGSize) -> CGAffineTransform {
        if role == .front {
            // Front (main): fill entire output
            return fillTransform(naturalSize: naturalSize, sourceTransform: sourceTransform, actualSize: actualSize, targetRect: CGRect(origin: .zero, size: outputSize))
        } else {
            // Back (PiP): small window, top-right, 9:16 aspect ratio
            let pipWidth = outputSize.width * 0.3
            let pipHeight = pipWidth * (16.0 / 9.0) // Match app's 9:16 PiP ratio
            let margin: CGFloat = 20
            let pipRect = CGRect(
                x: outputSize.width - pipWidth - margin,
                y: margin, // Top-right (AVVideoComposition Y=0 is top)
                width: pipWidth,
                height: pipHeight
            )
            return fillTransform(naturalSize: naturalSize, sourceTransform: sourceTransform, actualSize: actualSize, targetRect: pipRect)
        }
    }

    /// Split horizontal: front on left, back on right
    private func splitHorizontalTransform(role: CameraRole, naturalSize: CGSize, sourceTransform: CGAffineTransform, actualSize: CGSize, outputSize: CGSize) -> CGAffineTransform {
        let halfWidth = outputSize.width / 2
        if role == .front {
            let targetRect = CGRect(x: 0, y: 0, width: halfWidth, height: outputSize.height)
            return fillTransform(naturalSize: naturalSize, sourceTransform: sourceTransform, actualSize: actualSize, targetRect: targetRect)
        } else {
            let targetRect = CGRect(x: halfWidth, y: 0, width: halfWidth, height: outputSize.height)
            return fillTransform(naturalSize: naturalSize, sourceTransform: sourceTransform, actualSize: actualSize, targetRect: targetRect)
        }
    }

    /// Split vertical: front (main) on bottom, back (overlay) on top — 与 CompositeBaker 一致
    private func splitVerticalTransform(role: CameraRole, naturalSize: CGSize, sourceTransform: CGAffineTransform, actualSize: CGSize, outputSize: CGSize) -> CGAffineTransform {
        let halfHeight = outputSize.height / 2
        if role == .front {
            let targetRect = CGRect(x: 0, y: halfHeight, width: outputSize.width, height: halfHeight)
            return fillTransform(naturalSize: naturalSize, sourceTransform: sourceTransform, actualSize: actualSize, targetRect: targetRect)
        } else {
            let targetRect = CGRect(x: 0, y: 0, width: outputSize.width, height: halfHeight)
            return fillTransform(naturalSize: naturalSize, sourceTransform: sourceTransform, actualSize: actualSize, targetRect: targetRect)
        }
    }

    /// Calculate transform to fill a target rect (aspect fill + center crop)
    /// Properly handles video orientation by separating rotation from positioning
    func fillTransform(naturalSize: CGSize, sourceTransform: CGAffineTransform, actualSize: CGSize, targetRect: CGRect) -> CGAffineTransform {
        // Guard against degenerate sizes: dividing by a zero width/height would
        // produce a NaN/infinite transform and blank out the composed frame.
        guard actualSize.width > 0, actualSize.height > 0,
              targetRect.width > 0, targetRect.height > 0 else {
            return sourceTransform
        }
        // Calculate scale to fill target rect (aspect fill)
        let scaleX = targetRect.width / actualSize.width
        let scaleY = targetRect.height / actualSize.height
        let scale = max(scaleX, scaleY)
        guard scale.isFinite, scale > 0 else { return sourceTransform }

        // Compute the scaled actual size
        let scaledWidth = actualSize.width * scale
        let scaledHeight = actualSize.height * scale

        // Center offset within target rect
        let offsetX = targetRect.origin.x + (targetRect.width - scaledWidth) / 2
        let offsetY = targetRect.origin.y + (targetRect.height - scaledHeight) / 2

        // Build transform: sourceTransform handles orientation,
        // then scale, then position into target rect
        // Use concatenating: point * sourceTransform * scale * translate
        let scaleT = CGAffineTransform(scaleX: scale, y: scale)
        let translateT = CGAffineTransform(translationX: offsetX, y: offsetY)

        return sourceTransform.concatenating(scaleT).concatenating(translateT)
    }

    /// Get actual display size after applying preferred transform
    private func appliedSize(naturalSize: CGSize, transform: CGAffineTransform) -> CGSize {
        let rect = CGRect(origin: .zero, size: naturalSize).applying(transform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }
}

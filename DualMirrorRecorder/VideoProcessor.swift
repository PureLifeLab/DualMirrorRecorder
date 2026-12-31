import Foundation
import AVFoundation
import CoreImage

/// Processes recorded video into multiple aspect ratio outputs (9:16 and 16:9)
class VideoProcessor {

    enum ProcessingError: Error, LocalizedError {
        case invalidAsset
        case noVideoTrack
        case exportFailed(String)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .invalidAsset: return "Invalid video asset"
            case .noVideoTrack: return "No video track found"
            case .exportFailed(let reason): return "Export failed: \(reason)"
            case .cancelled: return "Processing was cancelled"
            }
        }
    }

    struct AspectRatioConfig {
        let name: String
        let width: CGFloat
        let height: CGFloat

        var ratio: CGFloat { width / height }

        static let vertical = AspectRatioConfig(name: "9x16", width: 9, height: 16)
        static let horizontal = AspectRatioConfig(name: "16x9", width: 16, height: 9)
    }

    /// Process video into both 9:16 and 16:9 aspect ratios
    /// - Parameters:
    ///   - inputURL: URL of the source video file
    ///   - progressHandler: Callback for progress updates (0.0 - 1.0)
    /// - Returns: Array of URLs for the processed video files
    func processVideo(
        inputURL: URL,
        progressHandler: @escaping (Double) -> Void
    ) async throws -> [URL] {
        let asset = AVURLAsset(url: inputURL)

        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ProcessingError.noVideoTrack
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let correctedSize = appliedTransformSize(naturalSize, transform: transform)

        let configs: [AspectRatioConfig] = [.vertical, .horizontal]
        var outputURLs: [URL] = []

        for (index, config) in configs.enumerated() {
            let baseProgress = Double(index) / Double(configs.count)
            let segmentWeight = 1.0 / Double(configs.count)

            let outputURL = try await exportWithAspectRatio(
                asset: asset,
                videoTrack: videoTrack,
                sourceSize: correctedSize,
                transform: transform,
                config: config,
                progressHandler: { segmentProgress in
                    let totalProgress = baseProgress + segmentProgress * segmentWeight
                    progressHandler(totalProgress)
                }
            )
            outputURLs.append(outputURL)
        }

        progressHandler(1.0)
        return outputURLs
    }

    /// Crop a single video to one aspect ratio template (center crop).
    func processVideo(
        inputURL: URL,
        aspectRatio template: AspectRatioTemplate,
        progressHandler: @escaping (Double) -> Void
    ) async throws -> URL {
        guard let ratio = template.ratio else { return inputURL }
        let asset = AVURLAsset(url: inputURL)

        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ProcessingError.noVideoTrack
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let correctedSize = appliedTransformSize(naturalSize, transform: transform)
        let name = "single_" + template.rawValue.replacingOccurrences(of: ":", with: "x")
        let config = AspectRatioConfig(name: name, width: ratio * 1000, height: 1000)

        let outputURL = try await exportWithAspectRatio(
            asset: asset,
            videoTrack: videoTrack,
            sourceSize: correctedSize,
            transform: transform,
            config: config,
            progressHandler: progressHandler
        )
        progressHandler(1.0)
        return outputURL
    }

    // MARK: - Private

    private func exportWithAspectRatio(
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        sourceSize: CGSize,
        transform: CGAffineTransform,
        config: AspectRatioConfig,
        progressHandler: @escaping (Double) -> Void
    ) async throws -> URL {

        let composition = AVMutableComposition()

        // Add video track
        guard let compositionVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw ProcessingError.exportFailed("Cannot create video track")
        }

        let duration = try await asset.load(.duration)
        try compositionVideoTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: duration),
            of: videoTrack,
            at: .zero
        )

        // Add audio track if exists
        if let audioTrack = try await asset.loadTracks(withMediaType: .audio).first,
           let compositionAudioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
           ) {
            try? compositionAudioTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: duration),
                of: audioTrack,
                at: .zero
            )
        }

        // Calculate crop rect
        let cropRect = calculateCropRect(sourceSize: sourceSize, targetRatio: config)

        // Create video composition for cropping
        let videoComposition = AVMutableVideoComposition()
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        videoComposition.renderSize = cropRect.size

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compositionVideoTrack)

        // Apply transform: first apply the original video transform, then translate to crop
        var finalTransform = transform
        finalTransform = finalTransform.concatenating(
            CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y)
        )
        layerInstruction.setTransform(finalTransform, at: .zero)

        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]

        // Export
        let outputURL = generateOutputURL(config: config)

        // Remove existing file
        try? FileManager.default.removeItem(at: outputURL)

        guard let exportSession = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw ProcessingError.exportFailed("Cannot create export session")
        }

        exportSession.outputURL = outputURL
        exportSession.outputFileType = .mp4
        exportSession.videoComposition = videoComposition
        exportSession.shouldOptimizeForNetworkUse = true

        // Monitor progress
        let progressTask = Task {
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 200_000_000) // 200ms
                } catch {
                    break
                }
                let progress = Double(exportSession.progress)
                progressHandler(progress)
            }
        }

        await exportSession.export()
        progressTask.cancel()

        switch exportSession.status {
        case .completed:
            return outputURL
        case .cancelled:
            try? FileManager.default.removeItem(at: outputURL)
            throw ProcessingError.cancelled
        default:
            try? FileManager.default.removeItem(at: outputURL)
            let errorMsg = exportSession.error?.localizedDescription ?? "Unknown error"
            throw ProcessingError.exportFailed(errorMsg)
        }
    }

    /// Calculate the center crop rect for the target aspect ratio
    private func calculateCropRect(sourceSize: CGSize, targetRatio: AspectRatioConfig) -> CGRect {
        let sourceAspect = sourceSize.width / sourceSize.height
        let targetAspect = targetRatio.ratio

        var cropWidth: CGFloat
        var cropHeight: CGFloat

        if sourceAspect > targetAspect {
            // Source is wider - crop sides
            cropHeight = sourceSize.height
            cropWidth = cropHeight * targetAspect
        } else {
            // Source is taller - crop top/bottom
            cropWidth = sourceSize.width
            cropHeight = cropWidth / targetAspect
        }

        // Ensure even dimensions for video encoding
        cropWidth = floor(cropWidth / 2) * 2
        cropHeight = floor(cropHeight / 2) * 2

        let originX = (sourceSize.width - cropWidth) / 2
        let originY = (sourceSize.height - cropHeight) / 2

        return CGRect(x: originX, y: originY, width: cropWidth, height: cropHeight)
    }

    /// Correct size based on video track transform (handle portrait videos)
    private func appliedTransformSize(_ size: CGSize, transform: CGAffineTransform) -> CGSize {
        let rect = CGRect(origin: .zero, size: size).applying(transform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }

    /// Generate unique output file URL
    private func generateOutputURL(config: AspectRatioConfig) -> URL {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let timestamp = Int(Date().timeIntervalSince1970 * 1000)
        let suffix = UUID().uuidString.prefix(8)
        let filename = "dualview_\(config.name)_\(timestamp)_\(suffix).mp4"
        return documentsPath.appendingPathComponent(filename)
    }
}

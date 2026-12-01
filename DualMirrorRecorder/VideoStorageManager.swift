import Foundation
import AVFoundation
import UIKit

/// Metadata for a recorded video
struct VideoRecord: Codable, Identifiable {
    var id: String
    var fileName: String
    var createdAt: Date
    var duration: Double  // seconds
    var fileSize: Int64   // bytes
    var thumbnailFileName: String?

    var fileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(fileName)
    }

    var thumbnailURL: URL? {
        guard let thumb = thumbnailFileName else { return nil }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(thumb)
    }

    var formattedDuration: String {
        let mins = Int(duration) / 60
        let secs = Int(duration) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    var formattedDate: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: createdAt)
    }

    var formattedFileSize: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: fileSize)
    }
}

/// Manages local video storage and metadata tracking
class VideoStorageManager: ObservableObject {
    @Published var videos: [VideoRecord] = []

    private let metadataFileName = "video_records.json"
    /// In-memory thumbnail cache — cell bodies call getThumbnail repeatedly
    /// during scrolling, so avoid repeated disk reads and image decoding.
    private var thumbnailCache: [String: UIImage] = [:]
    static let shared = VideoStorageManager()

    init() {
        loadMetadata()
    }

    // MARK: - Public API

    /// Register a new video after recording
    func registerVideo(url: URL) {
        let fileName = url.lastPathComponent

        // Get video duration
        let asset = AVAsset(url: url)
        let duration = CMTimeGetSeconds(asset.duration)

        // Get file size
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0

        // Generate thumbnail
        let thumbnailFileName = "thumb_\(UUID().uuidString).jpg"
        generateThumbnail(for: url, saveTo: thumbnailFileName)

        let record = VideoRecord(
            id: UUID().uuidString,
            fileName: fileName,
            createdAt: Date(),
            duration: duration.isNaN ? 0 : duration,
            fileSize: fileSize,
            thumbnailFileName: thumbnailFileName
        )

        videos.insert(record, at: 0)
        saveMetadata()
    }

    /// Delete a video and its metadata
    func delete(id: String) {
        guard let record = videos.first(where: { $0.id == id }) else { return }

        // Delete video file
        try? FileManager.default.removeItem(at: record.fileURL)

        // Delete thumbnail
        if let thumbURL = record.thumbnailURL {
            try? FileManager.default.removeItem(at: thumbURL)
        }

        thumbnailCache.removeValue(forKey: id)
        videos.removeAll { $0.id == id }
        saveMetadata()
    }

    /// Delete multiple videos
    func deleteMultiple(ids: Set<String>) {
        for id in ids {
            delete(id: id)
        }
    }

    /// Get thumbnail image for a video (cached in memory)
    func getThumbnail(for record: VideoRecord) -> UIImage? {
        if let cached = thumbnailCache[record.id] { return cached }
        guard let thumbURL = record.thumbnailURL,
              FileManager.default.fileExists(atPath: thumbURL.path),
              let image = UIImage(contentsOfFile: thumbURL.path) else {
            return nil
        }
        thumbnailCache[record.id] = image
        return image
    }

    /// Check if a video file exists
    func videoExists(_ record: VideoRecord) -> Bool {
        return FileManager.default.fileExists(atPath: record.fileURL.path)
    }

    /// Clean up records for deleted files
    func cleanUpOrphanedRecords() {
        videos.removeAll { !videoExists($0) }
        saveMetadata()
    }

    /// Total storage used by recorded videos
    var totalStorageUsed: Int64 {
        return videos.reduce(0) { $0 + $1.fileSize }
    }

    var formattedTotalStorage: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: totalStorageUsed)
    }

    // MARK: - Thumbnail Generation

    private func generateThumbnail(for videoURL: URL, saveTo fileName: String) {
        let asset = AVAsset(url: videoURL)
        let imageGenerator = AVAssetImageGenerator(asset: asset)
        imageGenerator.appliesPreferredTrackTransform = true
        imageGenerator.maximumSize = CGSize(width: 300, height: 300)

        let time = CMTime(seconds: 0.5, preferredTimescale: 600)

        do {
            let cgImage = try imageGenerator.copyCGImage(at: time, actualTime: nil)
            let uiImage = UIImage(cgImage: cgImage)
            if let jpegData = uiImage.jpegData(compressionQuality: 0.7) {
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let thumbURL = docs.appendingPathComponent(fileName)
                try jpegData.write(to: thumbURL)
            }
        } catch {
            print("Thumbnail generation failed: \(error)")
        }
    }

    // MARK: - Persistence

    private var metadataURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(metadataFileName)
    }

    private func loadMetadata() {
        guard FileManager.default.fileExists(atPath: metadataURL.path) else { return }
        do {
            let data = try Data(contentsOf: metadataURL)
            videos = try JSONDecoder().decode([VideoRecord].self, from: data)
        } catch {
            print("Failed to load video metadata: \(error)")
        }
    }

    private func saveMetadata() {
        do {
            let data = try JSONEncoder().encode(videos)
            try data.write(to: metadataURL)
        } catch {
            print("Failed to save video metadata: \(error)")
        }
    }
}

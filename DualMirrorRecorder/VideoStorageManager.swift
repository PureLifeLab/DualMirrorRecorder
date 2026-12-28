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

    /// Register a new video after recording.
    /// 同步版本保留以兼容旧调用方；耗时操作（时长读取/缩略图生成）已改为异步路径。
    func registerVideo(url: URL) {
        Task { @MainActor in
            await registerVideoAsync(url: url)
        }
    }

    /// 异步登记成片：不在主线程读取时长或生成缩略图，避免导出结束时卡主线程。
    @MainActor
    func registerVideoAsync(url: URL) async {
        let fileName = url.lastPathComponent

        // 异步读取时长，避免废弃同步 API 与主线程阻塞。
        let asset = AVURLAsset(url: url)
        let assetDuration = (try? await asset.load(.duration).seconds) ?? 0
        let duration = (assetDuration.isFinite && assetDuration > 0) ? assetDuration : 0

        let fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

        let thumbnailFileName = "thumb_\(UUID().uuidString).jpg"
        let thumbURL = Self.documentsURL.appendingPathComponent(thumbnailFileName)
        if let jpegData = await Self.generateThumbnailData(for: url) {
            try? jpegData.write(to: thumbURL, options: .atomic)
        }

        let record = VideoRecord(
            id: UUID().uuidString,
            fileName: fileName,
            createdAt: Date(),
            duration: duration,
            fileSize: fileSize,
            thumbnailFileName: thumbnailFileName
        )

        videos.insert(record, at: 0)
        saveMetadata()
    }

    /// Delete a video and its metadata
    @MainActor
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
    @MainActor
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

    /// Clean up records for deleted files，并顺带删除失去记录的孤儿缩略图。
    @MainActor
    func cleanUpOrphanedRecords() {
        let removedIDs = videos.filter { !videoExists($0) }.map { $0.id }
        if !removedIDs.isEmpty {
            videos.removeAll { removedIDs.contains($0.id) }
            for id in removedIDs { thumbnailCache.removeValue(forKey: id) }
            saveMetadata()
        }

        // 删除不再被任何记录引用的 thumb_ 缩略图文件（只动 thumb_ 前缀，绝不碰视频文件）。
        let referenced = Set(videos.compactMap { $0.thumbnailFileName })
        let fm = FileManager.default
        let docs = Self.documentsURL
        if let files = try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent.hasPrefix("thumb_") {
                if !referenced.contains(file.lastPathComponent) {
                    try? fm.removeItem(at: file)
                }
            }
        }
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

    private static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// 在后台读取首帧并压成 JPEG 数据，避免阻塞主线程。
    private static func generateThumbnailData(for videoURL: URL) async -> Data? {
        await Task.detached(priority: .utility) { () -> Data? in
            let asset = AVURLAsset(url: videoURL)
            let imageGenerator = AVAssetImageGenerator(asset: asset)
            imageGenerator.appliesPreferredTrackTransform = true
            imageGenerator.maximumSize = CGSize(width: 300, height: 300)
            let time = CMTime(seconds: 0.5, preferredTimescale: 600)
            do {
                let cgImage = try imageGenerator.copyCGImage(at: time, actualTime: nil)
                let uiImage = UIImage(cgImage: cgImage)
                return uiImage.jpegData(compressionQuality: 0.7)
            } catch {
                print("Thumbnail generation failed: \(error)")
                return nil
            }
        }.value
    }

    // MARK: - Persistence

    private var metadataURL: URL {
        Self.documentsURL.appendingPathComponent(metadataFileName)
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
            try data.write(to: metadataURL, options: .atomic)
        } catch {
            print("Failed to save video metadata: \(error)")
        }
    }
}

/// Metadata for a photo taken with the dual-camera shutter.
/// The in-app album keeps its own JPEG copy so photos show up next to recorded videos.
struct PhotoRecord: Codable, Identifiable {
    var id: String
    var fileName: String
    var createdAt: Date
    var fileSize: Int64   // bytes

    static var photosDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("photos", isDirectory: true)
    }

    var fileURL: URL {
        Self.photosDirectory.appendingPathComponent(fileName)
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

/// Manages the in-app copies of photos captured with the dual-camera shutter.
/// The system photo library is add-only for this app (no read access), so the in-app
/// album stores its own JPEG copy alongside recorded videos.
class PhotoStorageManager: ObservableObject {
    @Published var photos: [PhotoRecord] = []

    private let metadataFileName = "photo_records.json"
    /// In-memory image cache — grid cells request the same image repeatedly while scrolling.
    private var imageCache: [String: UIImage] = [:]
    static let shared = PhotoStorageManager()

    init() {
        loadMetadata()
    }

    // MARK: - Public API

    /// Persist a JPEG copy of a captured photo and insert it at the top of the album.
    /// Returns the created record, or nil when the local write fails.
    @MainActor
    @discardableResult
    func registerPhoto(jpegData: Data, createdAt: Date = Date()) -> PhotoRecord? {
        let fm = FileManager.default
        let dir = PhotoRecord.photosDirectory
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileName = "photo_\(UUID().uuidString).jpg"
            let url = dir.appendingPathComponent(fileName)
            try jpegData.write(to: url, options: .atomic)

            let record = PhotoRecord(
                id: UUID().uuidString,
                fileName: fileName,
                createdAt: createdAt,
                fileSize: Int64(jpegData.count)
            )
            photos.insert(record, at: 0)
            saveMetadata()
            return record
        } catch {
            print("Failed to save photo copy: \(error)")
            return nil
        }
    }

    /// Delete an in-app photo copy and its metadata. Photos already saved in the
    /// system photo library are not touched (the app has no delete access there).
    @MainActor
    func delete(id: String) {
        guard let record = photos.first(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: record.fileURL)
        imageCache.removeValue(forKey: id)
        photos.removeAll { $0.id == id }
        saveMetadata()
    }

    @MainActor
    func deleteMultiple(ids: Set<String>) {
        for id in ids {
            delete(id: id)
        }
    }

    /// Get the full-size image for a photo (cached in memory).
    func getImage(for record: PhotoRecord) -> UIImage? {
        if let cached = imageCache[record.id] { return cached }
        guard FileManager.default.fileExists(atPath: record.fileURL.path),
              let image = UIImage(contentsOfFile: record.fileURL.path) else {
            return nil
        }
        imageCache[record.id] = image
        return image
    }

    func photoExists(_ record: PhotoRecord) -> Bool {
        FileManager.default.fileExists(atPath: record.fileURL.path)
    }

    /// Total storage used by in-app photo copies
    var totalStorageUsed: Int64 {
        return photos.reduce(0) { $0 + $1.fileSize }
    }

    var formattedTotalStorage: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: totalStorageUsed)
    }

    /// Clean up records for deleted files and remove orphaned photo_ files.
    @MainActor
    func cleanUpOrphanedRecords() {
        let removedIDs = photos.filter { !photoExists($0) }.map { $0.id }
        if !removedIDs.isEmpty {
            photos.removeAll { removedIDs.contains($0.id) }
            for id in removedIDs { imageCache.removeValue(forKey: id) }
            saveMetadata()
        }

        let referenced = Set(photos.map { $0.fileName })
        let dir = PhotoRecord.photosDirectory
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent.hasPrefix("photo_") && file.pathExtension == "jpg" {
                if !referenced.contains(file.lastPathComponent) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    // MARK: - Persistence

    private var metadataURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(metadataFileName)
    }

    private func loadMetadata() {
        guard FileManager.default.fileExists(atPath: metadataURL.path) else { return }
        do {
            let data = try Data(contentsOf: metadataURL)
            photos = try JSONDecoder().decode([PhotoRecord].self, from: data)
        } catch {
            print("Failed to load photo metadata: \(error)")
        }
    }

    private func saveMetadata() {
        do {
            let data = try JSONEncoder().encode(photos)
            try data.write(to: metadataURL, options: .atomic)
        } catch {
            print("Failed to save photo metadata: \(error)")
        }
    }
}

import SwiftUI
import AVKit
import UIKit

/// 「我的相册」的筛选维度：同屏浏览双摄照片与录制视频。
enum AlbumFilter: String, CaseIterable, Identifiable {
    case all, photos, videos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return L10n.albumFilterAll
        case .photos: return L10n.albumFilterPhotos
        case .videos: return L10n.albumFilterVideos
        }
    }
}

/// 网格里的一个条目：本地照片副本或录制视频，按时间倒序混排。
enum AlbumItem: Identifiable {
    case photo(PhotoRecord)
    case video(VideoRecord)

    var id: String {
        switch self {
        case .photo(let record): return "photo-\(record.id)"
        case .video(let record): return "video-\(record.id)"
        }
    }

    var createdAt: Date {
        switch self {
        case .photo(let record): return record.createdAt
        case .video(let record): return record.createdAt
        }
    }
}

struct GalleryView: View {
    @ObservedObject var storageManager = VideoStorageManager.shared
    @ObservedObject var photoManager = PhotoStorageManager.shared
    @State private var filter: AlbumFilter = .all
    @State private var selectedVideo: VideoRecord?
    @State private var selectedPhoto: PhotoRecord?
    @State private var isSelecting = false
    @State private var selectedPhotoIds: Set<String> = []
    @State private var selectedVideoIds: Set<String> = []
    @State private var showDeleteConfirm = false
    @Environment(\.dismiss) private var dismiss

    private var hasAnyContent: Bool {
        !photoManager.photos.isEmpty || !storageManager.videos.isEmpty
    }

    private var selectedCount: Int {
        selectedPhotoIds.count + selectedVideoIds.count
    }

    private var items: [AlbumItem] {
        var result: [AlbumItem] = []
        if filter == .all || filter == .photos {
            result += photoManager.photos.map { AlbumItem.photo($0) }
        }
        if filter == .all || filter == .videos {
            result += storageManager.videos.map { AlbumItem.video($0) }
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    private var totalFormattedStorage: String {
        let total = storageManager.totalStorageUsed + photoManager.totalStorageUsed
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: total)
    }

    private var countSummary: String {
        "\(L10n.photoCount(photoManager.photos.count)) · \(L10n.videoCount(storageManager.videos.count))"
    }

    var body: some View {
        NavigationView {
            Group {
                if hasAnyContent {
                    contentView
                } else {
                    emptyStateView
                }
            }
            .navigationTitle(L10n.myAlbum)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .semanticLeading) {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                            .foregroundColor(.white)
                    }
                }
                ToolbarItem(placement: .semanticTrailing) {
                    if hasAnyContent && !items.isEmpty {
                        Button(action: {
                            isSelecting.toggle()
                            selectedPhotoIds.removeAll()
                            selectedVideoIds.removeAll()
                        }) {
                            Text(isSelecting ? L10n.cancel : L10n.select)
                                .font(.body)
                        }
                    }
                }
            }
            .sheet(item: $selectedVideo) { video in
                VideoPlayerView(video: video)
            }
            .alert(L10n.confirmDelete, isPresented: $showDeleteConfirm) {
                Button(L10n.delete, role: .destructive) {
                    photoManager.deleteMultiple(ids: selectedPhotoIds)
                    storageManager.deleteMultiple(ids: selectedVideoIds)
                    selectedPhotoIds.removeAll()
                    selectedVideoIds.removeAll()
                    isSelecting = false
                }
                Button(L10n.cancel, role: .cancel) {}
            } message: {
                Text(L10n.deleteSelectedItemsMessage(selectedCount))
            }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $selectedPhoto) { photo in
            PhotoViewerView(photo: photo, photoManager: photoManager)
        }
        .onAppear {
            storageManager.cleanUpOrphanedRecords()
            photoManager.cleanUpOrphanedRecords()
#if DEBUG
            // 走查用：-uiPreviewPlayer 直接打开第一条成片的播放页，用来核对
            // 操作栏与免费用户升级提示的布局（仅 DEBUG，不影响正式包）。
            if ProcessInfo.processInfo.arguments.contains("-uiPreviewPlayer"),
               selectedVideo == nil, let first = storageManager.videos.first {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    selectedVideo = first
                }
            }
#endif
        }
    }

    // MARK: - Empty States

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 48))
                .foregroundColor(.gray)
            Text(L10n.noAlbumItems)
                .foregroundColor(.gray)
                .font(.headline)
            Text(L10n.albumItemsAppearHere)
                .foregroundColor(.gray.opacity(0.7))
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
    }

    private var filteredEmptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: filter == .photos ? "camera" : "video.slash")
                .font(.system(size: 48))
                .foregroundColor(.gray)
            Text(filter == .photos ? L10n.noPhotosTaken : L10n.noVideosRecorded)
                .foregroundColor(.gray)
                .font(.headline)
            Text(filter == .photos ? L10n.photosAppearHere : L10n.recordedVideosAppearHere)
                .foregroundColor(.gray.opacity(0.7))
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Content

    private var contentView: some View {
        VStack(spacing: 0) {
            Picker("", selection: $filter) {
                ForEach(AlbumFilter.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 8)

            // Storage and item counts
            HStack {
                Text(L10n.storageUsed)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(totalFormattedStorage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text(countSummary)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            if items.isEmpty {
                filteredEmptyStateView
            } else {
                ScrollView {
                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 4),
                        GridItem(.flexible(), spacing: 4)
                    ], spacing: 4) {
                        ForEach(items) { item in
                            switch item {
                            case .photo(let photo):
                                PhotoThumbnailCell(
                                    photo: photo,
                                    isSelecting: isSelecting,
                                    isSelected: selectedPhotoIds.contains(photo.id),
                                    photoManager: photoManager
                                )
                                .onTapGesture {
                                    if isSelecting {
                                        togglePhotoSelection(photo.id)
                                    } else {
                                        selectedPhoto = photo
                                    }
                                }
                            case .video(let video):
                                VideoThumbnailCell(
                                    video: video,
                                    isSelecting: isSelecting,
                                    isSelected: selectedVideoIds.contains(video.id),
                                    storageManager: storageManager
                                )
                                .onTapGesture {
                                    if isSelecting {
                                        toggleVideoSelection(video.id)
                                    } else {
                                        selectedVideo = video
                                    }
                                }
                            }
                        }
                    }
                    .padding(4)
                }
            }

            // Bottom toolbar when selecting
            if isSelecting && selectedCount > 0 {
                deleteToolbar
            }
        }
    }

    // MARK: - Delete Toolbar

    private var deleteToolbar: some View {
        HStack {
            Spacer()
            Button(action: { showDeleteConfirm = true }) {
                HStack {
                    Image(systemName: "trash")
                    Text(L10n.deleteWithCount(selectedCount))
                }
                .foregroundColor(.red)
                .padding(.vertical, 12)
                .padding(.horizontal, 24)
                .background(Color.red.opacity(0.15))
                .cornerRadius(10)
            }
            Spacer()
        }
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.9))
    }

    private func togglePhotoSelection(_ id: String) {
        if selectedPhotoIds.contains(id) {
            selectedPhotoIds.remove(id)
        } else {
            selectedPhotoIds.insert(id)
        }
    }

    private func toggleVideoSelection(_ id: String) {
        if selectedVideoIds.contains(id) {
            selectedVideoIds.remove(id)
        } else {
            selectedVideoIds.insert(id)
        }
    }
}

// MARK: - Photo Thumbnail Cell

struct PhotoThumbnailCell: View {
    let photo: PhotoRecord
    let isSelecting: Bool
    let isSelected: Bool
    let photoManager: PhotoStorageManager

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let image = photoManager.getImage(for: photo) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(minHeight: 180)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color.gray.opacity(0.3))
                    .frame(minHeight: 180)
                    .overlay(
                        Image(systemName: "photo.fill")
                            .foregroundColor(.gray)
                            .font(.title)
                    )
            }

            // Date badge
            VStack(alignment: .leading, spacing: 2) {
                Spacer()
                HStack {
                    Text(photo.formattedDate)
                        .font(.caption2)
                        .fontWeight(.medium)
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.7))
                        .cornerRadius(4)
                        .lineLimit(1)
                    Spacer()
                }
            }
            .padding(6)

            // Selection indicator
            if isSelecting {
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(isSelected ? .blue : .white)
                            .font(.title3)
                            .shadow(radius: 2)
                            .padding(8)
                    }
                    Spacer()
                }
            }
        }
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.blue : Color.clear, lineWidth: 2)
        )
    }
}

// MARK: - Photo Viewer

struct PhotoViewerView: View {
    let photo: PhotoRecord
    @ObservedObject var photoManager: PhotoStorageManager
    @Environment(\.dismiss) private var dismiss
    @State private var showDeleteConfirm = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let image = photoManager.getImage(for: photo) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "photo")
                        .font(.system(size: 44))
                        .foregroundColor(.gray)
                    Text(L10n.noPhotosTaken)
                        .font(.subheadline)
                        .foregroundColor(.gray)
                }
            }
        }
        .overlay(alignment: .top) {
            HStack(spacing: 16) {
                Button(action: { dismiss() }) {
                    Image(systemName: "xmark")
                        .font(.title3)
                        .foregroundColor(.white)
                        .padding(12)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Circle())
                }
                Spacer()
                ShareLink(item: photo.fileURL) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.title3)
                        .foregroundColor(.white)
                        .padding(12)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Circle())
                }
                Button(action: { showDeleteConfirm = true }) {
                    Image(systemName: "trash")
                        .font(.title3)
                        .foregroundColor(.red)
                        .padding(12)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 2) {
                Text(photo.formattedDate)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.85))
                Text(photo.formattedFileSize)
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.6))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.5))
            .cornerRadius(12)
            .padding(.bottom, 16)
        }
        .alert(L10n.confirmDelete, isPresented: $showDeleteConfirm) {
            Button(L10n.delete, role: .destructive) {
                photoManager.delete(id: photo.id)
                dismiss()
            }
            Button(L10n.cancel, role: .cancel) {}
        } message: {
            Text(L10n.deleteSelectedItemsMessage(1))
        }
    }
}

// MARK: - Video Thumbnail Cell

struct VideoThumbnailCell: View {
    let video: VideoRecord
    let isSelecting: Bool
    let isSelected: Bool
    let storageManager: VideoStorageManager

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Thumbnail
            if let thumbnail = storageManager.getThumbnail(for: video) {
                Image(uiImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(minHeight: 180)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color.gray.opacity(0.3))
                    .frame(minHeight: 180)
                    .overlay(
                        Image(systemName: "video.fill")
                            .foregroundColor(.gray)
                            .font(.title)
                    )
            }

            // Duration badge
            VStack(alignment: .leading, spacing: 2) {
                Spacer()
                HStack {
                    Text(video.formattedDuration)
                        .font(.caption2)
                        .fontWeight(.medium)
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.7))
                        .cornerRadius(4)
                    Spacer()
                }
            }
            .padding(6)

            // Selection indicator
            if isSelecting {
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(isSelected ? .blue : .white)
                            .font(.title3)
                            .shadow(radius: 2)
                            .padding(8)
                    }
                    Spacer()
                }
            }
        }
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.blue : Color.clear, lineWidth: 2)
        )
    }
}

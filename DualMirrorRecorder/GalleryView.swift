import SwiftUI
import AVKit

struct GalleryView: View {
    @ObservedObject var storageManager = VideoStorageManager.shared
    @State private var selectedVideo: VideoRecord?
    @State private var isSelecting = false
    @State private var selectedIds: Set<String> = []
    @State private var showDeleteConfirm = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Group {
                if storageManager.videos.isEmpty {
                    emptyStateView
                } else {
                    videoGridView
                }
            }
            .navigationTitle(L10n.isChinese ? "我的视频" : "My Videos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                            .foregroundColor(.white)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !storageManager.videos.isEmpty {
                        Button(action: { isSelecting.toggle(); selectedIds.removeAll() }) {
                            Text(isSelecting
                                ? (L10n.isChinese ? "取消" : "Cancel")
                                : (L10n.isChinese ? "选择" : "Select"))
                                .font(.body)
                        }
                    }
                }
            }
            .sheet(item: $selectedVideo) { video in
                VideoPlayerView(video: video)
            }
            .alert(L10n.isChinese ? "确认删除" : "Confirm Delete", isPresented: $showDeleteConfirm) {
                Button(L10n.isChinese ? "删除" : "Delete", role: .destructive) {
                    storageManager.deleteMultiple(ids: selectedIds)
                    selectedIds.removeAll()
                    isSelecting = false
                }
                Button(L10n.isChinese ? "取消" : "Cancel", role: .cancel) {}
            } message: {
                let count = selectedIds.count
                Text(L10n.isChinese
                    ? "确定删除选中的 \(count) 个视频？此操作不可撤销。"
                    : "Delete \(count) selected video(s)? This cannot be undone.")
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            storageManager.cleanUpOrphanedRecords()
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: "video.slash")
                .font(.system(size: 48))
                .foregroundColor(.gray)
            Text(L10n.isChinese ? "还没有录制视频" : "No videos recorded yet")
                .foregroundColor(.gray)
                .font(.headline)
            Text(L10n.isChinese ? "录制的视频将显示在这里" : "Recorded videos will appear here")
                .foregroundColor(.gray.opacity(0.7))
                .font(.subheadline)
        }
    }

    // MARK: - Video Grid

    private var videoGridView: some View {
        VStack(spacing: 0) {
            // Storage info
            HStack {
                Text(L10n.isChinese ? "已用空间: " : "Storage: ")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(storageManager.formattedTotalStorage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(storageManager.videos.count) " + (L10n.isChinese ? "个视频" : "videos"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            ScrollView {
                LazyVGrid(columns: [
                    GridItem(.flexible(), spacing: 4),
                    GridItem(.flexible(), spacing: 4)
                ], spacing: 4) {
                    ForEach(storageManager.videos) { video in
                        VideoThumbnailCell(
                            video: video,
                            isSelecting: isSelecting,
                            isSelected: selectedIds.contains(video.id),
                            storageManager: storageManager
                        )
                        .onTapGesture {
                            if isSelecting {
                                toggleSelection(video.id)
                            } else {
                                selectedVideo = video
                            }
                        }
                    }
                }
                .padding(4)
            }

            // Bottom toolbar when selecting
            if isSelecting && !selectedIds.isEmpty {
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
                    Text(L10n.isChinese
                        ? "删除 (\(selectedIds.count))"
                        : "Delete (\(selectedIds.count))")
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

    private func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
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

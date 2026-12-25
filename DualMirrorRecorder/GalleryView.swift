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
            .navigationTitle(L10n.myVideos)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .semanticLeading) {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                            .foregroundColor(.white)
                    }
                }
                ToolbarItem(placement: .semanticTrailing) {
                    if !storageManager.videos.isEmpty {
                        Button(action: { isSelecting.toggle(); selectedIds.removeAll() }) {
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
                    storageManager.deleteMultiple(ids: selectedIds)
                    selectedIds.removeAll()
                    isSelecting = false
                }
                Button(L10n.cancel, role: .cancel) {}
            } message: {
                Text(L10n.deleteSelectedMessage(selectedIds.count))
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
            Text(L10n.noVideosRecorded)
                .foregroundColor(.gray)
                .font(.headline)
            Text(L10n.recordedVideosAppearHere)
                .foregroundColor(.gray.opacity(0.7))
                .font(.subheadline)
        }
    }

    // MARK: - Video Grid

    private var videoGridView: some View {
        VStack(spacing: 0) {
            // Storage info
            HStack {
                Text(L10n.storageUsed)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(storageManager.formattedTotalStorage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text(L10n.videoCount(storageManager.videos.count))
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
                    Text(L10n.deleteWithCount(selectedIds.count))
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

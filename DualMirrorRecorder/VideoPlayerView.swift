import SwiftUI
import AVKit
import Photos

struct VideoPlayerView: View {
    let video: VideoRecord
    @ObservedObject private var purchaseManager = PurchaseManager.shared
    @State private var player: AVPlayer?
    @State private var showShareSheet = false
    @State private var showDeleteConfirm = false
    @State private var showExportSuccess = false
    @State private var showPaywall = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // Video player
                if let player = player {
                    VideoPlayer(player: player)
                        .edgesIgnoringSafeArea(.horizontal)
                } else {
                    Color.black
                        .overlay(
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        )
                }

                // Video info
                videoInfoBar

                // Action buttons
                actionBar
            }
            .navigationTitle(video.formattedDate)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                            .foregroundColor(.white)
                    }
                }
            }
            .onAppear { setupPlayer() }
            .onDisappear { player?.pause() }
            .alert(L10n.confirmDelete, isPresented: $showDeleteConfirm) {
                Button(L10n.delete, role: .destructive) {
                    VideoStorageManager.shared.delete(id: video.id)
                    dismiss()
                }
                Button(L10n.cancel, role: .cancel) {}
            } message: {
                Text(L10n.deleteMessage)
            }
            .alert(L10n.exportSuccess, isPresented: $showExportSuccess) {
                Button(L10n.ok, role: .cancel) {}
            } message: {
                Text(L10n.exportSuccessMessage)
            }
            .sheet(isPresented: $showShareSheet) {
                ShareSheet(activityItems: [video.fileURL])
            }
            .sheet(isPresented: $showPaywall) {
                PaywallView()
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Video Info

    private var videoInfoBar: some View {
        HStack(spacing: 20) {
            Label(video.formattedDuration, systemImage: "clock")
                .font(.caption)
                .foregroundColor(.secondary)
            Label(video.formattedFileSize, systemImage: "doc")
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.9))
    }

    // MARK: - Action Bar

    private var actionBar: some View {
        HStack(spacing: 32) {
            // Share
            Button(action: {
                if purchaseManager.isPro {
                    showShareSheet = true
                } else {
                    showPaywall = true
                }
            }) {
                VStack(spacing: 4) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.title3)
                        if !purchaseManager.isPro {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8))
                                .foregroundColor(.orange)
                                .offset(x: 4, y: -4)
                        }
                    }
                    Text(L10n.share)
                        .font(.caption2)
                }
                .foregroundColor(.white)
            }

            // Export to Photos
            Button(action: {
                if purchaseManager.isPro {
                    exportToPhotos()
                } else {
                    showPaywall = true
                }
            }) {
                VStack(spacing: 4) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.title3)
                        if !purchaseManager.isPro {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8))
                                .foregroundColor(.orange)
                                .offset(x: 4, y: -4)
                        }
                    }
                    Text(L10n.exportToAlbum)
                        .font(.caption2)
                }
                .foregroundColor(.white)
            }

            // Delete
            Button(action: { showDeleteConfirm = true }) {
                VStack(spacing: 4) {
                    Image(systemName: "trash")
                        .font(.title3)
                    Text(L10n.delete)
                        .font(.caption2)
                }
                .foregroundColor(.red)
            }
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.9))
    }

    // MARK: - Actions

    private func setupPlayer() {
        guard VideoStorageManager.shared.videoExists(video) else { return }
        player = AVPlayer(url: video.fileURL)
        player?.play()

        // Loop playback
        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player?.currentItem,
            queue: .main
        ) { _ in
            player?.seek(to: .zero)
            player?.play()
        }
    }

    private func exportToPhotos() {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }

            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: video.fileURL)
            }) { success, _ in
                DispatchQueue.main.async {
                    if success {
                        showExportSuccess = true
                    }
                }
            }
        }
    }
}

// MARK: - Share Sheet

struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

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
    @State private var exportErrorMessage: String?
    @State private var showExportError = false
    @State private var showPaywall = false
    @State private var loadFailed = false
    @State private var loopObserver: NSObjectProtocol?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // Video player
                if let player = player {
                    VideoPlayer(player: player)
                        .edgesIgnoringSafeArea(.horizontal)
                } else if loadFailed {
                    Color.black
                        .overlay(
                            VStack(spacing: 12) {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.title)
                                    .foregroundColor(.gray)
                                Text(L10n.videoUnavailable)
                                    .foregroundColor(.gray)
                            }
                        )
                } else {
                    Color.black
                        .overlay(
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        )
                }

                // Video info
                videoInfoBar

                // 免费用户的升级提示（不拦截任何操作）
                if !purchaseManager.isPro {
                    proUpsellBanner
                }

                // Action buttons
                actionBar
            }
            .navigationTitle(video.formattedDate)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .semanticLeading) {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                            .foregroundColor(.white)
                    }
                }
            }
            .onAppear { setupPlayer() }
            .onDisappear {
                player?.pause()
                // Remove the loop observer; the token previously wasn't stored,
                // so every visit leaked one observer that kept a View copy alive.
                if let loopObserver {
                    NotificationCenter.default.removeObserver(loopObserver)
                    self.loopObserver = nil
                }
            }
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
            .alert(exportErrorMessage ?? L10n.exportFailed, isPresented: $showExportError) {
                Button(L10n.ok, role: .cancel) {}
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

    /// 转化入口保留，但改成「提示」而不是「拦截」：不弹付费墙、不挡分享，
    /// 用户主动点才进去。单独占一行，避免和时长/体积抢宽度，长语种也不会截断。
    /// 免费用户看到的差异只有品牌水印、4K、时长上限这三项，文案不额外承诺别的。
    private var proUpsellBanner: some View {
        Button(action: { showPaywall = true }) {
            HStack(spacing: 6) {
                Image(systemName: "crown.fill")
                    .font(.system(size: 11))
                Text(L10n.proUpsellHint)
                    .font(.caption)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .opacity(0.7)
            }
            .foregroundColor(.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.92))
        }
    }

    // MARK: - Action Bar

    private var actionBar: some View {
        HStack(spacing: 32) {
            // Share —— 对所有用户开放：成片本来就会自动存进系统相册，
            // 应用内再加锁拦不住分享，只会在用户最想发出去的那一刻制造摩擦。
            Button(action: { showShareSheet = true }) {
                VStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.title3)
                    Text(L10n.share)
                        .font(.caption2)
                }
                .foregroundColor(.white)
            }

            // Export to Photos —— 同上：只是把已属于用户的文件再存一次，不该收费
            Button(action: { exportToPhotos() }) {
                VStack(spacing: 4) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.title3)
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
        guard VideoStorageManager.shared.videoExists(video) else {
            loadFailed = true
            return
        }
        let newPlayer = AVPlayer(url: video.fileURL)
        player = newPlayer
        newPlayer.play()

        // Loop playback. Capture the item/player locally (not self) so the
        // observer callback doesn't retain the SwiftUI View; store the token
        // so it can be removed in onDisappear.
        if let item = newPlayer.currentItem {
            loopObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak newPlayer] _ in
                newPlayer?.seek(to: .zero) { _ in newPlayer?.play() }
            }
        }
    }

    private func exportToPhotos() {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    exportErrorMessage = L10n.exportPermissionDenied
                    showExportError = true
                }
                return
            }

            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: video.fileURL)
            }) { success, _ in
                DispatchQueue.main.async {
                    if success {
                        showExportSuccess = true
                    } else {
                        // Do not surface the raw NSError text; show a localized message.
                        exportErrorMessage = L10n.exportFailed
                        showExportError = true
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
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        // On iPad the activity sheet must be anchored to a popover source,
        // otherwise presenting it as a sheet crashes with NSInvalidArgumentException.
        if let popover = controller.popoverPresentationController {
            let anchoringView = Self.topViewController()?.view
            popover.sourceView = anchoringView
            popover.sourceRect = anchoringView?.bounds ?? .zero
            popover.permittedArrowDirections = .any
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}

    /// Find the topmost presented view controller to anchor the iPad popover.
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let window = scenes
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

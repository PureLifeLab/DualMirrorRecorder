import SwiftUI
import AVFoundation
import UIKit
import os.log

struct ContentView: View {
    @StateObject private var cameraManager = CameraManager()
    @StateObject private var levelDetector = LevelDetector()
    @ObservedObject private var purchaseManager = PurchaseManager.shared
    @State private var showSettings = false
    @State private var showGallery = false
    @State private var showPaywall = false
    @State private var showStylePanel = false
    @State private var showMorePanel = false
    @State private var mainCameraPosition: CameraPosition = .back
    @Environment(\.splashActive) private var splashActive
    @State private var pendingPermissionRequest = false

    private let cvInitTime = Date()

    var body: some View {
        ZStack {
            Color.black.edgesIgnoringSafeArea(.all)

            // Camera always rendered so makeUIView runs immediately
            // Hidden via opacity until camera is fully configured
            cameraContentView
                .opacity(cameraManager.isCameraConfigured ? 1 : 0)
                .animation(.none, value: cameraManager.isCameraConfigured)

            // Loading overlay: show until camera is configured OR error occurs
            if !cameraManager.isCameraConfigured && cameraManager.cameraError == nil {
                loadingView
                    .transition(.opacity)
                    .animation(.easeInOut(duration: 0.3), value: cameraManager.isCameraConfigured)
            }

            // Error overlay for permission denied / camera error
            if !cameraManager.isCameraConfigured, let error = cameraManager.cameraError {
                errorOverlay(error)
            }
        }
        .onAppear {
            if cameraManager.showLevel {
                levelDetector.start()
            }
#if DEBUG
            // 仅用于模拟器/UI 测试截图：不触发真实相机即可预览控制层与相册。
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-uiPreview") {
                cameraManager.isCameraConfigured = true
                if args.contains("-uiPreviewGallery") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showGallery = true }
                }
                if args.contains("-uiPreviewSettings") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { showSettings = true }
                }
                if args.contains("-uiPreviewStylePanel") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { showStylePanel = true }
                }
                if args.contains("-uiPreviewPaywall") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { showPaywall = true }
                    if args.contains("-uiPreviewAutoBuy") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            Task { await PurchaseManager.shared.purchase() }
                        }
                    }
                }
                return
            }
            // 真机验证拍照链路：相机就绪后自动拍一张双摄照片（可选自动打开相册）。
            if args.contains("-autoSnapPhoto") {
                var tries = 0
                Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
                    tries += 1
                    guard cameraManager.isCameraConfigured else {
                        if tries > 40 { timer.invalidate() }
                        return
                    }
                    timer.invalidate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        cameraManager.captureDualPhoto()
                        if args.contains("-autoGalleryAfterSnap") {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { showGallery = true }
                        }
                    }
                }
            }
#endif
            let elapsed = Date().timeIntervalSince(cvInitTime)
            os_log("[Startup] ContentView.onAppear after %{public}.3fs", log: startupLog, type: .info, elapsed)
            requestPermissions()
        }
        .onDisappear {
            levelDetector.stop()
            cameraManager.cleanUp()
        }
        .onChange(of: cameraManager.showLevel) { show in
            if show {
                levelDetector.start()
            } else {
                levelDetector.stop()
            }
        }
        .onChange(of: cameraManager.freeLimitReached) { reached in
            if reached && !purchaseManager.isPro {
                // Auto-show paywall after a short delay for better UX
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    if !PurchaseManager.shared.isPro && cameraManager.freeLimitReached {
                        showPaywall = true
                    }
                }
            }
        }
        .onChange(of: purchaseManager.isPro) { isPro in
            // A successful purchase must clear the "free trial ended" overlay,
            // otherwise paying users stay locked out of the camera.
            if isPro {
                cameraManager.freeLimitReached = false
            }
        }
        .onChange(of: splashActive) { active in
            // The splash has fully faded out: run the first-launch permission
            // request that was held back in `requestPermissions()`.
            // The environment value read inside this view can still be stale
            // during the change callback, so bypass the splash gate explicitly.
            guard !active, pendingPermissionRequest else { return }
            pendingPermissionRequest = false
            requestPermissions(bypassSplashHold: true)
        }
    }

    // MARK: - Loading View

    private var loadingView: some View {
        ZStack {
            Color.black.edgesIgnoringSafeArea(.all)
            
            VStack(spacing: 20) {
                // App logo or icon
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 60))
                    .foregroundColor(.white)
                    .padding(.bottom, 8)
                
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    .scaleEffect(1.3)
                
                Text(L10n.initializingCameras)
                    .foregroundColor(.white)
                    .font(.headline)
                    .fontWeight(.medium)
                
                Text(L10n.loadingSubtitle)
                    .foregroundColor(.gray)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
        }
    }

    // MARK: - Camera Content

    private var layoutIconName: String {
        switch cameraManager.currentLayout {
        case .pictureInPicture:
            return "rectangle.split.2x1"      // Next: left-right
        case .splitScreen:
            return "rectangle.split.1x2"      // Next: top-bottom
        case .splitScreenVertical:
            return "pip"                       // Next: PiP
        }
    }

    private var cameraContentView: some View {
        ZStack {
            // Dual camera preview - wrapped to avoid unnecessary updates
            CameraPreviewWrapper(cameraManager: cameraManager)
                .equatable()
                .edgesIgnoringSafeArea(.all)

            if cameraManager.showGridLines {
                GridOverlay()
                    .ignoresSafeArea()
            }

            if cameraManager.showLevel {
                LevelOverlay(rollDegrees: levelDetector.rollDegrees)
                    .ignoresSafeArea()
            }

            // Error overlay
            if let error = cameraManager.cameraError {
                errorOverlay(error)
            }

            // 室外亮背景下保证顶部小字与底部倍率/按钮可读：上下渐变压暗
            LinearGradient(colors: [Color.black.opacity(0.55), Color.black.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 230)
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.6)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 320)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            // Controls overlay
            controlsOverlay

            // Exposure compensation slider (shown after tapping to focus)
            exposureControlOverlay

            // Countdown overlay
            if cameraManager.isCountingDown {
                countdownOverlay
            }

            // Processing overlay
            if cameraManager.isProcessing {
                processingOverlay
            }

            // Free trial ended overlay
            if cameraManager.freeLimitReached {
                freeTrialEndedOverlay
            }

            // Photo shutter flash + toast
            if cameraManager.photoFlash {
                if cameraManager.isRecording {
                    // 录像中抓拍：预览边缘白闪，不遮时间码和录制控件
                    Rectangle()
                        .strokeBorder(Color.white.opacity(0.55), lineWidth: 10)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                } else {
                    Color.white
                        .ignoresSafeArea()
                        .opacity(0.6)
                        .allowsHitTesting(false)
                }
            }

            if let toast = cameraManager.photoToastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Capsule())
                        .padding(.bottom, toastBottomPadding)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: cameraManager.photoFlash)
        .animation(.easeInOut(duration: 0.2), value: cameraManager.photoToastMessage)
        .sheet(isPresented: $showSettings) {
            RecordingSettingsView(cameraManager: cameraManager)
        }
        .fullScreenCover(isPresented: $showGallery) {
            GalleryView()
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView()
        }
        .alert(cameraManager.exportMessage ?? L10n.exportFailed, isPresented: Binding(
            get: { cameraManager.exportMessage != nil },
            set: { if !$0 { cameraManager.exportMessage = nil } }
        )) {
            Button(L10n.ok, role: .cancel) {}
        }
    }

    // MARK: - Error Overlay

    private func errorOverlay(_ error: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40))
                .foregroundColor(.yellow)

            Text(error)
                .foregroundColor(.white)
                .font(.body)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button(action: restartCamera) {
                Text(L10n.retry)
                    .foregroundColor(.white)
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(Color.blue)
                    .cornerRadius(10)
            }
        }
        .padding()
        .background(Color.black.opacity(0.85))
        .cornerRadius(16)
    }

    // MARK: - Controls Overlay

    private var controlsOverlay: some View {
        ZStack {
            // 面板展开时点预览任意空白处收起（控件在捕手之上，不受影响）
            if showStylePanel || showMorePanel {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.18)) {
                            showStylePanel = false
                            showMorePanel = false
                        }
                    }
                    .ignoresSafeArea()
            }
            VStack(spacing: 0) {
                if cameraManager.isRecording {
                    recordingTimerPill
                } else {
                    topBar
                }
                Spacer()
                if cameraManager.isRecording, !cameraManager.isPaused,
                   let caption = cameraManager.liveCaptionText, !caption.isEmpty {
                    liveCaptionOverlay(caption)
                }
                bottomControls
            }
            .padding(.bottom, 8)
            .animation(.easeInOut(duration: 0.15), value: cameraManager.liveCaptionText)
        }
    }

    /// 录制中屏幕实时字幕：底部居中白字 + 半透明衬底（与成片烧录字幕观感一致），位于底部控件上方。
    private func liveCaptionOverlay(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 17, weight: .semibold))
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .shadow(color: .black.opacity(0.85), radius: 2.5, x: 0, y: 1)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.55))
            )
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    // MARK: - Top Bar

    private var topBar: some View {
        ZStack(alignment: .top) {
            HStack(alignment: .top, spacing: 10) {
                ControlButton(title: L10n.settings, systemImage: "gearshape.fill", circleSize: 40, action: { showSettings = true })
                    .disabled(cameraManager.isRecording)

                if cameraManager.captureMode == .dual {
                    // Layout switch (Pro)
                    ControlButton(
                        title: L10n.layout,
                        systemImage: layoutIconName,
                        showsLockBadge: !purchaseManager.isPro,
                        circleSize: 40,
                        action: {
                            // Free version is restricted to PiP. Gate on purchase status,
                            // not on the current layout — the old condition let a lapsed
                            // Pro user keep switching between split layouts for free.
                            if !purchaseManager.isPro {
                                showPaywall = true
                            } else {
                                cameraManager.switchLayout()
                            }
                        }
                    )
                    .disabled(cameraManager.isRecording)
                }

                Spacer(minLength: 0)
            }

            if cameraManager.supportsMultiCam {
                captureModeSwitch
            }

            HStack {
                Spacer(minLength: 0)
                formatPill
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    /// 顶栏右侧规格胶囊：左侧 ⚡ 点按切闪光灯，右侧规格文字点开底部控制面板。
    private var formatPill: some View {
        let flashEnabled = cameraManager.canUseFlash && !isStyleStripLocked
        return HStack(spacing: 0) {
            Button(action: { cameraManager.toggleFlash() }) {
                Image(systemName: cameraManager.flashMode.iconName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(cameraManager.flashMode.isActive ? .yellow : .white)
                    .frame(width: 34, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!flashEnabled)
            .opacity(cameraManager.canUseFlash ? 1 : 0.4)
            .accessibilityLabel(Text(L10n.flash))

            Button(action: {
                withAnimation(.easeOut(duration: 0.18)) {
                    showStylePanel = false
                    showMorePanel.toggle()
                }
            }) {
                VStack(spacing: 0) {
                    Text(formatPillTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white)
                    Text(formatPillSubtitle)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.top, 1)
                }
                .frame(minWidth: 38, minHeight: 38)
                .padding(.leading, 2)
                .padding(.trailing, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isStyleStripLocked)
        }
        .background(Color.black.opacity(0.5))
        .clipShape(Capsule())
        .accessibilityElement(children: .contain)
    }

    private var formatPillTitle: String {
        if cameraManager.shootingMode == .photo {
            if cameraManager.captureMode == .single {
                return cameraManager.singlePhotoSessionActive ? "4:3" : "16:9"
            }
            return "16:9"
        }
        switch cameraManager.settings.resolution {
        case .r4K: return "4K"
        case .r2_7K: return "2.7K"
        case .r1080P: return "1080P"
        }
    }

    private var formatPillSubtitle: String {
        if cameraManager.shootingMode == .photo {
            if cameraManager.captureMode == .single {
                return cameraManager.singlePhotoSessionActive ? "12MP" : "7MP"
            }
            return "1080P"
        }
        return "\(cameraManager.settings.frameRate.rawValue)"
    }

    private var recordingTimerPill: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Color.white)
                .frame(width: 7, height: 7)
            Text(cameraManager.formatDuration(cameraManager.recordingDuration))
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundColor(.white)
            if let remaining = cameraManager.freeTimeRemaining {
                Text("(\(remaining)s)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color(red: 1.0, green: 0.23, blue: 0.19))
        .clipShape(Capsule())
        .padding(.top, 6)
    }

    /// Top-bar segmented switch between dual-camera and single-camera capture.
    private var captureModeSwitch: some View {
        let isDisabled = !cameraManager.canSwitchCaptureMode
        return HStack(spacing: 0) {
            captureModeSegment(.dual)
            captureModeSegment(.single)
        }
        .padding(3)
        .background(Color.black.opacity(0.5))
        .clipShape(Capsule())
        .opacity(isDisabled ? 0.5 : 1)
        .disabled(isDisabled)
        .padding(.top, 2)
    }

    private func captureModeSegment(_ mode: CaptureMode) -> some View {
        let isSelected = cameraManager.captureMode == mode
        return Button(action: { cameraManager.setCaptureMode(mode) }) {
            Text(mode.displayName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(isSelected ? .black : .white)
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(isSelected ? Color.white : Color.clear)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bottom Controls

    /// 拍照按钮在倒计时 / 后处理 / 相机未就绪时不可用。
    private var isPhotoDisabled: Bool {
        cameraManager.isCountingDown || cameraManager.isProcessing || !cameraManager.isCameraConfigured
    }

    private var isSwapDisabled: Bool {
        cameraManager.isRecording
            || cameraManager.isProcessing
            || cameraManager.isCountingDown
            || cameraManager.isCapturingPhoto
    }

    /// 录制 / 倒计时 / 后处理中模式条整体锁定：同一段素材的前后帧风格必须一致。
    private var isStyleStripLocked: Bool {
        cameraManager.isRecording || cameraManager.isCountingDown || cameraManager.isProcessing
    }

    private var bottomControls: some View {
        VStack(spacing: 12) {
            // 入口行 / 面板展开时倍率条让位
            if !showStylePanel && !showMorePanel {
                if cameraManager.shouldShowSingleLensSelector {
                    singleLensSelector
                }
            }
            if showStylePanel {
                StyleFilterPanel(
                    cameraManager: cameraManager,
                    purchaseManager: purchaseManager,
                    onLockedTap: { showPaywall = true }
                )
                .padding(.horizontal, 6)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if showMorePanel {
                morePanel
                    .padding(.horizontal, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if cameraManager.isRecording {
                recordingShutterRow
            } else {
                idleShutterRow
            }
            bottomModeRow
        }
        .padding(.bottom, 14)
    }

    /// 普通态快门行：左 ✿ 风格入口（长按回原片）｜中央 录制/拍照 主键｜右 ⋯ 更多面板。
    private var idleShutterRow: some View {
        HStack(spacing: 0) {
            styleEntryButton
            Spacer(minLength: 0)
            mainShutterButton
            Spacer(minLength: 0)
            moreButton
        }
        .padding(.horizontal, 20)
    }

    private var styleEntryButton: some View {
        let currentStyle = FilterStyle(rawValue: cameraManager.filterStyleID) ?? .original
        let isActive = currentStyle != .original
        let locked = isStyleStripLocked
        return ZStack {
            Text("✿")
                .font(.system(size: 19, weight: .semibold))
                .foregroundColor(isActive ? .yellow : .white)
            if isActive {
                Circle()
                    .fill(Color.yellow)
                    .frame(width: 7, height: 7)
                    .offset(x: 14, y: -14)
            }
        }
        .frame(width: 46, height: 46)
        .background(Color.black.opacity(0.5))
        .clipShape(Circle())
        .contentShape(Circle())
        .opacity(locked ? 0.4 : 1)
        .allowsHitTesting(!locked)
        .onTapGesture {
            guard !locked else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                showMorePanel = false
                showStylePanel.toggle()
            }
        }
        .onLongPressGesture(minimumDuration: 0.35) {
            guard !locked else { return }
            if (FilterStyle(rawValue: cameraManager.filterStyleID) ?? .original) != .original {
                cameraManager.selectFilterStyle(.original)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
        .accessibilityLabel(Text(L10n.styleEntryFilter))
    }

    private var mainShutterButton: some View {
        Group {
            if cameraManager.shootingMode == .photo {
                Button(action: { cameraManager.captureDualPhoto() }) {
                    ZStack {
                        Circle()
                            .stroke(Color.white, lineWidth: 4)
                            .frame(width: 70, height: 70)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 58, height: 58)
                        if cameraManager.isCapturingPhoto {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .black))
                                .scaleEffect(0.8)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(isPhotoDisabled)
                .opacity(isPhotoDisabled ? 0.5 : 1)
                .accessibilityLabel(Text(L10n.photo))
            } else {
                Button(action: handleRecordButton) {
                    ZStack {
                        Circle()
                            .stroke(Color.white, lineWidth: 4)
                            .frame(width: 70, height: 70)
                        Circle()
                            .fill(Color(red: 1.0, green: 0.23, blue: 0.19))
                            .frame(width: 58, height: 58)
                    }
                }
                .buttonStyle(.plain)
                .disabled(cameraManager.isCountingDown || cameraManager.isProcessing)
                .opacity(cameraManager.isCountingDown || cameraManager.isProcessing ? 0.5 : 1)
                .accessibilityLabel(Text(L10n.videoMode))
            }
        }
        .frame(width: 70, height: 70)
    }

    private var moreButton: some View {
        Button(action: {
            withAnimation(.easeOut(duration: 0.18)) {
                showStylePanel = false
                showMorePanel.toggle()
            }
        }) {
            Image(systemName: "ellipsis")
                .font(.system(size: 19, weight: .bold))
                .foregroundColor(showMorePanel ? .yellow : .white)
                .frame(width: 46, height: 46)
                .background(Color.black.opacity(0.5))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isStyleStripLocked)
        .opacity(isStyleStripLocked ? 0.4 : 1)
        .accessibilityLabel(Text(L10n.styleMore))
    }

    /// 录像中快门行：暂停 ｜ 停止 ｜ 白色抓拍（原生录像同款位置）。
    private var recordingShutterRow: some View {
        HStack(spacing: 0) {
            pauseButton
            Spacer(minLength: 0)
            Button(action: { cameraManager.stopRecording() }) {
                ZStack {
                    Circle()
                        .stroke(Color.white, lineWidth: 4)
                        .frame(width: 70, height: 70)
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.red)
                        .frame(width: 28, height: 28)
                }
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
            snapshotButton
        }
        .padding(.horizontal, 34)
    }

    private var pauseButton: some View {
        let supported = cameraManager.supportsPauseResume
        return Button(action: {
            guard cameraManager.supportsPauseResume else { return }
            if !purchaseManager.isPro {
                showPaywall = true
                return
            }
            if cameraManager.isPaused {
                cameraManager.resumeRecording()
            } else {
                cameraManager.pauseRecording()
            }
        }) {
            ZStack {
                Image(systemName: cameraManager.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                if !purchaseManager.isPro {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.orange)
                        .offset(x: 15, y: -15)
                }
            }
            .frame(width: 46, height: 46)
            .background(Color.white.opacity(0.22))
            .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!supported)
        .opacity(supported ? 1 : 0.4)
    }

    private var snapshotButton: some View {
        let disabled = cameraManager.isCountingDown || cameraManager.isProcessing || !cameraManager.isCameraConfigured
        return Button(action: { cameraManager.captureDualPhoto() }) {
            ZStack {
                Circle()
                    .fill(Color.white)
                    .frame(width: 46, height: 46)
                Image(systemName: "camera.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.black.opacity(0.85))
                if cameraManager.isCapturingPhoto {
                    Circle()
                        .fill(Color.black.opacity(0.35))
                        .frame(width: 46, height: 46)
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(0.7)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .accessibilityLabel(Text(L10n.photo))
    }

    private var bottomModeRow: some View {
        HStack(spacing: 0) {
            GalleryThumbButton(action: { showGallery = true })
                .disabled(cameraManager.isRecording)
                .frame(width: 54)

            Spacer(minLength: 0)

            if !cameraManager.isRecording {
                HStack(spacing: 6) {
                    modeCarouselItem(.video, title: L10n.videoMode)
                    modeCarouselItem(.photo, title: L10n.photo)
                }
            }

            Spacer(minLength: 0)

            if !cameraManager.isRecording {
                ControlButton(
                    title: L10n.swap,
                    systemImage: "arrow.triangle.2.circlepath.camera",
                    circleSize: 46,
                    action: { cameraManager.swapCameraPositions() }
                )
                .frame(width: 54)
                .disabled(isSwapDisabled)
                .opacity(isSwapDisabled ? 0.4 : 1)
            } else {
                Color.clear.frame(width: 54, height: 1)
            }
        }
        .padding(.horizontal, 16)
    }

    private func modeCarouselItem(_ mode: ShootingMode, title: String) -> some View {
        let selected = cameraManager.shootingMode == mode
        let enabled = cameraManager.canSwitchShootingMode
        return Button(action: {
            cameraManager.setShootingMode(mode)
            withAnimation(.easeOut(duration: 0.18)) {
                showStylePanel = false
                showMorePanel = false
            }
        }) {
            Text(title)
                .font(.system(size: 15, weight: selected ? .bold : .semibold))
                .foregroundColor(selected ? .yellow : Color.white.opacity(0.85))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background {
                    if selected {
                        Capsule().fill(Color.black.opacity(0.55))
                    }
                }
                .shadow(color: .black.opacity(0.6), radius: 2)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }

    private var morePanel: some View {
        let showsBeauty = cameraManager.captureMode == .dual || cameraManager.singleCameraPosition == .front
        return VStack(spacing: 12) {
            ZStack {
                Capsule()
                    .fill(Color.white.opacity(0.25))
                    .frame(width: 44, height: 5)
                HStack {
                    Spacer()
                    Button(action: { withAnimation(.easeOut(duration: 0.18)) { showMorePanel = false } }) {
                        Text(L10n.sheetDone)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)

            HStack(spacing: 0) {
                moreItem(title: L10n.flash, icon: cameraManager.flashMode.iconName, isActive: cameraManager.flashMode.isActive, isEnabled: cameraManager.canUseFlash) {
                    cameraManager.toggleFlash()
                }
                moreItem(title: L10n.exposureControl, icon: "plusminus", isActive: cameraManager.showExposureControl || cameraManager.exposureBias != 0) {
                    withAnimation(.easeOut(duration: 0.18)) { showMorePanel = false }
                    cameraManager.showExposureControl.toggle()
                }
                moreItem(title: L10n.motionShort, icon: "figure.walk", isActive: cameraManager.settings.stabilizeVideo) {
                    cameraManager.settings.stabilizeVideo.toggle()
                    cameraManager.applySettings()
                }
            }
            HStack(spacing: 0) {
                moreItem(title: L10n.formatShort, lines: (cameraManager.settings.resolution.rawValue, "\(cameraManager.settings.frameRate.rawValue)")) {
                    cycleVideoFormat()
                }
                moreItem(title: L10n.beauty, icon: "sparkles", isActive: cameraManager.beautyEnabled, isEnabled: showsBeauty) {
                    if !purchaseManager.isPro {
                        showPaywall = true
                    } else {
                        cameraManager.beautyEnabled.toggle()
                        cameraManager.syncBeautySettings()
                    }
                }
                moreItem(title: L10n.watermarkSectionTitle, icon: "signature", isActive: cameraManager.showWatermark) {
                    if cameraManager.showWatermark {
                        cameraManager.showWatermark = false
                    } else if cameraManager.watermarkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        withAnimation(.easeOut(duration: 0.18)) { showMorePanel = false }
                        showSettings = true
                    } else {
                        cameraManager.showWatermark = true
                    }
                }
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 14)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.black.opacity(0.72)))
    }

    private func moreItem(title: String, icon: String? = nil, lines: (String, String)? = nil, isActive: Bool = false, isEnabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 22, weight: .medium))
                    }
                    if let lines {
                        VStack(spacing: 1) {
                            Text(lines.0)
                                .font(.system(size: 14, weight: .semibold))
                            Text(lines.1)
                                .font(.system(size: 10, weight: .semibold))
                                .opacity(0.9)
                        }
                    }
                }
                .foregroundColor(isActive ? .yellow : .white)
                .frame(width: 62, height: 62)
                .background(Circle().fill(Color.white.opacity(isActive ? 0.22 : 0.14)))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(Text(title))
    }

    /// 点「格式」直接循环切换常用格式组合（1080P30 → 1080P60 → 2.7K30 → 4K30），需 Pro 的档位拉起 Paywall。
    private func cycleVideoFormat() {
        // 会话重建/录制/拍照期间不允许改格式，避免设置已改但重建用旧值造成状态不一致
        guard cameraManager.isCameraConfigured,
              !cameraManager.isRecording,
              !cameraManager.isCountingDown,
              !cameraManager.isProcessing,
              !cameraManager.isCapturingPhoto else { return }
        var presets: [(VideoResolution, VideoFrameRate)] = [
            (.r1080P, .fps30),
            (.r1080P, .fps60),
            (.r2_7K, .fps30)
        ]
        if cameraManager.supports4K {
            presets.append((.r4K, .fps30))
        }
        let current = (cameraManager.settings.resolution, cameraManager.settings.frameRate)
        let next: (VideoResolution, VideoFrameRate)
        if let idx = presets.firstIndex(where: { $0.0 == current.0 && $0.1 == current.1 }) {
            next = presets[(idx + 1) % presets.count]
        } else {
            next = presets[0]
        }
        let requiresPro = next.0 == .r4K || next.0 == .r2_7K || next.1 == .fps60
        if requiresPro && !purchaseManager.isPro {
            showPaywall = true
            return
        }
        cameraManager.settings.resolution = next.0
        cameraManager.settings.frameRate = next.1
        cameraManager.applySettings()
        cameraManager.notifySettingsChanged()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private var toastBottomPadding: CGFloat {
        let base: CGFloat = cameraManager.shouldShowSingleLensSelector
            ? (cameraManager.isRecording ? 218 : 232)
            : (cameraManager.isRecording ? 182 : 194)
        if showStylePanel || showMorePanel { return base + 170 }
        return base
    }

    /// 单摄倍率选择：对齐 iPhone 原生相机风格——无容器胶囊，裸数字排布，
    /// 选中档黄字 + 灰圆底并带「×」，未选档只显数字（原生同款取舍）。
    private var singleLensSelector: some View {
        let isDisabled = !cameraManager.canSwitchSingleLens
        return HStack(spacing: 2) {
            ForEach(cameraManager.availableSingleLenses, id: \.self) { lens in
                let selected = cameraManager.singleLens == lens
                Button(action: { cameraManager.selectSingleLens(lens) }) {
                    Text(selected ? cameraManager.singleLensLabel(lens)
                                  : cameraManager.singleLensLabel(lens).replacingOccurrences(of: "×", with: ""))
                        .font(.system(size: selected ? 14 : 12, weight: selected ? .semibold : .medium, design: .rounded))
                        .foregroundColor(selected ? .yellow : .white.opacity(0.92))
                        .shadow(color: .black.opacity(0.6), radius: 2)
                        // 0.5× 这类多字符标签固定 30pt 圆会裁字，改胶囊随内容撑开
                        .padding(.horizontal, 6)
                        .frame(minWidth: 30, maxHeight: 30)
                        .background {
                            if selected {
                                Capsule().fill(Color.black.opacity(0.5))
                            }
                        }
                        // 视觉 30pt，热区扩到 44pt：避免手指点空落到预览触发对焦
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
    }

    // MARK: - Exposure Control Overlay

    private var exposureControlOverlay: some View {
        Group {
            if cameraManager.showExposureControl && cameraManager.isCameraConfigured {
                VStack(spacing: 10) {
                    Button(action: { cameraManager.toggleFocusExposureLock() }) {
                        Image(systemName: cameraManager.isFocusExposureLocked ? "lock.fill" : "lock.open")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(cameraManager.isFocusExposureLocked ? .yellow : .white)
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.12))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(L10n.lockExposure))

                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 14))
                        .foregroundColor(.white)

                    Slider(
                        value: Binding(
                            get: { Double(cameraManager.exposureBias) },
                            set: { cameraManager.setExposureBias(Float($0)) }
                        ),
                        in: -2...2,
                        step: 0.1
                    )
                    .frame(width: 130)
                    .rotationEffect(.degrees(-90))
                    .frame(width: 28, height: 130)
                    .tint(.yellow)

                    Text(String(format: "%+.1f", cameraManager.exposureBias))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(.white)
                        .frame(width: 36)
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 8)
                .background(Color.black.opacity(0.55))
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .stroke(Color.white.opacity(0.2), lineWidth: 1)
                )
                .padding(.trailing, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: cameraManager.showExposureControl)
    }

    // MARK: - Countdown Overlay

    private var countdownOverlay: some View {
        ZStack {
            Color.black.opacity(0.6)
                .edgesIgnoringSafeArea(.all)

            Text("\(cameraManager.countdownValue)")
                .font(.system(size: 120, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.5), radius: 10)
        }
    }

    // MARK: - Processing Overlay

    private var processingOverlay: some View {
        ZStack {
            Color.black.opacity(0.8)
                .edgesIgnoringSafeArea(.all)

            VStack(spacing: 20) {
                ProgressView(value: cameraManager.processingProgress)
                    .progressViewStyle(LinearProgressViewStyle(tint: .blue))
                    .frame(width: 200)

                Text(L10n.processingVideo)
                    .foregroundColor(.white)
                    .font(.headline)

                Text("\(Int(cameraManager.processingProgress * 100))%")
                    .foregroundColor(.gray)
                    .font(.subheadline)
            }
        }
    }

    // MARK: - Actions

    private func requestPermissions(bypassSplashHold: Bool = false) {
        // Hold the first-launch system prompt until the splash (and the queued
        // first-launch guide, if any) has fully faded out. Do not touch any TCC
        // API here: on a clean install, even authorizationStatus queries during
        // the splash can surface the system microphone prompt on top of the
        // splash/guide artwork. The pending request is resumed from
        // `onChange(of: splashActive)` once the stage clears.
        if splashActive && !bypassSplashHold {
            pendingPermissionRequest = true
            return
        }
        cameraManager.requestPermissions {
            DispatchQueue.main.async {
                let videoStatus = AVCaptureDevice.authorizationStatus(for: .video)
                if videoStatus == .authorized {
                    self.cameraManager.isReady = true
                    self.cameraManager.startCameraSession()
                    // StoreKit stays dormant until the paywall is shown
                    // (PurchaseManager.activateStoreKit). Touching it here
                    // would make iOS show the "允许使用无线数据？" prompt on
                    // the camera screen.
                }
            }
        }
    }

    private func restartCamera() {
        cameraManager.cleanUp()
        cameraManager.cameraError = nil
        cameraManager.isCameraConfigured = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            requestPermissions()
        }
    }

    private func handleRecordButton() {
        if cameraManager.isRecording {
            cameraManager.stopRecording()
        } else if !cameraManager.isCountingDown && !cameraManager.isProcessing {
            showStylePanel = false
            showMorePanel = false
            cameraManager.startCountdown {
                cameraManager.startRecording()
            }
        }
    }

    // MARK: - Free Trial Ended Overlay

    private var freeTrialEndedOverlay: some View {
        ZStack {
            Color.black.opacity(0.85)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 50))
                    .foregroundColor(.orange)

                Text(L10n.freeTrialEndedTitle)
                    .font(.title2).bold()
                    .foregroundColor(.white)

                Text(L10n.freeTrialEndedSubtitle)
                    .font(.subheadline)
                    .foregroundColor(.gray)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)

                Button(action: {
                    cameraManager.freeLimitReached = false
                    showPaywall = true
                }) {
                    Text(L10n.unlockProNow)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            LinearGradient(colors: [.orange, .red], startPoint: .leading, endPoint: .trailing)
                        )
                        .foregroundColor(.white)
                        .cornerRadius(14)
                }
                .padding(.horizontal, 40)

                Button(action: {
                    cameraManager.freeLimitReached = false
                }) {
                    Text(L10n.continueFree)
                        .font(.subheadline)
                        .foregroundColor(.gray)
                        .underline()
                }
            }
            .padding(.horizontal, 24)
        }
    }
}

// MARK: - Control Icon Button

/// 相机覆盖层通用按钮：浅色微亮圆底 + 纯图标（原生相机同款，不带文字标签省黑框高度）。
/// circleSize 默认 44（顶栏设置/分屏、底栏闪光灯/拍照）；底栏最外侧的切换键用
/// 58pt 圆 + 白色 2.5pt 描边，与左侧 58pt 相册缩略图的外圈形成左右镜像。
private struct ControlButton: View {
    let title: String
    let systemImage: String
    var isActive: Bool = false
    var showsLockBadge: Bool = false
    var showsProgress: Bool = false
    var circleSize: CGFloat = 44
    var showsRing: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                ZStack {
                    Image(systemName: systemImage)
                        .font(circleSize > 44 ? .title : .title2)
                        .foregroundColor(isActive ? .yellow : .white)
                        .frame(width: circleSize, height: circleSize)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Circle())
                    if showsRing {
                        Circle()
                            .stroke(Color.white, lineWidth: 2.5)
                            .frame(width: circleSize, height: circleSize)
                    }
                    if showsProgress {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(0.7)
                    }
                    if showsLockBadge {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.orange)
                            .offset(x: circleSize * 0.34, y: -circleSize * 0.34)
                    }
                }
            }
            .accessibilityLabel(Text(title))
        }
    }
}

// MARK: - Gallery Thumbnail Button

/// 左下角「相册」入口（借鉴系统相机）：显示最近一张照片或视频的缩略图，
/// 一点直达相册，拇指自然落点区。空相册时显示黑底图标占位。
/// 订阅 PhotoStorageManager / VideoStorageManager，拍照、录像完成或删除后自动刷新。
private struct GalleryThumbButton: View {
    @ObservedObject private var photoManager = PhotoStorageManager.shared
    @ObservedObject private var videoManager = VideoStorageManager.shared
    @State private var thumbnail: UIImage?
    @State private var badgeText: String?
    @State private var badgeWorkItem: DispatchWorkItem?
    @State private var lastPhotoCount: Int?
    let action: () -> Void

    private let side: CGFloat = 50

    /// 最新照片 / 视频的身份标识：新增、删除（首项变化）都会触发刷新。
    private var sourceKey: String {
        let p = photoManager.photos.first
        let v = videoManager.videos.first
        return "\(p?.id ?? "")|\(v?.id ?? "")"
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: side, height: side)
                        .clipShape(Circle())
                } else {
                    Image(systemName: "photo.on.rectangle")
                        .font(.title3)
                        .foregroundColor(.white)
                        .frame(width: side, height: side)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Circle())
                }
                Circle()
                    .stroke(Color.white, lineWidth: 2.25)
                    .frame(width: side, height: side)
            }
            .overlay(alignment: .topTrailing) {
                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundColor(.black)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(Color.yellow)
                        .clipShape(Capsule())
                        .offset(x: 5, y: -5)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: badgeText)
        }
        .accessibilityLabel(L10n.gallery)
        .onAppear {
            refresh()
            lastPhotoCount = photoManager.photos.count
        }
        .onChange(of: sourceKey) { _ in refresh() }
        .onChange(of: photoManager.photos.count) { newCount in
            handlePhotoCountChange(newCount)
        }
    }

    /// 抓拍 / 拍照新增照片时在相册缩略图右上角弹 +N 徽标（0.9s 自动淡出）。
    private func handlePhotoCountChange(_ newCount: Int) {
        defer { lastPhotoCount = newCount }
        guard let last = lastPhotoCount, newCount > last else { return }
        badgeText = "+\(min(9, newCount - last))"
        badgeWorkItem?.cancel()
        let work = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.25)) { badgeText = nil }
        }
        badgeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    /// 取最新照片与最新视频中 createdAt 较新的一个作为缩略图。
    private func refresh() {
        let photo = photoManager.photos.first
        let video = videoManager.videos.first
        let picked: UIImage?
        switch (photo, video) {
        case (nil, nil):
            picked = nil
        case (let p?, nil):
            picked = photoManager.getImage(for: p)
        case (nil, let v?):
            picked = videoManager.getThumbnail(for: v)
        case (let p?, let v?):
            picked = p.createdAt >= v.createdAt ? photoManager.getImage(for: p) : videoManager.getThumbnail(for: v)
        }
        thumbnail = picked.map { Self.squareThumbnail(from: $0, pixels: 180) }
    }

    /// 照片原图是全尺寸竖图（1080×1920+），居中裁成正方形并缩到 180px 再交给小圆视图，
    /// 避免整张原图常驻视图树；视频缩略图同样走过这一裁剪，保证两种来源显示一致。
    private static func squareThumbnail(from image: UIImage, pixels: CGFloat) -> UIImage {
        // 先按 EXIF 方向把图绘制成竖直向上（原始 ISP JPEG 带 Orientation=6），再做居中方形裁切
        let normalized: UIImage
        if image.imageOrientation != .up {
            let fmt = UIGraphicsImageRendererFormat.default()
            fmt.scale = 1
            fmt.opaque = true
            normalized = UIGraphicsImageRenderer(size: image.size, format: fmt).image { _ in
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        } else {
            normalized = image
        }
        guard let cg = normalized.cgImage else { return normalized }
        let cropSide = min(cg.width, cg.height)
        guard cropSide > 0 else { return normalized }
        let cropRect = CGRect(
            x: (cg.width - cropSide) / 2,
            y: (cg.height - cropSide) / 2,
            width: cropSide,
            height: cropSide
        )
        guard let cropped = cg.cropping(to: cropRect) else { return normalized }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let target = CGSize(width: pixels, height: pixels)
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            UIImage(cgImage: cropped).draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

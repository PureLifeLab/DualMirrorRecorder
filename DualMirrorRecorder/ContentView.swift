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
                Color.white
                    .ignoresSafeArea()
                    .opacity(0.6)
                    .allowsHitTesting(false)
            }

            if let toast = cameraManager.photoToastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.caption)
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Capsule())
                        .padding(.bottom, 150)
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
        VStack(spacing: 0) {
            topBar
            Spacer()
            bottomControls
        }
        .padding(.vertical, 8)
    }

    // MARK: - Top Bar

    private var topBar: some View {
        // Only the two shot-setup controls stay on the left: the PiP preview docks
        // at the top-right corner by default, so right-aligned buttons would cover
        // it. The album entry lives in the bottom-left thumbnail and flash moved
        // down into the bottom control cluster (mirrored against the photo button),
        // leaving settings / layout alone up here.
        ZStack(alignment: .top) {
            HStack(alignment: .top, spacing: 12) {
                ControlButton(title: L10n.settings, systemImage: "gearshape.fill", action: { showSettings = true })
                    .disabled(cameraManager.isRecording)

                if cameraManager.captureMode == .dual {
                    // Layout switch (Pro)
                    ControlButton(
                        title: L10n.layout,
                        systemImage: layoutIconName,
                        showsLockBadge: !purchaseManager.isPro,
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
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 8)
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
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.25), lineWidth: 1)
        )
        .opacity(isDisabled ? 0.5 : 1)
        .disabled(isDisabled)
        .padding(.top, 4)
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

    private var bottomControls: some View {
        VStack(spacing: 16) {
            // Recording duration - centered above record button
            if cameraManager.isRecording || cameraManager.recordingDuration > 0 {
                HStack(spacing: 6) {
                    if cameraManager.isRecording {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8, height: 8)
                    }
                    Text(cameraManager.formatDuration(cameraManager.recordingDuration))
                        .font(.system(.title3, design: .monospaced))
                        .fontWeight(.semibold)
                        .foregroundColor(cameraManager.isRecording ? .red : .white)

                    // Free version countdown
                    if let remaining = cameraManager.freeTimeRemaining {
                        Text("(\(remaining)\(L10n.secondsRemaining))")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.orange)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.5))
                .cornerRadius(20)
            }

            if cameraManager.shouldShowSingleLensSelector {
                singleLensSelector
            }

            // Bottom row — five slots mirrored around the record button:
            //   album thumb (58) · flash (44) · REC (76, dead-center) · photo (44) · swap (58)
            // Slots are laid out in a single HStack with four equal Spacers, so
            // the two outer slots sit the same distance from the screen edges,
            // the two inner ones the same distance from REC, and REC stays
            // dead-center on any width. Album / flash / swap live in the thumb
            // zone; album and swap grey out while recording, flash and photo
            // stay live (photo also works mid-recording).
            HStack(alignment: .bottom, spacing: 0) {
                GalleryThumbButton(action: { showGallery = true })
                    .frame(width: 58)
                    .disabled(cameraManager.isRecording)

                Spacer(minLength: 0)

                ControlButton(
                    title: L10n.flash,
                    systemImage: cameraManager.flashMode.iconName,
                    isActive: cameraManager.flashMode.isActive,
                    action: { cameraManager.toggleFlash() }
                )
                .frame(width: 44)
                .disabled(!cameraManager.canUseFlash)
                .opacity(cameraManager.canUseFlash ? 1 : 0.4)

                Spacer(minLength: 0)

                // Main recording area
                VStack(spacing: 8) {
                    if cameraManager.isRecording {
                        // Pause / Resume button (Pro only)
                        Button(action: {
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
                            HStack(spacing: 4) {
                                Image(systemName: cameraManager.isPaused ? "play.fill" : "pause.fill")
                                    .font(.title3)
                                    .foregroundColor(.white)
                                if !purchaseManager.isPro {
                                    Image(systemName: "lock.fill")
                                        .font(.caption2)
                                        .foregroundColor(.orange)
                                }
                            }
                            .frame(width: 50, height: 36)
                            .background(Color.white.opacity(0.2))
                            .clipShape(Capsule())
                        }
                        .disabled(!cameraManager.supportsPauseResume)
                        .opacity(cameraManager.supportsPauseResume ? 1 : 0.4)
                        .help(cameraManager.supportsPauseResume ? "" : L10n.pauseRequiresIOS18)
                    }

                    // Record / Stop button
                    Button(action: handleRecordButton) {
                        ZStack {
                            Circle()
                                .stroke(Color.white, lineWidth: 4)
                                .frame(width: 76, height: 76)

                            if cameraManager.isRecording {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.red)
                                    .frame(width: 30, height: 30)
                            } else {
                                Circle()
                                    .fill(Color.red)
                                    .frame(width: 64, height: 64)
                            }
                        }
                    }
                    .disabled(cameraManager.isCountingDown || cameraManager.isProcessing)
                    .opacity(cameraManager.isCountingDown || cameraManager.isProcessing ? 0.5 : 1)
                }
                .frame(width: 76)

                Spacer(minLength: 0)

                // Dual photo button — available while recording too.
                ControlButton(
                    title: L10n.photo,
                    systemImage: "camera.fill",
                    showsProgress: cameraManager.isCapturingPhoto,
                    action: { cameraManager.captureDualPhoto() }
                )
                .disabled(isPhotoDisabled)
                .opacity(isPhotoDisabled ? 0.5 : 1)
                .frame(width: 44)

                Spacer(minLength: 0)

                ControlButton(
                    title: L10n.swap,
                    systemImage: "arrow.triangle.2.circlepath.camera",
                    circleSize: 58,
                    showsRing: true,
                    action: { cameraManager.swapCameraPositions() }
                )
                .frame(width: 58)
                .disabled(isSwapDisabled)
                .opacity(isSwapDisabled ? 0.5 : 1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
    }

    private var singleLensSelector: some View {
        let isDisabled = !cameraManager.canSwitchSingleLens
        return HStack(spacing: 6) {
            ForEach(cameraManager.availableSingleLenses, id: \.self) { lens in
                let selected = cameraManager.singleLens == lens
                Button(action: { cameraManager.selectSingleLens(lens) }) {
                    Text(cameraManager.singleLensLabel(lens))
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(selected ? .black : .white)
                        .frame(width: 38, height: 38)
                        .background(selected ? Color.yellow : Color.black.opacity(0.55))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.35))
        .clipShape(Capsule())
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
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

/// 相机覆盖层通用按钮：黑底圆形图标 + 下方文字标签，顶栏与底栏共用统一样式。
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
            VStack(spacing: 4) {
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
                Text(title)
                    .font(.caption2)
                    .foregroundColor(.white)
                    .fixedSize()
            }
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
    let action: () -> Void

    private let side: CGFloat = 58
    private let cornerRadius: CGFloat = 14

    /// 最新照片 / 视频的身份标识：新增、删除（首项变化）都会触发刷新。
    private var sourceKey: String {
        let p = photoManager.photos.first
        let v = videoManager.videos.first
        return "\(p?.id ?? "")|\(v?.id ?? "")"
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .frame(width: side, height: side)
                            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    } else {
                        Image(systemName: "photo.on.rectangle")
                            .font(.title3)
                            .foregroundColor(.white)
                            .frame(width: side, height: side)
                            .background(Color.black.opacity(0.5))
                            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    }
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.white, lineWidth: 2.5)
                        .frame(width: side, height: side)
                }
                Text(L10n.gallery)
                    .font(.caption2)
                    .foregroundColor(.white)
                    .fixedSize()
            }
        }
        .accessibilityLabel(L10n.gallery)
        .onAppear { refresh() }
        .onChange(of: sourceKey) { _ in refresh() }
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

    /// 照片原图是全尺寸竖图（1080×1920+），居中裁成正方形并缩到 180px 再交给 58pt 的视图，
    /// 避免整张原图常驻视图树；视频缩略图同样走过这一裁剪，保证两种来源显示一致。
    private static func squareThumbnail(from image: UIImage, pixels: CGFloat) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let cropSide = min(cg.width, cg.height)
        guard cropSide > 0 else { return image }
        let cropRect = CGRect(
            x: (cg.width - cropSide) / 2,
            y: (cg.height - cropSide) / 2,
            width: cropSide,
            height: cropSide
        )
        guard let cropped = cg.cropping(to: cropRect) else { return image }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let target = CGSize(width: pixels, height: pixels)
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            UIImage(cgImage: cropped).draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

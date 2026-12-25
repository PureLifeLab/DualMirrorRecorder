import SwiftUI
import AVFoundation
import os.log

struct ContentView: View {
    @StateObject private var cameraManager = CameraManager()
    @ObservedObject private var purchaseManager = PurchaseManager.shared
    @State private var showSettings = false
    @State private var showGallery = false
    @State private var showPaywall = false
    @State private var mainCameraPosition: CameraPosition = .back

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
            let elapsed = Date().timeIntervalSince(cvInitTime)
            os_log("[Startup] ContentView.onAppear after %{public}.3fs", log: startupLog, type: .info, elapsed)
            requestPermissions()
        }
        .onDisappear {
            cameraManager.cleanUp()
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
        .preferredColorScheme(.dark)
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

            // Error overlay
            if let error = cameraManager.cameraError {
                errorOverlay(error)
            }

            // Controls overlay
            controlsOverlay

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
        }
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
        HStack {
            // Settings button
            Button(action: { showSettings = true }) {
                Image(systemName: "gearshape.fill")
                    .font(.title3)
                    .foregroundColor(.white)
                    .padding(12)
                    .background(Color.black.opacity(0.5))
                    .clipShape(Circle())
            }
            .disabled(cameraManager.isRecording)

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    // MARK: - Bottom Controls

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

            HStack(spacing: 30) {
                // Gallery button
                Button(action: { showGallery = true }) {
                    VStack(spacing: 4) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.title2)
                            .foregroundColor(.white)
                            .frame(width: 50, height: 50)
                            .background(Color.black.opacity(0.5))
                            .clipShape(Circle())
                        Text(L10n.gallery)
                            .font(.caption2)
                            .foregroundColor(.white)
                    }
                }
                .disabled(cameraManager.isRecording)

                // Flash button
                Button(action: { cameraManager.toggleFlash() }) {
                    VStack(spacing: 4) {
                        Image(systemName: cameraManager.flashEnabled ? "bolt.fill" : "bolt.slash.fill")
                            .font(.title2)
                            .foregroundColor(cameraManager.flashEnabled ? .yellow : .white)
                            .frame(width: 50, height: 50)
                            .background(Color.black.opacity(0.5))
                            .clipShape(Circle())
                        Text(L10n.flash)
                            .font(.caption2)
                            .foregroundColor(.white)
                    }
                }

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

                // Layout switch button (分屏) - next to Swap
                Button(action: {
                    // Free version is restricted to PiP. Gate on purchase status,
                    // not on the current layout — the old condition let a lapsed
                    // Pro user keep switching between split layouts for free.
                    if !purchaseManager.isPro {
                        showPaywall = true
                    } else {
                        cameraManager.switchLayout()
                    }
                }) {
                    VStack(spacing: 4) {
                        ZStack {
                            Image(systemName: layoutIconName)
                                .font(.title2)
                                .foregroundColor(.white)
                                .frame(width: 50, height: 50)
                                .background(Color.black.opacity(0.5))
                                .clipShape(Circle())
                            if !purchaseManager.isPro {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(.orange)
                                    .offset(x: 16, y: -16)
                            }
                        }
                        Text(L10n.layout)
                            .font(.caption2)
                            .foregroundColor(.white)
                    }
                }
                .disabled(cameraManager.isRecording)

                // Swap cameras button
                Button(action: { cameraManager.swapCameraPositions() }) {
                    VStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath.camera")
                            .font(.title2)
                            .foregroundColor(.white)
                            .frame(width: 50, height: 50)
                            .background(Color.black.opacity(0.5))
                            .clipShape(Circle())
                        Text(L10n.swap)
                            .font(.caption2)
                            .foregroundColor(.white)
                    }
                }
                .disabled(cameraManager.isRecording)
            }
        }
        .padding(.bottom, 20)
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

    private func requestPermissions() {
        cameraManager.requestPermissions {
            DispatchQueue.main.async {
                let videoStatus = AVCaptureDevice.authorizationStatus(for: .video)
                if videoStatus == .authorized {
                    self.cameraManager.isReady = true
                    self.cameraManager.startCameraSession()
                    // StoreKit setup is idempotent and already runs at app launch
                    // (PurchaseManager.init -> setup), so no extra call here.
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

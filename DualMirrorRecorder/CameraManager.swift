import Foundation
@preconcurrency import AVFoundation
import UIKit
import Photos
import CoreImage
import VideoToolbox
import os.log

enum CameraPosition {
    case front
    case back
}

enum RecordingLayout {
    case pictureInPicture
    case splitScreen         // Left-right
    case splitScreenVertical // Top-bottom
}

enum VideoResolution: String, CaseIterable {
    case r4K = "4K"
    case r2_7K = "2.7K"
    case r1080P = "1080P"

    var preset: AVCaptureSession.Preset {
        switch self {
        case .r4K: return .hd4K3840x2160
        case .r2_7K: return .hd1920x1080  // fallback, actual config via activeFormat
        case .r1080P: return .hd1920x1080
        }
    }

    var dimensions: CMVideoDimensions {
        switch self {
        case .r4K: return CMVideoDimensions(width: 3840, height: 2160)
        case .r2_7K: return CMVideoDimensions(width: 2720, height: 1530)
        case .r1080P: return CMVideoDimensions(width: 1920, height: 1080)
        }
    }
}

enum VideoFrameRate: Int, CaseIterable {
    case fps24 = 24
    case fps30 = 30
    case fps60 = 60
}

enum VideoCodec: String, CaseIterable {
    case h264 = "H.264"
    case h265 = "H.265"

    var avCodecType: AVVideoCodecType {
        switch self {
        case .h264: return .h264
        case .h265: return .hevc
        }
    }
}

enum VideoBitrate: String, CaseIterable {
    case high = "High"
    case medium = "Medium"
    case low = "Low"

    var bitrate: Int {
        switch self {
        case .high: return 20_000_000
        case .medium: return 10_000_000
        case .low: return 5_000_000
        }
    }
}

extension Notification.Name {
    static let cameraManagerSettingsChanged = Notification.Name("cameraManagerSettingsChanged")
}

@MainActor
class CameraManager: NSObject, ObservableObject {
    private let cmInitTime = Date()
    
    @Published var isRecording = false
    @Published var isPaused = false
    @Published var recordingDuration = 0
    @Published var freeTimeRemaining: Int? = nil  // Shows countdown for free users
    @Published var freeLimitReached: Bool = false   // Triggers paywall after free trial ends
    @Published var flashEnabled = false
    @Published var cameraError: String?
    @Published var isCameraConfigured = false
    @Published var isReady = false
    @Published var currentLayout: RecordingLayout = .pictureInPicture
    @Published var countdownValue: Int = 0
    @Published var isCountingDown = false
    @Published var showWatermark = false
    @Published var watermarkText = ""
    @Published var showTimeWatermark = false
    @Published var watermarkPosition: WatermarkPosition = .bottomRight
    @Published var isProcessing = false
    @Published var processingProgress: Double = 0
    /// Serial chain for post-recording exports. At most one AVAssetExportSession
    /// runs at a time to avoid OOM on low-end devices and progress-bar races.
    private var exportChain: Task<Void, Never>? = nil
    private var exportProgressBase: Double = 0
    private var exportProgressWeight: Double = 1

    /// Map a single job's local progress (0...1) into its slice of the global bar.
    private func reportExportProgress(local: Double) {
        processingProgress = min(1.0, exportProgressBase + local * exportProgressWeight)
    }
    @Published var currentAspectRatio: AspectRatioTemplate = .original
    @Published var beautyEnabled = false
    @Published var beautyIntensity: Float = 0.5
    @Published var naturalFilterEnabled = false

    @Published var settings: RecordingSettings = RecordingSettings()
    var supports4K: Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            return false
        }
        return device.formats.contains { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return dims.width >= 3840
        }
    }

    var supportsMultiCam: Bool {
        return AVCaptureMultiCamSession.isMultiCamSupported
    }

    /// AVCaptureMovieFileOutput only supports real pause/resume on iOS 18+.
    /// On iOS 16/17 the underlying output keeps writing while "paused", so the
    /// UI must not offer a control that silently records unwanted footage.
    var supportsPauseResume: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    private var multiCamSession: AVCaptureMultiCamSession?
    private var frontCamera: AVCaptureDevice?
    private var backCamera: AVCaptureDevice?
    private var frontInput: AVCaptureDeviceInput?
    private var backInput: AVCaptureDeviceInput?
    private var frontMovieOutput: AVCaptureMovieFileOutput?
    private var backMovieOutput: AVCaptureMovieFileOutput?
    private var frontPreviewLayer: AVCaptureVideoPreviewLayer?
    private var backPreviewLayer: AVCaptureVideoPreviewLayer?
    private var recordingTimer: Timer?
    private var countdownTimer: Timer?
    private var audioInput: AVCaptureDeviceInput?
    private let sessionQueue = DispatchQueue(label: "com.miduo.DualMirrorRecorder.sessionQueue")
    private let videoProcessingQueue = DispatchQueue(label: "com.miduo.DualMirrorRecorder.videoProcessing", qos: .userInteractive)

    // Track physical cameras for torch/settings
    private var physicalBackCamera: AVCaptureDevice?
    // Track preview views for swap
    private weak var mainPreviewViewRef: UIView?
    private weak var pipPreviewViewRef: UIView?
    private var isCamerasSwapped = false
    private var recordingLayout: RecordingLayout = .pictureInPicture  // Layout active during recording
    private var recordingSwapped: Bool = false  // Whether cameras were swapped during recording

    private var frontVideoURL: URL?
    private var backVideoURL: URL?
    private var completedRecordingURLs: [URL] = []  // Tracks completed recordings
    private var pendingRecordingCount = 0  // How many recordings are still in progress
    private var startTime: Date?
    private var pauseStartDate: Date?
    private var pausedAccumulated: TimeInterval = 0
    private var wasRecordingBeforeBackground = false  // Track recording state before background

    // Watermark settings captured at recording start
    private var recordingWatermarkText: String = ""
    private var recordingShowTimeWatermark: Bool = false
    private var recordingWatermarkPosition: WatermarkPosition = .bottomRight
    private var recordingShowWatermark: Bool = false
    private var recordingStartTime: Date?

    // Beauty filter - real-time pipeline on physical front camera
    // nonisolated: sampleBuffer delegate runs off MainActor; BeautyFilterManager
    // is a plain class (not @MainActor), so its reference is safe to share.
    nonisolated let beautyFilterManager = BeautyFilterManager()
    private var beautyVideoDataOutput: AVCaptureVideoDataOutput?
    private var beautyOverlayLayer: CALayer?
    private var physicalFrontPreviewLayer: AVCaptureVideoPreviewLayer? // Always tracks physical front camera's layer
    private var pipCameraPreviewLayer: AVCaptureVideoPreviewLayer? // Hardware preview for front camera (smooth when beauty off)

    struct RecordingSettings {
        var resolution: VideoResolution = .r1080P
        var frameRate: VideoFrameRate = .fps30
        var codec: VideoCodec = .h264
        var bitrate: VideoBitrate = .high
        var stabilizeVideo = true
        var lockExposure = false
        var lockFocus = false
        var lockWhiteBalance = false
        var enableMicrophone = true
        var enableDualAspectRatio = false
        // Video output options
        var saveFrontVideo = true
        var saveBackVideo = true
        var saveCompositeVideo = true
    }

    // MARK: - Camera Configuration

    override init() {
        super.init()
        let elapsed = Date().timeIntervalSince(cmInitTime)
        os_log("[Startup] CameraManager.init done after %{public}.3fs", log: startupLog, type: .info, elapsed)
    }

    /// Configure camera to use SDR mode, disabling HDR for correct preview rendering
    /// iPhone 12+ front camera defaults to Smart HDR, which causes dark preview on SDR displays
    nonisolated private func configureCameraForSDR(_ device: AVCaptureDevice) throws {
        // Find a 1080p SDR format (not HDR) for stable preview
        var bestFormat: AVCaptureDevice.Format?

        for format in device.formats {
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let ranges = format.videoSupportedFrameRateRanges

            // Prefer 1080p SDR format for stable preview
            if dims.width == 1920 && dims.height == 1080 {
                if let range = ranges.first, range.maxFrameRate >= 30 {
                    bestFormat = format
                    break  // 1080p is ideal, stop searching
                }
            }

            // Fallback: use any format at 1080p or higher
            if bestFormat == nil && dims.width >= 1280 {
                if let range = ranges.first, range.maxFrameRate >= 30 {
                    bestFormat = format
                }
            }
        }

        // Configure the device
        try device.lockForConfiguration()

        if let format = bestFormat {
            device.activeFormat = format
            // Set frame rate
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
        }

        // Ensure continuous auto exposure for proper brightness
        if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
        }

        device.unlockForConfiguration()
    }

    func requestPermissions(completion: @escaping () -> Void) {
        let reqStart = Date()
        os_log("[Startup] requestPermissions start", log: startupLog, type: .info)
        
        // Lifecycle observers for screen-lock handling during recording
        registerLifecycleObservers()

        // Check if app is in foreground before requesting permissions
        guard UIApplication.shared.applicationState == .active else {
            // App is in background, store request and wait for app to become active
            os_log("[Startup] App not in foreground, queuing permission request", log: startupLog, type: .info)
            pendingPermissionRequest = { [weak self] in
                self?.requestPermissions(completion: completion)
            }
            return
        }

        // Use DispatchGroup (same as original) - fire video+audio requests in parallel
        // PHPhotoLibrary is intentionally excluded to avoid 3-5s initialization delay
        let group = DispatchGroup()

        group.enter()
        os_log("[Startup] requestAccess(video) start", log: startupLog, type: .info)
        AVCaptureDevice.requestAccess(for: .video) { granted in
            os_log("[Startup] requestAccess(video) callback granted=%{public}d", log: startupLog, type: .info, granted)
            group.leave()
        }

        group.enter()
        os_log("[Startup] requestAccess(audio) start", log: startupLog, type: .info)
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            os_log("[Startup] requestAccess(audio) callback granted=%{public}d", log: startupLog, type: .info, granted)
            group.leave()
        }

        group.notify(queue: .main) {
            let elapsed = Date().timeIntervalSince(reqStart)
            os_log("[Startup] requestPermissions notify after %{public}.3fs", log: startupLog, type: .info, elapsed)
            let videoStatus = AVCaptureDevice.authorizationStatus(for: .video)
            if videoStatus == .denied || videoStatus == .restricted {
                self.cameraError = NSLocalizedString("Camera permission denied. Please enable in Settings > Privacy > Camera.", comment: "")
            }
            // Call completion immediately - camera setup will be deferred
            completion()
        }
    }

    private var lifecycleObserversRegistered = false
    private var pendingPermissionRequest: (() -> Void)?
    
    private func registerLifecycleObservers() {
        guard !lifecycleObserversRegistered else { return }
        lifecycleObserversRegistered = true
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    /// Store preview view refs - no camera start yet.
    func preparePreviewViews(main: UIView, pip: UIView) {
        mainPreviewViewRef = main
        pipPreviewViewRef = pip
    }

    /// Start camera session after permissions confirmed.
    func startCameraSession() {
        guard let main = mainPreviewViewRef, let pip = pipPreviewViewRef else { return }
        guard !isCameraConfigured else { return }
        if AVCaptureDevice.authorizationStatus(for: .video) != .authorized { return }
        setupCameras(mainPreviewView: main, pipPreviewView: pip, mainPosition: .back, pipPosition: .front)
    }

    /// Request photo library permission (call before saving video)
    func requestPhotoLibraryPermissionIfNeeded(completion: @escaping (Bool) -> Void) {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .authorized || status == .limited {
            completion(true)
        } else {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { newStatus in
                DispatchQueue.main.async {
                    completion(newStatus == .authorized || newStatus == .limited)
                }
            }
        }
    }

    func setupCameras(
        mainPreviewView: UIView,
        pipPreviewView: UIView,
        mainPosition: CameraPosition,
        pipPosition: CameraPosition
    ) {
        let setupStart = Date()
        os_log("[Startup] setupCameras start", log: startupLog, type: .info)
        let currentSettings = self.settings
        sessionQueue.async { [weak self] in
            guard let self = self else { return }

            guard AVCaptureMultiCamSession.isMultiCamSupported else {
                DispatchQueue.main.async {
                    self.cameraError = NSLocalizedString("Dual camera not supported on this device. Requires iPhone XS or later.", comment: "")
                }
                return
            }

            let session = AVCaptureMultiCamSession()
            session.beginConfiguration()

            do {
                // Configure cameras
                let frontDevicePosition: AVCaptureDevice.Position = mainPosition == .front ? .front : .back
                let backDevicePosition: AVCaptureDevice.Position = pipPosition == .front ? .front : .back

                guard let frontCam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: frontDevicePosition) else {
                    throw CameraError.deviceNotFound
                }
                guard let backCam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: backDevicePosition) else {
                    throw CameraError.deviceNotFound
                }
                guard let mic = AVCaptureDevice.default(.builtInMicrophone, for: .audio, position: .unspecified) else {
                    throw CameraError.microphoneNotFound
                }

                // Configure cameras with SDR mode (disable HDR) for correct preview rendering
                // iPhone 12+ front camera defaults to Smart HDR, which causes dark preview on SDR displays
                try configureCameraForSDR(frontCam)
                try configureCameraForSDR(backCam)

                let frontDeviceInput = try AVCaptureDeviceInput(device: frontCam)
                let backDeviceInput = try AVCaptureDeviceInput(device: backCam)
                let audioDeviceInput = try AVCaptureDeviceInput(device: mic)

                if session.canAddInput(frontDeviceInput) {
                    session.addInputWithNoConnections(frontDeviceInput)
                }
                if session.canAddInput(backDeviceInput) {
                    session.addInputWithNoConnections(backDeviceInput)
                }
                if session.canAddInput(audioDeviceInput) {
                    session.addInputWithNoConnections(audioDeviceInput)
                }

                // Front output - MovieFileOutput for recording
                let frontOutput = AVCaptureMovieFileOutput()
                frontOutput.maxRecordedDuration = CMTime(seconds: 3600, preferredTimescale: 600)
                if session.canAddOutput(frontOutput) {
                    session.addOutputWithNoConnections(frontOutput)
                }

                let frontVideoPorts = frontDeviceInput.ports(for: .video, sourceDeviceType: frontCam.deviceType, sourceDevicePosition: frontCam.position)
                if !frontVideoPorts.isEmpty {
                    let conn = AVCaptureConnection(inputPorts: frontVideoPorts, output: frontOutput)
                    if session.canAddConnection(conn) {
                        session.addConnection(conn)
                        if conn.isVideoOrientationSupported { conn.videoOrientation = .portrait }
                        if conn.isVideoStabilizationSupported {
                            conn.preferredVideoStabilizationMode = currentSettings.stabilizeVideo ? .auto : .off
                        }
                    }
                }

                let frontAudioPorts = audioDeviceInput.ports(for: .audio, sourceDeviceType: mic.deviceType, sourceDevicePosition: .unspecified)
                if !frontAudioPorts.isEmpty {
                    let conn = AVCaptureConnection(inputPorts: frontAudioPorts, output: frontOutput)
                    if session.canAddConnection(conn) { session.addConnection(conn) }
                }

                // Back output
                let backOutput = AVCaptureMovieFileOutput()
                backOutput.maxRecordedDuration = CMTime(seconds: 3600, preferredTimescale: 600)
                if session.canAddOutput(backOutput) {
                    session.addOutputWithNoConnections(backOutput)
                }

                let backVideoPorts = backDeviceInput.ports(for: .video, sourceDeviceType: backCam.deviceType, sourceDevicePosition: backCam.position)
                if !backVideoPorts.isEmpty {
                    let conn = AVCaptureConnection(inputPorts: backVideoPorts, output: backOutput)
                    if session.canAddConnection(conn) {
                        session.addConnection(conn)
                        if conn.isVideoOrientationSupported { conn.videoOrientation = .portrait }
                        if conn.isVideoStabilizationSupported {
                            conn.preferredVideoStabilizationMode = currentSettings.stabilizeVideo ? .auto : .off
                        }
                    }
                }

                let backAudioPorts = audioDeviceInput.ports(for: .audio, sourceDeviceType: mic.deviceType, sourceDevicePosition: .unspecified)
                if !backAudioPorts.isEmpty {
                    let conn = AVCaptureConnection(inputPorts: backAudioPorts, output: backOutput)
                    if session.canAddConnection(conn) { session.addConnection(conn) }
                }

                // Beauty VideoDataOutput - Must use BGRA for CIFilter compatibility
                // CRITICAL: Connect to backVideoPorts = front-facing/selfie camera
                // (In this app, backCam = pipPosition = .front = selfie camera)
                let beautyDataOutput = AVCaptureVideoDataOutput()
                beautyDataOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
                beautyDataOutput.alwaysDiscardsLateVideoFrames = true
                var beautyOutputAdded = false
                if session.canAddOutput(beautyDataOutput) {
                    session.addOutputWithNoConnections(beautyDataOutput)
                    let dataConn = AVCaptureConnection(inputPorts: backVideoPorts, output: beautyDataOutput)
                    if session.canAddConnection(dataConn) {
                        session.addConnection(dataConn)
                        if dataConn.isVideoOrientationSupported { dataConn.videoOrientation = .portrait }
                        if dataConn.isVideoMirroringSupported { dataConn.isVideoMirrored = true }
                        beautyOutputAdded = true
                    }
                }

                // Preview layer - for rear camera (main view, no beauty needed)
                let mainLayer = AVCaptureVideoPreviewLayer()
                mainLayer.setSessionWithNoConnection(session)
                mainLayer.videoGravity = .resizeAspectFill

                // Connect rear camera (frontCam = mainPosition = .back) to main preview layer
                if let frontPort = frontVideoPorts.first {
                    let previewConn = AVCaptureConnection(inputPort: frontPort, videoPreviewLayer: mainLayer)
                    if session.canAddConnection(previewConn) {
                        session.addConnection(previewConn)
                        if previewConn.isVideoOrientationSupported {
                            previewConn.videoOrientation = .portrait
                        }
                    }
                }

                // PiP hardware preview layer - provides smooth preview when beauty is off
                let pipPreviewLayer = AVCaptureVideoPreviewLayer()
                pipPreviewLayer.setSessionWithNoConnection(session)
                pipPreviewLayer.videoGravity = .resizeAspectFill
                if let pipPort = backVideoPorts.first {
                    let pipPreviewConn = AVCaptureConnection(inputPort: pipPort, videoPreviewLayer: pipPreviewLayer)
                    if session.canAddConnection(pipPreviewConn) {
                        session.addConnection(pipPreviewConn)
                        if pipPreviewConn.isVideoOrientationSupported { pipPreviewConn.videoOrientation = .portrait }
                        if pipPreviewConn.isVideoMirroringSupported {
                            pipPreviewConn.automaticallyAdjustsVideoMirroring = false
                            pipPreviewConn.isVideoMirrored = true
                        }
                    }
                }

                session.commitConfiguration()
                os_log("[Startup] session.commitConfiguration done", log: startupLog, type: .info)

                // Attach layers to views on main thread BEFORE starting session
                DispatchQueue.main.async {
                    mainPreviewView.layer.sublayers?.forEach { $0.removeFromSuperlayer() }
                    pipPreviewView.layer.sublayers?.forEach { $0.removeFromSuperlayer() }

                    // Main preview: AVCaptureVideoPreviewLayer for rear camera (no beauty)
                    mainLayer.frame = mainPreviewView.bounds
                    mainPreviewView.layer.addSublayer(mainLayer)

                    // PiP: Hardware preview layer (bottom) + Beauty overlay (top)
                    pipPreviewLayer.frame = pipPreviewView.bounds
                    pipPreviewView.layer.addSublayer(pipPreviewLayer)

                    let pipRenderLayer = CALayer()
                    pipRenderLayer.frame = pipPreviewView.bounds
                    pipRenderLayer.contentsGravity = .resizeAspectFill
                    pipRenderLayer.masksToBounds = true
                    pipPreviewView.layer.addSublayer(pipRenderLayer)
                    self.beautyOverlayLayer = pipRenderLayer
                    self.pipCameraPreviewLayer = pipPreviewLayer
                    // Default: show hardware preview, hide overlay until beauty is on
                    let needsBeauty = self.beautyEnabled || self.naturalFilterEnabled
                    pipPreviewLayer.isHidden = needsBeauty
                    pipRenderLayer.isHidden = !needsBeauty

                    self.frontPreviewLayer = mainLayer  // rear camera preview layer
                    self.backPreviewLayer = nil
                    self.physicalFrontPreviewLayer = nil
                    self.frontCamera = frontCam
                    self.backCamera = backCam
                    self.frontInput = frontDeviceInput
                    self.backInput = backDeviceInput
                    self.audioInput = audioDeviceInput
                    self.frontMovieOutput = frontOutput
                    self.backMovieOutput = backOutput
                    self.multiCamSession = session
                    self.mainPreviewViewRef = mainPreviewView
                    self.pipPreviewViewRef = pipPreviewView
                    // Physical back camera (the one with torch)
                    self.physicalBackCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)

                    if beautyOutputAdded {
                        self.beautyVideoDataOutput = beautyDataOutput
                    }

                    self.isCameraConfigured = true
                    self.isReady = true
                    
                    let elapsed = Date().timeIntervalSince(setupStart)
                    os_log("[Startup] isCameraConfigured=true after %{public}.3fs", log: startupLog, type: .info, elapsed)
                }

                // Set delegate BEFORE starting session so frames aren't missed
                if beautyOutputAdded {
                    beautyDataOutput.setSampleBufferDelegate(self, queue: self.videoProcessingQueue)
                }

                os_log("[Startup] session.startRunning() start", log: startupLog, type: .info)
                session.startRunning()
                os_log("[Startup] session.startRunning() done", log: startupLog, type: .info)

            } catch {
                DispatchQueue.main.async {
                    self.cameraError = "Camera setup failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func startCountdown(completion: @escaping () -> Void) {
        // Guard against double-taps producing multiple concurrent countdowns
        // that all fire startRecording() and corrupt the recording pipeline.
        guard !isCountingDown else { return }
        countdownTimer?.invalidate()
        countdownValue = 3
        isCountingDown = true

        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self = self else {
                timer.invalidate()
                return
            }

            DispatchQueue.main.async {
                self.countdownValue -= 1

                if self.countdownValue <= 0 {
                    timer.invalidate()
                    self.isCountingDown = false
                    self.countdownTimer = nil
                    completion()
                }
            }
        }
    }

    func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        isCountingDown = false
        countdownValue = 0
    }

    func startRecording() {
        guard let frontOutput = frontMovieOutput, let backOutput = backMovieOutput else { return }

        // Save current layout and swap state for composite video generation
        recordingLayout = currentLayout
        recordingSwapped = isCamerasSwapped

        // Save watermark settings for video export
        recordingShowWatermark = showWatermark
        recordingWatermarkText = watermarkText
        recordingShowTimeWatermark = showTimeWatermark
        recordingWatermarkPosition = watermarkPosition
        recordingStartTime = Date()

        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let timestamp = Int(Date().timeIntervalSince1970)

        frontVideoURL = documentsPath.appendingPathComponent("front_\(timestamp).mov")
        backVideoURL = documentsPath.appendingPathComponent("back_\(timestamp).mov")

        if let frontURL = frontVideoURL {
            frontOutput.startRecording(to: frontURL, recordingDelegate: self)
        }

        if let backURL = backVideoURL {
            backOutput.startRecording(to: backURL, recordingDelegate: self)
        }

        isRecording = true
        isPaused = false
        recordingDuration = 0
        startTime = Date()
        pauseStartDate = nil
        pausedAccumulated = 0
        completedRecordingURLs = []
        pendingRecordingCount = 2
        startRecordingTimer()
    }

    func pauseRecording() {
        if #available(iOS 18.0, *) {
            frontMovieOutput?.pauseRecording()
            backMovieOutput?.pauseRecording()
        }
        isPaused = true
        pauseStartDate = Date()
        recordingTimer?.invalidate()
    }

    func resumeRecording() {
        if #available(iOS 18.0, *) {
            frontMovieOutput?.resumeRecording()
            backMovieOutput?.resumeRecording()
        }
        if let pauseStart = pauseStartDate {
            pausedAccumulated += Date().timeIntervalSince(pauseStart)
            pauseStartDate = nil
        }
        isPaused = false
        startRecordingTimer()
    }

    func stopRecording() {
        frontMovieOutput?.stopRecording()
        backMovieOutput?.stopRecording()
        isRecording = false
        isPaused = false
        recordingDuration = 0  // Reset timer to initial state
        stopRecordingTimer()
    }

    private func startRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, let start = self.startTime else { return }
                // Derive elapsed from wall clock rather than counting ticks —
                // the 1s timer is throttled in background, so counting ticks
                // drifts from the actual recorded media duration.
                let elapsed = Int(Date().timeIntervalSince(start) - self.pausedAccumulated)
                self.recordingDuration = max(0, elapsed)

                // Free version: 60 second limit
                if !PurchaseManager.shared.isPro {
                    let maxDuration = 60
                    let remaining = maxDuration - self.recordingDuration
                    if remaining <= 5 && remaining > 0 {
                        self.freeTimeRemaining = remaining
                    } else if remaining <= 0 {
                        self.freeTimeRemaining = nil
                        self.freeLimitReached = true
                        self.stopRecording()
                    }
                }
            }
        }
    }

    private func stopRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
        freeTimeRemaining = nil
    }

    func toggleFlash() {
        guard let camera = physicalBackCamera, camera.hasTorch else { return }

        do {
            try camera.lockForConfiguration()
            flashEnabled.toggle()
            camera.torchMode = flashEnabled ? .on : .off
            camera.unlockForConfiguration()
        } catch {
            print("Flash error: \(error)")
        }
    }

    func syncBeautySettings() {
        beautyFilterManager.updateSettings(
            beautyEnabled: beautyEnabled,
            beautyIntensity: beautyIntensity,
            filterEnabled: naturalFilterEnabled
        )
        // Toggle between hardware preview layer and beauty overlay based on settings
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let needsBeauty = self.beautyEnabled || self.naturalFilterEnabled
            self.pipCameraPreviewLayer?.isHidden = needsBeauty
            self.beautyOverlayLayer?.isHidden = !needsBeauty
        }
    }

    func switchLayout() {
        switch currentLayout {
        case .pictureInPicture:
            currentLayout = .splitScreen
        case .splitScreen:
            currentLayout = .splitScreenVertical
        case .splitScreenVertical:
            currentLayout = .pictureInPicture
        }
    }

    func swapCameraPositions() {
        guard !isRecording else { return }
        guard let mainView = mainPreviewViewRef,
              let pipView = pipPreviewViewRef,
              let previewLayer = frontPreviewLayer,
              let renderLayer = beautyOverlayLayer else { return }

        // Remove all from current positions
        previewLayer.removeFromSuperlayer()
        renderLayer.removeFromSuperlayer()
        pipCameraPreviewLayer?.removeFromSuperlayer()

        // Toggle swap state
        isCamerasSwapped.toggle()

        if isCamerasSwapped {
            // Swapped: selfie+beauty (renderLayer) + hardware preview on main, rear (previewLayer) on pip
            renderLayer.frame = mainView.bounds
            mainView.layer.addSublayer(renderLayer)
            if let pipLayer = pipCameraPreviewLayer {
                pipLayer.frame = mainView.bounds
                mainView.layer.addSublayer(pipLayer)
            }

            previewLayer.frame = pipView.bounds
            pipView.layer.addSublayer(previewLayer)
        } else {
            // Normal: rear (previewLayer) on main, selfie+beauty (renderLayer) + hardware preview on pip
            previewLayer.frame = mainView.bounds
            mainView.layer.addSublayer(previewLayer)

            renderLayer.frame = pipView.bounds
            pipView.layer.addSublayer(renderLayer)
            if let pipLayer = pipCameraPreviewLayer {
                pipLayer.frame = pipView.bounds
                pipView.layer.addSublayer(pipLayer)
            }
        }

        // Refresh visibility based on current beauty settings
        let needsBeauty = beautyEnabled || naturalFilterEnabled
        pipCameraPreviewLayer?.isHidden = needsBeauty
        renderLayer.isHidden = !needsBeauty

        // Swap camera/input/output references for recording
        let tempCamera = frontCamera
        frontCamera = backCamera
        backCamera = tempCamera

        let tempInput = frontInput
        frontInput = backInput
        backInput = tempInput

        let tempOutput = frontMovieOutput
        frontMovieOutput = backMovieOutput
        backMovieOutput = tempOutput
    }

    func applySettings() {
        let backCam = self.backCamera
        let frontCam = self.frontCamera
        let currentSettings = self.settings
        let session = self.multiCamSession
        sessionQueue.async {
            session?.beginConfiguration()
            Self.applyCameraSettings(currentSettings, to: backCam)
            Self.applyCameraSettings(currentSettings, to: frontCam)
            session?.commitConfiguration()
        }
    }

    nonisolated private static func applyCameraSettings(_ settings: RecordingSettings, to device: AVCaptureDevice?) {
        guard let device = device else { return }

        do {
            try device.lockForConfiguration()

            // Frame rate - only adjust duration, do NOT change activeFormat in MultiCam
            let targetFPS = Double(settings.frameRate.rawValue)
            let currentRanges = device.activeFormat.videoSupportedFrameRateRanges
            if currentRanges.contains(where: { $0.maxFrameRate >= targetFPS && $0.minFrameRate <= targetFPS }) {
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
            }

            // Exposure lock
            if settings.lockExposure && device.isExposureModeSupported(.locked) {
                device.exposureMode = .locked
            } else if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }

            // Focus lock
            if settings.lockFocus && device.isFocusModeSupported(.locked) {
                device.focusMode = .locked
            } else if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }

            // White balance lock
            if settings.lockWhiteBalance && device.isWhiteBalanceModeSupported(.locked) {
                device.whiteBalanceMode = .locked
            } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }

            device.unlockForConfiguration()
        } catch {
            print("Failed to apply settings: \(error)")
        }
    }

    func updatePreviewFrames(mainPreviewView: UIView, pipPreviewView: UIView) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.isCamerasSwapped {
                // Swapped: renderLayer + pipPreviewLayer on main, previewLayer on pip
                self.beautyOverlayLayer?.frame = mainPreviewView.bounds
                self.pipCameraPreviewLayer?.frame = mainPreviewView.bounds
                self.frontPreviewLayer?.frame = pipPreviewView.bounds
            } else {
                // Normal: previewLayer on main, renderLayer + pipPreviewLayer on pip
                self.frontPreviewLayer?.frame = mainPreviewView.bounds
                self.beautyOverlayLayer?.frame = pipPreviewView.bounds
                self.pipCameraPreviewLayer?.frame = pipPreviewView.bounds
            }
        }
    }

    // MARK: - Tap to Focus

    /// Focus at a normalized point (0...1) on the main camera
    func focusAtPoint(_ point: CGPoint) {
        guard let device = physicalBackCamera ?? frontCamera else { return }
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = point
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = point
                    device.exposureMode = .autoExpose
                }
                device.unlockForConfiguration()
            } catch {
                print("Failed to focus: \(error)")
            }
        }
    }

    // MARK: - Pinch to Zoom

    private var lastZoomFactor: CGFloat = 1.0

    /// Zoom the main (back) camera by a given factor relative to last zoom
    func zoom(factor: CGFloat) {
        guard let device = physicalBackCamera ?? frontCamera else { return }
        let currentZoom = lastZoomFactor
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                let minZoom: CGFloat = 1.0
                let maxZoom: CGFloat = min(device.activeFormat.videoMaxZoomFactor, 10.0)
                let newFactor = max(minZoom, min(currentZoom * factor, maxZoom))
                device.videoZoomFactor = newFactor
                device.unlockForConfiguration()
            } catch {
                print("Failed to zoom: \(error)")
            }
        }
    }

    /// Call when pinch gesture ends to save current zoom level
    func zoomEnd() {
        guard let device = physicalBackCamera ?? frontCamera else { return }
        lastZoomFactor = device.videoZoomFactor
    }

    func cleanUp() {
        stopRecordingTimer()
        cancelCountdown()

        // Remove notification observers
        NotificationCenter.default.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)

        let session = multiCamSession
        sessionQueue.async {
            session?.stopRunning()
        }

        frontPreviewLayer?.removeFromSuperlayer()
        backPreviewLayer?.removeFromSuperlayer()
        pipCameraPreviewLayer?.removeFromSuperlayer()
        multiCamSession = nil
        frontMovieOutput = nil
        backMovieOutput = nil
        frontInput = nil
        backInput = nil
        audioInput = nil
        frontCamera = nil
        backCamera = nil
        physicalBackCamera = nil
        mainPreviewViewRef = nil
        pipPreviewViewRef = nil
        isCameraConfigured = false
        isReady = false
    }

    func formatDuration(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    // MARK: - App Lifecycle Handlers

    @objc private func appWillResignActive() {
        // App going to background (screen lock, app switch, etc.)
        if isRecording && !isPaused {
            wasRecordingBeforeBackground = true
            pauseRecording()
        }
        // Notify preview to update watermark
        NotificationCenter.default.post(name: .cameraManagerSettingsChanged, object: nil)
    }

    @objc private func appDidBecomeActive() {
        // If there's a pending permission request, execute it now
        if let pendingRequest = pendingPermissionRequest {
            pendingRequest()
            pendingPermissionRequest = nil
        }
        // App came back to foreground
        // Recording remains paused, user can manually resume
    }

    // Notify observers when settings change (for watermark preview update)
    func notifySettingsChanged() {
        NotificationCenter.default.post(name: .cameraManagerSettingsChanged, object: nil)
    }

    enum CameraError: Error {
        case deviceNotFound
        case microphoneNotFound
        case configurationFailed
    }
}

extension CameraManager: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        if let error = error {
            print("Recording error: \(error)")
        }

        Task { @MainActor in
            // Always decrement, even on error — otherwise pendingRecordingCount
            // never reaches zero and the video is silently lost forever.
            if error == nil {
                self.completedRecordingURLs.append(outputFileURL)
            }
            self.pendingRecordingCount -= 1

            if self.pendingRecordingCount <= 0 {
                if error != nil {
                    self.cameraError = "录制失败: \(error!.localizedDescription)"
                }
                self.handleAllRecordingsCompleted()
            }
        }
    }

    /// Append an export operation to the serial chain. Only one heavy
    /// AVAssetExportSession runs at a time (OOM safety + no progress races).
    private func enqueueExport(_ operation: @escaping @MainActor () async -> Void) {
        let previous = exportChain
        exportChain = Task {
            await previous?.value
            await operation()
        }
    }

    /// Called when both front and back recordings are complete
    private func handleAllRecordingsCompleted() {
        let urls = completedRecordingURLs
        let currentSettings = settings
        let layout = recordingLayout

        // Identify front and back URLs
        let frontURL = urls.first { $0.lastPathComponent.hasPrefix("front_") }
        let backURL = urls.first { $0.lastPathComponent.hasPrefix("back_") }

        // Count how many heavy exports will run so progress can be split evenly.
        var jobs: [() async -> Void] = []

        if currentSettings.saveFrontVideo, let url = frontURL {
            if currentSettings.enableDualAspectRatio {
                jobs.append { [weak self] in await self?.processAndSaveAsync(url: url) }
            } else {
                saveToAlbum(url: url)
            }
        }

        if currentSettings.saveBackVideo, let url = backURL {
            if currentSettings.enableDualAspectRatio {
                jobs.append { [weak self] in await self?.processAndSaveAsync(url: url) }
            } else {
                saveToAlbum(url: url)
            }
        }

        if currentSettings.saveCompositeVideo, let fURL = frontURL, let bURL = backURL {
            jobs.append { [weak self] in await self?.generateCompositeVideoAsync(frontURL: fURL, backURL: bURL, layout: layout) }
        }

        let total = Double(jobs.count)
        for (index, job) in jobs.enumerated() {
            let base = Double(index) / total
            let weight = 1.0 / total
            enqueueExport {
                self.exportProgressBase = base
                self.exportProgressWeight = weight
                await job()
                self.processingProgress = min(1.0, base + weight)
            }
            // Mark processing active as soon as the first job is queued.
            if index == 0 {
                isProcessing = true
                processingProgress = 0
            }
        }

        if jobs.isEmpty {
            isProcessing = false
        } else {
            // Final job in the chain marks the whole export batch done.
            enqueueExport {
                self.processingProgress = 1.0
                self.isProcessing = false
            }
        }

        // Clean up files that user doesn't want saved
        if !currentSettings.saveFrontVideo, let url = frontURL, !currentSettings.saveCompositeVideo {
            try? FileManager.default.removeItem(at: url)
        }
        if !currentSettings.saveBackVideo, let url = backURL, !currentSettings.saveCompositeVideo {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Generate composite video from front + back recordings
    private func generateCompositeVideoAsync(frontURL: URL, backURL: URL, layout: RecordingLayout) async {
        let compositorLayout: VideoCompositor.CompositeLayout
        switch layout {
        case .pictureInPicture:
            compositorLayout = .pictureInPicture
        case .splitScreen:
            compositorLayout = .splitHorizontal
        case .splitScreenVertical:
            compositorLayout = .splitVertical
        }

        let outputSize = compositeOutputSize()

        do {
            let compositor = VideoCompositor()
            let compositeURL = try await compositor.compose(
                frontURL: frontURL,   // "front" role = main/full-screen
                backURL: backURL,     // "back" role = overlay/PiP
                layout: compositorLayout,
                outputSize: outputSize,
                progressHandler: { progress in
                    Task { @MainActor in
                        self.reportExportProgress(local: progress * 0.8)  // 80% for composition
                    }
                }
            )

            // Apply watermark if enabled
            let finalURL: URL
            if self.recordingShowWatermark {
                finalURL = try await self.applyWatermarkToVideo(
                    inputURL: compositeURL,
                    progressHandler: { progress in
                        Task { @MainActor in
                            self.reportExportProgress(local: 0.8 + progress * 0.2)  // 20% for watermark
                        }
                    }
                )
                try? FileManager.default.removeItem(at: compositeURL)
            } else {
                finalURL = compositeURL
            }

            self.saveToAlbum(url: finalURL)

            // Clean up source files if user doesn't want them individually
            if !self.settings.saveFrontVideo {
                try? FileManager.default.removeItem(at: frontURL)
            }
            if !self.settings.saveBackVideo {
                try? FileManager.default.removeItem(at: backURL)
            }
        } catch {
            print("Composite generation error: \(error)")
        }
    }

    /// Apply watermark to a video file
    private func applyWatermarkToVideo(inputURL: URL, progressHandler: @escaping (Double) -> Void) async throws -> URL {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("watermarked_\(Int(Date().timeIntervalSince1970)).mp4")

        return try await withCheckedThrowingContinuation { continuation in
            WatermarkRenderer.applyWatermarkToVideo(
                inputURL: inputURL,
                outputURL: outputURL,
                text: recordingWatermarkText,
                showTime: recordingShowTimeWatermark,
                position: recordingWatermarkPosition,
                recordingStartTime: recordingStartTime
            ) { result in
                switch result {
                case .success(let url):
                    progressHandler(1.0)
                    continuation.resume(returning: url)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Calculate output size for composite video based on resolution setting
    private func compositeOutputSize() -> CGSize {
        switch settings.resolution {
        case .r4K:
            return CGSize(width: 2160, height: 3840)
        case .r2_7K:
            return CGSize(width: 1440, height: 2560)
        case .r1080P:
            return CGSize(width: 1080, height: 1920)
        }
    }

    private func processAndSaveAsync(url: URL) async {
        do {
            let processor = VideoProcessor()
            let results = try await processor.processVideo(
                inputURL: url,
                progressHandler: { progress in
                    Task { @MainActor in
                        self.reportExportProgress(local: progress)
                    }
                }
            )

            for resultURL in results {
                saveToAlbum(url: resultURL)
            }
        } catch {
            print("Processing error: \(error)")
            // Fallback: save original
            saveToAlbum(url: url)
        }
    }

    private func saveToAlbum(url: URL) {
        // Register in local gallery
        VideoStorageManager.shared.registerVideo(url: url)

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }

            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                if let error = error {
                    print("Save error: \(error)")
                } else if success {
                    print("Video saved: \(url.lastPathComponent)")
                }
            }
        }
    }
}

// MARK: - Beauty Filter Real-time Preview

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        
        // Fast path: no beauty - hardware preview layer handles rendering, skip all processing
        let settings = beautyFilterManager.currentSettings()
        if !settings.beautyEnabled && !settings.filterEnabled {
            return
        }
        
        // Beauty enabled but CIContext not ready yet - use direct VT rendering (no CIContext needed)
        if !beautyFilterManager.isWarmedUp {
            renderPixelBufferDirectly(pixelBuffer)
            return
        }
        
        // Full beauty processing
        let inputImage = CIImage(cvPixelBuffer: pixelBuffer)
        let outputImage = beautyFilterManager.processImage(inputImage)
        
        // If no actual processing was applied (e.g., startup skip), use fast VT path
        if outputImage === inputImage {
            renderPixelBufferDirectly(pixelBuffer)
            return
        }
        
        guard let cgImage = beautyFilterManager.createCGImage(from: outputImage) else { return }
        
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let overlay = self.beautyOverlayLayer else { return }
            overlay.contents = cgImage
        }
    }
    
    /// Direct rendering with sRGB color space
    nonisolated private func renderPixelBufferDirectly(_ pixelBuffer: CVPixelBuffer) {
        var cgImage: CGImage?
        // Use standard VideoToolbox conversion without explicit color space
        // The format kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange handles this automatically
        VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &cgImage)
        if let image = cgImage {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let overlay = self.beautyOverlayLayer else { return }
                overlay.contents = image
            }
        }
    }
}
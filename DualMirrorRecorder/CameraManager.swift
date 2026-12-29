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

    var localizedName: String {
        switch self {
        case .high: return L10n.bitrateHigh
        case .medium: return L10n.bitrateMedium
        case .low: return L10n.bitrateLow
        }
    }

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

/// 缓存后置主画面与自拍画面各自最近一帧原始像素缓冲，供「双摄拍照」随时取到同步帧。
/// 写入发生在 videoProcessingQueue 的采集回调里，读取发生在拍照发起时，用锁保护。
final class LatestFrameStore: @unchecked Sendable {
    private let lock = NSLock()
    private var rear: CVPixelBuffer?
    private var selfie: CVPixelBuffer?

    func setRear(_ buffer: CVPixelBuffer) {
        lock.lock(); rear = buffer; lock.unlock()
    }

    func setSelfie(_ buffer: CVPixelBuffer) {
        lock.lock(); selfie = buffer; lock.unlock()
    }

    func snapshot() -> (rear: CVPixelBuffer?, selfie: CVPixelBuffer?) {
        lock.lock(); defer { lock.unlock() }
        return (rear, selfie)
    }

    func clear() {
        lock.lock(); rear = nil; selfie = nil; lock.unlock()
    }
}

/// 单路照片回调适配器：把照片 ISP 的处理结果交给主线程配对。
/// AVCapturePhotoOutput 不持有 delegate，拍照期间必须由调用方强引用本对象。
private final class PhotoCaptureAdapter: NSObject, AVCapturePhotoCaptureDelegate {
    private let onPhoto: (CVPixelBuffer?) -> Void

    init(onPhoto: @escaping (CVPixelBuffer?) -> Void) {
        self.onPhoto = onPhoto
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        onPhoto(error == nil ? Self.processedBuffer(from: photo) : nil)
    }

    /// 取照片 ISP 处理后的像素。统一走 fileDataRepresentation 并应用 EXIF 方向变换：
    /// photo.pixelBuffer 的方向/镜像语义随系统版本漂移（部分版本不带连接的
    /// videoOrientation / isVideoMirrored），直接透传会与预览不一致——用户报的
    /// 「自拍成片方向不匹配」。编码文件的 EXIF 语义与相册显示一致，
    /// kCGImageSourceCreateThumbnailWithTransform 把旋转+镜像一次性应用到位，
    /// 输出恒为「竖直向上 + 与预览同镜像」，前后置/美颜开关共用同一条确定路径。
    private static func processedBuffer(from photo: AVCapturePhoto) -> CVPixelBuffer? {
        guard let data = photo.fileDataRepresentation(),
              let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        // maxPixelSize = 原图最长边 → 不缩放，只借用带 EXIF 变换的解码
        let dims = photo.resolvedSettings.photoDimensions
        let maxSide = CGFloat(max(dims.width, dims.height))
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ] as CFDictionary) else { return nil }

        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, image.width, image.height,
                                         kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let pixelBuffer = buffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer),
              let context = CGContext(data: base,
                                      width: image.width,
                                      height: image.height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixelBuffer
    }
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
    /// Transient message for background export / save-to-album failures.
    /// Shown as an alert so it never blocks the camera with the full-screen error overlay.
    @Published var exportMessage: String?
    /// 双摄拍照进行中（防止重复触发）
    @Published var isCapturingPhoto = false
    /// 拍照快门白闪
    @Published var photoFlash = false
    /// 拍照成功后的轻提示（自动消失）
    @Published var photoToastMessage: String?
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
    @Published var beautyEnabled = BeautyFilterManager.defaultBeautyEnabled
    @Published var beautyIntensity: Float = BeautyFilterManager.defaultBeautyIntensity
    /// Filter style key (FilterStyle.rawValue). Defaults to "original".
    @Published var filterStyleID: String = FilterStyle.original.rawValue
    /// 局部精修：build 32 起只剩唇色（亮眼/美牙实测无收益，见 BeautyFilterManager.Settings 删减记录）
    @Published var lipTintEnabled = false
    @Published var retouchIntensity: Float = 0.5
    /// 虚拟背景模式（人像抠像，Pro）
    @Published var backgroundMode: BeautyFilterManager.BackgroundMode = .off
    /// 是否录制后生成并烧入实时字幕（Pro，端侧语音识别）
    @Published var captionsEnabled = false
    /// 字幕识别语言
    @Published var captionLanguage: CaptionLanguage = .auto

    /// Whether any beauty/filter/retouch/background capability is active (drives overlay visibility).
    var isBeautyActive: Bool {
        let style = FilterStyle(rawValue: filterStyleID) ?? .original
        return beautyEnabled || style != .original
            || lipTintEnabled || backgroundMode != .off
    }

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
    /// 后置主画面数据输出：只为「双摄拍照」提供原始帧，不做实时渲染。
    private var rearVideoDataOutput: AVCaptureVideoDataOutput?
    /// 两路摄像头最近一帧缓存（拍照用）
    nonisolated let photoFrameStore = LatestFrameStore()
    /// 照片 ISP 双路输出：拍照走 AVCapturePhotoOutput（Smart HDR / 多帧降噪 / Deep Fusion），
    /// 与系统相机同一套成像处理；视频流抓帧是视频 ISP 单帧，色调与曝光天然不同，
    /// 这是「美颜关成片与系统相机不一致」的根源（2026-12 复盘）。
    /// MultiCamSession 支持多个 PhotoOutput（WWDC19 session 249）。
    private var rearPhotoOutput: AVCapturePhotoOutput?
    private var selfiePhotoOutput: AVCapturePhotoOutput?
    /// 双路 PhotoOutput 都接入会话后才走照片 ISP，否则回退视频帧抓帧
    private var photoOutputsConfigured = false
    /// 拍照期间强引用的回调适配器（AVCapturePhotoOutput 不持有 delegate）
    private var photoCaptureAdapters: [PhotoCaptureAdapter] = []
    /// 拍照配对投递标记与代数：恰好投递一次，防迟到回调/旧超时重复触发
    private var photoPairDelivered = false
    private var photoCaptureGeneration = 0
    private var photoToastWorkItem: DispatchWorkItem?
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
        restoreBeautySettings()
        // 把恢复出来的（或首启默认的）美颜设置写入 beautyFilterManager。
        // 之前只在设置页点 Done / 应用预设时才同步，启动后 manager 一直停在默认全关，
        // 恢复出来的美颜状态（含默认值）都会失效。此时预览层尚未创建，async 中的可选链为空操作。
        syncBeautySettings()
        let elapsed = Date().timeIntervalSince(cmInitTime)
        os_log("[Startup] CameraManager.init done after %{public}.3fs", log: startupLog, type: .info, elapsed)
    }

    // MARK: - Beauty settings persistence

    private func restoreBeautySettings() {
        let d = UserDefaults.standard
        // 首次安装没有该键 → 走默认关闭；其余一律尊重持久化值（syncBeautySettings 每次启动落盘，
        // 老用户升级沿用自己上次的开关状态，不会被新默认翻转）。
        beautyEnabled = (d.object(forKey: "beautyEnabled") as? Bool) ?? BeautyFilterManager.defaultBeautyEnabled
        if d.object(forKey: "beautyIntensity") != nil {
            // 存量迁移：只存着旧默认 0.4 且从未亲手拖过滑杆的用户会被抬到新默认，
            // 其余情况一律沿用持久化值（判定见 BeautyFilterManager.migratedBeautyIntensity）。
            let chosen = d.bool(forKey: BeautyFilterManager.beautyIntensityChosenKey)
            beautyIntensity = BeautyFilterManager.migratedBeautyIntensity(
                storedValue: Float(d.double(forKey: "beautyIntensity")),
                userDidChoose: chosen
            )
        } else {
            beautyIntensity = BeautyFilterManager.defaultBeautyIntensity
        }
        // ---- build 32 删减：以下三个旧键不再作为配置项存在 ----
        // naturalFilterEnabled：旧「自然滤镜」布尔开关，能力已被 filterStyleID 完全覆盖，
        // 这里做一次性迁移（仅当用户没有自选过其它风格时才落到 natural），随后清除。
        let legacyNatural = d.bool(forKey: "naturalFilterEnabled")
        // 非法/已删除的 rawValue（如 coolWhite、solidColor 系）统一回退，不会崩也不会残留。
        let storedStyle = d.string(forKey: "filterStyleID") ?? FilterStyle.original.rawValue
        filterStyleID = FilterStyle(rawValue: storedStyle)?.rawValue ?? FilterStyle.original.rawValue
        if legacyNatural, FilterStyle(rawValue: filterStyleID) == .original {
            filterStyleID = FilterStyle.natural.rawValue
        }
        d.removeObject(forKey: "naturalFilterEnabled")
        d.removeObject(forKey: "eyeBrightenEnabled")   // 亮眼：实测把眼周高频抬到 88%，删
        d.removeObject(forKey: "teethWhitenEnabled")   // 美牙：闭嘴时反噬唇色，删
        lipTintEnabled = d.bool(forKey: "lipTintEnabled")
        if d.object(forKey: "retouchIntensity") != nil {
            retouchIntensity = Float(d.double(forKey: "retouchIntensity"))
        }
        backgroundMode = BeautyFilterManager.BackgroundMode(rawValue: d.string(forKey: "backgroundMode") ?? "") ?? .off
        captionsEnabled = d.bool(forKey: "captionsEnabled")
        captionLanguage = CaptionLanguage(rawValue: d.string(forKey: "captionLanguage") ?? "") ?? .auto
    }

    private func persistBeautySettings() {
        let d = UserDefaults.standard
        d.set(beautyEnabled, forKey: "beautyEnabled")
        d.set(Double(beautyIntensity), forKey: "beautyIntensity")
        d.set(filterStyleID, forKey: "filterStyleID")
        d.set(lipTintEnabled, forKey: "lipTintEnabled")
        d.set(Double(retouchIntensity), forKey: "retouchIntensity")
        d.set(backgroundMode.rawValue, forKey: "backgroundMode")
        d.set(captionsEnabled, forKey: "captionsEnabled")
        d.set(captionLanguage.rawValue, forKey: "captionLanguage")
    }

    /// 设置页保存时调用：置位「用户亲手改过强度」，此后 `BeautyFilterManager.migratedBeautyIntensity`
    /// 的存量迁移不再覆盖他的选择。只在真正经过强度滑杆的保存路径调用（应用预设不算）。
    func markBeautyIntensityChosen() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: BeautyFilterManager.beautyIntensityChosenKey) else { return }
        d.set(true, forKey: BeautyFilterManager.beautyIntensityChosenKey)
    }

    /// Select the best capture format for the requested resolution & frame rate.
    /// Prefers multi-camera-capable SDR formats matching the target dimensions.
    nonisolated private static func selectVideoFormat(
        for device: AVCaptureDevice,
        resolution: VideoResolution,
        frameRate: VideoFrameRate
    ) -> AVCaptureDevice.Format? {
        let target = resolution.dimensions
        let targetFPS = Double(frameRate.rawValue)
        let targetArea = Int(target.width) * Int(target.height)

        let multiCamFormats = device.formats.filter { $0.isMultiCamSupported }
        let pool = multiCamFormats.isEmpty ? device.formats : multiCamFormats

        var best: AVCaptureDevice.Format?
        var bestScore = Int.max
        for format in pool {
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let area = Int(dims.width) * Int(dims.height)
            guard area > 0 else { continue }

            let supportsFPS = format.videoSupportedFrameRateRanges.contains {
                $0.maxFrameRate + 0.01 >= targetFPS && $0.minFrameRate <= targetFPS
            }

            let sizePenalty: Int
            if dims.width == target.width && dims.height == target.height {
                sizePenalty = 0
            } else if area >= targetArea {
                sizePenalty = area - targetArea + 1
            } else {
                sizePenalty = targetArea - area + 2
            }
            // Prefer SDR formats for stable preview, and formats that can hit the requested fps.
            let hdrPenalty = format.isVideoHDRSupported ? 100_000_000 : 0
            let fpsPenalty = supportsFPS ? 0 : 1_000_000_000
            let score = sizePenalty + hdrPenalty + fpsPenalty
            if score < bestScore {
                bestScore = score
                best = format
            }
        }
        return best
    }

    nonisolated private static func applyVideoFormat(
        _ format: AVCaptureDevice.Format,
        to device: AVCaptureDevice,
        frameRate: VideoFrameRate
    ) {
        if !CMFormatDescriptionEqual(format.formatDescription, otherFormatDescription: device.activeFormat.formatDescription) {
            device.activeFormat = format
        }
        let requestedFPS = Double(frameRate.rawValue)
        let maxFPS = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? requestedFPS
        let minFPS = format.videoSupportedFrameRateRanges.map(\.minFrameRate).min() ?? 1
        let effectiveFPS = max(minFPS, min(requestedFPS, maxFPS))
        let duration = CMTime(value: 1, timescale: CMTimeScale(effectiveFPS.rounded()))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        if format.isVideoHDRSupported {
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = false
        }
    }

    /// Configure camera format for the requested resolution & frame rate, preferring SDR to avoid dark preview.
    nonisolated private static func configureVideoFormat(
        _ device: AVCaptureDevice,
        resolution: VideoResolution,
        frameRate: VideoFrameRate
    ) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }

        if let format = selectVideoFormat(for: device, resolution: resolution, frameRate: frameRate) {
            applyVideoFormat(format, to: device, frameRate: frameRate)
        }

        // Ensure continuous auto exposure for proper brightness
        if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
        }
    }

    /// Apply codec, bitrate, microphone and stabilization settings to both movie outputs.
    nonisolated private static func applyMovieOutputSettings(
        _ settings: RecordingSettings,
        frontOutput: AVCaptureMovieFileOutput?,
        backOutput: AVCaptureMovieFileOutput?
    ) {
        for output in [frontOutput, backOutput].compactMap({ $0 }) {
            if let videoConn = output.connection(with: .video) {
                let codec: AVVideoCodecType
                if output.availableVideoCodecTypes.contains(settings.codec.avCodecType) {
                    codec = settings.codec.avCodecType
                } else {
                    codec = .h264
                }
                let outputSettings: [String: Any] = [
                    AVVideoCodecKey: codec,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: settings.bitrate.bitrate
                    ]
                ]
                output.setOutputSettings(outputSettings, for: videoConn)
                if videoConn.isVideoStabilizationSupported {
                    videoConn.preferredVideoStabilizationMode = settings.stabilizeVideo ? .auto : .off
                }
            }
            output.connection(with: .audio)?.isEnabled = settings.enableMicrophone
        }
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
                self.cameraError = L10n.cameraPermissionDenied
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
                    self.cameraError = L10n.dualCameraRequiresNewerDevice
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
                try Self.configureVideoFormat(frontCam, resolution: currentSettings.resolution, frameRate: currentSettings.frameRate)
                try Self.configureVideoFormat(backCam, resolution: currentSettings.resolution, frameRate: currentSettings.frameRate)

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
                        // 自拍镜像语义：预览层与美颜数据流都固定为镜像，这里把录制连接也显式固定为镜像，
                        // 保证原始自拍、EffectBaker 烘片与 CompositeBaker 合成成片里人像左右与预览一致，
                        // 不依赖 automaticallyAdjustsVideoMirroring 在不同 iOS 版本上的默认行为。
                        if conn.isVideoMirroringSupported {
                            conn.automaticallyAdjustsVideoMirroring = false
                            conn.isVideoMirrored = true
                        }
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

                // Apply codec / bitrate / microphone / stabilization settings to outputs
                Self.applyMovieOutputSettings(currentSettings, frontOutput: frontOutput, backOutput: backOutput)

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
                        if dataConn.isVideoMirroringSupported {
                            dataConn.automaticallyAdjustsVideoMirroring = false
                            dataConn.isVideoMirrored = true
                        }
                        beautyOutputAdded = true
                    }
                }

                // Rear VideoDataOutput - 供双摄拍照取后置主画面原始帧。
                // 不设 videoSettings，沿用原生 YUV 以降低 4K 下的带宽与内存开销。
                let rearDataOutput = AVCaptureVideoDataOutput()
                rearDataOutput.alwaysDiscardsLateVideoFrames = true
                var rearOutputAdded = false
                if session.canAddOutput(rearDataOutput) {
                    session.addOutputWithNoConnections(rearDataOutput)
                    let rearConn = AVCaptureConnection(inputPorts: frontVideoPorts, output: rearDataOutput)
                    if session.canAddConnection(rearConn) {
                        session.addConnection(rearConn)
                        if rearConn.isVideoOrientationSupported { rearConn.videoOrientation = .portrait }
                        if rearConn.isVideoMirroringSupported {
                            rearConn.automaticallyAdjustsVideoMirroring = false
                            rearConn.isVideoMirrored = false
                        }
                        rearOutputAdded = true
                    }
                }

                // 双摄拍照输出（照片 ISP）：与系统相机同一套 Smart HDR / 多帧降噪 / Deep Fusion
                // 成像处理，解决「美颜关成片与系统相机不一致」（视频流抓帧是视频 ISP 单帧）。
                // MultiCamSession 允许多个 PhotoOutput（WWDC19 session 249）。
                let rearPhotoOutput = AVCapturePhotoOutput()
                rearPhotoOutput.maxPhotoQualityPrioritization = .quality
                rearPhotoOutput.isHighResolutionCaptureEnabled = true
                var rearPhotoAdded = false
                if session.canAddOutput(rearPhotoOutput) {
                    session.addOutputWithNoConnections(rearPhotoOutput)
                    let photoConn = AVCaptureConnection(inputPorts: frontVideoPorts, output: rearPhotoOutput)
                    if session.canAddConnection(photoConn) {
                        session.addConnection(photoConn)
                        if photoConn.isVideoOrientationSupported { photoConn.videoOrientation = .portrait }
                        if photoConn.isVideoMirroringSupported {
                            photoConn.automaticallyAdjustsVideoMirroring = false
                            photoConn.isVideoMirrored = false
                        }
                        rearPhotoAdded = true
                    }
                }

                let selfiePhotoOutput = AVCapturePhotoOutput()
                selfiePhotoOutput.maxPhotoQualityPrioritization = .quality
                selfiePhotoOutput.isHighResolutionCaptureEnabled = true
                var selfiePhotoAdded = false
                if session.canAddOutput(selfiePhotoOutput) {
                    session.addOutputWithNoConnections(selfiePhotoOutput)
                    let photoConn = AVCaptureConnection(inputPorts: backVideoPorts, output: selfiePhotoOutput)
                    if session.canAddConnection(photoConn) {
                        session.addConnection(photoConn)
                        if photoConn.isVideoOrientationSupported { photoConn.videoOrientation = .portrait }
                        // 镜像语义与自拍视频流一致：成片人像左右与预览相同
                        if photoConn.isVideoMirroringSupported {
                            photoConn.automaticallyAdjustsVideoMirroring = false
                            photoConn.isVideoMirrored = true
                        }
                        selfiePhotoAdded = true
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
                    // 按生效快照决定：需要美颜/滤镜时用 overlay，否则用硬件预览层
                    let needsBeauty = BeautyFilterManager.needsProcessing(self.effectiveBeautySnapshot())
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
                    if rearOutputAdded {
                        self.rearVideoDataOutput = rearDataOutput
                    }
                    if rearPhotoAdded && selfiePhotoAdded {
                        self.rearPhotoOutput = rearPhotoOutput
                        self.selfiePhotoOutput = selfiePhotoOutput
                        self.photoOutputsConfigured = true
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
                if rearOutputAdded {
                    rearDataOutput.setSampleBufferDelegate(self, queue: self.videoProcessingQueue)
                }
                print("[Photo] data outputs beauty=\(beautyOutputAdded) rear=\(rearOutputAdded)")

                os_log("[Startup] session.startRunning() start", log: startupLog, type: .info)
                session.startRunning()
                os_log("[Startup] session.startRunning() done", log: startupLog, type: .info)

            } catch {
                print("Camera setup failed: \(error)")
                os_log("[Startup] camera setup failed: %{public}@", log: startupLog, type: .error, String(describing: error))
                DispatchQueue.main.async {
                    self.cameraError = L10n.cameraSetupFailed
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
        guard !isRecording,
              let frontOutput = frontMovieOutput,
              let backOutput = backMovieOutput,
              !frontOutput.isRecording,
              !backOutput.isRecording else { return }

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
        // 毫秒级时间戳：连续快速录制时避免同秒文件名互相覆盖。
        let timestamp = Int(Date().timeIntervalSince1970 * 1000)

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
        // iOS 16/17 的 AVCaptureMovieFileOutput 没有真正的暂停 API，
        // 若无条件进入暂停态，画面仍在写入却显示已暂停。
        guard supportsPauseResume, isRecording, !isPaused else { return }
        if #available(iOS 18.0, *) {
            frontMovieOutput?.pauseRecording()
            backMovieOutput?.pauseRecording()
        } else {
            return
        }
        isPaused = true
        pauseStartDate = Date()
        recordingTimer?.invalidate()
    }

    func resumeRecording() {
        guard supportsPauseResume, isRecording, isPaused else { return }
        if #available(iOS 18.0, *) {
            frontMovieOutput?.resumeRecording()
            backMovieOutput?.resumeRecording()
        } else {
            return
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

    // MARK: - Dual Photo Capture

    /// 双摄拍照：取后置主画面与自拍画面的最近一帧，按当前布局合成为一张照片并保存到系统相册。
    /// 录制中也可触发：使用录制开始时的布局 / 镜像 / 水印快照，不触碰录像输出，不打断录像。
    /// 双摄拍照入口。主路径走照片 ISP（AVCapturePhotoOutput，Smart HDR / 多帧降噪，
    /// 与系统相机同一套成像处理）；照片输出不可用或配对失败时回退视频帧抓帧。
    func captureDualPhoto() {
        guard isCameraConfigured, !isCapturingPhoto, !isProcessing, !isCountingDown else { return }

        isCapturingPhoto = true
        photoFlash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            self?.photoFlash = false
        }

        let isPro = PurchaseManager.shared.isPro
        let snapshot = effectiveBeautySnapshot()
        // 基础人像美颜对所有用户生效（默认关闭，可在设置开启）；滤镜/精修/抠像等进阶效果已在
        // effectiveBeautySnapshot 中按 Pro 剥离，这里只看是否还有任何需要处理的效果。
        let applyEffects = BeautyFilterManager.needsProcessing(snapshot)
        let canvas = PhotoComposer.outputSize(for: settings.resolution)
        let layout = isRecording ? recordingLayout : currentLayout
        let swapped = isRecording ? recordingSwapped : isCamerasSwapped

        let watermark: CompositeBaker.Watermark?
        if isRecording {
            watermark = recordingShowWatermark
                ? CompositeBaker.Watermark(
                    text: recordingWatermarkText,
                    showTime: recordingShowTimeWatermark,
                    position: recordingWatermarkPosition,
                    startTime: recordingStartTime
                )
                : nil
        } else {
            watermark = showWatermark
                ? CompositeBaker.Watermark(
                    text: watermarkText,
                    showTime: showTimeWatermark,
                    position: watermarkPosition,
                    startTime: nil
                )
                : nil
        }

        let showBranding = !isPro
        let beauty = beautyFilterManager

        // 合成与保存两条拍照路径共用（主线程触发，内部 hop 到 videoProcessingQueue）
        let composeAndSave: (CVPixelBuffer, CVPixelBuffer) -> Void = { [weak self] rear, selfie in
            self?.renderAndSaveDualPhoto(rear: rear, selfie: selfie, canvas: canvas, layout: layout,
                                         swapped: swapped, applyEffects: applyEffects, snapshot: snapshot,
                                         beauty: beauty, watermark: watermark, showBranding: showBranding)
        }

        // 拍照主路径：照片 ISP 与系统相机同一套处理；失败/不可用回退视频帧
        if photoOutputsConfigured, let rearOutput = rearPhotoOutput, let selfieOutput = selfiePhotoOutput {
            captureViaPhotoISP(rearOutput: rearOutput, selfieOutput: selfieOutput,
                               then: composeAndSave,
                               fallback: { [weak self] in
                                   self?.captureFallbackFromVideoFrames(then: composeAndSave)
                               })
        } else {
            captureFallbackFromVideoFrames(then: composeAndSave)
        }
    }

    /// 回退路径：取两路最近视频帧（视频 ISP 单帧）走同一合成。
    private func captureFallbackFromVideoFrames(then: @escaping (CVPixelBuffer, CVPixelBuffer) -> Void) {
        let frames = photoFrameStore.snapshot()
        guard let rear = frames.rear, let selfie = frames.selfie else {
            print("[Photo] skipped: frame not ready (rear=\(frames.rear != nil) selfie=\(frames.selfie != nil))")
            isCapturingPhoto = false
            exportMessage = L10n.photoNotReady
            return
        }
        print("[Photo] capture start (video frames) rear=\(CVPixelBufferGetWidth(rear))x\(CVPixelBufferGetHeight(rear)) selfie=\(CVPixelBufferGetWidth(selfie))x\(CVPixelBufferGetHeight(selfie))")
        then(rear, selfie)
    }

    /// 照片 ISP 双拍：同时触发两路 PhotoOutput，两路都到达后交给 then；
    /// 任一路失败或 1.2s 内未齐，用最近视频帧补位（补不齐则走 fallback 报「画面未就绪」）。
    private func captureViaPhotoISP(
        rearOutput: AVCapturePhotoOutput,
        selfieOutput: AVCapturePhotoOutput,
        then: @escaping (CVPixelBuffer, CVPixelBuffer) -> Void,
        fallback: @escaping () -> Void
    ) {
        let pairStore = LatestFrameStore()
        photoCaptureGeneration += 1
        let generation = photoCaptureGeneration
        photoPairDelivered = false

        let adapterRear = PhotoCaptureAdapter { [weak self] buffer in
            guard let self = self else { return }
            if let buffer = buffer { pairStore.setRear(buffer) }
            DispatchQueue.main.async {
                self.finishPhotoPair(generation: generation, pairStore: pairStore,
                                     force: buffer == nil, then: then, fallback: fallback)
            }
        }
        let adapterSelfie = PhotoCaptureAdapter { [weak self] buffer in
            guard let self = self else { return }
            if let buffer = buffer { pairStore.setSelfie(buffer) }
            DispatchQueue.main.async {
                self.finishPhotoPair(generation: generation, pairStore: pairStore,
                                     force: buffer == nil, then: then, fallback: fallback)
            }
        }
        // AVCapturePhotoOutput 不持有 delegate：拍照期间必须强引用适配器，投递完成后释放
        photoCaptureAdapters = [adapterRear, adapterSelfie]

        rearOutput.capturePhoto(with: Self.makePhotoSettings(for: rearOutput), delegate: adapterRear)
        selfieOutput.capturePhoto(with: Self.makePhotoSettings(for: selfieOutput), delegate: adapterSelfie)
        print("[Photo] photo-ISP capture triggered generation=\(generation)")

        // 超时兜底：个别机型照片回调偶发不来，用视频帧补位保证拍照总能出图
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.finishPhotoPair(generation: generation, pairStore: pairStore,
                                  force: true, then: then, fallback: fallback)
        }
    }

    /// 与系统相机同款的拍照设置：默认编码 + 质量优先（Smart HDR / Deep Fusion 全开）
    private static func makePhotoSettings(for output: AVCapturePhotoOutput) -> AVCapturePhotoSettings {
        let settings = AVCapturePhotoSettings()
        settings.flashMode = .off
        // QualityPrioritization 不是 Comparable（iOS 26 SDK），用 rawValue 比较
        if output.maxPhotoQualityPrioritization.rawValue >= AVCapturePhotoOutput.QualityPrioritization.quality.rawValue {
            settings.photoQualityPrioritization = .quality
        }
        return settings
    }

    /// 照片配对投递：两路齐（或 force 时用视频帧补位）后恰好投递一次。
    private func finishPhotoPair(
        generation: Int,
        pairStore: LatestFrameStore,
        force: Bool,
        then: @escaping (CVPixelBuffer, CVPixelBuffer) -> Void,
        fallback: @escaping () -> Void
    ) {
        guard generation == photoCaptureGeneration, !photoPairDelivered else { return }
        let photoFrames = pairStore.snapshot()
        var rear = photoFrames.rear
        var selfie = photoFrames.selfie
        if rear == nil || selfie == nil {
            guard force else { return }
            let videoFrames = photoFrameStore.snapshot()
            if rear == nil { rear = videoFrames.rear }
            if selfie == nil { selfie = videoFrames.selfie }
        }
        guard let rear = rear, let selfie = selfie else {
            photoPairDelivered = true
            photoCaptureAdapters = []
            print("[Photo] photo-ISP failed and no video fallback frames")
            fallback()
            return
        }
        photoPairDelivered = true
        photoCaptureAdapters = []
        print("[Photo] photo-ISP pair ready rear=\(CVPixelBufferGetWidth(rear))x\(CVPixelBufferGetHeight(rear)) selfie=\(CVPixelBufferGetWidth(selfie))x\(CVPixelBufferGetHeight(selfie))")
        then(rear, selfie)
    }

    /// 合成与保存（美颜开/关共用）：videoProcessingQueue 上渲染双摄合成图，
    /// 成功后写本地 JPEG 副本并保存到系统相册。
    private func renderAndSaveDualPhoto(
        rear: CVPixelBuffer,
        selfie: CVPixelBuffer,
        canvas: CGSize,
        layout: RecordingLayout,
        swapped: Bool,
        applyEffects: Bool,
        snapshot: BeautyFilterManager.Settings,
        beauty: BeautyFilterManager,
        watermark: CompositeBaker.Watermark?,
        showBranding: Bool
    ) {
        videoProcessingQueue.async { [weak self] in
            let cgImage = PhotoComposer.renderPhoto(
                rear: rear,
                selfie: selfie,
                layout: layout,
                swapped: swapped,
                canvas: canvas,
                applyEffects: applyEffects,
                beautySettings: snapshot,
                beauty: beauty,
                watermark: watermark,
                showBranding: showBranding
            )
            guard let cgImage = cgImage else {
                print("[Photo] render failed")
                DispatchQueue.main.async {
                    self?.isCapturingPhoto = false
                    self?.exportMessage = L10n.photoFailed
                }
                return
            }
            // Keep an in-app JPEG copy so the photo shows up in the in-app album
            // even if writing to the system photo library is denied or fails.
            let jpegData = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.92)
            print("[Photo] rendered \(cgImage.width)x\(cgImage.height) localJpeg=\(jpegData?.count ?? 0) bytes")
            if let jpegData = jpegData {
                DispatchQueue.main.async {
                    if let record = PhotoStorageManager.shared.registerPhoto(jpegData: jpegData) {
                        print("[Photo] saved local copy: \(record.fileName)")
                    } else {
                        print("[Photo] failed to save local copy")
                    }
                }
            }
            PhotoComposer.saveToPhotoLibrary(cgImage) { result in
                switch result {
                case .success:
                    print("[Photo] saved to system photo library")
                case .failure(let error):
                    print("[Photo] system photo library save failed: \(error)")
                }
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.isCapturingPhoto = false
                    switch result {
                    case .success:
                        self.showPhotoToast(L10n.photoSaved)
                    case .failure(let error as PhotoComposer.SaveError) where error == .permissionDenied:
                        self.exportMessage = L10n.saveToAlbumPermissionDenied
                    case .failure:
                        self.exportMessage = L10n.photoFailed
                    }
                }
            }
        }
    }

    private func showPhotoToast(_ message: String) {
        photoToastWorkItem?.cancel()
        photoToastMessage = message
        let work = DispatchWorkItem { [weak self] in
            self?.photoToastMessage = nil
        }
        photoToastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    func syncBeautySettings() {
        // 实时预览与导出烘焙共用同一份生效快照（非 Pro 已剥离进阶效果，见 effectiveBeautySnapshot）。
        let snapshot = effectiveBeautySnapshot()
        beautyFilterManager.updateSettings(snapshot)
        persistBeautySettings()
        // Toggle between hardware preview layer and beauty overlay based on settings
        let needsBeauty = BeautyFilterManager.needsProcessing(snapshot)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.pipCameraPreviewLayer?.isHidden = needsBeauty
            self.beautyOverlayLayer?.isHidden = !needsBeauty
        }
    }

    /// 实际生效的美颜设置快照（预览与导出共用）。
    /// 基础人像美颜（脸部分区磨皮 + 美白/调色）对全部用户开放（默认关闭，可在设置开启）；
    /// 滤镜风格、局部精修、虚拟背景仍为 Pro 能力，未解锁时在此统一剥离，
    /// 避免「预览有、导出没有」或「Pro 过期后仍免费使用」的不一致。
    /// 注意：仅清洗生效快照，原始字段仍由 persistBeautySettings 原样持久化。
    func effectiveBeautySnapshot() -> BeautyFilterManager.Settings {
        var s = beautySnapshotForBake()
        guard !PurchaseManager.shared.isPro else { return s }
        s.filterStyleID = FilterStyle.original.rawValue
        s.lipTintEnabled = false
        s.backgroundMode = .off
        return s
    }

    /// 当前美颜/滤镜/背景设置的快照，供录制后烘片（EffectBaker）使用。
    func beautySnapshotForBake() -> BeautyFilterManager.Settings {
        let style = FilterStyle(rawValue: filterStyleID) ?? .original
        return BeautyFilterManager.Settings(
            beautyEnabled: beautyEnabled,
            beautyIntensity: beautyIntensity,
            filterStyleID: style.rawValue,
            lipTintEnabled: lipTintEnabled,
            retouchIntensity: retouchIntensity,
            backgroundMode: backgroundMode
        )
    }

    func switchLayout() {
        guard !isRecording else { return }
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

        // Refresh visibility based on current effective beauty settings
        let needsBeauty = BeautyFilterManager.needsProcessing(effectiveBeautySnapshot())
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
        guard !isRecording else { return }
        let backCam = self.backCamera
        let frontCam = self.frontCamera
        let frontOutput = self.frontMovieOutput
        let backOutput = self.backMovieOutput
        let currentSettings = self.settings
        let session = self.multiCamSession
        sessionQueue.async {
            session?.beginConfiguration()
            Self.applyCameraSettings(currentSettings, to: backCam)
            Self.applyCameraSettings(currentSettings, to: frontCam)
            Self.applyMovieOutputSettings(currentSettings, frontOutput: frontOutput, backOutput: backOutput)
            session?.commitConfiguration()
        }
    }

    nonisolated private static func applyCameraSettings(_ settings: RecordingSettings, to device: AVCaptureDevice?) {
        guard let device = device else { return }

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            // Resolution + frame rate: select a matching multi-cam capable format.
            if let format = selectVideoFormat(for: device, resolution: settings.resolution, frameRate: settings.frameRate) {
                applyVideoFormat(format, to: device, frameRate: settings.frameRate)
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

    /// Running zoom factor. Only touched on `sessionQueue` so pinch updates,
    /// zoomEnd and cleanUp never race each other.
    private var currentZoomFactor: CGFloat = 1.0

    /// Clamp a requested zoom factor into the device-supported range [1, max].
    /// Pure helper so the clamping rule can be unit-tested without a camera.
    nonisolated static func clampZoom(_ value: CGFloat, max maxZoom: CGFloat) -> CGFloat {
        let upper = max(1.0, maxZoom)
        guard value.isFinite else { return 1.0 }
        return max(1.0, min(value, upper))
    }

    /// Zoom the main (back) camera by a given multiplier relative to the current zoom.
    func zoom(factor: CGFloat) {
        guard let device = physicalBackCamera ?? frontCamera else { return }
        guard factor.isFinite, factor > 0 else { return }
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                let maxZoom: CGFloat = min(device.activeFormat.videoMaxZoomFactor, 10.0)
                // Base on the factor we last applied (tracked here on sessionQueue),
                // not on a main-thread snapshot, so rapid pinch events don't compound.
                let newFactor = Self.clampZoom(self.currentZoomFactor * factor, max: maxZoom)
                device.videoZoomFactor = newFactor
                self.currentZoomFactor = newFactor
                device.unlockForConfiguration()
            } catch {
                print("Failed to zoom: \(error)")
            }
        }
    }

    /// Call when pinch gesture ends. The final zoom level is already stored on
    /// `sessionQueue` by `zoom(factor:)`, so nothing needs to be read from the
    /// device on the main thread here.
    func zoomEnd() {}

    func cleanUp() {
        if isRecording {
            stopRecording()
        }
        stopRecordingTimer()
        cancelCountdown()

        // Remove notification observers
        NotificationCenter.default.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
        lifecycleObserversRegistered = false
        pendingPermissionRequest = nil

        let session = multiCamSession
        let sessionQueue = self.sessionQueue
        sessionQueue.async {
            session?.stopRunning()
            self.currentZoomFactor = 1.0
        }

        beautyVideoDataOutput?.setSampleBufferDelegate(nil, queue: nil)
        rearVideoDataOutput?.setSampleBufferDelegate(nil, queue: nil)
        photoFrameStore.clear()
        photoToastWorkItem?.cancel()
        photoToastWorkItem = nil
        photoToastMessage = nil
        // Drop stale face/anchor/segmentation state so a restarted session does
        // not reuse the previous camera's mask or landmarks.
        videoProcessingQueue.async {
            self.beautyFilterManager.resetFaceTracking()
        }
        frontPreviewLayer?.removeFromSuperlayer()
        backPreviewLayer?.removeFromSuperlayer()
        pipCameraPreviewLayer?.removeFromSuperlayer()
        physicalFrontPreviewLayer?.removeFromSuperlayer()
        beautyOverlayLayer?.removeFromSuperlayer()

        // Turn off torch before releasing camera references
        if let camera = physicalBackCamera, camera.hasTorch, camera.torchMode != .off {
            do {
                try camera.lockForConfiguration()
                camera.torchMode = .off
                camera.unlockForConfiguration()
            } catch {
                print("Failed to turn off torch: \(error)")
            }
        }

        multiCamSession = nil
        frontMovieOutput = nil
        backMovieOutput = nil
        frontInput = nil
        backInput = nil
        audioInput = nil
        frontCamera = nil
        backCamera = nil
        physicalBackCamera = nil
        frontPreviewLayer = nil
        backPreviewLayer = nil
        pipCameraPreviewLayer = nil
        physicalFrontPreviewLayer = nil
        beautyOverlayLayer = nil
        beautyVideoDataOutput = nil
        rearVideoDataOutput = nil
        mainPreviewViewRef = nil
        pipPreviewViewRef = nil

        // Reset recording/session state so a restart does not inherit stale values.
        isRecording = false
        isPaused = false
        recordingDuration = 0
        startTime = nil
        pauseStartDate = nil
        pausedAccumulated = 0
        wasRecordingBeforeBackground = false
        pendingRecordingCount = 0
        completedRecordingURLs = []
        frontVideoURL = nil
        backVideoURL = nil
        recordingStartTime = nil
        recordingShowWatermark = false
        isCameraConfigured = false
        isReady = false
        isCapturingPhoto = false
        photoFlash = false
        flashEnabled = false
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
            if supportsPauseResume {
                wasRecordingBeforeBackground = true
                pauseRecording()
            } else {
                // iOS 16/17 无法真正暂停，进入后台时直接结束录制，避免后台继续写入。
                stopRecording()
            }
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
        // AVFoundation 有时在 error 非空的同时通过 userInfo 标记文件已成功写完
        // （AVErrorRecordingSuccessfullyFinishedKey），此时文件仍然可用。
        let nsError = error as NSError?
        let finishedSuccessfully = nsError?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        let effectiveError: Error? = finishedSuccessfully ? nil : error

        if let effectiveError = effectiveError {
            print("Recording error: \(effectiveError)")
        }

        Task { @MainActor in
            // Always decrement, even on error — otherwise pendingRecordingCount
            // never reaches zero and the video is silently lost forever.
            if effectiveError == nil {
                self.completedRecordingURLs.append(outputFileURL)
            } else {
                // 失败的 mov 不能参与成片，删除以免残留垃圾文件。
                try? FileManager.default.removeItem(at: outputFileURL)
            }
            if self.pendingRecordingCount > 0 {
                self.pendingRecordingCount -= 1
            }

            if self.pendingRecordingCount <= 0 {
                if let effectiveError = effectiveError {
                    print("Recording failed: \(effectiveError)")
                    self.cameraError = L10n.recordingFailed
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

        // Identify front and back URLs.
        // front_ = rear/main camera (no beauty). back_ = selfie camera (beauty/filter/background live on this one).
        let rearURL = urls.first { $0.lastPathComponent.hasPrefix("front_") }
        let selfieURL = urls.first { $0.lastPathComponent.hasPrefix("back_") }

        guard rearURL != nil || selfieURL != nil else {
            isProcessing = false
            return
        }

        isProcessing = true
        processingProgress = 0

        enqueueExport { [weak self] in
            guard let self = self else { return }
            defer {
                self.processingProgress = 1.0
                self.isProcessing = false
            }
            await self.runPostRecordingPipeline(rearURL: rearURL, selfieURL: selfieURL, settings: currentSettings, layout: layout)
        }
    }

    /// Sequential post-recording flow:
    /// 1. (Optional) transcribe selfie audio on-device → caption segments
    /// 2. (Optional) bake beauty/filter/background(+captions) into the selfie video
    /// 3. Save rear / selfie and generate composite as configured, using the baked selfie where produced.
    private func runPostRecordingPipeline(
        rearURL: URL?,
        selfieURL: URL?,
        settings currentSettings: RecordingSettings,
        layout: RecordingLayout
    ) async {
        let snapshot = effectiveBeautySnapshot()
        let pro = PurchaseManager.shared.isPro
        // 基础人像美颜对所有用户烘入（开启与否跟随用户设置）；滤镜/精修/抠像等进阶项已由
        // effectiveBeautySnapshot 按 Pro 剥离；字幕保持仅 Pro。
        let effectsOn = BeautyFilterManager.needsProcessing(snapshot)
        let wantCaptions = captionsEnabled && pro

        let compositeOn = currentSettings.saveCompositeVideo && rearURL != nil && selfieURL != nil
        let saveRearIndividual = currentSettings.saveFrontVideo && rearURL != nil
        let saveSelfieIndividual = currentSettings.saveBackVideo && selfieURL != nil
        let needCaptions = wantCaptions && (compositeOn || saveSelfieIndividual)

        // 各阶段共享的可变状态。
        final class Box {
            var captionSegments: [CaptionSegment] = []
            var bakedSelfie: URL?       // 独立自拍导出用的烘片（仅在需要时产生）
            var selfieForExport: URL?   // 独立自拍导出的最终来源（烘片或原始）
            /// 已登记进本地影集的成片，清理时绝不能删除。
            var keptURLs: Set<URL> = []
            /// 已生成但只作中间用途的文件（如 dualAspect 裁切后的源文件），清理时按需删除。
            var disposableURLs: Set<URL> = []
        }
        let box = Box()
        box.selfieForExport = selfieURL

        // 阶段列表：串行执行，进度均分。
        var stages: [() async -> Void] = []

        // Stage A: 端侧转写（合成与独立自拍共用，仅做一次）。
        if needCaptions, let raw = selfieURL {
            stages.append { [weak self] in
                guard let self = self else { return }
                do {
                    box.captionSegments = try await CaptionManager.shared.transcribe(
                        audioFileURL: raw, language: self.captionLanguage)
                } catch {
                    print("Caption transcribe failed: \(error.localizedDescription)")
                    box.captionSegments = []
                }
            }
        }

        // Stage B: 独立自拍导出。需要效果/字幕时单独烘一份（这是「个人文件」这一次编码，
        // 与合成成片的编码彼此独立，互不复用中间产物）。
        if saveSelfieIndividual, let raw = selfieURL {
            stages.append { [weak self] in
                guard let self = self else { return }
                let segs = box.captionSegments
                if effectsOn || !segs.isEmpty {
                    let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    let timestamp = Int(Date().timeIntervalSince1970 * 1000)
                    let bakedURL = documentsPath.appendingPathComponent("beauty_selfie_\(timestamp).mp4")
                    do {
                        _ = try await EffectBaker.bake(
                            inputURL: raw,
                            settings: snapshot,
                            captions: segs,
                            outputURL: bakedURL,
                            progress: { [weak self] p in
                                Task { @MainActor in self?.reportExportProgress(local: p) }
                            }
                        )
                        box.bakedSelfie = bakedURL
                        box.selfieForExport = bakedURL
                    } catch {
                        print("Effect bake failed: \(error.localizedDescription)")
                        // 烘片失败会退回未加特效的原片，必须让用户知道，
                        // 否则只会以为「美颜没生效」
                        box.selfieForExport = raw
                        Task { @MainActor in self.exportMessage = L10n.effectBakeFailed }
                    }
                }
                let src = box.selfieForExport ?? raw
                if currentSettings.enableDualAspectRatio {
                    let saved = await self.processAndSaveAsync(url: src)
                    if saved.contains(src) {
                        box.keptURLs.insert(src)
                    } else {
                        box.keptURLs.formUnion(saved)
                        box.disposableURLs.insert(src)
                    }
                } else {
                    self.saveToAlbum(url: src)
                    box.keptURLs.insert(src)
                }
            }
        }

        // Stage C: 后置主画面单独导出。
        if saveRearIndividual, let url = rearURL {
            stages.append { [weak self] in
                if currentSettings.enableDualAspectRatio {
                    let saved = await self?.processAndSaveAsync(url: url) ?? []
                    if saved.contains(url) {
                        box.keptURLs.insert(url)
                    } else {
                        box.keptURLs.formUnion(saved)
                        box.disposableURLs.insert(url)
                    }
                } else {
                    self?.saveToAlbum(url: url)
                    box.keptURLs.insert(url)
                }
            }
        }

        // Stage D: 合成成片 —— 单次编码：主画面 + 人像 + 美颜/滤镜/抠像 + 字幕 + 水印，
        // 一并烘进一个 AVAssetWriter 会话（人像直接从原始自拍读取，不再先烘后合成）。
        if compositeOn, let rURL = rearURL, let sURL = selfieURL {
            stages.append { [weak self] in
                guard let self = self else { return }
                await self.exportCompositeUnified(
                    mainURL: rURL,
                    overlayRawURL: sURL,
                    layout: layout,
                    snapshot: snapshot,
                    effectsOn: effectsOn,
                    captions: box.captionSegments,
                    existingBakedSelfie: box.bakedSelfie,
                    pro: pro,
                    resolution: currentSettings.resolution
                )
            }
        }

        let total = Double(max(stages.count, 1))
        for (index, stage) in stages.enumerated() {
            let base = Double(index) / total
            let weight = 1.0 / total
            exportProgressBase = base
            exportProgressWeight = weight
            await stage()
            processingProgress = min(1.0, base + weight)
        }

        // Cleanup：删除未作为成片登记的中间/原始文件。
        // 说明：saveToAlbum 会把对应文件登记进本地影集（Documents 引用），必须保留；
        // 合成成片由 exportCompositeUnified 写到独立文件并自行登记，不在这里处理。
        let fm = FileManager.default
        var removable = box.disposableURLs
        // 原始后置：未单独保存 → 删除（合成只读不存）。
        if !saveRearIndividual, let url = rearURL {
            removable.insert(url)
        }
        // 原始自拍：未登记为成片 → 删除。
        if let raw = selfieURL, !box.keptURLs.contains(raw) {
            removable.insert(raw)
        }
        // 烘出的自拍：未登记为成片 → 删除（如仅作 dualAspect 裁切源或合成中间片）。
        if let baked = box.bakedSelfie, !box.keptURLs.contains(baked) {
            removable.insert(baked)
        }
        // 已登记为成片的文件一律不删。
        removable.subtract(box.keptURLs)
        for url in removable where fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
        }
    }

    /// 单次编码合成成片：把主画面、人像、美颜/滤镜/抠像、字幕、水印一并烘进一个 AVAssetWriter 会话。
    /// 失败时回退到旧的「先烘/复用烘片 + VideoCompositor 多趟合成」，保证成片不丢。
    private func exportCompositeUnified(
        mainURL: URL,
        overlayRawURL: URL,
        layout: RecordingLayout,
        snapshot: BeautyFilterManager.Settings,
        effectsOn: Bool,
        captions: [CaptionSegment],
        existingBakedSelfie: URL?,
        pro: Bool,
        resolution: VideoResolution
    ) async {
        let bakerLayout: CompositeBaker.Layout
        switch layout {
        case .pictureInPicture:     bakerLayout = .pictureInPicture
        case .splitScreen:          bakerLayout = .splitHorizontal
        case .splitScreenVertical:  bakerLayout = .splitVertical
        }

        let outputSize = compositeOutputSize(for: resolution)
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let timestamp = Int(Date().timeIntervalSince1970 * 1000)
        let outputURL = documentsPath.appendingPathComponent("composite_\(timestamp).mp4")

        let watermark: CompositeBaker.Watermark? = recordingShowWatermark
            ? CompositeBaker.Watermark(
                text: recordingWatermarkText,
                showTime: recordingShowTimeWatermark,
                position: recordingWatermarkPosition,
                startTime: recordingStartTime
            )
            : nil
        let showBranding = !pro

        do {
            _ = try await CompositeBaker.compose(
                mainURL: mainURL,
                overlayURL: overlayRawURL,
                layout: bakerLayout,
                outputSize: outputSize,
                settings: snapshot,
                applyEffects: effectsOn,
                captions: captions,
                watermark: watermark,
                showBranding: showBranding,
                outputURL: outputURL,
                progress: { [weak self] p in
                    Task { @MainActor in self?.reportExportProgress(local: p) }
                }
            )
            saveToAlbum(url: outputURL)
            return
        } catch {
            print("Unified composite failed, falling back: \(error.localizedDescription)")
            try? FileManager.default.removeItem(at: outputURL)
        }

        // 回退：旧的多次编码路径
        await generateCompositeFallback(
            mainURL: mainURL,
            overlayRawURL: overlayRawURL,
            layout: layout,
            snapshot: snapshot,
            effectsOn: effectsOn,
            captions: captions,
            existingBakedSelfie: existingBakedSelfie,
            resolution: resolution
        )
    }

    /// 旧式回退合成：确定人像源（复用已烘片 / 现场烘 / 原始），再用 VideoCompositor 合成并按需叠水印。
    /// 仅作为 CompositeBaker 失败时的兜底，运行频率极低。
    private func generateCompositeFallback(
        mainURL: URL,
        overlayRawURL: URL,
        layout: RecordingLayout,
        snapshot: BeautyFilterManager.Settings,
        effectsOn: Bool,
        captions: [CaptionSegment],
        existingBakedSelfie: URL?,
        resolution: VideoResolution
    ) async {
        var overlaySource = overlayRawURL
        var tempBaked: URL? = nil
        if let baked = existingBakedSelfie {
            overlaySource = baked
        } else if effectsOn || !captions.isEmpty {
            let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let timestamp = Int(Date().timeIntervalSince1970 * 1000)
            let bakedURL = documentsPath.appendingPathComponent("beauty_selfie_fb_\(timestamp).mp4")
            do {
                _ = try await EffectBaker.bake(
                    inputURL: overlayRawURL,
                    settings: snapshot,
                    captions: captions,
                    outputURL: bakedURL,
                    progress: { _ in }
                )
                overlaySource = bakedURL
                tempBaked = bakedURL
            } catch {
                print("Fallback bake failed: \(error.localizedDescription)")
                try? FileManager.default.removeItem(at: bakedURL)
                // 合成会直接用未加特效的原片，提示用户成片里没有美颜/字幕
                exportMessage = L10n.effectBakeFailed
            }
        }

        let compositorLayout: VideoCompositor.CompositeLayout
        switch layout {
        case .pictureInPicture:     compositorLayout = .pictureInPicture
        case .splitScreen:          compositorLayout = .splitHorizontal
        case .splitScreenVertical:  compositorLayout = .splitVertical
        }
        let outputSize = compositeOutputSize(for: resolution)

        do {
            let compositor = VideoCompositor()
            let compositeURL = try await compositor.compose(
                frontURL: mainURL,          // "front" role = 主画面（铺满/底图）
                backURL: overlaySource,     // "back" role = 人像（小窗/分屏）
                layout: compositorLayout,
                outputSize: outputSize,
                progressHandler: { [weak self] progress in
                    Task { @MainActor in self?.reportExportProgress(local: progress * 0.8) }
                }
            )

            let finalURL: URL
            if recordingShowWatermark {
                do {
                    finalURL = try await applyWatermarkToVideo(
                        inputURL: compositeURL,
                        progressHandler: { [weak self] progress in
                            Task { @MainActor in self?.reportExportProgress(local: 0.8 + progress * 0.2) }
                        }
                    )
                    try? FileManager.default.removeItem(at: compositeURL)
                } catch {
                    // 叠水印失败时清理未登记的无水印中间合成文件。
                    try? FileManager.default.removeItem(at: compositeURL)
                    throw error
                }
            } else {
                finalURL = compositeURL
            }
            saveToAlbum(url: finalURL)
        } catch {
            print("Fallback composite generation error: \(error)")
        }

        if let t = tempBaked {
            try? FileManager.default.removeItem(at: t)
        }
    }

    /// Apply watermark to a video file
    private func applyWatermarkToVideo(inputURL: URL, progressHandler: @escaping (Double) -> Void) async throws -> URL {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("watermarked_\(Int(Date().timeIntervalSince1970 * 1000))_\(UUID().uuidString.prefix(8)).mp4")

        do {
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
                        try? FileManager.default.removeItem(at: outputURL)
                        continuation.resume(throwing: error)
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

    /// Calculate output size for composite video based on recording-time resolution setting
    private func compositeOutputSize(for resolution: VideoResolution) -> CGSize {
        switch resolution {
        case .r4K:
            return CGSize(width: 2160, height: 3840)
        case .r2_7K:
            return CGSize(width: 1440, height: 2560)
        case .r1080P:
            return CGSize(width: 1080, height: 1920)
        }
    }

    /// 返回最终已保存的文件列表（dualAspect 成功时为裁切产物；失败回退保存原文件）。
    private func processAndSaveAsync(url: URL) async -> [URL] {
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
            return results
        } catch {
            print("Processing error: \(error)")
            // Fallback: save original
            saveToAlbum(url: url)
            return [url]
        }
    }

    private func saveToAlbum(url: URL) {
        // Register in local gallery（后台计算时长/缩略图，避免阻塞主线程）
        Task { @MainActor in
            await VideoStorageManager.shared.registerVideoAsync(url: url)
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in
                    self?.exportMessage = L10n.saveToAlbumPermissionDenied
                }
                return
            }

            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                if let error = error {
                    print("Save error: \(error)")
                    Task { @MainActor in
                        self?.exportMessage = L10n.exportFailed
                    }
                } else if success {
                    print("Video saved: \(url.lastPathComponent)")
                } else {
                    Task { @MainActor in
                        self?.exportMessage = L10n.exportFailed
                    }
                }
            }
        }
    }
}

// MARK: - Beauty Filter Real-time Preview

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // 拍照帧缓存：后置主画面 / 自拍画面各留最近一帧，与美颜是否开启无关。
        // 只取视频端口，避免音频等端口混入时拿到 unspecified 导致整路帧被丢弃。
        let sourcePosition = connection.inputPorts.first(where: { $0.mediaType == .video })?.sourceDevicePosition ?? .unspecified
        if sourcePosition == .back {
            photoFrameStore.setRear(pixelBuffer)
            return
        } else if sourcePosition == .front {
            photoFrameStore.setSelfie(pixelBuffer)
        } else {
            return
        }

        // Fast path: no beauty/filter/retouch/background active - hardware preview layer
        // handles rendering, skip all processing.
        let settings = beautyFilterManager.currentSettings()
        if !BeautyFilterManager.needsProcessing(settings) {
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

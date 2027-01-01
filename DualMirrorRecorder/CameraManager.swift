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

/// 取景页拍摄模式：录像（默认）/ 拍照。拍照模式下主快门 = 白色拍照键，录像模式下 = 红色录制键。
enum ShootingMode: String {
    case video
    case photo
}

enum CaptureMode: String {
    case dual
    case single

    var displayName: String {
        switch self {
        case .dual: return L10n.modeDual
        case .single: return L10n.modeSingle
        }
    }
}

/// Rear lens choice in single-camera mode. `double` uses a 2x crop so it works
/// on every iPhone; `telephoto` is only offered on models with a dedicated
/// telephoto lens (3×/5×, derived from the virtual device's switch-over points).
enum SingleLens: String, CaseIterable {
    case ultraWide = "0.5"
    case wide = "1"
    case double = "2"
    case telephoto = "tele"

    var displayFactor: CGFloat {
        switch self {
        case .ultraWide: return 0.5
        case .wide: return 1
        case .double: return 2
        case .telephoto: return 5
        }
    }

    var displayLabel: String { Self.label(for: self, telephotoFactor: displayFactor) }

    static func label(for lens: SingleLens, telephotoFactor: CGFloat) -> String {
        let factor = lens == .telephoto ? telephotoFactor : lens.displayFactor
        if abs(factor - factor.rounded()) < 0.05 {
            return "\(Int(factor.rounded()))×"
        }
        return String(format: "%.1f×", factor)
    }

    static func availableBackLenses() -> [SingleLens] {
        var lenses: [SingleLens] = []
        let back = CameraManager.singleBackDevice()
        if back != nil,
           AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil {
            lenses.append(.ultraWide)
        }
        lenses.append(.wide)
        lenses.append(.double)
        if let camera = back,
           CameraManager.telephotoDisplayFactor(for: camera) != nil {
            lenses.append(.telephoto)
        }
        return lenses
    }
}

enum FlashMode: String, CaseIterable {
    case off
    case auto
    case on

    var next: FlashMode {
        switch self {
        case .off: return .auto
        case .auto: return .on
        case .on: return .off
        }
    }

    var iconName: String {
        switch self {
        case .off: return "bolt.slash.fill"
        case .auto: return "bolt.badge.automatic.fill"
        case .on: return "bolt.fill"
        }
    }

    var isActive: Bool { self != .off }

    var photoFlashMode: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .auto: return .auto
        case .on: return .on
        }
    }
}

/// Thread-safe flag telling the nonisolated sample-buffer callback whether the
/// active session is single-camera mode (where both camera positions need the
/// beauty pipeline, not just the selfie side).
final class SingleModeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false

    func setEnabled(_ value: Bool) {
        lock.lock(); enabled = value; lock.unlock()
    }

    func isEnabled() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return enabled
    }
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
    private let onPhoto: (CVPixelBuffer?, Data?) -> Void

    init(onPhoto: @escaping (CVPixelBuffer?, Data?) -> Void) {
        self.onPhoto = onPhoto
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else {
            onPhoto(nil, nil)
            return
        }
        let buffer = Self.processedBuffer(from: data, photo: photo)
        onPhoto(buffer, data)
    }

    /// 取照片 ISP 处理后的像素。统一走 fileDataRepresentation 并应用 EXIF 方向变换：
    /// photo.pixelBuffer 的方向/镜像语义随系统版本漂移（部分版本不带连接的
    /// videoOrientation / isVideoMirrored），直接透传会与预览不一致——用户报的
    /// 「自拍成片方向不匹配」。编码文件的 EXIF 语义与相册显示一致，
    /// kCGImageSourceCreateThumbnailWithTransform 把旋转+镜像一次性应用到位，
    /// 输出恒为「竖直向上 + 与预览同镜像」，前后置/美颜开关共用同一条确定路径。
    private static func processedBuffer(from data: Data, photo: AVCapturePhoto) -> CVPixelBuffer? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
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
    @Published var flashMode: FlashMode = .off
    @Published var exposureBias: Float = 0
    @Published var isFocusExposureLocked = false
    @Published var showExposureControl = false
    @Published var showGridLines = false
    @Published var showLevel = false
    @Published var mirrorFrontCamera = true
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
    @Published var captureMode: CaptureMode = .dual
    /// 录像 / 拍照模式（默认录像；持久化，重启后恢复）
    @Published var shootingMode: ShootingMode = .video
    /// 当前单摄会话是否运行在拍照专用格式上（4:3 12MP、无录像防抖裁剪）
    @Published private(set) var singlePhotoSessionActive = false
    @Published var singleCameraPosition: CameraPosition = .back
    @Published var singleLens: SingleLens = .wide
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
    /// 双摄画中画自拍小窗相框（PiPFrameStyle.rawValue），默认经典（现状样式）
    @Published var pipFrameID: String = PiPFrameStyle.classic.rawValue
    /// 相框描边颜色（PiPFrameColor.rawValue），仅对带边框的款式生效
    @Published var pipFrameColorID: String = PiPFrameColor.original.rawValue
    /// 局部精修：build 32 起只剩唇色（亮眼/美牙实测无收益，见 BeautyFilterManager.Settings 删减记录）
    @Published var lipTintEnabled = false
    @Published var retouchIntensity: Float = 0.5
    /// 是否录制后生成并烧入实时字幕（Pro，端侧语音识别）
    @Published var captionsEnabled = false
    /// 字幕识别语言
    @Published var captionLanguage: CaptionLanguage = .auto
    /// 录制中屏幕实时字幕（流式端侧识别的当前 partial 文本；非录制时为 nil）
    @Published var liveCaptionText: String?

    /// Whether any beauty/filter/retouch capability is active (drives overlay visibility).
    var isBeautyActive: Bool {
        let style = FilterStyle(rawValue: filterStyleID) ?? .original
        return beautyEnabled || style != .original || lipTintEnabled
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

    /// Mode switch is only allowed while idle so the active session can be rebuilt safely.
    var canSwitchCaptureMode: Bool {
        !isRecording && !isCountingDown && !isProcessing && !isCapturingPhoto
    }

    /// 录像 / 拍照模式切换只在空闲态允许（录制中锁定）。
    var canSwitchShootingMode: Bool {
        !isRecording && !isCountingDown && !isProcessing && !isCapturingPhoto
    }

    func setShootingMode(_ mode: ShootingMode) {
        guard mode != shootingMode, canSwitchShootingMode else { return }
        shootingMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "shootingMode")
        // 单摄后置在拍照模式使用 4:3 拍照专用格式，录像模式回到录像格式：切模式时重建会话
        if captureMode == .single, singleCameraPosition == .back, isCameraConfigured, mainPreviewViewRef != nil {
            rebuildActiveCameraSession()
        }
    }

    var isSingleMode: Bool {
        captureMode == .single
    }

    /// Front-facing single-camera capture has no flash or torch.
    var canUseFlash: Bool {
        if captureMode == .single {
            guard singleCameraPosition == .back else { return false }
            guard let camera = singleCamera else { return true }
            return camera.hasTorch || camera.hasFlash
        }
        return true
    }

    private(set) lazy var availableSingleLenses: [SingleLens] = SingleLens.availableBackLenses()

    private(set) lazy var singleTelephotoFactor: CGFloat = {
        guard let camera = Self.singleBackDevice() else { return 5.0 }
        return Self.telephotoDisplayFactor(for: camera) ?? 5.0
    }()

    func singleLensLabel(_ lens: SingleLens) -> String {
        SingleLens.label(for: lens, telephotoFactor: singleTelephotoFactor)
    }

    var shouldShowSingleLensSelector: Bool {
        captureMode == .single && singleCameraPosition == .back && availableSingleLenses.count > 1
    }

    var canSwitchSingleLens: Bool {
        isSingleMode && singleCameraPosition == .back && isCameraConfigured && !isConfiguringSession
            && !isRecording && !isProcessing && !isCountingDown && !isCapturingPhoto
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

    // Single-camera mode uses one standard AVCaptureSession with one active lens.
    private var singleSession: AVCaptureSession?
    private var singleCamera: AVCaptureDevice?
    private var singleInput: AVCaptureDeviceInput?
    private var singleAudioInput: AVCaptureDeviceInput?
    private var singleMovieOutput: AVCaptureMovieFileOutput?
    private var singleVideoDataOutput: AVCaptureVideoDataOutput?
    private var singlePhotoOutput: AVCapturePhotoOutput?
    private var singlePhotoDelivered = false
    nonisolated private let singleModeGate = SingleModeGate()
    private var isConfiguringSession = false
    private var recordingMode: CaptureMode = .dual
    private var recordingSinglePosition: CameraPosition = .back
    private var exposureControlGeneration = 0
    private var recordingTimer: Timer?
    private var countdownTimer: Timer?
    private var audioInput: AVCaptureDeviceInput?
    // 录制期实时字幕：当前会话挂载的音频采样缓冲旁路（不录制，只喂流式识别）
    private var captionAudioOutput: AVCaptureAudioDataOutput?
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
    /// 本次拍照是否发生在录像过程中（决定 toast 文案：抓拍 vs 照片已保存）
    private var photoCapturedDuringRecording = false
    /// 单摄拍照“原片↔滤镜”切换触发会话重建的防抖标记
    private var pendingStyleSessionRebuild = false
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
        restoreCaptureMode()
        restoreCaptureAssistSettings()
        restoreBeautySettings()
        // 把恢复出来的（或首启默认的）美颜设置写入 beautyFilterManager。
        // 之前只在设置页点 Done / 应用预设时才同步，启动后 manager 一直停在默认全关，
        // 恢复出来的美颜状态（含默认值）都会失效。此时预览层尚未创建，async 中的可选链为空操作。
        syncBeautySettings()
        let elapsed = Date().timeIntervalSince(cmInitTime)
        os_log("[Startup] CameraManager.init done after %{public}.3fs", log: startupLog, type: .info, elapsed)
    }

    // MARK: - Capture mode persistence

    private func restoreCaptureMode() {
        let d = UserDefaults.standard
        if let raw = d.string(forKey: "captureMode"), let saved = CaptureMode(rawValue: raw) {
            captureMode = saved
        }
        if let raw = d.string(forKey: "singleCameraPosition"), raw == "front" {
            singleCameraPosition = .front
        } else {
            singleCameraPosition = .back
        }
        // Devices without multi-camera support are single-camera only.
        if !AVCaptureMultiCamSession.isMultiCamSupported {
            captureMode = .single
        }
        if let raw = d.string(forKey: "shootingMode"), let saved = ShootingMode(rawValue: raw) {
            shootingMode = saved
        }
    }

    // MARK: - Capture assist persistence

    private func restoreCaptureAssistSettings() {
        let d = UserDefaults.standard
        showGridLines = d.bool(forKey: "showGridLines")
        showLevel = d.bool(forKey: "showLevel")
        mirrorFrontCamera = (d.object(forKey: "mirrorFrontCamera") as? Bool) ?? true
        if let raw = d.string(forKey: "singleLens"),
           let lens = SingleLens(rawValue: raw),
           availableSingleLenses.contains(lens) {
            singleLens = lens
        } else {
            singleLens = .wide
        }
    }

    func saveCaptureAssistSettings() {
        let d = UserDefaults.standard
        d.set(showGridLines, forKey: "showGridLines")
        d.set(showLevel, forKey: "showLevel")
        d.set(mirrorFrontCamera, forKey: "mirrorFrontCamera")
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
        let storedFrame = d.string(forKey: "pipFrameID") ?? PiPFrameStyle.classic.rawValue
        pipFrameID = PiPFrameStyle(rawValue: storedFrame)?.rawValue ?? PiPFrameStyle.classic.rawValue
        let storedFrameColor = d.string(forKey: "pipFrameColorID") ?? PiPFrameColor.original.rawValue
        pipFrameColorID = PiPFrameColor(rawValue: storedFrameColor)?.rawValue ?? PiPFrameColor.original.rawValue
        d.removeObject(forKey: "naturalFilterEnabled")
        d.removeObject(forKey: "eyeBrightenEnabled")   // 亮眼：实测把眼周高频抬到 88%，删
        d.removeObject(forKey: "teethWhitenEnabled")   // 美牙：闭嘴时反噬唇色，删
        lipTintEnabled = d.bool(forKey: "lipTintEnabled")
        if d.object(forKey: "retouchIntensity") != nil {
            retouchIntensity = Float(d.double(forKey: "retouchIntensity"))
        }
        d.removeObject(forKey: "backgroundMode")   // 虚拟背景：1.5.0 整条功能移除
        captionsEnabled = d.bool(forKey: "captionsEnabled")
        captionLanguage = CaptionLanguage(rawValue: d.string(forKey: "captionLanguage") ?? "") ?? .auto
    }

    private func persistBeautySettings() {
        let d = UserDefaults.standard
        d.set(beautyEnabled, forKey: "beautyEnabled")
        d.set(Double(beautyIntensity), forKey: "beautyIntensity")
        d.set(filterStyleID, forKey: "filterStyleID")
        d.set(pipFrameID, forKey: "pipFrameID")
        d.set(pipFrameColorID, forKey: "pipFrameColorID")
        d.set(lipTintEnabled, forKey: "lipTintEnabled")
        d.set(Double(retouchIntensity), forKey: "retouchIntensity")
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
        frameRate: VideoFrameRate,
        preferMultiCam: Bool = true
    ) -> AVCaptureDevice.Format? {
        let target = resolution.dimensions
        let targetFPS = Double(frameRate.rawValue)
        let targetArea = Int(target.width) * Int(target.height)

        let pool: [AVCaptureDevice.Format]
        if preferMultiCam {
            let multiCamFormats = device.formats.filter { $0.isMultiCamSupported }
            pool = multiCamFormats.isEmpty ? device.formats : multiCamFormats
        } else {
            pool = device.formats
        }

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
        frameRate: VideoFrameRate,
        setFrameDuration: Bool = true
    ) {
        // 直接赋值：CMFormatDescriptionEqual 会把同尺寸但帧率能力不同的两个 Format 判为相等，
        // 导致 30fps→60fps 实际没切到 60fps 格式，后续设帧时长会被 AVFCapture 拒绝崩溃。
        device.activeFormat = format
        // 先关 HDR 再设帧时长：部分 HDR 格式在 HDR 打开时对帧时长有额外上限
        if format.isVideoHDRSupported {
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = false
        }
        let requestedFPS = Double(frameRate.rawValue)
        // 必须以设备实际生效的格式为准：CMFormatDescriptionEqual 对同尺寸、不同帧率能力的
        // 两个 AVCaptureDevice.Format 可能判为相等，此时 activeFormat 并未切换；若仍按传入
        // format 的区间去设 activeVideoMinFrameDuration，就会给设备一个非法 duration 抛 NSException。
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        guard !ranges.isEmpty else {
            return
        }
        // 只有目标帧率真正落在某个合法区间里才设置帧时长；不匹配就保持格式默认帧率，
        // 不再自己造 duration 硬设（超出区间会被 AVFCapture 抛 NSException 崩溃）。
        guard let range = ranges.first(where: { range in
            requestedFPS >= Double(range.minFrameRate) - 0.01 && requestedFPS <= Double(range.maxFrameRate) + 0.01
        }) else {
            return
        }
        let fps = max(Double(range.minFrameRate), min(requestedFPS, Double(range.maxFrameRate)))
        var duration = CMTime(seconds: 1.0 / fps, preferredTimescale: 600)
        if range.minFrameDuration.isValid, range.minFrameDuration.value > 0,
           CMTimeCompare(duration, range.minFrameDuration) < 0 {
            duration = range.minFrameDuration
        }
        if range.maxFrameDuration.isValid, range.maxFrameDuration.value > 0,
           CMTimeCompare(duration, range.maxFrameDuration) > 0 {
            duration = range.maxFrameDuration
        }
        guard duration.isValid, duration.value > 0 else {
            return
        }
        if !setFrameDuration {
            return
        }
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
    }

    /// Rear virtual device that wraps ultra-wide + wide (+ telephoto) so lens
    /// switching is a zoom ramp inside one session instead of recreating it.
    nonisolated static func singleBackDevice() -> AVCaptureDevice? {
        for type in [AVCaptureDevice.DeviceType.builtInTripleCamera, .builtInDualWideCamera] {
            if let device = AVCaptureDevice.default(type, for: .video, position: .back) {
                return device
            }
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    nonisolated static func isVirtualMultiWideDevice(_ type: AVCaptureDevice.DeviceType) -> Bool {
        type == .builtInTripleCamera || type == .builtInDualWideCamera
    }

    nonisolated static func wideBaseZoom(
        deviceType: AVCaptureDevice.DeviceType,
        minZoom: CGFloat,
        switchOverFactors: [CGFloat]
    ) -> CGFloat {
        let lower = minZoom.isFinite && minZoom > 0 ? minZoom : 1.0
        guard isVirtualMultiWideDevice(deviceType) else { return lower }
        // 锁定到主摄/长焦后 minAvailableVideoZoomFactor 会抬高到该 constituent 的切换倍率，
        // 虚拟倍率标尺的起点始终是超广角全画幅 1.0，不能拿被抬高后的 min 当基准。
        let baseline = min(lower, 1.0)
        return switchOverFactors.first { $0.isFinite && $0 > baseline } ?? baseline * 2.0
    }

    /// Optical zoom label of the telephoto constituent (3×, 5×, ...), derived
    /// from the second switch-over point relative to the wide base.
    nonisolated static func telephotoDisplayFactor(
        deviceType: AVCaptureDevice.DeviceType,
        minZoom: CGFloat,
        switchOverFactors: [CGFloat]
    ) -> CGFloat? {
        guard deviceType == .builtInTripleCamera else { return nil }
        let lower = minZoom.isFinite && minZoom > 0 ? minZoom : 1.0
        let switches = switchOverFactors.filter { $0.isFinite && $0 > lower }
        guard switches.count >= 2, switches[0] > 0 else { return nil }
        let ratio = switches[1] / switches[0]
        return ratio > 1 ? ratio : nil
    }

    nonisolated static func telephotoDisplayFactor(for camera: AVCaptureDevice) -> CGFloat? {
        telephotoDisplayFactor(
            deviceType: camera.deviceType,
            minZoom: camera.minAvailableVideoZoomFactor,
            switchOverFactors: camera.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        )
    }

    nonisolated static func maxSingleZoomFactor(for camera: AVCaptureDevice) -> CGFloat {
        let base = wideBaseZoom(
            deviceType: camera.deviceType,
            minZoom: camera.minAvailableVideoZoomFactor,
            switchOverFactors: camera.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        )
        let cap = base * 10.0
        let hardwareMax = camera.maxAvailableVideoZoomFactor
        guard hardwareMax.isFinite, hardwareMax > 0 else { return cap }
        return min(hardwareMax, cap)
    }

    /// Map a displayed lens choice (0.5×/1×/2×/telephoto) to an `AVCaptureDevice.videoZoomFactor`.
    /// On virtual multi-wide devices the minimum factor is the ultra-wide full FOV
    /// (0.5×) and the first switch-over factor is the wide full FOV (1×).
    nonisolated static func singleZoomFactor(
        for lens: SingleLens,
        deviceType: AVCaptureDevice.DeviceType,
        minZoom: CGFloat,
        switchOverFactors: [CGFloat]
    ) -> CGFloat {
        let lower = minZoom.isFinite && minZoom > 0 ? minZoom : 1.0
        if isVirtualMultiWideDevice(deviceType) {
            let baseline = min(lower, 1.0)
            let wideBase = wideBaseZoom(
                deviceType: deviceType,
                minZoom: baseline,
                switchOverFactors: switchOverFactors
            )
            switch lens {
            case .ultraWide: return baseline
            case .wide: return wideBase
            case .double: return wideBase * 2.0
            case .telephoto:
                let teleSwitch = switchOverFactors.first { $0.isFinite && $0 > wideBase }
                return teleSwitch ?? wideBase * 5.0
            }
        }
        switch lens {
        case .double: return lower * 2.0
        case .telephoto: return lower * 5.0
        case .ultraWide, .wide: return lower
        }
    }

    nonisolated static func singleZoomFactor(for lens: SingleLens, camera: AVCaptureDevice) -> CGFloat {
        singleZoomFactor(
            for: lens,
            deviceType: camera.deviceType,
            minZoom: camera.minAvailableVideoZoomFactor,
            switchOverFactors: camera.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        )
    }

    /// 显示档位对应的物理镜头 constituent 类型（虚拟多摄设备内部）。
    /// 单摄拍照专用格式：选 SDR 的 4:3 格式（如 1920×1440@60，支持 4032×3024 12MP 4:3 拍照）。
    /// 用 SDR + 较低预览分辨率保证数据流负担小、无 HDR/HLG 色彩链路风险，
    /// 同时照片走全画幅 4:3 12MP 且不带录像防抖裁剪（等效 24mm）。
    nonisolated static func photoOptimizedFormat(
        for device: AVCaptureDevice,
        preferStreaming: Bool = false
    ) -> (format: AVCaptureDevice.Format, maxPhotoDim: CMVideoDimensions)? {
        var best: (format: AVCaptureDevice.Format, maxPhotoDim: CMVideoDimensions)?
        var bestPhotoArea = 0
        var bestVideoArea = 0
        for format in device.formats {
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let w = Int(dims.width), h = Int(dims.height)
            guard w > 0, h > 0, w > h else { continue }
            guard abs(Double(w) / Double(h) - 4.0 / 3.0) < 0.02 else { continue }
            // 需要实时滤镜预览时必须挑较轻的视频流格式（<=3MP，如 1920×1440），否则 BGRA 数据流过重
            if preferStreaming, w * h > 3_000_000 { continue }
            let maxFPS = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
            guard maxFPS >= 24 else { continue }
            // 取最大 4:3 拍照档（4032×3024 格式支持 5712×4284 24MP；若系统因未开启 deferred 只回 12MP 也能正常出图）
            guard let photoDim = format.supportedMaxPhotoDimensions
                .filter({ d in
                    let area = Int(d.width) * Int(d.height)
                    return Int(d.width) > Int(d.height)
                        && abs(Double(d.width) / Double(d.height) - 4.0 / 3.0) < 0.02
                        && area >= 8_000_000 && area <= 25_000_000
                })
                .max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) else { continue }
            let photoArea = Int(photoDim.width) * Int(photoDim.height)
            let videoArea = w * h
            // 同照片像素档优先更高分辨率的视频格式（4032×3024@30 为完整拍照格式，ISP 处理更接近原生）
            if photoArea > bestPhotoArea || (photoArea == bestPhotoArea && videoArea > bestVideoArea) {
                bestPhotoArea = photoArea
                bestVideoArea = videoArea
                best = (format, photoDim)
            }
        }
        return best
    }

    nonisolated static func singleLensConstituentType(for lens: SingleLens) -> AVCaptureDevice.DeviceType? {
        switch lens {
        case .ultraWide: return .builtInUltraWideCamera
        case .wide, .double: return .builtInWideAngleCamera
        case .telephoto: return .builtInTelephotoCamera
        }
    }

    /// 应用单摄镜头档位：在虚拟多摄设备上直接锁定对应物理镜头（iOS 27+ 支持），再设倍率。
    /// 只靠 videoZoomFactor 跨切换倍率时，系统要等对焦/曝光稳定才换物理镜头，
    /// 期间会停留在超广角做数字裁切（实测 1× 拍出来是超广角 2.22mm 副摄的数字变焦）。
    /// 调用前必须已 lockForConfiguration。返回最终应用的 videoZoomFactor。
    @discardableResult
    nonisolated static func applySingleLens(_ lens: SingleLens, to camera: AVCaptureDevice, ramping: Bool) -> CGFloat {
        let virtual = isVirtualMultiWideDevice(camera.deviceType)
        let target = singleZoomFactor(for: lens, camera: camera)
        let minZoom: CGFloat = virtual ? 1.0 : camera.minAvailableVideoZoomFactor
        let clamped = clampZoom(target, min: minZoom, max: maxSingleZoomFactor(for: camera))
        if virtual {
            if #available(iOS 27.0, *),
               camera.isPrimaryConstituentDeviceSwitchingBehaviorLockedWithDeviceSupported,
               let type = singleLensConstituentType(for: lens),
               let constituent = camera.constituentDevices.first(where: { $0.deviceType == type }) {
                camera.setPrimaryConstituentDeviceSwitchingBehaviorLockedWith(constituent)
            }
        }
        camera.cancelVideoZoomRamp()
        if ramping, abs(camera.videoZoomFactor - clamped) > 0.001 {
            camera.ramp(toVideoZoomFactor: clamped, withRate: 12.0)
        } else {
            camera.videoZoomFactor = clamped
        }
        return clamped
    }

    nonisolated static func applyTorch(to camera: AVCaptureDevice?, mode: FlashMode, isRecording: Bool) {
        guard let camera = camera, camera.hasTorch else { return }
        let target: AVCaptureDevice.TorchMode
        switch mode {
        case .off:
            target = .off
        case .on:
            target = .on
        case .auto:
            target = (isRecording && camera.isTorchModeSupported(.auto)) ? .auto : .off
        }
        guard camera.isTorchModeSupported(target), camera.torchMode != target else { return }
        do {
            try camera.lockForConfiguration()
            camera.torchMode = target
            camera.unlockForConfiguration()
        } catch {
            print("Failed to apply torch mode: \(error)")
        }
    }

    /// Configure camera format for the requested resolution & frame rate, preferring SDR to avoid dark preview.
    nonisolated private static func configureVideoFormat(
        _ device: AVCaptureDevice,
        resolution: VideoResolution,
        frameRate: VideoFrameRate,
        preferMultiCam: Bool = true,
        setFrameDuration: Bool = true
    ) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }

        if let format = selectVideoFormat(
            for: device,
            resolution: resolution,
            frameRate: frameRate,
            preferMultiCam: preferMultiCam
        ) {
            applyVideoFormat(format, to: device, frameRate: frameRate, setFrameDuration: setFrameDuration)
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
        guard let main = mainPreviewViewRef else { return }
        guard !isCameraConfigured, !isConfiguringSession else { return }
        if AVCaptureDevice.authorizationStatus(for: .video) != .authorized { return }
        if !AVCaptureMultiCamSession.isMultiCamSupported {
            captureMode = .single
        }
        if captureMode == .single {
            isConfiguringSession = true
            setupSingleCameraSession(previewView: main, position: singleCameraPosition)
        } else {
            guard let pip = pipPreviewViewRef else { return }
            isConfiguringSession = true
            setupCameras(mainPreviewView: main, pipPreviewView: pip, mainPosition: .back, pipPosition: .front)
        }
    }

    /// Switch between dual-camera and single-camera capture, rebuilding the active session.
    func setCaptureMode(_ mode: CaptureMode) {
        guard mode != captureMode, canSwitchCaptureMode else { return }
        if mode == .dual && !supportsMultiCam { return }
        guard isCameraConfigured else { return }
        captureMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "captureMode")
        rebuildActiveCameraSession()
    }

    func toggleCaptureMode() {
        setCaptureMode(captureMode == .dual ? .single : .dual)
    }

    private func rebuildActiveCameraSession() {
        guard mainPreviewViewRef != nil else { return }
        cameraError = nil
        clearActiveSession(clearPreviewViewRefs: false)
        isCameraConfigured = false
        isReady = false
        startCameraSession()
    }

    private func setupSingleCameraSession(previewView: UIView, position: CameraPosition) {
        let setupStart = Date()
        let currentSettings = self.settings
        let mirrorFront = self.mirrorFrontCamera
        let selectedLens = self.singleLens
        let flashAtSetup = self.flashMode
        let shootingModeAtSetup = self.shootingMode
        let needsLiveEffectsAtSetup = BeautyFilterManager.needsProcessing(self.effectiveBeautySnapshot())
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let session = AVCaptureSession()
            session.beginConfiguration()

            do {
                let devicePosition: AVCaptureDevice.Position = position == .front ? .front : .back
                let camera: AVCaptureDevice
                if position == .back {
                    guard let back = Self.singleBackDevice() else { throw CameraError.deviceNotFound }
                    camera = back
                } else {
                    guard let front = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) else {
                        throw CameraError.deviceNotFound
                    }
                    camera = front
                }
                let photoOptimized = (position == .back && shootingModeAtSetup == .photo)
                    ? Self.photoOptimizedFormat(for: camera, preferStreaming: needsLiveEffectsAtSetup)
                    : nil
                let usePhotoFormat = photoOptimized != nil
                // 拍照专用会话：需要实时滤镜/美颜预览时挂 BGRA 数据流（配 1920×1440 轻格式）；原片则用最高画质格式不挂流
                let includeDataOutput = !usePhotoFormat || needsLiveEffectsAtSetup
                if let pf = photoOptimized {
                    if session.canSetSessionPreset(.inputPriority) {
                        session.sessionPreset = .inputPriority
                    }
                    // 拍照专用会话：显式关闭自动宽色域管理；仅当设备/格式支持 P3 时才切 P3_D65
                    // （4032×3024 拍照格式不支持 P3，直接设置会抛 NSException 崩溃）
                    session.automaticallyConfiguresCaptureDeviceForWideColor = false
                    try camera.lockForConfiguration()
                    Self.applyVideoFormat(pf.format, to: camera, frameRate: .fps30)
                    let p3Supported = pf.format.supportedColorSpaces.contains(where: { (v: AVCaptureColorSpace) -> Bool in
                        v == .P3_D65
                    })
                    if p3Supported, camera.activeColorSpace != .P3_D65 {
                        camera.activeColorSpace = .P3_D65
                    }
                    camera.unlockForConfiguration()
                } else {
                    if session.canSetSessionPreset(.high) {
                        session.sessionPreset = .high
                    }
                    try Self.configureVideoFormat(
                        camera,
                        resolution: currentSettings.resolution,
                        frameRate: currentSettings.frameRate,
                        preferMultiCam: false
                    )
                }
                var initialZoom: CGFloat = 1.0
                do {
                    try camera.lockForConfiguration()
                    if position == .back {
                        initialZoom = Self.applySingleLens(selectedLens, to: camera, ramping: false)
                    } else {
                        initialZoom = Self.clampZoom(1.0, min: camera.minAvailableVideoZoomFactor, max: Self.maxSingleZoomFactor(for: camera))
                        camera.videoZoomFactor = initialZoom
                    }
                    self.currentZoomFactor = initialZoom
                    camera.unlockForConfiguration()
                } catch {
                    print("Failed to apply initial lens zoom: \(error)")
                }

                let videoInput = try AVCaptureDeviceInput(device: camera)
                guard session.canAddInput(videoInput) else { throw CameraError.configurationFailed }
                session.addInputWithNoConnections(videoInput)

                var audioInput: AVCaptureDeviceInput?
                if !usePhotoFormat,
                   let mic = AVCaptureDevice.default(.builtInMicrophone, for: .audio, position: .unspecified),
                   let micInput = try? AVCaptureDeviceInput(device: mic),
                   session.canAddInput(micInput) {
                    session.addInputWithNoConnections(micInput)
                    audioInput = micInput
                }

                let videoPorts = videoInput.ports(for: .video, sourceDeviceType: camera.deviceType, sourceDevicePosition: camera.position)
                guard let videoPort = videoPorts.first else { throw CameraError.configurationFailed }

                // Single movie output（拍照专用会话只拍不录：不挂 movie/audio，避免录像防抖裁剪照片）
                var movieOutput: AVCaptureMovieFileOutput?
                var captionOutForSession: AVCaptureAudioDataOutput?
                if !usePhotoFormat {
                    let mo = AVCaptureMovieFileOutput()
                    mo.maxRecordedDuration = CMTime(seconds: 3600, preferredTimescale: 600)
                    guard session.canAddOutput(mo) else { throw CameraError.configurationFailed }
                    session.addOutputWithNoConnections(mo)

                    let movieVideoConn = AVCaptureConnection(inputPorts: [videoPort], output: mo)
                    guard session.canAddConnection(movieVideoConn) else { throw CameraError.configurationFailed }
                    session.addConnection(movieVideoConn)
                    if movieVideoConn.isVideoOrientationSupported { movieVideoConn.videoOrientation = .portrait }
                    if movieVideoConn.isVideoMirroringSupported {
                        movieVideoConn.automaticallyAdjustsVideoMirroring = false
                        movieVideoConn.isVideoMirrored = (position == .front && mirrorFront)
                    }
                    if movieVideoConn.isVideoStabilizationSupported {
                        movieVideoConn.preferredVideoStabilizationMode = currentSettings.stabilizeVideo ? .auto : .off
                    }
                    var captionOutTemp: AVCaptureAudioDataOutput?
                    if let audioInput = audioInput {
                        let audioPorts = audioInput.ports(for: .audio, sourceDeviceType: audioInput.device.deviceType, sourceDevicePosition: .unspecified)
                        if !audioPorts.isEmpty {
                            let movieAudioConn = AVCaptureConnection(inputPorts: audioPorts, output: mo)
                            if session.canAddConnection(movieAudioConn) {
                                session.addConnection(movieAudioConn)
                            }
                            // 实时字幕音频旁路：同一麦克风输入只读送流式识别，不参与录制
                            captionOutTemp = Self.attachCaptionAudioOutput(to: session, audioPorts: audioPorts)
                        }
                    }
                    captionOutForSession = captionOutTemp
                    Self.applyMovieOutputSettings(currentSettings, frontOutput: mo, backOutput: nil)
                    movieOutput = mo
                }

                // Video data output: drives beauty preview and photo fallback on both lenses.
                // 拍照专用会话为全尺寸 4:3 格式（4032×3024 级），BGRA 数据流过重，仅用硬件预览层；
                // 单摄后置本身不启用美颜预览，照片滤镜仍在拍照渲染时应用。
                var dataOutput: AVCaptureVideoDataOutput?
                if includeDataOutput {
                    let output = AVCaptureVideoDataOutput()
                    output.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ]
                    output.alwaysDiscardsLateVideoFrames = true
                    guard session.canAddOutput(output) else { throw CameraError.configurationFailed }
                    session.addOutputWithNoConnections(output)
                    let dataConn = AVCaptureConnection(inputPorts: [videoPort], output: output)
                    guard session.canAddConnection(dataConn) else { throw CameraError.configurationFailed }
                    session.addConnection(dataConn)
                    if dataConn.isVideoOrientationSupported { dataConn.videoOrientation = .portrait }
                    if dataConn.isVideoMirroringSupported {
                        dataConn.automaticallyAdjustsVideoMirroring = false
                        dataConn.isVideoMirrored = (position == .front && mirrorFront)
                    }
                    dataOutput = output
                }

                // Single photo output
                let photoOutput = AVCapturePhotoOutput()
                photoOutput.maxPhotoQualityPrioritization = .quality
                let supPhotoDims = camera.activeFormat.supportedMaxPhotoDimensions
                guard session.canAddOutput(photoOutput) else { throw CameraError.configurationFailed }
                session.addOutputWithNoConnections(photoOutput)
                let photoConn = AVCaptureConnection(inputPorts: [videoPort], output: photoOutput)
                guard session.canAddConnection(photoConn) else { throw CameraError.configurationFailed }
                session.addConnection(photoConn)
                // maxPhotoDimensions 必须在输出已加入会话且格式确定后设置，早于 addOutput 会抛 NSInvalidArgumentException
                if let pf = photoOptimized {
                    // 12MP 档（24MP 需 deferred photo delivery 才真正给 24MP，这里不请求）
                    photoOutput.maxPhotoDimensions = pf.maxPhotoDim
                } else if let maxDim = supPhotoDims.max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
                    photoOutput.maxPhotoDimensions = maxDim
                }
                if photoConn.isVideoOrientationSupported { photoConn.videoOrientation = .portrait }
                if photoConn.isVideoMirroringSupported {
                    photoConn.automaticallyAdjustsVideoMirroring = false
                    photoConn.isVideoMirrored = (position == .front && mirrorFront)
                }

                // Hardware preview layer for the single active lens
                let previewLayer = AVCaptureVideoPreviewLayer()
                previewLayer.setSessionWithNoConnection(session)
                previewLayer.videoGravity = .resizeAspectFill
                let previewConn = AVCaptureConnection(inputPort: videoPort, videoPreviewLayer: previewLayer)
                guard session.canAddConnection(previewConn) else { throw CameraError.configurationFailed }
                session.addConnection(previewConn)
                if previewConn.isVideoOrientationSupported { previewConn.videoOrientation = .portrait }
                if previewConn.isVideoMirroringSupported {
                    previewConn.automaticallyAdjustsVideoMirroring = false
                    previewConn.isVideoMirrored = (position == .front && mirrorFront)
                }

                session.commitConfiguration()

                DispatchQueue.main.async {
                    previewView.layer.sublayers?.forEach { $0.removeFromSuperlayer() }
                    previewLayer.frame = previewView.bounds
                    previewView.layer.addSublayer(previewLayer)

                    let overlayLayer = CALayer()
                    overlayLayer.frame = previewView.bounds
                    overlayLayer.contentsGravity = .resizeAspectFill
                    overlayLayer.masksToBounds = true
                    previewView.layer.addSublayer(overlayLayer)

                    // 无数据流（原片拍照专用会话）不能用美颜 overlay 层，保持硬件预览可见
                    let needsBeauty = includeDataOutput && BeautyFilterManager.needsProcessing(self.effectiveBeautySnapshot())
                    previewLayer.isHidden = needsBeauty
                    overlayLayer.isHidden = !needsBeauty

                    self.frontPreviewLayer = previewLayer
                    self.backPreviewLayer = nil
                    self.pipCameraPreviewLayer = nil
                    self.physicalFrontPreviewLayer = nil
                    self.beautyOverlayLayer = overlayLayer
                    self.singleSession = session
                    self.singleCamera = camera
                    self.singleInput = videoInput
                    self.singleAudioInput = audioInput
                    self.singleMovieOutput = movieOutput
                    self.singleVideoDataOutput = dataOutput
                    self.singlePhotoOutput = photoOutput
                    self.singlePhotoSessionActive = usePhotoFormat
                    self.physicalBackCamera = camera.position == .back ? camera : nil
                    self.captionAudioOutput = captionOutForSession
                    if position == .back, !self.availableSingleLenses.contains(selectedLens) {
                        self.singleLens = .wide
                        UserDefaults.standard.set(SingleLens.wide.rawValue, forKey: "singleLens")
                    }
                    self.isConfiguringSession = false
                    self.isCameraConfigured = true
                    self.isReady = true

                    let elapsed = Date().timeIntervalSince(setupStart)
                    os_log("[Startup] single camera configured after %{public}.3fs", log: startupLog, type: .info, elapsed)
                }

                dataOutput?.setSampleBufferDelegate(self, queue: self.videoProcessingQueue)
                self.singleModeGate.setEnabled(true)
                self.currentZoomFactor = initialZoom
                session.startRunning()
                // 重建会话后补应用曝光/对焦/白平衡锁（applySettings 走重建分支时不会走原地 applyCameraSettings）
                Self.applyCameraSettings(currentSettings, to: camera, preferMultiCam: false, applyFormat: false)
                Self.applyTorch(to: camera, mode: flashAtSetup, isRecording: false)
            } catch {
                print("Single camera setup failed: \(error)")
                self.singleModeGate.setEnabled(false)
                DispatchQueue.main.async {
                    self.isConfiguringSession = false
                    self.singlePhotoSessionActive = false
                    self.cameraError = L10n.cameraSetupFailed
                }
            }
        }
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
        let mirrorFront = self.mirrorFrontCamera
        let flashAtSetup = self.flashMode
        sessionQueue.async { [weak self] in
            guard let self = self else { return }

            guard AVCaptureMultiCamSession.isMultiCamSupported else {
                DispatchQueue.main.async {
                    self.isConfiguringSession = false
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
                // 双摄 MultiCam 会话下手动设 activeVideoMinFrameDuration 会抛 NSException：
                // 60fps 档实测必崩，30fps / 2.7K / 4K 档在格式循环触发会话重建时同样会崩
                // （2026-12-31 22:44–23:05 连续崩溃报告均指向 setupCameras → setActiveVideoMinFrameDuration:）。
                // 帧率按 activeFormat 的合法区间设置（applyVideoFormat 会按设备实际生效格式的区间钳制）。
                let setDur = true
                try Self.configureVideoFormat(frontCam, resolution: currentSettings.resolution, frameRate: currentSettings.frameRate, setFrameDuration: setDur)
                try Self.configureVideoFormat(backCam, resolution: currentSettings.resolution, frameRate: currentSettings.frameRate, setFrameDuration: setDur)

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
                            conn.isVideoMirrored = backCam.position == .front && mirrorFront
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

                // 实时字幕音频旁路（多机 session 音频允许同一输入接多路输出）
                var captionOutTemp: AVCaptureAudioDataOutput?
                if !backAudioPorts.isEmpty {
                    captionOutTemp = Self.attachCaptionAudioOutput(to: session, audioPorts: backAudioPorts)
                }
                let captionOutForSession = captionOutTemp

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
                            dataConn.isVideoMirrored = backCam.position == .front && mirrorFront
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
                            rearConn.isVideoMirrored = frontCam.position == .front && mirrorFront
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
                            photoConn.isVideoMirrored = frontCam.position == .front && mirrorFront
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
                            photoConn.isVideoMirrored = backCam.position == .front && mirrorFront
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
                        if previewConn.isVideoMirroringSupported {
                            previewConn.automaticallyAdjustsVideoMirroring = false
                            previewConn.isVideoMirrored = frontCam.position == .front && mirrorFront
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
                            pipPreviewConn.isVideoMirrored = backCam.position == .front && mirrorFront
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
                    let pipVideoFrame = self.pipVideoFrame(for: pipPreviewView)
                    pipPreviewLayer.frame = pipVideoFrame
                    pipPreviewView.layer.addSublayer(pipPreviewLayer)

                    let pipRenderLayer = CALayer()
                    pipRenderLayer.frame = pipVideoFrame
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
                    // 会话重建已清空小窗子层（含相框层），通知预览容器按当前相框重新挂载
                    NotificationCenter.default.post(name: .cameraManagerSettingsChanged, object: nil)
                    // Physical back camera (the one with torch)
                    self.physicalBackCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                    self.captionAudioOutput = captionOutForSession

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

                    self.isConfiguringSession = false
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
                // 重建会话后补应用曝光/对焦/白平衡锁
                Self.applyCameraSettings(currentSettings, to: backCam, applyFormat: false)
                Self.applyCameraSettings(currentSettings, to: frontCam, applyFormat: false)
                let torchCamera = frontCam.position == .back ? frontCam : (backCam.position == .back ? backCam : nil)
                Self.applyTorch(to: torchCamera, mode: flashAtSetup, isRecording: false)

            } catch {
                print("Camera setup failed: \(error)")
                os_log("[Startup] camera setup failed: %{public}@", log: startupLog, type: .error, String(describing: error))
                DispatchQueue.main.async {
                    self.isConfiguringSession = false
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
        if captureMode == .single {
            guard !isRecording, let output = singleMovieOutput, !output.isRecording else { return }
            recordingMode = .single
            recordingSinglePosition = singleCameraPosition
            recordingLayout = currentLayout
            recordingSwapped = isCamerasSwapped
            recordingShowWatermark = showWatermark
            recordingWatermarkText = watermarkText
            recordingShowTimeWatermark = showTimeWatermark
            recordingWatermarkPosition = watermarkPosition
            recordingStartTime = Date()

            let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let timestamp = Int(Date().timeIntervalSince1970 * 1000)
            let url = documentsPath.appendingPathComponent("single_\(timestamp).mov")
            output.startRecording(to: url, recordingDelegate: self)

            isRecording = true
            isPaused = false
            recordingDuration = 0
            startTime = Date()
            pauseStartDate = nil
            pausedAccumulated = 0
            completedRecordingURLs = []
            pendingRecordingCount = 1
            startRecordingTimer()
            applyFlashModeToActiveDevice()
            startLiveCaptionIfNeeded()
            return
        }

        guard !isRecording,
              let frontOutput = frontMovieOutput,
              let backOutput = backMovieOutput,
              !frontOutput.isRecording,
              !backOutput.isRecording else { return }
        recordingMode = .dual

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
        applyFlashModeToActiveDevice()
        startLiveCaptionIfNeeded()
    }

    func pauseRecording() {
        // iOS 16/17 的 AVCaptureMovieFileOutput 没有真正的暂停 API，
        // 若无条件进入暂停态，画面仍在写入却显示已暂停。
        guard supportsPauseResume, isRecording, !isPaused else { return }
        if #available(iOS 18.0, *) {
            if captureMode == .single {
                singleMovieOutput?.pauseRecording()
            } else {
                frontMovieOutput?.pauseRecording()
                backMovieOutput?.pauseRecording()
            }
        } else {
            return
        }
        isPaused = true
        pauseStartDate = Date()
        recordingTimer?.invalidate()
        stopLiveCaption()
    }

    func resumeRecording() {
        guard supportsPauseResume, isRecording, isPaused else { return }
        if #available(iOS 18.0, *) {
            if captureMode == .single {
                singleMovieOutput?.resumeRecording()
            } else {
                frontMovieOutput?.resumeRecording()
                backMovieOutput?.resumeRecording()
            }
        } else {
            return
        }
        if let pauseStart = pauseStartDate {
            pausedAccumulated += Date().timeIntervalSince(pauseStart)
            pauseStartDate = nil
        }
        isPaused = false
        startRecordingTimer()
        startLiveCaptionIfNeeded()
    }

    func stopRecording() {
        if captureMode == .single {
            singleMovieOutput?.stopRecording()
        } else {
            frontMovieOutput?.stopRecording()
            backMovieOutput?.stopRecording()
        }
        isRecording = false
        isPaused = false
        recordingDuration = 0  // Reset timer to initial state
        stopRecordingTimer()
        applyFlashModeToActiveDevice()
        stopLiveCaption()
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
        guard canUseFlash else { return }
        flashMode = flashMode.next
        applyFlashModeToActiveDevice()
    }

    private var activeCameraDevice: AVCaptureDevice? {
        if captureMode == .single { return singleCamera }
        return physicalBackCamera ?? frontCamera
    }

    private func applyFlashModeToActiveDevice() {
        let mode = flashMode
        let recording = isRecording
        let camera = activeCameraDevice
        sessionQueue.async {
            Self.applyTorch(to: camera, mode: mode, isRecording: recording)
        }
    }

    // MARK: - Dual Photo Capture

    /// 双摄拍照：取后置主画面与自拍画面的最近一帧，按当前布局合成为一张照片并保存到系统相册。
    /// 录制中也可触发：使用录制开始时的布局 / 镜像 / 水印快照，不触碰录像输出，不打断录像。
    /// 双摄拍照入口。主路径走照片 ISP（AVCapturePhotoOutput，Smart HDR / 多帧降噪，
    /// 与系统相机同一套成像处理）；照片输出不可用或配对失败时回退视频帧抓帧。
    func captureDualPhoto() {
        let snapWhileRecording = isRecording
        if captureMode == .single {
            photoCapturedDuringRecording = snapWhileRecording
            captureSinglePhoto()
            return
        }
        guard isCameraConfigured, !isCapturingPhoto, !isProcessing, !isCountingDown else { return }
        photoCapturedDuringRecording = snapWhileRecording

        isCapturingPhoto = true
        photoFlash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            self?.photoFlash = false
        }

        let isPro = PurchaseManager.shared.isPro
        let snapshot = effectiveBeautySnapshot()
        // 基础人像美颜对所有用户生效（默认关闭，可在设置开启）；滤镜/精修等进阶效果已在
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
        let pipFrame = effectivePipFrame
        let pipFrameColor = effectivePipFrameColor
        let pipAnchor = currentPiPAnchor

        // 合成与保存两条拍照路径共用（主线程触发，内部 hop 到 videoProcessingQueue）
        let composeAndSave: (CVPixelBuffer, CVPixelBuffer) -> Void = { [weak self] rear, selfie in
            self?.renderAndSaveDualPhoto(rear: rear, selfie: selfie, canvas: canvas, layout: layout,
                                         swapped: swapped, applyEffects: applyEffects, snapshot: snapshot,
                                         beauty: beauty, watermark: watermark, showBranding: showBranding,
                                         pipFrame: pipFrame, pipFrameColor: pipFrameColor, pipAnchor: pipAnchor)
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

    // MARK: - Single Photo Capture

    private func captureSinglePhoto() {
        guard isCameraConfigured, !isCapturingPhoto, !isProcessing, !isCountingDown else { return }

        isCapturingPhoto = true
        photoFlash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            self?.photoFlash = false
        }

        let isPro = PurchaseManager.shared.isPro
        let snapshot = effectiveBeautySnapshot()
        let applyEffects = BeautyFilterManager.needsProcessing(snapshot)
        // 拍照专用会话出 4:3 全画幅（.original 直接保存 4:3 12MP，对齐原生照片模式）；
        // 录像格式会话的 16:9 高像素图仍按取景框 9:16 居中裁切。
        let cropTemplate: AspectRatioTemplate
        if currentAspectRatio == .original {
            cropTemplate = singlePhotoSessionActive ? .original : .r9_16
        } else {
            cropTemplate = currentAspectRatio
        }
        let position = isRecording ? recordingSinglePosition : singleCameraPosition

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

        let composeAndSave: (CVPixelBuffer, Data?) -> Void = { [weak self] buffer, rawData in
            self?.renderAndSaveSinglePhoto(
                buffer: buffer,
                rawData: rawData,
                cropTemplate: cropTemplate,
                applyEffects: applyEffects,
                snapshot: snapshot,
                beauty: beauty,
                watermark: watermark,
                showBranding: showBranding
            )
        }

        let fallbackFromFrames: () -> Void = { [weak self] in
            guard let self = self else { return }
            let frames = self.photoFrameStore.snapshot()
            let buffer = position == .front ? frames.selfie : frames.rear
            guard let buffer = buffer else {
                print("[Photo] single skipped: frame not ready")
                self.isCapturingPhoto = false
                self.exportMessage = L10n.photoNotReady
                return
            }
            composeAndSave(buffer, nil)
        }

        if let output = singlePhotoOutput {
            photoCaptureGeneration += 1
            let generation = photoCaptureGeneration
            singlePhotoDelivered = false
            let adapter = PhotoCaptureAdapter { [weak self] buffer, rawData in
                DispatchQueue.main.async {
                    self?.finishSinglePhoto(
                        generation: generation,
                        buffer: buffer,
                        rawData: rawData,
                        then: composeAndSave,
                        fallback: fallbackFromFrames
                    )
                }
            }
            photoCaptureAdapters = [adapter]
            output.capturePhoto(with: makePhotoSettings(for: output), delegate: adapter)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                self?.finishSinglePhoto(
                    generation: generation,
                    buffer: nil,
                    rawData: nil,
                    then: composeAndSave,
                    fallback: fallbackFromFrames
                )
            }
        } else {
            fallbackFromFrames()
        }
    }

    private func finishSinglePhoto(
        generation: Int,
        buffer: CVPixelBuffer?,
        rawData: Data?,
        then: @escaping (CVPixelBuffer, Data?) -> Void,
        fallback: @escaping () -> Void
    ) {
        guard generation == photoCaptureGeneration, !singlePhotoDelivered else { return }
        singlePhotoDelivered = true
        photoCaptureAdapters = []
        if let buffer = buffer {
            then(buffer, rawData)
        } else {
            fallback()
        }
    }

    private func renderAndSaveSinglePhoto(
        buffer: CVPixelBuffer,
        rawData: Data?,
        cropTemplate: AspectRatioTemplate,
        applyEffects: Bool,
        snapshot: BeautyFilterManager.Settings,
        beauty: BeautyFilterManager,
        watermark: CompositeBaker.Watermark?,
        showBranding: Bool
    ) {
        // 原片 / 无裁切 / 无水印 / 无品牌角标：直接保存 ISP 原始 JPEG（保留 Display P3、不经二次压缩）
        if let raw = rawData,
           cropTemplate == .original,
           !applyEffects,
           watermark == nil,
           !showBranding {
            deliverRawPhoto(raw)
            return
        }
        videoProcessingQueue.async { [weak self] in
            let cgImage = PhotoComposer.renderSinglePhoto(
                source: buffer,
                cropTemplate: cropTemplate,
                applyEffects: applyEffects,
                beautySettings: snapshot,
                beauty: beauty,
                watermark: watermark,
                showBranding: showBranding
            )
            self?.deliverRenderedPhoto(cgImage)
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
    /// 任一路失败或 5s 内未齐，用最近视频帧补位（补不齐则走 fallback 报「画面未就绪」）。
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

        let adapterRear = PhotoCaptureAdapter { [weak self] buffer, _ in
            guard let self = self else { return }
            if let buffer = buffer { pairStore.setRear(buffer) }
            DispatchQueue.main.async {
                self.finishPhotoPair(generation: generation, pairStore: pairStore,
                                     force: buffer == nil, then: then, fallback: fallback)
            }
        }
        let adapterSelfie = PhotoCaptureAdapter { [weak self] buffer, _ in
            guard let self = self else { return }
            if let buffer = buffer { pairStore.setSelfie(buffer) }
            DispatchQueue.main.async {
                self.finishPhotoPair(generation: generation, pairStore: pairStore,
                                     force: buffer == nil, then: then, fallback: fallback)
            }
        }
        // AVCapturePhotoOutput 不持有 delegate：拍照期间必须强引用适配器，投递完成后释放
        photoCaptureAdapters = [adapterRear, adapterSelfie]

        rearOutput.capturePhoto(with: makePhotoSettings(for: rearOutput), delegate: adapterRear)
        selfieOutput.capturePhoto(with: makePhotoSettings(for: selfieOutput), delegate: adapterSelfie)
        print("[Photo] photo-ISP capture triggered generation=\(generation)")

        // 超时兜底：个别机型照片回调偶发不来，用视频帧补位保证拍照总能出图
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            self?.finishPhotoPair(generation: generation, pairStore: pairStore,
                                  force: true, then: then, fallback: fallback)
        }
    }

    /// 与系统相机同款的拍照设置：默认编码 + 质量优先（Smart HDR / Deep Fusion 全开）
    private func makePhotoSettings(for output: AVCapturePhotoOutput) -> AVCapturePhotoSettings {
        let settings = AVCapturePhotoSettings()
        if captureMode == .single, singleCameraPosition == .back, singleCamera?.hasFlash == true {
            settings.flashMode = flashMode.photoFlashMode
        } else {
            settings.flashMode = .off
        }
        // QualityPrioritization 不是 Comparable（iOS 26 SDK），用 rawValue 比较
        if output.maxPhotoQualityPrioritization.rawValue >= AVCapturePhotoOutput.QualityPrioritization.quality.rawValue {
            settings.photoQualityPrioritization = .quality
        }
        // settings 的 maxPhotoDimensions 默认取最小档；不显式跟随 output 的最大档会一直按 1080p 出图
        let outputMax = output.maxPhotoDimensions
        if outputMax.width > 0, outputMax.height > 0 {
            settings.maxPhotoDimensions = outputMax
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
        showBranding: Bool,
        pipFrame: PiPFrameStyle,
        pipFrameColor: PiPFrameColor,
        pipAnchor: CGPoint?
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
                showBranding: showBranding,
                frame: pipFrame,
                frameColor: pipFrameColor,
                pipAnchor: pipAnchor
            )
            self?.deliverRenderedPhoto(cgImage)
        }
    }

    /// Saves a rendered photo (local in-app JPEG + system photo library + toast).
    /// Must be called on videoProcessingQueue; state updates hop to the main thread.
    private func deliverRenderedPhoto(_ cgImage: CGImage?) {
        guard let cgImage = cgImage else {
            print("[Photo] render failed")
            DispatchQueue.main.async {
                self.isCapturingPhoto = false
                self.exportMessage = L10n.photoFailed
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
                self.isCapturingPhoto = false
                switch result {
                case .success:
                    self.showPhotoToast(self.photoCapturedDuringRecording ? L10n.photoSnapSaved : L10n.photoSaved)
                case .failure(let error as PhotoComposer.SaveError) where error == .permissionDenied:
                    self.exportMessage = L10n.saveToAlbumPermissionDenied
                case .failure:
                    self.exportMessage = L10n.photoFailed
                }
            }
        }
    }

    /// 直接保存 ISP 原始 JPEG：保留 Display P3 与原始锐度，避免解码→重绘→再编码的二次损失。
    private func deliverRawPhoto(_ data: Data) {
        print("[Photo] raw ISP saved \(data.count) bytes")
        if let record = PhotoStorageManager.shared.registerPhoto(jpegData: data) {
            print("[Photo] saved local copy: \(record.fileName)")
        }
        PhotoComposer.savePhotoDataToLibrary(data) { result in
            DispatchQueue.main.async {
                self.isCapturingPhoto = false
                switch result {
                case .success:
                    self.showPhotoToast(self.photoCapturedDuringRecording ? L10n.photoSnapSaved : L10n.photoSaved)
                case .failure(let error as PhotoComposer.SaveError) where error == .permissionDenied:
                    self.exportMessage = L10n.saveToAlbumPermissionDenied
                case .failure:
                    self.exportMessage = L10n.photoFailed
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
        let needsBeauty = BeautyFilterManager.needsProcessing(snapshot)
        // 单摄后置拍照专用会话：原片用最高画质格式（无数据流），有滤镜/美颜时换轻量视频流格式以支持实时预览；
        // 两者切换时重建会话，避免黑屏或滤镜不生效。
        if captureMode == .single, singleCameraPosition == .back, singlePhotoSessionActive, isCameraConfigured {
            let hasStream = singleVideoDataOutput != nil
            if needsBeauty != hasStream, canSwitchShootingMode, mainPreviewViewRef != nil, !isConfiguringSession {
                // 合并同轮多次切换，避免风格面板连点触发重复重建
                if !pendingStyleSessionRebuild {
                    pendingStyleSessionRebuild = true
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self else { return }
                        self.pendingStyleSessionRebuild = false
                        guard self.captureMode == .single, self.singleCameraPosition == .back,
                              self.singlePhotoSessionActive, self.isCameraConfigured,
                              !self.isConfiguringSession, self.canSwitchShootingMode,
                              self.mainPreviewViewRef != nil else { return }
                        let wantStream = BeautyFilterManager.needsProcessing(self.effectiveBeautySnapshot())
                        let hasStreamNow = self.singleVideoDataOutput != nil
                        if wantStream != hasStreamNow {
                            self.rebuildActiveCameraSession()
                        }
                    }
                }
                return
            }
        }
        // Toggle between hardware preview layer and beauty overlay based on settings
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.captureMode == .single {
                if self.singlePhotoSessionActive && self.singleVideoDataOutput == nil {
                    // 拍照专用会话且无 BGRA 数据流：硬件预览保持常亮，避免切风格后黑屏
                    self.frontPreviewLayer?.isHidden = false
                    self.beautyOverlayLayer?.isHidden = true
                } else {
                    self.frontPreviewLayer?.isHidden = needsBeauty
                    self.beautyOverlayLayer?.isHidden = !needsBeauty
                }
            } else {
                self.pipCameraPreviewLayer?.isHidden = needsBeauty
                self.beautyOverlayLayer?.isHidden = !needsBeauty
            }
        }
    }

    /// 实际生效的美颜设置快照（预览与导出共用）。    /// 基础人像美颜（脸部分区磨皮 + 美白/调色）对全部用户开放（默认关闭，可在设置开启）；
    /// 滤镜风格与局部精修仍为 Pro 能力，未解锁时在此统一剥离，
    /// 避免「预览有、导出没有」或「Pro 过期后仍免费使用」的不一致。
    /// 注意：仅清洗生效快照，原始字段仍由 persistBeautySettings 原样持久化。
    // 预览小窗当前锚点（中心点相对预览容器的比例 0..1）：拖动/点按即时同步进来，
    // 拍照与视频合成按同一比例摆窗；nil = 用户未移动过，合成回退右上角默认位。
    private(set) var currentPiPAnchor: CGPoint?
    func setPiPAnchor(_ anchor: CGPoint) {
        currentPiPAnchor = anchor
    }

    func effectiveBeautySnapshot() -> BeautyFilterManager.Settings {
        var s = beautySnapshotForBake()
        // 美颜只作用于前置摄像头：单摄后置镜头时不生效（双摄恒有自拍流，不受影响）。
        // 收口在生效快照里，实时预览 / 拍照 / 烘片自动同口径，避免「预览没磨皮、成片有」类分叉。
        if captureMode == .single && singleCameraPosition != .front {
            s.beautyEnabled = false
        }
        guard !PurchaseManager.shared.isPro else { return s }
        s.filterStyleID = FilterStyle.original.rawValue
        s.lipTintEnabled = false
        return s
    }

    /// 当前美颜/滤镜设置的快照，供录制后烘片（EffectBaker）使用。
    func beautySnapshotForBake() -> BeautyFilterManager.Settings {
        let style = FilterStyle(rawValue: filterStyleID) ?? .original
        return BeautyFilterManager.Settings(
            beautyEnabled: beautyEnabled,
            beautyIntensity: beautyIntensity,
            filterStyleID: style.rawValue,
            lipTintEnabled: lipTintEnabled,
            retouchIntensity: retouchIntensity
        )
    }

    /// 模式条 / 风格库切换滤镜风格的统一入口：写入并发布后立刻同步实时预览与持久化，
    /// 避免调用方漏掉 `syncBeautySettings()` 造成「预览没变、导出变了」这类半生效。
    func selectFilterStyle(_ style: FilterStyle) {
        guard filterStyleID != style.rawValue else { return }
        filterStyleID = style.rawValue
        syncBeautySettings()
    }

    /// 实际生效的小窗相框：非 Pro 回落经典（与 effectiveBeautySnapshot 的 Pro 剥离同口径）。
    var effectivePipFrame: PiPFrameStyle {
        let style = PiPFrameStyle(rawValue: pipFrameID) ?? .classic
        if !style.isFree && !PurchaseManager.shared.isPro { return .classic }
        return style
    }

    func selectPipFrame(_ style: PiPFrameStyle) {
        guard pipFrameID != style.rawValue else { return }
        pipFrameID = style.rawValue
        UserDefaults.standard.set(style.rawValue, forKey: "pipFrameID")
        NotificationCenter.default.post(name: .cameraManagerSettingsChanged, object: nil)
    }

    var effectivePipFrameColor: PiPFrameColor {
        PiPFrameColor(rawValue: pipFrameColorID) ?? .original
    }

    func selectPipFrameColor(_ color: PiPFrameColor) {
        guard pipFrameColorID != color.rawValue else { return }
        pipFrameColorID = color.rawValue
        UserDefaults.standard.set(color.rawValue, forKey: "pipFrameColorID")
        NotificationCenter.default.post(name: .cameraManagerSettingsChanged, object: nil)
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
        if captureMode == .single {
            guard !isRecording, !isProcessing, !isCountingDown, !isCapturingPhoto else { return }
            singleCameraPosition = singleCameraPosition == .front ? .back : .front
            UserDefaults.standard.set(singleCameraPosition == .front ? "front" : "back", forKey: "singleCameraPosition")
            rebuildActiveCameraSession()
            // 换前后置后重推生效快照：实时管线里的滤镜管理器要立刻反映美颜门控
            syncBeautySettings()
            return
        }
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

            previewLayer.frame = pipVideoFrame(for: pipView)
            pipView.layer.addSublayer(previewLayer)
        } else {
            // Normal: rear (previewLayer) on main, selfie+beauty (renderLayer) + hardware preview on pip
            previewLayer.frame = mainView.bounds
            mainView.layer.addSublayer(previewLayer)

            let photoFrame = pipVideoFrame(for: pipView)
            renderLayer.frame = photoFrame
            pipView.layer.addSublayer(renderLayer)
            if let pipLayer = pipCameraPreviewLayer {
                pipLayer.frame = photoFrame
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

    func selectSingleLens(_ lens: SingleLens) {
        guard canSwitchSingleLens, lens != singleLens else { return }
        guard availableSingleLenses.contains(lens) else { return }
        singleLens = lens
        UserDefaults.standard.set(lens.rawValue, forKey: "singleLens")
        guard let camera = singleCamera else { return }
        sessionQueue.async {
            do {
                try camera.lockForConfiguration()
                let clamped = Self.applySingleLens(lens, to: camera, ramping: true)
                self.currentZoomFactor = clamped
                camera.unlockForConfiguration()
            } catch {
                print("Failed to switch single lens: \(error)")
            }
        }
    }

    /// Live-apply the front-camera mirroring setting to the active session's
    /// video connections (preview, video output, photo output).
    func applyMirrorSettingsToActiveSession() {
        let mirror = mirrorFrontCamera
        let single = singleSession
        let multi = multiCamSession
        sessionQueue.async {
            for session in [single, multi].compactMap({ $0 }) {
                session.beginConfiguration()
                for connection in session.connections where connection.isVideoMirroringSupported {
                    let isFront = connection.inputPorts.contains {
                        $0.mediaType == .video && $0.sourceDevicePosition == .front
                    }
                    guard isFront else { continue }
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = mirror
                }
                session.commitConfiguration()
            }
        }
    }

    /// 分辨率/帧率变化是否需要重建会话。运行中原地改 multiCam activeFormat + frameDuration 会抛
    /// NSException 崩溃（setActiveVideoMinFrameDuration），统一改为重建会话（与切双摄/单摄同路径）。
    nonisolated private static func cameraFormatNeedsUpdate(
        _ camera: AVCaptureDevice,
        settings: RecordingSettings,
        preferMultiCam: Bool
    ) -> Bool {
        guard let target = selectVideoFormat(
            for: camera,
            resolution: settings.resolution,
            frameRate: settings.frameRate,
            preferMultiCam: preferMultiCam
        ) else { return false }
        // 直接比 Format 对象身份：同尺寸不同帧率能力的两个 Format 的 formatDescription 可能相等，
        // 再用 activeVideoMinFrameDuration 比对会在“多摄未显式设帧时长”时误判并反复重建会话。
        return camera.activeFormat !== target
    }

    private func formatChangeRequiresRebuild(_ settings: RecordingSettings) -> Bool {
        if captureMode == .single {
            if singlePhotoSessionActive { return false }
            guard let camera = singleCamera else { return false }
            return Self.cameraFormatNeedsUpdate(camera, settings: settings, preferMultiCam: false)
        }
        for camera in [backCamera, frontCamera].compactMap({ $0 }) {
            if Self.cameraFormatNeedsUpdate(camera, settings: settings, preferMultiCam: true) {
                return true
            }
        }
        return false
    }

    func applySettings() {
        guard !isRecording else { return }
        let currentSettings = self.settings
        if formatChangeRequiresRebuild(currentSettings), isCameraConfigured, mainPreviewViewRef != nil {
            rebuildActiveCameraSession()
            return
        }
        if captureMode == .single {
            let camera = singleCamera
            let output = singleMovieOutput
            let session = singleSession
            let bias = exposureBias
            sessionQueue.async {
                session?.beginConfiguration()
                Self.applyCameraSettings(currentSettings, to: camera, preferMultiCam: false, applyFormat: false)
                if let camera = camera {
                    do {
                        try camera.lockForConfiguration()
                        let maxZoom = Self.maxSingleZoomFactor(for: camera)
                        camera.videoZoomFactor = Self.clampZoom(
                            self.currentZoomFactor,
                            min: camera.minAvailableVideoZoomFactor,
                            max: maxZoom
                        )
                        let deviceBias = Self.clampExposureBias(
                            bias,
                            lower: camera.minExposureTargetBias,
                            upper: camera.maxExposureTargetBias
                        )
                        if deviceBias != 0 {
                            camera.setExposureTargetBias(deviceBias, completionHandler: nil)
                        }
                        camera.unlockForConfiguration()
                    } catch {
                        print("Failed to restore zoom/exposure: \(error)")
                    }
                }
                Self.applyMovieOutputSettings(currentSettings, frontOutput: output, backOutput: nil)
                session?.commitConfiguration()
            }
            return
        }
        let backCam = self.backCamera
        let frontCam = self.frontCamera
        let frontOutput = self.frontMovieOutput
        let backOutput = self.backMovieOutput
        let session = self.multiCamSession
        sessionQueue.async {
            session?.beginConfiguration()
            Self.applyCameraSettings(currentSettings, to: backCam, applyFormat: false)
            Self.applyCameraSettings(currentSettings, to: frontCam, applyFormat: false)
            Self.applyMovieOutputSettings(currentSettings, frontOutput: frontOutput, backOutput: backOutput)
            session?.commitConfiguration()
        }
    }

    nonisolated private static func applyCameraSettings(
        _ settings: RecordingSettings,
        to device: AVCaptureDevice?,
        preferMultiCam: Bool = true,
        applyFormat: Bool = true
    ) {
        guard let device = device else { return }

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            // Resolution + frame rate: select a matching multi-cam capable format.
            // 拍照专用会话保持 4:3 拍照格式，不在这里被重选回录像格式。
            if applyFormat, let format = selectVideoFormat(
                for: device,
                resolution: settings.resolution,
                frameRate: settings.frameRate,
                preferMultiCam: preferMultiCam
            ) {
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

    /// 画中画布局下小窗视频层的实际内容区：贴纸相框要铺满边框内的照片区（保持 16:9 零裁切），
    /// 其余款式与分屏布局直接铺满整个小窗视图。
    private func pipVideoFrame(for pipView: UIView) -> CGRect {
        guard currentLayout == .pictureInPicture else { return pipView.bounds }
        let style = effectivePipFrame
        guard style.isSticker else { return pipView.bounds }
        return style.frameLayout(in: CGRect(origin: .zero, size: pipView.bounds.size)).photo
    }

    func updatePreviewFrames(mainPreviewView: UIView, pipPreviewView: UIView) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.captureMode == .single {
                self.frontPreviewLayer?.frame = mainPreviewView.bounds
                self.beautyOverlayLayer?.frame = mainPreviewView.bounds
                return
            }
            if self.isCamerasSwapped {
                // Swapped: renderLayer + pipPreviewLayer on main, previewLayer on pip
                self.beautyOverlayLayer?.frame = mainPreviewView.bounds
                self.pipCameraPreviewLayer?.frame = mainPreviewView.bounds
                self.frontPreviewLayer?.frame = pipPreviewView.bounds
            } else {
                // Normal: previewLayer on main, renderLayer + pipPreviewLayer on pip
                self.frontPreviewLayer?.frame = mainPreviewView.bounds
                let photoFrame = self.pipVideoFrame(for: pipPreviewView)
                self.beautyOverlayLayer?.frame = photoFrame
                self.pipCameraPreviewLayer?.frame = photoFrame
            }
        }
    }

    // MARK: - Tap to Focus & Exposure

    nonisolated static func clampExposureBias(_ value: Float, lower: Float, upper: Float) -> Float {
        guard value.isFinite else { return 0 }
        let lo = Swift.min(lower, upper)
        let hi = Swift.max(lower, upper)
        return Swift.max(lo, Swift.min(value, hi))
    }

    private func scheduleExposureControlHide(after delay: TimeInterval) {
        exposureControlGeneration += 1
        let generation = exposureControlGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.exposureControlGeneration == generation else { return }
            self.showExposureControl = false
        }
    }

    /// Focus at a normalized point (0...1) on the main camera and reveal the
    /// exposure compensation control.
    func focusAtPoint(_ point: CGPoint) {
        let device = activeCameraDevice
        guard let device = device else { return }
        if isFocusExposureLocked {
            isFocusExposureLocked = false
        }
        showExposureControl = true
        scheduleExposureControlHide(after: 4.0)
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

    /// Adjust exposure compensation in EV (UI range ±2). The value is clamped
    /// again to the active device's supported range before applying.
    func setExposureBias(_ value: Float) {
        let clamped = Self.clampExposureBias(value, lower: -2, upper: 2)
        exposureBias = clamped
        showExposureControl = true
        scheduleExposureControlHide(after: 3.0)
        let device = activeCameraDevice
        sessionQueue.async {
            guard let device = device else { return }
            do {
                try device.lockForConfiguration()
                let deviceBias = Self.clampExposureBias(
                    clamped,
                    lower: device.minExposureTargetBias,
                    upper: device.maxExposureTargetBias
                )
                device.setExposureTargetBias(deviceBias, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                print("Failed to set exposure bias: \(error)")
            }
        }
    }

    /// Lock or release AE/AF at the current subject point.
    func toggleFocusExposureLock() {
        guard isCameraConfigured else { return }
        isFocusExposureLocked.toggle()
        let locked = isFocusExposureLocked
        showExposureControl = true
        scheduleExposureControlHide(after: locked ? 6.0 : 3.0)
        let device = activeCameraDevice
        sessionQueue.async {
            guard let device = device else { return }
            do {
                try device.lockForConfiguration()
                if locked {
                    if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                    if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                } else {
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                }
                device.unlockForConfiguration()
            } catch {
                print("Failed to toggle focus/exposure lock: \(error)")
            }
        }
    }

    // MARK: - Pinch to Zoom

    /// Running zoom factor. Only touched on `sessionQueue` so pinch updates,
    /// zoomEnd and cleanUp never race each other.
    private var currentZoomFactor: CGFloat = 1.0

    /// Clamp a requested zoom factor into the device-supported range [min, max].
    /// Pure helper so the clamping rule can be unit-tested without a camera.
    nonisolated static func clampZoom(_ value: CGFloat, min minZoom: CGFloat = 1.0, max maxZoom: CGFloat) -> CGFloat {
        let lower = minZoom.isFinite && minZoom > 0 ? minZoom : 1.0
        let upper = max(lower, maxZoom.isFinite ? maxZoom : lower)
        guard value.isFinite else { return lower }
        return max(lower, min(value, upper))
    }

    /// Zoom the main (back) camera by a given multiplier relative to the current zoom.
    func zoom(factor: CGFloat) {
        guard let device = activeCameraDevice else { return }
        guard factor.isFinite, factor > 0 else { return }
        let recordingNow = isRecording
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                let virtual = Self.isVirtualMultiWideDevice(device.deviceType)
                // 虚拟多摄设备锁定某个物理镜头后 minAvailableVideoZoomFactor 会被抬高，捏合基准仍从 1.0 起算
                let minZoom: CGFloat = virtual ? 1.0 : device.minAvailableVideoZoomFactor
                let maxZoom = Self.maxSingleZoomFactor(for: device)
                // Base on the factor we last applied (tracked here on sessionQueue),
                // not on a main-thread snapshot, so rapid pinch events don't compound.
                let newFactor = Self.clampZoom(self.currentZoomFactor * factor, min: minZoom, max: maxZoom)
                var newLens: SingleLens?
                if virtual, !recordingNow {
                    let switches = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
                    let wideBase = Self.wideBaseZoom(deviceType: device.deviceType, minZoom: 1.0, switchOverFactors: switches)
                    let teleSwitch = switches.first { $0.isFinite && $0 > wideBase }
                    let lens: SingleLens
                    if let tele = teleSwitch, newFactor >= tele {
                        lens = .telephoto
                    } else if newFactor >= wideBase {
                        lens = newFactor >= wideBase * 1.5 ? .double : .wide
                    } else {
                        lens = .ultraWide
                    }
                    newLens = lens
                    // 捏合跨过切换倍率时同步把物理镜头锁到对应 constituent（否则缩小只会停在当前镜头数字变焦）；
                    // 仅当物理镜头确实变化时才调用锁定接口，避免连续捏合反复触发管线重配。
                    if #available(iOS 27.0, *),
                       device.isPrimaryConstituentDeviceSwitchingBehaviorLockedWithDeviceSupported,
                       let type = Self.singleLensConstituentType(for: lens),
                       device.activePrimaryConstituent?.deviceType != type,
                       let constituent = device.constituentDevices.first(where: { $0.deviceType == type }) {
                        device.setPrimaryConstituentDeviceSwitchingBehaviorLockedWith(constituent)
                    }
                }
                device.videoZoomFactor = newFactor
                self.currentZoomFactor = newFactor
                device.unlockForConfiguration()
                if let lens = newLens {
                    DispatchQueue.main.async {
                        if self.singleLens != lens {
                            self.singleLens = lens
                            UserDefaults.standard.set(lens.rawValue, forKey: "singleLens")
                        }
                    }
                }
            } catch {
                print("Failed to zoom: \(error)")
            }
        }
    }

    /// Call when pinch gesture ends. The final zoom level is already stored on
    /// `sessionQueue` by `zoom(factor:)`, so nothing needs to be read from the
    /// device on the main thread here.
    func zoomEnd() {}

    // MARK: - 实时字幕（录制期流式端侧识别）

    /// 给会话挂一路音频数据输出，把麦克风 LPCM 采样旁路给流式字幕识别；
    /// 录制仍由 movie output 的音频连接负责，这里只读不写。
    nonisolated private static func attachCaptionAudioOutput(
        to session: AVCaptureSession,
        audioPorts: [AVCaptureInput.Port]
    ) -> AVCaptureAudioDataOutput? {
        let output = AVCaptureAudioDataOutput()
        guard session.canAddOutput(output) else {
            print("[Captions] caption audio output rejected")
            return nil
        }
        session.addOutputWithNoConnections(output)
        let conn = AVCaptureConnection(inputPorts: audioPorts, output: output)
        guard session.canAddConnection(conn) else {
            session.removeOutput(output)
            print("[Captions] caption audio connection rejected")
            return nil
        }
        session.addConnection(conn)
        output.setSampleBufferDelegate(CaptionAudioTap.shared, queue: CaptionAudioTap.shared.queue)
        return output
    }

    /// 录制开始时启动屏幕实时字幕（Pro 且开启字幕才启动；未授权时请求后补开）。
    private func startLiveCaptionIfNeeded() {
        guard captionsEnabled, PurchaseManager.shared.isPro else { return }
        liveCaptionText = nil
        if LiveCaptionStream.hasSpeechAuthorization {
            startLiveCaptionStream()
        } else if LiveCaptionStream.isSpeechAuthorizationUndetermined {
            CaptionManager.shared.requestAuthorization { [weak self] state in
                guard state == .authorized else { return }
                Task { @MainActor in
                    guard let self = self, self.isRecording else { return }
                    self.startLiveCaptionStream()
                }
            }
        }
    }

    private func startLiveCaptionStream() {
        let started = LiveCaptionStream.shared.start(language: captionLanguage) { [weak self] text in
            guard let self = self, self.isRecording else { return }
            self.liveCaptionText = text
        }
        if !started {
            print("[Captions] live recognition unavailable on this device/locale")
        }
    }

    private func stopLiveCaption() {
        LiveCaptionStream.shared.stop()
        if liveCaptionText != nil { liveCaptionText = nil }
    }

    /// Stops and releases the active capture session (dual or single) and its layers.
    /// Keeps preview view refs when switching modes so the new session can attach to them.
    private func clearActiveSession(clearPreviewViewRefs: Bool) {
        let multi = multiCamSession
        let single = singleSession
        let queue = sessionQueue
        singleModeGate.setEnabled(false)

        beautyVideoDataOutput?.setSampleBufferDelegate(nil, queue: nil)
        rearVideoDataOutput?.setSampleBufferDelegate(nil, queue: nil)
        singleVideoDataOutput?.setSampleBufferDelegate(nil, queue: nil)
        captionAudioOutput?.setSampleBufferDelegate(nil, queue: nil)
        stopLiveCaption()
        photoFrameStore.clear()
        videoProcessingQueue.async {
            self.beautyFilterManager.resetFaceTracking()
        }
        frontPreviewLayer?.removeFromSuperlayer()
        backPreviewLayer?.removeFromSuperlayer()
        pipCameraPreviewLayer?.removeFromSuperlayer()
        physicalFrontPreviewLayer?.removeFromSuperlayer()
        beautyOverlayLayer?.removeFromSuperlayer()

        for camera in [physicalBackCamera, singleCamera].compactMap({ $0 }) {
            if camera.hasTorch && camera.torchMode != .off {
                do {
                    try camera.lockForConfiguration()
                    camera.torchMode = .off
                    camera.unlockForConfiguration()
                } catch {
                    print("Failed to turn off torch: \(error)")
                }
            }
        }

        photoCaptureGeneration += 1
        photoCaptureAdapters = []
        photoPairDelivered = true
        singlePhotoDelivered = true

        multiCamSession = nil
        singleSession = nil
        frontMovieOutput = nil
        backMovieOutput = nil
        singleMovieOutput = nil
        frontInput = nil
        backInput = nil
        audioInput = nil
        captionAudioOutput = nil
        singleInput = nil
        singleAudioInput = nil
        frontCamera = nil
        backCamera = nil
        singleCamera = nil
        physicalBackCamera = nil
        // 预览层不能在主线程释放：AVCaptureVideoPreviewLayer 的 dealloc 会同步等会话图重建
        // （_commitConfigurationAndSkipWait），App 退出时主线程被卡死 >5s 会被看门狗
        // 0x8BADF00D 杀掉（2026-12-31 14:19 崩溃日志）。交给 sessionQueue 在 stopRunning 之后释放。
        let stalePreviewLayers: [AVCaptureVideoPreviewLayer] = [
            frontPreviewLayer, backPreviewLayer, pipCameraPreviewLayer, physicalFrontPreviewLayer
        ].compactMap { $0 }
        frontPreviewLayer = nil
        backPreviewLayer = nil
        pipCameraPreviewLayer = nil
        physicalFrontPreviewLayer = nil
        beautyOverlayLayer = nil
        queue.async {
            multi?.stopRunning()
            single?.stopRunning()
            stalePreviewLayers.forEach { $0.session = nil }
            self.currentZoomFactor = 1.0
        }
        beautyVideoDataOutput = nil
        rearVideoDataOutput = nil
        singleVideoDataOutput = nil
        singlePhotoOutput = nil
        rearPhotoOutput = nil
        selfiePhotoOutput = nil
        photoOutputsConfigured = false
        singlePhotoSessionActive = false
        pendingStyleSessionRebuild = false
        isConfiguringSession = false
        isCapturingPhoto = false
        photoFlash = false
        exposureControlGeneration += 1
        showExposureControl = false
        exposureBias = 0
        isFocusExposureLocked = false

        if clearPreviewViewRefs {
            mainPreviewViewRef = nil
            pipPreviewViewRef = nil
        }
    }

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

        stopLiveCaption()
        clearActiveSession(clearPreviewViewRefs: true)

        photoToastWorkItem?.cancel()
        photoToastWorkItem = nil
        photoToastMessage = nil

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
        flashMode = .off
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

    /// Called when both front and back (or single) recordings are complete
    private func handleAllRecordingsCompleted() {
        stopLiveCaption()
        let urls = completedRecordingURLs
        let currentSettings = settings
        let layout = recordingLayout

        if recordingMode == .single {
            guard let singleURL = urls.first(where: { $0.lastPathComponent.hasPrefix("single_") }) else {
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
                await self.runSingleRecordingPipeline(url: singleURL, settings: currentSettings)
            }
            return
        }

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
        // 基础人像美颜对所有用户烘入（开启与否跟随用户设置）；滤镜/精修等进阶项已由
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

        // Stage D: 合成成片 —— 单次编码：主画面 + 人像 + 美颜/滤镜 + 字幕 + 水印，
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

    /// Single-camera post-recording flow: produce one finished video from the single raw clip.
    /// 1. (Optional) transcribe audio for captions (Pro)
    /// 2. (Optional) bake beauty/filter/background/captions via EffectBaker
    /// 3. (Optional) burn watermark
    /// 4. Crop to the selected aspect ratio (or export 9:16 + 16:9 when Pro dual-aspect is on) and save
    private func runSingleRecordingPipeline(url rawURL: URL, settings currentSettings: RecordingSettings) async {
        let snapshot = effectiveBeautySnapshot()
        let pro = PurchaseManager.shared.isPro
        let effectsOn = BeautyFilterManager.needsProcessing(snapshot)
        let wantCaptions = captionsEnabled && pro
        let cropTemplate = currentAspectRatio

        final class Box {
            var currentURL: URL
            var outputs: [URL] = []
            var captionSegments: [CaptionSegment] = []
            var keptURLs: Set<URL> = []
            var disposableURLs: Set<URL> = []
            var captionLanguage: CaptionLanguage = .auto

            init(currentURL: URL) {
                self.currentURL = currentURL
            }
        }
        let box = Box(currentURL: rawURL)
        box.captionLanguage = captionLanguage

        var stages: [() async -> Void] = []

        if wantCaptions {
            stages.append { [weak self] in
                guard let self = self else { return }
                do {
                    box.captionSegments = try await CaptionManager.shared.transcribe(
                        audioFileURL: box.currentURL, language: box.captionLanguage)
                } catch {
                    print("Caption transcribe failed: \(error.localizedDescription)")
                    box.captionSegments = []
                }
            }
        }

        if effectsOn || wantCaptions {
            stages.append { [weak self] in
                guard let self = self else { return }
                let segs = box.captionSegments
                guard effectsOn || !segs.isEmpty else { return }
                let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let timestamp = Int(Date().timeIntervalSince1970 * 1000)
                let bakedURL = documentsPath.appendingPathComponent("single_baked_\(timestamp).mp4")
                do {
                    _ = try await EffectBaker.bake(
                        inputURL: box.currentURL,
                        settings: snapshot,
                        captions: segs,
                        outputURL: bakedURL,
                        progress: { [weak self] p in
                            Task { @MainActor in self?.reportExportProgress(local: p) }
                        }
                    )
                    box.disposableURLs.insert(box.currentURL)
                    box.currentURL = bakedURL
                    box.disposableURLs.insert(bakedURL)
                } catch {
                    print("Effect bake failed: \(error.localizedDescription)")
                    try? FileManager.default.removeItem(at: bakedURL)
                    Task { @MainActor in self.exportMessage = L10n.effectBakeFailed }
                }
            }
        }

        // Crop to the requested aspect ratio before watermarking so overlays are
        // positioned against the final frame and never clipped by a later crop.
        stages.append { [weak self] in
            guard let self = self else { return }
            if currentSettings.enableDualAspectRatio {
                let processor = VideoProcessor()
                do {
                    let results = try await processor.processVideo(
                        inputURL: box.currentURL,
                        progressHandler: { [weak self] p in
                            Task { @MainActor in self?.reportExportProgress(local: p) }
                        }
                    )
                    box.disposableURLs.insert(box.currentURL)
                    box.outputs = results
                    for url in results { box.disposableURLs.insert(url) }
                } catch {
                    print("Single dual-aspect export failed, saving original: \(error.localizedDescription)")
                    box.outputs = [box.currentURL]
                }
            } else if cropTemplate != .original {
                let processor = VideoProcessor()
                do {
                    let cropped = try await processor.processVideo(
                        inputURL: box.currentURL,
                        aspectRatio: cropTemplate,
                        progressHandler: { [weak self] p in
                            Task { @MainActor in self?.reportExportProgress(local: p) }
                        }
                    )
                    box.disposableURLs.insert(box.currentURL)
                    box.outputs = [cropped]
                    box.disposableURLs.insert(cropped)
                } catch {
                    print("Single aspect crop failed, saving original: \(error.localizedDescription)")
                    box.outputs = [box.currentURL]
                }
            } else {
                box.outputs = [box.currentURL]
            }
        }

        if recordingShowWatermark {
            stages.append { [weak self] in
                guard let self = self else { return }
                var watermarkedOutputs: [URL] = []
                for url in box.outputs {
                    do {
                        let watermarked = try await self.applyWatermarkToVideo(
                            inputURL: url,
                            progressHandler: { [weak self] p in
                                Task { @MainActor in self?.reportExportProgress(local: p) }
                            }
                        )
                        box.disposableURLs.insert(url)
                        box.disposableURLs.insert(watermarked)
                        watermarkedOutputs.append(watermarked)
                    } catch {
                        print("Single watermark failed: \(error.localizedDescription)")
                        watermarkedOutputs.append(url)
                    }
                }
                box.outputs = watermarkedOutputs
            }
        }

        stages.append { [weak self] in
            guard let self = self else { return }
            for url in box.outputs {
                self.saveToAlbum(url: url)
                box.keptURLs.insert(url)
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

        let fm = FileManager.default
        var removable = box.disposableURLs
        removable.subtract(box.keptURLs)
        for url in removable where fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
        }
    }

    /// 单次编码合成成片：把主画面、人像、美颜/滤镜、字幕、水印一并烘进一个 AVAssetWriter 会话。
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
                frame: effectivePipFrame,
                frameColor: effectivePipFrameColor,
                pipAnchor: currentPiPAnchor,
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
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let outputURL = documentsPath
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
        } else if sourcePosition == .front {
            photoFrameStore.setSelfie(pixelBuffer)
        } else {
            return
        }
        // Dual mode: the main rear preview is hardware-rendered and never processed.
        // Single mode: whichever lens is active goes through the beauty pipeline.
        if !singleModeGate.isEnabled() && sourcePosition == .back {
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

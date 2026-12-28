import Foundation

/// A saved recording preset containing all recording parameters
struct RecordingPreset: Codable, Identifiable {
    var id: String
    var name: String
    var resolution: VideoResolution
    var frameRate: VideoFrameRate
    var codec: VideoCodec
    var bitrate: VideoBitrate
    var stabilizeVideo: Bool
    var lockExposure: Bool
    var lockFocus: Bool
    var lockWhiteBalance: Bool
    var enableMicrophone: Bool
    var enableDualAspectRatio: Bool
    var aspectRatio: AspectRatioTemplate
    var beautyEnabled: Bool
    var beautyIntensity: Float
    var naturalFilterEnabled: Bool
    // 新增美颜能力（可选，兼容旧预设 JSON）
    var filterStyleID: String?
    var eyeBrightenEnabled: Bool?
    var lipTintEnabled: Bool?
    var teethWhitenEnabled: Bool?
    var retouchIntensity: Float?
    // 虚拟背景 / 实时字幕（可选，兼容旧预设 JSON）
    var backgroundModeRaw: String?
    var captionsEnabled: Bool?
    var captionLanguageRaw: String?
    var showWatermark: Bool
    var watermarkText: String
    var showTimeWatermark: Bool
    var watermarkPosition: WatermarkPosition
    var isBuiltIn: Bool
    
    /// Whether applying this preset would activate any Pro-only capability.
    /// Used to gate preset application behind the paywall.
    var requiresPro: Bool {
        if resolution == .r4K || resolution == .r2_7K { return true }
        if frameRate == .fps60 { return true }
        if codec == .h265 { return true }
        if stabilizeVideo || lockExposure || lockFocus || lockWhiteBalance { return true }
        if enableDualAspectRatio { return true }
        if showWatermark || !watermarkText.isEmpty { return true }
        // 基础人像美颜（beautyEnabled/beautyIntensity）对全部用户开放，不计入 Pro 依赖。
        if naturalFilterEnabled { return true }
        if (filterStyleID ?? "original") != "original" { return true }
        if (eyeBrightenEnabled ?? false) || (lipTintEnabled ?? false) || (teethWhitenEnabled ?? false) { return true }
        if (backgroundModeRaw ?? "off") != "off" { return true }
        if captionsEnabled ?? false { return true }
        return false
    }

    /// Returns the localized display name for built-in presets, or custom name for user presets
    var displayName: String {
        guard isBuiltIn else { return name }
        // Map built-in preset IDs to their localized names
        switch id {
        case "builtin_high":
            return L10n.presetHighQuality
        case "builtin_standard":
            return L10n.presetStandard
        case "builtin_space_saver":
            return L10n.presetSpaceSaver
        default:
            return name
        }
    }

    init(
        id: String = UUID().uuidString,
        name: String,
        resolution: VideoResolution = .r1080P,
        frameRate: VideoFrameRate = .fps30,
        codec: VideoCodec = .h264,
        bitrate: VideoBitrate = .high,
        stabilizeVideo: Bool = true,
        lockExposure: Bool = false,
        lockFocus: Bool = false,
        lockWhiteBalance: Bool = false,
        enableMicrophone: Bool = true,
        enableDualAspectRatio: Bool = false,
        aspectRatio: AspectRatioTemplate = .original,
        beautyEnabled: Bool = BeautyFilterManager.defaultBeautyEnabled,
        beautyIntensity: Float = BeautyFilterManager.defaultBeautyIntensity,
        naturalFilterEnabled: Bool = false,
        filterStyleID: String? = nil,
        eyeBrightenEnabled: Bool? = nil,
        lipTintEnabled: Bool? = nil,
        teethWhitenEnabled: Bool? = nil,
        retouchIntensity: Float? = nil,
        backgroundModeRaw: String? = nil,
        captionsEnabled: Bool? = nil,
        captionLanguageRaw: String? = nil,
        showWatermark: Bool = false,
        watermarkText: String = "",
        showTimeWatermark: Bool = false,
        watermarkPosition: WatermarkPosition = .bottomRight,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.resolution = resolution
        self.frameRate = frameRate
        self.codec = codec
        self.bitrate = bitrate
        self.stabilizeVideo = stabilizeVideo
        self.lockExposure = lockExposure
        self.lockFocus = lockFocus
        self.lockWhiteBalance = lockWhiteBalance
        self.enableMicrophone = enableMicrophone
        self.enableDualAspectRatio = enableDualAspectRatio
        self.aspectRatio = aspectRatio
        self.beautyEnabled = beautyEnabled
        self.beautyIntensity = beautyIntensity
        self.naturalFilterEnabled = naturalFilterEnabled
        self.filterStyleID = filterStyleID
        self.eyeBrightenEnabled = eyeBrightenEnabled
        self.lipTintEnabled = lipTintEnabled
        self.teethWhitenEnabled = teethWhitenEnabled
        self.retouchIntensity = retouchIntensity
        self.backgroundModeRaw = backgroundModeRaw
        self.captionsEnabled = captionsEnabled
        self.captionLanguageRaw = captionLanguageRaw
        self.showWatermark = showWatermark
        self.watermarkText = watermarkText
        self.showTimeWatermark = showTimeWatermark
        self.watermarkPosition = watermarkPosition
        self.isBuiltIn = isBuiltIn
    }
}

// Make enums Codable
extension VideoResolution: Codable {}
extension VideoFrameRate: Codable {}
extension VideoCodec: Codable {}
extension VideoBitrate: Codable {}

/// Manages saving, loading, and deleting recording presets
class PresetManager: ObservableObject {
    @Published var presets: [RecordingPreset] = []

    private let storageKey = "com.miduo.DualMirrorRecorder.recordingPresets"

    static let shared = PresetManager()

    init() {
        loadPresets()
        if presets.isEmpty {
            createDefaultPresets()
        }
    }

    // MARK: - Public API

    func save(preset: RecordingPreset) {
        if let index = presets.firstIndex(where: { $0.id == preset.id }) {
            presets[index] = preset
        } else {
            presets.append(preset)
        }
        persist()
    }

    func delete(id: String) {
        presets.removeAll { $0.id == id && !$0.isBuiltIn }
        persist()
    }

    func loadAll() -> [RecordingPreset] {
        return presets
    }

    @MainActor
    func apply(preset: RecordingPreset, to cameraManager: CameraManager) {
        cameraManager.settings.resolution = preset.resolution
        cameraManager.settings.frameRate = preset.frameRate
        cameraManager.settings.codec = preset.codec
        cameraManager.settings.bitrate = preset.bitrate
        cameraManager.settings.stabilizeVideo = preset.stabilizeVideo
        cameraManager.settings.lockExposure = preset.lockExposure
        cameraManager.settings.lockFocus = preset.lockFocus
        cameraManager.settings.lockWhiteBalance = preset.lockWhiteBalance
        cameraManager.settings.enableMicrophone = preset.enableMicrophone
        cameraManager.settings.enableDualAspectRatio = preset.enableDualAspectRatio
        cameraManager.currentAspectRatio = preset.aspectRatio
        cameraManager.beautyEnabled = preset.beautyEnabled
        cameraManager.beautyIntensity = preset.beautyIntensity
        cameraManager.naturalFilterEnabled = preset.naturalFilterEnabled
        cameraManager.filterStyleID = preset.filterStyleID ?? FilterStyle.original.rawValue
        cameraManager.eyeBrightenEnabled = preset.eyeBrightenEnabled ?? false
        cameraManager.lipTintEnabled = preset.lipTintEnabled ?? false
        cameraManager.teethWhitenEnabled = preset.teethWhitenEnabled ?? false
        cameraManager.retouchIntensity = preset.retouchIntensity ?? 0.5
        cameraManager.backgroundMode = BeautyFilterManager.BackgroundMode(rawValue: preset.backgroundModeRaw ?? "off") ?? .off
        cameraManager.captionsEnabled = preset.captionsEnabled ?? false
        cameraManager.captionLanguage = CaptionLanguage(rawValue: preset.captionLanguageRaw ?? "auto") ?? .auto
        cameraManager.showWatermark = preset.showWatermark
        cameraManager.watermarkText = preset.watermarkText
        cameraManager.showTimeWatermark = preset.showTimeWatermark
        cameraManager.watermarkPosition = preset.watermarkPosition
        cameraManager.syncBeautySettings()
        cameraManager.applySettings()
    }

    @MainActor
    func createFromCurrent(name: String, cameraManager: CameraManager) -> RecordingPreset {
        let preset = RecordingPreset(
            name: name,
            resolution: cameraManager.settings.resolution,
            frameRate: cameraManager.settings.frameRate,
            codec: cameraManager.settings.codec,
            bitrate: cameraManager.settings.bitrate,
            stabilizeVideo: cameraManager.settings.stabilizeVideo,
            lockExposure: cameraManager.settings.lockExposure,
            lockFocus: cameraManager.settings.lockFocus,
            lockWhiteBalance: cameraManager.settings.lockWhiteBalance,
            enableMicrophone: cameraManager.settings.enableMicrophone,
            enableDualAspectRatio: cameraManager.settings.enableDualAspectRatio,
            aspectRatio: cameraManager.currentAspectRatio,
            beautyEnabled: cameraManager.beautyEnabled,
            beautyIntensity: cameraManager.beautyIntensity,
            naturalFilterEnabled: cameraManager.naturalFilterEnabled,
            filterStyleID: cameraManager.filterStyleID,
            eyeBrightenEnabled: cameraManager.eyeBrightenEnabled,
            lipTintEnabled: cameraManager.lipTintEnabled,
            teethWhitenEnabled: cameraManager.teethWhitenEnabled,
            retouchIntensity: cameraManager.retouchIntensity,
            backgroundModeRaw: cameraManager.backgroundMode.rawValue,
            captionsEnabled: cameraManager.captionsEnabled,
            captionLanguageRaw: cameraManager.captionLanguage.rawValue,
            showWatermark: cameraManager.showWatermark,
            watermarkText: cameraManager.watermarkText,
            showTimeWatermark: cameraManager.showTimeWatermark,
            watermarkPosition: cameraManager.watermarkPosition
        )
        save(preset: preset)
        return preset
    }

    // MARK: - Persistence

    private func loadPresets() {
        guard let data = UserDefaults.standard.data(forKey: storageKey) else { return }
        do {
            presets = try JSONDecoder().decode([RecordingPreset].self, from: data)
            // 迁移：旧版本创建的三个内置预设带着旧默认 beautyEnabled=false。
            // 内置预设不可被用户编辑，统一升级到「基础美颜默认开启」的新默认值；
            // 用户自建预设保留保存时自己的美颜设置。幂等：已是新默认则不改写。
            var migrated = false
            for i in presets.indices where presets[i].isBuiltIn && !presets[i].beautyEnabled {
                presets[i].beautyEnabled = BeautyFilterManager.defaultBeautyEnabled
                presets[i].beautyIntensity = BeautyFilterManager.defaultBeautyIntensity
                migrated = true
            }
            if migrated { persist() }
        } catch {
            print("Failed to load presets: \(error)")
        }
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(presets)
            UserDefaults.standard.set(data, forKey: storageKey)
        } catch {
            print("Failed to save presets: \(error)")
        }
    }

    private func createDefaultPresets() {
        let highQuality = RecordingPreset(
            id: "builtin_high",
            name: "high_quality",  // Internal identifier, not displayed
            resolution: .r4K,
            frameRate: .fps30,
            codec: .h265,
            bitrate: .high,
            stabilizeVideo: true,
            isBuiltIn: true
        )

        let standard = RecordingPreset(
            id: "builtin_standard",
            name: "standard",  // Internal identifier, not displayed
            resolution: .r1080P,
            frameRate: .fps30,
            codec: .h264,
            bitrate: .medium,
            stabilizeVideo: true,
            isBuiltIn: true
        )

        let spaceSaver = RecordingPreset(
            id: "builtin_space_saver",
            name: "space_saver",  // Internal identifier, not displayed
            resolution: .r1080P,
            frameRate: .fps24,
            codec: .h265,
            bitrate: .low,
            stabilizeVideo: false,
            isBuiltIn: true
        )

        presets = [highQuality, standard, spaceSaver]
        persist()
    }
}

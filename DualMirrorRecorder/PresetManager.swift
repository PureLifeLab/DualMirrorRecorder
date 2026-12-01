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
        if beautyEnabled || naturalFilterEnabled { return true }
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
        beautyEnabled: Bool = false,
        beautyIntensity: Float = 0.5,
        naturalFilterEnabled: Bool = false,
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

import SwiftUI

struct RecordingSettingsView: View {
    @ObservedObject var cameraManager: CameraManager
    @ObservedObject private var presetManager = PresetManager.shared
    @ObservedObject private var purchaseManager = PurchaseManager.shared
    @State private var showSavePresetAlert = false
    @State private var newPresetName = ""
    @State private var showPaywall = false
    @Environment(\.dismiss) private var dismiss

    // Local state to reduce SwiftUI updates
    @State private var localBeautyEnabled: Bool = BeautyFilterManager.defaultBeautyEnabled
    @State private var localBeautyIntensity: Float = BeautyFilterManager.defaultBeautyIntensity
    @State private var localFilterStyleID: String = FilterStyle.original.rawValue
    // 局部精修只剩唇色（亮眼/美牙实测无收益，已随能力下架）
    @State private var localLipTint: Bool = false
    @State private var localRetouchIntensity: Float = 0.5
    @State private var localBackgroundMode: BeautyFilterManager.BackgroundMode = .off
    @State private var localCaptionsEnabled: Bool = false
    @State private var localCaptionLanguage: CaptionLanguage = .auto
    @State private var localShowWatermark: Bool = false
    @State private var localWatermarkText: String = ""
    @State private var localShowTimeWatermark: Bool = false
    @State private var localWatermarkPosition: WatermarkPosition = .bottomRight
    @State private var localShowGridLines: Bool = false
    @State private var localShowLevel: Bool = false
    @State private var localMirrorFrontCamera: Bool = true

    var body: some View {
        NavigationView {
            List {
                presetSection
                beautySection
                watermarkSection
                videoSection
                audioSection
                captureAssistSection
                cameraControlSection
                if cameraManager.captureMode == .dual {
                    videoOutputSection
                } else {
                    singleOutputSection
                }
                processingSection
                aboutSection
            }
            .navigationTitle(L10n.settings)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .semanticTrailing) {
                    Button(L10n.done) {
                        applyLocalChanges()
                        dismiss()
                    }
                    .font(.body.bold())
                }
            }
            .alert(L10n.savePreset, isPresented: $showSavePresetAlert) {
                TextField(L10n.presetName, text: $newPresetName)
                Button(L10n.save) {
                    if !newPresetName.isEmpty {
                        _ = presetManager.createFromCurrent(name: newPresetName, cameraManager: cameraManager)
                        newPresetName = ""
                    }
                }
                Button(L10n.cancel, role: .cancel) { newPresetName = "" }
            }
            .onAppear {
                syncFromCameraManager()
            }
            .sheet(isPresented: $showPaywall) {
                PaywallView()
            }
        }
        .preferredColorScheme(.dark)
    }

    // Sync local state from CameraManager
    private func syncFromCameraManager() {
        localBeautyEnabled = cameraManager.beautyEnabled
        localBeautyIntensity = cameraManager.beautyIntensity
        localFilterStyleID = cameraManager.filterStyleID
        localLipTint = cameraManager.lipTintEnabled
        localRetouchIntensity = cameraManager.retouchIntensity
        localBackgroundMode = cameraManager.backgroundMode
        localCaptionsEnabled = cameraManager.captionsEnabled
        localCaptionLanguage = cameraManager.captionLanguage
        localShowWatermark = cameraManager.showWatermark
        localWatermarkText = cameraManager.watermarkText
        localShowTimeWatermark = cameraManager.showTimeWatermark
        localWatermarkPosition = cameraManager.watermarkPosition
        localShowGridLines = cameraManager.showGridLines
        localShowLevel = cameraManager.showLevel
        localMirrorFrontCamera = cameraManager.mirrorFrontCamera
    }

    // Apply local changes to CameraManager when done
    private func applyLocalChanges() {
        cameraManager.beautyEnabled = localBeautyEnabled
        cameraManager.beautyIntensity = localBeautyIntensity
        // 经过设置页保存 = 用户亲手碰过强度滑杆，之后不再做默认值迁移。
        cameraManager.markBeautyIntensityChosen()
        cameraManager.filterStyleID = localFilterStyleID
        cameraManager.lipTintEnabled = localLipTint
        cameraManager.retouchIntensity = localRetouchIntensity
        cameraManager.backgroundMode = localBackgroundMode
        cameraManager.captionsEnabled = localCaptionsEnabled
        cameraManager.captionLanguage = localCaptionLanguage
        cameraManager.showWatermark = localShowWatermark
        cameraManager.watermarkText = localWatermarkText
        cameraManager.showTimeWatermark = localShowTimeWatermark
        cameraManager.watermarkPosition = localWatermarkPosition

        let mirrorChanged = cameraManager.mirrorFrontCamera != localMirrorFrontCamera
        cameraManager.showGridLines = localShowGridLines
        cameraManager.showLevel = localShowLevel
        cameraManager.mirrorFrontCamera = localMirrorFrontCamera
        cameraManager.saveCaptureAssistSettings()
        if mirrorChanged {
            cameraManager.applyMirrorSettingsToActiveSession()
        }

        cameraManager.syncBeautySettings()
        cameraManager.applySettings()
        cameraManager.notifySettingsChanged()
    }

    // MARK: - Preset Section

    private var presetSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(presetManager.presets) { preset in
                        Button(action: {
                            if preset.requiresPro && !purchaseManager.isPro {
                                showPaywall = true
                                return
                            }
                            presetManager.apply(preset: preset, to: cameraManager)
                            // Preset writes straight to CameraManager; refresh the
                            // local snapshot so the toggles reflect it and Done
                            // does not overwrite the preset with stale local values.
                            syncFromCameraManager()
                        }) {
                            Text(preset.displayName)
                                .font(.caption)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.blue.opacity(0.2))
                                .foregroundColor(.blue)
                                .clipShape(Capsule())
                        }
                        .contextMenu {
                            if !preset.isBuiltIn {
                                Button(role: .destructive) {
                                    presetManager.delete(id: preset.id)
                                } label: {
                                    Label(L10n.delete, systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

            Button(action: {
                if purchaseManager.isPro {
                    showSavePresetAlert = true
                } else {
                    showPaywall = true
                }
            }) {
                HStack {
                    Label(L10n.saveCurrentAsPreset, systemImage: "plus.circle")
                    if !purchaseManager.isPro {
                        Spacer()
                        Image(systemName: "lock.fill")
                            .foregroundColor(.orange)
                            .font(.caption)
                    }
                }
            }
        } header: {
            Label(L10n.presets, systemImage: "slider.horizontal.3")
        }
    }

    // MARK: - Beauty Section
    
    private var beautySection: some View {
        Section {
            // 美颜磨皮：基础人脸美颜对所有用户开放且默认关闭，可随时开启
            Toggle(L10n.beautySmoothing, isOn: $localBeautyEnabled)

            if localBeautyEnabled {
                HStack {
                    Text(L10n.intensity)
                    Slider(value: $localBeautyIntensity, in: 0...1, step: 0.1)
                        .disabled(!purchaseManager.isPro)
                        .opacity(purchaseManager.isPro ? 1 : 0.4)
                    Text("\(Int((localBeautyIntensity * 100).rounded()))%")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(width: 40)
                    if !purchaseManager.isPro {
                        Image(systemName: "lock.fill")
                            .foregroundColor(.orange)
                            .font(.caption)
                    }
                }
                .overlay {
                    if !purchaseManager.isPro {
                        Button(action: { showPaywall = true }) {
                            Color.clear
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 滤镜风格库
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.filterStyles)
                    Spacer()
                    if !purchaseManager.isPro {
                        Image(systemName: "lock.fill")
                            .foregroundColor(.orange)
                            .font(.caption)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(FilterStyle.allCases, id: \.rawValue) { style in
                            filterChip(style)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

            // 局部精修（端侧人脸关键点）
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.retouchTitle)
                    Spacer()
                    if !purchaseManager.isPro {
                        Image(systemName: "lock.fill")
                            .foregroundColor(.orange)
                            .font(.caption)
                    }
                }
                .font(.subheadline)
                .foregroundColor(.secondary)

                retouchRow(L10n.lipTint, "drop.fill", isOn: $localLipTint)

                if localLipTint && purchaseManager.isPro {
                    HStack {
                        Text(L10n.retouchIntensity)
                        Slider(value: $localRetouchIntensity, in: 0...1, step: 0.1)
                        Text("\(Int(localRetouchIntensity * 100))%")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .frame(width: 40)
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

            // 虚拟背景（端侧人像抠像）
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.backgroundTitle)
                    Spacer()
                    if !purchaseManager.isPro {
                        Image(systemName: "lock.fill")
                            .foregroundColor(.orange)
                            .font(.caption)
                    }
                }
                .font(.subheadline)
                .foregroundColor(.secondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(BeautyFilterManager.BackgroundMode.allCases, id: \.rawValue) { mode in
                            backgroundChip(mode)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

            // 实时字幕（端侧语音识别，录制后烧入成片）
            HStack {
                Toggle(L10n.captionsTitle, isOn: Binding(
                    get: { localCaptionsEnabled },
                    set: { newValue in
                        if newValue && !purchaseManager.isPro {
                            showPaywall = true
                        } else {
                            localCaptionsEnabled = newValue
                        }
                    }
                ))
                if !purchaseManager.isPro {
                    Image(systemName: "lock.fill")
                        .foregroundColor(.orange)
                        .font(.caption)
                }
            }

            if localCaptionsEnabled && purchaseManager.isPro {
                Picker(L10n.captionsLanguage, selection: $localCaptionLanguage) {
                    ForEach(CaptionLanguage.allCases, id: \.rawValue) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .pickerStyle(.menu)
            }
        } header: {
            Label(L10n.beauty, systemImage: "sparkles")
        } footer: {
            Text(L10n.beautyDescription + "\n" + L10n.backgroundFooter + "\n" + L10n.captionsDescription)
        }
    }

    // MARK: - Background helper

    private func backgroundChip(_ mode: BeautyFilterManager.BackgroundMode) -> some View {
        let isSelected = localBackgroundMode == mode
        let isLocked = mode != .off && !purchaseManager.isPro
        return Button(action: {
            if isLocked {
                showPaywall = true
                return
            }
            localBackgroundMode = mode
        }) {
            VStack(spacing: 4) {
                Image(systemName: mode.symbolName)
                    .font(.system(size: 18))
                    .frame(width: 44, height: 40)
                Text(mode.displayName)
                    .font(.caption2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(isSelected ? Color.blue.opacity(0.25) : Color.white.opacity(0.06))
            .foregroundColor(isSelected ? .blue : .primary)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? Color.blue : Color.clear, lineWidth: 1.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.orange)
                        .padding(3)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Beauty helpers

    private func filterChip(_ style: FilterStyle) -> some View {
        let isSelected = localFilterStyleID == style.rawValue
        let isLocked = style != .original && !purchaseManager.isPro
        return Button(action: {
            if isLocked {
                showPaywall = true
                return
            }
            localFilterStyleID = style.rawValue
        }) {
            VStack(spacing: 4) {
                Image(systemName: style.symbolName)
                    .font(.system(size: 18))
                    .frame(width: 44, height: 40)
                Text(style.displayName)
                    .font(.caption2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(isSelected ? Color.blue.opacity(0.25) : Color.white.opacity(0.06))
            .foregroundColor(isSelected ? .blue : .primary)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? Color.blue : Color.clear, lineWidth: 1.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.orange)
                        .padding(3)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func retouchRow(_ title: String, _ symbol: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Image(systemName: symbol)
                .foregroundColor(.secondary)
                .frame(width: 22)
            Toggle(title, isOn: Binding(
                get: { isOn.wrappedValue },
                set: { newValue in
                    if newValue && !purchaseManager.isPro {
                        showPaywall = true
                    } else {
                        isOn.wrappedValue = newValue
                    }
                }
            ))
            if !purchaseManager.isPro {
                Image(systemName: "lock.fill")
                    .foregroundColor(.orange)
                    .font(.caption)
            }
        }
    }

    // MARK: - Watermark Section

    private var watermarkSection: some View {
        Section {
            HStack {
                Toggle(L10n.enableWatermark, isOn: Binding(
                    get: { localShowWatermark },
                    set: { newValue in
                        if newValue && !purchaseManager.isPro {
                            showPaywall = true
                        } else {
                            localShowWatermark = newValue
                        }
                    }
                ))
                if !purchaseManager.isPro {
                    Image(systemName: "lock.fill")
                        .foregroundColor(.orange)
                        .font(.caption)
                }
            }

            if localShowWatermark && purchaseManager.isPro {
                TextField(L10n.watermarkText, text: $localWatermarkText)

                Toggle(L10n.showTime, isOn: $localShowTimeWatermark)

                Picker(L10n.watermarkPosition, selection: $localWatermarkPosition) {
                    Text(WatermarkPosition.topLeft.localizedName).tag(WatermarkPosition.topLeft)
                    Text(WatermarkPosition.topRight.localizedName).tag(WatermarkPosition.topRight)
                    Text(WatermarkPosition.bottomLeft.localizedName).tag(WatermarkPosition.bottomLeft)
                    Text(WatermarkPosition.bottomRight.localizedName).tag(WatermarkPosition.bottomRight)
                }
            }
        } header: {
            Label(L10n.watermarkSectionTitle, systemImage: "text.badge.plus")
        }
    }

    // MARK: - Video Section

    private var videoSection: some View {
        Section {
            // Aspect Ratio
            Picker(L10n.aspectRatio, selection: $cameraManager.currentAspectRatio) {
                ForEach(AspectRatioTemplate.allCases, id: \.self) { template in
                    Text(template.localizedName).tag(template)
                }
            }

            // Resolution
            Picker(L10n.resolution, selection: Binding(
                get: { cameraManager.settings.resolution },
                set: { newValue in
                    if (newValue == .r4K || newValue == .r2_7K) && !purchaseManager.isPro {
                        showPaywall = true
                    } else {
                        cameraManager.settings.resolution = newValue
                    }
                }
            )) {
                ForEach(availableResolutions, id: \.self) { resolution in
                    HStack {
                        Text(resolution.rawValue)
                        if (resolution == .r4K || resolution == .r2_7K) && !purchaseManager.isPro {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                        }
                    }.tag(resolution)
                }
            }

            // Frame Rate
            Picker(L10n.frameRate, selection: Binding(
                get: { cameraManager.settings.frameRate },
                set: { newValue in
                    if newValue == .fps60 && !purchaseManager.isPro {
                        showPaywall = true
                    } else {
                        cameraManager.settings.frameRate = newValue
                    }
                }
            )) {
                ForEach(VideoFrameRate.allCases, id: \.self) { fps in
                    HStack {
                        Text("\(fps.rawValue) FPS")
                        if fps == .fps60 && !purchaseManager.isPro {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                        }
                    }.tag(fps)
                }
            }

            // Codec
            Picker(L10n.codec, selection: Binding(
                get: { cameraManager.settings.codec },
                set: { newValue in
                    if newValue == .h265 && !purchaseManager.isPro {
                        showPaywall = true
                    } else {
                        cameraManager.settings.codec = newValue
                    }
                }
            )) {
                ForEach(VideoCodec.allCases, id: \.self) { codec in
                    HStack {
                        Text(codec.rawValue)
                        if codec == .h265 && !purchaseManager.isPro {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                        }
                    }.tag(codec)
                }
            }

            // Bitrate
            if purchaseManager.isPro {
                Picker(L10n.bitrate, selection: $cameraManager.settings.bitrate) {
                    ForEach(VideoBitrate.allCases, id: \.self) { bitrate in
                        Text(bitrate.localizedName).tag(bitrate)
                    }
                }
            } else {
                HStack {
                    Text(L10n.bitrate)
                    Spacer()
                    Text(L10n.bitrateMedium)
                        .foregroundColor(.secondary)
                    Image(systemName: "lock.fill")
                        .foregroundColor(.orange)
                        .font(.caption)
                }
                .onTapGesture { showPaywall = true }
            }
        } header: {
            Label(L10n.video, systemImage: "video.fill")
        } footer: {
            Text(L10n.videoFooter)
        }
    }

    // MARK: - Audio Section

    private var audioSection: some View {
        Section {
            Toggle(L10n.microphone, isOn: $cameraManager.settings.enableMicrophone)
        } header: {
            Label(L10n.audio, systemImage: "mic.fill")
        } footer: {
            Text(L10n.audioFooter)
        }
    }

    // MARK: - Capture Assist Section

    private var captureAssistSection: some View {
        Section {
            Toggle(L10n.gridLines, isOn: $localShowGridLines)
            Toggle(L10n.level, isOn: $localShowLevel)
            Toggle(L10n.mirrorFrontCamera, isOn: $localMirrorFrontCamera)
        } header: {
            Label(L10n.captureAssist, systemImage: "square.grid.3x3")
        } footer: {
            Text(L10n.captureAssistFooter)
        }
    }

    // MARK: - Camera Control Section

    private var cameraControlSection: some View {
        Section {
            if purchaseManager.isPro {
                Toggle(L10n.videoStabilization, isOn: $cameraManager.settings.stabilizeVideo)
                Toggle(L10n.lockExposure, isOn: $cameraManager.settings.lockExposure)
                Toggle(L10n.lockFocus, isOn: $cameraManager.settings.lockFocus)
                Toggle(L10n.lockWhiteBalance, isOn: $cameraManager.settings.lockWhiteBalance)
            } else {
                proLockedRow(L10n.videoStabilization)
                proLockedRow(L10n.lockExposure)
                proLockedRow(L10n.lockFocus)
                proLockedRow(L10n.lockWhiteBalance)
            }
        } header: {
            Label(L10n.cameraControls, systemImage: "camera.aperture")
        } footer: {
            Text(L10n.cameraControlsFooter)
        }
    }

    // MARK: - Processing Section

    private var processingSection: some View {
        Section {
            HStack {
                Toggle(L10n.dualAspectRatio, isOn: Binding(
                    get: { cameraManager.settings.enableDualAspectRatio },
                    set: { newValue in
                        if newValue && !purchaseManager.isPro {
                            showPaywall = true
                        } else {
                            cameraManager.settings.enableDualAspectRatio = newValue
                        }
                    }
                ))
                if !purchaseManager.isPro {
                    Image(systemName: "lock.fill")
                        .foregroundColor(.orange)
                        .font(.caption)
                }
            }

            if cameraManager.settings.enableDualAspectRatio && purchaseManager.isPro {
                HStack {
                    Image(systemName: "rectangle.portrait")
                    Text("9:16 (TikTok/Reels)")
                    Spacer()
                    Image(systemName: "checkmark")
                        .foregroundColor(.green)
                }
                .foregroundColor(.secondary)

                HStack {
                    Image(systemName: "rectangle")
                    Text("16:9 (YouTube)")
                    Spacer()
                    Image(systemName: "checkmark")
                        .foregroundColor(.green)
                }
                .foregroundColor(.secondary)
            }
        } header: {
            Label(L10n.postProcessing, systemImage: "crop")
        } footer: {
            Text(L10n.postProcessingFooter)
        }
    }

    // MARK: - Video Output Section

    private var videoOutputSection: some View {
        Section {
            Toggle(L10n.saveFrontVideo, isOn: $cameraManager.settings.saveFrontVideo)
            Toggle(L10n.saveBackVideo, isOn: $cameraManager.settings.saveBackVideo)
            Toggle(L10n.saveCompositeVideo, isOn: $cameraManager.settings.saveCompositeVideo)
        } header: {
            Label(L10n.videoOutput, systemImage: "film.stack")
        } footer: {
            Text(L10n.videoOutputFooter)
        }
    }

    private var singleOutputSection: some View {
        Section {
            Text(L10n.singleVideoOutputFooter)
                .font(.footnote)
                .foregroundColor(.secondary)
        } header: {
            Label(L10n.videoOutput, systemImage: "film.stack")
        }
    }

    // MARK: - About Section

    private var aboutSection: some View {
        Section {
            HStack {
                Text(L10n.version)
                Spacer()
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")
                    .foregroundColor(.secondary)
            }

            Text(L10n.copyright)
                .font(.footnote)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            NavigationLink(destination: PrivacyPolicyView()) {
                Text(L10n.privacyPolicy)
            }
        } header: {
            Label(L10n.about, systemImage: "info.circle")
        }
    }

    // MARK: - Helpers

    private var availableResolutions: [VideoResolution] {
        if cameraManager.supports4K {
            return VideoResolution.allCases
        } else {
            return VideoResolution.allCases.filter { $0 != .r4K }
        }
    }

    private func proLockedRow(_ title: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: "lock.fill")
                .foregroundColor(.orange)
                .font(.caption)
        }
        .onTapGesture { showPaywall = true }
    }
}

// MARK: - Privacy Policy View

struct PrivacyPolicyView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Group {
                    Text(L10n.privacyTitle)
                        .font(.title)
                        .fontWeight(.bold)

                    Text(L10n.privacyLastUpdated)
                        .foregroundColor(.secondary)
                        .font(.subheadline)

                    Text(L10n.privacyIntro)
                }

                Group {
                    sectionHeader(L10n.privacyCameraTitle)
                    Text(L10n.privacyCameraDesc)

                    sectionHeader(L10n.privacyLibraryTitle)
                    Text(L10n.privacyLibraryDesc)

                    sectionHeader(L10n.privacyNoDataTitle)
                    Text(L10n.privacyNoDataDesc)

                    sectionHeader(L10n.privacyNoAdsTitle)
                    Text(L10n.privacyNoAdsDesc)
                }

                Text(L10n.copyright)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .padding(.top, 4)
            }
            .padding()
        }
        .navigationTitle(L10n.privacyPolicy)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .padding(.top, 4)
    }
}

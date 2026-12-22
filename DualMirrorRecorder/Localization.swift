import Foundation

/// Localization helper - Chinese for zh locale, English for all others
enum L10n {

    static var isChinese: Bool {
        guard let lang = Locale.preferredLanguages.first else { return false }
        return lang.hasPrefix("zh")
    }

    // MARK: - Common
    static var done: String { isChinese ? "完成" : "Done" }
    static var retry: String { isChinese ? "重试" : "Retry" }
    static var version: String { isChinese ? "版本" : "Version" }
    static var gallery: String { isChinese ? "相册" : "Gallery" }
    static var layout: String { isChinese ? "分屏" : "Layout" }

    // MARK: - Main View
    static var initializingCameras: String { isChinese ? "正在初始化摄像头..." : "Initializing cameras..." }
    static var loadingSubtitle: String { isChinese ? "请稍候，首次启动可能需要授权相机权限" : "Please wait, first launch may require camera permission" }
    static var flash: String { isChinese ? "闪光灯" : "Flash" }
    static var swap: String { isChinese ? "切换" : "Swap" }
    static var processingVideo: String { isChinese ? "正在处理视频..." : "Processing video..." }

    // MARK: - Settings
    static var settings: String { isChinese ? "设置" : "Settings" }

    // Video
    static var video: String { isChinese ? "视频" : "Video" }
    static var resolution: String { isChinese ? "分辨率" : "Resolution" }
    static var frameRate: String { isChinese ? "帧率" : "Frame Rate" }
    static var codec: String { isChinese ? "编码格式" : "Codec" }
    static var bitrate: String { isChinese ? "码率" : "Bitrate" }
    static var videoFooter: String { isChinese ? "更高的分辨率和码率可获得更好的画质，但文件更大。" : "Higher resolution and bitrate produce better quality but larger files." }

    // Audio
    static var audio: String { isChinese ? "音频" : "Audio" }
    static var microphone: String { isChinese ? "麦克风" : "Microphone" }
    static var audioFooter: String { isChinese ? "关闭麦克风可进行静音录制。" : "Disable microphone for silent recording." }

    // Camera Controls
    static var cameraControls: String { isChinese ? "相机控制" : "Camera Controls" }
    static var videoStabilization: String { isChinese ? "视频防抖" : "Video Stabilization" }
    static var lockExposure: String { isChinese ? "锁定曝光" : "Lock Exposure" }
    static var lockFocus: String { isChinese ? "锁定对焦" : "Lock Focus" }
    static var lockWhiteBalance: String { isChinese ? "锁定白平衡" : "Lock White Balance" }
    static var cameraControlsFooter: String { isChinese ? "锁定设置可防止录制过程中自动调整。" : "Lock settings to prevent auto-adjustment during recording." }

    // Post-Processing
    static var postProcessing: String { isChinese ? "后期处理" : "Post-Processing" }
    static var dualAspectRatio: String { isChinese ? "双画幅输出" : "Dual Aspect Ratio Output" }
    static var postProcessingFooter: String { isChinese ? "录制结束后自动生成竖屏 (9:16) 和横屏 (16:9) 两个版本。" : "Automatically generates both vertical (9:16) and horizontal (16:9) versions after recording." }

    // Video Output
    static var videoOutput: String { isChinese ? "录像输出" : "Video Output" }
    static var saveFrontVideo: String { isChinese ? "前置摄像头录像" : "Front Camera Video" }
    static var saveBackVideo: String { isChinese ? "后置摄像头录像" : "Back Camera Video" }
    static var saveCompositeVideo: String { isChinese ? "合成画面录像" : "Composite Video" }
    static var videoOutputFooter: String { isChinese ? "默认生成三个视频文件：前置、后置独立录像及当前布局的合成画面。" : "By default generates 3 videos: front, back separate recordings and a composite of the current layout." }

    // About
    static var about: String { isChinese ? "关于" : "About" }
    static var privacyPolicy: String { isChinese ? "隐私政策" : "Privacy Policy" }

    // Privacy Policy
    static var privacyTitle: String { isChinese ? "隐私政策" : "Privacy Policy" }
    static var privacyLastUpdated: String { isChinese ? "最后更新：2026年5月" : "Last updated: May 2026" }
    static var privacyIntro: String { isChinese ? "双视相机 尊重您的隐私。本应用完全离线运行，不会收集、存储或传输任何个人数据。" : "DualView Camera respects your privacy. This app operates entirely offline and does not collect, store, or transmit any personal data." }
    static var privacyCameraTitle: String { isChinese ? "摄像头与麦克风" : "Camera & Microphone" }
    static var privacyCameraDesc: String { isChinese ? "本应用使用您设备的摄像头和麦克风仅用于录制视频。所有录制内容均在您的设备本地处理。" : "The app uses your device's cameras and microphone solely for recording video. All recordings are processed locally on your device." }
    static var privacyLibraryTitle: String { isChinese ? "相册" : "Photo Library" }
    static var privacyLibraryDesc: String { isChinese ? "录制的视频直接保存到您设备的相册中。不会上传任何数据到任何服务器。" : "Recorded videos are saved directly to your device's photo library. No data is uploaded to any server." }
    static var privacyNoDataTitle: String { isChinese ? "无数据收集" : "No Data Collection" }
    static var privacyNoDataDesc: String { isChinese ? "我们不收集任何分析数据、崩溃报告、设备标识符或其他信息。本应用没有后端服务器，不会发起任何网络请求。" : "We do not collect analytics, crash reports, device identifiers, or any other information. The app has no backend server and makes no network requests." }
    static var privacyNoAdsTitle: String { isChinese ? "无广告" : "No Advertising" }
    static var privacyNoAdsDesc: String { isChinese ? "本应用不包含任何广告，也不包含任何第三方跟踪 SDK。" : "This app contains no advertisements and no third-party tracking SDKs." }

    // Errors
    static var dualCameraNotSupported: String { isChinese ? "此设备不支持双摄像头录制" : "Dual camera not supported on this device" }
    static var dualCameraRequiresNewerDevice: String { isChinese ? "此设备不支持双摄像头录制，需要 iPhone XS 或更新机型" : "Dual camera not supported on this device. Requires iPhone XS or later." }
    static var cameraPermissionDenied: String { isChinese ? "相机权限被拒绝，请在「设置 > 隐私与安全性 > 相机」中开启" : "Camera permission denied. Please enable in Settings > Privacy > Camera." }
    static var cameraSetupFailed: String { isChinese ? "相机初始化失败" : "Camera setup failed" }

    // MARK: - Paywall
    static var paywallUnlock: String { isChinese ? "立即解锁 Pro" : "Unlock Pro Now" }
    static var paywallRestore: String { isChinese ? "恢复购买" : "Restore Purchase" }

    // Value propositions
    static var vpUnlockTitle: String { isChinese ? "解锁全部高级功能" : "Unlock all premium features" }
    static var vpUnlockSubtitle: String { isChinese ? "一次性购买，永久使用" : "One-time purchase, permanent use" }
    static var vpUpdatesTitle: String { isChinese ? "未来更新免费" : "Free future updates" }
    static var vpUpdatesSubtitle: String { isChinese ? "Pro 用户享受所有后续更新" : "Pro users enjoy all future updates" }
    static var vpNoAdsTitle: String { isChinese ? "无广告体验" : "Ad-free experience" }
    static var vpNoAdsSubtitle: String { isChinese ? "纯净使用，不受广告干扰" : "Clean usage, no ad interruptions" }
    static var vpFamilyTitle: String { isChinese ? "支持 Apple 家庭共享" : "Apple Family Sharing supported" }
    static var vpFamilySubtitle: String { isChinese ? "购买后家人也可使用" : "Your family can use it too" }

    // Price card
    static var priceCardTitle: String { isChinese ? "终身 Pro" : "Lifetime Pro" }
    static var priceLifetime: String { isChinese ? "一次购买 永久使用" : "One purchase, permanent use" }
    static var priceTrustLine: String { isChinese ? "一次性购买 · 无隐藏费用 · 家庭共享" : "One-time purchase · No hidden fees · Family Sharing" }
    static var trustSecure: String { isChinese ? "安全支付" : "Secure payment" }
    static var trustApple: String { isChinese ? "由 Apple 提供支付保障" : "Payment secured by Apple" }

    // Time limit
    static var freeVersionLimit: String { isChinese ? "免费版限制60秒" : "Free version limited to 60s" }
    static var recordingTimeUp: String { isChinese ? "免费版录制时间已到" : "Free recording time limit reached" }
    static var videoUnavailable: String { isChinese ? "视频文件不存在或已被删除" : "Video file is missing or was deleted" }
    static var secondsRemaining: String { isChinese ? "秒" : "s" }
    
    // Free trial ended overlay
    static var freeTrialEndedTitle: String { isChinese ? "免费体验时长已用完" : "Free Recording Limit Reached" }
    static var freeTrialEndedSubtitle: String { isChinese ? "你已体验了双摄录制的强大功能，解锁 Pro 享受全部功能" : "You've experienced the power of dual-camera recording. Unlock Pro for the full experience." }
    static var unlockProNow: String { isChinese ? "立即解锁 Pro" : "Unlock Pro Now" }
    static var continueFree: String { isChinese ? "继续使用免费版" : "Continue with Free" }

    // MARK: - Paywall Success
    static var paywallSuccessTitle: String { isChinese ? "已解锁全部功能" : "All Features Unlocked" }
    static var paywallSuccessSubtitle: String { isChinese ? "感谢购买，所有 Pro 功能已永久解锁" : "Thank you! All Pro features are permanently unlocked" }
    static var paywallSuccessButton: String { isChinese ? "开始使用" : "Get Started" }

    // MARK: - Video Player
    static var confirmDelete: String { isChinese ? "确认删除" : "Confirm Delete" }
    static var delete: String { isChinese ? "删除" : "Delete" }
    static var cancel: String { isChinese ? "取消" : "Cancel" }
    static var deleteMessage: String { isChinese ? "确定删除此视频？此操作不可撤销。" : "Delete this video? This cannot be undone." }
    static var share: String { isChinese ? "分享" : "Share" }
    static var exportToAlbum: String { isChinese ? "导出相册" : "Export" }

    // MARK: - Export
    static var exportSuccess: String { isChinese ? "已导出" : "Exported" }
    static var exportSuccessMessage: String { isChinese ? "视频已保存到系统相册" : "Video saved to Photo Library" }
    static var ok: String { isChinese ? "确定" : "OK" }

    // MARK: - Loading
    static var loadingProduct: String { isChinese ? "商品加载中…" : "Loading product…" }

    // MARK: - Presets
    static var presetHighQuality: String { isChinese ? "高质量" : "High Quality" }
    static var presetStandard: String { isChinese ? "标准" : "Standard" }
    static var presetSpaceSaver: String { isChinese ? "省空间" : "Space Saver" }
    static var savePreset: String { isChinese ? "保存预设" : "Save Preset" }
    static var presetName: String { isChinese ? "预设名称" : "Preset Name" }
    static var save: String { isChinese ? "保存" : "Save" }
    static var presets: String { isChinese ? "预设" : "Presets" }
    static var saveCurrentAsPreset: String { isChinese ? "保存当前设置为预设" : "Save Current as Preset" }

    // MARK: - Beauty
    static var beautySmoothing: String { isChinese ? "美颜磨皮" : "Beauty Smoothing" }
    static var intensity: String { isChinese ? "强度" : "Intensity" }
    static var naturalFilter: String { isChinese ? "自然滤镜" : "Natural Filter" }
    static var beauty: String { isChinese ? "美颜" : "Beauty" }
    static var beautyDescription: String { isChinese ? "仅对前置摄像头生效，实时端侧处理，不上传任何画面。" : "Applies to front camera only. Real-time, fully on-device — no frames ever leave your phone." }

    // Filter styles (滤镜风格库)
    static var filterStyles: String { isChinese ? "滤镜风格" : "Filter Style" }
    static var filterOriginal: String { isChinese ? "原相机" : "Original" }
    static var filterNatural: String { isChinese ? "自然" : "Natural" }
    static var filterFresh: String { isChinese ? "清新" : "Fresh" }
    static var filterCream: String { isChinese ? "奶油肌" : "Cream" }
    static var filterFilm: String { isChinese ? "胶片" : "Film" }
    static var filterCoolWhite: String { isChinese ? "冷白皮" : "Cool White" }
    static var filterSunny: String { isChinese ? "暖阳" : "Sunny" }
    static var filterMono: String { isChinese ? "高级灰" : "Muted" }

    // Local retouch (局部精修)
    static var retouchTitle: String { isChinese ? "局部精修" : "Local Retouch" }
    static var eyeBrighten: String { isChinese ? "亮眼" : "Brighten Eyes" }
    static var lipTint: String { isChinese ? "唇色" : "Lip Tint" }
    static var teethWhiten: String { isChinese ? "美牙" : "Whiten Teeth" }
    static var retouchIntensity: String { isChinese ? "精修强度" : "Retouch Level" }
    static var retouchFooter: String { isChinese ? "基于端侧人脸关键点，逐项增强，无人脸时自动关闭。" : "Per-item enhancement from on-device face landmarks; auto-disabled when no face is detected." }

    // Virtual background (人像抠像 / 虚拟背景)
    static var backgroundTitle: String { isChinese ? "虚拟背景" : "Virtual Background" }
    static var bgOff: String { isChinese ? "原背景" : "Original" }
    static var bgBlur: String { isChinese ? "背景虚化" : "Blur" }
    static var bgGreen: String { isChinese ? "绿幕" : "Green" }
    static var bgStudio: String { isChinese ? "摄影棚" : "Studio" }
    static var bgNight: String { isChinese ? "夜空" : "Night" }
    static var backgroundFooter: String { isChinese ? "端侧人像分割，仅前置摄像头生效，画面不上传。" : "On-device person segmentation, front camera only. Nothing leaves your phone." }

    // Real-time captions (实时字幕)
    static var captionsTitle: String { isChinese ? "实时字幕" : "Live Captions" }
    static var captionsDescription: String { isChinese ? "录制结束后在手机本地识别语音并生成字幕，烧入成片；不联网，无云端上传。" : "After recording, speech is transcribed on-device and burned into your video. No network, no cloud upload." }
    static var captionsLanguage: String { isChinese ? "字幕语言" : "Caption Language" }
    static var captionLangAuto: String { isChinese ? "自动（跟随系统）" : "Auto (system)" }
    static var captionLangZh: String { isChinese ? "中文" : "Chinese" }
    static var captionLangEn: String { isChinese ? "英文" : "English" }
    static var captionsAuthorizing: String { isChinese ? "正在申请语音识别权限…" : "Requesting speech recognition permission…" }
    static var captionsDenied: String { isChinese ? "未授予语音识别权限，无法生成字幕" : "Speech recognition permission denied; captions unavailable" }
    static var captionsGenerating: String { isChinese ? "正在生成字幕…" : "Generating captions…" }
    static var captionsEmpty: String { isChinese ? "未识别到有效语音" : "No speech recognized" }
    static var captionsNotSupported: String { isChinese ? "该设备不支持端侧语音识别" : "This device does not support on-device transcription" }

    // MARK: - Watermark
    static var enableWatermark: String { isChinese ? "启用水印" : "Enable Watermark" }
    static var watermarkText: String { isChinese ? "水印文字" : "Watermark Text" }
    static var showTime: String { isChinese ? "显示时间" : "Show Time" }
}

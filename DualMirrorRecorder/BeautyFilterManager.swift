import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import AVFoundation
import UIKit
import Vision
import os.log

/// 视频美颜管理器 - iOS 16~18 全版本兼容
///
/// 设计原则：
/// 1. 只用 iOS 12+ 就存在的基础滤镜（CIColorControls, CIGaussianBlur, CIUnsharpMask, CIBlendWithMask 等）
/// 2. 不强制色彩空间转换，让 CoreImage 自动管理
/// 3. CIContext 不设置 workingColorSpace（用默认 extendedLinearSRGB）
/// 4. createCGImage 不强制 format/colorSpace，保留原始色域
/// 5. 避免半透明图层混合（预乘alpha在线性空间不可靠）
/// 6. 全部端侧计算（Vision + CoreImage），无网络、无第三方 SDK —— 符合隐私承诺
class BeautyFilterManager {

    // MARK: - Defaults

    /// 开箱默认的基础人像美颜：首次安装即开启、强度温和（仅作用于检测到的人脸）。
    /// 用户可在设置页随时关闭；已显式关闭过的用户沿用其持久化选择。
    static let defaultBeautyEnabled = true
    static let defaultBeautyIntensity: Float = 0.4

    // MARK: - Settings

    /// Thread-safe snapshot of user-facing toggles. The sampleBuffer delegate
    /// reads these off MainActor while settings are written on MainActor.
    /// A lock guarantees no torn reads / data races; a single snapshot read
    /// keeps all values mutually consistent within one frame.
    struct Settings {
        var beautyEnabled: Bool = false
        var beautyIntensity: Float = 0.5
        var filterEnabled: Bool = false          // legacy flag: any non-original style selected
        var filterStyleID: String = FilterStyle.original.rawValue
        // Vision 驱动的局部精修（Pro）
        var eyeBrightenEnabled: Bool = false     // 亮眼
        var lipTintEnabled: Bool = false         // 唇色
        var teethWhitenEnabled: Bool = false     // 美牙
        var retouchIntensity: Float = 0.5        // 精修强度（三项共用）
        // 人像抠像 / 虚拟背景（Pro，端侧 VNGeneratePersonSegmentationRequest）
        var backgroundMode: BackgroundMode = .off
    }

    /// 虚拟背景模式
    enum BackgroundMode: String, CaseIterable {
        case off       // 不处理
        case blur      // 背景虚化
        case green     // 绿幕
        case studio    // 摄影棚灰
        case night     // 夜空蓝

        var displayName: String {
            switch self {
            case .off:    return L10n.bgOff
            case .blur:   return L10n.bgBlur
            case .green:  return L10n.bgGreen
            case .studio: return L10n.bgStudio
            case .night:  return L10n.bgNight
            }
        }

        var symbolName: String {
            switch self {
            case .off:    return "xmark.circle"
            case .blur:   return "camera.filters"
            case .green:  return "square.fill"
            case .studio: return "lightpanel.upper.fill"
            case .night:  return "moon.stars.fill"
            }
        }

        /// 非模糊模式的纯色背景 (RGB 0~1)。blur/off 返回 nil。
        var solidColor: CIColor? {
            switch self {
            case .green:  return CIColor(red: 0.13, green: 0.65, blue: 0.32)
            case .studio: return CIColor(red: 0.16, green: 0.16, blue: 0.18)
            case .night:  return CIColor(red: 0.07, green: 0.10, blue: 0.22)
            case .off, .blur: return nil
            }
        }
    }

    private let settingsLock = NSLock()
    private var _settings = Settings()
    private var _isWarmedUp: Bool = false

    func updateSettings(beautyEnabled: Bool, beautyIntensity: Float, filterEnabled: Bool) {
        settingsLock.lock()
        _settings.beautyEnabled = beautyEnabled
        _settings.beautyIntensity = beautyIntensity
        _settings.filterEnabled = filterEnabled
        settingsLock.unlock()
    }

    /// Full-settings update used by the enhanced pipeline (filter style + retouch).
    func updateSettings(_ s: Settings) {
        settingsLock.lock()
        _settings = s
        settingsLock.unlock()
    }

    func currentSettings() -> Settings {
        settingsLock.lock()
        defer { settingsLock.unlock() }
        return _settings
    }

    var isWarmedUp: Bool {
        get {
            settingsLock.lock()
            defer { settingsLock.unlock() }
            return _isWarmedUp
        }
        set {
            settingsLock.lock()
            _isWarmedUp = newValue
            settingsLock.unlock()
        }
    }

    private var ciContext: CIContext?
    private var faceDetector: CIDetector?
    private lazy var visionSequenceRequest: VNDetectFaceLandmarksRequest = {
        let req = VNDetectFaceLandmarksRequest()
        req.revision = VNDetectFaceLandmarksRequestRevision2
        return req
    }()

    // 人像抠像（端侧语义分割）
    private lazy var segmentationRequest: VNGeneratePersonSegmentationRequest = {
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .balanced
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return req
    }()
    private var personMask: CIImage?          // 与 lastMaskExtent 对齐的人像遮罩 (白=人)
    private var lastMaskExtent: CGRect = .zero
    private var segFrameCount: Int = 0

    /// 抠像/背景替换是否生效（决定预览层是否需要启用）
    static func backgroundActive(_ mode: BackgroundMode) -> Bool { mode != .off }

    // Smoothed face state (image-space coordinates)
    private var smoothedFaceRect: CGRect = .zero
    private var leftEyePosition: CGPoint = .zero
    private var rightEyePosition: CGPoint = .zero
    private var mouthPosition: CGPoint = .zero
    private var hasFaceFeatures: Bool = false
    private var frameCount: Int = 0
    private var framesWithoutFace: Int = 0
    private var startupFrameCount: Int = 0

    // Vision landmark boxes (image-space, bottom-left origin)
    private struct LandmarkBoxes {
        var leftEye: CGRect = .zero
        var rightEye: CGRect = .zero
        var mouth: CGRect = .zero        // innerMouth — teeth region
        var lips: CGRect = .zero         // outerLips — lip tint region
        var hasEyes: Bool = false
        var hasMouth: Bool = false
        var hasLips: Bool = false
    }
    private var landmarks = LandmarkBoxes()
    private var landmarkExtent: CGRect = .zero

    // MARK: - Init (Lightweight)

    /// 轻量级初始化 - 不创建 Metal/CIContext/CIDetector
    /// 所有重量级操作延迟到后台 configure() 执行
    /// 这样 CameraManager.init() 不会阻塞主线程，权限弹窗可以立即显示
    init() {
        os_log("[Startup] BeautyFilterManager.init start", log: startupLog, type: .info)
        // 延迟所有重量级初始化到后台线程
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.configure()
        }
    }

    /// 后台配置 - 创建 Metal设备、CIContext、人脸检测器、预热滤镜管线
    private func configure() {
        // CRITICAL iOS 版本兼容性：
        // - 不设置 workingColorSpace，让 CoreImage 用默认线性空间
        // - 不设置 outputColorSpace，让它跟随输入图像的色域
        // - iOS 18 + A17 Pro 芯片会自动使用 Display P3 + HDR
        if let metalDevice = MTLCreateSystemDefaultDevice() {
            ciContext = CIContext(mtlDevice: metalDevice, options: [
                .priorityRequestLow: false,
                .cacheIntermediates: true
            ])
        } else {
            ciContext = CIContext(options: [.useSoftwareRenderer: false])
        }

        faceDetector = CIDetector(
            ofType: CIDetectorTypeFace,
            context: nil,
            options: [
                CIDetectorAccuracy: CIDetectorAccuracyLow,
                CIDetectorTracking: true
            ]
        )

        // 预热滤镜管线
        warmupPipeline()

        isWarmedUp = true
        os_log("[Startup] BeautyFilterManager.configure done, isWarmedUp=true", log: startupLog, type: .info)
    }

    /// 预热所有实际使用的滤镜管线 - 触发 Metal shader 编译
    private func warmupPipeline() {
        guard let ciContext = ciContext else { return }

        // 使用小尺寸图像加速预热，只需触发 shader 编译
        let size = CGRect(x: 0, y: 0, width: 480, height: 640)
        let warmupImage = CIImage(color: .gray).cropped(to: size)

        // 1. CIColorControls
        let adjusted = warmupImage.applyingFilter("CIColorControls", parameters: [
            "inputSaturation": 1.1,
            "inputBrightness": 0.03,
            "inputContrast": 1.02
        ])

        // 2. CIGaussianBlur + CIBlendWithMask (磨皮管线)
        let blurred = adjusted.applyingGaussianBlur(sigma: 5.0).cropped(to: size)
        let blendMask = CIImage(color: CIColor(red: 0.6, green: 0.6, blue: 0.6, alpha: 1.0)).cropped(to: size)
        let smoothed = blurred.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: adjusted,
            kCIInputMaskImageKey: blendMask
        ]).cropped(to: size)

        // 3. CIRadialGradient (人脸遮罩)
        if let gradient = CIFilter(name: "CIRadialGradient") {
            gradient.setValue(CIVector(x: 240, y: 320), forKey: "inputCenter")
            gradient.setValue(100.0, forKey: "inputRadius0")
            gradient.setValue(200.0, forKey: "inputRadius1")
            gradient.setValue(CIColor.white, forKey: "inputColor0")
            gradient.setValue(CIColor.black, forKey: "inputColor1")
            if let maskOut = gradient.outputImage?.cropped(to: size) {
                // 4. CIMultiplyCompositing (五官排除)
                let multiplied = smoothed.applyingFilter("CIMultiplyCompositing", parameters: [
                    kCIInputBackgroundImageKey: maskOut
                ]).cropped(to: size)

                // 5. 最终 CIBlendWithMask (区域融合)
                let final = multiplied.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: adjusted,
                    kCIInputMaskImageKey: maskOut
                ]).cropped(to: size)

                // 强制渲染 - 触发 Metal shader 编译，显式指定 format 和 colorSpace (iOS 18 兼容)
                _ = ciContext.createCGImage(final, from: size, format: .BGRA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            }
        }

        // 6. 预热常见滤镜风格用到的效果 (PhotoEffect / ToneCurve / Bloom / Vibrance / Temperature)
        _ = adjusted.applyingFilter("CIPhotoEffectFade")
            .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.1])
            .applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 5200, y: 0)
            ])
            .applyingFilter("CIBloom", parameters: ["inputIntensity": 0.2, "inputRadius": 8.0])
            .applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0.06),
                "inputPoint1": CIVector(x: 0.25, y: 0.28),
                "inputPoint2": CIVector(x: 0.5, y: 0.54),
                "inputPoint3": CIVector(x: 0.75, y: 0.76),
                "inputPoint4": CIVector(x: 1.0, y: 0.97)
            ])
            .cropped(to: size)

        // 7. 预热人脸检测器 (CIDetector + Vision)
        _ = faceDetector?.features(in: warmupImage, options: [CIDetectorImageOrientation: 1])

        // 8. 预热人像分割请求 (VNGeneratePersonSegmentationRequest 首次运行会加载模型，
        //    提前跑一次避免真正录制时掉帧)
        if let cg = ciContext.createCGImage(warmupImage, from: size, format: .RGBA8,
                                            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) {
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            try? handler.perform([segmentationRequest])
        }
    }

    // MARK: - Process Frame

    func processPixelBuffer(_ pixelBuffer: CVPixelBuffer) -> CVPixelBuffer {
        let settings = currentSettings()
        guard needsProcessing(settings) else { return pixelBuffer }
        guard let ciContext = ciContext else { return pixelBuffer }

        let inputImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = inputImage.extent
        var result = inputImage

        if settings.beautyEnabled {
            result = applyVideoBeauty(to: result, intensity: settings.beautyIntensity)
        }
        detectIfNeeded(inputImage, settings: settings)
        result = applyFilterStyle(settings.filterStyleID, to: result)
        result = applyRetouch(result, settings: settings)
        result = applyBackground(result, mode: settings.backgroundMode)

        // 不强制色彩空间，让 CoreImage 自己处理
        ciContext.render(result, to: pixelBuffer, bounds: extent, colorSpace: nil)
        return pixelBuffer
    }

    func processImage(_ image: CIImage) -> CIImage {
        let settings = currentSettings()
        guard needsProcessing(settings) else { return image }

        // 跳过启动前5帧，等待相机曝光基本稳定
        startupFrameCount += 1
        if startupFrameCount < 5 || !isWarmedUp {
            return image
        }

        var result = image
        if settings.beautyEnabled {
            // 前35帧跳过人脸检测，只做调色（避免首次检测卡顿）
            let skipFaceDetection = startupFrameCount < 35
            result = applyVideoBeauty(to: result, intensity: settings.beautyIntensity, skipFaceDetection: skipFaceDetection)
        }
        // 未开磨皮但开了精修时，仍需独立驱动人脸检测
        detectIfNeeded(image, settings: settings)
        result = applyFilterStyle(settings.filterStyleID, to: result)
        result = applyRetouch(result, settings: settings)
        result = applyBackground(result, mode: settings.backgroundMode)
        return result
    }

    /// 离线烘片专用入口：跳过实时预览的启动帧/预热闸门，对单帧完整应用
    /// 美颜 → 滤镜 → 精修 → 抠像背景。由 EffectBaker 在导出线程调用。
    /// 调用前应保证该实例仅被导出流程独占使用。
    func processImageForExport(_ image: CIImage, settings: Settings) -> CIImage {
        if ciContext == nil { configure() }        // 确保导出上下文已就绪
        updateSettings(settings)
        var result = image
        if settings.beautyEnabled {
            result = applyVideoBeauty(to: result, intensity: settings.beautyIntensity)
        }
        detectIfNeededForExport(image, settings: settings)
        result = applyFilterStyle(settings.filterStyleID, to: result)
        result = applyRetouch(result, settings: settings)
        result = applyBackground(result, mode: settings.backgroundMode)
        return result
    }

    /// 导出场景的人脸检测驱动：未开磨皮但开精修时，每帧独立检测。
    private func detectIfNeededForExport(_ image: CIImage, settings: Settings) {
        guard !settings.beautyEnabled else { return }
        let retouchOn = settings.eyeBrightenEnabled || settings.lipTintEnabled || settings.teethWhitenEnabled
        guard retouchOn else { return }
        frameCount += 1
        if frameCount % 2 == 0 {
            detectFace(in: image)
        }
    }

    /// 用导出上下文把处理后的 CIImage 渲染进目标像素缓冲（EffectBaker 复用同一 CIContext）。
    func renderForExport(_ image: CIImage, to pixelBuffer: CVPixelBuffer) {
        guard let ciContext = ciContext else { return }
        ciContext.render(image, to: pixelBuffer)
    }

    /// Whether any processing is active for the given settings snapshot.
    private func needsProcessing(_ settings: Settings) -> Bool {
        Self.needsProcessing(settings)
    }

    /// 静态版本，供导出/烘片流程判断是否需要逐帧处理。
    static func needsProcessing(_ settings: Settings) -> Bool {
        if settings.beautyEnabled { return true }
        if settings.filterEnabled { return true }
        if settings.filterStyleID != FilterStyle.original.rawValue { return true }
        if settings.eyeBrightenEnabled || settings.lipTintEnabled || settings.teethWhitenEnabled { return true }
        if settings.backgroundMode != .off { return true }
        return false
    }

    /// 仅开精修、未开磨皮时独立驱动人脸检测（节流每3帧）。
    /// 磨皮开启时由 applyVideoBeauty 负责检测，这里不重复计数。
    private func detectIfNeeded(_ image: CIImage, settings: Settings) {
        guard !settings.beautyEnabled else { return }
        let retouchOn = settings.eyeBrightenEnabled || settings.lipTintEnabled || settings.teethWhitenEnabled
        guard retouchOn else { return }
        guard startupFrameCount >= 35 else { return }
        frameCount += 1
        if frameCount % 3 == 0 {
            detectFace(in: image)
        }
    }

    // MARK: - Video Beauty Pipeline (face-only, iOS 12+ compatible)

    /// 视频美颜 - 仅脸部磨皮，背景不受影响
    private func applyVideoBeauty(to image: CIImage, intensity: Float, skipFaceDetection: Bool = false) -> CIImage {
        guard intensity > 0.01 else { return image }

        let extent = image.extent
        let i = Float(pow(intensity, 0.85))

        // ========== Step 1: 人脸检测 ==========
        if !skipFaceDetection {
            frameCount += 1
            if frameCount % 3 == 0 {
                detectFace(in: image)
            }
        }

        // 无人脸或启动期跳过检测时：不做任何美颜处理，返回原图
        guard smoothedFaceRect != .zero, !skipFaceDetection else {
            return image
        }

        // ========== Step 2: 脸部调色（仅用于脸部区域） ==========
        let colorAdjusted = image.applyingFilter("CIColorControls", parameters: [
            "inputSaturation": Double(1.0 + i * 0.20),     // 饱和度 +0~20%
            "inputBrightness": Double(i * 0.06),            // 亮度 +0~6%
            "inputContrast": Double(1.0 + i * 0.04)        // 对比度 +0~4%
        ])

        // ========== Step 2.5: 脸部美白 ==========
        let whitenAmount = CGFloat(i * 0.12)  // 美白强度 0~12%
        let whiteOverlay = CIImage(color: CIColor(red: whitenAmount, green: whitenAmount, blue: whitenAmount, alpha: 1.0))
            .cropped(to: extent)
        let whitened = colorAdjusted.applyingFilter("CIScreenBlendMode", parameters: [
            kCIInputBackgroundImageKey: whiteOverlay
        ]).cropped(to: extent)

        // ========== Step 3: 脸部磨皮（适度） ==========
        let blurSigma = Double(3.0 + i * 5.0)    // sigma 3.0~8.0
        let blurAlpha = Double(0.5 + i * 0.35)   // 混合比例 50%~85%

        let blurred = whitened.applyingGaussianBlur(sigma: blurSigma)
            .cropped(to: extent)

        let blendMask = CIImage(color: CIColor(red: CGFloat(blurAlpha),
                                                green: CGFloat(blurAlpha),
                                                blue: CGFloat(blurAlpha),
                                                alpha: 1.0))
            .cropped(to: extent)
        let smoothed = blurred.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: whitened,
            kCIInputMaskImageKey: blendMask
        ]).cropped(to: extent)

        // ========== Step 4: 五官区域排除遮罩 ==========
        let skinMask = createSkinOnlyMask(extent: extent, faceRect: smoothedFaceRect)
        let beautyResult = smoothed.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: whitened,  // 五官=美白+调色后原图（清晰）
            kCIInputMaskImageKey: skinMask          // 白色=磨皮区域，黑色=保留美白调色原图
        ]).cropped(to: extent)

        // ========== Step 5: 非脸部保留原图 ==========
        let faceMask = createFaceOnlyMask(extent: extent, faceRect: smoothedFaceRect)
        let result = beautyResult.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,   // 背景=完全未处理的原图
            kCIInputMaskImageKey: faceMask        // 白色=脸部（美颜），黑色=非脸部（原图）
        ]).cropped(to: extent)

        return result
    }

    // MARK: - Face Detection (CIDetector fallback)

    private func detectFace(in image: CIImage) {
        // Vision 优先：更好的关键点（眼/嘴/唇），一次性喂给磨皮 + 精修
        if runVisionDetectionIfNeeded(in: image) {
            return
        }

        // Fallback: CIDetector (仅人脸框 + 五官点位，精度较低)
        guard let detector = faceDetector else { return }
        let faces = detector.features(in: image, options: [CIDetectorImageOrientation: 1])

        if let face = faces.first as? CIFaceFeature {
            framesWithoutFace = 0
            let newRect = face.bounds

            if smoothedFaceRect == .zero {
                smoothedFaceRect = newRect
            } else {
                smoothedFaceRect = smoothRectSimple(from: smoothedFaceRect, to: newRect, alpha: 0.25)
            }

            if face.hasLeftEyePosition { leftEyePosition = face.leftEyePosition }
            if face.hasRightEyePosition { rightEyePosition = face.rightEyePosition }
            if face.hasMouthPosition { mouthPosition = face.mouthPosition }
            hasFaceFeatures = face.hasLeftEyePosition || face.hasRightEyePosition || face.hasMouthPosition
        } else {
            framesWithoutFace += 1
            if framesWithoutFace > 30 {
                smoothedFaceRect = .zero
                hasFaceFeatures = false
                landmarks = LandmarkBoxes()
            }
        }
    }

    /// Vision 关键点检测（节流），成功返回 true 并更新 smoothedFaceRect / landmarks。
    private func runVisionDetectionIfNeeded(in image: CIImage) -> Bool {
        guard let ciContext = ciContext else { return false }
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return false }

        // 降采样用于检测
        let maxDim: CGFloat = 640
        let scale = min(1.0, maxDim / max(extent.width, extent.height))
        let detImage = scale < 1.0 ? image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : image
        let detExtent = detImage.extent
        guard let cg = ciContext.createCGImage(
            detImage, from: detExtent,
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        ) else { return false }

        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([visionSequenceRequest])
        } catch {
            return false
        }

        guard let observation = visionSequenceRequest.results?.first,
              let lm = observation.landmarks else {
            // 无人脸：累计计数，超时清理
            framesWithoutFace += 1
            if framesWithoutFace > 10 {
                smoothedFaceRect = .zero
                landmarks = LandmarkBoxes()
                hasFaceFeatures = false
            }
            return true  // Vision 可用，已处理本帧（不再回退 CIDetector）
        }

        framesWithoutFace = 0

        // 归一化(0..1, origin bottom-left) -> extent 坐标(bottom-left)
        func toExtent(_ norm: CGRect) -> CGRect {
            CGRect(x: extent.minX + norm.minX * extent.width,
                   y: extent.minY + norm.minY * extent.height,
                   width: norm.width * extent.width,
                   height: norm.height * extent.height)
        }

        // VNFaceLandmarkRegion2D 无 boundingBox，用 pointsInImage 得到像素坐标包围框
        // (origin bottom-left，与 CIImage extent 同向，直接加 extent 原点)
        func box(of region: VNFaceLandmarkRegion2D?) -> CGRect? {
            guard let region = region else { return nil }
            let pts = region.pointsInImage(imageSize: CGSize(width: extent.width, height: extent.height))
            guard pts.count > 0 else { return nil }
            var minX = pts[0].x, maxX = pts[0].x, minY = pts[0].y, maxY = pts[0].y
            for p in pts.dropFirst() {
                if p.x < minX { minX = p.x }
                if p.x > maxX { maxX = p.x }
                if p.y < minY { minY = p.y }
                if p.y > maxY { maxY = p.y }
            }
            return CGRect(x: minX + extent.minX,
                          y: minY + extent.minY,
                          width: maxX - minX,
                          height: maxY - minY)
        }

        let newRect = toExtent(observation.boundingBox)
        smoothedFaceRect = smoothedFaceRect == .zero ? newRect : smoothRectSimple(from: smoothedFaceRect, to: newRect, alpha: 0.3)

        var lb = LandmarkBoxes()
        if let e = box(of: lm.leftEye) { lb.leftEye = e; lb.hasEyes = true }
        if let e = box(of: lm.rightEye) { lb.rightEye = e; lb.hasEyes = true }
        if let lp = box(of: lm.outerLips) { lb.lips = lp; lb.hasLips = true }
        // 美牙区域：Vision 未提供稳定 innerMouth 时，取唇框中心内缩近似口腔
        if lb.hasLips {
            let lp = lb.lips
            lb.mouth = CGRect(x: lp.midX - lp.width * 0.32,
                              y: lp.midY - lp.height * 0.22,
                              width: lp.width * 0.64,
                              height: lp.height * 0.44)
            lb.hasMouth = true
        }
        landmarks = lb
        landmarkExtent = extent

        // 兼容旧的排除遮罩逻辑（五官点位）
        if lb.hasEyes {
            leftEyePosition = CGPoint(x: lb.leftEye.midX, y: lb.leftEye.midY)
            rightEyePosition = CGPoint(x: lb.rightEye.midX, y: lb.rightEye.midY)
        }
        if lb.hasLips {
            mouthPosition = CGPoint(x: lb.lips.midX, y: lb.lips.midY)
        }
        hasFaceFeatures = lb.hasEyes || lb.hasLips || lb.hasMouth
        return true
    }

    private func smoothRectSimple(from old: CGRect, to new: CGRect, alpha: CGFloat) -> CGRect {
        if old == .zero { return new }
        return CGRect(
            x: old.origin.x + (new.origin.x - old.origin.x) * alpha,
            y: old.origin.y + (new.origin.y - old.origin.y) * alpha,
            width: old.width + (new.width - old.width) * alpha,
            height: old.height + (new.height - old.height) * alpha
        )
    }

    // MARK: - Skin-Only Mask (exclude eyes, nose, mouth)

    private func createFaceOnlyMask(extent: CGRect, faceRect: CGRect) -> CIImage {
        let sideExpand = faceRect.width * 0.15
        let chinExpand = faceRect.height * 0.10
        let foreheadExpand = faceRect.height * 0.35

        let expanded = CGRect(
            x: faceRect.origin.x - sideExpand,
            y: faceRect.origin.y - chinExpand,
            width: faceRect.width + sideExpand * 2,
            height: faceRect.height + chinExpand + foreheadExpand
        )

        let centerX = expanded.midX
        let centerY = expanded.midY
        let radius = max(expanded.width, expanded.height) / 2

        guard let gradient = CIFilter(name: "CIRadialGradient") else {
            return CIImage(color: .white).cropped(to: extent)
        }
        gradient.setValue(CIVector(x: centerX, y: centerY), forKey: "inputCenter")
        gradient.setValue(radius * 0.85, forKey: "inputRadius0")
        gradient.setValue(radius * 1.0, forKey: "inputRadius1")
        gradient.setValue(CIColor.white, forKey: "inputColor0")
        gradient.setValue(CIColor.black, forKey: "inputColor1")

        guard let mask = gradient.outputImage?.cropped(to: extent) else {
            return CIImage(color: .white).cropped(to: extent)
        }
        return mask.applyingGaussianBlur(sigma: radius * 0.03).cropped(to: extent)
    }

    private func createSkinOnlyMask(extent: CGRect, faceRect: CGRect) -> CIImage {
        let sideExpand = faceRect.width * 0.35
        let chinExpand = faceRect.height * 0.25
        let foreheadExpand = faceRect.height * 0.65

        let expanded = CGRect(
            x: faceRect.origin.x - sideExpand,
            y: faceRect.origin.y - chinExpand,
            width: faceRect.width + sideExpand * 2,
            height: faceRect.height + chinExpand + foreheadExpand
        )

        let centerX = expanded.midX
        let centerY = expanded.midY
        let radius = max(expanded.width, expanded.height) / 2

        guard let gradient = CIFilter(name: "CIRadialGradient") else {
            return CIImage(color: .white).cropped(to: extent)
        }
        gradient.setValue(CIVector(x: centerX, y: centerY), forKey: "inputCenter")
        gradient.setValue(radius * 0.7, forKey: "inputRadius0")
        gradient.setValue(radius * 1.1, forKey: "inputRadius1")
        gradient.setValue(CIColor.white, forKey: "inputColor0")
        gradient.setValue(CIColor.black, forKey: "inputColor1")

        guard var faceMask = gradient.outputImage?.cropped(to: extent) else {
            return CIImage(color: .white).cropped(to: extent)
        }

        faceMask = faceMask.applyingGaussianBlur(sigma: radius * 0.05).cropped(to: extent)

        if hasFaceFeatures {
            let eyeRadius = faceRect.width * 0.16
            let mouthRadiusX = faceRect.width * 0.22
            let mouthRadiusY = faceRect.height * 0.12
            let noseRadius = faceRect.width * 0.12

            if leftEyePosition != .zero {
                let eyeHole = createExclusionSpot(center: leftEyePosition, radius: eyeRadius, extent: extent)
                faceMask = faceMask.applyingFilter("CIMultiplyCompositing", parameters: [
                    kCIInputBackgroundImageKey: eyeHole
                ]).cropped(to: extent)
            }

            if rightEyePosition != .zero {
                let eyeHole = createExclusionSpot(center: rightEyePosition, radius: eyeRadius, extent: extent)
                faceMask = faceMask.applyingFilter("CIMultiplyCompositing", parameters: [
                    kCIInputBackgroundImageKey: eyeHole
                ]).cropped(to: extent)
            }

            if mouthPosition != .zero {
                let mouthHole = createExclusionSpot(center: mouthPosition, radius: max(mouthRadiusX, mouthRadiusY), extent: extent)
                faceMask = faceMask.applyingFilter("CIMultiplyCompositing", parameters: [
                    kCIInputBackgroundImageKey: mouthHole
                ]).cropped(to: extent)

                if leftEyePosition != .zero && rightEyePosition != .zero {
                    let eyeCenter = CGPoint(
                        x: (leftEyePosition.x + rightEyePosition.x) / 2,
                        y: (leftEyePosition.y + rightEyePosition.y) / 2
                    )
                    let noseCenter = CGPoint(
                        x: eyeCenter.x,
                        y: (eyeCenter.y + mouthPosition.y) / 2
                    )
                    let noseHole = createExclusionSpot(center: noseCenter, radius: noseRadius, extent: extent)
                    faceMask = faceMask.applyingFilter("CIMultiplyCompositing", parameters: [
                        kCIInputBackgroundImageKey: noseHole
                    ]).cropped(to: extent)
                }
            }
        }

        return faceMask
    }

    private func createExclusionSpot(center: CGPoint, radius: CGFloat, extent: CGRect) -> CIImage {
        guard let gradient = CIFilter(name: "CIRadialGradient") else {
            return CIImage(color: .white).cropped(to: extent)
        }
        gradient.setValue(CIVector(x: center.x, y: center.y), forKey: "inputCenter")
        gradient.setValue(radius * 0.5, forKey: "inputRadius0")
        gradient.setValue(radius * 1.0, forKey: "inputRadius1")
        gradient.setValue(CIColor.black, forKey: "inputColor0")
        gradient.setValue(CIColor.white, forKey: "inputColor1")

        guard let spot = gradient.outputImage?.cropped(to: extent) else {
            return CIImage(color: .white).cropped(to: extent)
        }
        return spot
    }

    // MARK: - Filter Style (端侧滤镜风格库)

    private func applyFilterStyle(_ styleID: String, to image: CIImage) -> CIImage {
        guard let style = FilterStyle(rawValue: styleID), style != .original else {
            // original: 不做任何处理
            if styleID == FilterStyle.original.rawValue { return image }
            return image
        }
        return style.apply(to: image)
    }

    // MARK: - Local Retouch (Vision 局部精修)

    /// 亮眼 / 唇色 / 美牙，全部基于 Vision 关键点，无人脸或无框时自动跳过。
    private func applyRetouch(_ image: CIImage, settings: Settings) -> CIImage {
        let anyOn = settings.eyeBrightenEnabled || settings.lipTintEnabled || settings.teethWhitenEnabled
        guard anyOn else { return image }

        let extent = image.extent
        // 关键点必须与当前帧尺寸匹配（防止切换分辨率后错位）
        guard landmarkExtent == extent, smoothedFaceRect != .zero else { return image }

        let strength = CGFloat(max(0.15, min(1.0, settings.retouchIntensity)))
        var result = image

        // ---- 亮眼 ----
        if settings.eyeBrightenEnabled, landmarks.hasEyes {
            for box in [landmarks.leftEye, landmarks.rightEye] where box != .zero {
                let region = box.insetBy(dx: -box.width * 0.15, dy: -box.height * 0.25)
                let mask = ellipseMask(in: region, extent: extent, softness: 0.45)
                // 提亮 + 轻微锐化
                let brightened = result.applyingFilter("CIColorControls", parameters: [
                    "inputBrightness": 0.10 * strength,
                    "inputContrast": 1.0 + 0.10 * strength,
                    "inputSaturation": 1.0
                ])
                let sharpened = brightened.applyingFilter("CIUnsharpMask", parameters: [
                    "inputRadius": 2.5,
                    "inputIntensity": 0.6 * strength
                ])
                result = sharpened.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: result,
                    kCIInputMaskImageKey: mask
                ]).cropped(to: extent)
            }
        }

        // ---- 唇色 ----
        if settings.lipTintEnabled, landmarks.hasLips {
            let box = landmarks.lips
            if box != .zero {
                let region = box.insetBy(dx: -box.width * 0.06, dy: -box.height * 0.1)
                let mask = ellipseMask(in: region, extent: extent, softness: 0.4)
                // 轻度增饱和 + 向暖红偏移，近似自然唇色上色（避免生硬纯色叠加）
                let saturated = result.applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.0 + 0.55 * strength,
                    "inputBrightness": -0.02 * strength,
                    "inputContrast": 1.0 + 0.05 * strength
                ])
                let warm = saturated.applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6100, y: 18)  // 向红/暖偏
                ])
                result = warm.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: result,
                    kCIInputMaskImageKey: mask
                ]).cropped(to: extent)
            }
        }

        // ---- 美牙 ----
        if settings.teethWhitenEnabled, landmarks.hasMouth {
            let box = landmarks.mouth
            if box != .zero {
                let region = box.insetBy(dx: box.width * 0.12, dy: box.height * 0.15)
                let mask = ellipseMask(in: region, extent: extent, softness: 0.35)
                // 降低黄色饱和 + 提亮，牙齿变白；嘴唇因在 innerMouth 之外受影响小
                let desat = result.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0.92, y: 0.06, z: 0.06, w: 0),
                    "inputGVector": CIVector(x: 0.05, y: 0.95, z: 0.05, w: 0),
                    "inputBVector": CIVector(x: 0.05, y: 0.10, z: 0.95, w: 0.02),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                ])
                let bright = desat.applyingFilter("CIColorControls", parameters: [
                    "inputBrightness": 0.06 * strength,
                    "inputSaturation": 1.0 - 0.35 * strength,
                    "inputContrast": 1.0
                ])
                result = bright.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: result,
                    kCIInputMaskImageKey: mask
                ]).cropped(to: extent)
            }
        }

        return result.cropped(to: extent)
    }

    /// 生成一个椭圆柔边遮罩（白=作用区，黑=保留），softness 越大边缘过渡越宽。
    private func ellipseMask(in rect: CGRect, extent: CGRect, softness: CGFloat) -> CIImage {
        let radius = max(rect.width, rect.height) / 2
        guard let gradient = CIFilter(name: "CIRadialGradient") else {
            return CIImage(color: .white).cropped(to: extent)
        }
        gradient.setValue(CIVector(x: rect.midX, y: rect.midY), forKey: "inputCenter")
        gradient.setValue(radius * (1.0 - softness), forKey: "inputRadius0")
        gradient.setValue(radius, forKey: "inputRadius1")
        gradient.setValue(CIColor.white, forKey: "inputColor0")
        gradient.setValue(CIColor.black, forKey: "inputColor1")
        guard let mask = gradient.outputImage?.cropped(to: extent) else {
            return CIImage(color: .white).cropped(to: extent)
        }
        return mask.applyingGaussianBlur(sigma: radius * 0.12).cropped(to: extent)
    }

    // MARK: - Person Segmentation / Virtual Background (端侧)

    /// 人像抠像背景替换：虚化 / 纯色。遮罩缺失或无人脸时自动跳过，不改画面。
    private func applyBackground(_ image: CIImage, mode: BackgroundMode) -> CIImage {
        guard mode != .off else { return image }
        let extent = image.extent
        updateSegmentationMaskIfNeeded(in: image)
        guard let mask = personMask, lastMaskExtent == extent else { return image }

        // mask: 1 = 人像(保留原图)，0 = 背景(替换)
        if let color = mode.solidColor {
            let bg = CIImage(color: color).cropped(to: extent)
            return image.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: bg,
                kCIInputMaskImageKey: mask
            ]).cropped(to: extent)
        } else {
            // blur：仅虚化背景，人像保持清晰
            let blurred = image.applyingGaussianBlur(sigma: 22.0).cropped(to: extent)
            return image.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: blurred,
                kCIInputMaskImageKey: mask
            ]).cropped(to: extent)
        }
    }

    /// 端侧人像分割（节流每2帧，降采样加速）。得到与 extent 对齐的人像遮罩 (白=人)。
    private func updateSegmentationMaskIfNeeded(in image: CIImage) {
        guard let ciContext = ciContext else { return }
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return }

        // 节流：已有同尺寸遮罩时，非每2帧直接复用
        segFrameCount += 1
        if personMask != nil && lastMaskExtent == extent && segFrameCount % 2 != 0 {
            return
        }

        let maxDim: CGFloat = 512
        let scale = min(1.0, maxDim / max(extent.width, extent.height))
        let detImage = scale < 1.0 ? image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : image
        let detExtent = detImage.extent
        guard let cg = ciContext.createCGImage(
            detImage, from: detExtent,
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        ) else { return }

        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([segmentationRequest])
        } catch {
            return
        }

        guard let observation = segmentationRequest.results?.first else {
            personMask = nil
            return
        }
        // VNPixelBufferObservation 通过 pixelBuffer 暴露分割遮罩
        //（outputPixelFormat = OneComponent8，白=人像，黑=背景）
        let maskBuffer = observation.pixelBuffer

        var mask = CIImage(cvPixelBuffer: maskBuffer)
        // 归一化到原点
        mask = mask.transformed(by: CGAffineTransform(translationX: -mask.extent.origin.x,
                                                      y: -mask.extent.origin.y))
        // Vision 输出为 top-left 光栅，翻转到与 CIImage 一致的 bottom-left
        mask = mask.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: mask.extent.height))
        // 放大回原尺寸
        let sx = extent.width / mask.extent.width
        let sy = extent.height / mask.extent.height
        mask = mask.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        // 柔化边缘，减少锯齿
        mask = mask.applyingGaussianBlur(sigma: max(extent.width, extent.height) * 0.004)

        personMask = mask
        lastMaskExtent = extent
    }

    // MARK: - Utility

    func createCGImage(from ciImage: CIImage) -> CGImage? {
        guard let ciContext = ciContext else { return nil }
        return ciContext.createCGImage(ciImage, from: ciImage.extent, format: .BGRA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    func resetFaceTracking() {
        smoothedFaceRect = .zero
        leftEyePosition = .zero
        rightEyePosition = .zero
        mouthPosition = .zero
        hasFaceFeatures = false
        landmarks = LandmarkBoxes()
        landmarkExtent = .zero
        frameCount = 0
        framesWithoutFace = 0
        startupFrameCount = 0
        // 人像分割遮罩一并清理，避免换摄像头/重开预览时残留上一路遮罩
        personMask = nil
        lastMaskExtent = .zero
        segFrameCount = 0
    }
}

// MARK: - Filter Style Library (端侧滤镜风格库)

/// 端侧滤镜风格：全部用 iOS 12+ 就有的 CoreImage 基础效果实现，
/// 无网络、无第三方 SDK，风格设计偏"人像友好"，与美颜磨皮可叠加使用。
enum FilterStyle: String, CaseIterable {
    case original    // 原相机（不处理）
    case natural     // 自然（冷调 + 轻微鲜艳）
    case fresh       // 清新（明亮通透，冷暖适中）
    case cream       // 奶油肌（暖调柔和，低对比）
    case film        // 胶片（褪色暗部 + 轻暖）
    case coolWhite   // 冷白皮（提亮 + 降红 + 冷调）
    case sunny       // 暖阳（金色暖调 + 高光柔化）
    case mono        // 高级灰（低饱和 + 提升对比）

    var displayName: String {
        switch self {
        case .original:   return L10n.filterOriginal
        case .natural:    return L10n.filterNatural
        case .fresh:      return L10n.filterFresh
        case .cream:      return L10n.filterCream
        case .film:       return L10n.filterFilm
        case .coolWhite:  return L10n.filterCoolWhite
        case .sunny:      return L10n.filterSunny
        case .mono:       return L10n.filterMono
        }
    }

    /// 图标符号（SF Symbols），用于选择器预览
    var symbolName: String {
        switch self {
        case .original:   return "camera"
        case .natural:    return "leaf"
        case .fresh:      return "drop"
        case .cream:      return "cloud"
        case .film:       return "film"
        case .coolWhite:  return "snowflake"
        case .sunny:      return "sun.max"
        case .mono:       return "circle.lefthalf.filled"
        }
    }

    func apply(to image: CIImage) -> CIImage {
        let extent = image.extent
        switch self {
        case .original:
            return image

        case .natural:
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6000, y: 0)
                ])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.06])
                .cropped(to: extent)

        case .fresh:
            return image
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.12,
                    "inputBrightness": 0.04,
                    "inputContrast": 1.06
                ])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.10])
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6250, y: 0)
                ])
                .cropped(to: extent)

        case .cream:
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 5200, y: 8)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.02,
                    "inputBrightness": 0.03,
                    "inputContrast": 0.96
                ])
                .applyingFilter("CIBloom", parameters: ["inputIntensity": 0.15, "inputRadius": 6.0])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.05])
                .cropped(to: extent)

        case .film:
            // CIPhotoEffectFade 提供胶片褪色感，再抬升暗部 + 轻暖
            return image
                .applyingFilter("CIPhotoEffectFade")
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0.06),
                    "inputPoint1": CIVector(x: 0.25, y: 0.28),
                    "inputPoint2": CIVector(x: 0.5, y: 0.54),
                    "inputPoint3": CIVector(x: 0.75, y: 0.76),
                    "inputPoint4": CIVector(x: 1.0, y: 0.97)
                ])
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 5800, y: 6)
                ])
                .cropped(to: extent)

        case .coolWhite:
            // 冷白皮：提亮、降红、冷色温
            return image
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0.96, y: 0.03, z: 0.03, w: 0),
                    "inputGVector": CIVector(x: 0.02, y: 0.98, z: 0.02, w: 0),
                    "inputBVector": CIVector(x: 0.02, y: 0.05, z: 1.04, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                ])
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 7400, y: 0)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 0.95,
                    "inputBrightness": 0.05,
                    "inputContrast": 1.02
                ])
                .cropped(to: extent)

        case .sunny:
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 4700, y: 10)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.10,
                    "inputBrightness": 0.03,
                    "inputContrast": 1.03
                ])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.12])
                .applyingFilter("CIBloom", parameters: ["inputIntensity": 0.12, "inputRadius": 10.0])
                .cropped(to: extent)

        case .mono:
            return image
                .applyingFilter("CIPhotoEffectTonal")
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 0.35,
                    "inputBrightness": 0.01,
                    "inputContrast": 1.12
                ])
                .cropped(to: extent)
        }
    }
}

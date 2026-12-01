import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import AVFoundation
import UIKit
import os.log

/// 视频美颜管理器 - iOS 16~18 全版本兼容
///
/// 设计原则：
/// 1. 只用 iOS 12+ 就存在的基础滤镜（CIColorControls, CIGaussianBlur, CIUnsharpMask, CIBlendWithMask）
/// 2. 不强制色彩空间转换，让 CoreImage 自动管理
/// 3. CIContext 不设置 workingColorSpace（用默认 extendedLinearSRGB）
/// 4. createCGImage 不强制 format/colorSpace，保留原始色域
/// 5. 避免半透明图层混合（预乘alpha在线性空间不可靠）
class BeautyFilterManager {

    // MARK: - Properties

    /// Thread-safe snapshot of user-facing toggles. The sampleBuffer delegate
    /// reads these off MainActor while settings are written on MainActor.
    /// A lock guarantees no torn reads / data races; a single snapshot read
    /// keeps the three values mutually consistent within one frame.
    struct Settings {
        var beautyEnabled: Bool = false
        var beautyIntensity: Float = 0.5
        var filterEnabled: Bool = false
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
    
    private var smoothedFaceRect: CGRect = .zero
    private var leftEyePosition: CGPoint = .zero
    private var rightEyePosition: CGPoint = .zero
    private var mouthPosition: CGPoint = .zero
    private var hasFaceFeatures: Bool = false
    private var frameCount: Int = 0
    private var framesWithoutFace: Int = 0
    private var startupFrameCount: Int = 0

    // MARK: - Init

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
    /// 原来这些都在 init() 主线程同步执行，耗时 300-1200ms
    /// 现在全部移到后台，init() 仅需 ~0ms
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

        // 6. 预热人脸检测器
        _ = faceDetector?.features(in: warmupImage, options: [CIDetectorImageOrientation: 1])
    }

    // MARK: - Process Frame

    func processPixelBuffer(_ pixelBuffer: CVPixelBuffer) -> CVPixelBuffer {
        let settings = currentSettings()
        guard settings.beautyEnabled || settings.filterEnabled else { return pixelBuffer }
        guard let ciContext = ciContext else { return pixelBuffer }

        let inputImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = inputImage.extent
        var result = inputImage

        if settings.beautyEnabled {
            result = applyVideoBeauty(to: result, intensity: settings.beautyIntensity)
        }
        if settings.filterEnabled {
            result = applyNaturalFilter(to: result)
        }

        // 不强制色彩空间，让 CoreImage 自己处理
        ciContext.render(result, to: pixelBuffer, bounds: extent, colorSpace: nil)
        return pixelBuffer
    }

    func processImage(_ image: CIImage) -> CIImage {
        let settings = currentSettings()
        guard settings.beautyEnabled || settings.filterEnabled else { return image }

        // 跳过启动前5帧，等待相机曝光基本稳定
        startupFrameCount += 1
        if startupFrameCount < 5 || !isWarmedUp {
            return image
        }

        var result = image
        if settings.beautyEnabled {
            // 前30帧跳过人脸检测，只做调色（避免首次检测卡顿）
            let skipFaceDetection = startupFrameCount < 35
            result = applyVideoBeauty(to: result, intensity: settings.beautyIntensity, skipFaceDetection: skipFaceDetection)
        }
        if settings.filterEnabled {
            result = applyNaturalFilter(to: result)
        }
        return result
    }

    // MARK: - Video Beauty Pipeline (face-only, iOS 12+ compatible)

    /// 视频美颜 - 仅脸部磨皮，背景不受影响
    ///
    /// 流程：
    /// 1. 人脸检测（每3帧）
    /// 2. 有人脸：调色 + 磨皮 + 锐化，用人脸遮罩融合
    /// 3. 无人脸：仅轻微调色，不磨皮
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
        // 使用 Screen 混合 + 低透明度白色叠加，实现自然美白
        let whitenAmount = CGFloat(i * 0.12)  // 美白强度 0~12%
        let whiteOverlay = CIImage(color: CIColor(red: whitenAmount, green: whitenAmount, blue: whitenAmount, alpha: 1.0))
            .cropped(to: extent)
        let whitened = colorAdjusted.applyingFilter("CIScreenBlendMode", parameters: [
            kCIInputBackgroundImageKey: whiteOverlay
        ]).cropped(to: extent)

        // ========== Step 3: 脸部磨皮（适度） ==========
        // sigma 3~8，混合比 50~85%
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
        // 磨皮仅作用于皮肤区域（额头、脸颊、眼角）
        // 眼睛、鼻子、嘴巴保持美白+调色后清晰度
        let skinMask = createSkinOnlyMask(extent: extent, faceRect: smoothedFaceRect)
        let beautyResult = smoothed.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: whitened,  // 五官=美白+调色后原图（清晰）
            kCIInputMaskImageKey: skinMask          // 白色=磨皮区域，黑色=保留美白调色原图
        ]).cropped(to: extent)

        // ========== Step 5: 非脸部保留原图 ==========
        // 用人脸遮罩将美颜结果限定在脸部，非脸部使用未处理的原图
        let faceMask = createFaceOnlyMask(extent: extent, faceRect: smoothedFaceRect)
        let result = beautyResult.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,   // 背景=完全未处理的原图
            kCIInputMaskImageKey: faceMask        // 白色=脸部（美颜），黑色=非脸部（原图）
        ]).cropped(to: extent)

        return result
    }

    // MARK: - Face Detection

    private func detectFace(in image: CIImage) {
        guard let detector = faceDetector else { return }
        let faces = detector.features(in: image, options: [CIDetectorImageOrientation: 1])

        if let face = faces.first as? CIFaceFeature {
            framesWithoutFace = 0
            let newRect = face.bounds

            if smoothedFaceRect == .zero {
                smoothedFaceRect = newRect
            } else {
                let alpha: CGFloat = 0.25
                smoothedFaceRect = CGRect(
                    x: smoothedFaceRect.origin.x + (newRect.origin.x - smoothedFaceRect.origin.x) * alpha,
                    y: smoothedFaceRect.origin.y + (newRect.origin.y - smoothedFaceRect.origin.y) * alpha,
                    width: smoothedFaceRect.width + (newRect.width - smoothedFaceRect.width) * alpha,
                    height: smoothedFaceRect.height + (newRect.height - smoothedFaceRect.height) * alpha
                )
            }

            // 记录五官位置用于排除遮罩
            if face.hasLeftEyePosition {
                leftEyePosition = face.leftEyePosition
            }
            if face.hasRightEyePosition {
                rightEyePosition = face.rightEyePosition
            }
            if face.hasMouthPosition {
                mouthPosition = face.mouthPosition
            }
            hasFaceFeatures = face.hasLeftEyePosition || face.hasRightEyePosition || face.hasMouthPosition
        } else {
            framesWithoutFace += 1
            if framesWithoutFace > 30 {
                smoothedFaceRect = .zero
                hasFaceFeatures = false
            }
        }
    }

    // MARK: - Skin-Only Mask (exclude eyes, nose, mouth)

    /// 创建脸部区域遮罩（不含五官排除），用于将美颜效果限定在脸部
    /// 白色 = 脸部区域（应用美颜），黑色 = 非脸部（保留原图）
    /// 遮罩范围紧贴脸部轮廓，过渡区域窄，防止美颜模糊泄漏到背景
    private func createFaceOnlyMask(extent: CGRect, faceRect: CGRect) -> CIImage {
        // 适度扩展：仅覆盖脸部皮肤，不扩展到背景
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
        gradient.setValue(radius * 0.85, forKey: "inputRadius0")  // 紧凑的白色核心
        gradient.setValue(radius * 1.0, forKey: "inputRadius1")   // 窄过渡带，快速衰减到黑色
        gradient.setValue(CIColor.white, forKey: "inputColor0")
        gradient.setValue(CIColor.black, forKey: "inputColor1")

        guard let mask = gradient.outputImage?.cropped(to: extent) else {
            return CIImage(color: .white).cropped(to: extent)
        }
        // 轻微模糊遮罩边缘，避免硬边
        return mask.applyingGaussianBlur(sigma: radius * 0.03).cropped(to: extent)
    }

    /// 创建皮肤区域遮罩 - 包含人脸皮肤，排除五官
    /// 白色 = 磨皮区域（额头、脸颊、眼角、下巴皮肤）
    /// 黑色 = 保持原图（眼睛、鼻子、嘴巴 + 背景）
    private func createSkinOnlyMask(extent: CGRect, faceRect: CGRect) -> CIImage {
        // Step 1: 创建人脸区域的基础遮罩（包含额头扩展）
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

        // 人脸径向渐变遮罩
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

        // 轻微模糊遮罩边缘
        faceMask = faceMask.applyingGaussianBlur(sigma: radius * 0.05).cropped(to: extent)

        // Step 2: 从人脸遮罩中挖掉五官区域
        if hasFaceFeatures {
            let eyeRadius = faceRect.width * 0.16  // 眼睛排除半径
            let mouthRadiusX = faceRect.width * 0.22  // 嘴巴水平半径
            let mouthRadiusY = faceRect.height * 0.12 // 嘴巴垂直半径
            let noseRadius = faceRect.width * 0.12    // 鼻子排除半径

            // 左眼排除区
            if leftEyePosition != .zero {
                let eyeHole = createExclusionSpot(center: leftEyePosition, radius: eyeRadius, extent: extent)
                faceMask = faceMask.applyingFilter("CIMultiplyCompositing", parameters: [
                    kCIInputBackgroundImageKey: eyeHole
                ]).cropped(to: extent)
            }

            // 右眼排除区
            if rightEyePosition != .zero {
                let eyeHole = createExclusionSpot(center: rightEyePosition, radius: eyeRadius, extent: extent)
                faceMask = faceMask.applyingFilter("CIMultiplyCompositing", parameters: [
                    kCIInputBackgroundImageKey: eyeHole
                ]).cropped(to: extent)
            }

            // 嘴巴排除区（使用鼻子和嘴巴的中间位置作为鼻子中心）
            if mouthPosition != .zero {
                let mouthHole = createExclusionSpot(center: mouthPosition, radius: max(mouthRadiusX, mouthRadiusY), extent: extent)
                faceMask = faceMask.applyingFilter("CIMultiplyCompositing", parameters: [
                    kCIInputBackgroundImageKey: mouthHole
                ]).cropped(to: extent)

                // 鼻子排除区（位于两眼中心和嘴巴之间）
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

    /// 创建一个圆形排除区（黑色圆心渐变到白色边缘）
    /// 用于从遮罩中"挖掉"五官区域
    private func createExclusionSpot(center: CGPoint, radius: CGFloat, extent: CGRect) -> CIImage {
        guard let gradient = CIFilter(name: "CIRadialGradient") else {
            return CIImage(color: .white).cropped(to: extent)
        }
        gradient.setValue(CIVector(x: center.x, y: center.y), forKey: "inputCenter")
        gradient.setValue(radius * 0.5, forKey: "inputRadius0")   // 核心黑色区域（完全不磨皮）
        gradient.setValue(radius * 1.0, forKey: "inputRadius1")   // 渐变过渡到白色
        gradient.setValue(CIColor.black, forKey: "inputColor0")   // 中心黑色 = 不磨皮
        gradient.setValue(CIColor.white, forKey: "inputColor1")   // 外围白色 = 正常磨皮

        guard let spot = gradient.outputImage?.cropped(to: extent) else {
            return CIImage(color: .white).cropped(to: extent)
        }
        return spot
    }

    // MARK: - Natural Filter

    private func applyNaturalFilter(to image: CIImage) -> CIImage {
        let cooled = image.applyingFilter("CITemperatureAndTint", parameters: [
            "inputNeutral": CIVector(x: 6500, y: 0),
            "inputTargetNeutral": CIVector(x: 6000, y: 0)
        ])

        let vibrant = cooled.applyingFilter("CIVibrance", parameters: [
            "inputAmount": 0.06
        ])

        return vibrant.cropped(to: image.extent)
    }

    // MARK: - Utility

    /// createCGImage - 显式指定 BGRA8 格式和 sRGB 色彩空间
    /// iOS 18 要求显式指定格式与色彩空间，否则可能返回 nil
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
        frameCount = 0
        framesWithoutFace = 0
        startupFrameCount = 0
    }
}

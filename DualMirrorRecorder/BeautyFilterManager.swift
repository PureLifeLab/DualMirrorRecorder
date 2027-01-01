import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import AVFoundation
import UIKit
import Vision
import ImageIO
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

    /// 开箱默认的基础人像美颜：首次安装默认关闭（与文案一致），强度落在滑杆的整格上（step=0.1）。
    /// 用户可在设置页随时开启；开关一经改动即持久化，老用户升级后沿用自己上次的开关状态。
    ///
    /// 0.4 → 0.6 的依据（宿主机 .tmp/color/beauty_env9.swift 第十四节，
    /// 量具已修掉位图行序翻转，几何与 App 定稿一致）：
    ///   i=0.4（旧默认）：颊 L* +9.67、额 +10.73、皱纹对比残留 78.24%
    ///   i=0.6（新默认）：颊 L* +12.04、额 +13.62、皱纹对比残留 69.42%
    ///   同档背景 ΔL* +0.00 / 高频 100.00% / 差值 0.00，头发 +0.00，衣服高频 100%
    ///   ——抬强度没有把效果漏到环境，代价只是皮肤纹理 95.24% → 92.67%。
    static let defaultBeautyEnabled = false
    static let defaultBeautyIntensity: Float = 0.6

    /// 上一版（build 27 及以前）的开箱默认强度。
    static let legacyDefaultBeautyIntensity: Float = 0.4

    /// 「用户亲手改过强度」的标记键。只有设置页保存与应用预设会置位。
    static let beautyIntensityChosenKey = "beautyIntensityUserChosen"

    /// 存量数据的一次性迁移，纯函数（写盘与判定时机由 `CameraManager` 负责，便于单测穷举）。
    ///
    /// 为什么必须迁移：强度滑杆在非 Pro 用户那里是禁用的
    /// （`RecordingSettingsView` 的 `.disabled(!purchaseManager.isPro)`），
    /// 也就是说免费用户**没有能力**把值调成 0.4——他们持久化到的 0.4 就是旧版默认值。
    /// 这一轮把增强重点收进脸内，如果不迁移，存量用户升级后看到的仍是旧力度。
    ///
    /// 为什么只在「没亲手改过」时才动：Pro 用户可以拖滑杆，40% 可能是他刻意的选择，
    /// 不能因为等于旧默认就当没选过。
    static func migratedBeautyIntensity(storedValue: Float?, userDidChoose: Bool) -> Float {
        guard let stored = storedValue else { return defaultBeautyIntensity }
        guard !userDidChoose, abs(stored - legacyDefaultBeautyIntensity) < 0.0001 else { return stored }
        return defaultBeautyIntensity
    }

    // MARK: - Settings

    /// Thread-safe snapshot of user-facing toggles. The sampleBuffer delegate
    /// reads these off MainActor while settings are written on MainActor.
    /// A lock guarantees no torn reads / data races; a single snapshot read
    /// keeps all values mutually consistent within one frame.
    struct Settings {
        var beautyEnabled: Bool = false
        var beautyIntensity: Float = BeautyFilterManager.defaultBeautyIntensity
        var filterStyleID: String = FilterStyle.original.rawValue
        // Vision 驱动的局部精修（Pro）
        // 删减记录：亮眼 / 美牙 已在 build 32 移除——宿主机量具 .tmp/color/beauty_cut.swift §廿九之A
        // 实测亮眼把眼周高频从 77.18% 抬到 88.03%（在承诺柔肤的位置放大毛孔），
        // 美牙在闭嘴时把唇 a* 拉低 1.57、与唇色同开时抵掉约 21% 的唇色收益。唇色有效，保留。
        var lipTintEnabled: Bool = false         // 唇色
        var retouchIntensity: Float = 0.5        // 精修强度
    }

    // 删减记录（1.5.0）：虚拟背景 / 背景虚化整条功能已移除——
    // 人像遮罩在 512px 网格上生成后拉回原尺寸再高斯柔化，实测 1080p 的 10–90% 过渡带 = 20 px、
    // 4K = 39 px，且遮罩每 2 帧才更新，运动中边缘每 33ms 跳一次（量具 .tmp/color/probe_seg.swift）。
    // 旧偏好/旧预设里的 "backgroundMode" 键不再读取，残留数据自然失效。

    // MARK: - Geometry & Strength (pure, unit-testable)

    /// 美颜「强度 + 遮罩几何」的纯计算集合。
    ///
    /// 抽成独立 enum 有两个原因：
    /// ① 不依赖 CIContext / Vision，可直接单测，调参不会悄悄回退；
    /// ② 磨皮强度（sigma）与遮罩形状是美颜观感最容易出错的两处，集中在一处便于回归对比。
    enum BeautyGeometry {

        /// 规范空间高度（像素）。磨皮模糊固定在这个尺度上计算，
        /// 使 720p 预览与 1080p / 4K 导出的观感和耗时都保持一致。
        static let canonicalHeight: CGFloat = 720

        /// 规范空间「缩小→模糊→放大」中，放大本身带来的额外平滑的补偿系数。
        /// 宿主机实测（.tmp/beauty_calib.swift）：取 0.90 时 1080p / 4K 的高频抑制率
        /// 回到 720p 基准的 99.6% / 96.7%；取 1.00 时会过磨到 120% 左右。
        static let canonicalCompensation: CGFloat = 0.90

        /// 「标准脸」在规范空间里的脸高占比（竖屏自拍构图经验值）。
        static let referenceFaceHeightRatio: CGFloat = 0.45

        /// 人脸尺寸自适应系数的夹取范围：远景别糊不动，大特写别糊成一片。
        static let faceScaleRange: ClosedRange<CGFloat> = 0.60...1.60

        /// 同时磨皮的最多人脸数。
        static let maxFaces = 4

        /// 小脸忽略阈值：面积不足主脸的 6% 就不单独建遮罩。
        static let minSecondaryAreaRatio: CGFloat = 0.06

        /// 连续多少次「检测不到人脸」后清空遮罩。检测每 3 帧一次 → 约 0.4s。
        static let staleFaceThreshold = 4

        /// 启动期前 N 帧不做美颜：等曝光/白平衡稳定，也避开首次 Vision 检测掉帧。
        static let warmupFrames = 18

        /// 人脸检测节流：每 N 帧检测一次（中间帧复用上一次遮罩）。
        /// 注意这只是**静止时**的节流；快速移动时会降到 1，见 `stride(forMotion:)`。
        static let detectionStride = 3

        // MARK: 运动自适应跟踪（治「快速移动会有光圈」）

        /// 门控平滑系数下限：脸不动时保持原有的防抖强度，避免静止画面上遮罩边缘呼吸。
        static let trackAlphaMin: CGFloat = 0.30
        /// 平滑系数上限。不给到 1.0 是为了留住亚像素级的抗抖（关键点本身有 ±1px 抖动）。
        static let trackAlphaMax: CGFloat = 0.90
        /// 位移达到脸高这个比例时取满 α；再快也不再超，保证快速平移不出现「过冲」。
        /// **build 36 从 0.30 收到 0.05**（移动光晕修复，.tmp/motion/probe.swift 量化）：
        /// 0.30 时 5px/帧（150px/s 平移）的 α 只有 ~0.4，稳态滞后 ≈ 13px，而椭圆主路径
        /// 门控外缘只有 ~1% 余量（退路矩形有 6% 内缩），滞后多少就漏多少到头发/背景。
        /// 收到 0.05 后慢速平移滞后 3-4px、泄漏均值 843→463 px²；静止 ±1px 抖动的
        /// α 仍是 0.30-0.33，防抖不变。
        static let trackFullMotionRatio: CGFloat = 0.05
        /// 两次检测之间的位移超过脸高这个比例，就逐帧检测（不等 3 帧）。
        /// **build 36 从 0.06 收到 0.03**：0.06 时 120-240px/s 的中等平移仍按 3 帧一检，
        /// 目标本身过时 3 帧（滞后下限 = 3v ≈ 12px）；收到 0.03 后 ≥120px/s 即逐帧检，
        /// 滞后下限降到单帧 (1-α)·v ≤ 2px。
        static let fastMotionRatio: CGFloat = 0.03
        /// 单帧推进不足这个像素数就视为已对齐：保持原值、不失效遮罩缓存。
        static let trackSnapEpsilon: CGFloat = 0.35

        /// 磨皮作用区（Step 9「仅脸部」）扩张比例：侧 / 额 / 下巴。
        /// **仅在拿不到关键点时使用**（CIDetector 退路 / 关键点未就绪的帧）。
        /// 旧值 (0.15, 0.35, 0.10) 的外接椭圆四个角落在背景上：宿主机实测
        /// （.tmp/color/beauty_env2.swift）该环带平均被改 2.98/255、高频掉 8%、
        /// 黑点被抬 1.81 倍——这就是用户说的「对环境虚化」，收到 (0.06, 0.30, 0.06)/outer 1.00 后
        /// 环带差值 0.50、背景差值 0.04（.tmp/color/beauty_env3.swift 第五节 A5 行）。
        ///
        /// **build 30 再收一档**，因为用户报「快速移动会有光圈」：快速移动正是关键点最容易掉线的时刻，
        /// 而上面那组退路在字节级口径下仍然漏 —— 宿主机实测（.tmp/color/beauty_env10.swift §廿四/廿五，
        /// 定档 i=0.6，「非脸部」严格口径含脖子）被改动的环境像素 **8524 个、最大差 52/255、
        /// 固定环带峰值 ΔL\* 18.72**（环带高频掉到 97.69%）。这条软边亮弧压在头发和背景上
        /// 看到的就是「光圈」。收到 side 0.00 / bottom 0.02 / inner 0.86 / outer 0.94 后：
        /// **环境改动 0 像素、峰值差 0、环带峰值 0.00、高频 100%**，而颊部提亮 +12.04 一位没动
        /// （额头从 +8.27 降到 +3.71——退路本来就比主路径的 +13.62 弱，宁可少白也不要亮边）。
        /// **§廿七 用定稿这组常量重测遮罩滞后**（严格环境口径）：门控平移 ≤12 px 时环境改动仍是
        /// **0 像素**（同样滞后下主路径要漏 1873 px），19 px 时 10 px、24 px 时 656 px。
        /// 修复后的跟踪残差正好压在 ≤12 px 档（见 `advanceTracking()` 注释），所以快移掉进退路也不糊亮弧。
        static let faceExpand = (side: CGFloat(0.00), top: CGFloat(0.30), bottom: CGFloat(0.02))
        static let faceGateInner: CGFloat = 0.86
        static let faceGateOuter: CGFloat = 0.94
        /// 皮肤区（Step 4「排除五官」）扩张比例：侧 / 额 / 下巴（同上，退路用）。
        static let skinExpand = (side: CGFloat(0.28), top: CGFloat(0.34), bottom: CGFloat(0.55))
        static let skinGateInner: CGFloat = 0.70
        static let skinGateOuter: CGFloat = 1.10

        // MARK: 皮肤椭圆门控（主路径）

        /// 三个比例用来把关键点包围框拼成「可见皮肤范围」（含额头）：
        /// Vision **没有** faceOval / forehead 区域（iOS 27.3 SDK 里 `VNFaceLandmarks2D`
        /// 只有 allPoints、faceContour、左右眼、左右眉、nose、noseCrest、medianLine、
        /// 内外唇、左右瞳孔），能确定皮肤上下界的只有 `faceContour`（颊→下巴→颊）
        /// 和两条眉毛，所以发际只能估算，不能指望 API 给。
        ///
        /// 用它当门控基准，比「矩形脸框的外接椭圆」同时赢两件事：
        /// ① 额头（额纹所在地）本来被矩形上沿切掉，旧门控下额头只拿到 0.61 的遮罩；
        /// ② 下沿收到真实下巴、左右收到脸颊，椭圆不再压到背景与鬓角。
        ///    宿主机实测（默认档 i=0.4）：颊 +9.67、额 +3.36 → +10.73，
        ///    环带差值 2.98 → 0.01，背景/头发/衣服逐位相同，纹理保留 91.99% → 95.24%。
        ///
        /// 经典三分法给的是「发际→眉线 ≈ 眉线→下巴」，但发际只能估算，所以这个值必须由
        /// 泄漏实验定：.tmp/color/beauty_env3.swift 第五节扫 0.40/0.45/0.50/0.56/0.62，
        /// 0.40 椭圆顶 786.16 够不到真值发际 819.20（额只 +5.94），
        /// 0.50 顶到 822.20（额 +10.73，遮罩额 0.87），0.56 起头发 ΔL* 已经 +0.09、
        /// 高频掉到 99.37%。第六节再把 0.50 拉到满档复核：头发 ΔL* 仍 +0.00、
        /// 高频 100%、背景差值 0.00——所以定 0.50，比三分法略多给一点是安全的。
        static let foreheadRatio: CGFloat = 0.50
        /// 下沿比 faceContour 最低点再往下让 7%（眉线→下巴的比例），避免下巴尖留一圈硬边。
        static let chinDropRatio: CGFloat = 0.07
        /// 总宽 = max(脸框宽, 轮廓宽) × 1.04；脸颊以外就是背景，不再外扩。
        static let sideOutRatio: CGFloat = 1.04
        /// Vision bbox 把头发也算进脸框（实测 1280 宽截图 bbox 711 vs 轮廓 560），
        /// 用 bbox 定宽会把两侧鬓角卷进提亮区。轮廓 ≥ 脸框宽一半（可信）时改用轮廓定宽，
        /// 软边外扩降到 1.02 —— 真机截图量化（.tmp/ring v3）：两侧鬓角 +16.4 → 0.0。
        static let contourWidthPreferenceRatio: CGFloat = 0.5
        static let contourSideOutRatio: CGFloat = 1.02

        /// 由真实关键点推导「可见皮肤范围」的外接矩形（bottom-left 坐标系，与 CIImage 同向）。
        /// 任一关键点缺失时逐条退回脸框自身，因此调用方不必区分“有没有轮廓/眉毛”。
        ///
        /// - Parameter hairlineY: 实测发际线（det 尺度扫描得到，见 `detectHairlineY`）。
        ///   提供且落在 (眉顶, 眉顶+0.75·span) 内时椭圆顶用它 —— 这是灰环修复的核心：
        ///   固定 0.50·span 会冲进头发（实测 B 图椭圆顶 td 249 vs 真发际 533），遮罩软边
        ///   盖住头发后 CIToneCurve 把暗发抬亮 +8~20/255，形成灰色圈。扫描失败回退
        ///   固定比例，行为与旧版完全一致。
        static func skinOval(faceRect: CGRect, contour: CGRect?, brows: [CGRect],
                             hairlineY: CGFloat? = nil) -> CGRect {
            guard faceRect.width > 0, faceRect.height > 0 else { return .zero }
            let browTop = brows.filter { $0.width > 0 && $0.height > 0 }
                .map { $0.maxY }
                .max() ?? faceRect.maxY
            let chinY = (contour.flatMap { $0.height > 0 ? Optional($0.minY) : nil }) ?? faceRect.minY
            let span = max(browTop - chinY, faceRect.height * 0.5)   // 眉线→下巴，防退化
            let top: CGFloat
            if let hairline = hairlineY, hairline > browTop,
               hairline - browTop < span * HairlineScan.scanRange {
                top = hairline
            } else {
                top = browTop + span * foreheadRatio
            }
            let bottom = chinY - span * chinDropRatio
            let width: CGFloat
            if let contourWidth = contour?.width, contourWidth >= faceRect.width * contourWidthPreferenceRatio {
                width = contourWidth * contourSideOutRatio
            } else {
                width = max(faceRect.width, contour?.width ?? 0) * sideOutRatio
            }
            return CGRect(x: faceRect.midX - width / 2, y: bottom,
                          width: width, height: max(top - bottom, 1))
        }

        // MARK: 发际扫描（灰环修复）

        /// 固定 0.50·span 的椭圆顶会冲进头发，遮罩软边 + CIToneCurve 把暗发抬亮
        /// 形成灰环。这里在 det 小图（≤640）上按肤色线索实测发际线。全部值由
        /// .tmp/ring 真机截图量化实验定档（两张图 A/B，发迹带 Δluma 全部 → 0）。
        enum HairlineScan {
            /// 竖带中心相对脸框中线的偏移（×脸框宽）：中带 + 左右带。
            static let stripSideOffsets: [CGFloat] = [-0.22, 0.00, 0.22]
            /// 竖带半宽（×脸框宽）。
            static let stripHalfWidth: CGFloat = 0.10
            /// 参考带（皮肤基准）：眉顶上方 0.05–0.20·span，行值取中位抗阴影/高光。
            static let refBandTop: CGFloat = 0.05
            static let refBandBottom: CGFloat = 0.20
            /// 自眉顶向上最多扫 0.62·span。**build 37 从 0.75 收紧**：头顶强光（顶灯/
            /// 逆光）会把发际上缘打成高亮光滑带，暖度不掉、纹理不爆，扫描要么 nil、
            /// 要么在灯带边界误触发——误触发值几乎都落在 0.6·span 以上的头顶区。
            /// 收到 0.62 后这类候选直接挡在采纳之外，宁回退固定比例少美白，
            /// 也不把遮罩顶进头发/灯带（用户报「头顶有光时光晕反复出现」）。
            static let scanRange: CGFloat = 0.62
            /// 候选发际必须落在眉顶上方 (0.14, 0.75)·span：太近是眉上反光/额纹假触发，
            /// 太远已经越过头顶。0.06 档（build 37）放进了「发际阴影带下缘」的候选：
            /// 真机两帧实测采纳值都停在 0.23·span（真发际 0.44~0.52·span），额头大片
            /// 真皮肤常年拿不到提亮，暗光下呈灰斑。提到 0.14 后这类候选直接拒收，
            /// 椭圆顶贴回真发际（.tmp/face 探针：pip1 椭圆顶 td252→229、pip2 241→212，
            /// 眉上带提亮 +7.6→+16.4 / +7.9→+17.2，发缘暗像素带提亮保持 +0.0）。
            static let minValidity: CGFloat = 0.14
            /// 参考带暖度（R−B）低于 0.06 时暖判据不可用（冷光场景皮肤也偏中性），
            /// 只靠纹理判据。
            static let warmRefFloor: Double = 0.06
            /// 暖判据：行暖度 < max(0.03, 参考暖度×0.45) 连续 3 行 = 离开皮肤进头发。
            static let warmFloor: Double = 0.03
            static let warmScale: Double = 0.45
            /// 纹理判据：行内亮度 std > max(6.0/255, 参考 std×2.2) 连续 3 行（碎发/乱发）。
            static let stdFloor: Double = 6.0
            static let stdScale: Double = 2.2
            /// std 判据的暗度门槛：触发行亮度须比参考带中位暗 `max(0.10, 0.30·refLuma)`
            /// 才算「真碎发/发际阴影」。没有它，明亮暖色皮肤上的额纹（std 爆但并不比
            /// 参考带暗）会被当发际——暗帧模拟实测在眉上 0.04·span 触发，距旧
            /// minValidity 0.06 窗口一线之隔，是间歇性灰斑的第二路径（.tmp/face：
            /// pip1 带0 触发行 luma 175 vs 参考 172、pip2 174 vs 176）。
            static let darkFloorBase: Double = 0.10
            static let darkFloorScale: Double = 0.30
            /// 触发去抖行数。
            static let debounceRows = 3
            /// 采纳后向图像下方（CI +y）让 0.04·span 余量：美白起点略低于实测发际，
            /// 宁可额缘少提一点，也不碰头发。
            static let marginRatio: CGFloat = 0.04
        }

        /// 在检测尺度 RGBA8 缓冲（sRGB gamma 字节，行 0 = 图顶，原点 (0,0)）上扫描发际线。
        /// 双判据：暖度塌（R−B 相对参考带骤降，暖场景）或行内亮度 std 爆**且**明显暗于
        /// 参考带（冷光/碎发），连续 `debounceRows` 行触发；三条竖带独立扫描后取中位数
        /// 采纳 —— 旧版取 CI 最小会把椭圆顶系统性钉在最早触发的单带上（实测停在发际
        /// 阴影带下缘 0.23·span，真发际 0.44~0.52·span），额头常年欠提亮，暗光下呈灰斑。
        /// 返回 CI 向上坐标（det 局部坐标，含 margin 余量）；全部带未触发/越界返回 nil，
        /// 调用方回退 `foreheadRatio` 固定比例。
        static func detectHairlineY(px: [UInt8], detW: Int, detH: Int,
                                    browTopDet: CGFloat, spanDet: CGFloat,
                                    faceMidXDet: CGFloat, faceWidthDet: CGFloat) -> CGFloat? {
            guard detW > 4, detH > 8, px.count >= detW * detH * 4 else { return nil }
            guard faceWidthDet > 0, spanDet > 0 else { return nil }

            // 一行竖带的 (亮度均值, 暖度 R−B, 亮度 std)
            func rowStats(row: Int, x0: Int, x1: Int) -> (luma: Double, warm: Double, std: Double) {
                var ls: [Double] = [], wa = 0.0
                for x in x0...x1 {
                    let i = (row * detW + x) * 4
                    ls.append(Double(px[i]) * 0.299 + Double(px[i + 1]) * 0.587 + Double(px[i + 2]) * 0.114)
                    wa += (Double(px[i]) - Double(px[i + 2])) / 255
                }
                let m = ls.reduce(0, +) / Double(ls.count)
                let varr = ls.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(ls.count)
                return (m, wa / Double(ls.count), varr.squareRoot())
            }

            func scanStrip(cx: CGFloat, half: CGFloat) -> Double? {
                let browTopRow = Int((Double(detH) - Double(browTopDet)).rounded())
                let startRow = browTopRow - 3
                guard startRow > 8 else { return nil }
                let x0 = max(0, Int(cx - half)), x1 = min(detW - 1, Int(cx + half))
                guard x1 - x0 >= 3 else { return nil }
                let refHiRow = Int((Double(detH) - Double(browTopDet + spanDet * HairlineScan.refBandTop)).rounded())
                let refLoRow = Int((Double(detH) - Double(browTopDet + spanDet * HairlineScan.refBandBottom)).rounded())
                let refHi = min(detH - 1, refHiRow), refLo = max(0, refLoRow)
                guard refHi > refLo, refHi - refLo >= 1 else { return nil }
                var refLuma: [Double] = [], refWarm: [Double] = [], refStd: [Double] = []
                for row in refLo...refHi {
                    let s = rowStats(row: row, x0: x0, x1: x1)
                    refLuma.append(s.luma); refWarm.append(s.warm); refStd.append(s.std)
                }
                func median(_ v: [Double]) -> Double {
                    let s = v.sorted()
                    return s[s.count / 2]
                }
                let refL = median(refLuma)
                let refW = median(refWarm), refS = median(refStd)
                let warmOK = refW >= HairlineScan.warmRefFloor
                let thrWarm = max(HairlineScan.warmFloor, refW * HairlineScan.warmScale)
                let thrStd = max(HairlineScan.stdFloor, refS * HairlineScan.stdScale)
                // std 触发还须明显暗于参考带：明亮额纹（std 爆、亮度不降）不再当发际。
                let darkFloor = refL - max(HairlineScan.darkFloorBase, refL * HairlineScan.darkFloorScale)
                var warmRun = 0, stdRun = 0
                var row = startRow
                let minRow = max(0, startRow - Int(spanDet * HairlineScan.scanRange))
                while row >= minRow {
                    let s = rowStats(row: row, x0: x0, x1: x1)
                    if warmOK && s.warm < thrWarm { warmRun += 1 } else { warmRun = 0 }
                    if s.std > thrStd && s.luma < darkFloor { stdRun += 1 } else { stdRun = 0 }
                    if warmRun >= HairlineScan.debounceRows || stdRun >= HairlineScan.debounceRows {
                        return Double(detH - (row + 2))   // 触发带顶端（更靠头发一侧）
                    }
                    row -= 1
                }
                return nil
            }

            let stripHalf = faceWidthDet * HairlineScan.stripHalfWidth
            var candidates: [CGFloat] = []
            for offset in HairlineScan.stripSideOffsets {
                if let y = scanStrip(cx: faceMidXDet + faceWidthDet * offset, half: stripHalf) {
                    if y > browTopDet + spanDet * HairlineScan.minValidity,
                       y < browTopDet + spanDet * HairlineScan.scanRange {
                        candidates.append(CGFloat(y))
                    }
                }
            }
            guard !candidates.isEmpty else { return nil }
            // 三带中位数（与 .tmp/face 探针验证行为一致，偶数取排序中位元素），
            // 单带的假早/假晚触发不再主导采纳值。
            let picked = candidates.sorted()[candidates.count / 2]
            return picked + spanDet * HairlineScan.marginRatio
        }

        // MARK: 椭圆门控

        /// 门控椭圆相对皮肤椭圆的扩张比例与软边。side/top 取负值是有意的——
        /// 留一点安全边，避免把发丝、耳前背景卷进来。
        static let ovalGateExpand = (side: CGFloat(-0.03), top: CGFloat(-0.02), bottom: CGFloat(0.00))
        static let ovalGateInner: CGFloat = 0.92
        static let ovalGateOuter: CGFloat = 1.02
        static let ovalSkinExpand = (side: CGFloat(0.02), top: CGFloat(-0.02), bottom: CGFloat(0.06))
        static let ovalSkinInner: CGFloat = 0.86
        static let ovalSkinOuter: CGFloat = 1.04

        /// 一个椭圆门控的完整描述：外接矩形 + 软边内/外半径比。
        /// 遮罩（Step 2.5 / Step 8 / Step 9）与「模糊只算脸盒」（Step 5）必须用同一份几何，
        /// 否则模糊范围比门控大就会又去糊背景——所以集中在这里，只允许一处定义。
        struct GateSpec {
            var rect: CGRect
            var inner: CGFloat
            var outer: CGFloat
            var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
            var rx: CGFloat { rect.width / 2 }
            var ry: CGFloat { rect.height / 2 }
        }

        /// 「仅脸部」门控：有推导出的皮肤椭圆就走它（主路径），否则用收紧后的矩形脸框退路。
        static func gateSpec(for face: TrackedFace) -> GateSpec? {
            if face.oval.width > 0, face.oval.height > 0 {
                return GateSpec(rect: expanded(face.oval, side: ovalGateExpand.side,
                                               top: ovalGateExpand.top,
                                               bottom: ovalGateExpand.bottom),
                                inner: ovalGateInner, outer: ovalGateOuter)
            }
            guard face.rect.width > 0, face.rect.height > 0 else { return nil }
            return GateSpec(rect: expanded(face.rect, side: faceExpand.side,
                                           top: faceExpand.top,
                                           bottom: faceExpand.bottom),
                            inner: faceGateInner, outer: faceGateOuter)
        }

        /// 「仅皮肤」门控（比脸部门控略大，再挖五官洞）。基准矩形同样优先皮肤椭圆。
        static func skinSpec(for face: TrackedFace) -> GateSpec? {
            if face.oval.width > 0, face.oval.height > 0 {
                return GateSpec(rect: expanded(face.oval, side: ovalSkinExpand.side,
                                               top: ovalSkinExpand.top,
                                               bottom: ovalSkinExpand.bottom),
                                inner: ovalSkinInner, outer: ovalSkinOuter)
            }
            guard face.rect.width > 0, face.rect.height > 0 else { return nil }
            return GateSpec(rect: expanded(face.rect, side: skinExpand.side,
                                           top: skinExpand.top,
                                           bottom: skinExpand.bottom),
                            inner: skinGateInner, outer: skinGateOuter)
        }

        /// Step 5 模糊的作用盒 = 各脸「仅脸部」门控矩形。传下去后整帧重采样
        /// 只会发生在脸这一小块（宿主机实测 0.22 → 0.12 ms/帧，且环境指标不变），
        /// 属于纯性能收益；环境不受影响靠的是上面的门控几何收紧。
        static func blurBoxes(for faces: [TrackedFace]) -> [CGRect] {
            faces.compactMap { gateSpec(for: $0)?.rect }
        }

        /// 画面高度 → 规范空间缩放系数（只缩不放，避免小图被放大后噪声变糊）。
        static func canonicalScale(frameHeight: CGFloat) -> CGFloat {
            guard frameHeight > 0 else { return 1 }
            return min(1, canonicalHeight / frameHeight)
        }

        /// 规范空间下的人脸高度（= 当前遮罩用的脸高）。
        static func canonicalFaceHeight(faceHeight: CGFloat, frameHeight: CGFloat) -> CGFloat {
            faceHeight * canonicalScale(frameHeight: frameHeight)
        }

        /// 人脸尺寸系数：脸在规范空间里越大 → 皮肤特征像素越多 → 需要更大的 sigma。
        static func faceScale(faceHeightInCanonical: CGFloat) -> CGFloat {
            guard faceHeightInCanonical > 0 else { return 1 }
            let raw = faceHeightInCanonical / (canonicalHeight * referenceFaceHeightRatio)
            return min(faceScaleRange.upperBound, max(faceScaleRange.lowerBound, raw))
        }

        /// 淡皱模糊半径（规范空间像素）。定位在「皱纹 / 痘印」尺度而不是毛孔尺度：
        /// σ 7.0 + i·5.0（≈6.3~10.8），配合下面的 max-lift 只抬暗线。
        /// 宿主机实测（.tmp/beauty_tune3.swift）：同样把皱纹对比度压到 65% 时，
        /// 纯高斯磨皮只剩 60% 毛孔纹理，本方案留 82%。
        static func wrinkleSigma(intensity: Float, faceHeight: CGFloat, frameHeight: CGFloat) -> CGFloat {
            let i = pow(CGFloat(intensity), 0.85)
            let base = (7.0 + i * 5.0) * canonicalCompensation
            let scale = faceScale(faceHeightInCanonical: canonicalFaceHeight(faceHeight: faceHeight,
                                                                            frameHeight: frameHeight))
            return base * scale
        }

        /// 淡皱强度：max(模糊, 处理图) 与处理图的混合比例，build 33 起为 0.26~0.78。
        /// 语义是「把低于局部均值的暗线抬平多少」，不是「糊掉多少」。
        ///
        /// 这个上限曾经被从 1.00 一刀压到 0.78，那是修「灰蒙蒙」的关键一刀：max-lift 分不清
        /// 「皱纹」和「眉毛 / 眼线 / 眼窝 / 鼻侧影」——它们都是比局部均值暗的像素，
        /// 抬得越狠，脸内的暗结构越被抬平，观感就是发灰发闷。宿主机实测
        /// （.tmp/color/beauty_hazy2.swift，皮肤区 L* 跨度 14 的真实明暗脸）：
        ///   0.815（旧默认档）：毛孔纹理只剩 81.9%，眉毛对比 85.5%，脸外黑点被抬 +1.36 L*
        ///   0.628（上一版默认档 i=0.4）：纹理 89.8%，皱纹对比残留 74.6%，脸外泄漏 +0.81
        ///
        /// 上限能一路放宽，靠的是两个前提，缺一不可：
        /// ① 暗结构改由**遮罩几何**保护（眉框挖洞 + 门控收到脸椭圆内），不再靠压低强度换通透；
        /// ② 测量口径换成 .tmp/color/beauty_env2.swift 一族——它的门控基准与真实皮肤范围对齐，
        ///    且修掉了位图行序与 CIImage y 轴相反的问题（旧脚本所有与门控相关的数字都重测过）。
        ///
        /// 0.82 → 0.90（本轮「只增强脸部」的第一刀）。同口径实测（.tmp/color/beauty_env9.swift
        /// 第十四节，新默认档 i=0.6）：皱纹对比残留 78.24% → 69.42%，眉毛对比保留仍有 98.09%，
        /// 皮肤纹理 95.24% → 92.67%，抬黑比 0.61 → 0.52，暗/中/亮三带 ΔC* +0.42 / −0.02 / −0.73
        /// （色偏 0.85，没有三带齐负＝不发灰）；**背景 ΔL* +0.00、高频保留 100.00%、差值 0.00，
        /// 头发 +0.00，衣服高频 100.00%，危险环带 +0.01**。
        /// 环境这块不只是「统计上没动」，而是**逐位没动**：最后一道 faceMask≈0 的 755,752 个像素
        /// 改动数为 0、最大单通道字节差 0（.tmp/color/beauty_env10.swift 第十六~十九节，
        /// 该节的位图按 rowIdx 翻过行序，与遮罩同口径；全零效果自检同样 0 改动，排除量具误差）。
        /// 满档 i=1.00 也验过：颊 +16.33、皱纹残留 55.79%、眉条 96.17%、纹理 88.85%、
        /// 三带 +0.47 / −0.24 / −1.23；同几何同美白、只把系数换回 0.32 的旧上限满档是
        /// 皱纹 63.78%、眉条 97.70%、纹理 90.92%、三带 +0.50 / −0.23 / −1.22
        /// （.tmp/color/beauty_env10.swift 第十五节）——放宽上限换来 8 个点的淡纹，
        /// 通透度没有退化。
        ///
        /// **build 31 再抬一档并封顶**（0.40 → 0.52，上限 0.90），因为用户报「淡纹再优化一下，
        /// 美白有点太亮了」。同口径重测（`.tmp/color/beauty_tone.swift` §廿八之2/之3/之4，
        /// 该轮把量具两处坑一起修了：runPipe2 的 sigma 曾钉死在 i=0.4，而 App 的 sigma 随强度走；
        /// 斜纹用定长 ±16 采样会读到别的结构，改成「沿预测线位 ±18 px 找最暗点」重定位）：
        /// 默认档 i=0.6 皱纹对比残留 **68.71% → 59.98%**、法令纹 **83.98% → 79.53%**、
        /// 细纹 69.66% → 66.91%；代价是眉条 97.38% → 94.38%、皮肤纹理 92.98% → 89.57%
        /// （其中约 1.5 点的眉条差来自美白变弱这个口径效应，不是把眉毛抬平了——
        /// 固定美白曲线只动 k 时，k 0.40→0.52 才让眉条掉 1.5 点）。
        /// 当时判断封顶要留在 **0.90**（该结论已被 build 33 推翻，见下方「build 33 轻度化」；
        /// 留在原文是为了记住否决依据）：试过 0.95，滑杆推到 1.0 时皱纹能到 47.52%，但眉条只剩 90.77%、
        /// 纹理 87.60%，会退回「无神/塑料」；0.90 封顶下 i=1.0 是皱纹 53.00%、眉条 92.33%、
        /// 纹理 88.90%——与旧包满档（54.30% / 93.14% / 89.91%）持平，而颊部亮度低 4.8 点。
        /// 另两条被数据否掉的路线：① 加大 σ（×1.15/×1.35）单用只换 0.8~1 点皱纹，眉条却掉 1.3~2.6 点；
        /// ② 串联第二刀小 σ max-lift，纹理要付 4~5 点只换 1~3 点皱纹，还多一次全帧模糊，不做。
        ///
        /// 顺手记两条被否掉的替代路线（都实测过，别再走）：
        /// · CINoiseReduction：纹理掉到 82.7%，而肤色不均（颊部低频 L* σ）只从 6.81 降到 6.80——
        ///   付了糊的代价，没买到均匀。
        /// · CIMedianInterpolation：四个半径档回读完全一致（颊 −52.43、色偏 11.42），量具里
        ///   该参数没生效，且首帧 32.55 ms，实测口径不可信也不可用。
        ///
        /// **build 33 轻度化**（0.50 + 0.52i → 0.26 + 0.58i，上限 0.90 → 0.78）。
        /// 起因：用户拿 build 32 的两张真机截图说「效果很假，轻度美颜，只是美白淡纹」。
        /// 截图量具（`.tmp/color/shot_probe4.py`，shot4.log）里唯一可信的一栏是**帧内自比**——
        /// 两张是不同时刻的帧（`align_probe.py` 脸部窗口 FFT 互相关最优只有 0.60；
        /// 脸外背景纹理比 B/A=0.416 说明背景内容换了，不是被糊），所以绝对纹理值不能跨帧比。
        /// 帧内自比的「无特征占比%」= 皮肤里 |L* − blur(L*,2)| < 0.5 的像素比例：
        ///   额头 26.5% → **53.9%**（美颜后过半额头变成平板）、全脸 36.3% → 50.4%、
        ///   频段比(σ1.2/σ6) 额头 0.414 → 0.302（细纹相对粗轮廓被优先抹掉）。
        /// 「过半额头无特征」就是肉眼说的「假」。而 §二单变量扫描证明旋钮是 liftAlpha：
        /// 只动 liftAlpha 时颊/额 ΔL* 与过曝 px 恒定（+8.39 / 272 不变），皱纹残留却从
        /// la=0.20 的 96.15% 一路掉到 la=0.84 的 59.08%、纹理 101.21% → 88.97%。
        /// ⇒ 收 la 是直接解法；σ 是弱旋钮（§六：σ×0.75/1.00/1.30 三档皱纹只差 1.2 点，
        ///    §十三 V6/V7 实测 σ×0.9 / ×1.15 只让皱纹动 ±0.7 点），所以**不动 σ**，
        ///    少改一处少一分风险。
        ///
        /// 为什么斜率反而加陡（0.52→0.58）而封顶砍到 0.78：上一组候选 V2
        /// （0.26 + 0.42i，封顶 0.62）默认档够轻，但 i=0.8 与 i=1.0 的 la 都撞封顶
        /// → 滑杆推到头再没有更强的一档（皱纹 78.30% vs 77.19%，几乎无差别）。
        /// 加陡斜率把行程还回去。同口径实测（`.tmp/color/beauty_light.swift` §十三，
        /// light7.log；表头见 §十二，含与真机同口径的「无特征占比%」列）：
        ///   i=0.6（新默认档）颊 +4.98、高光带 +3.01、过曝 61 px、全肤纹理 **94.26%**、
        ///     皱纹残留 **76.38%**、法令纹 79.39%、眉条 97.23%、唇 +3.11、眼白 +1.70、
        ///     全肤无特征 69.66%（原图 66.70%，只加 3.0 点；build 32 同档加 6.0 点）
        ///   i=1.0（满档）皱纹 63.86%、眉条 93.54%、纹理 90.83%、过曝 120 px —— 仍有明显台阶
        ///   i=0.2（最低档）皱纹 90.83%、纹理 99.17% —— 轻到几乎只剩美白
        /// 对照 build 32 同档 i=0.6：颊 +8.39、过曝 272、纹理 88.97%、皱纹 59.08%、
        /// 眉条 94.78%、唇 +5.68、眼白 +2.71。⇒ 磨平力度砍掉近六成（皱纹削减 40.9 点 →
        /// 23.6 点），纹理多留 5.3 点，眉条/唇/眼白回到「几乎没被碰」，淡纹仍是可感知卖点。
        /// 试过更轻的 V5（0.20 + 0.50i，封顶 0.72）：默认档皱纹残留 83.97%，淡纹弱到
        /// 用户会问「美颜开了吗」；试过 V10（0.28 + 0.62i，封顶 0.84）：满档皱纹 58.21%、
        /// 纹理 89.07%，等于把 build 32 的塑料感搬到滑杆头——都不取。
        ///
        /// **build 34 重拾力度（0.26 + 0.58i、封顶 0.78 → 0.30 + 0.72i、封顶 0.82）**。
        /// 起因：深度保护落地后真机实测，用户反馈「多次尝试效果很差，没有达到轻度美颜」
        /// ——build 33 砍 α 的前提是「常数遮罩连深结构一起抬」，灰蒙蒙只能靠整体收力；
        /// 深阴影保护（见下）把抬平严格限制在浅带（deviation ≥ ceil 处 mask=0）之后，
        /// 这个前提消失了，浅带峰值可以安全回到 build 32 的量级。默认档 0.766：
        /// 软边浅带淡纹实测 45.9~52.3%、中度皱纹 28~43%，深锐结构（法令纹/眼窝）
        /// 保留 ≥91.8%，宽斑/形影 ≥99.2%（量具 .tmp/protect_verify.swift，
        /// 锐边+软边双电池）——「build 32 的浅带力度 + 深度保护的结构保留」。
        static func liftAlpha(intensity: Float) -> CGFloat {
            min(0.82, CGFloat(0.30 + pow(CGFloat(intensity), 0.85) * 0.72))
        }

        // MARK: 深阴影保护（治「水彩晕染」失真）

        /// 暗部深度保护阈值（线性空间，deviation = blurred − toned：比局部均值暗多少）。
        /// max-lift 只认「比局部均值暗」，而细纹与眼窝/鼻侧影/深法令纹**都是局部暗部**：
        /// 默认档会把后者一起往均值抬（build 32 α=0.837 时抬 84%，就是真机近景顺光截图里
        /// 额头颧骨亮斑、三维结构被抹平的「水彩晕染」）。整体调轻 α（build 33）只是把失真
        /// 按比例缩小，结构照样糊；正确解法是按暗部**深度**衰减混合：
        /// ≤floor 全额淡纹（细纹、毛孔暗点、轻度黑眼圈），≥ceil 全额保护（三维骨相），
        /// 之间线性。宽而浅的形影（渐变侧光）本来就 deviation≈0、max-lift 碰不到它，与此无关。
        /// 量具：.tmp/protect_verify.swift（细纹淡 ≥40%、深结构保留 ≥80%）。
        /// 阈值作用在 CI 工作空间 = linear sRGB（量具语义自检实测：CIColorMatrix /
        /// CIColorClamp / CIBlendWithMask 的乘加与混合都在 linear 里做，而
        /// CIColor(r,g,b) 常量按 sRGB 色转 linear——两套口径差一倍，别混）。
        /// 细纹（2~5px、gamma 深度 ~15/255）在线性空间 dev≈0.056：mask 需 ≥0.476
        /// 才有 ≥40% 淡纹。build 34 峰值 0.766 + 保护带 (0.02, 0.15)：
        /// 量具实测软边浅带淡 45.9~52.3%、深锐结构保留 ≥91.8%、宽斑/形影 ≥99.2%。
        static let shadingProtectFloor: CGFloat = 0.02
        static let shadingProtectCeil: CGFloat = 0.15

        /// 保护的纯函数形态（单测用）：0 = 放心抬平，1 = 必须保护。
        static func shadingProtectWeight(deviation: CGFloat) -> CGFloat {
            guard deviation > shadingProtectFloor else { return 0 }
            guard deviation < shadingProtectCeil else { return 1 }
            return (deviation - shadingProtectFloor) / (shadingProtectCeil - shadingProtectFloor)
        }

        /// 把「(1 − protectWeight) × liftAlpha」折成一次 CIColorMatrix 的 (slope, bias)：
        /// mask = clamp(slope·deviation + bias, 0, liftAlpha)。
        /// deviation < floor 段算出 >liftAlpha、> ceil 段算出 <0，由 CIColorClamp
        /// 的 [0, liftAlpha] 收口，与分段线性逐位等价——每帧只多一次矩阵 + 一次 clamp。
        static func depthLiftMaskSlopeAndBias(liftAlpha: CGFloat) -> (slope: CGFloat, bias: CGFloat) {
            let span = shadingProtectCeil - shadingProtectFloor
            return (-liftAlpha / span, liftAlpha * (1 + shadingProtectFloor / span))
        }

        // （原 smoothAlpha(intensity:) 已随 Step 7 轻度磨皮一起在 build 32 删除，曲线是
        //  CGFloat(0.04 + pow(i, 0.85) * 0.16)。历史坑保留在这里别重走：更早的实现是 0.50~0.85，
        //  那是塑料感（纹理只剩 38%~66%）的直接来源；即便收到 4%~20%，实测仍看不见（Δ≤2/255）。）

        /// 美白幅度：CIToneCurve 的平移量（build 36 起 0.020~0.110，单位=线性亮度比例）。
        ///
        /// **build 36 再抬一档**：0.020 + 0.060·i^0.85 → 0.020 + 0.090·i^0.85。
        /// 用户复盘 1.4.0「美颜效果鸡肋」：默认档 lift 实际只有 0.050（含亮度自适应增益 0.85），
        /// 皮肤带配对像素 Δluma 仅 +0.036…+0.055，滑杆动作感知弱。复刻 A/B
        /// （.tmp/replica_probe2.swift，真机**关**美颜截图逐 bin 配对）实测系数 0.090 后
        /// 中亮位 Δluma +0.042…+0.073（+25~35%）；加性平移的饱和代价同步变大，
        /// 由 Step 8.5 回补档位 1.06→1.07 抵消（见 skinSatRestore）。
        /// 高光段风险复核：build 35 曲线高光段斜率 = 1 − lift/0.16（锚点 0.84 → (1,1)），
        /// 默认档 0.511（build 35 是 0.632），仍高于 build 33 实测「腰斩纹理」的 0.495；
        /// 满档 i=1.0 斜率 0.313 只在用户主动拉满时出现，且亮脸会被 toneLiftScale
        /// 压到 ≤0.25 倍——高光与大力道不同时发生，闭环天然互斥。
        ///
        /// **build 33 收档的历史理由**（0.030 + 0.11·i^0.85 → 0.020 + 0.060·i^0.85）：
        /// 与淡皱不同，美白这条不是「抹平」的来源，而是「过曝 / 高光带被顶成白板」的来源：
        /// §三单变量扫描（`.tmp/color/beauty_light.swift`，light6/light7.log）里
        /// lift 0.03 → 0.10 时过曝 px 从 28 涨到 272、油光带纹理保留从 94.91% 掉到 82.16%
        /// ——CIToneCurve 高光段斜率 ≈ 1 − 5·lift（kx=0.86、endFrac=0.70），
        /// lift=0.101 时斜率只剩 0.495，等于把额头油光的局部对比腰斩，同时把像素顶到 250+。
        /// 这就是真机截图里「额头一块死白」的机理（配合上面的无特征占比 53.9%）。
        /// 同口径实测新曲线（§十三，i=0.6 默认档）：颊 L* **+8.39 → +4.98**、
        /// 额头 +8.81 → +5.08、高光带 +5.68 → **+3.01**、过曝 **272 px → 61 px**（−78%）、
        /// 唇 +5.68 → +3.11、眼白 +2.71 → +1.70（这两项是「面具脸」的主要来源，越低越好）；
        /// 暗/中/亮三带 ΔC* = +0.16 / −0.02 / −0.52、色相旋转 0.98°（没有三带齐负＝不发灰）。
        /// 满档 i=1.0 也只有颊 +6.57、过曝 120 px，滑杆仍有可见的美白台阶。
        /// 环境侧不受影响：背景差值 0.00、头发 ΔL* +0.00（Step 9 在 faceMask 外逐位回落原图）。
        ///
        /// 历史沿革（别改回去）：更早是 0.03 + 0.11i，「增强重点在脸部」那轮抬到 0.045 + 0.16i，
        /// 前提是门控已收到脸椭圆内（背景差值 0.01/255），否则多出来的亮度会直接糊到背景与头发上；
        /// build 31 因用户报「美白有点太亮」回落到 0.030 + 0.11i（颊 +12.02 → +8.37）；
        /// build 33 因用户报「效果很假」再收到 0.020 + 0.060i——亮度让位给真实感，
        /// 额头覆盖靠的是门控几何而不是抬升量，所以额头仍有 +5.08（旧矩形门控时代只有 +3.36）。
        /// 另两条被数据否掉的曲线形态（都实测过，别再走）：
        /// · 恒等高光段（ky=kx）：过曝能压到 19 px，但暗/中/亮三带 ΔC* 全负、
        ///   色相旋转最高 2.44°——观感就是「发灰 / 滤镜脸」；
        /// · 软阈值高光护栏（CISubtractBlendMode → CIColorMatrix 当遮罩）：量具里对
        ///   gain 3/6/12、cap 0.5/0.85 完全无响应（subtract 把 alpha 减成 0，补 bias w=1 仍无效），
        ///   该路线在 CoreImage 里不可控，不做。
        static func toneLift(intensity: Float) -> CGFloat {
            CGFloat(0.020 + pow(CGFloat(intensity), 0.85) * 0.090)
        }

        /// 美白的亮度自适应增益（0.25~1.00）：脸越亮，美白抬升收得越狠。
        ///
        /// 为什么必须有这一环（2026-12 真机截图复盘，亮室内顺光自拍）：
        /// 美白是**固定平移**，不看脸本来有多亮。AE 已把亮环境下的皮肤顶到 sRGB 200+ 时，
        /// 皮肤段仍被全额再抬 +8 L*，直接推进 235+ 的裁切区，观感就是用户截图里的
        /// 「死白面具」——比环境亮一个档次、没有明暗结构。暗处脸偏暗时同样的 +8 恰到好处，
        /// 所以这不是曲线形状的错，是**开环控制**的错：给美白加一条亮度反馈闭环。
        ///
        /// 采样口径见 `sampleFaceLuma`（主脸门控矩形内缩后 CIAreaAverage）。框内仍含
        /// 眼/眉/鼻等暗结构（约占 1/4 面积、亮度 ~0.35），所以阈值按「框均值」标定：
        ///   颊 0.45（暗处）   → 框均值 ≈0.42 → 增益 1.00，行为与旧版一致；
        ///   颊 0.62（正常室内）→ 框均值 ≈0.53 → 增益 ≈0.81，颊部 +8 → +6.6 L*，仍有可见台阶；
        ///   颊 0.85（亮室顺光）→ 框均值 ≈0.65 → 增益 ≈0.36，颊部只再抬 ≈+3 L*，不再贴裁切区。
        /// 下限 0.25 不是 0：滑杆仍要有可见的美白台阶（build 31 口径），且增益过小会让
        /// 亮暗场景切换时观感跳变。未采样到（启动/无人脸/采样失败）→ 1.00 = 完全旧行为。
        static func toneLiftScale(faceMeanLuma: CGFloat) -> CGFloat {
            guard faceMeanLuma > 0 else { return 1 }
            let lowThreshold: CGFloat = 0.48
            let highThreshold: CGFloat = 0.68
            let minGain: CGFloat = 0.25
            guard faceMeanLuma < highThreshold else { return minGain }
            guard faceMeanLuma > lowThreshold else { return 1 }
            let t = (faceMeanLuma - lowThreshold) / (highThreshold - lowThreshold)
            return 1 - t * (1 - minGain)
        }

        /// Step 8.5 皮肤门控饱和回补系数（CIColorControls 的 inputSaturation）。
        ///
        /// 斜率恒 1 的美白（见 toneCurvePoints）是加性平移，物理上必然带来 −lift/(R+lift) 的
        /// 相对饱和损失 —— 复刻 A/B（.tmp/replica_probe.swift，配对像素逐 bin，真机关美颜截图）
        /// 亮区 Δsat = −0.012…−0.021、最暗 bin −0.030。CIColorControls 以像素均值为轴等比拉大
        /// 通道差，hue 不动。1.06 实测把亮区 Δsat 抵消到 −0.010…−0.000（恒不过冲），
        /// 同时 R−B 回升 +0.003…+0.015，抵掉旧曲线「白了但发灰发冷」的失血感；
        /// 1.10 会过冲（中段 Δsat 转正 +0.004…+0.008、ΔR−B +0.022，开始偏粉妆感）。
        /// 只在 toneMask（皮肤区）内生效，五官与非脸区不碰。
        ///
        /// **build 36 上调 1.06 → 1.07**：美白系数同步抬到 0.090（见 toneLift）后，加性平移的
        /// 饱和代价等比变大，复刻 A/B（.tmp/replica_probe2.swift）实测默认档皮肤带
        /// Δsat −0.007…−0.027；1.07 收到 −0.005…−0.018，1.08 虽更接近零但 ΔR−B 转入
        /// +0.020 以上（偏粉妆感），取中间档。
        static let skinSatRestore: CGFloat = 1.07

        /// Step 8.6 偏移强度曲线：i^0.85 / 0.648（0.648 = pow(0.6, 0.85)）。
        /// 眼下/腮红偏移与美白 lift 走同一条 i^0.85 曲线，低强度档不喧宾夺主；
        /// 归一化使默认档 i=0.6 时系数 = 1.00 —— 量化探针（.tmp/replica_probe2.swift）
        /// 在 i=0.6 标定的偏移量在默认档原样生效。
        static func retouchBiasScale(intensity: Float) -> CGFloat {
            pow(CGFloat(intensity), 0.85) / 0.648
        }

        /// Step 8.6 眼下提亮：黑眼圈区的全通道加性偏移（线性 sRGB 域）。
        /// 真机关美颜截图配对像素（.tmp/replica_probe2.swift，i=0.6 默认档）：
        /// 眼下区基线 luma 0.500 → Δluma +0.025，全通道等量偏移 → 不引入色相变化。
        /// 区域几何与门控见 underEyeRegions / resolvedRetouchGates。
        static let underEyeBias: CGFloat = 0.035

        /// Step 8.6 气色腮红：颧骨区的暖色加性偏移（线性 sRGB 域，G 通道不动 → 只暖不偏色）。
        /// 实测（同上探针）：颊区 R−B 基线 0.222 → +0.034（含美白后 +0.019 的净增量），
        /// 并把磨皮美白造成的颊区 Δsat −0.025 拉回 −0.004（气色回到原生附近）。
        static let cheekBias = (r: CGFloat(0.020), g: CGFloat(0.0), b: CGFloat(-0.008))

        /// 美白曲线的五个控制点——**皮肤带（0.26…0.84）斜率恒 1 的均匀平移 + 两端锚死**。
        ///
        /// build 35 重写。历史形态（build 33）：(0,0)/(0.25,+0.70L)/(0.50,+L)/(0.86,+0.70L)/(1,1)，
        /// 暗部段与高光段只抬 0.70 倍来护黑 —— 当时宿主机三带量具（.tmp/color/beauty_hazy2.swift）
        /// 把 ΔC* 从 −0.69/−0.22/−0.41 拉到 +0.51/+0.12/−0.35，解决了「灰蒙蒙」。
        /// 但它的三段斜率各不相同（1.15 / 1.06 / 0.956），而 CIToneCurve 工作在 **gamma 编码值**上
        /// （.tmp/probe_add.swift 探针：控制点直接作用于编码值，不是线性值），斜率 ≠1 的段会把
        /// 三个通道的抬升量拉开 → 通道差（R−B，肤色暖度）被段斜率改写。18:04 真机 ON/OFF 对的
        /// 复刻 A/B（.tmp/replica_probe.swift，配对像素逐 bin）实测旧曲线亮区：
        /// 0.64–0.84 bin ΔR−B = −0.007…−0.016、Δsat = −0.020…−0.028 —— 白了但发灰发冷，
        /// 与用户「变白变灰失真」的反馈一致；且这发生在高光段（0.86 拐点）之前，护黑设计管不到。
        ///
        /// 新形态：皮肤带内三个控制点全部落在 y = x + lift 上（0.26 / 0.55 / 0.84），
        /// 带内斜率恒 1 → 三通道抬升量相同 → R−B 不被压缩（ramp 量具 .tmp/probe_curve.swift
        /// 实测带内 Δ = +0.053…+0.062，样条轻微过冲 ±0.009 可忽略）。复刻 A/B 亮区 Δsat 收窄到
        /// −0.012…−0.021 —— 这是加性平移的物理代价 −lift/(R+lift)，由 Step 8.5 的
        /// skinSatRestore 门控回补抵消，最终 Δsat ≈ 0、ΔR−B ≥ 0（美白不再吃掉气色）。
        /// 0.26 以下暗部段斜率 ≈1.2、0.84 以上高光段斜率 ≈0.67（lift=0.0535 时）：
        /// 黑场照旧护死，高光在 L*≈93 以上回拢避免死白（同 build 33 意图，但拐点前不再压通道差）。
        ///
        /// 注意：CIToneCurve 必须给满 5 个控制点，缺 inputPoint4 时输出全 0
        /// （.tmp/probe_curve.swift 探针实证）；中点 (0.55, 0.55+lift) 就是为占满第 3 槽
        /// 而存在的共线点。两端锚死 (0,0) / (1,1)：黑场与白场位置不由美颜决定。
        static func toneCurvePoints(lift: CGFloat) -> [String: CIVector] {
            let bandLow: CGFloat = 0.26, bandMid: CGFloat = 0.55, bandHigh: CGFloat = 0.84
            return [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: bandLow, y: min(0.999, bandLow + lift)),
                "inputPoint2": CIVector(x: bandMid, y: min(0.999, bandMid + lift)),
                "inputPoint3": CIVector(x: bandHigh, y: min(0.999, bandHigh + lift)),
                "inputPoint4": CIVector(x: 1.00, y: 1.00)
            ]
        }

        /// 按扩张比例放大人脸框（side 两侧各扩，top/bottom 单侧）。
        static func expanded(_ rect: CGRect, side: CGFloat, top: CGFloat, bottom: CGFloat) -> CGRect {
            CGRect(x: rect.minX - rect.width * side,
                   y: rect.minY - rect.height * bottom,
                   width: rect.width * (1 + 2 * side),
                   height: rect.height * (1 + top + bottom))
        }

        /// 圆 → 椭圆的仿射矩阵：单位径向渐变先按 (rx, ry) 缩放，再平移到中心。
        /// 直接构造矩阵可避免 CGAffineTransform 链式调用的复合顺序歧义。
        static func ellipseTransform(center: CGPoint, rx: CGFloat, ry: CGFloat) -> CGAffineTransform {
            CGAffineTransform(a: rx, b: 0, c: 0, d: ry, tx: center.x, ty: center.y)
        }

        /// 从多张检测到的脸里挑出要处理的：按面积降序，主脸恒在首位，
        /// 次脸面积不足主脸 minSecondaryRatio 时丢弃，总数不超过 maxFaces。
        static func selectFaceIndices(areas: [CGFloat],
                                      maxFaces: Int = BeautyGeometry.maxFaces,
                                      minSecondaryRatio: CGFloat = BeautyGeometry.minSecondaryAreaRatio) -> [Int] {
            let order = areas.enumerated()
                .filter { $0.element > 0 }
                .sorted { $0.element > $1.element }
                .map { $0.offset }
            guard let primary = order.first else { return [] }
            var picked = [primary]
            for idx in order.dropFirst() {
                if picked.count >= max(1, maxFaces) { break }
                if areas[idx] >= areas[primary] * minSecondaryRatio { picked.append(idx) }
            }
            return picked
        }

        /// 逐帧遮罩矩形平滑：数量与上一帧一致才逐个 alpha 追（防抖），
        /// 脸数变化时直接采用新值（避免位置错配把遮罩套到别的脸上）。
        static func smoothRects(previous: [CGRect], current: [CGRect], alpha: CGFloat) -> [CGRect] {
            guard !previous.isEmpty, previous.count == current.count else { return current }
            return zip(previous, current).map { smoothRect($0, $1, alpha) }
        }

        /// 皮肤椭圆的逐帧平滑。与 smoothRects 的唯一区别：本帧拿不到轮廓时**沿用上帧**，
        /// 否则门控会在「脸椭圆」与「矩形退路」两套几何之间反复跳，脸上能看到边缘突跳。
        static func smoothOvals(previous: [CGRect], current: [CGRect], alpha: CGFloat) -> [CGRect] {
            guard previous.count == current.count else { return current }
            return zip(previous, current).map { old, new in
                new == .zero ? old : smoothRect(old, new, alpha)
            }
        }

        static func smoothRect(_ old: CGRect, _ new: CGRect, _ alpha: CGFloat) -> CGRect {
            if old == .zero { return new }
            return CGRect(x: old.minX + (new.minX - old.minX) * alpha,
                          y: old.minY + (new.minY - old.minY) * alpha,
                          width: old.width + (new.width - old.width) * alpha,
                          height: old.height + (new.height - old.height) * alpha)
        }

        // MARK: 运动自适应推进（治「快速移动会有光圈」）

        /// 两帧之间的位移量，归一化到脸高（中心平移与尺寸变化取大）。
        /// 用「占脸高的比例」而不是绝对像素：720p 预览、4K 导出、竖屏小脸上同一个动作
        /// 换算出来的像素差能差 3 倍，绝对阈值必然一边过敏感一边过迟钝。
        static func motionAmount(_ old: CGRect, _ new: CGRect) -> CGFloat {
            guard old.width > 0, old.height > 0, new.width > 0, new.height > 0 else { return 1 }
            let shift = hypot(old.midX - new.midX, old.midY - new.midY)
            let resize = max(abs(old.width - new.width), abs(old.height - new.height))
            let h = max(1, max(old.height, new.height))
            return max(shift, resize) / h
        }

        /// 自适应平滑系数：静止 = `trackAlphaMin`（防抖不变），快移贴到 `trackAlphaMax`。
        /// 末尾再夹一次：CGFloat 加减在满程时会算出 0.9000000000000001 这类越界值，
        /// 虽然无害，但 α 一旦超过 1 就会让平滑变成「反向过冲」，必须钳住。
        static func adaptiveAlpha(from old: CGRect, to new: CGRect) -> CGFloat {
            let r = motionAmount(old, new)
            guard r > 0 else { return trackAlphaMin }
            let raw = trackAlphaMin + (trackAlphaMax - trackAlphaMin) * min(1, r / trackFullMotionRatio)
            return min(max(raw, trackAlphaMin), trackAlphaMax)
        }

        /// 向目标推一步。返回 (新矩形, 是否真的移动)；位移不足 `trackSnapEpsilon` 时保持原值，
        /// 这样静止画面上遮罩缓存能一直命中（不会每帧重建渐变遮罩）。
        static func advance(_ old: CGRect, toward target: CGRect) -> (CGRect, Bool) {
            guard target.width > 1, target.height > 1 else { return (old, false) }
            let next = smoothRect(old, target, adaptiveAlpha(from: old, to: target))
            let delta = max(abs(next.minX - old.minX), abs(next.minY - old.minY),
                            abs(next.width - old.width), abs(next.height - old.height))
            return delta < trackSnapEpsilon ? (old, false) : (next, true)
        }

        /// 检测帧专用的自适应版 `smoothRects`（脸数变化时直接采用新值，同原实现）。
        static func smoothRectsAdaptive(previous: [CGRect], current: [CGRect]) -> [CGRect] {
            guard !previous.isEmpty, previous.count == current.count else { return current }
            return zip(previous, current).map { smoothRect($0, $1, adaptiveAlpha(from: $0, to: $1)) }
        }

        /// 检测帧专用的自适应版 `smoothOvals`（本帧拿不到轮廓时沿用上帧，同原实现）。
        static func smoothOvalsAdaptive(previous: [CGRect], current: [CGRect]) -> [CGRect] {
            guard previous.count == current.count else { return current }
            return zip(previous, current).map { old, new in
                new == .zero ? old : smoothRect(old, new, adaptiveAlpha(from: old, to: new))
            }
        }

        /// 多张脸的检测结果逐对求位移、取最大值（主脸的移动不该被别人的静止稀释）。
        /// 脸数变化（新增/丢失）时无可比对象，返回 1 = 按「快移」处理，宁可多检一帧。
        static func maxMotionRatio(previous: [CGRect], current: [CGRect]) -> CGFloat {
            guard !previous.isEmpty, previous.count == current.count else { return 1 }
            return zip(previous, current).map { motionAmount($0, $1) }.max() ?? 1
        }

        /// 检测节流：静止时按 `detectionStride` 省算力，两次检测之间位移超过
        /// `fastMotionRatio` 就逐帧检测——EMA 只能贴「最近一次检测」，目标本身过时
        /// 3 帧就已经是 10 px 级滞后（见 `advanceTracking()` 的注释）。
        static func stride(forMotion ratio: CGFloat, base: Int = BeautyGeometry.detectionStride) -> Int {
            ratio >= fastMotionRatio ? 1 : base
        }

        // MARK: 发际偏移时域滤波（治「头顶亮光下光晕反复出现」）

        /// 相邻两次采纳的发际偏移（/span 归一化）差超过这个值视为毛刺。
        /// span ≈ 300px 时即 30px：发际相对眉顶的位置变化本来就慢，扫描的逐次抖动
        /// 远小于此；快速点头是渐进变化（每步都 < 阈值，能连续跟上）。
        static let hairlineJumpThreshold: CGFloat = 0.10
        /// 毛刺连续出现这么多次才采纳：真实的低头/抬头会持续给出新偏移，
        /// 单次扫描误触发（灯带边界）不会。
        static let hairlineAdoptAfterStreak = 3
        /// 小抖动的 EMA 系数：既滤掉逐次抖动，又不给真实变化引入可感滞后。
        static let hairlineSmoothAlpha: CGFloat = 0.5

        /// 发际偏移（(扫描发际 − 眉顶)/span）的时域滤波。
        /// - candidate 为 nil（扫描失败/未跑）：**沿用上次采纳值**——头顶亮光下扫描会在
        ///   「失败（回退固定 0.50·span）」与「灯带误触发」之间逐检测帧交替，椭圆顶
        ///   来回跳 = 用户报的光晕反复出现；失败帧沿用上次值即可钉稳椭圆顶。
        /// - 首次有候选：直接采纳。
        /// - 与上次差 ≤ hairlineJumpThreshold：按 hairlineSmoothAlpha 向候选收敛。
        /// - 突跳：计入异常连续计数，连续 hairlineAdoptAfterStreak 次才采纳（真实姿态变化），
        ///   否则拒收（保持上次值）。调用方负责状态的存续与按脸数重建。
        static func filteredHairlineOffset(candidate: CGFloat?, previous: CGFloat?,
                                           anomalyStreak: Int)
            -> (offset: CGFloat?, anomalyStreak: Int) {
            guard let candidate = candidate else { return (previous, anomalyStreak) }
            guard let prev = previous else { return (candidate, 0) }
            if abs(candidate - prev) <= hairlineJumpThreshold {
                return (prev + (candidate - prev) * hairlineSmoothAlpha, 0)
            }
            let streak = anomalyStreak + 1
            if streak >= hairlineAdoptAfterStreak {
                return (candidate, 0)
            }
            return (previous, streak)
        }

        /// 无关键点的小脸：按人脸框经验比例近似眼/口位置（Vision 只给主脸做全套关键点，
        /// 次脸若完全不排五官会把眼睛糊掉）。返回 CIImage 坐标系（bottom-left）。
        static func approximateFeatures(faceRect: CGRect) -> (leftEye: CGPoint, rightEye: CGPoint, mouth: CGPoint) {
            let leftEye = CGPoint(x: faceRect.minX + faceRect.width * 0.30,
                                  y: faceRect.minY + faceRect.height * 0.62)
            let rightEye = CGPoint(x: faceRect.minX + faceRect.width * 0.70,
                                   y: faceRect.minY + faceRect.height * 0.62)
            let mouth = CGPoint(x: faceRect.midX,
                                y: faceRect.minY + faceRect.height * 0.20)
            return (leftEye, rightEye, mouth)
        }

        /// 眼下/颊（Step 8.6）共用的眼点来源：有 Vision 关键点用真值，没有就按脸框
        /// 经验比例近似（同 createSkinOnlyMask 的五官洞策略）。脸框无效或眼点缺失
        /// 返回 nil，调用方跳过 Step 8.6。
        static func retouchEyePoints(for face: TrackedFace) -> (leftEye: CGPoint, rightEye: CGPoint)? {
            guard face.rect.width > 0, face.rect.height > 0 else { return nil }
            let points: (leftEye: CGPoint, rightEye: CGPoint)
            if face.hasLandmarks {
                points = (face.leftEye, face.rightEye)
            } else {
                let approx = approximateFeatures(faceRect: face.rect)
                points = (approx.leftEye, approx.rightEye)
            }
            guard points.leftEye != .zero, points.rightEye != .zero else { return nil }
            return points
        }

        /// Step 8.6 眼下提亮区：两眼正下方椭圆（黑眼圈位置）。锚定眼关键点而不是脸框比例，
        /// 低头/侧脸时跟着眼睛走。中心在眼点下方 1.5·eyeRy（eyeRy = rect.width·0.13，
        /// 同 createSkinOnlyMask 的眼洞半轴）：1.5 倍保证椭圆上缘不压进被挖掉的眼洞 ——
        /// gate ∩ toneMask 会兜底，但留出间隙能让柔边过渡落在皮肤上而不是洞边缘上。
        /// rx/ry = eyeRx·0.9 / eyeRy·0.45（真机截图标定：宽 26.7 高 9.7 @ rect.width 165）。
        /// 返回 CIImage 坐标（bottom-left）。
        static func underEyeRegions(for face: TrackedFace) -> [(center: CGPoint, rx: CGFloat, ry: CGFloat)] {
            guard let eyes = retouchEyePoints(for: face) else { return [] }
            let eyeRx = face.rect.width * 0.18
            let eyeRy = face.rect.width * 0.13
            return [eyes.leftEye, eyes.rightEye].map {
                (center: CGPoint(x: $0.x, y: $0.y - eyeRy * 1.5),
                 rx: eyeRx * 0.9, ry: eyeRy * 0.45)
            }
        }

        /// Step 8.6 腮红区：两颊颧骨椭圆。水平锚 = 眼间距一半再向外 0.34·eyeRx（眼外角外侧），
        /// 垂直锚 = 眼点下方 2.2·eyeRy（颧骨高度；真机截图标定 dy 47px @ eyeRy 21.45）。
        /// rx/ry = rect.width 的 0.12 / 0.085。返回 CIImage 坐标（bottom-left）。
        static func cheekRegions(for face: TrackedFace) -> [(center: CGPoint, rx: CGFloat, ry: CGFloat)] {
            guard let eyes = retouchEyePoints(for: face) else { return [] }
            let w = face.rect.width
            let eyeDist = abs(eyes.rightEye.x - eyes.leftEye.x)
            guard eyeDist > 0, w > 0 else { return [] }
            let eyeMidX = (eyes.leftEye.x + eyes.rightEye.x) / 2
            let eyeMidY = (eyes.leftEye.y + eyes.rightEye.y) / 2
            let dx = eyeDist / 2 + w * 0.18 * 0.34
            let dy = w * 0.13 * 2.2
            return [(center: CGPoint(x: eyeMidX - dx, y: eyeMidY - dy), rx: w * 0.12, ry: w * 0.085),
                    (center: CGPoint(x: eyeMidX + dx, y: eyeMidY - dy), rx: w * 0.12, ry: w * 0.085)]
        }
    }

    /// 一张被跟踪的脸：磨皮遮罩按脸逐个生成后求并集。
    struct TrackedFace: Equatable {
        var rect: CGRect = .zero
        /// 推导出的真实皮肤范围外接矩形（下巴→估算发际、左右脸颊）。
        /// 由 BeautyGeometry.skinOval 从 faceContour + 眉框推得。门控几何优先用它：
        /// 矩形脸框上沿在眉毛处，会把额纹整段切掉；
        /// 而它的外接椭圆四角压在背景与鬓角上，是「对环境虚化」的真正来源。
        /// 拿不到关键点时为 .zero，门控自动退化成收紧后的矩形脸框。
        var oval: CGRect = .zero
        var leftEye: CGPoint = .zero
        var rightEye: CGPoint = .zero
        var mouth: CGPoint = .zero
        /// 眉毛包围框（Vision leftEyebrow/rightEyebrow）。眉毛是脸内最大的暗结构，
        /// 必须从淡皱/磨皮遮罩里挖掉，否则「眉毛、眼线变灰」直接就是用户说的灰蒙蒙。
        var leftBrow: CGRect = .zero
        var rightBrow: CGRect = .zero
        /// true = 来自 Vision 真实关键点；false = 由人脸框几何近似
        var hasLandmarks: Bool = false
    }

    /// 遮罩缓存键：extent 与全部被跟踪脸一致时，遮罩可直接复用。
    private struct MaskCacheKey: Equatable {
        var extent: CGRect
        var faces: [TrackedFace]
    }

    private let settingsLock = NSLock()
    private var _settings = Settings()
    private var _isWarmedUp: Bool = false

    /// 人脸/遮罩状态锁：预览队列与 resetFaceTracking（主线程）会并发访问同一批可变状态。
    private let faceLock = NSLock()
    /// 被磨皮的全部人脸，第 0 个为主脸（面积最大）。
    private var trackedFaces: [TrackedFace] = []
    /// 最近一次检测到的「真值」目标（未经平滑）。`trackedFaces` 每帧向它靠拢，
    /// 检测节流期间保持不变 —— 这是「快速移动有光圈」的修复入口，见 `advanceTracking()`。
    private var detectedRects: [CGRect] = []
    private var detectedOvals: [CGRect] = []
    /// 发际偏移的时域滤波状态（与 pickedFaces 索引对齐）：上次采纳的 (发际−眉顶)/span
    /// 与异常连续计数。头顶亮光下发际扫描会在「失败（回退固定比例）」与「灯带边界
    /// 误触发」之间逐检测帧交替，椭圆顶来回跳 = 光晕反复出现；
    /// 滤波规则见 BeautyGeometry.filteredHairlineOffset。
    private var hairlineOffsets: [CGFloat?] = []
    private var hairlineAnomalyStreaks: [Int] = []
    /// 最近两次检测目标之间的位移（占脸高比例），决定下一帧要不要提前复检。
    private var lastMotionRatio: CGFloat = 0
    /// 遮罩缓存：检测节流期间（每 3 帧一次）人脸框不变，直接复用上帧遮罩。
    private var maskCache: (key: MaskCacheKey, faceMask: CIImage, skinMask: CIImage, toneMask: CIImage,
                            underEyeGate: CIImage?, cheekGate: CIImage?)?

    /// 主脸皮肤区最近一次采样到的平均亮度（sRGB 0..1；0 = 尚未采样 → 增益取 1 = 旧行为）。
    /// 只在人脸检测帧重算（AE 收敛以数百 ms 计，检测间隔 ≈100ms 足够），其余帧复用上次读数。
    private var lastSampledFaceLuma: CGFloat = 0

    /// 整包更新美颜设置（预览与导出共用同一份快照，避免「预览有、导出没有」）。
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

    // Smoothed face state (image-space coordinates)
    private var smoothedFaceRect: CGRect = .zero
    private var frameCount: Int = 0
    private var framesWithoutFace: Int = 0
    private var startupFrameCount: Int = 0

    // Vision landmark boxes (image-space, bottom-left origin)
    // build 32 删减：亮眼用的 leftEye/rightEye、美牙用的 mouth（近似口腔 = 唇框 midX−0.32w /
    // midY−0.22h，尺寸 0.64w × 0.44h）两组框已随功能一起移除——眼睛/嘴的点位仍留在
    // TrackedFace 里，那是美颜遮罩挖五官洞要用的，与精修无关。
    private struct LandmarkBoxes {
        var lips: CGRect = .zero         // outerLips — lip tint region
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

        // 2.5 美白 + 淡皱管线（与正式链路同源：CIToneCurve → 门控 CIBlendWithMask
        //     → 淡皱 max-lift；曲线控制点与正式代码同源，避免预热跑的是旧曲线。
        //     原「高光护栏」与 Step 7 轻度磨皮两个节点已在 build 32 删除，这里同步移除）
        let lightened = adjusted.applyingFilter("CIToneCurve", parameters:
            BeautyGeometry.toneCurvePoints(lift: 0.09)).cropped(to: size)
        // toneMask = faceMask ∩ skinMask
        let toneMaskWarmed = smoothed.applyingFilter("CIMinimumCompositing", parameters: [
            kCIInputBackgroundImageKey: blendMask
        ]).cropped(to: size)
        let toned = lightened.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: adjusted,
            kCIInputMaskImageKey: toneMaskWarmed
        ]).cropped(to: size)
        let wrinkleLift = blurred.applyingFilter("CIMaximumCompositing", parameters: [
            kCIInputBackgroundImageKey: toned
        ]).cropped(to: size)
        let liftMask = CIImage(color: CIColor(red: 0.8, green: 0.8, blue: 0.8, alpha: 1.0)).cropped(to: size)
        let derinkled = wrinkleLift.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: toned,
            kCIInputMaskImageKey: liftMask
        ]).cropped(to: size)
        // Step 8 五官排除（skinMask 这里用 blendMask 近似，只暖节点不校验形状）
        _ = derinkled.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: toned,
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
    }

    // MARK: - Process Frame

    /// 实时预览逐帧入口（CameraManager 的 sampleBuffer 回调线程调用）。
    ///
    /// 人脸/遮罩状态会被主线程的 resetFaceTracking() 并发清空，因此整段处理持 faceLock。
    /// 导出不走这里：EffectBaker / CompositeBaker 各自持有独立实例并调用 processImageForExport。
    func processImage(_ image: CIImage) -> CIImage {
        let settings = currentSettings()
        guard needsProcessing(settings) else { return image }

        faceLock.lock()
        defer { faceLock.unlock() }

        // 启动前若干帧原样返回：等曝光/白平衡稳定，也避开首次 Vision 检测掉帧。
        // 注意：这段不只是跳过检测，而是整段美颜（含调色/美白）都不生效。
        startupFrameCount += 1
        if startupFrameCount < 5 || !isWarmedUp {
            return image
        }

        var result = image
        if settings.beautyEnabled {
            // warmupFrames 之内连人脸检测都不启动，避免相机刚开时的检测抖动造成卡顿
            let skipFaceDetection = startupFrameCount < BeautyGeometry.warmupFrames
            result = applyVideoBeauty(to: result, intensity: settings.beautyIntensity,
                                      skipFaceDetection: skipFaceDetection)
        }
        // 未开磨皮但开了精修时，仍需独立驱动人脸检测
        detectIfNeeded(image, settings: settings)
        // 真机相机帧带色彩标签，CIToneCurve 直接作用会把亮部钳平成灰白过曝（与 applyVideoBeauty
        // 入口物化同因）；美颜链已产出新图即已物化，仅当 result 仍是原始相机帧时补物化。
        if result === image, settings.filterStyleID != FilterStyle.original.rawValue {
            result = materializeToSRGB(result) ?? result
        }
        result = applyFilterStyle(settings.filterStyleID, to: result)
        result = applyRetouch(result, settings: settings)
        return result
    }

    /// 离线烘片专用入口：跳过实时预览的启动帧/预热闸门，对单帧完整应用
    /// 美颜 → 滤镜 → 精修。由 EffectBaker 在导出线程调用。
    /// 调用前应保证该实例仅被导出流程独占使用。
    func processImageForExport(_ image: CIImage, settings: Settings) -> CIImage {
        if ciContext == nil { configure() }        // 确保导出上下文已就绪
        updateSettings(settings)
        var result = image
        if settings.beautyEnabled {
            result = applyVideoBeauty(to: result, intensity: settings.beautyIntensity)
        }
        detectIfNeededForExport(image, settings: settings)
        // 同 processImage：风格链前物化，避免相机帧色彩标签导致色调曲线亮部钳平
        if result === image, settings.filterStyleID != FilterStyle.original.rawValue {
            result = materializeToSRGB(result) ?? result
        }
        result = applyFilterStyle(settings.filterStyleID, to: result)
        result = applyRetouch(result, settings: settings)
        return result
    }

    /// 导出场景的人脸检测驱动：未开美颜但开精修（唇色）时，每帧独立检测。
    private func detectIfNeededForExport(_ image: CIImage, settings: Settings) {
        guard !settings.beautyEnabled else { return }
        let retouchOn = settings.lipTintEnabled
        guard retouchOn else { return }
        frameCount += 1
        // 首帧必检：否则导出的开头 1~2 帧会没有精修（frameCount 从 0 起算）
        if smoothedFaceRect == .zero || frameCount % 2 == 0 {
            detectFace(in: image)
        }
    }

    /// 导出链路入口的 SDR 物化：把带 HLG/相机色彩标签的源帧转成 sRGB CGImage-backed CIImage。
    /// 真机实测（2026-12-31 20:19 diag）：mainCI 标了 HLG，但 composited(over:) 合成后
    /// colorSpace 变 nil，CIContext.render(colorSpace: sRGB) 不再做 HLG→sRGB 转换 → 成片偏亮
    /// （outLuma 165.5 vs 正确 ~105）。与预览美颜链同路径先物化最稳。
    func materializeForExport(_ image: CIImage) -> CIImage {
        if let cs = image.colorSpace, let name = cs.name, name == CGColorSpace.sRGB as CFString {
            return image
        }
        guard let cg = createCGImage(from: image) else { return image }
        return CIImage(cgImage: cg)
    }

    /// 用导出上下文把处理后的 CIImage 渲染进目标像素缓冲（EffectBaker 复用同一 CIContext）。
    func renderForExport(_ image: CIImage, to pixelBuffer: CVPixelBuffer) {
        guard let ciContext = ciContext, let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        // 不传 colorSpace 时，真机 iOS 26/27 + A17 Pro 的 CIContext 按输入帧色域原样写出：
        // 「原片 + 美颜关」时主画面与人像两路都是 HLG（BT.2020 / arib-std-b67）相机帧，
        // 写进无色彩标签的 BGRA 再被 AVAssetWriter 编成无标签 H.264，播放器按 BT.709 解释 →
        // 成片整体发白过曝（2026-12-31 18:08 实测：成片 meanLuma 205 vs 正确 SDR ~148）。
        // 旧构建小窗走了 sRGB 美颜物化，整帧输出才恰好是 SDR，掩盖了这条路径。
        // 固定 sRGB 输出让 CI 做 HLG→SDR 色彩管理；bounds 取图像 extent 保证 1:1 映射。
        ciContext.render(image, to: pixelBuffer, bounds: image.extent, colorSpace: srgb)
    }

    /// Whether any processing is active for the given settings snapshot.
    private func needsProcessing(_ settings: Settings) -> Bool {
        Self.needsProcessing(settings)
    }

    /// 静态版本，供导出/烘片流程判断是否需要逐帧处理。
    static func needsProcessing(_ settings: Settings) -> Bool {
        if settings.beautyEnabled { return true }
        if settings.filterStyleID != FilterStyle.original.rawValue { return true }
        if settings.lipTintEnabled { return true }
        return false
    }

    /// 仅开精修、未开美颜时独立驱动人脸检测（节流每 detectionStride 帧）。
    /// 美颜开启时由 applyVideoBeauty 负责检测，这里不重复计数。
    private func detectIfNeeded(_ image: CIImage, settings: Settings) {
        guard !settings.beautyEnabled else { return }
        let retouchOn = settings.lipTintEnabled
        guard retouchOn else { return }
        guard startupFrameCount >= BeautyGeometry.warmupFrames else { return }
        frameCount += 1
        if trackedFaces.isEmpty || frameCount % BeautyGeometry.stride(forMotion: lastMotionRatio) == 0 {
            detectFace(in: image)
        } else {
            advanceTracking()
        }
    }

    // MARK: - Video Beauty Pipeline (face-only, iOS 12+ compatible)

    /// 脸部美白 / 淡皱 / 轻磨皮 / 调色：只作用于检测到的人脸椭圆区，背景保持原图。
    ///
    /// 定位（产品口径）：以「美白 + 淡化皱纹（轻度）」为主，不做整脸糊皮。
    /// 宿主机量化（.tmp/beauty_tune3.swift，合成皮肤 = 毛孔高频 + 皱纹暗线 + 色斑低频）：
    ///   · 旧管线 intensity=0.4：亮度 +2.8 点、皱纹对比度只剩 77%、毛孔纹理只剩 66%
    ///     ——「美白几乎看不出、纹理先被糊掉」；intensity=1.0 更糟，纹理只剩 38%（塑料脸）。
    ///   · 新管线 intensity=0.4：亮度 +11.1 点、皱纹只剩 64%、纹理保留 81%。
    ///   · 同等淡皱力度（皱纹→65%）下的对照实验：纯高斯磨皮只剩 60% 纹理，
    ///     本方案的 max-lift 保留 82% —— 这就是改用「抬暗线」而不是「糊全脸」的理由。
    ///
    /// 关键约定（勿回退）：
    /// ① 模糊一律在「规范空间」完成——先把画面缩到 canonicalHeight 高，用与输出分辨率无关的
    ///    sigma 模糊后再放回原尺寸。旧实现直接在原始分辨率上用固定像素 sigma，宿主机实测同一
    ///    强度下 1080p 只剩预览约 59% 的力度、4K 只剩约 18%，用户侧表现就是「预览里好看、成片没美颜」。
    /// ② 淡皱走 max(模糊, 处理图)：只有「低于局部均值」的暗线（皱纹阴影、痘印）被抬平，
    ///    亮部微纹理（毛孔、反光）原样保留；纯模糊会把两者一起抹掉。
    /// ③ 美白走 CIToneCurve 的**皮肤带斜率恒 1 曲线**：两端锚在 (0,0)/(1,1)，
    ///    皮肤带（0.26→0.84）三个控制点全部落在 y = x + lift 上（带内斜率恒 1 → R−B 不被压缩）。
    ///    控制点唯一出口是 BeautyGeometry.toneCurvePoints。
    ///    已实测的失败形态都别再回来：
    ///      非对称曲线（中间带斜率 ≠1 且首段抬太狠）→ 肤色 ΔC* −3.2、色相旋 4.5°，「灰白面具脸」；
    ///      build 33 护黑曲线（0.25/+0.70L、0.50/+L、0.86/+0.70L）→ 段斜率 1.15/1.06/0.956
    ///        各不相同，在 gamma 域逐通道映射时亮区 ΔR−B −0.007…−0.016、Δsat −0.020…−0.028
    ///        （.tmp/replica_probe.swift 复刻 A/B），白了但发灰发冷 —— build 35 的斜率恒 1 就是冲它来的；
    ///      纯均匀平移无带外护黑（0→0.26 段斜率 1+L/0.26 抬黑）→ 黑场被抬、通透感尽失，
    ///        新形态靠 0.26 以下陡段 + 高光 0.84 回拢保住同样的护黑性质。
    /// ③′ 加性平移的物理代价 Δsat = −lift/(R+lift) 由 Step 8.5 皮肤门控回补（skinSatRestore）
    ///    抵消，最终 Δsat ≈ 0、ΔR−B ≥ 0；复刻 A/B/C 三跑实证，勿删。
    /// ④ 色彩步骤只作用于皮肤区（toneMask = 脸部 ∩ 皮肤），唇/眼/鼻/眉保留原始色彩，
    ///    避免嘴唇被一起提亮成死人色。**不要再加回全局降饱和**：宿主机实测它只会让肤色和唇色一起发灰。
    /// ⑤ 遮罩必须把眉毛也挖洞（Vision leftEyebrow/rightEyebrow）：max-lift 分不清暗皱纹与暗眉毛，
    ///    眉毛被抬平 = 脸发灰。宿主机实测加了眉洞后眉毛对比保留从 85.5% 回到 91.0%。
    private func applyVideoBeauty(to rawInput: CIImage, intensity: Float, skipFaceDetection: Bool = false) -> CIImage {
        guard intensity > 0.01 else { return rawInput }

        // 真机（iPhone 15 Pro Max / iOS 26）实测：CIToneCurve 吃带相机色彩标签的 CIImage 时
        // 亮部被钳平成 146/255 灰场（全脸映射 = 每通道 min(预期曲线, 0.573)，R−G 塌陷 = 用户看到的
        // 灰色穹顶）；同一滤镜同参数吃合成渐变完全正常，宿主探针复刻不复现。
        // 修复：入口先把相机帧物化成 sRGB CGImage 再重建 CIImage，让设备链路输入与
        // 宿主标定、单测的路径完全一致；物化失败退回原始 CIImage。
        let image = materializeToSRGB(rawInput) ?? rawInput

        let extent = image.extent

        // ========== Step 1: 人脸检测（节流；一张脸都没有时立刻补检，避免开头几帧没美颜） ==========
        var didDetect = false
        if !skipFaceDetection {
            frameCount += 1
            // 静止时 3 帧一检（省算力），脸一动就逐帧检；不检测的帧也要把门控往前推，
            // 否则提亮区停在旧位置 = 用户报的「光圈」。见 advanceTracking() 的实测数据。
            if trackedFaces.isEmpty || frameCount % BeautyGeometry.stride(forMotion: lastMotionRatio) == 0 {
                detectFace(in: image)
                didDetect = true
            } else {
                advanceTracking()
            }
        }

        // 无人脸或启动期跳过检测时：不做任何美颜处理，返回原图
        guard !skipFaceDetection, !trackedFaces.isEmpty, smoothedFaceRect != .zero else {
            return image
        }

        // ========== Step 1.5: 主脸皮肤亮度采样（美白闭环反馈，见 toneLiftScale） ==========
        // 只在检测帧重算：AE 收敛以数百 ms 计，检测间隔 ≈100ms 足够；采样失败沿用上次读数。
        if didDetect, let gate = trackedFaces.first.flatMap({ BeautyGeometry.gateSpec(for: $0) }) {
            if let luma = sampleFaceLuma(of: image, in: gate.rect) {
                lastSampledFaceLuma = luma
            }
        }

        // ========== Step 2: 遮罩先算好（美白也要按皮肤区门控，见 Step 2.5） ==========
        let masks = resolvedMasks(extent: extent)

        // ========== Step 3: 美白 = CIToneCurve 护黑曲线（控制点见 BeautyGeometry.toneCurvePoints） ==========
        // 曾经这里有一层「高光护栏」= CIMaximumCompositing(lightened, original)，
        // 理由是「曲线把高光压回去时取原值」。build 32 删掉：toneCurvePoints 的控制点 y 恒 ≥ x
        // （lift > 0 且曲线单调上提），max() 在数学上恒等于 lightened 本身。
        // 量具 .tmp/color/beauty_cut.swift §廿九之F 在 i=0.2/0.6/1.0 三档实测：去掉它 = 0 像素改动、Δ0。
        // 以后若改成会压高光的曲线（例如高光回收），要重新加护栏请同时补一条会失败的单测。
        // 抬升量乘亮度自适应增益：AE 已把亮脸顶到裁切边缘时收力，否则固定平移会把
        // 亮环境下的脸推进死白（真机截图复盘，见 toneLiftScale 注释）。
        let lift = BeautyGeometry.toneLift(intensity: intensity)
            * BeautyGeometry.toneLiftScale(faceMeanLuma: lastSampledFaceLuma)
        let lightened = image.applyingFilter("CIToneCurve", parameters: BeautyGeometry.toneCurvePoints(lift: lift))
            .cropped(to: extent)

        // ========== Step 4: 提亮只作用于皮肤区（toneMask = 脸部 ∩ 皮肤，已挖掉眼/鼻/口） ==========
        // 不门控时宿主机实测唇 L* 被抬 +13.7、眼白 +7.3，真机截图里唇/颊 a* 比只剩 1.12
        // （正常 ≥1.5），用户侧表现就是「嘴唇发白、整张脸像面具」。
        let toned = lightened.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,          // 五官 = 完全原始色彩
            kCIInputMaskImageKey: masks.toneMask
        ]).cropped(to: extent)

        // ========== Step 5: 规范空间模糊（sigma 与输出分辨率无关；只重采样脸这一块） ==========
        let sigma = BeautyGeometry.wrinkleSigma(intensity: intensity,
                                               faceHeight: smoothedFaceRect.height,
                                               frameHeight: extent.height)
        let blurred = blurredInCanonicalSpace(toned, sigma: sigma, extent: extent,
                                              boxes: BeautyGeometry.blurBoxes(for: trackedFaces))

        // ========== Step 6: 淡皱 = 只抬「浅暗纹」，深阴影（三维结构）按深度全额保护 ==========
        // max(模糊, 处理图) 分不清「细纹」与「眼窝 / 鼻侧影 / 深法令纹」——都是局部暗部，
        // 常数 liftMask 会把它们一起往均值抬（真机近景顺光 = 「水彩晕染」失真）。
        // 现在按暗部深度（deviation = blurred − toned，线性空间）衰减混合系数，
        // 见 BeautyGeometry shadingProtectFloor/Ceil 与 depthLiftMaskSlopeAndBias
        // （量具 .tmp/protect_verify.swift）。
        let lifted = blurred.applyingFilter("CIMaximumCompositing", parameters: [
            kCIInputBackgroundImageKey: toned
        ]).cropped(to: extent)
        let liftAlpha = BeautyGeometry.liftAlpha(intensity: intensity)
        // depth = blurred − toned（CISubtractBlendMode = background − input；
        // 亮于均值的像素 depth≤0 → 矩阵算出 ≥liftAlpha，由 clamp 收回 liftAlpha）
        let depth = toned.applyingFilter("CISubtractBlendMode", parameters: [
            kCIInputBackgroundImageKey: blurred
        ]).cropped(to: extent)
        let (slope, bias) = BeautyGeometry.depthLiftMaskSlopeAndBias(liftAlpha: liftAlpha)
        let liftMask = depth.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: slope, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: slope, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: slope, w: 0),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 1)
        ]).applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: liftAlpha, y: liftAlpha, z: liftAlpha, w: 1)
        ]).cropped(to: extent)
        let derinkled = lifted.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: toned,
            kCIInputMaskImageKey: liftMask
        ]).cropped(to: extent)

        // ========== Step 7（已删）：轻度磨皮 ==========
        // build 32 删掉这一步：量具 .tmp/color/beauty_cut.swift §廿九之F 实测「去掉它」在
        // i=0.2 / 0.6 / 1.0 三档的脸内像素差分别是 7632/Δ1、17955/Δ1、34467/Δ2 —— 最大差 2/255，肉眼不可见；
        // 去掉后纹理保留反而 +0.00 / +0.49 / +1.68 pt，眉毛对比 +0.05 / +0.23 / +0.13 pt，
        // 淡皱只弱 0.26 / 0.51 / 0.90 pt（在美白带来的 ±1.5 pt 测量噪声以内）。
        // 结论：真正在淡化皱纹的是 Step 6 的 max-lift，Step 7 只是把同一张模糊图再按小比例叠一遍，
        // 属于「配了但测不出效果」的项，删掉可省一次全屏 blend。
        // 若真机觉得皮肤不够滑，恢复成本 = 加回一个 CIBlendWithMask 节点（原曲线见 BeautyGeometry 内注释）。

        // ========== Step 8: 五官区域排除（多脸并集，同帧缓存复用） ==========
        let beautyResult = derinkled.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: toned,   // 五官=未提亮、未柔化的原色
            kCIInputMaskImageKey: masks.skinMask  // 白色=淡皱区，黑色=保留原色五官
        ]).cropped(to: extent)

        // ========== Step 8.5: 皮肤门控饱和回补 ==========
        // 皮肤带斜率恒 1 的美白是加性平移，物理上必然掉 −lift/(R+lift) 的相对饱和
        // （复刻 A/B 实测亮区 −0.012…−0.021）——这正是「白了但发灰」的残余来源。
        // CIColorControls 以像素均值为轴等比拉大通道差（hue 不动），1.06 恰好抵消且恒不过冲
        // （1.10 会 Δsat 转正 +0.004…0.008、ΔR−B +0.022，开始偏粉）。只在 toneMask 内生效，
        // 五官与非脸区不碰。见 BeautyGeometry.skinSatRestore 注释与 .tmp/replica_probe.swift。
        let satRestored = beautyResult
            .applyingFilter("CIColorControls", parameters: [
                "inputSaturation": BeautyGeometry.skinSatRestore
            ])
            .applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: beautyResult,  // 掩膜外 = 回补前的值
                kCIInputMaskImageKey: masks.toneMask       // 只补皮肤区
            ]).cropped(to: extent)

        // ========== Step 8.6: 眼下提亮 + 气色腮红（build 36 新增） ==========
        // 眼下：黑眼圈区全通道加性提亮（线性域 bias，无色相偏移）；颊：颧骨区 R+/B− 暖偏
        // （G 不动 → 只暖不偏色）。两步都门控在 ∩toneMask 的局部椭圆里（见 resolvedRetouchGates），
        // 且 toneMask ⊆ faceMask，Step 9 不会裁掉它们；偏移量随强度走 retouchBiasScale
        // （与美白同一条 i^0.85 曲线，默认档归一 = 探针标定值原样生效）。
        // 量具 .tmp/replica_probe2.swift（真机关美颜截图配对像素，i=0.6）：眼下区 Δluma +0.025、
        // 颊区 ΔR−B +0.034 且把磨皮美白的颊区 Δsat −0.025 拉回 −0.004。
        // 注意 inputBiasVector 的 w 必须 = 0：w=1 会把 alpha 加成 2.0，下游按预乘语义解算直接毁图
        // （与当年 CIAdditionCompositing alpha→2.0 同类坑，探针 P2/P3 首轮实测 +0.55 假 Δluma）。
        let biasScale = BeautyGeometry.retouchBiasScale(intensity: intensity)
        var enhanced = satRestored
        if let underEyeGate = masks.underEyeGate {
            let v = BeautyGeometry.underEyeBias * biasScale
            enhanced = enhanced
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                    "inputBiasVector": CIVector(x: v, y: v, z: v, w: 0)
                ])
                .applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: enhanced,   // 椭圆外 = 眼下步骤前的值
                    kCIInputMaskImageKey: underEyeGate
                ]).cropped(to: extent)
        }
        if let cheekGate = masks.cheekGate {
            let c = BeautyGeometry.cheekBias
            enhanced = enhanced
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                    "inputBiasVector": CIVector(x: c.r * biasScale, y: c.g * biasScale, z: c.b * biasScale, w: 0)
                ])
                .applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: enhanced,   // 椭圆外 = 眼下步骤后的值
                    kCIInputMaskImageKey: cheekGate
                ]).cropped(to: extent)
        }

        // ========== Step 9: 非脸部保留原图 ==========
        let result = enhanced.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,     // 背景=完全未处理的原图
            kCIInputMaskImageKey: masks.faceMask   // 白色=脸部（美颜），黑色=非脸部（原图）
        ]).cropped(to: extent)

        dumpBeautyDebugStages(input: image, rawInput: rawInput, lightened: lightened, toned: toned,
                              derinkled: derinkled, satRestored: satRestored, final: result, masks: masks,
                              intensity: intensity, lift: lift, sigma: sigma)
        return result
    }

    /// 相机帧物化：渲染成 sRGB BGRA CGImage 后重建 CIImage，剥掉相机 buffer 的色彩标签。
    private func materializeToSRGB(_ image: CIImage) -> CIImage? {
        guard let cg = createCGImage(from: image) else { return nil }
        return CIImage(cgImage: cg)
    }

    /// 调试转储（光晕排查）：启动参数带 `-beautyDebugDump 1` 时每 90 帧把美颜链各阶段
    /// 渲染成 PNG 写进 Documents/beauty_debug/set_NNNN/，只保留最近 4 组。
    /// 宿主探针在关美颜静帧上六种变体均无法复现 R−G 塌陷，必须拿真机同一帧做逐阶段二分。
    private var debugDumpCounter = 0
    private func dumpBeautyDebugStages(input: CIImage, rawInput: CIImage, lightened: CIImage, toned: CIImage,
                                       derinkled: CIImage, satRestored: CIImage, final: CIImage,
                                       masks: (faceMask: CIImage, skinMask: CIImage, toneMask: CIImage,
                                               underEyeGate: CIImage?, cheekGate: CIImage?),
                                       intensity: Float, lift: CGFloat, sigma: CGFloat) {
        guard UserDefaults.standard.bool(forKey: "beautyDebugDump") else { return }
        debugDumpCounter += 1
        guard debugDumpCounter % 90 == 0, ciContext != nil else { return }
        // 合成诊断：横 0→1 灰度渐变直接过同一条美白曲线，
        // 渲出来就是这条曲线在真机上的实际 I/O 映射（缓变=曲线被拉平）
        let extent = input.extent
        let gradient = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: extent.minX, y: extent.minY),
            "inputPoint1": CIVector(x: extent.maxX, y: extent.minY),
            "inputColor0": CIColor(red: 0, green: 0, blue: 0),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1)
        ])?.outputImage?.cropped(to: extent) ?? input
        let synCurved = gradient.applyingFilter("CIToneCurve",
                                                parameters: BeautyGeometry.toneCurvePoints(lift: lift))
            .cropped(to: extent)
        // 根因对照：原始相机帧（未物化）直接过同一条曲线。修复生效后应仍呈灰色钳平，
        // 而 08_lightened（物化后的链路）恢复色彩——两者并排即根因证据。
        let rawCurved = rawInput.applyingFilter("CIToneCurve",
                                                parameters: BeautyGeometry.toneCurvePoints(lift: lift))
            .cropped(to: rawInput.extent)
        let stages: [(String, CIImage)] = [
            ("00_input", input), ("01_tonemask", masks.toneMask), ("02_toned", toned),
            ("03_derinkled", derinkled), ("04_satrestored", satRestored), ("05_final", final),
            ("06_facemask", masks.faceMask), ("07_skinmask", masks.skinMask),
            ("08_lightened", lightened), ("09_syn_gradient", gradient), ("10_syn_curved", synCurved),
            ("11_raw_input", rawInput), ("13_raw_curved", rawCurved)
        ]
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let setURL = docs.appendingPathComponent("beauty_debug/set_\(debugDumpCounter / 90)", isDirectory: true)
        try? FileManager.default.createDirectory(at: setURL, withIntermediateDirectories: true)
        for (name, ciImage) in stages {
            guard let cg = createCGImage(from: ciImage) else { continue }
            let url = setURL.appendingPathComponent("\(name).png")
            if let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cg, nil)
                CGImageDestinationFinalize(dest)
            }
        }
        let rawProps = rawInput.properties
            .map { "\(String(describing: $0.key))=\($0.value)" }
            .sorted()
            .joined(separator: " | ")
        let meta = "intensity=\(intensity) lift=\(lift) sigma=\(sigma) " +
            "faceLuma=\(lastSampledFaceLuma) faceRect=\(smoothedFaceRect) faces=\(trackedFaces.count)\n" +
            "rawInputProps=\(rawProps)"
        try? meta.write(to: setURL.appendingPathComponent("meta.txt"), atomically: true, encoding: .utf8)
        let keep = 4
        if let sets = try? FileManager.default.contentsOfDirectory(
            at: docs.appendingPathComponent("beauty_debug", isDirectory: true),
            includingPropertiesForKeys: nil).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            for old in sets.dropLast(keep) {
                try? FileManager.default.removeItem(at: old)
            }
        }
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
            lastMotionRatio = BeautyGeometry.maxMotionRatio(previous: detectedRects, current: [face.bounds])
            detectedRects = [face.bounds]
            detectedOvals = []                       // 退路没有皮肤椭圆，推进时沿用上一帧椭圆
            let smoothed = BeautyGeometry.smoothRectsAdaptive(
                previous: trackedFaces.map { $0.rect },
                current: [face.bounds])
            var f = TrackedFace(rect: smoothed[0])
            if face.hasLeftEyePosition { f.leftEye = face.leftEyePosition }
            if face.hasRightEyePosition { f.rightEye = face.rightEyePosition }
            if face.hasMouthPosition { f.mouth = face.mouthPosition }
            f.hasLandmarks = face.hasLeftEyePosition || face.hasRightEyePosition || face.hasMouthPosition
            trackedFaces = [f]
            smoothedFaceRect = f.rect
            maskCache = nil
        } else {
            framesWithoutFace += 1
            if framesWithoutFace > BeautyGeometry.staleFaceThreshold {
                clearFaceState()
            }
        }
    }

    /// 人脸丢失后的统一清理：磨皮遮罩、多脸列表、精修关键点与遮罩缓存一起归零。
    private func clearFaceState() {
        smoothedFaceRect = .zero
        trackedFaces = []
        detectedRects = []
        detectedOvals = []
        hairlineOffsets = []
        hairlineAnomalyStreaks = []
        lastMotionRatio = 0
        maskCache = nil
        landmarks = LandmarkBoxes()
        landmarkExtent = .zero
        lastSampledFaceLuma = 0
    }

    /// 非检测帧也要把门控往「最近一次检测」推进一格。
    ///
    /// 旧实现只在检测帧更新遮罩：α=0.30 × 每 3 帧一检 → 稳态滞后约 **7 帧行程**
    /// （30 fps 下 ≈230 ms）。人一转脸，提亮椭圆还压在脸刚离开的头发/背景上，
    /// 软边亮弧就是用户说的「光圈」。宿主机量算（.tmp/color/beauty_lag.swift）：
    ///   · 120 px/s 匀速转头：滞后 32 px → 按 §廿二 换算有 11659 个背景像素被改；
    ///   · 改成「每帧推进」（P1）：13 px；再叠上自适应 α 与快移逐帧检测（P2）：**11 px**，
    ///     背景被改像素降到 1611（−86%）；
    ///   · 450 px/s 镜头快移：120 px → **19 px**（51829 → 5298 px，−90%），峰值误差 135 px → 24 px。
    /// 注意这里只向**已检测到的目标**收敛，不做速度外推——外推一旦过头会把提亮区推到
    /// 脸前方的背景上，反而造出一圈新的亮边。
    private func advanceTracking() {
        guard trackedFaces.count == detectedRects.count, !trackedFaces.isEmpty else { return }
        var moved = false
        for i in trackedFaces.indices {
            let before = trackedFaces[i].rect
            let (nextRect, rectMoved) = BeautyGeometry.advance(before, toward: detectedRects[i])
            if rectMoved { trackedFaces[i].rect = nextRect; moved = true }

            let ovalTarget = i < detectedOvals.count ? detectedOvals[i] : .zero
            if ovalTarget.width > 1, ovalTarget.height > 1 {
                let (nextOval, ovalMoved) = BeautyGeometry.advance(trackedFaces[i].oval, toward: ovalTarget)
                if ovalMoved { trackedFaces[i].oval = nextOval; moved = true }
            } else if trackedFaces[i].oval.width > 1 {
                // 没有新的皮肤椭圆 → 让旧椭圆跟着脸盒走，不能原地不动
                let dx = nextRect.midX - before.midX
                let dy = nextRect.midY - before.midY
                if abs(dx) > 0.01 || abs(dy) > 0.01 {
                    trackedFaces[i].oval = trackedFaces[i].oval.offsetBy(dx: dx, dy: dy)
                    moved = true
                }
            }
        }
        if moved {
            smoothedFaceRect = trackedFaces.first?.rect ?? .zero
            maskCache = nil
        }
    }

    // MARK: - Face Luma（亮度自适应美白）

    /// 主脸皮肤区平均亮度（sRGB 0..1）。CIAreaAverage 只在门控矩形这一小块上求均值；
    /// 矩形先往中心内缩 15%/18%，发际/鬓角/耳侧基本被排除（框内剩下的是颊/额/五官），
    /// 眼眉鼻等暗结构造成的系统性偏低已折进 toneLiftScale 的阈值标定里。
    /// 返回 nil = 采样失败（上下文未就绪/矩形无效/全黑），调用方沿用上次读数。
    private func sampleFaceLuma(of image: CIImage, in gateRect: CGRect) -> CGFloat? {
        guard let ciContext = ciContext else { return nil }
        let clipped = gateRect.intersection(image.extent)
        guard clipped.width > 1, clipped.height > 1 else { return nil }
        let rect = clipped.insetBy(dx: clipped.width * 0.15, dy: clipped.height * 0.18)
        guard rect.width > 8, rect.height > 8 else { return nil }
        guard let average = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: image.cropped(to: rect),
            kCIInputExtentKey: CIVector(x: rect.minX, y: rect.minY, z: rect.width, w: rect.height)
        ]), let output = average.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        ciContext.render(output, toBitmap: &pixel, rowBytes: 4,
                         bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                         format: .RGBA8,
                         colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let luma = (0.299 * Double(pixel[0]) + 0.587 * Double(pixel[1]) + 0.114 * Double(pixel[2])) / 255
        return luma > 0 ? CGFloat(luma) : nil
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

        let observations = visionSequenceRequest.results ?? []
        guard !observations.isEmpty else {
            // 无人脸：累计计数，超过阈值清理（旧实现硬编码 10 帧，约 1 秒才掉遮罩）
            framesWithoutFace += 1
            if framesWithoutFace > BeautyGeometry.staleFaceThreshold {
                clearFaceState()
            }
            return true  // Vision 可用，已处理本帧（不再回退 CIDetector）
        }

        // 多脸：按包围框面积取主脸 + 最多 3 张次脸（旧实现只读 results?.first，
        // 画面里第二个人完全没有美颜）
        let pickedFaces = BeautyGeometry.selectFaceIndices(
            areas: observations.map { $0.boundingBox.width * $0.boundingBox.height }
        )
        guard !pickedFaces.isEmpty else {
            framesWithoutFace += 1
            if framesWithoutFace > BeautyGeometry.staleFaceThreshold {
                clearFaceState()
            }
            return true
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

        let currentRects = pickedFaces.map { toExtent(observations[$0].boundingBox) }
        let previousRects = trackedFaces.map { $0.rect }
        // 自适应 α：静止时仍是 0.30（与原实现一致，防抖不变），脸一动就贴到 0.90。
        let smoothed = BeautyGeometry.smoothRectsAdaptive(previous: previousRects,
                                                           current: currentRects)

        // 皮肤椭圆（含额头）：Vision 没有 faceOval 区域，只能由 faceContour + 眉框推导。
        // 关键点缺失的脸返回 .zero，门控自动走「收紧后的矩形脸框」退路。
        // 发际扫描（灰环修复）：把 det 小图再渲染成 RGBA8 缓冲（一次 ~295×640 软渲染，
        // 检测帧才做），三条竖带双判据扫描实测发际，传给 skinOval 覆盖固定 0.50 比例。
        let detW = Int(detExtent.width.rounded())
        let detH = Int(detExtent.height.rounded())
        var detPx: [UInt8]? = nil
        if pickedFaces.contains(where: { observations[$0].landmarks != nil }), detW > 4, detH > 8 {
            var px = [UInt8](repeating: 0, count: detW * detH * 4)
            let detLocal = detImage.transformed(by: CGAffineTransform(
                translationX: -detExtent.minX, y: -detExtent.minY))
            ciContext.render(detLocal, toBitmap: &px, rowBytes: detW * 4,
                             bounds: CGRect(x: 0, y: 0, width: detW, height: detH),
                             format: .RGBA8,
                             colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            detPx = px
        }
        // build 37（头顶亮光下光晕反复出现的修复）：发际偏移先过时域滤波再喂 skinOval。
        // 脸数变化时状态随之重建（与椭圆平滑「数量变了直接采用」同一口径）。
        if hairlineOffsets.count != pickedFaces.count {
            hairlineOffsets = Array(repeating: nil, count: pickedFaces.count)
            hairlineAnomalyStreaks = Array(repeating: 0, count: pickedFaces.count)
        }
        var currentOvals: [CGRect] = []
        currentOvals.reserveCapacity(pickedFaces.count)
        for (i, idx) in pickedFaces.enumerated() {
            let rect = currentRects[i]
            // build 36（移动光晕修复）：轮廓或眉毛缺任一项就发 .zero，让椭圆沿用上帧
            // 并随脸盒平移（下面的平移块 + advanceTracking）。旧实现缺项时走 skinOval
            // 的内部退路拿 bbox 充数：bbox 比轮廓宽 27%（头发也算了进去）、椭圆顶冲到
            // bbox 顶上方 0.5·脸高 —— 运动模糊掉关键点时提亮区盖进头发/背景，就是
            // 用户报的「左右移动有光晕气泡」。量化（.tmp/motion/probe.swift）：模糊帧
            // 泄漏 71,000 px²、顶越界 524px → 冻结后峰值 1,692 px²、顶越界 0。
            // 关键点恢复后 smoothOvalsAdaptive 用自适应 α 收敛回真实几何。
            guard let lm = observations[idx].landmarks else {
                currentOvals.append(.zero)
                continue
            }
            let brows = [box(of: lm.leftEyebrow), box(of: lm.rightEyebrow)].compactMap { $0 }
            guard let contour = box(of: lm.faceContour), !brows.isEmpty else {
                currentOvals.append(.zero)
                continue
            }
            let browTop = brows.map { $0.maxY }.max() ?? rect.maxY
            let chinY = contour.height > 0 ? contour.minY : rect.minY
            let span = max(browTop - chinY, rect.height * 0.5)
            var hairlineY: CGFloat? = nil
            if let px = detPx {
                // det 缓冲是「去 origin 的局部坐标」；换算回 extent 坐标
                if let local = BeautyGeometry.detectHairlineY(
                    px: px, detW: detW, detH: detH,
                    browTopDet: (browTop - extent.minY) * scale,
                    spanDet: span * scale,
                    faceMidXDet: (rect.midX - extent.minX) * scale,
                    faceWidthDet: rect.width * scale) {
                    hairlineY = local / scale + extent.minY
                }
            }
            // 时域滤波：扫描失败沿用上次采纳的偏移（钉稳椭圆顶）；突跳拒收，
            // 连续 3 次才采纳（真实低头/抬头）；小抖动 EMA。见 filteredHairlineOffset。
            let candidate = hairlineY.map { ($0 - browTop) / max(span, 1) }
            let filtered = BeautyGeometry.filteredHairlineOffset(
                candidate: candidate, previous: hairlineOffsets[i],
                anomalyStreak: hairlineAnomalyStreaks[i])
            hairlineOffsets[i] = filtered.offset
            hairlineAnomalyStreaks[i] = filtered.anomalyStreak
            if let offset = filtered.offset {
                hairlineY = browTop + offset * span
            } else {
                hairlineY = nil
            }
            currentOvals.append(BeautyGeometry.skinOval(faceRect: rect, contour: contour,
                                                        brows: brows, hairlineY: hairlineY))
        }
        // 「最近一次真值」与位移比例：非检测帧由 advanceTracking() 每帧向这里收敛，
        // 位移超阈值时 stride 自动降到 1（见 BeautyGeometry.stride(forMotion:)）。
        lastMotionRatio = BeautyGeometry.maxMotionRatio(previous: detectedRects, current: currentRects)
        detectedRects = currentRects
        detectedOvals = currentOvals

        var smoothedOvals = BeautyGeometry.smoothOvalsAdaptive(previous: trackedFaces.map { $0.oval },
                                                               current: currentOvals)
        // 本帧没拿到轮廓（运动模糊最容易这样）时，旧实现把椭圆**钉在原地**——
        // 提亮区就留在脸刚刚离开的位置，这正是用户报的「光圈」。改成随脸盒平移：
        // 只跟随检测到的位移，不做任何预测，所以不会过冲到背景上。
        for i in smoothedOvals.indices
        where i < currentOvals.count && currentOvals[i] == .zero && smoothedOvals[i].width > 1
              && i < previousRects.count && i < smoothed.count {
            let dx = smoothed[i].midX - previousRects[i].midX
            let dy = smoothed[i].midY - previousRects[i].midY
            if abs(dx) > 0.01 || abs(dy) > 0.01 {
                smoothedOvals[i] = smoothedOvals[i].offsetBy(dx: dx, dy: dy)
            }
        }

        var newFaces: [TrackedFace] = []
        newFaces.reserveCapacity(smoothed.count)
        var primaryLandmarks: VNFaceLandmarks2D?
        for (i, idx) in pickedFaces.enumerated() {
            var f = TrackedFace(rect: smoothed[i],
                                oval: i < smoothedOvals.count ? smoothedOvals[i] : .zero)
            if let lm = observations[idx].landmarks {
                if let e = box(of: lm.leftEye) { f.leftEye = CGPoint(x: e.midX, y: e.midY) }
                if let e = box(of: lm.rightEye) { f.rightEye = CGPoint(x: e.midX, y: e.midY) }
                if let e = box(of: lm.outerLips) { f.mouth = CGPoint(x: e.midX, y: e.midY) }
                if let e = box(of: lm.leftEyebrow) { f.leftBrow = e }
                if let e = box(of: lm.rightEyebrow) { f.rightBrow = e }
                f.hasLandmarks = f.leftEye != .zero || f.rightEye != .zero || f.mouth != .zero
                if i == 0 { primaryLandmarks = lm }
            } else if i < trackedFaces.count, trackedFaces[i].hasLandmarks {
                // build 36（移动光晕修复）：运动模糊丢关键点的检测帧，五官点位沿用上帧
                // 并随脸盒平移，不能清零——检测帧会整体重建遮罩，眉/眼/鼻洞一消失眉毛
                // 就被提亮发灰、眼下腮红区失锚。位移只取本帧平滑量，不过冲。
                let dx = i < previousRects.count ? smoothed[i].midX - previousRects[i].midX : 0
                let dy = i < previousRects.count ? smoothed[i].midY - previousRects[i].midY : 0
                let prev = trackedFaces[i]
                func carried(_ p: CGPoint) -> CGPoint {
                    p == .zero ? p : CGPoint(x: p.x + dx, y: p.y + dy)
                }
                f.leftEye = carried(prev.leftEye)
                f.rightEye = carried(prev.rightEye)
                f.mouth = carried(prev.mouth)
                f.leftBrow = prev.leftBrow == .zero ? .zero : prev.leftBrow.offsetBy(dx: dx, dy: dy)
                f.rightBrow = prev.rightBrow == .zero ? .zero : prev.rightBrow.offsetBy(dx: dx, dy: dy)
                f.hasLandmarks = prev.hasLandmarks
            }
            newFaces.append(f)
        }

        trackedFaces = newFaces
        smoothedFaceRect = newFaces.first?.rect ?? .zero
        maskCache = nil

        // 精修（现在只剩唇色）只作用于主脸
        var lb = LandmarkBoxes()
        if let lm = primaryLandmarks, let lp = box(of: lm.outerLips) {
            lb.lips = lp
            lb.hasLips = true
        }
        landmarks = lb
        landmarkExtent = extent
        return true
    }

    // MARK: - Masks (multi-face, elliptical, cached)

    /// 规范空间模糊：缩到 canonicalHeight 高 → 模糊 → 放回原尺寸。
    /// 这样同一个 intensity 在 720p 预览与 1080p / 4K 导出上的观感一致，
    /// 且模糊代价恒定（实测 4K 单帧从 6.4ms 降到 1.9ms）。
    ///
    /// 传入 `boxes`（= 脸部门控矩形）时**只有这一块**参与重采样，盒外原样返回：
    /// 宿主机实测（.tmp/color/beauty_env2.swift）720x1280 单帧 0.22ms → 0.12ms，
    /// 而脸部指标一位没变（颊 ΔL\* +6.57、纹理 92.01% vs 91.99%）——
    /// 说明整帧重采样从来不是「环境被虚化」的原因（原因是门控椭圆太大），收紧它只是省时间。
    /// 盒缘用椭圆软边过渡，否则 4K 上能看到一条“糊/不糊”的分界直线。
    private func blurredInCanonicalSpace(_ image: CIImage, sigma: CGFloat, extent: CGRect,
                                         boxes: [CGRect] = []) -> CIImage {
        let ds = BeautyGeometry.canonicalScale(frameHeight: extent.height)
        guard ds < 1 else {
            return image.applyingGaussianBlur(sigma: sigma).cropped(to: extent)
        }
        guard let region = blurredRegion(from: boxes, sigma: sigma, ds: ds, extent: extent) else {
            let small = image.transformed(by: CGAffineTransform(scaleX: ds, y: ds))
            return small.applyingGaussianBlur(sigma: sigma)
                .transformed(by: CGAffineTransform(scaleX: 1 / ds, y: 1 / ds))
                .cropped(to: extent)
        }
        let local = image.cropped(to: region)
            .transformed(by: CGAffineTransform(translationX: -region.minX, y: -region.minY))
        let small = local.transformed(by: CGAffineTransform(scaleX: ds, y: ds))
        let back = small.applyingGaussianBlur(sigma: sigma)
            .transformed(by: CGAffineTransform(scaleX: 1 / ds, y: 1 / ds))
            .transformed(by: CGAffineTransform(translationX: region.minX, y: region.minY))
            .cropped(to: region)
        let feather = ellipseGradientMask(center: CGPoint(x: region.midX, y: region.midY),
                                          rx: region.width / 2, ry: region.height / 2,
                                          inner: 0.95, outer: 1.0, extent: extent)
        return back.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: feather
        ]).cropped(to: extent)
    }

    /// 模糊作用区 = 各门控盒的并集外扩 3σ（高斯核要有邻域才成立），再裁到画面内。
    /// 没有有效盒子时返回 nil，调用方退回整帧重采样（720p 预览这种本来就小的帧）。
    private func blurredRegion(from boxes: [CGRect], sigma: CGFloat, ds: CGFloat,
                               extent: CGRect) -> CGRect? {
        let valid = boxes.filter { $0.width > 1 && $0.height > 1 }
        guard var unit = valid.first else { return nil }
        for next in valid.dropFirst() { unit = unit.union(next) }
        let pad = sigma * 3 / max(ds, 0.01)
        let region = unit.insetBy(dx: -pad, dy: -pad).intersection(extent)
        guard !region.isNull, region.width > 1, region.height > 1 else { return nil }
        return region
    }

    /// 取当前帧的人脸遮罩；检测节流期间（每 detectionStride 帧一次）人脸框不变，
    /// 直接复用上帧结果 —— 旧实现每帧重建两张遮罩，含 2 次全画幅高斯柔边。
    private func resolvedMasks(extent: CGRect)
        -> (faceMask: CIImage, skinMask: CIImage, toneMask: CIImage,
            underEyeGate: CIImage?, cheekGate: CIImage?) {
        let key = MaskCacheKey(extent: extent, faces: trackedFaces)
        if let hit = maskCache, hit.key == key {
            return (hit.faceMask, hit.skinMask, hit.toneMask, hit.underEyeGate, hit.cheekGate)
        }
        let faceMask = createFaceOnlyMask(extent: extent, faces: trackedFaces)
        let skinMask = createSkinOnlyMask(extent: extent, faces: trackedFaces)
        // 色彩步骤作用区 = 脸部 ∩ 皮肤：椭圆外不要提亮（背景/头发），椭圆内的五官也挖掉（唇/眼/鼻保持原色）
        let toneMask = faceMask.applyingFilter("CIMinimumCompositing", parameters: [
            kCIInputBackgroundImageKey: skinMask
        ]).cropped(to: extent)
        let gates = resolvedRetouchGates(extent: extent, toneMask: toneMask)
        maskCache = (key, faceMask, skinMask, toneMask, gates.underEye, gates.cheek)
        return (faceMask, skinMask, toneMask, gates.underEye, gates.cheek)
    }

    /// Step 8.6 门控：眼下椭圆并集 / 颊椭圆并集（柔边渐变，同 ellipseGradientMask 风格），
    /// 再 ∩ toneMask —— 既不越出皮肤区，也不碰已被挖掉的眼/眉/鼻/口洞。
    /// 任一步都算不出区域（脸框无效 / 眼点缺失）时对应项返回 nil，调用方跳过该步。
    private func resolvedRetouchGates(extent: CGRect, toneMask: CIImage)
        -> (underEye: CIImage?, cheek: CIImage?) {
        var underEyes: [CIImage] = []
        var cheeks: [CIImage] = []
        for face in trackedFaces {
            for region in BeautyGeometry.underEyeRegions(for: face) {
                underEyes.append(ellipseGradientMask(center: region.center, rx: region.rx, ry: region.ry,
                                                     inner: 0.8, outer: 1.0, extent: extent))
            }
            for region in BeautyGeometry.cheekRegions(for: face) {
                cheeks.append(ellipseGradientMask(center: region.center, rx: region.rx, ry: region.ry,
                                                  inner: 0.8, outer: 1.0, extent: extent))
            }
        }
        func gated(_ masks: [CIImage]) -> CIImage? {
            guard !masks.isEmpty else { return nil }
            return unionMask(masks, extent: extent)
                .applyingFilter("CIMinimumCompositing", parameters: [
                    kCIInputBackgroundImageKey: toneMask
                ]).cropped(to: extent)
        }
        return (gated(underEyes), gated(cheeks))
    }

    /// 单位径向渐变经仿射缩放得到椭圆遮罩（中心白=1，外圈线性到 0）。
    /// inner / outer 是相对半轴的比值，例如 0.85 → 1.0 就是 15% 的软边带宽。
    /// 不再另外做全画幅高斯柔边：渐变本身就是平滑的，实测边缘无锯齿。
    private func ellipseGradientMask(center: CGPoint, rx: CGFloat, ry: CGFloat,
                                     inner: CGFloat, outer: CGFloat, extent: CGRect) -> CIImage {
        guard rx > 0, ry > 0, let gradient = CIFilter(name: "CIRadialGradient") else {
            return CIImage(color: .white).cropped(to: extent)
        }
        gradient.setValue(CIVector(x: 0, y: 0), forKey: "inputCenter")
        gradient.setValue(inner, forKey: "inputRadius0")
        gradient.setValue(outer, forKey: "inputRadius1")
        gradient.setValue(CIColor.white, forKey: "inputColor0")
        gradient.setValue(CIColor.black, forKey: "inputColor1")
        guard let raw = gradient.outputImage else {
            return CIImage(color: .white).cropped(to: extent)
        }
        return raw.transformed(by: BeautyGeometry.ellipseTransform(center: center, rx: rx, ry: ry))
            .cropped(to: extent)
    }

    /// 多张遮罩求并集（取各通道最大值）。
    private func unionMask(_ masks: [CIImage], extent: CGRect) -> CIImage {
        guard var acc = masks.first else { return CIImage(color: .black).cropped(to: extent) }
        for next in masks.dropFirst() {
            acc = acc.applyingFilter("CIMaximumCompositing", parameters: [
                kCIInputBackgroundImageKey: next
            ]).cropped(to: extent)
        }
        return acc
    }

    /// 用黑心径向渐变在遮罩上挖一个洞（五官区域保持清晰）。
    private func multiplyHole(_ mask: CIImage, center: CGPoint, rx: CGFloat, ry: CGFloat,
                              extent: CGRect) -> CIImage {
        guard rx > 0, ry > 0, let gradient = CIFilter(name: "CIRadialGradient") else { return mask }
        gradient.setValue(CIVector(x: 0, y: 0), forKey: "inputCenter")
        gradient.setValue(0.45, forKey: "inputRadius0")
        gradient.setValue(1.0, forKey: "inputRadius1")
        gradient.setValue(CIColor.black, forKey: "inputColor0")
        gradient.setValue(CIColor.white, forKey: "inputColor1")
        guard let raw = gradient.outputImage else { return mask }
        let hole = raw.transformed(by: BeautyGeometry.ellipseTransform(center: center, rx: rx, ry: ry))
            .cropped(to: extent)
        return mask.applyingFilter("CIMultiplyCompositing", parameters: [
            kCIInputBackgroundImageKey: hole
        ]).cropped(to: extent)
    }

    /// 「仅脸部」遮罩：每张脸的门控椭圆并集（几何定义见 BeautyGeometry.gateSpec）。
    /// 白色=美颜结果，黑色=完全未处理的原图。
    private func createFaceOnlyMask(extent: CGRect, faces: [TrackedFace]) -> CIImage {
        var masks: [CIImage] = []
        masks.reserveCapacity(faces.count)
        for face in faces {
            guard let g = BeautyGeometry.gateSpec(for: face) else { continue }
            masks.append(ellipseGradientMask(center: g.center, rx: g.rx, ry: g.ry,
                                             inner: g.inner, outer: g.outer, extent: extent))
        }
        guard !masks.isEmpty else { return CIImage(color: .white).cropped(to: extent) }
        return unionMask(masks, extent: extent)
    }

    /// 「仅皮肤」遮罩：门控椭圆（基准同样是皮肤椭圆，见 BeautyGeometry.skinSpec），再挖掉眼/鼻/口/眉。
    /// 白色=磨皮，黑色=保留清晰五官。主脸用 Vision 真实关键点，次脸（无关键点）用人脸框几何近似，
    /// 避免把眼睛糊掉。
    private func createSkinOnlyMask(extent: CGRect, faces: [TrackedFace]) -> CIImage {
        var masks: [CIImage] = []
        masks.reserveCapacity(faces.count)

        for face in faces {
            guard let g = BeautyGeometry.skinSpec(for: face) else { continue }
            let rect = face.rect
            var m = ellipseGradientMask(center: g.center, rx: g.rx, ry: g.ry,
                                        inner: g.inner, outer: g.outer, extent: extent)

            let features: (leftEye: CGPoint, rightEye: CGPoint, mouth: CGPoint)
            if face.hasLandmarks {
                features = (face.leftEye, face.rightEye, face.mouth)
            } else {
                features = BeautyGeometry.approximateFeatures(faceRect: rect)
            }

            let eyeRx = rect.width * 0.18
            let eyeRy = rect.width * 0.13
            let mouthRx = rect.width * 0.26
            let mouthRy = rect.height * 0.14
            let noseRx = rect.width * 0.12
            let noseRy = rect.height * 0.10

            if features.leftEye != .zero {
                m = multiplyHole(m, center: features.leftEye, rx: eyeRx, ry: eyeRy, extent: extent)
            }
            if features.rightEye != .zero {
                m = multiplyHole(m, center: features.rightEye, rx: eyeRx, ry: eyeRy, extent: extent)
            }
            // 眉毛/眼线挖洞：淡皱用的是 max(模糊, 原图)，它只会「把暗的抬到局部均值」，
            // 分不清皱纹与眉毛——眉毛一旦被抬平，整张脸就发灰。有真实眉框才挖，
            // 次脸（几何近似）不猜眉毛朝向，宁可不挖也不要把洞开在额头上。
            for brow in [face.leftBrow, face.rightBrow] where brow.width > 0 && brow.height > 0 {
                m = multiplyHole(m, center: CGPoint(x: brow.midX, y: brow.midY),
                                 rx: brow.width * 0.75,
                                 ry: max(brow.height * 1.8, rect.width * 0.06),
                                 extent: extent)
            }
            if features.mouth != .zero {
                m = multiplyHole(m, center: features.mouth, rx: mouthRx, ry: mouthRy, extent: extent)
                if features.leftEye != .zero, features.rightEye != .zero {
                    let noseCenter = CGPoint(x: (features.leftEye.x + features.rightEye.x) / 2,
                                             y: (features.leftEye.y + features.mouth.y) / 2)
                    m = multiplyHole(m, center: noseCenter, rx: noseRx, ry: noseRy, extent: extent)
                }
            }
            masks.append(m)
        }
        guard !masks.isEmpty else { return CIImage(color: .white).cropped(to: extent) }
        return unionMask(masks, extent: extent)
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

    /// 局部精修现在只剩「唇色」一项（基于 Vision outerLips 包围盒，无人脸或无框时自动跳过）。
    ///
    /// 删减记录（build 32）：亮眼、美牙两项已移除。量具 `.tmp/color/beauty_cut.swift` §廿九之A
    /// （接在 build 31 美颜后，精修强度 0.5；美牙框按原实现的近似口腔复刻，公式留在 `LandmarkBoxes` 注释里）：
    /// - 亮眼：遮罩几何上只有 44.83% 压在眼白上，剩下的落在眼睑与眼下皮肤；
    ///   实测眼白 L* +2.68 → +4.68（收益 +2.00），但眼下皮肤同步 +0.72，
    ///   眼周高频从 77.18% 抬到 88.03%（+10.85 pt，等于在承诺柔肤的位置把毛孔和细纹磨得更清晰）。
    /// - 美牙：合成脸没有牙齿结构时它改的就是唇（口内 a* −4.77、唇 a* −1.57），
    ///   与唇色同开时唇/肤 a* 比从 2.88 掉回 2.79，抵掉约 21% 的唇色收益。
    /// - 唇色：有效且副作用小，保留（唇 a* −1.00 → +2.68，唇/肤 a* 比 2.45 → 2.88，唇周仅 −0.05）。
    private func applyRetouch(_ image: CIImage, settings: Settings) -> CIImage {
        guard settings.lipTintEnabled else { return image }

        let extent = image.extent
        // 关键点必须与当前帧尺寸匹配（防止切换分辨率后错位）
        guard landmarkExtent == extent, smoothedFaceRect != .zero, landmarks.hasLips else { return image }

        let strength = CGFloat(max(0.15, min(1.0, settings.retouchIntensity)))
        let box = landmarks.lips
        guard box != .zero else { return image }

        let region = box.insetBy(dx: -box.width * 0.06, dy: -box.height * 0.1)
        let mask = ellipseMask(in: region, extent: extent, softness: 0.4)
        // 轻度增饱和 + 向暖红偏移，近似自然唇色上色（避免生硬纯色叠加）
        let saturated = image.applyingFilter("CIColorControls", parameters: [
            "inputSaturation": 1.0 + 0.55 * strength,
            "inputBrightness": -0.02 * strength,
            "inputContrast": 1.0 + 0.05 * strength
        ])
        let warm = saturated.applyingFilter("CITemperatureAndTint", parameters: [
            "inputNeutral": CIVector(x: 6500, y: 0),
            "inputTargetNeutral": CIVector(x: 6100, y: 18)  // 向红/暖偏
        ])
        return warm.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: mask
        ]).cropped(to: extent)
    }

    /// 生成一个椭圆柔边遮罩（白=作用区，黑=保留）。softness 越大边缘过渡越宽。
    /// 半轴直接取区域框的宽高一半：眼睛/嘴唇都是横向椭圆，用圆会把周围皮肤一起提亮。
    private func ellipseMask(in rect: CGRect, extent: CGRect, softness: CGFloat) -> CIImage {
        ellipseGradientMask(center: CGPoint(x: rect.midX, y: rect.midY),
                            rx: rect.width / 2, ry: rect.height / 2,
                            inner: max(0.05, 1 - softness), outer: 1.0,
                            extent: extent)
    }

    // MARK: - Utility

    func createCGImage(from ciImage: CIImage) -> CGImage? {
        guard let ciContext = ciContext else { return nil }
        return ciContext.createCGImage(ciImage, from: ciImage.extent, format: .BGRA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    func resetFaceTracking() {
        // 主线程调用，预览队列同时会改这批状态，必须与 processImage 互斥
        faceLock.lock()
        defer { faceLock.unlock() }

        clearFaceState()
        frameCount = 0
        framesWithoutFace = 0
        startupFrameCount = 0
    }
}

// MARK: - Filter Style Library (端侧滤镜风格库)

/// 端侧滤镜风格库：全部用 iOS 12+ 就有的 CoreImage 基础效果实现，
/// 无网络、无第三方 SDK，风格设计偏"人像友好"，与美颜可叠加使用。
///
/// 删减记录（build 32）：冷白皮 / 暖阳 / 高级灰 三档已移除。量具
/// `.tmp/color/beauty_cut.swift` §廿九之C（接在 build 31 美颜后，i=0.6）：
/// - 冷白皮：在已经美白的脸上再叠 +3.70 颊ΔL*（正是用户投诉的「太亮」方向），唇 a* −5.12——
///   与「美白」这件功能重复，且比美白更伤唇色；
/// - 暖阳：颊Δb* +21.53（肤色明显发黄，与冷调美白定位对冲），环境改动 Δ44；
/// - 高级灰：唇/肤 a* 比 0.81（嘴唇与皮肤糊成同一个色 = 面具感），颊ΔL* 额外 +8.37，环境最大 Δ57。
/// 三档都是 Pro 卖点位，删掉的是「拍出来不像人」的档位，不是数量。
/// 旧值 "coolWhite"/"sunny"/"mono" 由 `init?(rawValue:)` 失败自动回落 `.original`，历史预设不会崩。
///
/// 风格模式条的分组（1.5.0，与 UI 稿 `原片 / 经典苹果 / 微单 / 胶片 / 复古CCD` 五枚胶囊一一对应）。
/// 模式条按组切换（点组 → 应用该组代表档），子档在「更多」打开的半屏风格库里选。
/// 苹果组按 iPhone 机型质感切换（15 Pro / 13 Pro / XS Max / XR / 8 Plus / SE / 6S / 4S，
/// 对齐美颜相机「经典苹果」模式的机型矩阵），前三个 rawValue 沿用 natural/fresh/cream，
/// 存量预设只换观感不丢配置；
/// 胶片组复用现有 film 档，另补拍立得 / 电影机两档。
enum FilterGroup: String, CaseIterable {
    case original
    case apple
    case mirrorless
    case film
    case ccd

    var displayName: String {
        switch self {
        case .original:   return L10n.styleGroupOriginal
        case .apple:      return L10n.styleGroupApple
        case .mirrorless: return L10n.styleGroupMirrorless
        case .film:       return L10n.filterFilm
        case .ccd:        return L10n.styleGroupCCD
        }
    }

    var styles: [FilterStyle] { FilterStyle.allCases.filter { $0.group == self } }

    /// 点击模式条组胶囊时立即应用的代表档。
    var defaultStyle: FilterStyle { styles.first ?? .original }

    /// 原片永远免费，其余档位为 Pro（口径与 `effectiveBeautySnapshot` 的剥离逻辑一致）。
    var isFree: Bool { self == .original }
}

enum FilterStyle: String, CaseIterable {
    case original        // 原片（不处理）
    case natural         // 经典苹果 · iPhone 15 Pro（真实肤色、柔高光、低眩光）
    case fresh           // 经典苹果 · iPhone 13 Pro（Photonic 深对比、略冷、更锐）
    case cream           // 经典苹果 · iPhone XS Max（暖黄老 HDR、柔和轻晕）
    case iphoneXR        // 经典苹果 · iPhone XR（暖肤透亮、柔白轻晕）
    case iphone8Plus     // 经典苹果 · iPhone 8 Plus（明亮通透、中性略冷）
    case iphoneSE        // 经典苹果 · iPhone SE（亮而薄、低反差）
    case iphone6S        // 经典苹果 · iPhone 6S（偏黄略暗、低饱和）
    case iphone4S        // 经典苹果 · iPhone 4S（灰雾褪色、抬黑低饱和）
    case mirrorStandard  // 微单 · 标准（中性干净，轻压饱和）
    case mirrorPortrait  // 微单 · 人像（暖肤、明亮、低对比）
    case mirrorSoft      // 微单 · 柔和（奶雾低反差 + 轻光晕）
    case film            // 胶片 · 胶片（褪色暗部 + 轻暖）
    case filmPolaroid    // 胶片 · 拍立得（强褪色 + 抬黑 + 暖罩）
    case filmCinema      // 胶片 · 电影机（冷青调 + 高反差）
    case ccdRetro        // 复古CCD · 复古（过曝高饱和 + 轻微偏色）
    case ccdCool         // 复古CCD · 冷调（蓝紫罩）
    case ccdWarm         // 复古CCD · 暖黄（黄绿罩 + 提亮）

    var group: FilterGroup {
        switch self {
        case .original: return .original
        case .natural, .fresh, .cream, .iphoneXR, .iphone8Plus, .iphoneSE, .iphone6S, .iphone4S:
            return .apple
        case .mirrorStandard, .mirrorPortrait, .mirrorSoft: return .mirrorless
        case .film, .filmPolaroid, .filmCinema:             return .film
        case .ccdRetro, .ccdCool, .ccdWarm:                 return .ccd
        }
    }

    /// 子档名（风格库卡片与模式条选中胶囊「组 · 子档」的后半段）。
    var displayName: String {
        switch self {
        case .original:        return L10n.styleGroupOriginal
        case .natural:         return L10n.styleIPhone15Pro
        case .fresh:           return L10n.styleIPhone13Pro
        case .cream:           return L10n.styleIPhoneXSMax
        case .iphoneXR:        return L10n.styleIPhoneXR
        case .iphone8Plus:     return L10n.styleIPhone8Plus
        case .iphoneSE:        return L10n.styleIPhoneSE
        case .iphone6S:        return L10n.styleIPhone6S
        case .iphone4S:        return L10n.styleIPhone4S
        case .mirrorStandard:  return L10n.styleStandard
        case .mirrorPortrait:  return L10n.stylePortrait
        case .mirrorSoft:      return L10n.styleSoft
        case .film:            return L10n.filterFilm
        case .filmPolaroid:    return L10n.stylePolaroid
        case .filmCinema:      return L10n.styleCinema
        case .ccdRetro:        return L10n.styleCCDRetro
        case .ccdCool:         return L10n.styleCCDCool
        case .ccdWarm:         return L10n.styleCCDWarm
        }
    }

    /// 模式条选中胶囊的完整标签：非原片组显示「组 · 子档」。
    var stripLabel: String {
        group == .original ? group.displayName : "\(group.displayName) · \(displayName)"
    }

    /// 图标符号（SF Symbols），用于选择器预览
    var symbolName: String {
        switch self {
        case .original:        return "camera"
        case .natural:         return "leaf"
        case .fresh:           return "drop"
        case .cream:           return "cloud"
        case .iphoneXR:        return "sun.max.fill"
        case .iphone8Plus:     return "burst"
        case .iphoneSE:        return "circle.dashed"
        case .iphone6S:        return "cloud.sun"
        case .iphone4S:        return "square.dashed"
        case .mirrorStandard:  return "camera.aperture"
        case .mirrorPortrait:  return "person.crop.circle"
        case .mirrorSoft:      return "sun.min"
        case .film:            return "film"
        case .filmPolaroid:    return "photo.stack"
        case .filmCinema:      return "film.stack"
        case .ccdRetro:        return "sparkles"
        case .ccdCool:         return "snowflake"
        case .ccdWarm:         return "sun.max"
        }
    }

    func apply(to image: CIImage) -> CIImage {
        let extent = image.extent
        switch self {
        case .original:
            return image

        case .natural:
            // iPhone 15 Pro：中性微暖、高光柔滚降、低反差——「真实肤色、少计算摄影味」
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6300, y: 0)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.0,
                    "inputBrightness": 0.005,
                    "inputContrast": 1.0
                ])
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0.01),
                    "inputPoint1": CIVector(x: 0.25, y: 0.26),
                    "inputPoint2": CIVector(x: 0.5, y: 0.52),
                    "inputPoint3": CIVector(x: 0.75, y: 0.76),
                    "inputPoint4": CIVector(x: 1.0, y: 0.96)
                ])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.04])
                .cropped(to: extent)

        case .fresh:
            // iPhone 13 Pro：Photonic Engine 的深对比路线——黑场下压、略冷、饱和抬一档
            return image
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.08,
                    "inputBrightness": 0.0,
                    "inputContrast": 1.12
                ])
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0.02),
                    "inputPoint1": CIVector(x: 0.25, y: 0.22),
                    "inputPoint2": CIVector(x: 0.5, y: 0.48),
                    "inputPoint3": CIVector(x: 0.75, y: 0.77),
                    "inputPoint4": CIVector(x: 1.0, y: 0.98)
                ])
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6700, y: 0)
                ])
                .cropped(to: extent)

        case .cream:
            // iPhone XS Max：老 HDR 的暖黄味——明显偏暖 + 低反差 + 轻光晕
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 5400, y: 6)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.04,
                    "inputBrightness": 0.04,
                    "inputContrast": 0.97
                ])
                .applyingFilter("CIBloom", parameters: ["inputIntensity": 0.12, "inputRadius": 6.0])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.05])
                .cropped(to: extent)

        case .iphoneXR:
            // iPhone XR：暖肤透亮、柔白轻晕——单摄大底的奶油感
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6150, y: 0)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.03,
                    "inputBrightness": 0.012,
                    "inputContrast": 0.97
                ])
                .applyingFilter("CIBloom", parameters: ["inputIntensity": 0.08, "inputRadius": 5.0])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.05])
                .cropped(to: extent)

        case .iphone8Plus:
            // iPhone 8 Plus：明亮通透、中性略冷——老旗舰直出的干净白平衡
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6600, y: 0)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.03,
                    "inputBrightness": 0.008,
                    "inputContrast": 1.02
                ])
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0.01),
                    "inputPoint1": CIVector(x: 0.25, y: 0.24),
                    "inputPoint2": CIVector(x: 0.5, y: 0.5),
                    "inputPoint3": CIVector(x: 0.75, y: 0.77),
                    "inputPoint4": CIVector(x: 1.0, y: 0.97)
                ])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.03])
                .cropped(to: extent)

        case .iphoneSE:
            // iPhone SE：亮而薄、低反差——小底直出的轻快空气感
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6400, y: 0)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.0,
                    "inputBrightness": 0.01,
                    "inputContrast": 0.92
                ])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.02])
                .cropped(to: extent)

        case .iphone6S:
            // iPhone 6S：偏黄略暗、低饱和——上一代传感器的黄调记忆色
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 5700, y: 4)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 0.97,
                    "inputBrightness": -0.003,
                    "inputContrast": 1.0
                ])
                .cropped(to: extent)

        case .iphone4S:
            // iPhone 4S：灰雾褪色、抬黑低饱和——早期小传感器的雾面质感
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6000, y: 0)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 0.88,
                    "inputBrightness": -0.01,
                    "inputContrast": 1.04
                ])
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0.05),
                    "inputPoint1": CIVector(x: 0.25, y: 0.27),
                    "inputPoint2": CIVector(x: 0.5, y: 0.5),
                    "inputPoint3": CIVector(x: 0.75, y: 0.73),
                    "inputPoint4": CIVector(x: 1.0, y: 0.94)
                ])
                .cropped(to: extent)

        case .mirrorStandard:
            // 微单标准：轻压饱和换干净肤色，抬黑 + 顶部收在 0.97 防高光钳平
            return image
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 0.94,
                    "inputBrightness": 0.02,
                    "inputContrast": 1.08
                ])
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0.02),
                    "inputPoint1": CIVector(x: 0.25, y: 0.26),
                    "inputPoint2": CIVector(x: 0.5, y: 0.52),
                    "inputPoint3": CIVector(x: 0.75, y: 0.76),
                    "inputPoint4": CIVector(x: 1.0, y: 0.97)
                ])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.05])
                .cropped(to: extent)

        case .mirrorPortrait:
            // 微单人像：向暖肤偏 + 提亮低反差，让人物从背景里「浮」出来
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6200, y: 4)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.03,
                    "inputBrightness": 0.05,
                    "inputContrast": 0.97
                ])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.08])
                .cropped(to: extent)

        case .mirrorSoft:
            // 微单柔和：奶雾低反差 + 轻光晕，走奶油质感的轻档
            return image
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 0.92,
                    "inputBrightness": 0.06,
                    "inputContrast": 0.93
                ])
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6300, y: 2)
                ])
                .applyingFilter("CIBloom", parameters: ["inputIntensity": 0.12, "inputRadius": 7.0])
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

        case .filmPolaroid:
            // 拍立得：CIPhotoEffectInstant 自带相纸偏色，再抬黑压顶制造「褪尽」的相纸感
            return image
                .applyingFilter("CIPhotoEffectInstant")
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0.08),
                    "inputPoint1": CIVector(x: 0.25, y: 0.30),
                    "inputPoint2": CIVector(x: 0.5, y: 0.55),
                    "inputPoint3": CIVector(x: 0.75, y: 0.77),
                    "inputPoint4": CIVector(x: 1.0, y: 0.94)
                ])
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 5900, y: 5)
                ])
                .cropped(to: extent)

        case .filmCinema:
            // 电影机：整体偏冷青 + 高反差，顶部收到 0.97 防真机亮部钳平成片
            return image
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 0.88,
                    "inputBrightness": -0.01,
                    "inputContrast": 1.12
                ])
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0.05),
                    "inputPoint1": CIVector(x: 0.25, y: 0.23),
                    "inputPoint2": CIVector(x: 0.5, y: 0.47),
                    "inputPoint3": CIVector(x: 0.75, y: 0.78),
                    "inputPoint4": CIVector(x: 1.0, y: 0.97)
                ])
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 7000, y: -6)
                ])
                .cropped(to: extent)

        case .ccdRetro:
            // 复古CCD：老数码过曝味——高饱和 + 提亮 + 抬中间调
            return image
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.22,
                    "inputBrightness": 0.07,
                    "inputContrast": 1.05
                ])
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0.04),
                    "inputPoint1": CIVector(x: 0.25, y: 0.24),
                    "inputPoint2": CIVector(x: 0.5, y: 0.54),
                    "inputPoint3": CIVector(x: 0.75, y: 0.80),
                    "inputPoint4": CIVector(x: 1.0, y: 0.98)
                ])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.12])
                .cropped(to: extent)

        case .ccdCool:
            // 冷调：蓝紫罩，CCD 白平衡偏科的观感
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 7600, y: 10)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.06,
                    "inputBrightness": 0.04,
                    "inputContrast": 1.06
                ])
                .cropped(to: extent)

        case .ccdWarm:
            // 暖黄：黄绿罩（负 tint 向绿偏），室内灯老照片味
            return image
                .applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 5100, y: -4)
                ])
                .applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": 1.10,
                    "inputBrightness": 0.05,
                    "inputContrast": 0.98
                ])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.06])
                .cropped(to: extent)
        }
    }
}

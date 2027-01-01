import SwiftUI
import CoreImage

// MARK: - Brand palette (与 SplashView / PaywallView 同源)

extension Color {
    static let brandStart = Color(red: 0x5E / 255, green: 0x72 / 255, blue: 0xFF / 255)
    static let brandEnd = Color(red: 0xB0 / 255, green: 0x78 / 255, blue: 0xFF / 255)
    static let proLockOrange = Color(red: 0xFF / 255, green: 0x9F / 255, blue: 0x0A / 255)

    static var brandGradient: LinearGradient {
        LinearGradient(colors: [.brandStart, .brandEnd], startPoint: .leading, endPoint: .trailing)
    }
}

// MARK: - PiP frame (双摄自拍小窗相框)

/// 小窗外框几何：整窗（含装饰外伸）→ 边框主体（含边环）→ 照片可见区。
/// 预览、导出合片、面板缩略图共用同一份计算。
struct PiPFrameLayout {
    let bounds: CGRect
    let body: CGRect
    let photo: CGRect
    let line: CGFloat
    let innerLine: CGFloat
    let bodyCorner: CGFloat
    let photoCorner: CGFloat
}

/// 画中画布局的自拍小窗相框。
/// 贴纸款（petal/heart/bubble/catEar/star）：照片保持完整 16:9 竖幅（脸部完整有空间、零裁切），
/// 主题装饰长在边框外侧；边环为彩色 + 白色内细线。纯色/双线为矩形描边；经典/无框免费。
enum PiPFrameStyle: String, CaseIterable {
    case classic    // 现状：圆角 + 半透明白细边
    case frameless  // 无框：仅圆角
    case petal      // 花瓣贴纸框
    case heart      // 爱心贴纸框
    case bubble     // 泡泡贴纸框
    case catEar     // 猫耳贴纸框
    case star       // 星星贴纸框
    case solid      // 纯色粗边框
    case doubleLine // 双线相框

    var displayName: String {
        switch self {
        case .classic:    return L10n.pipFrameClassic
        case .frameless:  return L10n.pipFrameFrameless
        case .petal:      return L10n.pipFramePetal
        case .heart:      return L10n.pipFrameHeart
        case .bubble:     return L10n.pipFrameBubble
        case .catEar:     return L10n.pipFrameCatEar
        case .star:       return L10n.pipFrameStar
        case .solid:      return L10n.pipFrameSolid
        case .doubleLine: return L10n.pipFrameDouble
        }
    }

    var isFree: Bool { self == .classic || self == .frameless || self == .solid }

    /// 贴纸边框款：照片不裁形，装饰长在边框外侧
    var isSticker: Bool {
        self == .petal || self == .heart || self == .bubble || self == .catEar || self == .star
    }

    /// 导出是否需要烘焙相框（贴纸款 = 装饰 + 边环；纯色/双线 = 描边）
    var bakesFrame: Bool { isSticker || self == .solid || self == .doubleLine }

    /// 小窗宽占画宽比例：带框款式统一放大一档；经典/无框维持紧凑
    var pipWidthRatio: CGFloat { bakesFrame ? 0.30 : 0.24 }

    func borderUIColor(_ color: PiPFrameColor) -> UIColor {
        // 默认（original）统一白色；选色后使用对应色
        color == .original ? .white : color.uiColor
    }

    /// 描边线宽：纯色粗边框最重、贴纸边环次之、双线/经典较细
    func borderLineWidth(for width: CGFloat) -> CGFloat {
        switch self {
        case .solid:      return width * 0.065
        case .doubleLine: return max(2, width * 0.028)
        case .petal, .heart, .bubble, .catEar, .star: return max(3.5, width * 0.045)
        default:          return max(2.5, width * 0.03)
        }
    }

    /// 贴纸款边环内侧的白色细线宽
    func innerLineWidth(for width: CGFloat) -> CGFloat { max(1.2, width * 0.016) }

    /// 双线框的内层细线路径（其余款式返回 nil）
    func doubleLineInnerPath(in rect: CGRect) -> CGPath? {
        guard self == .doubleLine else { return nil }
        let line = borderLineWidth(for: rect.width)
        let inner = rect.insetBy(dx: line * 2.4, dy: line * 2.4)
        guard inner.width > 0, inner.height > 0 else { return nil }
        let r = min(inner.width, inner.height) * 0.10
        return CGPath(roundedRect: inner, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    /// 贴纸装饰向外伸出的留白（相对外框宽度）
    func decoInsets(forWidth w: CGFloat) -> UIEdgeInsets {
        switch self {
        case .catEar: return UIEdgeInsets(top: w * 0.26, left: w * 0.03, bottom: w * 0.02, right: w * 0.03)
        case .heart:  return UIEdgeInsets(top: w * 0.22, left: w * 0.02, bottom: w * 0.08, right: w * 0.02)
        case .star:   return UIEdgeInsets(top: w * 0.19, left: w * 0.07, bottom: w * 0.04, right: w * 0.07)
        case .petal:  return UIEdgeInsets(top: w * 0.15, left: w * 0.13, bottom: w * 0.10, right: w * 0.13)
        case .bubble: return UIEdgeInsets(top: w * 0.17, left: w * 0.10, bottom: w * 0.08, right: w * 0.10)
        default:      return .zero
        }
    }

    /// 给定外框宽度，返回整窗高度（贴纸款含装饰外伸；其余款式 = 16:9）
    func frameHeight(forWidth w: CGFloat) -> CGFloat {
        let ins = decoInsets(forWidth: w)
        let bodyW = w - ins.left - ins.right
        guard isSticker else { return bodyW * (16.0 / 9.0) }
        let line = borderLineWidth(for: bodyW)
        return ins.top + (bodyW - 2 * line) * (16.0 / 9.0) + 2 * line + ins.bottom
    }

    func frameLayout(in bounds: CGRect) -> PiPFrameLayout {
        let ins = decoInsets(forWidth: bounds.width)
        let body = CGRect(
            x: bounds.minX + ins.left,
            y: bounds.minY + ins.top,
            width: bounds.width - ins.left - ins.right,
            height: bounds.height - ins.top - ins.bottom
        )
        let line = isSticker ? borderLineWidth(for: body.width) : 0
        let corner = min(body.width, body.height) * (isSticker ? 0.14 : 0.08)
        let photo = isSticker ? body.insetBy(dx: line, dy: line) : body
        return PiPFrameLayout(
            bounds: bounds,
            body: body,
            photo: photo,
            line: line,
            innerLine: isSticker ? innerLineWidth(for: body.width) : 0,
            bodyCorner: corner,
            photoCorner: isSticker ? max(0, corner - line * 0.6) : corner
        )
    }

    /// 小窗整体剪影（预览 mask）：贴纸款 = 边框主体 + 外伸装饰；其余 = 圆角矩形
    func silhouettePath(in bounds: CGRect) -> CGPath {
        let g = frameLayout(in: bounds)
        let p = CGMutablePath()
        p.addPath(CGPath(roundedRect: g.body, cornerWidth: g.bodyCorner, cornerHeight: g.bodyCorner, transform: nil))
        if isSticker {
            for deco in decoPaths(in: bounds) { p.addPath(deco) }
        }
        return p
    }

    /// 贴纸装饰路径（锚定边框主体边缘向外伸出；左上原点）
    func decoPaths(in bounds: CGRect) -> [CGPath] {
        guard isSticker else { return [] }
        let b = frameLayout(in: bounds).body
        let w = b.width, h = b.height
        switch self {
        case .catEar:
            return [
                Self.earPath(origin: b.origin, w: w, mirrored: false),
                Self.earPath(origin: b.origin, w: w, mirrored: true),
            ]
        case .petal:
            let r = w * 0.125
            return [
                Self.circle(center: CGPoint(x: b.midX, y: b.minY - r * 0.15), radius: r),
                Self.circle(center: CGPoint(x: b.minX + w * 0.17, y: b.minY + r * 0.10), radius: r * 0.85),
                Self.circle(center: CGPoint(x: b.minX + w * 0.83, y: b.minY + r * 0.10), radius: r * 0.85),
                Self.circle(center: CGPoint(x: b.minX - r * 0.05, y: b.minY + h * 0.28), radius: r * 0.9),
                Self.circle(center: CGPoint(x: b.minX - r * 0.05, y: b.minY + h * 0.58), radius: r * 0.9),
                Self.circle(center: CGPoint(x: b.maxX + r * 0.05, y: b.minY + h * 0.28), radius: r * 0.9),
                Self.circle(center: CGPoint(x: b.maxX + r * 0.05, y: b.minY + h * 0.58), radius: r * 0.9),
                Self.circle(center: CGPoint(x: b.minX + w * 0.20, y: b.maxY), radius: r * 0.75),
                Self.circle(center: CGPoint(x: b.minX + w * 0.80, y: b.maxY), radius: r * 0.75),
            ]
        case .heart:
            let s = w * 0.38
            return [
                Self.heartPath(center: CGPoint(x: b.midX, y: b.minY - s * 0.10), size: s),
                Self.heartPath(center: CGPoint(x: b.minX + w * 0.10, y: b.minY + h * 0.98), size: s * 0.42),
                Self.heartPath(center: CGPoint(x: b.maxX - w * 0.10, y: b.minY + h * 0.98), size: s * 0.42),
            ]
        case .star:
            let r = w * 0.15
            return [
                Self.starPath(center: CGPoint(x: b.minX + w * 0.84, y: b.minY - r * 0.20), radius: r),
                Self.starPath(center: CGPoint(x: b.minX + w * 0.14, y: b.minY + r * 0.15), radius: r * 0.60),
                Self.starPath(center: CGPoint(x: b.minX + w * 0.96, y: b.minY + h * 0.70), radius: r * 0.50),
                Self.starPath(center: CGPoint(x: b.minX + w * 0.02, y: b.minY + h * 0.90), radius: r * 0.55),
            ]
        case .bubble:
            let r = w * 0.14
            return [
                Self.circle(center: CGPoint(x: b.minX + w * 0.88, y: b.minY - r * 0.10), radius: r),
                Self.circle(center: CGPoint(x: b.minX + w * 0.10, y: b.minY + r * 0.10), radius: r * 0.55),
                Self.circle(center: CGPoint(x: b.minX, y: b.minY + h * 0.50), radius: r * 0.65),
                Self.circle(center: CGPoint(x: b.minX + w * 0.06, y: b.minY + h * 0.96), radius: r * 0.50),
                Self.circle(center: CGPoint(x: b.minX + w * 0.95, y: b.minY + h * 0.92), radius: r * 0.60),
            ]
        default:
            return []
        }
    }

    private static func circle(center: CGPoint, radius r: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2), transform: nil)
    }

    private static func earPath(origin o: CGPoint, w: CGFloat, mirrored: Bool) -> CGPath {
        func p(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint {
            CGPoint(x: o.x + (mirrored ? 1 - fx : fx) * w, y: o.y + fy * w)
        }
        let path = CGMutablePath()
        path.move(to: p(0.03, 0.05))
        path.addQuadCurve(to: p(0.12, -0.24), control: p(0.05, -0.19))
        path.addQuadCurve(to: p(0.36, 0.04), control: p(0.28, -0.17))
        path.closeSubpath()
        return path
    }

    private static func heartPath(center: CGPoint, size s: CGFloat) -> CGPath {
        func pt(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint {
            CGPoint(x: center.x + (fx - 0.5) * s, y: center.y + (fy - 0.5) * s)
        }
        let p = CGMutablePath()
        p.move(to: pt(0.50, 0.90))
        p.addCurve(to: pt(0.04, 0.34), control1: pt(0.16, 0.70), control2: pt(0.04, 0.50))
        p.addCurve(to: pt(0.34, 0.06), control1: pt(0.04, 0.15), control2: pt(0.20, 0.06))
        p.addCurve(to: pt(0.50, 0.19), control1: pt(0.44, 0.06), control2: pt(0.48, 0.12))
        p.addCurve(to: pt(0.66, 0.06), control1: pt(0.52, 0.12), control2: pt(0.56, 0.06))
        p.addCurve(to: pt(0.96, 0.34), control1: pt(0.80, 0.06), control2: pt(0.96, 0.15))
        p.addCurve(to: pt(0.50, 0.90), control1: pt(0.96, 0.50), control2: pt(0.84, 0.70))
        p.closeSubpath()
        return p
    }

    private static func starPath(center: CGPoint, radius R: CGFloat) -> CGPath {
        let n = 5
        var verts: [CGPoint] = []
        for i in 0..<(n * 2) {
            let a = -CGFloat.pi / 2 + CGFloat(i) * .pi / CGFloat(n)
            let r = (i % 2 == 0) ? R : R * 0.5
            verts.append(CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a)))
        }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        let p = CGMutablePath()
        for i in 0..<verts.count {
            let v = verts[i]
            let prev = verts[(i - 1 + verts.count) % verts.count]
            let next = verts[(i + 1) % verts.count]
            let m1 = mid(prev, v), m2 = mid(v, next)
            if i == 0 { p.move(to: m1) } else { p.addLine(to: m1) }
            p.addQuadCurve(to: m2, control: v)
        }
        p.closeSubpath()
        return p
    }

    /// 左上原点坐标系下的矩形圆角路径（经典/无框/纯色/双线复用；贴纸款的矩形就是边框主体）
    func path(in rect: CGRect) -> CGPath {
        let r = min(rect.width, rect.height) * 0.08
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }
}

/// 相框描边配色。`original` = 各款式出厂默认色（统一白色），选其他色才覆盖。
enum PiPFrameColor: String, CaseIterable {
    case original, pink, yellow, blue, purple, mint, white, coral

    var uiColor: UIColor {
        switch self {
        case .original: return UIColor(red: 1.0, green: 0.62, blue: 0.77, alpha: 1)
        case .pink:   return UIColor(red: 1.0, green: 0.62, blue: 0.77, alpha: 1)
        case .yellow: return UIColor(red: 1.0, green: 0.82, blue: 0.30, alpha: 1)
        case .blue:   return UIColor(red: 0.50, green: 0.71, blue: 1.0, alpha: 1)
        case .purple: return UIColor(red: 0.69, green: 0.47, blue: 1.0, alpha: 1)
        case .mint:   return UIColor(red: 0.37, green: 0.90, blue: 0.69, alpha: 1)
        case .white:  return .white
        case .coral:  return UIColor(red: 1.0, green: 0.42, blue: 0.42, alpha: 1)
        }
    }
}

/// 贴纸相框的边框画：彩色边环 + 外伸装饰 + 白色内细线，中间镂空露出照片。
/// 预览（CALayer contents）、导出合片、面板缩略图三处共用同一绘制。
enum PiPFrameArt {
    /// 渲染透明底位图；上下文中按「左上原点」绘制后一次性产出
    static func renderImage(style: PiPFrameStyle, color: UIColor, size: CGSize, scale: CGFloat) -> CGImage? {
        let pw = Int((size.width * scale).rounded(.up))
        let ph = Int((size.height * scale).rounded(.up))
        guard pw > 0, ph > 0, let ctx = CGContext(
            data: nil, width: pw, height: ph,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // 位图上下文左下原点 → 翻到左上原点，与样式路径同向
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: scale, y: -scale)
        draw(in: ctx, style: style, color: color, bounds: CGRect(origin: .zero, size: size))
        return ctx.makeImage()
    }

    /// 在「左上原点」上下文中绘制边框（UIKit 渲染上下文与翻转后的位图上下文均可直接用）
    static func draw(in ctx: CGContext, style: PiPFrameStyle, color: UIColor, bounds: CGRect) {
        let g = style.frameLayout(in: bounds)
        ctx.saveGState()
        ctx.setFillColor(color.cgColor)
        ctx.addPath(CGPath(roundedRect: g.body, cornerWidth: g.bodyCorner, cornerHeight: g.bodyCorner, transform: nil))
        ctx.fillPath()
        for deco in style.decoPaths(in: bounds) {
            ctx.addPath(deco)
            ctx.fillPath()
        }
        // 照片区镂空
        ctx.setBlendMode(.clear)
        ctx.addPath(CGPath(roundedRect: g.photo, cornerWidth: g.photoCorner, cornerHeight: g.photoCorner, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
        // 白色内细线
        let inset = g.innerLine / 2
        let lineRect = g.photo.insetBy(dx: inset, dy: inset)
        guard lineRect.width > 0, lineRect.height > 0 else { return }
        let cr = max(0, g.photoCorner - inset)
        ctx.setStrokeColor(UIColor.white.cgColor)
        ctx.setLineWidth(g.innerLine)
        ctx.setLineJoin(.round)
        ctx.addPath(CGPath(roundedRect: lineRect, cornerWidth: cr, cornerHeight: cr, transform: nil))
        ctx.strokePath()
    }
}

// MARK: - Frame preview thumbnails

/// 相框 Tab 的缩略图：与风格缩略图同一张底图；贴纸款为彩色边环 + 装饰 + 白细线，照片完整。
@MainActor
final class FramePreviewStore: ObservableObject {
    @Published private(set) var images: [String: UIImage] = [:]

    func refreshIfNeeded() {
        guard images.isEmpty, let base = StylePreviewStore.makeBaseUIImage() else { return }
        for style in PiPFrameStyle.allCases {
            images[style.rawValue] = Self.thumbnail(for: style, base: base)
        }
    }

    private static func thumbnail(for style: PiPFrameStyle, base: UIImage) -> UIImage? {
        // 画布比例 = 真实小窗比例（贴纸款含装饰留白），面板按高度缩放显示
        let canvasW: CGFloat = 120
        let canvasH = style.frameHeight(forWidth: canvasW)
        let rect = CGRect(x: 0, y: 0, width: canvasW, height: canvasH)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 2
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { ctx in
            let cg = ctx.cgContext
            let g = style.frameLayout(in: rect)
            // 照片：贴纸款铺满照片区（零裁切），其余铺满整窗
            cg.saveGState()
            cg.addPath(CGPath(roundedRect: g.photo, cornerWidth: g.photoCorner, cornerHeight: g.photoCorner, transform: nil))
            cg.clip()
            let size = base.size
            if size.width > 0, size.height > 0 {
                let scale = max(g.photo.width / size.width, g.photo.height / size.height)
                let dw = size.width * scale, dh = size.height * scale
                base.draw(in: CGRect(x: g.photo.midX - dw / 2, y: g.photo.midY - dh / 2, width: dw, height: dh))
            }
            cg.restoreGState()
            if style.isSticker {
                PiPFrameArt.draw(in: cg, style: style, color: style.borderUIColor(.original), bounds: rect)
            } else {
                let line = style.borderLineWidth(for: canvasW)
                cg.setStrokeColor(style.borderUIColor(.original).cgColor)
                cg.setLineWidth(line)
                cg.setLineJoin(.round)
                cg.addPath(style.path(in: rect.insetBy(dx: line / 2, dy: line / 2)))
                cg.strokePath()
                if let inner = style.doubleLineInnerPath(in: rect) {
                    cg.setLineWidth(max(1.5, line * 0.5))
                    cg.addPath(inner)
                    cg.strokePath()
                }
            }
        }
    }
}

// MARK: - Style entry row (快门行上方的原生相机式轻入口)

/// 取景页快门行上方的一行轻入口：`原片 / 滤镜 / 美颜`。
/// - 原片：一键回到无风格并收起面板；
/// - 滤镜：开合底部风格面板（当前项黄色下划线）；
/// - 美颜：Pro 直接开关美颜，非 Pro 拉起 Paywall；
/// - 录制 / 倒计时 / 后处理中整行置灰锁定（同一段素材前后帧风格必须一致）。
struct StyleEntryRow: View {
    @ObservedObject var cameraManager: CameraManager
    @ObservedObject var purchaseManager: PurchaseManager
    let isLocked: Bool
    let isPanelOpen: Bool
    /// 美颜仅前置摄像头生效：单摄后置时隐藏该入口
    let showsBeauty: Bool
    let onToggleFilter: () -> Void
    let onPickOriginal: () -> Void
    let onLockedTap: () -> Void

    private var currentStyle: FilterStyle {
        FilterStyle(rawValue: cameraManager.filterStyleID) ?? .original
    }

    var body: some View {
        HStack(spacing: 26) {
            entry(L10n.styleGroupOriginal, active: currentStyle == .original, locked: false, action: onPickOriginal)
            entry(L10n.styleEntryFilter, active: isPanelOpen, locked: !purchaseManager.isPro, action: onToggleFilter)
            if showsBeauty {
                entry(L10n.beauty, active: cameraManager.beautyEnabled, locked: !purchaseManager.isPro, action: toggleBeauty)
            }
        }
        .opacity(isLocked ? 0.38 : 1)
        .allowsHitTesting(!isLocked)
    }

    private func toggleBeauty() {
        guard purchaseManager.isPro else {
            onLockedTap()
            return
        }
        cameraManager.beautyEnabled.toggle()
        cameraManager.syncBeautySettings()
    }

    private func entry(_ title: String, active: Bool, locked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                HStack(spacing: 3) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                    if locked && !active {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.proLockOrange)
                    }
                }
                .foregroundColor(active ? .yellow : .white.opacity(0.92))
                .shadow(color: .black.opacity(0.8), radius: 3)
                Capsule()
                    .fill(active ? Color.yellow : Color.clear)
                    .frame(width: 18, height: 3)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Style filter panel (底部滑出的风格面板)

/// 点「滤镜」滑出的底部面板：组 Tab + 组内真实渲染缩略图横滑，点选即时生效、预览不被遮。
/// 非 Pro：组 Tab 与缩略图带橙锁，点击拉起 Paywall；美颜精调仍在设置页。
struct StyleFilterPanel: View {
    @ObservedObject var cameraManager: CameraManager
    @ObservedObject var purchaseManager: PurchaseManager
    let onLockedTap: () -> Void

    @StateObject private var previews = StylePreviewStore()
    @StateObject private var framePreviews = FramePreviewStore()
    @State private var selectedGroup: FilterGroup = .apple
    @State private var showFrames = true

    private var currentStyle: FilterStyle {
        FilterStyle(rawValue: cameraManager.filterStyleID) ?? .original
    }

    private var currentFrame: PiPFrameStyle {
        PiPFrameStyle(rawValue: cameraManager.pipFrameID) ?? .classic
    }

    private var currentFrameColor: PiPFrameColor {
        PiPFrameColor(rawValue: cameraManager.pipFrameColorID) ?? .original
    }

    var body: some View {
        VStack(spacing: 10) {
            Capsule()
                .fill(Color.white.opacity(0.25))
                .frame(width: 44, height: 5)
            tabs
            if showFrames {
                frameCards
                if currentFrame.bakesFrame { colorRow }
            } else {
                thumbs
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.black.opacity(0.72)))
        .onAppear {
            selectedGroup = currentStyle.group
            showFrames = true
            previews.refreshIfNeeded(for: selectedGroup)
            framePreviews.refreshIfNeeded()
        }
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                framesTab
                ForEach(FilterGroup.allCases, id: \.self) { group in
                    tab(group)
                }
            }
            .padding(.horizontal, 18)
        }
    }

    private func tab(_ group: FilterGroup) -> some View {
        let isSelected = !showFrames && selectedGroup == group
        let isLockedItem = !group.isFree && !purchaseManager.isPro
        return Button(action: {
            showFrames = false
            selectedGroup = group
            previews.refreshIfNeeded(for: group)
        }) {
            HStack(spacing: 4) {
                Text(group.displayName)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(.white)
                if isLockedItem && !isSelected {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 8))
                        .foregroundColor(.proLockOrange)
                }
            }
            .padding(.horizontal, 15)
            .frame(height: 34)
            .background(isSelected ? AnyShapeStyle(Color.brandGradient) : AnyShapeStyle(Color.white.opacity(0.12)))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var framesTab: some View {
        Button(action: { showFrames = true }) {
            HStack(spacing: 4) {
                Text(L10n.styleGroupFrame)
                    .font(.system(size: 12.5, weight: showFrames ? .semibold : .regular))
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 15)
            .frame(height: 34)
            .background(showFrames ? AnyShapeStyle(Color.brandGradient) : AnyShapeStyle(Color.white.opacity(0.12)))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var frameCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 14) {
                ForEach(PiPFrameStyle.allCases, id: \.rawValue) { style in
                    frameCard(style)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 4)
        }
    }

    private func frameCard(_ style: PiPFrameStyle) -> some View {
        let isSelected = currentFrame == style
        let isLockedItem = !style.isFree && !purchaseManager.isPro
        // 图标放大：按高度缩放，宽度随真实小窗比例（竖幅）
        let iconHeight: CGFloat = isSelected ? 122 : 104
        return Button(action: {
            if isLockedItem {
                onLockedTap()
            } else {
                cameraManager.selectPipFrame(style)
            }
        }) {
            VStack(spacing: 5) {
                Group {
                    if let preview = framePreviews.images[style.rawValue] {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Rectangle().fill(Color.white.opacity(0.12))
                            .frame(width: 64, height: 104)
                    }
                }
                .frame(height: iconHeight)
                .padding(.horizontal, isSelected ? 10 : 8)
                .padding(.vertical, 6)
                .background(isSelected ? AnyShapeStyle(Color.brandGradient.opacity(0.28)) : AnyShapeStyle(Color.clear))
                .clipShape(RoundedRectangle(cornerRadius: isSelected ? 18 : 14, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if isLockedItem && !isSelected {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.proLockOrange)
                            .padding(3)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .padding(4)
                    }
                }
                Text(style.displayName)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? .white : .white.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .buttonStyle(.plain)
    }

    /// 色板不再单列 `original`（它只是各款式出厂默认色：猫耳白、其余粉，与粉色/白色完全同效）：
    /// 之前用紫色渐变圆点表示 original，但实际画出来是粉色，和第二个粉色圆点效果重复且视觉误导。
    private var paletteColors: [PiPFrameColor] {
        PiPFrameColor.allCases.filter { $0 != .original }
    }

    /// 当前选中的色点：original（默认白）高亮白色圆点。
    private func isColorSelected(_ color: PiPFrameColor) -> Bool {
        if currentFrameColor == color { return true }
        guard currentFrameColor == .original else { return false }
        return color == .white
    }

    private var colorRow: some View {
        HStack(spacing: 14) {
            ForEach(paletteColors, id: \.rawValue) { color in
                colorDot(color)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 2)
    }

    private func colorDot(_ color: PiPFrameColor) -> some View {
        let isSelected = isColorSelected(color)
        return Button(action: { cameraManager.selectPipFrameColor(color) }) {
            Circle()
                .fill(Color(color.uiColor))
                .frame(width: 24, height: 24)
                .overlay(
                    Circle().stroke(Color.white, lineWidth: isSelected ? 2.5 : 0)
                        .padding(-3.5)
                )
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private var thumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 12) {
                ForEach(selectedGroup.styles, id: \.rawValue) { style in
                    thumbCard(style)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 4)
        }
    }

    private func thumbCard(_ style: FilterStyle) -> some View {
        let isSelected = currentStyle == style
        let isLockedItem = !style.group.isFree && !purchaseManager.isPro
        let side: CGFloat = isSelected ? 64 : 52
        let corner: CGFloat = isSelected ? 16 : 13
        return Button(action: {
            if isLockedItem {
                onLockedTap()
            } else {
                cameraManager.selectFilterStyle(style)
            }
        }) {
            VStack(spacing: 5) {
                Group {
                    if let preview = previews.images[style.rawValue] {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle().fill(Color.white.opacity(0.12))
                    }
                }
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .stroke(isSelected ? AnyShapeStyle(Color.brandGradient) : AnyShapeStyle(Color.white.opacity(0.18)),
                                lineWidth: isSelected ? 2 : 1)
                )
                .overlay(alignment: .topTrailing) {
                    if isLockedItem && !isSelected {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.proLockOrange)
                            .padding(3)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .padding(3)
                    }
                }
                Text(style.displayName)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? .white : .white.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Preview rendering

/// 风格库卡片的预览图：取相册最新一张照片（无照片时用合成的天空→地面渐变底图），
/// 缩到 420px 宽后逐档跑 `FilterStyle.apply`，小尺寸 + 低频触发，成本可忽略。
@MainActor
final class StylePreviewStore: ObservableObject {
    @Published private(set) var images: [String: UIImage] = [:]

    private let context = CIContext()
    private var baseCI: CIImage?

    func refreshIfNeeded(for group: FilterGroup) {
        let missing = group.styles.filter { images[$0.rawValue] == nil }
        guard !missing.isEmpty else { return }
        if baseCI == nil {
            guard let base = Self.makeBaseUIImage() else { return }
            baseCI = CIImage(image: base)
        }
        guard let baseCI else { return }
        let context = self.context
        DispatchQueue.global(qos: .userInitiated).async {
            for style in missing {
                let output = style.apply(to: baseCI)
                guard let cg = context.createCGImage(output, from: output.extent) else { continue }
                let image = UIImage(cgImage: cg)
                Task { @MainActor in self.images[style.rawValue] = image }
            }
        }
    }

    fileprivate static func makeBaseUIImage() -> UIImage? {
        if let record = PhotoStorageManager.shared.photos.first,
           let photo = PhotoStorageManager.shared.getImage(for: record),
           let small = downscale(photo, maxDimension: 420) {
            return small
        }
        return syntheticBackdrop()
    }

    private static func downscale(_ image: UIImage, maxDimension: CGFloat) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let longSide = max(cg.width, cg.height)
        guard longSide > 0 else { return nil }
        let scale = min(1, maxDimension / CGFloat(longSide))
        let size = CGSize(width: CGFloat(cg.width) * scale, height: CGFloat(cg.height) * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// 兜底底图：竖向天空→草地渐变，冷暖分区足够暴露每档的色偏方向。
    private static func syntheticBackdrop() -> UIImage? {
        let size = CGSize(width: 300, height: 400)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let colors = [
                UIColor(red: 0.62, green: 0.71, blue: 0.85, alpha: 1).cgColor,
                UIColor(red: 0.91, green: 0.79, blue: 0.63, alpha: 1).cgColor,
                UIColor(red: 0.45, green: 0.50, blue: 0.38, alpha: 1).cgColor
            ]
            let gradient = CAGradientLayer()
            gradient.colors = colors
            gradient.locations = [0, 0.55, 1]
            gradient.frame = CGRect(origin: .zero, size: size)
            gradient.render(in: ctx.cgContext)
        }
    }
}

import SwiftUI
import AVFoundation

/// Wrapper view that isolates DualCameraPreviewView from unnecessary SwiftUI updates.
/// Only re-renders when `currentLayout` actually changes.
struct CameraPreviewWrapper: View, Equatable {
    @ObservedObject var cameraManager: CameraManager

    var body: some View {
        DualCameraPreviewView(
            cameraManager: cameraManager,
            layout: cameraManager.currentLayout,
            captureMode: cameraManager.captureMode
        )
    }

    static func == (lhs: CameraPreviewWrapper, rhs: CameraPreviewWrapper) -> Bool {
        lhs.cameraManager.currentLayout == rhs.cameraManager.currentLayout
            && lhs.cameraManager.captureMode == rhs.cameraManager.captureMode
    }
}

struct DualCameraPreviewView: UIViewRepresentable {
    var cameraManager: CameraManager
    var layout: RecordingLayout
    var captureMode: CaptureMode

    func makeUIView(context: Context) -> DualPreviewContainer {
        let container = DualPreviewContainer()
        container.backgroundColor = .black
        container.cameraManager = cameraManager

        // Store preview views only - actual camera startup deferred
        // until startCameraSession() is called after permissions confirmed
        cameraManager.preparePreviewViews(
            main: container.mainPreview,
            pip: container.pipPreview
        )

        return container
    }

    func updateUIView(_ uiView: DualPreviewContainer, context: Context) {
        // Keep preview view refs current (also restores after cleanUp)
        cameraManager.preparePreviewViews(main: uiView.mainPreview, pip: uiView.pipPreview)
        uiView.updateLayout(layout: layout, isSingleMode: captureMode == .single)
        cameraManager.updatePreviewFrames(
            mainPreviewView: uiView.mainPreview,
            pipPreviewView: uiView.pipPreview
        )
    }
}

class DualPreviewContainer: UIView {
    let mainPreview = UIView()
    let pipPreview = UIView()
    weak var cameraManager: CameraManager?

    private var currentLayout: RecordingLayout = .pictureInPicture
    private var isSingleMode = false
    private var pipCorner: PiPCorner = .topRight
    // 自由定位锚点（小窗中心相对容器 bounds 的比例）；拖拽实时写入，nil = 未移动过、按角落摆放。
    private var pipAnchorRatio: CGPoint?
    private let focusIndicator = UIView()
    private let pipBorderLayer = CAShapeLayer()
    private let pipInnerBorderLayer = CAShapeLayer()
    private let pipArtLayer = CALayer()
    private var pipArtCacheKey = ""
    private let watermarkLayer = CATextLayer()
    private var watermarkTimer: Timer?

    enum PiPCorner {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        setupNotificationObserver()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
        setupNotificationObserver()
    }

    deinit {
        stopWatermarkTimer()
        NotificationCenter.default.removeObserver(self)
    }

    private func setupNotificationObserver() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSettingsChanged),
            name: .cameraManagerSettingsChanged,
            object: nil
        )
    }

    @objc private func handleSettingsChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateWatermark()
            if !self.isSingleMode, self.currentLayout == .pictureInPicture {
                self.layoutPictureInPicture()
            }
        }
    }

    private func setupViews() {
        mainPreview.backgroundColor = .black
        mainPreview.clipsToBounds = true
        addSubview(mainPreview)

        pipPreview.backgroundColor = .clear
        pipPreview.clipsToBounds = true
        pipPreview.layer.cornerRadius = 8
        pipPreview.layer.borderWidth = 2
        pipPreview.layer.borderColor = UIColor.white.withAlphaComponent(0.6).cgColor
        addSubview(pipPreview)

        // 贴纸相框：彩色边环 + 外伸装饰 + 白色内细线（位图绘制，中间镂空露出视频）
        pipArtLayer.contentsGravity = .resize
        pipArtLayer.isHidden = true
        pipPreview.layer.addSublayer(pipArtLayer)

        // 异形相框描边：作为 pipPreview 子层跟随拖拽移动
        pipBorderLayer.fillColor = UIColor.clear.cgColor
        pipBorderLayer.isHidden = true
        pipPreview.layer.addSublayer(pipBorderLayer)
        pipInnerBorderLayer.fillColor = UIColor.clear.cgColor
        pipInnerBorderLayer.isHidden = true
        pipPreview.layer.addSublayer(pipInnerBorderLayer)

        // PiP gestures
        let panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePiPPan(_:)))
        pipPreview.addGestureRecognizer(panGesture)
        pipPreview.isUserInteractionEnabled = true

        let pipTapGesture = UITapGestureRecognizer(target: self, action: #selector(handlePiPTap(_:)))
        pipTapGesture.numberOfTapsRequired = 2
        pipPreview.addGestureRecognizer(pipTapGesture)

        // Tap to focus on main preview
        let focusTap = UITapGestureRecognizer(target: self, action: #selector(handleFocusTap(_:)))
        mainPreview.addGestureRecognizer(focusTap)
        mainPreview.isUserInteractionEnabled = true

        // Pinch to zoom on main preview
        let pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinchZoom(_:)))
        mainPreview.addGestureRecognizer(pinchGesture)

        // Focus indicator setup
        focusIndicator.frame = CGRect(x: 0, y: 0, width: 70, height: 70)
        focusIndicator.layer.borderWidth = 1.5
        focusIndicator.layer.borderColor = UIColor.yellow.cgColor
        focusIndicator.layer.cornerRadius = 3
        focusIndicator.backgroundColor = .clear
        focusIndicator.isHidden = true
        focusIndicator.isUserInteractionEnabled = false
        addSubview(focusIndicator)

        // Watermark layer setup
        let displayScale = traitCollection.displayScale
        watermarkLayer.contentsScale = displayScale > 0 ? displayScale : 2.0
        watermarkLayer.alignmentMode = .natural
        watermarkLayer.shadowColor = UIColor.black.cgColor
        watermarkLayer.shadowOffset = CGSize(width: 1, height: 1)
        watermarkLayer.shadowOpacity = 0.7
        watermarkLayer.shadowRadius = 2
        layer.addSublayer(watermarkLayer)
        watermarkLayer.isHidden = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateLayout(layout: currentLayout, isSingleMode: isSingleMode)
    }

    func updateLayout(layout: RecordingLayout, isSingleMode: Bool = false) {
        currentLayout = layout
        self.isSingleMode = isSingleMode

        if isSingleMode {
            layoutSingleCamera()
        } else {
            switch layout {
            case .pictureInPicture:
                layoutPictureInPicture()
            case .splitScreen:
                layoutSplitScreen()
            case .splitScreenVertical:
                layoutSplitScreenVertical()
            }
        }

        updateWatermark()
    }

    private func layoutSingleCamera() {
        mainPreview.frame = bounds
        mainPreview.layer.cornerRadius = 0
        pipPreview.layer.mask = nil
        pipBorderLayer.isHidden = true
        pipInnerBorderLayer.isHidden = true
        pipArtLayer.isHidden = true
        pipPreview.isHidden = true
    }

    // MARK: - Watermark

    private func buildWatermarkText(_ manager: CameraManager, includeDate: Bool = true) -> String {
        var displayText = ""
        if !manager.watermarkText.isEmpty {
            displayText = manager.watermarkText
        }
        if manager.showTimeWatermark {
            let formatter = DateFormatter()
            formatter.dateFormat = includeDate ? "yyyy-MM-dd HH:mm:ss" : "HH:mm:ss"
            if !displayText.isEmpty {
                displayText += " | "
            }
            displayText += formatter.string(from: Date())
        }
        return displayText
    }

    func updateWatermark() {
        guard let manager = cameraManager else { return }

        if manager.showWatermark {
            let displayText = buildWatermarkText(manager)
            let position = manager.watermarkPosition

            watermarkLayer.string = displayText
            watermarkLayer.fontSize = 14
            watermarkLayer.foregroundColor = UIColor.white.withAlphaComponent(0.8).cgColor

            // Calculate frame - closer to edges for better visual balance
            let textSize = estimateTextSize(displayText, fontSize: 14)
            let margin: CGFloat = 12  // Close to edge
            var frame: CGRect

            switch position {
            case .topLeft:
                frame = CGRect(x: margin, y: margin + safeAreaInsets.top + 20, width: textSize.width, height: textSize.height)
            case .topRight:
                frame = CGRect(x: bounds.width - textSize.width - margin, y: margin + safeAreaInsets.top + 20, width: textSize.width, height: textSize.height)
            case .bottomLeft:
                frame = CGRect(x: margin, y: bounds.height - textSize.height - margin - safeAreaInsets.bottom - 80, width: textSize.width, height: textSize.height)
            case .bottomRight:
                frame = CGRect(x: bounds.width - textSize.width - margin, y: bounds.height - textSize.height - margin - safeAreaInsets.bottom - 80, width: textSize.width, height: textSize.height)
            }

            watermarkLayer.frame = frame
            watermarkLayer.isHidden = false

            // Start time update timer if showing time
            if manager.showTimeWatermark {
                startWatermarkTimer()
            } else {
                stopWatermarkTimer()
            }
        } else {
            watermarkLayer.isHidden = true
            stopWatermarkTimer()
        }
    }

    private func startWatermarkTimer() {
        if let timer = watermarkTimer, timer.isValid { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateWatermarkTime()
        }
        watermarkTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopWatermarkTimer() {
        watermarkTimer?.invalidate()
        watermarkTimer = nil
    }

    private func updateWatermarkTime() {
        guard let manager = cameraManager, manager.showTimeWatermark else { return }
        watermarkLayer.string = buildWatermarkText(manager)
    }

    private func estimateTextSize(_ text: String, fontSize: CGFloat) -> CGSize {
        let font = UIFont.systemFont(ofSize: fontSize)
        let attributes = [NSAttributedString.Key.font: font]
        let size = (text as NSString).size(withAttributes: attributes)
        return CGSize(width: size.width + 16, height: size.height + 8)
    }

    private func layoutPictureInPicture() {
        mainPreview.frame = bounds
        mainPreview.layer.cornerRadius = 0

        let frameStyle = cameraManager?.effectivePipFrame ?? .classic
        let pipWidth: CGFloat = bounds.width * frameStyle.pipWidthRatio
        // 贴纸款整窗含装饰外伸；照片区保持 16:9 竖幅（脸部完整有空间）
        let pipHeight: CGFloat = frameStyle.frameHeight(forWidth: pipWidth)
        let padding: CGFloat = 16  // Keep close to edge

        let pipFrame: CGRect
        if let ratio = pipAnchorRatio, bounds.width > 0, bounds.height > 0 {
            let c = clampedPiPCenter(CGPoint(x: ratio.x * bounds.width, y: ratio.y * bounds.height))
            pipFrame = CGRect(x: c.x - pipWidth / 2, y: c.y - pipHeight / 2, width: pipWidth, height: pipHeight)
        } else {
            switch pipCorner {
            case .topRight:
                pipFrame = CGRect(
                    x: bounds.width - pipWidth - padding,
                    y: padding + safeAreaInsets.top + 84,  // 顶部控件带（模式开关 + 风格条）之下
                    width: pipWidth,
                    height: pipHeight
                )
            case .topLeft:
                pipFrame = CGRect(
                    x: padding,
                    y: padding + safeAreaInsets.top + 84,
                    width: pipWidth,
                    height: pipHeight
                )
            case .bottomRight:
                pipFrame = CGRect(
                    x: bounds.width - pipWidth - padding,
                    y: bounds.height - pipHeight - padding - safeAreaInsets.bottom - 80,  // 80px above bottom controls
                    width: pipWidth,
                    height: pipHeight
                )
            case .bottomLeft:
                pipFrame = CGRect(
                    x: padding,
                    y: bounds.height - pipHeight - padding - safeAreaInsets.bottom - 80,
                    width: pipWidth,
                    height: pipHeight
                )
            }
        }

        pipPreview.frame = pipFrame
        // 贴纸款视频层铺满照片区（比例 = 源比例，零裁切）；其余款式铺满整窗。
        // 会话挂载时视频层 frame 用的是挂载时 bounds，尺寸/款式变化后必须跟随，否则露出底色。
        let layout = frameStyle.frameLayout(in: CGRect(origin: .zero, size: pipFrame.size))
        let contentFrame = frameStyle.isSticker ? layout.photo : pipPreview.bounds
        for sub in pipPreview.layer.sublayers ?? []
        where sub !== pipBorderLayer && sub !== pipInnerBorderLayer && sub !== pipArtLayer {
            sub.frame = contentFrame
        }
        applyPiPFrame(frameStyle)
        pipPreview.isHidden = false
    }

    /// 按相框样式切换小窗外观：贴纸款走「剪影 mask + 边框位图层」，纯色/双线走描边层，经典/无框走圆角。
    private func applyPiPFrame(_ style: PiPFrameStyle) {
        let layer = pipPreview.layer
        let bounds = pipPreview.bounds
        if style.isSticker {
            layer.cornerRadius = 0
            layer.borderWidth = 0
            let mask = CAShapeLayer()
            mask.frame = bounds
            mask.path = style.silhouettePath(in: bounds)
            mask.fillColor = UIColor.black.cgColor
            layer.mask = mask

            let frameColor = cameraManager?.effectivePipFrameColor ?? .original
            let scale = max(traitCollection.displayScale, 1)
            let key = "\(style.rawValue)|\(frameColor.rawValue)|\(Int(bounds.width))x\(Int(bounds.height))@\(Int(scale))"
            if pipArtCacheKey != key {
                pipArtLayer.contents = PiPFrameArt.renderImage(
                    style: style, color: style.borderUIColor(frameColor), size: bounds.size, scale: scale
                )
                pipArtCacheKey = key
            }
            pipArtLayer.frame = bounds
            pipArtLayer.contentsScale = scale
            layer.addSublayer(pipArtLayer)  // 保证在视频层之上
            pipArtLayer.isHidden = false
            pipBorderLayer.isHidden = true
            pipBorderLayer.path = nil
            pipInnerBorderLayer.isHidden = true
            pipInnerBorderLayer.path = nil
        } else if style.bakesFrame {
            layer.mask = nil
            layer.cornerRadius = 0
            layer.borderWidth = 0
            pipArtLayer.isHidden = true
            pipArtLayer.contents = nil

            let bounds = pipPreview.bounds
            let mask = CAShapeLayer()
            mask.frame = bounds
            mask.path = style.silhouettePath(in: bounds)
            mask.fillColor = UIColor.black.cgColor
            layer.mask = mask

            let line = style.borderLineWidth(for: bounds.width)
            let strokeColor = style.borderUIColor(cameraManager?.effectivePipFrameColor ?? .original).cgColor
            // 会话重建会 removeAll sublayers，描边层可能被摘除，需重新挂载才能看到换色效果
            layer.addSublayer(pipBorderLayer)
            layer.addSublayer(pipInnerBorderLayer)
            pipBorderLayer.isHidden = false
            pipBorderLayer.frame = bounds
            pipBorderLayer.lineWidth = line
            pipBorderLayer.strokeColor = strokeColor
            pipBorderLayer.lineJoin = .round
            pipBorderLayer.path = style.path(in: bounds.insetBy(dx: line / 2, dy: line / 2))
            if let inner = style.doubleLineInnerPath(in: bounds) {
                pipInnerBorderLayer.isHidden = false
                pipInnerBorderLayer.frame = bounds
                pipInnerBorderLayer.lineWidth = max(1.5, line * 0.5)
                pipInnerBorderLayer.strokeColor = strokeColor
                pipInnerBorderLayer.lineJoin = .round
                pipInnerBorderLayer.path = inner
            } else {
                pipInnerBorderLayer.isHidden = true
                pipInnerBorderLayer.path = nil
            }
        } else {
            layer.mask = nil
            pipBorderLayer.isHidden = true
            pipBorderLayer.path = nil
            pipInnerBorderLayer.isHidden = true
            pipInnerBorderLayer.path = nil
            pipArtLayer.isHidden = true
            pipArtLayer.contents = nil
            layer.cornerRadius = 8
            layer.borderWidth = style == .classic ? 2 : 0
            layer.borderColor = UIColor.white.withAlphaComponent(0.6).cgColor
        }
    }

    private func layoutSplitScreen() {
        let halfWidth = bounds.width / 2
        let spacing: CGFloat = 4  // Increased from 2

        mainPreview.frame = CGRect(
            x: spacing / 2,
            y: 0,
            width: halfWidth - spacing / 2,
            height: bounds.height
        )
        mainPreview.layer.cornerRadius = 0

        pipPreview.frame = CGRect(
            x: halfWidth + spacing / 2,
            y: 0,
            width: halfWidth - spacing / 2,
            height: bounds.height
        )
        pipPreview.layer.cornerRadius = 0
        pipPreview.layer.borderWidth = 0
        pipPreview.layer.mask = nil
        pipBorderLayer.isHidden = true
        pipInnerBorderLayer.isHidden = true
        pipArtLayer.isHidden = true
        pipPreview.isHidden = false
    }

    private func layoutSplitScreenVertical() {
        let halfHeight = bounds.height / 2
        let spacing: CGFloat = 4  // Increased from 2

        // 与成片布局保持一致：人像在上半，主画面在下半。
        mainPreview.frame = CGRect(
            x: 0,
            y: halfHeight + spacing / 2,
            width: bounds.width,
            height: halfHeight - spacing / 2
        )
        mainPreview.layer.cornerRadius = 0

        pipPreview.frame = CGRect(
            x: 0,
            y: spacing / 2,
            width: bounds.width,
            height: halfHeight - spacing / 2
        )
        pipPreview.layer.cornerRadius = 0
        pipPreview.layer.borderWidth = 0
        pipPreview.layer.mask = nil
        pipBorderLayer.isHidden = true
        pipInnerBorderLayer.isHidden = true
        pipArtLayer.isHidden = true
        pipPreview.isHidden = false
    }

    @objc private func handleFocusTap(_ gesture: UITapGestureRecognizer) {
        let locationInMain = gesture.location(in: mainPreview)
        let size = mainPreview.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        // Convert to normalized device coordinates (0...1), flipped for camera
        let focusPoint = CGPoint(
            x: locationInMain.y / size.height,
            y: 1.0 - locationInMain.x / size.width
        )

        cameraManager?.focusAtPoint(focusPoint)
        showFocusIndicator(at: gesture.location(in: self))
    }

    @objc private func handlePinchZoom(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .changed:
            cameraManager?.zoom(factor: gesture.scale)
            gesture.scale = 1
        case .ended, .cancelled:
            cameraManager?.zoomEnd()
        default:
            break
        }
    }

    private func showFocusIndicator(at point: CGPoint) {
        focusIndicator.center = point
        focusIndicator.isHidden = false
        focusIndicator.alpha = 1.0
        focusIndicator.transform = CGAffineTransform(scaleX: 1.3, y: 1.3)

        UIView.animate(withDuration: 0.2, animations: {
            self.focusIndicator.transform = .identity
        }) { _ in
            UIView.animate(withDuration: 0.8, delay: 0.5, options: [], animations: {
                self.focusIndicator.alpha = 0
            }) { _ in
                self.focusIndicator.isHidden = true
            }
        }
    }

    @objc private func handlePiPPan(_ gesture: UIPanGestureRecognizer) {
        guard !isSingleMode, currentLayout == .pictureInPicture else { return }

        let translation = gesture.translation(in: self)

        switch gesture.state {
        case .changed:
            let moved = CGPoint(
                x: pipPreview.center.x + translation.x,
                y: pipPreview.center.y + translation.y
            )
            pipPreview.center = clampedPiPCenter(moved)
            updatePiPAnchorRatio()
            gesture.setTranslation(.zero, in: self)
        case .ended:
            updatePiPAnchorRatio()
            pipCorner = nearestCorner(to: pipPreview.center)
            syncPiPPosition()
        default:
            break
        }
    }

    @objc private func handlePiPTap(_ gesture: UITapGestureRecognizer) {
        guard !isSingleMode else { return }
        cycleCorner()
    }

    // 把中心点夹在可拖拽区内：左右贴边留 16，上避开控件带（safe top + 84），下避开底部按钮（safe bottom + 80）。
    private func clampedPiPCenter(_ center: CGPoint) -> CGPoint {
        let frameStyle = cameraManager?.effectivePipFrame ?? .classic
        let pipWidth = bounds.width * frameStyle.pipWidthRatio
        let pipHeight = frameStyle.frameHeight(forWidth: pipWidth)
        let padding: CGFloat = 16
        let minX = padding + pipWidth / 2
        let maxX = max(minX, bounds.width - padding - pipWidth / 2)
        let minY = padding + safeAreaInsets.top + 84 + pipHeight / 2
        let maxY = max(minY, bounds.height - padding - safeAreaInsets.bottom - 80 - pipHeight / 2)
        return CGPoint(x: min(max(center.x, minX), maxX), y: min(max(center.y, minY), maxY))
    }

    private func updatePiPAnchorRatio() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        pipAnchorRatio = CGPoint(x: pipPreview.center.x / bounds.width, y: pipPreview.center.y / bounds.height)
    }

    // 合成链路只认锚点：自由位与点按换角都折算成中心比例后同步。
    private func syncPiPPosition() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        cameraManager?.setPiPAnchor(CGPoint(x: pipPreview.center.x / bounds.width,
                                            y: pipPreview.center.y / bounds.height))
    }

    private func nearestCorner(to center: CGPoint) -> PiPCorner {
        if center.x < bounds.width / 2 {
            return center.y < bounds.height / 2 ? .topLeft : .bottomLeft
        }
        return center.y < bounds.height / 2 ? .topRight : .bottomRight
    }

    private func cycleCorner() {
        switch pipCorner {
        case .topRight: pipCorner = .bottomRight
        case .bottomRight: pipCorner = .bottomLeft
        case .bottomLeft: pipCorner = .topLeft
        case .topLeft: pipCorner = .topRight
        }

        pipAnchorRatio = nil
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.5) {
            self.layoutPictureInPicture()
        }
        syncPiPPosition()
    }
}

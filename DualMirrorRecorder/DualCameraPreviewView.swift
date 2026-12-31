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
    private let focusIndicator = UIView()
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
            self?.updateWatermark()
        }
    }

    private func setupViews() {
        mainPreview.backgroundColor = .black
        mainPreview.clipsToBounds = true
        addSubview(mainPreview)

        pipPreview.backgroundColor = .darkGray
        pipPreview.clipsToBounds = true
        pipPreview.layer.cornerRadius = 8
        pipPreview.layer.borderWidth = 2
        pipPreview.layer.borderColor = UIColor.white.withAlphaComponent(0.6).cgColor
        addSubview(pipPreview)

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

        let pipWidth: CGFloat = bounds.width * 0.3
        let pipHeight: CGFloat = pipWidth * (16.0 / 9.0)
        let padding: CGFloat = 16  // Keep close to edge

        let pipFrame: CGRect
        switch pipCorner {
        case .topRight:
            pipFrame = CGRect(
                x: bounds.width - pipWidth - padding,
                y: padding + safeAreaInsets.top + 20,  // Extra 20px below status bar
                width: pipWidth,
                height: pipHeight
            )
        case .topLeft:
            pipFrame = CGRect(
                x: padding,
                y: padding + safeAreaInsets.top + 20,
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

        pipPreview.frame = pipFrame
        pipPreview.layer.cornerRadius = 8
        pipPreview.layer.borderWidth = 2
        pipPreview.isHidden = false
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
            pipPreview.center = CGPoint(
                x: pipPreview.center.x + translation.x,
                y: pipPreview.center.y + translation.y
            )
            gesture.setTranslation(.zero, in: self)
        case .ended:
            snapToNearestCorner()
        default:
            break
        }
    }

    @objc private func handlePiPTap(_ gesture: UITapGestureRecognizer) {
        guard !isSingleMode else { return }
        cycleCorner()
    }

    private func snapToNearestCorner() {
        let center = pipPreview.center
        let midX = bounds.width / 2
        let midY = bounds.height / 2

        if center.x < midX {
            pipCorner = center.y < midY ? .topLeft : .bottomLeft
        } else {
            pipCorner = center.y < midY ? .topRight : .bottomRight
        }

        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.5) {
            self.layoutPictureInPicture()
        }
    }

    private func cycleCorner() {
        switch pipCorner {
        case .topRight: pipCorner = .bottomRight
        case .bottomRight: pipCorner = .bottomLeft
        case .bottomLeft: pipCorner = .topLeft
        case .topLeft: pipCorner = .topRight
        }

        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.5) {
            self.layoutPictureInPicture()
        }
    }
}

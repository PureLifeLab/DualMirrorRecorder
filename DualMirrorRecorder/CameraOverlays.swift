import SwiftUI
import CoreMotion

/// Rule-of-thirds grid drawn over the camera preview.
struct GridOverlay: View {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                let width = geo.size.width
                let height = geo.size.height
                for index in 1...2 {
                    let x = width * CGFloat(index) / 3
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: height))
                    let y = height * CGFloat(index) / 3
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: width, y: y))
                }
            }
            .stroke(Color.white.opacity(0.35), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
    }
}

/// Horizon reference line that turns yellow when the device is level.
struct LevelOverlay: View {
    let rollDegrees: Double

    var body: some View {
        GeometryReader { geo in
            let leveled = abs(rollDegrees) < 1.0
            let color = Color.yellow.opacity(leveled ? 0.95 : 0.65)
            let segment = min(80, geo.size.width * 0.22)
            HStack(spacing: 4) {
                Rectangle()
                    .fill(color)
                    .frame(width: segment, height: 1.5)
                Circle()
                    .fill(color)
                    .frame(width: 4, height: 4)
                Rectangle()
                    .fill(color)
                    .frame(width: segment, height: 1.5)
            }
            .rotationEffect(.degrees(rollDegrees))
            .position(x: geo.size.width / 2, y: geo.size.height * 0.45)
            .animation(.linear(duration: 0.08), value: rollDegrees)
        }
        .allowsHitTesting(false)
    }
}

/// Publishes device roll around the screen-normal axis using CoreMotion gravity.
final class LevelDetector: ObservableObject {
    @Published var rollDegrees: Double = 0
    private let motionManager = CMMotionManager()
    private var isRunning = false

    nonisolated static func rollDegrees(gravityX: Double, gravityY: Double) -> Double {
        guard gravityX.isFinite, gravityY.isFinite,
              abs(gravityX) + abs(gravityY) > 0.01 else { return 0 }
        return atan2(gravityX, -gravityY) * 180 / .pi
    }

    func start() {
        guard !isRunning, motionManager.isDeviceMotionAvailable else { return }
        isRunning = true
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] motion, _ in
            guard let gravity = motion?.gravity else { return }
            self?.rollDegrees = Self.rollDegrees(gravityX: gravity.x, gravityY: gravity.y)
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        motionManager.stopDeviceMotionUpdates()
    }

    deinit {
        motionManager.stopDeviceMotionUpdates()
    }
}

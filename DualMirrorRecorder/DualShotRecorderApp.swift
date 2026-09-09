import SwiftUI
import os.log

let startupLog = OSLog(subsystem: "com.miduo.DualMirrorRecorder", category: "Startup")

@main
struct DualMirrorRecorderApp: App {
    @StateObject private var purchaseManager = PurchaseManager.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(purchaseManager)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    // Re-check purchase status when app returns to foreground
                    // This catches promo code redemptions done via Settings
                    Task {
                        await purchaseManager.refreshPurchaseStatus()
                    }
                }
        }
    }
}
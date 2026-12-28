import Foundation
import StoreKit

// MARK: - Purchase Manager (StoreKit 2)

@MainActor
class PurchaseManager: ObservableObject {
    static let shared = PurchaseManager()

    nonisolated static let productID = "com.miduo.DualMirrorRecorder.pro.lifetime"

    // MARK: - Test-build direct unlock

    /// 测试版本点击「购买」即直接解锁 Pro，便于在测试包里验收全部 Pro 功能：
    /// - DEBUG 构建（Xcode 运行 / 模拟器）：恒为 true；
    /// - TestFlight 构建：通过内嵌 provisioning profile 里的 `beta-reports-active` 权限识别；
    /// - 开发签名包（Xcode / devicectl 直接装到真机）：内嵌描述文件带 `get-task-allow = true`；
    /// - App Store 正式版：无内嵌描述文件或两项权限均不具备，仍走真实 StoreKit 内购。
    nonisolated static let allowsTestUnlock: Bool = {
#if DEBUG
        return true
#else
        return isTestFlightBuild || isDevelopmentSignedBuild
#endif
    }()

    /// 内嵌 provisioning profile 的原文（CMS 内的 XML 明文可直接按 ISO Latin-1 读取）。
    /// App Store 分发的正式包不带 embedded.mobileprovision，返回 nil。
    private nonisolated static let embeddedProvisioningProfileText: String? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .isoLatin1)
    }()

    /// 是否为 TestFlight 分发包：App Store 分发的正式包不携带 embedded.mobileprovision，
    /// 只有 TestFlight 重签名包内嵌含 `beta-reports-active` 的 profile。
    nonisolated static let isTestFlightBuild: Bool = {
        embeddedProvisioningProfileText?.contains("beta-reports-active") ?? false
    }()

    /// 是否为开发签名包（Xcode / devicectl 直接装到真机）：development 描述文件带
    /// `get-task-allow = true`；App Store / Ad Hoc 分发描述文件中该项为 false。
    nonisolated static let isDevelopmentSignedBuild: Bool = {
        guard let text = embeddedProvisioningProfileText,
              let keyRange = text.range(of: "<key>get-task-allow</key>") else { return false }
        return text[keyRange.upperBound...].prefix(64).contains("<true/>")
    }()

    @Published var isPro: Bool = false
    @Published var product: Product?
    @Published var purchaseError: String?
    @Published var isLoading: Bool = false
    @Published var storeKitError: String?
    @Published var restoreSuccess: Bool = false
    /// Actual price paid (reflects promo code discount if applied)
    @Published var paidPrice: Decimal?
    @Published var paidCurrency: String?

    private var transactionListener: Task<Void, Never>?
    private var didSetup = false

    private init() {
#if DEBUG
        // 测试便利：启动参数 -resetPro 可把付费态清回免费态，便于反复验收付费墙。
        if ProcessInfo.processInfo.arguments.contains("-resetPro") {
            UserDefaults.standard.removeObject(forKey: "isPro")
        }
#endif
        // Check cached state immediately for fast UI.
        // StoreKit is NOT activated here on purpose: the first network access
        // makes iOS show the system "允许使用无线数据？" prompt. Activating at
        // launch would surface that prompt on top of the splash / first-run
        // onboarding, before the user shows any intent to pay.
        isPro = UserDefaults.standard.bool(forKey: "isPro")
    }

    // MARK: - Public API

    /// Activate StoreKit on demand. Call when the paywall is shown, or before a
    /// real purchase / restore. Safe to call multiple times.
    ///
    /// Deliberately lazy: StoreKit's product lookup and transaction queries open
    /// a network connection, which triggers the system wireless-data permission
    /// prompt on cellular devices. Keeping it out of app launch means first-run
    /// onboarding and the camera stay prompt-free; the prompt only appears once
    /// the user actually enters the paywall or buys/restores.
    func activateStoreKit() {
        guard !didSetup else { return }
        didSetup = true
        listenForTransactions()
        Task {
            await loadProduct()
            await checkPurchaseStatus()
        }
    }

    /// Verify purchase status from App Store receipt.
    /// Only `.verified` transactions are trusted — an `.unverified` result means
    /// signature validation FAILED (tampered receipt / jailbreak hook), not a
    /// "promo code". Granting Pro from it is both a security hole and a violation
    /// of App Review Guideline 3.1.1.
    ///
    /// This check only ever GRANTS access. It deliberately does not clear a
    /// previously cached entitlement: `currentEntitlements` can return an empty
    /// sequence on network/StoreKit failures, and clearing the cache there would
    /// wrongly downgrade a paying user. Revocation is handled explicitly by the
    /// transaction listener via `revocationDate`.
    func checkPurchaseStatus() async {
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.productID == Self.productID,
                  transaction.revocationDate == nil else { continue }
            grantPro(from: transaction)
            return
        }
    }

    /// Refresh purchase status — checks the latest transaction first, then falls
    /// back to the full entitlement check. Call when the app returns to foreground.
    ///
    /// No-op until StoreKit has been activated (paywall shown / purchase /
    /// restore), so a foreground notification at launch cannot touch the
    /// network and trigger the wireless-data prompt during onboarding.
    func refreshPurchaseStatus() async {
        guard didSetup else { return }
        if let latestResult = await Transaction.latest(for: Self.productID),
           case .verified(let transaction) = latestResult,
           transaction.revocationDate == nil {
            grantPro(from: transaction)
            return
        }
        await checkPurchaseStatus()
    }

    private func grantPro(from transaction: Transaction) {
        isPro = true
        paidPrice = transaction.price
        paidCurrency = transaction.currency?.identifier
        UserDefaults.standard.set(true, forKey: "isPro")
    }

    private func revokePro() {
        isPro = false
        paidPrice = nil
        paidCurrency = nil
        UserDefaults.standard.set(false, forKey: "isPro")
    }

    /// 测试版快捷解锁（仅 DEBUG / TestFlight 构建会进入）：不弹系统购买确认，
    /// 直接走与真实购买成功相同的 Pro 状态路径（isPro + 持久化缓存）。
    private func grantProForTestUnlock() {
        isPro = true
        paidPrice = nil
        paidCurrency = nil
        UserDefaults.standard.set(true, forKey: "isPro")
    }

    /// Initiate purchase
    func purchase() async {
        guard !isLoading else { return }

        // 测试版本（DEBUG / TestFlight）：点击「购买」直接解锁 Pro。
        // App Store 正式版 allowsTestUnlock 为 false，仍走下面的真实 StoreKit 内购。
        if Self.allowsTestUnlock {
            isLoading = true
            purchaseError = nil
            grantProForTestUnlock()
            isLoading = false
            return
        }

        // Real StoreKit purchase path only: activate on demand and make sure
        // the product is available even if purchase() is invoked off-paywall.
        activateStoreKit()
        if product == nil {
            await loadProduct()
        }
        guard let product = product else {
            purchaseError = L10n.productNotAvailable
            return
        }

        isLoading = true
        purchaseError = nil

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let transaction):
                    // Only a verified transaction grants access. grantPro never
                    // downgrades, so a later re-verify cannot undo this purchase.
                    grantPro(from: transaction)
                    await transaction.finish()
                    await checkPurchaseStatus()
                case .unverified(_, let error):
                    purchaseError = L10n.purchaseVerificationFailed(error.localizedDescription)
                }
            case .userCancelled:
                break
            case .pending:
                purchaseError = L10n.purchasePendingApproval
            @unknown default:
                break
            }
        } catch {
            purchaseError = L10n.purchaseFailed
        }

        isLoading = false
    }

    /// Restore purchases
    func restorePurchases() async {
        guard !isLoading else { return }
        // Restoring talks to the App Store, so activate StoreKit on demand.
        activateStoreKit()
        isLoading = true
        purchaseError = nil
        restoreSuccess = false
        defer { isLoading = false }

        do {
            try await AppStore.sync()
            await checkPurchaseStatus()
            if await hasVerifiedEntitlement() {
                restoreSuccess = true
            } else {
                purchaseError = L10n.noPreviousPurchaseFound
            }
        } catch {
            purchaseError = L10n.restoreFailed
        }
    }

    /// Fresh entitlement check from StoreKit — used to decide whether a restore
    /// actually found a purchase, rather than trusting the cached `isPro` flag.
    private func hasVerifiedEntitlement() async -> Bool {
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.productID == Self.productID,
                  transaction.revocationDate == nil else { continue }
            return true
        }
        return false
    }

    // MARK: - Private

    private func loadProduct(retryCount: Int = 2) async {
        do {
            let products = try await Product.products(for: [Self.productID])
            product = products.first
            if product == nil {
                if retryCount > 0 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    await loadProduct(retryCount: retryCount - 1)
                    return
                }
                storeKitError = L10n.storeKitConfigMissing
            } else {
                storeKitError = nil
            }
        } catch {
            if retryCount > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await loadProduct(retryCount: retryCount - 1)
                return
            }
            storeKitError = L10n.loadProductFailed(error.localizedDescription)
            print("Failed to load products: \(error)")
        }
    }

    private func listenForTransactions() {
        // Use a detached task so the listener is not bound to the MainActor.
        // All mutations funnel through the shared instance on the MainActor.
        transactionListener?.cancel()
        transactionListener = Task.detached {
            for await result in Transaction.updates {
                switch result {
                case .verified(let transaction):
                    // A refund is also ".verified" — honor revocationDate.
                    if transaction.productID == PurchaseManager.productID {
                        let revoked = transaction.revocationDate != nil
                        await MainActor.run {
                            if revoked {
                                PurchaseManager.shared.revokePro()
                            } else {
                                PurchaseManager.shared.grantPro(from: transaction)
                            }
                        }
                    }
                    // finish() only after state is updated, and only for our product.
                    if transaction.productID == PurchaseManager.productID {
                        await transaction.finish()
                        // Re-verify full entitlements after every relevant update.
                        await PurchaseManager.shared.refreshPurchaseStatus()
                    }
                case .unverified(let transaction, let error):
                    // Never grant access from an unverified transaction.
                    print("Ignoring unverified transaction: \(transaction.productID), error: \(error)")
                    if transaction.productID == PurchaseManager.productID {
                        await transaction.finish()
                    }
                }
            }
        }
    }
}

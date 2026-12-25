import Foundation
import StoreKit

// MARK: - Purchase Manager (StoreKit 2)

@MainActor
class PurchaseManager: ObservableObject {
    static let shared = PurchaseManager()

    nonisolated static let productID = "com.miduo.DualMirrorRecorder.pro.lifetime"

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
        // Check cached state immediately for fast UI
        isPro = UserDefaults.standard.bool(forKey: "isPro")
        setup()
    }

    // MARK: - Public API

    /// Call on app launch. Safe to call multiple times.
    func setup() {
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
    /// back to the full entitlement check. Call when the paywall appears or the
    /// app returns to foreground.
    func refreshPurchaseStatus() async {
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

    /// Initiate purchase
    func purchase() async {
        guard !isLoading else { return }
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

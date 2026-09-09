import Foundation
import StoreKit

// MARK: - Pro Feature Enum

enum ProFeature {
    case splitScreenLayout      // 分屏布局
    case resolution4K           // 4K/2.7K
    case fps60                  // 60FPS
    case codecH265              // H.265
    case bitrateSelection       // 码率选择
    case unlimitedDuration      // 无限时长
    case beauty                 // 美颜
    case naturalFilter          // 自然滤镜
    case customWatermark        // 自定义水印
    case noAppWatermark         // 去除应用水印
    case dualAspectRatio        // 双画幅输出
    case proSettings            // 专业设置（防抖/曝光/对焦/白平衡锁定）
    case customPresets          // 自定义预设
    case pauseResume            // 暂停恢复
    case exportShare            // 导出分享
}

// MARK: - Purchase Manager (StoreKit 2)

@MainActor
class PurchaseManager: ObservableObject {
    static let shared = PurchaseManager()

    static let productID = "com.miduo.DualMirrorRecorder.pro.lifetime"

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

    private init() {
        // Check cached state immediately for fast UI
        isPro = UserDefaults.standard.bool(forKey: "isPro")
        setup()
    }

    // MARK: - Public API

    /// Call on app launch
    func setup() {
        listenForTransactions()
        Task {
            await loadProduct()
            await checkPurchaseStatus()
        }
    }

    /// Verify purchase status from App Store receipt
    func checkPurchaseStatus() async {
        var hasPro = false
        for await result in Transaction.currentEntitlements {
            switch result {
            case .verified(let transaction):
                if transaction.productID == Self.productID {
                    hasPro = true
                    // Capture actual paid price (reflects promo code discount)
                    paidPrice = transaction.price
                    paidCurrency = transaction.currencyCode
                    break
                }
            case .unverified(let transaction, _):
                // Accept unverified promo code transactions as valid
                if transaction.productID == Self.productID {
                    hasPro = true
                    paidPrice = transaction.price
                    paidCurrency = transaction.currencyCode
                    break
                }
            }
        }
        isPro = hasPro
        UserDefaults.standard.set(hasPro, forKey: "isPro")
    }

    /// Refresh purchase status — checks both entitlements and latest transaction
    /// Call when paywall appears or app returns to foreground
    func refreshPurchaseStatus() async {
        // First try Transaction.latest for the product (most up-to-date)
        if let latestResult = await Transaction.latest(for: Self.productID) {
            switch latestResult {
            case .verified(let transaction):
                // Ensure transaction hasn't been revoked/refunded
                if transaction.revocationDate == nil {
                    isPro = true
                    paidPrice = transaction.price
                    paidCurrency = transaction.currencyCode
                    UserDefaults.standard.set(true, forKey: "isPro")
                    return
                }
            case .unverified(let transaction, _):
                // Accept unverified promo code transactions if not revoked
                if transaction.revocationDate == nil {
                    isPro = true
                    paidPrice = transaction.price
                    paidCurrency = transaction.currencyCode
                    UserDefaults.standard.set(true, forKey: "isPro")
                    return
                }
            }
        }
        // Fallback to full entitlement check
        await checkPurchaseStatus()
    }

    /// Initiate purchase
    func purchase() async {
        guard let product = product else {
            purchaseError = "Product not available"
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
                    // Update state BEFORE finishing to avoid losing transaction
                    isPro = true
                    UserDefaults.standard.set(true, forKey: "isPro")
                    await transaction.finish()
                    // Re-verify from App Store to ensure entitlement is recorded
                    await checkPurchaseStatus()
                case .unverified(_, let error):
                    purchaseError = "交易验证失败: \(error.localizedDescription)"
                }
            case .userCancelled:
                break
            case .pending:
                purchaseError = "购买等待审批中"
            @unknown default:
                break
            }
        } catch {
            purchaseError = error.localizedDescription
        }

        isLoading = false
    }

    /// Restore purchases
    func restorePurchases() async {
        isLoading = true
        purchaseError = nil
        restoreSuccess = false

        do {
            try await AppStore.sync()
            await checkPurchaseStatus()
            if isPro {
                restoreSuccess = true
            } else {
                purchaseError = "No previous purchase found"
            }
        } catch {
            purchaseError = error.localizedDescription
        }

        isLoading = false
    }

    // MARK: - Feature Check

    func isFeatureAvailable(_ feature: ProFeature) -> Bool {
        return isPro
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
                storeKitError = "无法加载商品，请检查 StoreKit 配置"
            } else {
                storeKitError = nil
            }
        } catch {
            if retryCount > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await loadProduct(retryCount: retryCount - 1)
                return
            }
            storeKitError = "加载商品失败: \(error.localizedDescription)"
            print("Failed to load products: \(error)")
        }
    }

    private func listenForTransactions() {
        transactionListener = Task.detached { [weak self] in
            for await result in Transaction.updates {
                switch result {
                case .verified(let transaction):
                    if transaction.productID == PurchaseManager.productID {
                        // IMPORTANT: Update state BEFORE calling finish()
                        await MainActor.run {
                            PurchaseManager.shared.isPro = true
                            PurchaseManager.shared.paidPrice = transaction.price
                            PurchaseManager.shared.paidCurrency = transaction.currencyCode
                            UserDefaults.standard.set(true, forKey: "isPro")
                        }
                    }
                    await transaction.finish()
                    // Re-verify full entitlements after every transaction update
                    await PurchaseManager.shared.refreshPurchaseStatus()
                case .unverified(let transaction, let error):
                    print("Unverified transaction: \(transaction.productID), error: \(error)")
                    // Accept unverified promo code transactions
                    if transaction.productID == PurchaseManager.productID {
                        await MainActor.run {
                            PurchaseManager.shared.isPro = true
                            PurchaseManager.shared.paidPrice = transaction.price
                            PurchaseManager.shared.paidCurrency = transaction.currencyCode
                            UserDefaults.standard.set(true, forKey: "isPro")
                        }
                    }
                    await transaction.finish()
                }
            }
            _ = self
        }
    }
}

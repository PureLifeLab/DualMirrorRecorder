import SwiftUI
import StoreKit

struct PaywallView: View {
    @ObservedObject private var purchaseManager = PurchaseManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ZStack {
                LinearGradient(
                    colors: [Color.black, Color(red: 0.1, green: 0.05, blue: 0.2)],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 20) {
                        promoBannerSection
                        valuePropsSection
                        priceCardSection
                        buttonsSection
                        trustSection
                        restoreSection
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 40)
                }

                if purchaseManager.isPro {
                    successOverlay
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.gray)
                            .font(.title3)
                    }
                }
            }
            .onAppear {
                Task { await purchaseManager.refreshPurchaseStatus() }
            }
        }
    }

    // MARK: - Promo Banner

    private var promoBannerSection: some View {
        Group {
            if let product = purchaseManager.product {
                let badge = priceBadge(for: product.price, currency: product.priceFormatStyle.currencyCode)
                VStack(spacing: 4) {
                    Text(badge.bannerTitle)
                        .font(.headline)
                        .fontWeight(.bold)
                        .foregroundColor(.white)
                    Text(badge.bannerSubtitle)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.85))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(LinearGradient(colors: badge.colors, startPoint: .leading, endPoint: .trailing))
                )
            }
        }
    }

    // MARK: - Value Propositions

    private var valuePropsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            valuePropRow(icon: "checkmark.seal.fill", color: .green,
                         title: L10n.vpUnlockTitle, subtitle: L10n.vpUnlockSubtitle)
            valuePropRow(icon: "arrow.up.circle.fill", color: .blue,
                         title: L10n.vpUpdatesTitle, subtitle: L10n.vpUpdatesSubtitle)
            valuePropRow(icon: "shield.lefthalf.filled", color: .purple,
                         title: L10n.vpNoAdsTitle, subtitle: L10n.vpNoAdsSubtitle)
            valuePropRow(icon: "person.3.fill", color: .orange,
                         title: L10n.vpFamilyTitle, subtitle: L10n.vpFamilySubtitle)
        }
        .padding(20)
        .background(Color.white.opacity(0.05))
        .cornerRadius(16)
    }

    private func valuePropRow(icon: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .foregroundColor(color)
                .font(.title3)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline).bold()
                    .foregroundColor(.white)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.gray)
            }
            Spacer()
        }
    }

    // MARK: - Price Card

    private var priceCardSection: some View {
        VStack(spacing: 12) {
            Text(L10n.priceCardTitle)
                .font(.title2).bold()
                .foregroundColor(.white)

            if let product = purchaseManager.product {
                let currency = product.priceFormatStyle.currencyCode
                let badge = priceBadge(for: product.price, currency: currency)

                // Strikethrough original price (only when discounted)
                if let refPrice = Self.referencePrices[currency],
                   product.price < Decimal(refPrice) {
                    HStack(spacing: 6) {
                        Text(L10n.priceOriginal)
                            .font(.caption)
                            .foregroundColor(.gray)
                        Text(formatPrice(Decimal(refPrice), currency: currency))
                            .font(.subheadline)
                            .foregroundColor(.gray)
                            .strikethrough(true, color: .gray)
                    }
                }

                // Current price (from StoreKit)
                Text(product.displayPrice)
                    .font(.system(size: 42, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                // Savings badge (only when discounted)
                if let refPrice = Self.referencePrices[currency],
                   product.price < Decimal(refPrice) {
                    let savings = Int((1.0 - Double(truncating: product.price as NSNumber) / refPrice) * 100)
                    HStack(spacing: 8) {
                        Text("\(L10n.priceSavePrefix) \(savings)%")
                            .font(.caption).bold()
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(LinearGradient(colors: badge.colors, startPoint: .leading, endPoint: .trailing))
                            )
                        Text("·")
                            .foregroundColor(.gray)
                        Text(L10n.priceLifetime)
                            .font(.caption)
                            .foregroundColor(.gray)
                    }
                } else {
                    Text(L10n.priceLifetime)
                        .font(.caption)
                        .foregroundColor(.gray)
                }
            } else {
                Text("--")
                    .font(.system(size: 42, weight: .bold))
                    .foregroundColor(.white)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 20)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Color.white.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(0.15), lineWidth: 1)
        )
    }

    // MARK: - Buttons

    private var buttonsSection: some View {
        VStack(spacing: 8) {
            Button(action: {
                Task { await purchaseManager.purchase() }
            }) {
                HStack {
                    if purchaseManager.isLoading {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    } else if purchaseManager.product == nil {
                        Text(L10n.loadingProduct)
                            .font(.headline)
                    } else {
                        Text(L10n.paywallUnlock)
                            .font(.headline)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    LinearGradient(colors: [.orange, .red], startPoint: .leading, endPoint: .trailing)
                )
                .foregroundColor(.white)
                .cornerRadius(14)
                .opacity(purchaseManager.product == nil ? 0.6 : 1.0)
            }
            .disabled(purchaseManager.isLoading || purchaseManager.product == nil)

            // Trust line
            Text(L10n.priceTrustLine)
                .font(.caption2)
                .foregroundColor(.gray)

            if let error = purchaseManager.purchaseError ?? purchaseManager.storeKitError {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
            }
        }
    }

    // MARK: - Trust Badges

    private var trustSection: some View {
        HStack(spacing: 24) {
            trustBadge(icon: "lock.shield.fill", text: L10n.trustSecure)
            trustBadge(icon: "applelogo", text: L10n.trustApple)
        }
        .padding(.top, 4)
    }

    private func trustBadge(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundColor(.gray)
            Text(text)
                .font(.caption2)
                .foregroundColor(.gray)
        }
    }

    // MARK: - Restore

    private var restoreSection: some View {
        Button(action: {
            Task { await purchaseManager.restorePurchases() }
        }) {
            Text(L10n.paywallRestore)
                .font(.footnote)
                .foregroundColor(.gray)
                .underline()
        }
        .disabled(purchaseManager.isLoading)
    }

    // MARK: - Price Badge

    private enum PriceBadge {
        case launchSale, activity, premium

        var bannerTitle: String {
            let zh = L10n.isChinese
            switch self {
            case .launchSale: return zh ? "🔥 首发特惠" : "🔥 Launch Special"
            case .activity:   return zh ? "⏰ 限时优惠" : "⏰ Limited Offer"
            case .premium:    return zh ? "✨ Pro 终身升级" : "✨ Pro Lifetime Upgrade"
            }
        }

        var bannerSubtitle: String {
            let zh = L10n.isChinese
            switch self {
            case .launchSale: return zh ? "Pro 终身升级 限时优惠中" : "Pro Lifetime Upgrade — Special Price"
            case .activity:   return zh ? "Pro 终身升级 专属折扣" : "Pro Lifetime Upgrade — Exclusive Discount"
            case .premium:    return zh ? "一次购买，永久使用全部功能" : "One purchase, permanent access to all features"
            }
        }

        var colors: [Color] {
            switch self {
            case .launchSale: return [.orange, .red]
            case .activity:   return [.orange, .pink]
            case .premium:    return [.yellow, .orange]
            }
        }
    }

    /// Approximate reference ("regular") prices per currency for $4.99 tier
    private static let referencePrices: [String: Double] = [
        "USD": 4.99, "CNY": 36, "EUR": 4.6, "GBP": 3.99,
        "JPY": 750, "KRW": 6700, "TWD": 160, "HKD": 39,
        "AUD": 7.7, "CAD": 6.9, "INR": 415, "BRL": 25,
        "MXN": 85, "SGD": 6.8, "CHF": 4.4, "SEK": 53,
        "NOK": 54, "DKK": 35, "NZD": 8.3, "THB": 180,
    ]

    /// Exchange rates relative to USD (for tier detection)
    private static let fxRates: [String: Double] = [
        "USD": 1.0, "CNY": 7.2, "EUR": 0.92, "GBP": 0.79,
        "JPY": 150, "KRW": 1350, "TWD": 32, "HKD": 7.8,
        "AUD": 1.53, "CAD": 1.37, "INR": 83, "BRL": 5.0,
        "MXN": 17, "SGD": 1.35, "CHF": 0.88, "SEK": 10.5,
        "NOK": 10.8, "DKK": 6.9, "NZD": 1.65, "THB": 36,
    ]

    private func priceBadge(for price: Decimal, currency: String) -> PriceBadge {
        let rate = Self.fxRates[currency] ?? 1.0
        let usdEquivalent = Double(truncating: price as NSNumber) / rate
        if usdEquivalent < 2.0 { return .launchSale }
        if usdEquivalent <= 3.0 { return .activity }
        return .premium
    }

    private func formatPrice(_ price: Decimal, currency: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        return formatter.string(from: price as NSDecimalNumber) ?? "\(price)"
    }

    // MARK: - Success Overlay

    private var successOverlay: some View {
        ZStack {
            Color.black.opacity(0.85)
                .ignoresSafeArea()

            VStack(spacing: 24) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 80))
                    .foregroundColor(.green)

                Text(L10n.paywallSuccessTitle)
                    .font(.title).bold()
                    .foregroundColor(.white)

                Text(L10n.paywallSuccessSubtitle)
                    .font(.subheadline)
                    .foregroundColor(.gray)
                    .multilineTextAlignment(.center)

                Button(action: { dismiss() }) {
                    Text(L10n.paywallSuccessButton)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color.green)
                        .foregroundColor(.white)
                        .cornerRadius(14)
                }
                .padding(.horizontal, 40)
                .padding(.top, 16)
            }
            .padding(.horizontal, 32)
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                dismiss()
            }
        }
    }
}

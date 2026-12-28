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
                        legalSection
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
                ToolbarItem(placement: .semanticTrailing) {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.gray)
                            .font(.title3)
                    }
                }
            }
            .onAppear {
                // Paywall is the first point where StoreKit is needed (live App
                // Store price, purchase, restore). Activating here — instead of
                // at app launch — keeps the wireless-data prompt out of the
                // splash / first-run onboarding.
                purchaseManager.activateStoreKit()
                Task { await purchaseManager.refreshPurchaseStatus() }
            }
        }
    }

    // MARK: - Promo Banner

    private var promoBannerSection: some View {
        Group {
            if purchaseManager.product != nil {
                VStack(spacing: 4) {
                    Text(PriceBadge.bannerTitle)
                        .font(.headline)
                        .fontWeight(.bold)
                        .foregroundColor(.white)
                    Text(PriceBadge.bannerSubtitle)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.85))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(LinearGradient(colors: PriceBadge.colors, startPoint: .leading, endPoint: .trailing))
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
                // Price comes straight from StoreKit. No strikethrough "original
                // price" or "save X%" badge: those were derived from hardcoded
                // fake reference prices and could misrepresent the real offer
                // (App Review Guideline 2.3.1 / 3.1.1).
                Text(product.displayPrice)
                    .font(.system(size: 42, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                Text(L10n.priceLifetime)
                    .font(.caption)
                    .foregroundColor(.gray)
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

    /// 测试版本（DEBUG / TestFlight）点击购买即直接解锁，不依赖 StoreKit 商品是否已加载。
    private var purchaseBlockedByMissingProduct: Bool {
        purchaseManager.product == nil && !PurchaseManager.allowsTestUnlock
    }

    private var buttonsSection: some View {
        VStack(spacing: 8) {
            Button(action: {
                Task { await purchaseManager.purchase() }
            }) {
                HStack {
                    if purchaseManager.isLoading {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    } else if purchaseBlockedByMissingProduct {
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
                .opacity(purchaseBlockedByMissingProduct ? 0.6 : 1.0)
            }
            .disabled(purchaseManager.isLoading || purchaseBlockedByMissingProduct)

            // Trust line
            Text(L10n.priceTrustLine)
                .font(.caption2)
                .foregroundColor(.gray)

            // 联网说明：加载价格、购买与恢复购买需联网，扣款由 App Store 完成
            Text(L10n.paywallNetworkNote)
                .font(.caption2)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)

            if let error = purchaseManager.purchaseError
                ?? (PurchaseManager.allowsTestUnlock ? nil : purchaseManager.storeKitError) {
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

    // MARK: - Legal Links

    /// Required legal links on the paywall (Guideline 3.1.2): privacy policy,
    /// terms of use (EULA) and support. No force-unwrap; if a URL is malformed
    /// the link is simply omitted.
    private var legalSection: some View {
        HStack(spacing: 16) {
            if let url = LegalLinks.privacyPolicy {
                Link(L10n.privacyPolicy, destination: url)
            }
            if let url = LegalLinks.termsOfUse {
                Link(L10n.termsOfUse, destination: url)
            }
            if let url = LegalLinks.support {
                Link(L10n.support, destination: url)
            }
        }
        .font(.caption2)
        .foregroundColor(.gray)
        .padding(.top, 4)
    }

    private enum LegalLinks {
        /// 隐私政策指向 EchoLinkLab 公开法务站，并跟随 App 当前语言，
        /// 避免用户点开只有英文的页面（映射逻辑见 AppLanguage.legalPage）。
        static var privacyPolicy: URL? { L10n.language.legalPage("privacy-policy") }

        static let termsOfUse = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")
        /// 支持入口必须是可达的联系渠道（Guideline 3.1.2），不能只是隐私政策页的副本。
        /// 这里复用隐私政策页公示的联系邮箱，用户在付费页可直接发邮件反馈问题。
        static let support = URL(string: "mailto:simplelife_privacy@126.com?subject=DualView%20Camera")
    }

    // MARK: - Price Badge

    /// Neutral, evergreen banner — no hardcoded "original price", exchange rates
    /// or fake discounts. The displayed price always comes from StoreKit.
    private enum PriceBadge {
        static var bannerTitle: String { L10n.proLifetimeBannerTitle }

        static var bannerSubtitle: String { L10n.proLifetimeBannerSubtitle }

        static var colors: [Color] { [.yellow, .orange] }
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

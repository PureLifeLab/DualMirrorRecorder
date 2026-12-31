import SwiftUI
import os.log

// MARK: - Onboarding state

/// 首次安装引导的持久化状态。全新安装后显示一次，用户点击「跳过」或完成最后一页后不再显示。
enum OnboardingState {
    static let completedKey = "hasCompletedOnboarding"

    /// 是否应展示引导页（全新安装 / 重置后为 true）。
    static func shouldShow(defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: completedKey)
    }

    /// 标记引导已完成（跳过或走完最后一页都会调用）。
    static func markCompleted(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completedKey)
    }

    /// 清除完成标记（仅用于调试 / 测试）。
    static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: completedKey)
    }

    // MARK: - Returning user detection

    /// 首次引导随 1.4.0 一起上线，这个时间点之前装机的设备属于老用户。
    /// 取 2026-12-28 00:00（UTC+8），即 1.4.0 送审当天。
    static let firstGuideReleaseDate = Date(timeIntervalSince1970: 1_798_387_200)

    /// 数据容器（Documents）的创建时间：升级会保留原容器，全新安装则是本次装机时间。
    static func currentInstallDate(fileManager: FileManager = .default) -> Date? {
        guard let url = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        return attributes?[.creationDate] as? Date
    }

    /// 是否是用过旧版本的老用户（应给一次性更新卡片，而不是三页首次引导）。
    static func looksLikeLegacyInstall(defaults: UserDefaults = .standard) -> Bool {
        looksLikeLegacyInstall(installedOn: currentInstallDate(), reference: firstGuideReleaseDate)
    }

    /// 纯判定，便于单测注入日期。读不到装机时间时按全新安装处理，
    /// 宁可展示引导，也不要把真正的新用户只留给更新卡片。
    static func looksLikeLegacyInstall(installedOn installDate: Date?, reference: Date) -> Bool {
        guard let installDate else { return false }
        return installDate < reference
    }
}

// MARK: - What's New state

/// 「本次更新」卡片的一次性展示状态。
///
/// 只在**升级后**出现：持久化记录用户已经看过的版本号，只要它与当前的
/// `CFBundleShortVersionString` 不一致就展示一次，一致就不再打扰。
/// 老用户从旧版本升级上来时还没有这条记录，因此同样会看到一次卡片。
/// 全新安装走 `OnboardingView`，引导完成时由 `RootView` 顺带写入当前版本号，
/// 不会出现「引导 + 更新卡片」连续两屏。
enum WhatsNewState {
    static let seenVersionKey = "seenWhatsNewVersion"

    /// 当前营销版本号，读取失败时返回空串。
    static var currentVersion: String {
        let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 是否应展示更新卡片。版本号为空（异常构建）时不展示。
    static func shouldShow(version: String = currentVersion, defaults: UserDefaults = .standard) -> Bool {
        let current = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return false }
        let seen = (defaults.string(forKey: seenVersionKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return seen != current
    }

    /// 记录用户已看过该版本。
    static func markSeen(version: String = currentVersion, defaults: UserDefaults = .standard) {
        let current = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return }
        defaults.set(current, forKey: seenVersionKey)
    }

    /// 清除记录（仅用于调试 / 测试）。
    static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: seenVersionKey)
    }
}

// MARK: - OnboardingView

/// 首次安装的三页轻量引导页。
///
/// 视觉延续 `SplashView` 的浅薰衣草品牌舞台（同色系背景、白色柔光、渐变图标底座、
/// 品牌墨色文字），淡出后进入深色相机界面。由 `RootView` 在启动画面淡出之后展示，
/// 展示期间 `splashActive` 保持为 true，因此首个系统权限弹窗会等到引导结束后才弹出。
struct OnboardingView: View {
    /// 用户点击「跳过」或最后一页「开始使用」时回调。
    var onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0
    @State private var ambient = false
    @State private var didFinish = false

    private let pageCount = 3

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        #if DEBUG
        if let initial = Self.debugInitialPage {
            _page = State(initialValue: initial)
        }
        #endif
    }

    // MARK: - DEBUG automation

    #if DEBUG
    private static var debugArguments: [String] { ProcessInfo.processInfo.arguments }

    /// `-onboardingInitialPage N`（0...2）：直接渲染指定页，便于逐页截图。
    private static var debugInitialPage: Int? {
        let args = debugArguments
        guard let flagIndex = args.firstIndex(of: "-onboardingInitialPage"),
              flagIndex + 1 < args.count,
              let value = Int(args[flagIndex + 1]) else { return nil }
        return min(max(value, 0), 2)
    }

    /// `-onboardingAuto`：按固定节奏自动走完三页并结束，便于验证
    /// 「引导结束 → 淡出 → 才弹出系统权限」的整条时序。
    private static var debugAutoWalkthrough: Bool {
        debugArguments.contains("-onboardingAuto")
    }

    private func scheduleDebugWalkthroughIfNeeded() {
        guard Self.debugAutoWalkthrough else { return }
        let steps: [(TimeInterval, () -> Void)] = [
            (1.8, { self.advance() }),
            (3.6, { self.advance() }),
            (5.4, { self.finish() })
        ]
        for (delay, action) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { action() }
        }
    }
    #endif

    // 与 SplashView / 启动画共用的品牌色板。
    private let stage = Color(red: 0.9568, green: 0.9451, blue: 1.0)
    private let brandInk = Color(red: 27.0 / 255.0, green: 28.0 / 255.0, blue: 68.0 / 255.0)
    private let accentStart = Color(red: 94.0 / 255.0, green: 114.0 / 255.0, blue: 1.0)
    private let accentEnd = Color(red: 176.0 / 255.0, green: 120.0 / 255.0, blue: 1.0)

    private var isLastPage: Bool { page >= pageCount - 1 }
    private var isChinese: Bool { L10n.isChinese }

    private struct GuidePage: Identifiable {
        let id: Int
        let symbol: String
        let title: String
        let body: String
    }

    private var pages: [GuidePage] {
        [
            GuidePage(
                id: 0,
                symbol: "camera.viewfinder",
                title: L10n.onboardingPage1Title,
                body: L10n.onboardingPage1Body
            ),
            GuidePage(
                id: 1,
                symbol: "wand.and.stars",
                title: L10n.onboardingPage2Title,
                body: L10n.onboardingPage2Body
            ),
            GuidePage(
                id: 2,
                symbol: "photo.on.rectangle.angled",
                title: L10n.onboardingPage3Title,
                body: L10n.onboardingPage3Body
            )
        ]
    }

    var body: some View {
        ZStack {
            background

            VStack(spacing: 0) {
                topBar

                TabView(selection: $page) {
                    ForEach(pages) { item in
                        pageContent(item)
                            .tag(item.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .dynamicTypeSize(.xSmall ... .xxLarge)

                bottomControls
            }
        }
        .onAppear {
            ambient = true
            os_log("[Onboarding] appear page=%{public}d", log: startupLog, type: .info, page)
            #if DEBUG
            scheduleDebugWalkthroughIfNeeded()
            #endif
        }
    }

    // MARK: - Background

    private var background: some View {
        ZStack {
            stage.ignoresSafeArea()

            // 图标后方的白色舞台光，呼应启动画。
            RadialGradient(
                colors: [Color.white.opacity(0.95), Color.white.opacity(0.0)],
                center: UnitPoint(x: 0.5, y: 0.36),
                startRadius: 0,
                endRadius: 280
            )
            .ignoresSafeArea()

            Circle()
                .fill(accentStart.opacity(0.16))
                .frame(width: 280, height: 280)
                .blur(radius: 70)
                .offset(x: -140, y: -270)
                .scaleEffect(reduceMotion ? 1 : (ambient ? 1.08 : 0.94))
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 4.5).repeatForever(autoreverses: true),
                    value: ambient
                )

            Circle()
                .fill(accentEnd.opacity(0.18))
                .frame(width: 300, height: 300)
                .blur(radius: 80)
                .offset(x: 150, y: 330)
                .scaleEffect(reduceMotion ? 1 : (ambient ? 0.94 : 1.08))
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 5.2).repeatForever(autoreverses: true),
                    value: ambient
                )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            Text(L10n.splashWordmark)
                .font(.system(size: isChinese ? 18 : 16, weight: .semibold))
                .foregroundColor(brandInk.opacity(0.78))
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 0)

            Button(action: finish) {
                Text(L10n.onboardingSkip)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(brandInk.opacity(0.55))
                    .padding(.horizontal, 12)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isLastPage ? 0 : 1)
            .disabled(isLastPage)
            .accessibilityHidden(isLastPage)
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
    }

    // MARK: - Page content

    private func pageContent(_ item: GuidePage) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 8)
            iconTile(item.symbol)
            Spacer().frame(height: 36)

            Text(item.title)
                .font(.system(size: isChinese ? 28 : 27, weight: .bold))
                .foregroundColor(brandInk)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 24)
                .accessibilityAddTraits(.isHeader)

            Spacer().frame(height: 14)

            Text(item.body)
                .font(.system(size: 17, weight: .regular))
                .foregroundColor(brandInk.opacity(0.62))
                .multilineTextAlignment(.center)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 30)

            Spacer(minLength: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 8)
    }

    private func iconTile(_ symbol: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 38, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [accentStart, accentEnd],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 136, height: 136)
                .shadow(color: accentStart.opacity(0.34), radius: 26, x: 0, y: 16)

            RoundedRectangle(cornerRadius: 38, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.38), Color.white.opacity(0.02)],
                        startPoint: .topLeading,
                        endPoint: .center
                    )
                )
                .frame(width: 136, height: 136)

            Image(systemName: symbol)
                .font(.system(size: 56, weight: .semibold))
                .foregroundColor(.white)
                .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 4)
        }
        .accessibilityHidden(true)
    }

    // MARK: - Bottom controls

    private var bottomControls: some View {
        VStack(spacing: 22) {
            pageDots

            Button(action: advance) {
                HStack(spacing: 8) {
                    Text(isLastPage ? L10n.onboardingStart : L10n.onboardingNext)
                        .font(.system(size: 17, weight: .semibold))

                    if isLastPage {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .bold))
                    } else {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 15, weight: .bold))
                            .flipsForRightToLeftLayoutDirection(true)
                    }
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(
                    LinearGradient(
                        colors: [accentStart, accentEnd],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .shadow(color: accentStart.opacity(0.32), radius: 16, x: 0, y: 10)
            }
            .buttonStyle(OnboardingPrimaryButtonStyle(reduceMotion: reduceMotion))
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var pageDots: some View {
        HStack(spacing: 8) {
            ForEach(0..<pageCount, id: \.self) { index in
                Capsule()
                    .fill(
                        index == page
                            ? AnyShapeStyle(
                                LinearGradient(
                                    colors: [accentStart, accentEnd],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            : AnyShapeStyle(brandInk.opacity(0.16))
                    )
                    .frame(width: index == page ? 22 : 7, height: 7)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: page)
        .accessibilityHidden(true)
    }

    // MARK: - Actions

    private func advance() {
        guard !isLastPage else {
            finish()
            return
        }
        let next = page + 1
        os_log("[Onboarding] advance -> page=%{public}d", log: startupLog, type: .info, next)
        if reduceMotion {
            page = next
        } else {
            withAnimation(.easeInOut(duration: 0.3)) {
                page = next
            }
        }
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        os_log("[Onboarding] finish", log: startupLog, type: .info)
        onFinish()
    }
}

// MARK: - Button style

private struct OnboardingPrimaryButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - WhatsNewView

/// 升级后展示一次的「本次更新」卡片。
///
/// 视觉延续 `SplashView` / `OnboardingView` 的浅薰衣草品牌舞台，把本版变化一次讲清：
/// 一页三段（单摄模式、拍照控件、构图辅助）+ 单个「知道了」按钮，不做翻页。
/// 由 `RootView` 在启动画面淡出之后展示，展示期间 `splashActive` 仍为 true，
/// 因此系统权限弹窗会等到卡片关闭后才出现。边距全部使用 leading/trailing，
/// 阿拉伯语等 RTL 语种会自动镜像。
struct WhatsNewView: View {
    /// 用户点击「知道了」时回调。
    var onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ambient = false
    @State private var revealed = false

    // 与 SplashView / OnboardingView 共用的品牌色板。
    private let stage = Color(red: 0.9568, green: 0.9451, blue: 1.0)
    private let brandInk = Color(red: 27.0 / 255.0, green: 28.0 / 255.0, blue: 68.0 / 255.0)
    private let accentStart = Color(red: 94.0 / 255.0, green: 114.0 / 255.0, blue: 1.0)
    private let accentEnd = Color(red: 176.0 / 255.0, green: 120.0 / 255.0, blue: 1.0)

    private var isChinese: Bool { L10n.isChinese }
    private var versionText: String { WhatsNewState.currentVersion }

    private struct Highlight: Identifiable {
        let id: Int
        let symbol: String
        let title: String
        let body: String
    }

    private var highlights: [Highlight] {
        [
            Highlight(
                id: 0,
                symbol: "camera.viewfinder",
                title: L10n.whatsNewSingleTitle,
                body: L10n.whatsNewSingleBody
            ),
            Highlight(
                id: 1,
                symbol: "camera.aperture",
                title: L10n.whatsNewCameraTitle,
                body: L10n.whatsNewCameraBody
            ),
            Highlight(
                id: 2,
                symbol: "grid",
                title: L10n.whatsNewAssistTitle,
                body: L10n.whatsNewAssistBody
            )
        ]
    }

    var body: some View {
        ZStack {
            background

            VStack(spacing: 0) {
                header

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        titleBlock

                        ForEach(highlights) { item in
                            highlightCard(item)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 10)
                    .padding(.bottom, 14)
                }

                actionButton
            }
        }
        .onAppear {
            ambient = true
            if reduceMotion {
                revealed = true
            } else {
                withAnimation(.easeOut(duration: 0.42)) {
                    revealed = true
                }
            }
            os_log("[WhatsNew] appear version=%{public}@", log: startupLog, type: .info, versionText)
        }
    }

    // MARK: - Background

    private var background: some View {
        ZStack {
            stage.ignoresSafeArea()

            RadialGradient(
                colors: [Color.white.opacity(0.92), Color.white.opacity(0.0)],
                center: UnitPoint(x: 0.5, y: 0.28),
                startRadius: 0,
                endRadius: 300
            )
            .ignoresSafeArea()

            Circle()
                .fill(accentStart.opacity(0.15))
                .frame(width: 280, height: 280)
                .blur(radius: 70)
                .offset(x: -140, y: -300)
                .scaleEffect(reduceMotion ? 1 : (ambient ? 1.08 : 0.94))
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 4.5).repeatForever(autoreverses: true),
                    value: ambient
                )

            Circle()
                .fill(accentEnd.opacity(0.17))
                .frame(width: 300, height: 300)
                .blur(radius: 80)
                .offset(x: 150, y: 300)
                .scaleEffect(reduceMotion ? 1 : (ambient ? 0.94 : 1.08))
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 5.2).repeatForever(autoreverses: true),
                    value: ambient
                )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Text(L10n.splashWordmark)
                .font(.system(size: isChinese ? 18 : 16, weight: .semibold))
                .foregroundColor(brandInk.opacity(0.78))
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 0)

            if !versionText.isEmpty {
                Text(versionText)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(brandInk.opacity(0.60))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(brandInk.opacity(0.07)))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .opacity(revealed ? 1 : 0)
    }

    // MARK: - Title

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accentStart, accentEnd],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 78, height: 78)
                    .shadow(color: accentStart.opacity(0.30), radius: 18, x: 0, y: 12)

                Image(systemName: "sparkles")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundColor(.white)
                    .shadow(color: Color.black.opacity(0.12), radius: 5, x: 0, y: 3)
            }
            .accessibilityHidden(true)

            Text(L10n.whatsNewTitle)
                .font(.system(size: isChinese ? 29 : 27, weight: .bold))
                .foregroundColor(brandInk)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .opacity(revealed ? 1 : 0)
        .offset(y: revealed ? 0 : 12)
    }

    // MARK: - Highlight card

    private func highlightCard(_ item: Highlight) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accentStart, accentEnd],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 44, height: 44)
                    .shadow(color: accentStart.opacity(0.26), radius: 10, x: 0, y: 6)

                Image(systemName: item.symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(.white)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(brandInk)
                    .fixedSize(horizontal: false, vertical: true)

                Text(item.body)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(brandInk.opacity(0.62))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.white.opacity(0.60))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.75), lineWidth: 1)
        )
        .opacity(revealed ? 1 : 0)
        .offset(y: revealed ? 0 : 14)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Action

    private var actionButton: some View {
        Button(action: finish) {
            Text(L10n.whatsNewAction)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(
                    LinearGradient(
                        colors: [accentStart, accentEnd],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .shadow(color: accentStart.opacity(0.32), radius: 16, x: 0, y: 10)
        }
        .buttonStyle(OnboardingPrimaryButtonStyle(reduceMotion: reduceMotion))
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private func finish() {
        os_log("[WhatsNew] dismiss", log: startupLog, type: .info)
        onFinish()
    }
}

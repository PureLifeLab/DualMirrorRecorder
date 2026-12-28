import SwiftUI

// MARK: - Splash environment

private struct SplashActiveKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// `true` while the splash overlay is still covering `ContentView`.
    /// Used to hold back the first system permission prompt until the
    /// splash has finished fading out.
    var splashActive: Bool {
        get { self[SplashActiveKey.self] }
        set { self[SplashActiveKey.self] = newValue }
    }
}

// MARK: - RootView

/// Root container that shows the SwiftUI splash on top of the camera UI.
///
/// The system launch screen (`LaunchScreen.storyboard`) already renders the
/// full-bleed `LaunchArtwork` image. `SplashView` starts from that exact same
/// artwork, animates the localized copy on top, then cross-fades into the
/// camera `ContentView`, which is kept alive underneath the whole time so the
/// camera session starts initializing while the splash is still visible.
struct RootView: View {
    @State private var showSplash: Bool
    @State private var splashActive: Bool
    @State private var showOnboarding: Bool
    @State private var pendingOnboarding: Bool
    @State private var showWhatsNew: Bool
    @State private var pendingWhatsNew: Bool
    @State private var didScheduleDismiss = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Debug-only launch arguments (empty in release builds).
    private static var debugArguments: [String] {
#if DEBUG
        return ProcessInfo.processInfo.arguments
#else
        return []
#endif
    }

    /// Debug-only switches that drive the camera UI directly
    /// (simulator screenshots / on-device photo automation).
    private static var debugSkipSplash: Bool {
#if DEBUG
        let args = debugArguments
        if args.contains("-splashHold") { return false }
        return args.contains("-uiPreview")
            || args.contains("-uiPreviewGallery")
            || args.contains("-uiPreviewOnboarding")
            || args.contains("-uiPreviewWhatsNew")
            || args.contains("-autoSnapPhoto")
            || args.contains("-autoGalleryAfterSnap")
#else
        return false
#endif
    }

    /// Debug-only switch that keeps the splash on screen for screenshots.
    private static var debugHoldSplash: Bool {
#if DEBUG
        return debugArguments.contains("-splashHold")
#else
        return false
#endif
    }

    /// Debug-only switch that forces the first-launch guide to show
    /// (skipping the splash and bypassing the persisted completion flag).
    private static var debugForceOnboarding: Bool {
#if DEBUG
        return debugArguments.contains("-uiPreviewOnboarding")
#else
        return false
#endif
    }

    /// Debug-only switch that forces the "what's new" card to show
    /// (skipping the splash and the persisted version check). It also
    /// suppresses the first-launch guide so screenshots stay isolated.
    private static var debugForceWhatsNew: Bool {
#if DEBUG
        return debugArguments.contains("-uiPreviewWhatsNew")
#else
        return false
#endif
    }

    /// Automation-style preview arguments jump straight into the camera UI,
    /// so they must never be blocked by the first-launch guide, even on a
    /// clean install.
    private static var debugSkipsOnboarding: Bool {
#if DEBUG
        let args = debugArguments
        return args.contains("-uiPreview")
            || args.contains("-uiPreviewGallery")
            || args.contains("-autoSnapPhoto")
            || args.contains("-autoGalleryAfterSnap")
#else
        return false
#endif
    }

    init() {
#if DEBUG
        if Self.debugArguments.contains("-resetOnboarding") {
            OnboardingState.reset()
        }
        if Self.debugArguments.contains("-resetWhatsNew") {
            WhatsNewState.reset()
        }
#endif
        let skip = Self.debugSkipSplash
        let forceGuide = Self.debugForceOnboarding
        let forceWhatsNew = Self.debugForceWhatsNew
        // Devices that already ran an older build keep their data container, so
        // an install date before the guide shipped means a returning user. Those
        // users get the single "what's new" card instead of a replayed tour.
        let isReturningUser = OnboardingState.looksLikeLegacyInstall()
        // A forced "what's new" screenshot must stand on its own, so it takes
        // precedence over the first-launch guide.
        let needsGuide = !forceWhatsNew
            && (forceGuide
                || (!Self.debugSkipsOnboarding
                    && OnboardingState.shouldShow()
                    && !isReturningUser))
        // Upgraders (and installs of this build that have not been launched
        // yet) get the one-shot update card instead.
        let needsWhatsNew = !needsGuide
            && (forceWhatsNew || (!Self.debugSkipsOnboarding && WhatsNewState.shouldShow()))
        let needsOverlay = needsGuide || needsWhatsNew

        let showGuideNow = skip && needsGuide
        let queueGuide = !skip && needsGuide
        let showWhatsNewNow = skip && needsWhatsNew
        let queueWhatsNew = !skip && needsWhatsNew

        _showSplash = State(initialValue: !skip)
        _splashActive = State(initialValue: !skip || needsOverlay)
        _showOnboarding = State(initialValue: showGuideNow)
        _pendingOnboarding = State(initialValue: queueGuide)
        _showWhatsNew = State(initialValue: showWhatsNewNow)
        _pendingWhatsNew = State(initialValue: queueWhatsNew)
    }

    var body: some View {
        ZStack {
            ContentView()
                .environment(\.splashActive, splashActive)

            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(1)
            }

            if showOnboarding {
                OnboardingView(onFinish: finishOnboarding)
                    .transition(.opacity)
                    .zIndex(2)
            }

            if showWhatsNew {
                WhatsNewView(onFinish: finishWhatsNew)
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        // Light status bar content while the light artwork / guide is visible,
        // dark (white status bar text) once the camera UI takes over.
        .preferredColorScheme((showSplash || showOnboarding || showWhatsNew) ? .light : .dark)
        .onAppear(perform: scheduleDismiss)
    }

    private func scheduleDismiss() {
        guard showSplash, !Self.debugHoldSplash, !didScheduleDismiss else { return }
        didScheduleDismiss = true

        let hold: TimeInterval = reduceMotion ? 1.1 : 1.3
        let fade: TimeInterval = reduceMotion ? 0.3 : 0.5

        DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
            withAnimation(.easeInOut(duration: fade)) {
                showSplash = false
            }
            // Release the camera UI (and any pending permission prompt) only
            // after the splash — and the first-launch guide or the "what's new"
            // card, when queued — has fully faded out.
            DispatchQueue.main.asyncAfter(deadline: .now() + fade) {
                if pendingOnboarding {
                    pendingOnboarding = false
                    withAnimation(.easeInOut(duration: reduceMotion ? 0.15 : 0.35)) {
                        showOnboarding = true
                    }
                } else if pendingWhatsNew {
                    pendingWhatsNew = false
                    withAnimation(.easeInOut(duration: reduceMotion ? 0.15 : 0.35)) {
                        showWhatsNew = true
                    }
                } else if !showOnboarding && !showWhatsNew {
                    splashActive = false
                }
            }
        }
    }

    /// Called when the user taps Skip or finishes the last guide page.
    private func finishOnboarding() {
        guard showOnboarding else { return }
        OnboardingState.markCompleted()
        // A fresh install has now been introduced to the app; remember this
        // version so the update card only appears on a real upgrade.
        WhatsNewState.markSeen()
        let fade: TimeInterval = reduceMotion ? 0.15 : 0.35
        withAnimation(.easeInOut(duration: fade)) {
            showOnboarding = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + fade) {
            releaseOverlayIfNeeded()
        }
    }

    /// Called when the user taps the "got it" button on the update card.
    private func finishWhatsNew() {
        guard showWhatsNew else { return }
        WhatsNewState.markSeen()
        let fade: TimeInterval = reduceMotion ? 0.15 : 0.35
        withAnimation(.easeInOut(duration: fade)) {
            showWhatsNew = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + fade) {
            releaseOverlayIfNeeded()
        }
    }

    /// Lets the camera UI (and its first permission prompt) run once every
    /// launch overlay is gone.
    private func releaseOverlayIfNeeded() {
        if !showSplash, !showOnboarding, !showWhatsNew,
           !pendingOnboarding, !pendingWhatsNew {
            splashActive = false
        }
    }
}

// MARK: - SplashView

/// Full-screen launch splash drawn on the same 430 x 932 pt design canvas as
/// the `LaunchScreen.storyboard` artwork, so the hand-off from the system
/// launch screen is seamless. Everything here is vector/effect only: the
/// artwork itself (stage, 3D balls, icon, light arcs) is shared.
struct SplashView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Design canvas shared with the launch artwork (430 x 932 pt, rendered @3x).
    private let canvas = CGSize(width: 430, height: 932)
    private let iconCenter = CGPoint(x: 215, y: 350)

    // Palette taken from the artwork / HTML preview.
    private let brandInk = Color(red: 27.0 / 255.0, green: 28.0 / 255.0, blue: 68.0 / 255.0)
    private let accentStart = Color(red: 94.0 / 255.0, green: 114.0 / 255.0, blue: 1.0)
    private let accentEnd = Color(red: 176.0 / 255.0, green: 120.0 / 255.0, blue: 1.0)

    // Animation state
    @State private var revealed = false
    @State private var glowPulsing = false
    @State private var burst: CGFloat = 0
    @State private var motesDrifting = false
    @State private var sweepProgress: CGFloat = -1
    @State private var didStart = false

    var body: some View {
        GeometryReader { geo in
            let scale = max(geo.size.width / canvas.width, geo.size.height / canvas.height)
            ZStack {
                Image("LaunchArtwork")
                    .resizable()
                    .scaledToFill()
                    .frame(width: canvas.width, height: canvas.height)
                    .clipped()
                    .accessibilityHidden(true)

                glowLayer
                burstLayer
                motesLayer
                textLayer
                sweepLayer
            }
            .frame(width: canvas.width, height: canvas.height)
            .compositingGroup()
            .scaleEffect(scale)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .ignoresSafeArea()
        .background(Color(red: 0.9568, green: 0.9451, blue: 1.0))
        .onAppear(perform: start)
    }

    // MARK: - Decorative layers

    /// Breathing halo around the app icon. The inner 37% is clear so the
    /// icon itself is never washed out; the glow starts at the icon rim
    /// (56 pt of a 150 pt radius).
    private var glowLayer: some View {
        RadialGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: .clear, location: 0.37),
                .init(color: Color.white.opacity(0.75), location: 0.50),
                .init(color: Color(red: 0.70, green: 0.78, blue: 1.0).opacity(0.45), location: 0.66),
                .init(color: accentEnd.opacity(0.18), location: 0.84),
                .init(color: .clear, location: 1.0)
            ],
            center: .center,
            startRadius: 0,
            endRadius: 150
        )
        .frame(width: 300, height: 300)
        .scaleEffect(reduceMotion ? 1.0 : (glowPulsing ? 1.10 : 0.94))
        .opacity(reduceMotion ? 0.7 : (glowPulsing ? 1.0 : 0.55))
        .blendMode(.plusLighter)
        .position(iconCenter)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Two expanding light rings released from the icon on launch.
    private var burstLayer: some View {
        ZStack {
            burstRing(delay: 0.0)
            burstRing(delay: 0.16)
        }
        .offset(y: iconCenter.y - canvas.height / 2)
        .opacity(reduceMotion ? 0 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func burstRing(delay: CGFloat) -> some View {
        let p = min(max((burst - delay) / (1 - delay), 0), 1)
        let diameter = 118 + 322 * p
        let fadeIn = min(p / 0.06, 1)
        return Circle()
            .stroke(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.95),
                        Color(red: 0.68, green: 0.74, blue: 1.0).opacity(0.80),
                        Color(red: 1.0, green: 0.68, blue: 0.88).opacity(0.65),
                        Color.white.opacity(0.35)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1.4
            )
            .frame(width: diameter, height: diameter)
            .blur(radius: 0.5)
            .opacity(Double(fadeIn * (1 - p)) * 0.6)
    }

    private struct Mote {
        let x: CGFloat
        let y: CGFloat
        let size: CGFloat
        let drift: CGFloat
        let delay: Double
    }

    /// Small twinkling light motes floating up around the icon.
    private static let motes: [Mote] = [
        Mote(x: 104, y: 262, size: 7, drift: -14, delay: 0.00),
        Mote(x: 326, y: 238, size: 5, drift: -10, delay: 0.22),
        Mote(x: 344, y: 408, size: 6, drift: -12, delay: 0.40),
        Mote(x: 84, y: 414, size: 5, drift: -9, delay: 0.55),
        Mote(x: 270, y: 192, size: 4, drift: -12, delay: 0.70),
        Mote(x: 150, y: 210, size: 4, drift: -8, delay: 0.85)
    ]

    private var motesLayer: some View {
        ZStack {
            if !reduceMotion {
                ForEach(Array(Self.motes.enumerated()), id: \.offset) { _, mote in
                    Circle()
                        .fill(Color.white)
                        .frame(width: mote.size, height: mote.size)
                        .shadow(color: Color.white.opacity(0.9), radius: mote.size)
                        .shadow(color: Color(red: 0.72, green: 0.80, blue: 1.0).opacity(0.85), radius: mote.size * 1.8)
                        .position(x: mote.x, y: mote.y + (motesDrifting ? mote.drift : 0))
                        .opacity(motesDrifting ? 1.0 : 0.0)
                        .animation(
                            revealed
                                ? .easeInOut(duration: 1.05).repeatForever(autoreverses: true).delay(mote.delay)
                                : nil,
                            value: motesDrifting
                        )
                }
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Diagonal light sweep gliding across the whole canvas once after the
    /// copy has appeared.
    private var sweepLayer: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color.white.opacity(0.0), location: 0.00),
                    .init(color: Color.white.opacity(0.0), location: 0.30),
                    .init(color: Color.white.opacity(0.55), location: 0.50),
                    .init(color: Color(red: 0.84, green: 0.89, blue: 1.0).opacity(0.30), location: 0.60),
                    .init(color: Color.white.opacity(0.0), location: 0.78),
                    .init(color: Color.white.opacity(0.0), location: 1.00)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 170, height: 1500)
            .rotationEffect(.degrees(20))
            .offset(x: sweepProgress * 520)
        }
        .frame(width: canvas.width, height: canvas.height)
        .clipped()
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Copy layer

    /// Layout mirrors the approved preview HTML (coordinates in design pt from
    /// the top of the 430 x 932 canvas):
    /// eyebrow top 432, wordmark band 444..562, dash at y 566, tagline top 586.
    private var textLayer: some View {
        ZStack(alignment: .top) {
            Text(L10n.splashEyebrow)
                .font(.system(size: 12.5, weight: .semibold))
                .tracking(5.2)
                .padding(.leading, 5.2)
                .foregroundColor(brandInk.opacity(0.46))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .environment(\.layoutDirection, .leftToRight)
                .opacity(revealed ? 1 : 0)
                .offset(y: revealed ? 0 : 8)
                .padding(.top, 432)
                .animation(revealAnimation(delay: 0.04, duration: 0.40), value: revealed)

            Text(L10n.splashWordmark)
                .font(.system(size: L10n.isChinese ? 80 : 40, weight: .semibold))
                .tracking(L10n.isChinese ? 3.5 : 0.8)
                .padding(.leading, L10n.isChinese ? 3.5 : 0.8)
                .foregroundColor(brandInk)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .frame(width: canvas.width, height: 118)
                .environment(\.layoutDirection, .leftToRight)
                .scaleEffect(revealed ? 1 : 0.93)
                .opacity(revealed ? 1 : 0)
                .offset(y: revealed ? 0 : 14)
                .padding(.top, 444)
                .animation(revealAnimation(delay: 0.08, duration: 0.55, spring: true), value: revealed)

            Capsule()
                .fill(
                    LinearGradient(
                        colors: [accentStart, accentEnd],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 48, height: 4)
                .scaleEffect(x: revealed ? 1 : 0.15, y: 1)
                .opacity(revealed ? 1 : 0)
                .padding(.top, 566)
                .animation(revealAnimation(delay: 0.22, duration: 0.40), value: revealed)

            Text(L10n.splashTagline)
                .font(.system(size: L10n.isChinese ? 20 : 18, weight: .medium))
                .tracking(L10n.isChinese ? 1.6 : 0.4)
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: 380)
                .foregroundColor(brandInk.opacity(0.60))
                .opacity(revealed ? 1 : 0)
                .offset(y: revealed ? 0 : 10)
                .padding(.top, 586)
                .animation(revealAnimation(delay: 0.28, duration: 0.45), value: revealed)
        }
        .frame(width: canvas.width, height: canvas.height)
        .accessibilityElement(children: .combine)
    }

    private func revealAnimation(delay: Double, duration: Double, spring: Bool = false) -> Animation? {
        guard !reduceMotion else { return nil }
        if spring {
            return .spring(response: 0.55, dampingFraction: 0.82).delay(delay)
        }
        return .easeOut(duration: duration).delay(delay)
    }

    // MARK: - Animations

    private func start() {
        guard !didStart else { return }
        didStart = true

        if reduceMotion {
            revealed = true
            return
        }

        DispatchQueue.main.async {
            // Staggered copy entrance (each element animates via `.animation(_:value:)`).
            revealed = true

            withAnimation(.linear(duration: 1.15).delay(0.08)) {
                burst = 1
            }
            withAnimation(.easeInOut(duration: 1.5).delay(0.12).repeatForever(autoreverses: true)) {
                glowPulsing = true
            }
            motesDrifting = true

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                withAnimation(.easeInOut(duration: 0.95)) {
                    sweepProgress = 1
                }
            }
        }
    }
}

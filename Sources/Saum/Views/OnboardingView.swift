import AppKit
import SwiftUI
import SaumCore

/// Observable navigation driver shared between `OnboardingWindowController` and `OnboardingView`,
/// allowing both interactive user flow and automated UI benchmark walkthrough verification.
@MainActor
@Observable
final class OnboardingModel {
    var currentStep: OnboardingStep = .welcome
    var slideDirection: CGFloat = 1
}

/// Manages the lazily-created first-run onboarding `NSWindow`.
/// Completely destroys the window and its hosting view hierarchy upon completion or dismissal
/// so zero memory, timers, or observers remain resident during normal daily use.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let appState: AppState
    let model = OnboardingModel()
    private var window: NSWindow?
    private var activeObserver: NSObjectProtocol?
    var onFinished: ((Bool) -> Void)?

    var isWindowAlive: Bool { window != nil }
    var windowForBench: NSWindow? { window }

    init(appState: AppState) {
        self.appState = appState
        super.init()
    }

    func show(initialStep: OnboardingStep = .welcome, activateApp: Bool = true) {
        let steps = OnboardingStepPlanner.orderedSteps(hasHardwareNotch: appState.hasHardwareNotchScreen)
        model.currentStep = steps.contains(initialStep) ? initialStep : .welcome
        model.slideDirection = 1

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            if activateApp { NSApp.activate(ignoringOtherApps: true) }
            return
        }

        let contentSize = NSSize(width: 720, height: 648)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.isReleasedWhenClosed = false
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true
        win.standardWindowButton(.zoomButton)?.isHidden = true
        win.delegate = self
        win.setAccessibilityIdentifier("SaumOnboardingWindow")

        let backdrop = NSVisualEffectView(frame: NSRect(origin: .zero, size: contentSize))
        backdrop.material = .underWindowBackground
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.autoresizingMask = [.width, .height]

        let rootView = OnboardingView(
            state: appState,
            model: model,
            onSkip: { [weak self] in
                self?.dismiss(markCompleted: true, completedNormally: false)
            },
            onComplete: { [weak self] in
                self?.dismiss(markCompleted: true, completedNormally: true)
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = backdrop.bounds
        hosting.autoresizingMask = [.width, .height]
        backdrop.addSubview(hosting)
        win.contentView = backdrop
        win.center()

        window = win
        installActivationObserver()
        appState.onRefreshNotchStatus?()
        appState.onRefreshOverflowPermissions?()

        win.makeKeyAndOrderFront(nil)
        if activateApp {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func dismiss(markCompleted: Bool, completedNormally: Bool = false) {
        if markCompleted && !appState.prefs.hasCompletedOnboarding {
            appState.prefs.hasCompletedOnboarding = true
        }
        removeActivationObserver()
        if let win = window {
            win.delegate = nil
            win.orderOut(nil)
            win.contentView = nil
            window = nil
        }
        onFinished?(completedNormally)
    }

    func windowWillClose(_ notification: Notification) {
        dismiss(markCompleted: true, completedNormally: false)
    }

    private func installActivationObserver() {
        removeActivationObserver()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.window != nil else { return }
                self.appState.onRefreshNotchStatus?()
                self.appState.onRefreshOverflowPermissions?()
            }
        }
    }

    private func removeActivationObserver() {
        if let obs = activeObserver {
            NotificationCenter.default.removeObserver(obs)
            activeObserver = nil
        }
    }
}

// MARK: - Onboarding Root View

struct OnboardingView: View {
    @Bindable var state: AppState
    @Bindable var model: OnboardingModel
    let onSkip: () -> Void
    let onComplete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var revealStage: Int = 0
    @State private var entranceTask: Task<Void, Never>?

    private var steps: [OnboardingStep] {
        OnboardingStepPlanner.orderedSteps(hasHardwareNotch: state.hasHardwareNotchScreen)
    }

    private var currentStepIndex: Int {
        steps.firstIndex(of: model.currentStep) ?? 0
    }

    private var isLastStep: Bool {
        model.currentStep == steps.last
    }

    var body: some View {
        ZStack {
            onboardingWindowSurface

            keynoteBackdropAura
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                topProgressBar

                let transition: AnyTransition = reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .opacity
                            .combined(with: .offset(x: model.slideDirection * 24))
                            .combined(with: .scale(scale: 0.985)),
                        removal: .opacity
                            .combined(with: .offset(x: -model.slideDirection * 18))
                            .combined(with: .scale(scale: 0.99))
                            .animation(.easeOut(duration: 0.14))
                    )

                Group {
                    switch model.currentStep {
                    case .welcome:
                        welcomeStep
                    case .permissions:
                        permissionsStep
                    case .ready:
                        readyStep
                    }
                }
                .id(model.currentStep)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(transition)
                .clipped()
                .animation(reduceMotion ? nil : SaumMotion.panel, value: model.currentStep)

                Divider()
                    .opacity(0.55)

                bottomNavigationBar
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if reduceMotion {
                revealStage = 3
            } else {
                startKeynoteEntrance()
            }
        }
        .onDisappear {
            entranceTask?.cancel()
            entranceTask = nil
        }
    }

    private var onboardingWindowSurface: some View {
        let dark = (colorScheme == .dark)
        return ZStack {
            Color(nsColor: .windowBackgroundColor)
                .opacity(reduceTransparency ? 1.0 : (dark ? 0.88 : 0.92))

            LinearGradient(
                colors: dark
                    ? [Color.white.opacity(0.05), Color.clear, Color.black.opacity(0.14)]
                    : [Color.white.opacity(0.60), Color.clear, Color.black.opacity(0.025)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    private var keynoteBackdropAura: some View {
        let showAura = (model.currentStep == .welcome || model.currentStep == .ready)
        let dark = (colorScheme == .dark)
        return RadialGradient(
            colors: [
                Color.accentColor.opacity(dark ? 0.14 : 0.08),
                Color.accentColor.opacity(dark ? 0.04 : 0.025),
                Color.clear
            ],
            center: UnitPoint(x: 0.5, y: 0.28),
            startRadius: 24,
            endRadius: 330
        )
        .opacity(showAura ? 1 : 0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: showAura)
        .ignoresSafeArea()
    }

    private func startKeynoteEntrance() {
        entranceTask?.cancel()
        revealStage = 0
        entranceTask = Task { @MainActor in
            withAnimation(.spring(duration: 0.42, bounce: 0.10)) { revealStage = 1 }
            try? await Task.sleep(for: .milliseconds(85))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.44, bounce: 0.12)) { revealStage = 2 }
            try? await Task.sleep(for: .milliseconds(85))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.42, bounce: 0.10)) { revealStage = 3 }
        }
    }

    // MARK: - Top & Bottom Chrome

    private var topProgressBar: some View {
        ZStack {
            HStack(spacing: 7) {
                ForEach(steps) { step in
                    let active = (step == model.currentStep)
                    let passed = (steps.firstIndex(of: step) ?? 0) < currentStepIndex
                    Capsule(style: .continuous)
                        .fill(active ? Color.accentColor : (passed ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.16)))
                        .frame(width: active ? 24 : 6.5, height: 6)
                        .animation(reduceMotion ? nil : SaumMotion.snappy, value: model.currentStep)
                }
            }

            HStack {
                Spacer()
                if !isLastStep {
                    Button(state.t("onboarding.action.skip")) {
                        onSkip()
                    }
                    .buttonStyle(.plain)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private var bottomNavigationBar: some View {
        HStack(spacing: 12) {
            if let prev = OnboardingStepPlanner.previousStep(before: model.currentStep, in: steps) {
                Button(state.t("onboarding.action.back")) {
                    go(to: prev, direction: -1)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            } else {
                Picker(state.t("settings.language"), selection: $state.language) {
                    Text(state.t("settings.language.system")).tag(AppLanguage.system)
                    Text(state.t("settings.language.zhHans")).tag(AppLanguage.zhHans)
                    Text(state.t("settings.language.en")).tag(AppLanguage.en)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.regular)
                .fixedSize()
            }

            Spacer()

            Text(verbatim: "\(currentStepIndex + 1) / \(steps.count)")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()

            if let next = OnboardingStepPlanner.nextStep(after: model.currentStep, in: steps) {
                Button(state.t(model.currentStep == .welcome ? "onboarding.action.get_started" : "onboarding.action.next")) {
                    go(to: next, direction: 1)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            } else {
                Button(state.t("onboarding.action.finish")) {
                    onComplete()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 18)
    }

    private func go(to step: OnboardingStep, direction: CGFloat) {
        model.slideDirection = direction
        if reduceMotion {
            model.currentStep = step
        } else {
            withAnimation(SaumMotion.panel) {
                model.currentStep = step
            }
        }
        if step == .permissions {
            state.onRefreshNotchStatus?()
            state.onRefreshOverflowPermissions?()
        }
    }

    // MARK: - Step 1: Welcome

    private var welcomeStep: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 10)

            WelcomeEdgeHorizon(reduceMotion: reduceMotion)
                .opacity(revealStage >= 1 ? 1 : 0)
                .offset(y: revealStage >= 1 ? 0 : -6)

            Spacer(minLength: 18)

            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.14 : 0.42),
                                    Color.accentColor.opacity(colorScheme == .dark ? 0.10 : 0.06),
                                    Color.clear
                                ],
                                center: .center,
                                startRadius: 8,
                                endRadius: 68
                            )
                        )
                        .frame(width: 128, height: 128)
                        .allowsHitTesting(false)

                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 92, height: 92)
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 14, y: 6)
                }
                .frame(height: 98)
                .scaleEffect(revealStage >= 1 ? 1.0 : 0.94)
                .opacity(revealStage >= 1 ? 1.0 : 0.0)

                VStack(spacing: 5) {
                    Text(state.t("app.title"))
                        .font(.largeTitle.bold())
                    Text(state.t("app.tagline"))
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .opacity(revealStage >= 2 ? 1.0 : 0.0)
                .offset(y: revealStage >= 2 ? 0 : 7)

                Text(state.t("onboarding.welcome.subtitle"))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3.5)
                    .frame(maxWidth: 480)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 3)
                    .opacity(revealStage >= 2 ? 1.0 : 0.0)
            }

            Spacer(minLength: 22)

            HStack(alignment: .top, spacing: 0) {
                welcomeKeynoteColumn(
                    symbol: "menubar.rectangle",
                    accent: Color.accentColor,
                    title: state.t("onboarding.welcome.pillar.edge.title"),
                    detail: state.t("onboarding.welcome.pillar.edge.detail")
                )

                Divider()
                    .frame(height: 76)
                    .padding(.top, 6)

                welcomeKeynoteColumn(
                    symbol: "macbook",
                    accent: Color.accentColor,
                    title: state.t("onboarding.welcome.pillar.notch.title"),
                    detail: state.t("onboarding.welcome.pillar.notch.detail")
                )

                Divider()
                    .frame(height: 76)
                    .padding(.top, 6)

                welcomeKeynoteColumn(
                    symbol: "lock.shield",
                    accent: SaumPalette.normal,
                    title: state.t("onboarding.welcome.pillar.privacy.title"),
                    detail: state.t("onboarding.welcome.pillar.privacy.detail")
                )
            }
            .padding(.horizontal, 30)
            .opacity(revealStage >= 3 ? 1.0 : 0.0)
            .offset(y: revealStage >= 3 ? 0 : 8)

            Spacer(minLength: 18)
        }
    }

    private func welcomeKeynoteColumn(symbol: String, accent: Color, title: String, detail: String) -> some View {
        VStack(alignment: .center, spacing: 7) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(accent)
                .frame(width: 32, height: 32)
                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))

            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(1)

            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Step 2: Optional Permissions

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                title: state.t("onboarding.permissions.title"),
                subtitle: state.t("onboarding.permissions.subtitle")
            )

            SurfaceCard(padding: 16) {
                VStack(spacing: 13) {
                    onboardingPermissionRow(
                        symbol: "camera.viewfinder",
                        title: state.t("settings.shelf.perm.screen"),
                        reason: state.t("onboarding.permissions.screen.reason"),
                        granted: state.hasScreenRecordingPermission,
                        action: { state.onRequestScreenRecordingPermission?() }
                    )
                    Divider()
                    onboardingPermissionRow(
                        symbol: "hand.tap",
                        title: state.t("settings.shelf.perm.accessibility"),
                        reason: state.t("onboarding.permissions.accessibility.reason"),
                        granted: state.hasAccessibilityPermission,
                        action: { state.onRequestAccessibilityPermission?() }
                    )
                    Divider()
                    onboardingPermissionRow(
                        symbol: "calendar",
                        title: state.t("settings.notch.perm.calendar"),
                        reason: state.t("onboarding.permissions.calendar.reason"),
                        granted: state.calendarAccessStatus == .authorized,
                        action: { state.onRequestCalendarAccess?() }
                    )
                    Divider()
                    onboardingPermissionRow(
                        symbol: "location",
                        title: state.t("settings.notch.weather.perm.title"),
                        reason: state.t("onboarding.permissions.location.reason"),
                        granted: state.weatherLocationAccessStatus == .authorized,
                        action: { state.onRequestWeatherLocationAccess?() }
                    )
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.callout)
                    .foregroundStyle(SaumPalette.normal)
                Text(state.t("onboarding.permissions.reassurance"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button {
                    state.onRefreshNotchStatus?()
                    state.onRefreshOverflowPermissions?()
                } label: {
                    Label(state.t("settings.notch.refresh_status"), systemImage: "arrow.clockwise")
                }
                .compactPillButton(.neutral)
            }
            .padding(.horizontal, 2)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 32)
        .padding(.top, 8)
    }

    private func onboardingPermissionRow(
        symbol: String,
        title: String,
        reason: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(granted ? SaumPalette.normal : Color.accentColor)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                        .fill((granted ? SaumPalette.normal : Color.accentColor).opacity(0.12))
                )

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.headline)
                    Text(state.t("onboarding.permissions.optional_badge"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.065), in: Capsule())
                }
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if granted {
                Label(state.t("settings.shelf.perm.granted"), systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(SaumPalette.normal)
            } else {
                Button(state.t("settings.shelf.perm.authorize"), action: action)
                    .compactPillButton(.neutral)
            }
        }
    }

    // MARK: - Step 3: Ready

    private var readyStep: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 14)

            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                SaumPalette.normal.opacity(colorScheme == .dark ? 0.16 : 0.10),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 10,
                            endRadius: 64
                        )
                    )
                    .frame(width: 122, height: 122)

                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 84, height: 84)
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 14, y: 6)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white, SaumPalette.normal)
                        .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                        .offset(x: 5, y: 3)
                }
            }

            VStack(spacing: 6) {
                Text(state.t("onboarding.ready.title"))
                    .font(.largeTitle.bold())
                Text(state.t("onboarding.ready.subtitle"))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 8)

            Spacer(minLength: 20)

            SurfaceCard(padding: 16) {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(state.t("settings.launch_at_login"))
                                .font(.headline)
                            Text(state.t("onboarding.ready.login_hint"))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 10)
                        Toggle(state.t("settings.launch_at_login"), isOn: Binding(
                            get: { state.launchAtLogin },
                            set: { state.setLaunchAtLogin($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }

                    Divider()

                    readyGestureRow(
                        badge: state.t("onboarding.ready.gesture.click.badge"),
                        detail: state.t("onboarding.ready.gesture.click.detail")
                    )
                    readyGestureRow(
                        badge: state.t("onboarding.ready.gesture.shelf.badge"),
                        detail: state.t("onboarding.ready.gesture.shelf.detail")
                    )
                }
            }
            .padding(.horizontal, 32)

            Spacer(minLength: 24)
        }
    }

    private func readyGestureRow(badge: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Text(badge)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous)
                        .fill(Color.primary.opacity(0.075))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.7)
                )
                .frame(minWidth: 118, alignment: .center)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func stepHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.largeTitle.bold())
            Text(subtitle)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Isolated Subviews

/// Self-contained Step 1 MacBook Pro aluminum top-edge horizon with dead-center breathing Notch Peninsula.
private struct WelcomeEdgeHorizon: View {
    let reduceMotion: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var expanded = false

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(white: 0.14),
                            Color(white: 0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RadialGradient(
                        colors: [
                            Color.accentColor.opacity(expanded ? 0.20 : 0.12),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.5, y: 0.15),
                        startRadius: 10,
                        endRadius: 200
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                )
                .overlay(
                    VStack(spacing: 0) {
                        LinearGradient(
                            colors: [.white.opacity(0.06), .white.opacity(0.28), .white.opacity(0.06)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(height: 1)
                        Spacer()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8)
                )

            // Miniature translucent macOS menu bar
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: "apple.logo")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.65))
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.26)).frame(width: 24, height: 3.5)
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.16)).frame(width: 18, height: 3.5)
                    Spacer()
                    HStack(spacing: 4) {
                        Circle().fill(SaumPalette.normal.opacity(0.85)).frame(width: 4.5, height: 4.5)
                        RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.32)).frame(width: 28, height: 3.5)
                    }
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.22)).frame(width: 16, height: 3.5)
                }
                .padding(.horizontal, 14)
                .frame(height: 22)
                .background(Color.black.opacity(0.32))
                Spacer()
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Authentic dead-center concave-ear Notch Peninsula breathing from the top edge
            let ear: CGFloat = 7
            let shape = NotchPeninsulaShape(topEarRadius: ear, bottomCornerRadius: 10)
            HStack(spacing: 0) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
                    .opacity(expanded ? 1 : 0.45)
                Spacer(minLength: 0)
                HStack(spacing: 1.8) {
                    ForEach(0..<4, id: \.self) { idx in
                        Capsule()
                            .fill(SaumPalette.warning)
                            .frame(width: 1.8, height: expanded ? CGFloat([5, 10, 7, 4][idx]) : CGFloat([3, 5, 4, 3][idx]))
                    }
                }
                .opacity(expanded ? 1 : 0.48)
            }
            .padding(.horizontal, ear + 10)
            .frame(width: expanded ? 174 : 126, height: expanded ? 27 : 22)
            .background(Color.black, in: shape)
            .overlay(shape.stroke(Color.white.opacity(0.10), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
        }
        .frame(width: 468, height: 66)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 14, y: 6)
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1900))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.54, bounce: 0.14)) {
                    expanded.toggle()
                }
            }
        }
    }
}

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
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Namespace private var progressNamespace
    @State private var revealStage: Int = 0
    @State private var stepRevealStage: Int = 0
    @State private var entranceTask: Task<Void, Never>?
    @State private var stepRevealTask: Task<Void, Never>?
    @State private var readyBadgePopped: Bool = false
    @State private var permissionRefreshSpinNonce: Int = 0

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
                            .combined(with: .offset(x: model.slideDirection * 22))
                            .combined(with: .scale(scale: 0.975, anchor: model.slideDirection >= 0 ? .trailing : .leading)),
                        removal: .opacity
                            .combined(with: .offset(x: -model.slideDirection * 18))
                            .combined(with: .scale(scale: 0.985, anchor: model.slideDirection >= 0 ? .leading : .trailing))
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

                SaumHairlineDivider(prominent: true)

                bottomNavigationBar
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if reduceMotion {
                revealStage = 3
                stepRevealStage = 3
                readyBadgePopped = (model.currentStep == .ready)
            } else {
                startKeynoteEntrance()
                triggerStepReveal(for: model.currentStep)
            }
        }
        .onChange(of: model.currentStep) { _, newStep in
            triggerStepReveal(for: newStep)
        }
        .onDisappear {
            entranceTask?.cancel()
            entranceTask = nil
            stepRevealTask?.cancel()
            stepRevealTask = nil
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
        let isWelcome = (model.currentStep == .welcome)
        let isReady = (model.currentStep == .ready)
        let showAura = isWelcome || isReady
        let dark = (colorScheme == .dark)
        let primaryTint: Color = isReady ? SaumPalette.normal : Color.accentColor
        let secondaryTint: Color = isReady ? SaumPalette.info : Color.accentColor.opacity(0.65)
        return RadialGradient(
            colors: [
                primaryTint.opacity(dark ? 0.15 : 0.085),
                secondaryTint.opacity(dark ? 0.05 : 0.028),
                Color.clear
            ],
            center: UnitPoint(x: 0.5, y: 0.28),
            startRadius: 24,
            endRadius: 340
        )
        .opacity(showAura ? 1 : 0)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: model.currentStep)
        .ignoresSafeArea()
    }

    private func startKeynoteEntrance() {
        entranceTask?.cancel()
        revealStage = 0
        entranceTask = Task { @MainActor in
            withAnimation(.spring(duration: 0.34, bounce: 0.14)) { revealStage = 1 }
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.34, bounce: 0.10)) { revealStage = 2 }
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.34, bounce: 0.12)) { revealStage = 3 }
        }
    }

    private func triggerStepReveal(for step: OnboardingStep) {
        stepRevealTask?.cancel()
        if reduceMotion {
            stepRevealStage = 3
            readyBadgePopped = (step == .ready)
            return
        }
        stepRevealStage = 0
        readyBadgePopped = false
        stepRevealTask = Task { @MainActor in
            withAnimation(.spring(duration: 0.26, bounce: 0.08)) { stepRevealStage = 1 }
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.28, bounce: 0.10)) { stepRevealStage = 2 }
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.26, bounce: 0.14)) {
                stepRevealStage = 3
                if step == .ready {
                    readyBadgePopped = true
                }
            }
        }
    }

    // MARK: - Top & Bottom Chrome

    private var topProgressBar: some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        return ZStack {
            HStack(spacing: 6) {
                ForEach(steps) { step in
                    let idx = steps.firstIndex(of: step) ?? 0
                    let active = (step == model.currentStep)
                    let passed = idx < currentStepIndex
                    Button {
                        guard step != model.currentStep else { return }
                        let dir: CGFloat = idx > currentStepIndex ? 1 : -1
                        go(to: step, direction: dir)
                    } label: {
                        ZStack {
                            if active {
                                Capsule(style: .continuous)
                                    .fill(Color.accentColor)
                                    .matchedGeometryEffect(id: "onboardingActiveStepPill", in: progressNamespace)
                                    .shadow(color: Color.accentColor.opacity(colorScheme == .dark ? 0.45 : 0.28), radius: 4, y: 1)
                            } else {
                                Capsule(style: .continuous)
                                    .fill(passed
                                        ? Color.accentColor.opacity(isHighContrast ? 0.65 : 0.45)
                                        : Color.primary.opacity(isHighContrast ? 0.30 : 0.16)
                                    )
                            }
                        }
                        .frame(width: active ? 26 : 7, height: 6)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 1.5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                    .accessibilityLabel(Text(verbatim: "\(idx + 1) / \(steps.count)"))
                }
            }
            .animation(reduceMotion ? nil : SaumMotion.snappy, value: model.currentStep)

            HStack {
                Spacer()
                if !isLastStep {
                    Button(state.t("onboarding.action.skip")) {
                        onSkip()
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.96))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.readableSecondary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(HoverHighlightBackdrop(isCapsule: true, hoverAlpha: 0.08))
                    .contentShape(Capsule())
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .animation(reduceMotion ? nil : SaumMotion.gentle, value: isLastStep)
        }
        .padding(.horizontal, 28)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private var bottomNavigationBar: some View {
        HStack(spacing: 12) {
            if let prev = OnboardingStepPlanner.previousStep(before: model.currentStep, in: steps) {
                Button(state.t("onboarding.action.back")) {
                    go(to: prev, direction: -1)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: -6)),
                            removal: .opacity.animation(.easeOut(duration: 0.12))
                        )
                )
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
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: 6)),
                            removal: .opacity.animation(.easeOut(duration: 0.12))
                        )
                )
            }

            Spacer()

            HStack(spacing: 3) {
                Text(verbatim: "\(currentStepIndex + 1)")
                    .appleNumericRoll(value: Double(currentStepIndex + 1))
                Text(verbatim: "/ \(steps.count)")
                    .monospacedDigit()
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(Color.readableSecondary)

            if let next = OnboardingStepPlanner.nextStep(after: model.currentStep, in: steps) {
                Button {
                    go(to: next, direction: 1)
                } label: {
                    HStack(spacing: 5) {
                        Text(state.t(model.currentStep == .welcome ? "onboarding.action.get_started" : "onboarding.action.next"))
                            .contentTransition(reduceMotion ? .identity : .opacity)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            } else {
                Button {
                    onComplete()
                } label: {
                    HStack(spacing: 5) {
                        Text(state.t("onboarding.action.finish"))
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                    }
                    .padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.snappy, value: model.currentStep)
        .padding(.horizontal, 30)
        .padding(.vertical, 16)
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

                welcomeVerticalHairline

                welcomeKeynoteColumn(
                    symbol: "macbook",
                    accent: Color.accentColor,
                    title: state.t("onboarding.welcome.pillar.notch.title"),
                    detail: state.t("onboarding.welcome.pillar.notch.detail")
                )

                welcomeVerticalHairline

                welcomeKeynoteColumn(
                    symbol: "lock.shield",
                    accent: SaumPalette.normal,
                    title: state.t("onboarding.welcome.pillar.privacy.title"),
                    detail: state.t("onboarding.welcome.pillar.privacy.detail")
                )
            }
            .padding(.horizontal, 30)
            .scaleEffect(revealStage >= 3 ? 1.0 : 0.985)
            .opacity(revealStage >= 3 ? 1.0 : 0.0)
            .offset(y: revealStage >= 3 ? 0 : 8)

            Spacer(minLength: 18)
        }
    }

    private var welcomeVerticalHairline: some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        return Rectangle()
            .fill(Color.primary.opacity(isHighContrast ? 0.26 : 0.085))
            .frame(width: isHighContrast ? 1.0 : 0.5, height: 76)
            .padding(.top, 6)
    }

    private func welcomeKeynoteColumn(symbol: String, accent: Color, title: String, detail: String) -> some View {
        VStack(alignment: .center, spacing: 7) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(accent)
                .frame(width: 32, height: 32)
                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
                        .strokeBorder(accent.opacity(0.20), lineWidth: 0.5)
                )

            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(1)

            Text(detail)
                .font(.subheadline)
                .foregroundStyle(Color.readableSecondary)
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
            .opacity(stepRevealStage >= 1 ? 1.0 : 0.0)
            .offset(y: stepRevealStage >= 1 ? 0 : 6)

            SurfaceCard(padding: 16) {
                VStack(spacing: 13) {
                    onboardingPermissionRow(
                        symbol: "camera.viewfinder",
                        title: state.t("settings.shelf.perm.screen"),
                        reason: state.t("onboarding.permissions.screen.reason"),
                        granted: state.hasScreenRecordingPermission,
                        action: { state.onRequestScreenRecordingPermission?() }
                    )
                    SaumHairlineDivider()
                    onboardingPermissionRow(
                        symbol: "hand.tap",
                        title: state.t("settings.shelf.perm.accessibility"),
                        reason: state.t("onboarding.permissions.accessibility.reason"),
                        granted: state.hasAccessibilityPermission,
                        action: { state.onRequestAccessibilityPermission?() }
                    )
                    SaumHairlineDivider()
                    onboardingPermissionRow(
                        symbol: "calendar",
                        title: state.t("settings.notch.perm.calendar"),
                        reason: state.t("onboarding.permissions.calendar.reason"),
                        granted: state.calendarAccessStatus == .authorized,
                        action: { state.onRequestCalendarAccess?() }
                    )
                    SaumHairlineDivider()
                    onboardingPermissionRow(
                        symbol: "location",
                        title: state.t("settings.notch.weather.perm.title"),
                        reason: state.t("onboarding.permissions.location.reason"),
                        granted: state.weatherLocationAccessStatus == .authorized,
                        action: { state.onRequestWeatherLocationAccess?() }
                    )
                }
            }
            .scaleEffect(stepRevealStage >= 2 ? 1.0 : 0.985)
            .opacity(stepRevealStage >= 2 ? 1.0 : 0.0)
            .offset(y: stepRevealStage >= 2 ? 0 : 8)

            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.callout)
                    .foregroundStyle(SaumPalette.normal)
                Text(state.t("onboarding.permissions.reassurance"))
                    .font(.subheadline)
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button {
                    permissionRefreshSpinNonce += 1
                    state.onRefreshNotchStatus?()
                    state.onRefreshOverflowPermissions?()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .rotationEffect(.degrees(Double(permissionRefreshSpinNonce) * 360))
                            .animation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.12), value: permissionRefreshSpinNonce)
                        Text(state.t("settings.notch.refresh_status"))
                    }
                }
                .compactPillButton(.neutral)
            }
            .padding(.horizontal, 2)
            .opacity(stepRevealStage >= 3 ? 1.0 : 0.0)
            .offset(y: stepRevealStage >= 3 ? 0 : 6)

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
            Image(systemName: granted ? "checkmark.circle.fill" : symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(granted ? SaumPalette.normal : Color.accentColor)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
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
                        .foregroundStyle(Color.readableSecondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.065), in: Capsule())
                }
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Group {
                if granted {
                    Label(state.t("settings.shelf.perm.granted"), systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(SaumPalette.normal)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(SaumPalette.normal.opacity(0.12), in: Capsule())
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                } else {
                    Button(state.t("settings.shelf.perm.authorize"), action: action)
                        .compactPillButton(.neutral)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .animation(reduceMotion ? nil : SaumMotion.snappy, value: granted)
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
                                SaumPalette.normal.opacity(colorScheme == .dark ? 0.18 : 0.11),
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
                        .symbolEffect(.bounce.up.byLayer, options: .nonRepeating, value: readyBadgePopped)
                        .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                        .scaleEffect(readyBadgePopped ? 1.0 : 0.94)
                        .opacity(readyBadgePopped ? 1.0 : 0.0)
                        .offset(x: 5, y: 3)
                }
            }
            .scaleEffect(stepRevealStage >= 1 ? 1.0 : 0.94)
            .opacity(stepRevealStage >= 1 ? 1.0 : 0.0)

            VStack(spacing: 6) {
                Text(state.t("onboarding.ready.title"))
                    .font(.largeTitle.bold())
                Text(state.t("onboarding.ready.subtitle"))
                    .font(.body)
                    .foregroundStyle(Color.readableSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 8)
            .opacity(stepRevealStage >= 2 ? 1.0 : 0.0)
            .offset(y: stepRevealStage >= 2 ? 0 : 6)

            Spacer(minLength: 20)

            SurfaceCard(padding: 16) {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(state.t("settings.launch_at_login"))
                                .font(.headline)
                            Text(state.t("onboarding.ready.login_hint"))
                                .font(.subheadline)
                                .foregroundStyle(Color.readableSecondary)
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

                    SaumHairlineDivider()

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
            .scaleEffect(stepRevealStage >= 3 ? 1.0 : 0.985)
            .opacity(stepRevealStage >= 3 ? 1.0 : 0.0)
            .offset(y: stepRevealStage >= 3 ? 0 : 8)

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
                    RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
                        .fill(Color.primary.opacity(0.075))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.5)
                )
                .frame(minWidth: 118, alignment: .center)
            Text(detail)
                .font(.callout)
                .foregroundStyle(Color.readableSecondary)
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
                .foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Isolated Subviews

/// Self-contained Step 1 MacBook Pro aluminum top-edge horizon with dead-center Notch Peninsula.
/// Unfolds once cleanly on appear (zero idle wakeup loop) and responds to click.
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
                            Color.accentColor.opacity(expanded ? 0.22 : 0.12),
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
                        .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.5)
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

            // Authentic dead-center concave-ear Notch Peninsula expanding smoothly from the top edge
            let ear: CGFloat = 7
            let shape = NotchPeninsulaShape(topEarRadius: ear, bottomCornerRadius: 10)
            HStack(spacing: 0) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
                    .opacity(expanded ? 1 : 0.50)
                Spacer(minLength: 0)
                HStack(spacing: 1.8) {
                    ForEach(0..<4, id: \.self) { idx in
                        Capsule()
                            .fill(SaumPalette.warning)
                            .frame(width: 1.8, height: expanded ? CGFloat([5, 10, 7, 4][idx]) : CGFloat([3, 5, 4, 3][idx]))
                    }
                }
                .opacity(expanded ? 1 : 0.55)
            }
            .padding(.horizontal, ear + 10)
            .frame(width: expanded ? 174 : 126, height: expanded ? 27 : 22)
            .background(Color.black, in: shape)
            .overlay(shape.stroke(Color.white.opacity(0.10), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
        }
        .frame(width: 468, height: 66)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 14, y: 6)
        .contentShape(Rectangle())
        .onTapGesture {
            if reduceMotion {
                expanded.toggle()
            } else {
                withAnimation(SaumMotion.smooth) {
                    expanded.toggle()
                }
            }
        }
        .task(id: reduceMotion) {
            if reduceMotion {
                expanded = true
                return
            }
            expanded = false
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            withAnimation(SaumMotion.smooth) {
                expanded = true
            }
        }
    }
}

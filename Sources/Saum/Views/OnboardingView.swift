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
    var selectedShowcase: OnboardingNotchShowcase = .music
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

        let contentSize = NSSize(width: 680, height: 584)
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
    @Environment(\.displayScale) private var displayScale

    @State private var revealStage: Int = 0
    @State private var ambientPulse = false
    @State private var stageTask: Task<Void, Never>?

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
            // Subtle Apple Keynote studio rim aura behind Welcome & Finale steps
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
                    case .menuBar:
                        menuBarStep
                    case .notch:
                        notchStep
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
        }
        .frame(width: 680, height: 584)
        .background(onboardingWindowSurface)
        .onAppear {
            if reduceMotion {
                revealStage = 3
            } else {
                startKeynoteEntranceAndAmbientLoop()
            }
        }
        .onDisappear {
            stageTask?.cancel()
            stageTask = nil
        }
    }

    private var onboardingWindowSurface: some View {
        let dark = (colorScheme == .dark)
        return ZStack {
            // Solid-anchored Apple Keynote obsidian / alabaster tint over NSVisualEffectView behind-window blur
            (dark
                ? Color(red: 0.095, green: 0.102, blue: 0.122).opacity(reduceTransparency ? 1.0 : 0.86)
                : Color(red: 0.965, green: 0.968, blue: 0.980).opacity(reduceTransparency ? 1.0 : 0.90))

            LinearGradient(
                colors: dark
                    ? [Color.white.opacity(0.055), Color.clear, Color.black.opacity(0.14)]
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
        return ZStack {
            RadialGradient(
                colors: [
                    Color.accentColor.opacity(dark ? 0.16 : 0.09),
                    Color(red: 0.56, green: 0.66, blue: 0.84).opacity(dark ? 0.07 : 0.04),
                    Color.clear
                ],
                center: UnitPoint(x: 0.5, y: 0.24),
                startRadius: 20,
                endRadius: 320
            )
            .opacity(showAura ? 1 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: showAura)
        }
    }

    private func startKeynoteEntranceAndAmbientLoop() {
        stageTask?.cancel()
        revealStage = 0
        stageTask = Task { @MainActor in
            withAnimation(.spring(duration: 0.44, bounce: 0.12)) { revealStage = 1 }
            try? await Task.sleep(for: .milliseconds(95))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.46, bounce: 0.14)) { revealStage = 2 }
            try? await Task.sleep(for: .milliseconds(95))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.44, bounce: 0.12)) { revealStage = 3 }

            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1850))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.52, bounce: 0.14)) {
                    ambientPulse.toggle()
                }
            }
        }
    }

    // MARK: - Top & Bottom Chrome

    private var topProgressBar: some View {
        ZStack {
            HStack(spacing: 6) {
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
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.readableSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
            }
        }
        .padding(.horizontal, 24)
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
            } else {
                Picker(state.t("settings.language"), selection: $state.language) {
                    Text(state.t("settings.language.system")).tag(AppLanguage.system)
                    Text(state.t("settings.language.zhHans")).tag(AppLanguage.zhHans)
                    Text(state.t("settings.language.en")).tag(AppLanguage.en)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 220)
            }

            Spacer()

            Text(verbatim: "\(currentStepIndex + 1) / \(steps.count)")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.readableSecondary)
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
        .padding(.horizontal, 26)
        .padding(.vertical, 14)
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

    // MARK: - Step 1: Apple Keynote Curtain Opening

    private var welcomeStep: some View {
        VStack(spacing: 18) {
            // Precision miniature MacBook Pro top-edge aluminum horizon & breathing Notch Peninsula
            welcomeEdgeHorizon
                .padding(.top, 6)
                .opacity(revealStage >= 1 ? 1 : 0)
                .offset(y: revealStage >= 1 ? 0 : -6)

            // Icon + Display Typography
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.16 : 0.45),
                                    Color.accentColor.opacity(colorScheme == .dark ? 0.12 : 0.06),
                                    Color.clear
                                ],
                                center: .center,
                                startRadius: 8,
                                endRadius: 68
                            )
                        )
                        .frame(width: 132, height: 132)
                        .allowsHitTesting(false)

                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 96, height: 96)
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.48 : 0.18), radius: 16, y: 7)
                }
                .frame(height: 104)
                .scaleEffect(revealStage >= 1 ? 1.0 : 0.94)
                .opacity(revealStage >= 1 ? 1.0 : 0.0)

                VStack(spacing: 4) {
                    Text(state.t("app.title"))
                        .font(.system(size: 33, weight: .bold, design: .rounded))
                        .tracking(-0.6)
                    Text(state.t("app.tagline"))
                        .font(.system(size: 15, weight: .medium))
                        .tracking(0.25)
                        .foregroundStyle(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.90), Color.white.opacity(0.56)]
                                    : [Color.primary.opacity(0.84), Color.primary.opacity(0.52)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
                .opacity(revealStage >= 2 ? 1.0 : 0.0)
                .offset(y: revealStage >= 2 ? 0 : 7)

                Text(state.t("onboarding.welcome.subtitle"))
                    .font(.system(size: 13))
                    .foregroundStyle(Color.readableSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .frame(maxWidth: 490)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                    .opacity(revealStage >= 2 ? 1.0 : 0.0)
            }

            // Three restrained Apple "What's New" gallery pillars with uniform height
            HStack(alignment: .top, spacing: 12) {
                welcomePillar(
                    symbol: "menubar.rectangle",
                    accent: Color(red: 0.25, green: 0.62, blue: 1.0),
                    title: state.t("onboarding.welcome.pillar.edge.title"),
                    detail: state.t("onboarding.welcome.pillar.edge.detail")
                )
                welcomePillar(
                    symbol: "macbook",
                    accent: Color(red: 0.68, green: 0.56, blue: 1.0),
                    title: state.t("onboarding.welcome.pillar.notch.title"),
                    detail: state.t("onboarding.welcome.pillar.notch.detail")
                )
                welcomePillar(
                    symbol: "lock.shield",
                    accent: Color(red: 0.24, green: 0.80, blue: 0.48),
                    title: state.t("onboarding.welcome.pillar.privacy.title"),
                    detail: state.t("onboarding.welcome.pillar.privacy.detail")
                )
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 28)
            .padding(.top, 4)
            .opacity(revealStage >= 3 ? 1.0 : 0.0)
            .offset(y: revealStage >= 3 ? 0 : 8)

            Spacer(minLength: 0)
        }
        .padding(.bottom, 6)
    }

    private var welcomeEdgeHorizon: some View {
        let expanded = ambientPulse && !reduceMotion
        return ZStack(alignment: .top) {
            // Anodized aluminum lid backdrop & twilight desktop glow
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.14, green: 0.17, blue: 0.24),
                            Color(red: 0.08, green: 0.10, blue: 0.15)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RadialGradient(
                        colors: [
                            Color(red: 0.36, green: 0.58, blue: 0.96).opacity(expanded ? 0.20 : 0.12),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.5, y: 0.15),
                        startRadius: 10,
                        endRadius: 190
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                )
                .overlay(
                    // Precision anodized aluminum top bevel glint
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
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.26)).frame(width: 24, height: 3.5)
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.16)).frame(width: 18, height: 3.5)
                    Spacer()
                    HStack(spacing: 4) {
                        Circle().fill(Color.green.opacity(0.85)).frame(width: 4.5, height: 4.5)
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

            // Authentic concave-ear Notch Peninsula breathing from the top edge
            let ear: CGFloat = 7
            let shape = NotchPeninsulaShape(topEarRadius: ear, bottomCornerRadius: 10)
            HStack(spacing: 0) {
                Circle()
                    .fill(Color(red: 0.36, green: 0.72, blue: 1.0))
                    .frame(width: 6, height: 6)
                    .shadow(color: Color(red: 0.36, green: 0.72, blue: 1.0).opacity(0.6), radius: 3)
                    .opacity(expanded ? 1 : 0.45)
                Spacer(minLength: 0)
                HStack(spacing: 1.8) {
                    ForEach(0..<4, id: \.self) { idx in
                        Capsule()
                            .fill(Color(red: 0.98, green: 0.66, blue: 0.34))
                            .frame(width: 1.8, height: expanded ? CGFloat([5, 10, 7, 4][idx]) : CGFloat([3, 5, 4, 3][idx]))
                    }
                }
                .opacity(expanded ? 1 : 0.48)
            }
            .padding(.horizontal, ear + 10)
            .frame(width: expanded ? 170 : 124, height: expanded ? 27 : 22)
            .background(Color.black, in: shape)
            .overlay(shape.stroke(Color.white.opacity(0.14), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
        }
        .frame(width: 448, height: 64)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 14, y: 6)
    }

    private func welcomePillar(symbol: String, accent: Color, title: String, detail: String) -> some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 28, height: 28)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Step 2: Menu Bar & Overflow Shelf (Live Real-Engine Preview)

    private var menuBarStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepHeader(
                title: state.t("onboarding.menubar.title"),
                subtitle: state.t("onboarding.menubar.subtitle")
            )

            liveMenuBarStage

            SurfaceCard(padding: 15) {
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        Text(state.t("onboarding.menubar.metrics"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.readableSecondary)
                        Spacer()
                        Toggle(
                            state.t("settings.menubar.dot_only"),
                            isOn: reduceMotion
                                ? $state.prefs.menuBarDotOnly
                                : $state.prefs.menuBarDotOnly.animation(SaumMotion.smooth)
                        )
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.system(size: 11.5))
                    }

                    let cols = [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8)
                    ]
                    LazyVGrid(columns: cols, spacing: 8) {
                        metricChip(state.t("settings.menubar.cpu"), metric: .cpu, isOn: $state.prefs.showMenuBarCPU)
                        metricChip(state.t("settings.menubar.memory"), metric: .memory, isOn: $state.prefs.showMenuBarMemory)
                        metricChip(state.t("settings.menubar.gpu"), metric: .gpu, isOn: $state.prefs.showMenuBarGPU)
                        metricChip(state.t("settings.menubar.battery"), metric: .battery, isOn: $state.prefs.showMenuBarBattery)
                        metricChip(state.t("settings.menubar.power"), metric: .power, isOn: $state.prefs.showMenuBarPowerWatts)
                        metricChip(state.t("settings.menubar.temp"), metric: .temp, isOn: $state.prefs.showMenuBarTemp)
                        metricChip(state.t("settings.menubar.fan"), metric: .fan, isOn: $state.prefs.showMenuBarFanRPM)
                        metricChip(state.t("settings.menubar.network"), metric: .network, isOn: $state.prefs.showMenuBarNetwork)
                    }
                    .opacity(state.prefs.menuBarDotOnly ? 0.42 : 1.0)
                    .disabled(state.prefs.menuBarDotOnly)

                    Divider()

                    HStack(spacing: 10) {
                        Text(state.t("settings.section.shelf"))
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Picker(
                            state.t("settings.section.shelf"),
                            selection: reduceMotion
                                ? $state.prefs.menuBarShelfMode
                                : $state.prefs.menuBarShelfMode.animation(SaumMotion.smooth)
                        ) {
                            Text(state.t("settings.shelf.mode.off")).tag(MenuBarShelfMode.off)
                            Text(state.t("settings.shelf.mode.yield")).tag(MenuBarShelfMode.yieldSpace)
                            Text(state.t("settings.shelf.mode.bartender")).tag(MenuBarShelfMode.bartenderBar)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                        .fixedSize()
                    }

                    if state.prefs.menuBarShelfMode != .off {
                        HStack(spacing: 10) {
                            Text(state.t("settings.shelf.layout_style"))
                                .font(.system(size: 12))
                                .foregroundStyle(Color.readableSecondary)
                            Spacer()
                            Picker(
                                state.t("settings.shelf.layout_style"),
                                selection: reduceMotion
                                    ? $state.prefs.menuBarLayoutStyle
                                    : $state.prefs.menuBarLayoutStyle.animation(SaumMotion.smooth)
                            ) {
                                Text(state.t("settings.shelf.style.append")).tag(MenuBarLayoutStyle.append)
                                Text(state.t("settings.shelf.style.clean")).tag(MenuBarLayoutStyle.cleanMinimal)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .controlSize(.small)
                            .fixedSize()
                        }
                        .transition(reduceMotion ? .opacity : .appleReveal)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 26)
        .padding(.top, 6)
    }

    private var liveMenuBarStage: some View {
        let isClean = state.prefs.menuBarShelfMode != .off && state.prefs.menuBarLayoutStyle == .cleanMinimal
        let showsFloatingBar = state.prefs.menuBarShelfMode == .bartenderBar
        let isYield = state.prefs.menuBarShelfMode == .yieldSpace && ambientPulse
        let preview = liveMenuBarPreview

        return ZStack(alignment: .top) {
            // macOS Sequoia/Tahoe atmospheric desktop bezel canvas
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.13, green: 0.17, blue: 0.27),
                            Color(red: 0.08, green: 0.10, blue: 0.17),
                            Color(red: 0.11, green: 0.13, blue: 0.21)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RadialGradient(
                        colors: [
                            Color(red: 0.34, green: 0.56, blue: 0.96).opacity(0.18),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.72, y: 0.28),
                        startRadius: 12,
                        endRadius: 240
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                )
                .overlay(
                    VStack(spacing: 0) {
                        LinearGradient(
                            colors: [.white.opacity(0.05), .white.opacity(0.24), .white.opacity(0.05)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(height: 1)
                        Spacer()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
                )

            VStack(spacing: 10) {
                // Simulated translucent macOS menu bar with centered hardware notch and guaranteed icon clearance
                ZStack {
                    HStack(spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "apple.logo")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                            Text(verbatim: "Finder")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                            Text(verbatim: "File")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.55))
                        }

                        Spacer(minLength: 8)

                        if !isClean {
                            HStack(spacing: 5) {
                                Image(systemName: "paperplane.fill")
                                Image(systemName: "cloud.fill")
                                Image(systemName: "music.note")
                            }
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.52))
                            .transition(.opacity.combined(with: .scale(scale: 0.88)))
                        }

                        // Real-engine MenuBarRenderer live readout
                        Group {
                            if isYield {
                                HStack(spacing: 3) {
                                    Image(systemName: "chevron.right.2")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(Color(red: 0.34, green: 0.78, blue: 0.98))
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color(red: 0.34, green: 0.78, blue: 0.98).opacity(0.16), in: Capsule())
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                            } else {
                                HStack(spacing: 4) {
                                    Image(nsImage: preview.image)
                                        .renderingMode(.template)
                                        .interpolation(.high)
                                        .foregroundStyle(.white.opacity(0.95))
                                        .scaleEffect(0.84)
                                        .fixedSize()
                                    if preview.overflowCount > 0 {
                                        Text(verbatim: "+\(preview.overflowCount)")
                                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                                            .foregroundStyle(.white.opacity(0.68))
                                            .monospacedDigit()
                                    }
                                }
                                .padding(.horizontal, 6)
                                .frame(height: 20)
                                .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .transition(.opacity)
                            }
                        }

                        HStack(spacing: 6) {
                            Image(systemName: "wifi")
                            Image(systemName: "switch.2")
                            Text(verbatim: "13:40")
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                        }
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.82))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Color.black.opacity(0.46))

                    // Subtle centered miniature hardware notch (positioned slightly left of the right-side metric cluster)
                    NotchPeninsulaShape(topEarRadius: 5, bottomCornerRadius: 6)
                        .fill(Color.black)
                        .frame(width: 56, height: 17)
                        .offset(x: -54)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(height: 28)

                // Floating Bartender-style Liquid Glass shelf when `.bartenderBar` is selected
                if showsFloatingBar {
                    HStack(spacing: 8) {
                        ForEach(["paperplane.fill", "cloud.fill", "music.note", "lock.shield.fill", "display"], id: \.self) { sym in
                            Image(systemName: sym)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.88))
                                .frame(width: 28, height: 24)
                                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.7)
                    )
                    .shadow(color: .black.opacity(0.38), radius: 10, y: 5)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 20)
                    .transition(reduceMotion ? .opacity : .appleReveal)
                } else {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.prefs.menuBarShelfMode == .yieldSpace ? Color(red: 0.34, green: 0.78, blue: 0.98) : Color.green)
                            .frame(width: 6, height: 6)
                        Text(state.t(state.prefs.menuBarShelfMode == .yieldSpace
                            ? "onboarding.menubar.stage.yield_hint"
                            : "onboarding.menubar.stage.live_hint"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.70))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.07), in: Capsule())
                    .padding(.top, 16)
                }

                Spacer(minLength: 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .frame(height: 118)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.14), radius: 12, y: 5)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.menuBarShelfMode)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.menuBarLayoutStyle)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.menuBarDotOnly)
    }

    private var liveMenuBarPreview: (image: NSImage, overflowCount: Int) {
        let icons = state.prefs.menuBarIcons
        var enabled: [MenuBarMetric] = []
        if !state.prefs.menuBarDotOnly {
            if state.prefs.showMenuBarCPU { enabled.append(.cpu) }
            if state.prefs.showMenuBarMemory { enabled.append(.memory) }
            if state.prefs.showMenuBarGPU { enabled.append(.gpu) }
            if state.prefs.showMenuBarBattery { enabled.append(.battery) }
            if state.prefs.showMenuBarPowerWatts { enabled.append(.power) }
            if state.prefs.showMenuBarTemp { enabled.append(.temp) }
            if state.prefs.showMenuBarFanRPM { enabled.append(.fan) }
            if state.prefs.showMenuBarNetwork { enabled.append(.network) }
        }
        let maxVisible = 3
        let visibleItems = enabled.prefix(maxVisible).map { metric in
            MenuBarReading.example(for: metric).item(icon: icons[metric])
        }
        let overflow = max(0, enabled.count - maxVisible)
        let img = MenuBarRenderer.render(
            statusSymbol: visibleItems.isEmpty ? "gauge.with.dots.needle.33percent" : nil,
            tone: .monochrome,
            alertSummary: nil,
            items: visibleItems,
            appearance: NSAppearance(named: .darkAqua),
            scale: displayScale
        )
        return (img, overflow)
    }

    private func metricChip(_ title: String, metric: MenuBarMetric, isOn: Binding<Bool>) -> some View {
        let active = isOn.wrappedValue
        let specimen = MenuBarRenderer.specimen(
            MenuBarReading.example(for: metric).item(icon: state.prefs.menuBarIcons[metric]),
            scale: displayScale
        )
        return Button {
            if reduceMotion {
                isOn.wrappedValue.toggle()
            } else {
                withAnimation(SaumMotion.snappy) {
                    isOn.wrappedValue.toggle()
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(nsImage: specimen)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
                    .foregroundStyle(active ? Color.accentColor : Color.readableSecondary)
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? .primary : Color.readableSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(active ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: 0.8)
            )
        }
        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.96))
    }

    // MARK: - Step 3: Notch Island Keynote Interactive Stage

    private var notchStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepHeader(
                title: state.t("onboarding.notch.title"),
                subtitle: state.t("onboarding.notch.subtitle")
            )

            liveNotchStage

            SurfaceCard(padding: 14) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        Text(state.t("settings.notch.enable"))
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer(minLength: 8)
                        Toggle(
                            "",
                            isOn: reduceMotion
                                ? $state.prefs.notchIslandEnabled
                                : $state.prefs.notchIslandEnabled.animation(SaumMotion.smooth)
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }

                    if state.prefs.notchIslandEnabled {
                        Divider()
                        let cols = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]
                        LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                            onboardingFeatureToggle(
                                state.t("settings.notch.collapsed_lyrics"),
                                showcase: .music,
                                isOn: Binding(
                                    get: { state.prefs.notchShowNowPlaying && state.prefs.notchShowCollapsedLyrics },
                                    set: { enabled in
                                        if enabled { state.prefs.notchShowNowPlaying = true }
                                        state.prefs.notchShowCollapsedLyrics = enabled
                                    }
                                )
                            )
                            onboardingFeatureToggle(
                                state.t("settings.notch.audio"),
                                showcase: .airpods,
                                isOn: $state.prefs.notchShowAudioConnections
                            )
                            onboardingFeatureToggle(
                                state.t("settings.notch.volume_hud"),
                                showcase: .volume,
                                isOn: Binding(
                                    get: { state.prefs.notchShowVolumeHUD || state.prefs.notchShowBrightnessHUD },
                                    set: { enabled in
                                        state.prefs.notchShowVolumeHUD = enabled
                                        state.prefs.notchShowBrightnessHUD = enabled
                                    }
                                )
                            )
                            onboardingFeatureToggle(
                                state.t("settings.notch.weather"),
                                showcase: .weather,
                                isOn: $state.prefs.notchShowWeatherGreeting
                            )
                            onboardingFeatureToggle(
                                state.t("settings.notch.drop_shelf"),
                                showcase: .dropShelf,
                                isOn: $state.prefs.notchDropShelfEnabled
                            )
                            onboardingFeatureToggle(
                                state.t("settings.notch.hover_expand"),
                                showcase: nil,
                                isOn: $state.prefs.notchHoverToExpand
                            )
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 26)
        .padding(.top, 6)
    }

    private var showcaseStudioTint: Color {
        switch model.selectedShowcase {
        case .music:
            return Color(red: 0.96, green: 0.44, blue: 0.30)
        case .airpods:
            return Color(red: 0.24, green: 0.82, blue: 0.46)
        case .volume:
            return Color(red: 0.72, green: 0.80, blue: 0.96)
        case .weather:
            return (ambientPulse && state.prefs.notchWeatherChangeAlerts)
                ? Color(red: 0.34, green: 0.68, blue: 1.0)
                : Color(red: 0.98, green: 0.74, blue: 0.26)
        case .dropShelf:
            return Color(red: 0.28, green: 0.64, blue: 1.0)
        }
    }

    private var liveNotchStage: some View {
        ZStack(alignment: .top) {
            // Cinematic dark MacBook Pro Keynote studio stage
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.11, green: 0.13, blue: 0.18),
                            Color(red: 0.06, green: 0.07, blue: 0.10)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    // Subtle dynamic studio rim light harmonizing with active Notch scenario
                    RadialGradient(
                        colors: [
                            showcaseStudioTint.opacity(state.prefs.notchIslandEnabled ? 0.22 : 0.05),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.5, y: 0.08),
                        startRadius: 16,
                        endRadius: 230
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: model.selectedShowcase)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: ambientPulse)
                )
                .overlay(
                    // Precision anodized aluminum top lip
                    VStack(spacing: 0) {
                        LinearGradient(
                            colors: [.white.opacity(0.06), .white.opacity(0.30), .white.opacity(0.06)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(height: 1)
                        Spacer()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8)
                )

            // Simulated live Notch Peninsula anchored flush to top center
            VStack(spacing: 0) {
                if state.prefs.notchIslandEnabled {
                    simulatedNotchCard
                        .animation(reduceMotion ? nil : SaumMotion.smooth, value: model.selectedShowcase)
                        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.notchShowCollapsedLyrics)
                        .animation(reduceMotion ? nil : SaumMotion.smooth, value: ambientPulse)
                } else {
                    let bareShape = NotchPeninsulaShape(topEarRadius: 8, bottomCornerRadius: 10)
                    Color.black
                        .frame(width: 126, height: 24)
                        .clipShape(bareShape)
                        .overlay(bareShape.stroke(Color.white.opacity(0.12), lineWidth: 0.6))
                }

                Spacer(minLength: 8)

                // Frosted interactive showcase switcher strip (also triggers real hardware Notch preview!)
                HStack(spacing: 6) {
                    ForEach(OnboardingNotchShowcase.allCases) { item in
                        let selected = (model.selectedShowcase == item)
                        Button {
                            selectShowcase(item, playOnHardwareNotch: true)
                        } label: {
                            HStack(spacing: 4.5) {
                                Image(systemName: showcaseSymbol(item))
                                    .font(.system(size: 10, weight: .semibold))
                                Text(state.t(showcaseTitleKey(item)))
                                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            }
                            .foregroundStyle(selected ? .white : .white.opacity(0.70))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(selected ? Color.accentColor.opacity(0.90) : Color.white.opacity(0.10))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.white.opacity(selected ? 0.25 : 0.08), lineWidth: 0.6)
                            )
                        }
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.96))
                    }
                }
                .padding(.bottom, 12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .frame(height: 164)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.38 : 0.16), radius: 14, y: 6)
    }

    @ViewBuilder
    private var simulatedNotchCard: some View {
        let ear: CGFloat = 11
        let shape = NotchPeninsulaShape(topEarRadius: ear, bottomCornerRadius: 18)

        Group {
            switch model.selectedShowcase {
            case .music:
                let showsChin = state.prefs.notchShowCollapsedLyrics
                VStack(spacing: 4) {
                    HStack(spacing: 0) {
                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 0.96, green: 0.42, blue: 0.24), Color(red: 0.52, green: 0.18, blue: 0.34)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 20, height: 20)
                            .overlay(
                                Image(systemName: "music.note")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.white)
                            )
                            .frame(width: 40)

                        Color.clear.frame(width: 114)

                        HStack(spacing: 2.2) {
                            ForEach(0..<4, id: \.self) { i in
                                let heights: [CGFloat] = ambientPulse ? [7, 14, 9, 5] : [5, 8, 13, 7]
                                Capsule()
                                    .fill(Color(red: 0.98, green: 0.56, blue: 0.36))
                                    .frame(width: 2.2, height: heights[i])
                            }
                        }
                        .frame(width: 40)
                    }
                    .frame(height: 30)

                    if showsChin {
                        Text(state.t("onboarding.notch.sample_lyric"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .padding(.bottom, 9)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.horizontal, ear + 12)
                .frame(width: 268)

            case .airpods:
                VStack(spacing: 3) {
                    HStack(spacing: 0) {
                        Image(systemName: "airpodspro")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(y: ambientPulse ? -1 : 0)
                            .frame(width: 60)
                        Color.clear.frame(width: 114)
                        HStack(spacing: 4) {
                            Circle()
                                .trim(from: 0, to: 0.85)
                                .stroke(Color.green, style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: 14, height: 14)
                            Text(verbatim: "85%")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundStyle(.green)
                                .monospacedDigit()
                        }
                        .frame(width: 60)
                    }
                    .frame(height: 30)

                    HStack {
                        Text(verbatim: "L 82%").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.65)).monospacedDigit().frame(width: 60)
                        Text(verbatim: "AirPods Pro").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).frame(width: 114)
                        Text(verbatim: "R 85%").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.65)).monospacedDigit().frame(width: 60)
                    }
                    .padding(.bottom, 10)
                }
                .padding(.horizontal, ear + 10)
                .frame(width: 284)

            case .volume:
                HStack(spacing: 8) {
                    Image(systemName: ambientPulse ? "speaker.wave.3.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26)
                    Color.clear.frame(width: 112)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18)).frame(width: 78, height: 5.5)
                        Capsule().fill(Color.white).frame(width: ambientPulse ? 60 : 40, height: 5.5)
                    }
                    .frame(width: 82, alignment: .leading)
                }
                .padding(.horizontal, ear + 12)
                .frame(width: 282, height: 36)

            case .weather:
                let shift = ambientPulse && state.prefs.notchWeatherChangeAlerts
                VStack(spacing: 3) {
                    HStack(spacing: 0) {
                        HStack(spacing: 4) {
                            Image(systemName: shift ? "cloud.rain.fill" : "sun.max.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(shift ? Color(red: 0.36, green: 0.72, blue: 1.0) : Color(red: 1.0, green: 0.78, blue: 0.24))
                            Text(verbatim: shift ? "17°" : "21°")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .monospacedDigit()
                        }
                        .frame(width: 64)
                        Color.clear.frame(width: 112)
                        Text(verbatim: shift ? "75%" : "15°–23°")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(shift ? Color(red: 0.44, green: 0.76, blue: 1.0) : .white.opacity(0.75))
                            .monospacedDigit()
                            .frame(width: 64)
                    }
                    .frame(height: 30)

                    Text(state.t(shift ? "onboarding.notch.sample_weather_shift" : "onboarding.notch.sample_weather_sunny"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .padding(.bottom, 10)
                }
                .padding(.horizontal, ear + 10)
                .frame(width: 284)

            case .dropShelf:
                VStack(spacing: 7) {
                    HStack {
                        Label(state.t("notch.drop.title"), systemImage: "tray.and.arrow.down.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.88))
                        Spacer()
                        Text(verbatim: "AirDrop")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(red: 0.36, green: 0.74, blue: 1.0))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Color(red: 0.36, green: 0.74, blue: 1.0).opacity(0.18), in: Capsule())
                    }
                    .padding(.top, 22)

                    HStack(spacing: 8) {
                        ForEach(["doc.text.fill", "photo.fill", "archivebox.fill"], id: \.self) { icon in
                            Image(systemName: icon)
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.86))
                                .frame(width: 66, height: 34)
                                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .padding(.bottom, 11)
                }
                .padding(.horizontal, ear + 14)
                .frame(width: 266)
            }
        }
        .background(Color.black, in: shape)
        .overlay(shape.stroke(Color.white.opacity(0.14), lineWidth: 0.65))
        .shadow(color: .black.opacity(0.48), radius: 12, y: 5)
    }

    private func onboardingFeatureToggle(_ title: String, showcase: OnboardingNotchShowcase?, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(
                get: { isOn.wrappedValue },
                set: { next in
                    isOn.wrappedValue = next
                    if next, let showcase {
                        selectShowcase(showcase, playOnHardwareNotch: false)
                    }
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
    }

    private func selectShowcase(_ item: OnboardingNotchShowcase, playOnHardwareNotch: Bool) {
        if reduceMotion {
            model.selectedShowcase = item
        } else {
            withAnimation(SaumMotion.smooth) {
                model.selectedShowcase = item
            }
        }
        guard playOnHardwareNotch, state.hasHardwareNotchScreen, state.prefs.notchIslandEnabled else { return }
        let effect: NotchPreviewEffect = switch item {
        case .music: .nowPlaying
        case .airpods: .airPodsConnect
        case .volume: .volumeUp
        case .weather: state.prefs.notchWeatherChangeAlerts ? .weatherRainCold : .weatherSunny
        case .dropShelf: .dropShelf
        }
        state.onPreviewNotchEffect?(effect)
    }

    private func showcaseSymbol(_ item: OnboardingNotchShowcase) -> String {
        switch item {
        case .music: return "music.note"
        case .airpods: return "airpodspro"
        case .volume: return "speaker.wave.2.fill"
        case .weather: return "cloud.sun.fill"
        case .dropShelf: return "tray.and.arrow.down.fill"
        }
    }

    private func showcaseTitleKey(_ item: OnboardingNotchShowcase) -> String {
        switch item {
        case .music: return "onboarding.notch.tab.music"
        case .airpods: return "onboarding.notch.tab.audio"
        case .volume: return "onboarding.notch.tab.hud"
        case .weather: return "onboarding.notch.tab.weather"
        case .dropShelf: return "onboarding.notch.tab.drop"
        }
    }

    // MARK: - Step 4: Optional Permissions (Apple Privacy & Transparency)

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepHeader(
                title: state.t("onboarding.permissions.title"),
                subtitle: state.t("onboarding.permissions.subtitle")
            )

            SurfaceCard(padding: 15) {
                VStack(spacing: 12) {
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
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.green)
                Text(state.t("onboarding.permissions.reassurance"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button {
                    state.onRefreshNotchStatus?()
                    state.onRefreshOverflowPermissions?()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5))
                        Text(state.t("settings.notch.refresh_status"))
                    }
                }
                .compactPillButton(.neutral)
            }
            .padding(.horizontal, 2)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 26)
        .padding(.top, 6)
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
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(granted ? Color.green : Color.accentColor)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill((granted ? Color.green : Color.accentColor).opacity(0.12))
                )

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                    Text(state.t("onboarding.permissions.optional_badge"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.readableSecondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.065), in: Capsule())
                }
                Text(reason)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if granted {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.green)
                    Text(state.t("settings.shelf.perm.granted"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.green)
                }
            } else {
                Button(state.t("settings.shelf.perm.authorize"), action: action)
                    .compactPillButton(.neutral)
            }
        }
    }

    // MARK: - Step 5: Keynote Finale ("Ready at the Edge")

    private var readyStep: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.green.opacity(colorScheme == .dark ? 0.16 : 0.10),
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
                        .frame(width: 82, height: 82)
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.44 : 0.16), radius: 14, y: 6)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white, Color.green)
                        .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                        .offset(x: 5, y: 3)
                }
            }
            .padding(.top, 12)

            VStack(spacing: 6) {
                Text(state.t("onboarding.ready.title"))
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .tracking(-0.4)
                Text(state.t("onboarding.ready.subtitle"))
                    .font(.system(size: 13))
                    .foregroundStyle(Color.readableSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SurfaceCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(state.t("settings.launch_at_login"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(state.t("onboarding.ready.login_hint"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.readableSecondary)
                        }
                        Spacer(minLength: 10)
                        Toggle("", isOn: Binding(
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
                    readyGestureRow(
                        badge: "⌥⌘L",
                        detail: state.t("onboarding.ready.gesture.lyrics.detail")
                    )
                }
            }
            .padding(.horizontal, 26)

            Spacer(minLength: 0)
        }
    }

    private func readyGestureRow(badge: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Text(badge)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(Color.primary.opacity(0.075))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.7)
                )
                .frame(minWidth: 112, alignment: .center)
            Text(detail)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func stepHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 21, weight: .bold, design: .rounded))
                .tracking(-0.3)
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

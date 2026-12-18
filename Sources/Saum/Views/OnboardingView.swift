import AppKit
import SwiftUI
import SaumCore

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
    @State private var entranceTask: Task<Void, Never>?
    @State private var stepRevealTask: Task<Void, Never>?
    @State private var permissionRefreshSpinNonce: Int = 0
    @State private var displayedStep: OnboardingStep?
    @State private var pageOpacity: Double = 1
    @State private var lastIconAnchorStep: OnboardingStep = .welcome

    var steps: [OnboardingStep] { model.steps }

    var currentStepIndex: Int {
        steps.firstIndex(of: model.currentStep) ?? 0
    }

    var isLastStep: Bool {
        model.currentStep == steps.last
    }

    var body: some View {
        ZStack {
            onboardingWindowSurface

            VStack(spacing: 0) {
                topProgressBar

                ZStack {
                    ForEach(steps, id: \.self) { step in
                        let selected = step == (displayedStep ?? model.currentStep)
                        Group {
                            switch step {
                            case .welcome: welcomeStep
                            case .permissions: permissionsStep
                            case .ready: readyStep
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(selected ? pageOpacity : 0)
                        .allowsHitTesting(selected && step == model.currentStep)
                        .disabled(!selected || step != model.currentStep)
                        .accessibilityHidden(!selected || step != model.currentStep)
                    }
                }
                .overlayPreferenceValue(OnboardingIconBounds.self) { bounds in
                    GeometryReader { proxy in
                        if let anchor = bounds[model.currentStep] ?? bounds[lastIconAnchorStep] ?? bounds[.welcome] {
                            sharedAppIcon(in: proxy[anchor])
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .clipped()

                SaumHairlineDivider(prominent: true)

                bottomNavigationBar
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            displayedStep = model.currentStep
            if model.currentStep == .welcome || model.currentStep == .ready {
                lastIconAnchorStep = model.currentStep
            }
            if reduceMotion {
                revealStage = 3
                setStepRevealStage(3, for: model.currentStep)
                markReadyBadgePoppedIfNeeded(for: model.currentStep)
            } else {
                startKeynoteEntrance()
                triggerStepReveal(for: model.currentStep)
            }
        }
        .onChange(of: model.currentStep) { _, newStep in
            if newStep == .welcome || newStep == .ready {
                lastIconAnchorStep = newStep
            }
            if newStep != .ready {
                model.readyBadgePopped = false
            }
            triggerStepReveal(for: newStep)
        }
        .onDisappear {
            entranceTask?.cancel()
            entranceTask = nil
            stepRevealTask?.cancel()
            stepRevealTask = nil
        }
    }

    var onboardingWindowSurface: some View {
        Color(nsColor: .windowBackgroundColor)
            .opacity(reduceTransparency ? 1.0 : (colorScheme == .dark ? 0.88 : 0.92))
            .ignoresSafeArea()
    }

    func startKeynoteEntrance() {
        entranceTask?.cancel()
        if reduceMotion {
            revealStage = 3
            return
        }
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

    func triggerStepReveal(for step: OnboardingStep) {
        stepRevealTask?.cancel()
        if reduceMotion {
            displayedStep = step
            pageOpacity = 1
            setStepRevealStage(3, for: step)
            markReadyBadgePoppedIfNeeded(for: step)
            return
        }
        stepRevealTask = Task { @MainActor in
            if displayedStep != step {
                // The icon starts moving on selection. Exchange the two text layers
                // once the outgoing one is clear and the icon has passed the title.
                withAnimation(.easeOut(duration: 0.075)) { pageOpacity = 0 }
                try? await Task.sleep(for: .milliseconds(step == .ready ? 125 : 80))
                guard !Task.isCancelled else { return }
                displayedStep = step
            }
            withAnimation(.easeOut(duration: 0.11)) { pageOpacity = 1 }
            if stepRevealStage(for: step) >= 3 {
                markReadyBadgePoppedIfNeeded(for: step)
                return
            }
            if (model.stepRevealStages[step.rawValue] ?? 0) < 1 {
                withAnimation(.spring(duration: 0.26, bounce: 0.08)) {
                    setStepRevealStage(1, for: step)
                }
            }
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            if (model.stepRevealStages[step.rawValue] ?? 0) < 2 {
                withAnimation(.spring(duration: 0.28, bounce: 0.10)) {
                    setStepRevealStage(2, for: step)
                }
            }
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.26, bounce: 0.14)) {
                setStepRevealStage(3, for: step)
                markReadyBadgePoppedIfNeeded(for: step)
            }
        }
    }

    func stepRevealStage(for step: OnboardingStep) -> Int {
        model.stepRevealStages[step.rawValue] ?? 0
    }

    func setStepRevealStage(_ stage: Int, for step: OnboardingStep) {
        model.stepRevealStages[step.rawValue] = max(model.stepRevealStages[step.rawValue] ?? 0, stage)
    }

    func markReadyBadgePoppedIfNeeded(for step: OnboardingStep) {
        if step == .ready {
            model.readyBadgePopped = true
        }
    }

    var readyBadgePopped: Bool {
        model.readyBadgePopped
    }

    // MARK: - Top & Bottom Chrome

    var topProgressBar: some View {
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
                    Button(state.t("onboarding.action.skip")) { onSkip() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .animation(reduceMotion ? nil : SaumMotion.gentle, value: isLastStep)
        }
        .padding(.horizontal, 28)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    var bottomNavigationBar: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                if let prev = OnboardingStepPlanner.previousStep(before: model.currentStep, in: steps) {
                    Button(state.t("onboarding.action.back")) {
                        go(to: prev, direction: -1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .transition(bottomLeftTransition)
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
                    .transition(bottomLeftTransition)
                }
            }

            Spacer()

            HStack(spacing: 3) {
                Text(verbatim: "\(currentStepIndex + 1)")
                    .monospacedDigit()
                    .contentTransition(.identity)
                Text(verbatim: "/ \(steps.count)")
                    .monospacedDigit()
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(Color.readableSecondary)
            .fixedSize()

            let next = OnboardingStepPlanner.nextStep(after: model.currentStep, in: steps)
            let advanceKey = model.currentStep == .welcome ? "onboarding.action.get_started" : "onboarding.action.next"
            Button {
                if let next {
                    go(to: next, direction: 1)
                } else {
                    onComplete()
                }
            } label: {
                HStack(spacing: 5) {
                    Text(state.t(next == nil ? "onboarding.action.finish" : advanceKey))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Image(systemName: next == nil ? "checkmark" : "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .frame(width: 132)
                .id(model.currentStep == .ready)
                .transition(.identity)
                .transaction { $0.animation = nil }
                .contentTransition(.identity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .animation(reduceMotion ? nil : SaumMotion.snappy, value: model.currentStep)
        .padding(.horizontal, 30)
        .padding(.vertical, 16)
    }

    private var bottomLeftTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.06)),
                removal: .opacity.animation(.easeIn(duration: 0.07))
            )
    }

    func go(to step: OnboardingStep, direction: CGFloat) {
        model.slideDirection = direction
        if step != .ready { model.readyBadgePopped = false }
        if reduceMotion {
            model.currentStep = step
        } else {
            withAnimation(SaumMotion.panel) {
                model.currentStep = step
            }
        }
        if step == .permissions { model.refreshStatus(state) }
    }

    // MARK: - Step 1: Welcome

    var welcomeStep: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 10)

            WelcomeEdgeHorizon(reduceMotion: reduceMotion, accessibilityLabel: state.t("onboarding.welcome.pillar.notch.title"))
                .opacity(revealStage >= 1 ? 1 : 0)
                .offset(y: revealStage >= 1 ? 0 : -6)

            Spacer(minLength: 18)

            VStack(spacing: 10) {
                Color.clear.frame(width: 92, height: 92)
                    .anchorPreference(key: OnboardingIconBounds.self, value: .bounds) { [.welcome: $0] }
                    .frame(height: 98)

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

    var welcomeVerticalHairline: some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        return Rectangle()
            .fill(Color.primary.opacity(isHighContrast ? 0.26 : 0.085))
            .frame(width: isHighContrast ? 1.0 : 0.5, height: 76)
            .padding(.top, 6)
    }

    func welcomeKeynoteColumn(symbol: String, accent: Color, title: String, detail: String) -> some View {
        VStack(alignment: .center, spacing: 7) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(accent)
                .frame(width: 32, height: 32)
                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous).strokeBorder(accent.opacity(0.20), lineWidth: 0.5))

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

    var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer(minLength: 10)

            stepHeader(
                title: state.t("onboarding.permissions.title"),
                subtitle: state.t("onboarding.permissions.subtitle")
            )
            .opacity(stepRevealStage(for: .permissions) >= 1 ? 1.0 : 0.0)
            .offset(y: stepRevealStage(for: .permissions) >= 1 ? 0 : 6)

            SurfaceCard(padding: 16) {
                VStack(spacing: 13) {
                    if model.permissions.contains(.screenRecording) {
                        onboardingPermissionRow(
                            symbol: "camera.viewfinder",
                            title: state.t("settings.shelf.perm.screen"),
                            reason: state.t("onboarding.permissions.screen.reason"),
                            granted: state.hasScreenRecordingPermission,
                            actionTitle: state.t("settings.shelf.perm.authorize"),
                            action: { state.onRequestScreenRecordingPermission?() }
                        )
                    }
                    if model.permissions.contains(.accessibility) {
                        onboardingPermissionRow(
                            symbol: "hand.tap",
                            title: state.t("settings.shelf.perm.accessibility"),
                            reason: accessibilityReason,
                            granted: state.hasAccessibilityPermission,
                            actionTitle: state.t("settings.shelf.perm.authorize"),
                            action: { state.onRequestAccessibilityPermission?() }
                        )
                    }
                    if model.permissions.contains(.calendar) {
                        onboardingPermissionRow(
                            symbol: "calendar",
                            title: state.t("settings.notch.perm.calendar"),
                            reason: state.t("onboarding.permissions.calendar.reason"),
                            granted: state.calendarAccessStatus == .authorized,
                            actionTitle: state.t(state.calendarAccessStatus == .denied ? "settings.shelf.perm.authorize" : "onboarding.permissions.calendar.connect"),
                            action: { state.onRequestCalendarAccess?() }
                        )
                    }
                    if model.permissions.contains(.location) {
                        onboardingPermissionRow(
                            symbol: "location",
                            title: state.t("settings.notch.weather.perm.title"),
                            reason: state.t("onboarding.permissions.location.reason"),
                            granted: state.weatherLocationAccessStatus == .authorized,
                            actionTitle: state.t(state.weatherLocationAccessStatus == .denied ? "settings.shelf.perm.authorize" : "onboarding.permissions.location.use"),
                            action: { state.onRequestWeatherLocationAccess?() }
                        )
                    }
                }
            }
            .scaleEffect(stepRevealStage(for: .permissions) >= 2 ? 1.0 : 0.985)
            .opacity(stepRevealStage(for: .permissions) >= 2 ? 1.0 : 0.0)
            .offset(y: stepRevealStage(for: .permissions) >= 2 ? 0 : 8)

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
                    model.refreshStatus(state)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .rotationEffect(.degrees(Double(permissionRefreshSpinNonce) * 360))
                            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12), value: permissionRefreshSpinNonce)
                        Text(state.t("settings.notch.refresh_status"))
                    }
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 2)
            .opacity(stepRevealStage(for: .permissions) >= 3 ? 1.0 : 0.0)
            .offset(y: stepRevealStage(for: .permissions) >= 3 ? 0 : 6)

            Spacer(minLength: 10)
        }
        .padding(.horizontal, 32)
    }

    var accessibilityReason: String {
        var reasons: [String] = []
        if state.prefs.menuBarShelfMode == .bartenderBar { reasons.append(state.t("settings.shelf.perm.accessibility.subtitle")) }
        if state.prefs.clipboardHistoryEnabled && state.prefs.clipboardAutoPaste { reasons.append(state.t("settings.clipboard.auto_paste.subtitle")) }
        if state.prefs.notchIslandEnabled && state.prefs.notchNotificationMode == .accessibilityBanner {
            reasons.append(state.t("settings.notch.perm.notif_ax.missing"))
        }
        return reasons.joined(separator: " ")
    }

    func onboardingPermissionRow(
        symbol: String,
        title: String,
        reason: String,
        granted: Bool,
        actionTitle: String,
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
                    Button(actionTitle, action: action)
                        .buttonStyle(.bordered)
                        .fixedSize()
                        .accessibilityLabel("\(title), \(actionTitle)")
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .animation(reduceMotion ? nil : SaumMotion.snappy, value: granted)
        }
    }

    // MARK: - Step 3: Ready

    var readyStep: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 14)

            Color.clear.frame(width: 84, height: 84)
                .anchorPreference(key: OnboardingIconBounds.self, value: .bounds) { [.ready: $0] }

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
            .opacity(stepRevealStage(for: .ready) >= 2 ? 1.0 : 0.0)
            .offset(y: stepRevealStage(for: .ready) >= 2 ? 0 : 6)

            Spacer(minLength: 20)

            SurfaceCard(padding: 16) {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(state.t("settings.launch_at_login"))
                                .font(.headline)
                            if let message = state.launchAtLoginMessage {
                                Text(message)
                                    .font(.subheadline)
                                    .foregroundStyle(SaumPalette.warning)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text(state.t("onboarding.ready.login_hint"))
                                    .font(.subheadline)
                                    .foregroundStyle(Color.readableSecondary)
                            }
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

                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 13) {
                        readyGestureRow(
                            badge: state.t("onboarding.ready.gesture.click.badge"),
                            detail: state.t("onboarding.ready.gesture.click.detail")
                        )
                        if state.prefs.menuBarShelfMode != .off {
                            readyGestureRow(
                                badge: state.t("onboarding.ready.gesture.shelf.badge"),
                                detail: state.t(state.prefs.menuBarShelfMode == .bartenderBar ? "onboarding.ready.gesture.shelf.detail" : "onboarding.ready.gesture.yield.detail")
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 32)
            .scaleEffect(stepRevealStage(for: .ready) >= 3 ? 1.0 : 0.985)
            .opacity(stepRevealStage(for: .ready) >= 3 ? 1.0 : 0.0)
            .offset(y: stepRevealStage(for: .ready) >= 3 ? 0 : 8)

            Spacer(minLength: 24)
        }
    }

    func readyGestureRow(badge: String, detail: String) -> some View {
        GridRow {
            Text(badge)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .gridColumnAlignment(.center)
                .background(RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous).fill(Color.primary.opacity(0.075)))
                .overlay(RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous).strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.5))
            Text(detail)
                .font(.callout)
                .foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func stepHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.largeTitle.bold())
            Text(subtitle)
                .font(.body)
                .foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func sharedAppIcon(in rect: CGRect) -> some View {
        let activeStep = model.currentStep
        let ready = activeStep == .ready
        let revealed = revealStage >= 1 || (ready && stepRevealStage(for: .ready) >= 1)
        return Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: rect.width, height: rect.height)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white, SaumPalette.normal)
                    .symbolEffect(.bounce.up.byLayer, options: .nonRepeating, value: reduceMotion ? false : readyBadgePopped)
                    .scaleEffect(readyBadgePopped ? 1.0 : 0.94)
                    .opacity(ready && readyBadgePopped ? 1 : 0)
                    .offset(x: 5, y: 3)
            }
            .scaleEffect(revealed ? 1 : 0.94)
            .position(x: rect.midX, y: rect.midY)
            .opacity(revealed && activeStep != .permissions ? 1 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: activeStep)
    }
}

private struct OnboardingIconBounds: PreferenceKey {
    static var defaultValue: [OnboardingStep: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [OnboardingStep: Anchor<CGRect>], nextValue: () -> [OnboardingStep: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

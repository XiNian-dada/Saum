import AppKit
import SwiftUI
import SaumCore

// MARK: - Onboarding Root View

/// Architecture: Sequences onboarding steps through model state and shares permission, motion, and icon geometry.
/// Performance: Reveal state is scoped to the current step and respects Reduce Motion without timers.
/// Troubleshooting: Check step identity, reveal stage, and permission refresh callbacks when progress appears stuck.
struct OnboardingView: View {
    @Bindable var state: AppState
    @Bindable var model: OnboardingModel
    let onSkip: () -> Void
    let onComplete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var revealStage: Int = 0
    @State private var entranceTask: Task<Void, Never>?
    @State private var stepRevealTask: Task<Void, Never>?
    @State private var permissionRefreshSpinNonce: Int = 0
    @State private var displayedStep: OnboardingStep?
    @State private var pageOpacity: Double = 1
    @State private var lastIconAnchorStep: OnboardingStep = .welcome

    var steps: [OnboardingStep] { model.steps }

    var body: some View {
        ZStack {
            onboardingWindowSurface

            OnboardingNavigationChrome(
                state: state,
                model: model,
                steps: steps,
                reduceMotion: reduceMotion,
                colorSchemeContrast: colorSchemeContrast,
                onSkip: onSkip,
                onComplete: onComplete
            ) {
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
            for (index, bounce) in [0.14, 0.10, 0.12].enumerated() {
                if index > 0 {
                    try? await Task.sleep(for: .milliseconds(60))
                    guard !Task.isCancelled else { return }
                }
                withAnimation(.spring(duration: 0.34, bounce: bounce)) { revealStage = index + 1 }
            }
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
            for (index, bounce) in [0.08, 0.10, 0.14].enumerated() {
                let stage = index + 1
                if stage == 3 || stepRevealStage(for: step) < stage {
                    withAnimation(.spring(duration: stage == 2 ? 0.28 : 0.26, bounce: bounce)) {
                        setStepRevealStage(stage, for: step)
                        if stage == 3 { markReadyBadgePoppedIfNeeded(for: step) }
                    }
                }
                if stage < 3 {
                    try? await Task.sleep(for: .milliseconds(45))
                    guard !Task.isCancelled else { return }
                }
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
                let pillars = [
                    ("menubar.rectangle", Color.accentColor, "onboarding.welcome.pillar.edge.title", "onboarding.welcome.pillar.edge.detail"),
                    ("macbook", Color.accentColor, "onboarding.welcome.pillar.notch.title", "onboarding.welcome.pillar.notch.detail"),
                    ("lock.shield.fill", SaumPalette.normal, "onboarding.welcome.pillar.privacy.title", "onboarding.welcome.pillar.privacy.detail")
                ]
                ForEach(pillars.indices, id: \.self) { index in
                    if index > 0 { welcomeVerticalHairline }
                    let pillar = pillars[index]
                    welcomeKeynoteColumn(symbol: pillar.0, accent: pillar.1, title: state.t(pillar.2), detail: state.t(pillar.3))
                }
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

            secondaryText(detail)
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
                let rows: [(permission: OnboardingPermission, symbol: String, titleKey: String, reason: String,
                            granted: Bool, actionTitle: String, action: () -> Void)] = [
                    (.screenRecording, "rectangle.dashed.badge.record", "settings.shelf.perm.screen",
                     state.t("onboarding.permissions.screen.reason"), state.hasScreenRecordingPermission,
                     state.t("settings.shelf.perm.authorize"), { state.onRequestScreenRecordingPermission?() }),
                    (.accessibility, "accessibility", "settings.shelf.perm.accessibility", accessibilityReason,
                     state.hasAccessibilityPermission, state.t("settings.shelf.perm.authorize"), { state.onRequestAccessibilityPermission?() }),
                    (.calendar, "calendar", "settings.notch.perm.calendar", state.t("onboarding.permissions.calendar.reason"),
                     state.calendarAccessStatus == .authorized,
                     state.t(state.calendarAccessStatus == .denied ? "settings.shelf.perm.authorize" : "onboarding.permissions.calendar.connect"),
                     { state.onRequestCalendarAccess?() }),
                    (.location, "location.fill", "settings.notch.weather.perm.title", state.t("onboarding.permissions.location.reason"),
                     state.weatherLocationAccessStatus == .authorized,
                     state.t(state.weatherLocationAccessStatus == .denied ? "settings.shelf.perm.authorize" : "onboarding.permissions.location.use"),
                     { state.onRequestWeatherLocationAccess?() })
                ]
                VStack(spacing: 13) {
                    ForEach(rows.indices.filter { model.permissions.contains(rows[$0].permission) }, id: \.self) { index in
                        let row = rows[index]
                        onboardingPermissionRow(symbol: row.symbol, title: state.t(row.titleKey), reason: row.reason,
                                                granted: row.granted, actionTitle: row.actionTitle, action: row.action)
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
                secondaryText(state.t("onboarding.permissions.reassurance"))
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
            Image(systemName: symbol)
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
                        .readableSecondaryText(font: .caption.weight(.medium))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.065), in: Capsule())
                }
                secondaryText(reason)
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
                } else {
                    Button(actionTitle, action: action)
                        .buttonStyle(.bordered)
                        .fixedSize()
                        .accessibilityLabel("\(title), \(actionTitle)")
                }
            }
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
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
                secondaryText(state.t("onboarding.ready.subtitle"), font: .body)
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
                                secondaryText(state.t("onboarding.ready.login_hint"))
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
            secondaryText(detail, font: .callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func secondaryText(_ text: String, font: Font = .subheadline) -> some View {
        Text(text)
            .readableSecondaryText(font: font)
    }

    func stepHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.largeTitle.bold())
            secondaryText(subtitle, font: .body)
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
                    .symbolEffect(.bounce.up.byLayer, options: .nonRepeating, value: reduceMotion ? false : model.readyBadgePopped)
                    .scaleEffect(model.readyBadgePopped ? 1.0 : 0.94)
                    .opacity(ready && model.readyBadgePopped ? 1 : 0)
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

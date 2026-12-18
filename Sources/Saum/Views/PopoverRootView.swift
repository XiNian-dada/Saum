import AppKit
import QuartzCore
import SwiftUI
import SaumCore

extension Notification.Name {
    static let saumFocusProcessSearch = Notification.Name("Saum.focusProcessSearch")
}

@MainActor
enum ProcessSearchFocusRequest {
    static var pendingForState: ObjectIdentifier?
}

struct PopoverRootView: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingReport = false

    private var isNonSearchTabSelected: Bool {
        switch state.selectedTab {
        case .overview, .battery, .fans: return true
        case .processes, .startup, .ports: return false
        }
    }

    private var canClosePopoverOnEscape: Bool {
        state.isPopoverOpen && isNonSearchTabSelected && !showingReport
            && !state.memoryReclaim.isPresented && !state.showQuitFanGuard
    }

    var body: some View {
        let modalAnimation: Animation? = reduceMotion ? nil : SaumMotion.panel
        let overlayTransition: AnyTransition = reduceMotion ? .identity : .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.988, anchor: .center)),
            removal: .opacity.combined(with: .scale(scale: 0.988, anchor: .center)).animation(.easeOut(duration: 0.10))
        )
        let mainTransition: AnyTransition = reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.988, anchor: .center)),
            removal: .opacity.animation(.easeOut(duration: 0.10))
        )

        ZStack {
            if showingReport {
                DiagnosticReportView(state: state) {
                    withAnimation(modalAnimation) { showingReport = false }
                }
                .background(Color(nsColor: .windowBackgroundColor))
                .zIndex(1)
                .transition(overlayTransition)
            } else if state.memoryReclaim.isPresented {
                MemoryReclaimView(state: state)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .zIndex(1)
                    .transition(overlayTransition)
            } else {
                mainBody.transition(mainTransition)
            }
        }
        .clipped()
        .animation(modalAnimation, value: showingReport)
        .animation(modalAnimation, value: state.memoryReclaim.isPresented)
        .onChange(of: showingReport) { _, visible in if visible { state.closeMemoryReclaim() } }
        .onChange(of: state.memoryReclaim.isPresented) { _, visible in if visible { showingReport = false } }
        .popoverWindowBackdrop(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
        .onAppear { state.motionBindings?.report = $showingReport }
    }

    var mainBody: some View {
        VStack(spacing: 0) {
            PopoverHeaderBar(state: state)
            PopoverBannersView(state: state)
            PopoverTabBar(state: state)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            SaumHairlineDivider(prominent: true)

            AppKitTabDeckView(state: state)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            SaumHairlineDivider(prominent: true)

            PopoverFooterBar(state: state) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { showingReport = true }
            }
        }
        .background {
            if state.isPopoverOpen, isNonSearchTabSelected, state.visibleTabs.contains(.processes) {
                Button(state.t("processes.search_placeholder"), action: focusProcessSearchFromGlobalShortcut)
                    .keyboardShortcut("f", modifiers: .command).hidden()
            }
            if canClosePopoverOnEscape {
                Button(state.t("feedback.dismiss"), action: handleNonSearchEscape)
                    .keyboardShortcut(.cancelAction).hidden()
            }
        }
        .onExitCommand(perform: handleNonSearchEscape)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.showQuitFanGuard)
    }

    private func focusProcessSearchFromGlobalShortcut() {
        guard state.isPopoverOpen, !showingReport, !state.memoryReclaim.isPresented,
              state.visibleTabs.contains(.processes) else { return }
        ProcessSearchFocusRequest.pendingForState = ObjectIdentifier(state)
        state.selectedTab = .processes
        NotificationCenter.default.post(name: .saumFocusProcessSearch, object: state)
    }

    private func handleNonSearchEscape() {
        guard canClosePopoverOnEscape else { return }
        let window = AppDelegate.sharedDelegate.popover?.contentViewController?.view.window
        guard window?.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        AppDelegate.sharedDelegate.popover?.performClose(nil)
    }
}

// MARK: - Isolated Subviews (Prevent 2-second vitals ticks from re-rendering chrome/tabs)

struct PopoverHeaderBar: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
                Text(state.t("app.title"))
                    .font(.headline)
            }
            .help("\(state.t("app.title")) — \(state.t("app.tagline"))")

            HealthPill(
                criticalCount: state.criticalAnomalyCount,
                warningCount: state.warningAnomalyCount,
                state: state,
                onTap: {
                    state.jumpToAlertsOverview()
                }
            )

            Spacer()
            HStack(spacing: 4) {
                PopoverPinButton(state: state)
                Group {
                    Menu {
                        Picker(state.t("keep_awake.title"), selection: Binding(
                            get: { PopoverKeepAwakeMenu.selectedOptionID(state.keepAwakeState) ?? "" },
                            set: { selectedID in
                                guard let option = PopoverKeepAwakeMenu.options.first(where: { $0.id == selectedID }) else { return }
                                switch option {
                                case .timed(let seconds, _): state.startKeepAwake(duration: seconds)
                                case .indefinite: state.startKeepAwakeIndefinitely()
                                }
                            }
                        )) {
                            ForEach(PopoverKeepAwakeMenu.options) { option in
                                Text(state.t(option.titleKey)).tag(option.id)
                            }
                        }
                        if state.keepAwakeState != nil {
                            Button(state.t("keep_awake.stop"), role: .destructive) {
                                state.stopKeepAwake(reason: .manual)
                            }
                        }
                        Toggle(state.t("keep_awake.prevent_display_sleep"), isOn: Binding(
                            get: { state.prefs.keepAwakePreventDisplaySleep },
                            set: { state.setKeepAwakePreventDisplaySleep($0) }
                        ))
                    } label: {
                        Image(systemName: state.keepAwakeState != nil ? "cup.and.saucer.fill" : "cup.and.saucer")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(
                                state.keepAwakeState != nil
                                    ? SaumPalette.warning
                                    : Color.readableSecondary
                            )
                            .popoverTool()
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .help(state.keepAwakeState?.formattedStatusSummary(at: Date(), language: state.language) ?? state.t("keep_awake.help"))
                    .accessibilityLabel(state.t("keep_awake.title"))

                    Menu {
                        Picker(state.t("settings.section.profiles"), selection: Binding(
                            get: { state.activeSystemProfile },
                            set: { if let profile = $0 { state.applySystemProfile(profile) } }
                        )) {
                            ForEach(SystemProfile.allCases) { profile in
                                Label(state.t(profile.titleKey), systemImage: profile.symbolName)
                                    .tag(Optional(profile))
                            }
                        }
                    } label: {
                        Image(systemName: state.activeSystemProfile?.symbolName ?? "slider.horizontal.3")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Color.readableSecondary)
                            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                            .popoverTool()
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .help(state.t("settings.section.profiles"))
                    .accessibilityLabel(state.t("settings.section.profiles"))

                    Button {
                        state.openSettings(section: state.hasAvailableUnignoredUpdate ? .general : nil)
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Color.readableSecondary)
                            .overlay(alignment: .topTrailing) {
                                if state.hasAvailableUnignoredUpdate {
                                    Circle()
                                        .fill(Color.accentColor)
                                        .frame(width: 6, height: 6)
                                        .offset(x: 3, y: -2)
                                }
                            }
                            .popoverTool()
                    }
                    .keyboardShortcut(",", modifiers: .command)
                    .help(
                        state.availableUnignoredUpdate.map {
                            state.f("header.settings.update_help_fmt", $0.displayVersion)
                        } ?? state.t("settings.title")
                    )
                    .accessibilityLabel(state.t("settings.title"))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }
}

struct PopoverKeepAwakeMenu: View {
    let state: AppState
    let dismiss: () -> Void

    static let warmGold = SaumPalette.warning

    enum Option: Identifiable {
        case timed(seconds: TimeInterval, titleKey: String)
        case indefinite

        var id: String {
            switch self {
            case .timed(let seconds, _): return "timed-\(Int(seconds))"
            case .indefinite: return "indefinite"
            }
        }

        var titleKey: String {
            switch self {
            case .timed(_, let titleKey): return titleKey
            case .indefinite: return "keep_awake.preset.indefinite"
            }
        }

        var symbolName: String {
            switch self {
            case .timed: return "timer"
            case .indefinite: return "infinity"
            }
        }
    }

    static let options: [Option] = [
        .timed(seconds: 30 * 60, titleKey: "keep_awake.preset.30m"),
        .timed(seconds: 60 * 60, titleKey: "keep_awake.preset.1h"),
        .timed(seconds: 2 * 60 * 60, titleKey: "keep_awake.preset.2h"),
        .indefinite
    ]

    static func selectedOptionID(_ state: KeepAwakeState?) -> String? {
        guard let state else { return nil }
        switch state.mode {
        case .timed(let duration, _, _):
            return options.first {
                if case .timed(let target, _) = $0 { return abs(duration - target) < 1 }
                return false
            }?.id
        case .indefinite:
            return options.first {
                if case .indefinite = $0 { return true }
                return false
            }?.id
        case .untilProcessExits:
            return nil
        }
    }

    func isSelected(_ option: Option) -> Bool {
        guard let active = state.keepAwakeState else { return false }
        switch (option, active.mode) {
        case (.timed(let target, _), .timed(let duration, _, _)):
            return abs(duration - target) < 1
        case (.indefinite, .indefinite):
            return true
        default:
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: state.keepAwakeState != nil ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(state.keepAwakeState != nil ? Self.warmGold : Color.readableSecondary)
                Text(state.t("keep_awake.title"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)
            }
            .padding(.horizontal, 8)
            .padding(.top, 2)

            if let active = state.keepAwakeState {
                Group {
                    if case .timed = active.mode {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(active.formattedStatusSummary(at: context.date, language: state.language))
                        }
                    } else {
                        Text(active.formattedStatusSummary(at: Date(), language: state.language))
                    }
                }
                .font(.caption2)
                .foregroundStyle(Color.readableSecondary)
                .monospacedDigit()
                .lineLimit(2)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

                Button {
                    state.stopKeepAwake(reason: .manual)
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.circle.fill")
                            .font(.callout)
                            .foregroundStyle(Self.warmGold)
                            .frame(width: 18)
                        Text(state.t("keep_awake.stop"))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        ZStack {
                            RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
                                .fill(Self.warmGold.opacity(0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
                                        .strokeBorder(Self.warmGold.opacity(0.24), lineWidth: 0.6)
                                )
                            HoverHighlightBackdrop(cornerRadius: SaumRadius.menuItem, hoverAlpha: 0.075)
                        }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider()
                    .padding(.vertical, 2)
            }

            ForEach(Self.options) { option in
                let selected = isSelected(option)
                Button {
                    switch option {
                    case .timed(let seconds, _):
                        state.startKeepAwake(duration: seconds)
                    case .indefinite:
                        state.startKeepAwakeIndefinitely()
                    }
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: option.symbolName)
                            .font(.callout)
                            .foregroundStyle(selected ? Self.warmGold : Color.readableSecondary)
                            .frame(width: 18)
                        Text(state.t(option.titleKey))
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Self.warmGold)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        ZStack {
                            RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
                                .fill(selected ? Self.warmGold.opacity(0.12) : Color.clear)
                                .overlay(
                                    RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
                                        .strokeBorder(selected ? Self.warmGold.opacity(0.28) : .clear, lineWidth: 0.6)
                                )
                            HoverHighlightBackdrop(cornerRadius: SaumRadius.menuItem, hoverAlpha: 0.075)
                        }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Divider()
                .padding(.vertical, 2)

            HStack(spacing: 8) {
                Image(systemName: state.prefs.keepAwakePreventDisplaySleep ? "sun.max.fill" : "moon.zzz")
                    .font(.caption)
                    .foregroundStyle(state.prefs.keepAwakePreventDisplaySleep ? Self.warmGold : Color.readableSecondary)
                    .frame(width: 18)
                Text(state.t("keep_awake.prevent_display_sleep"))
                    .font(.caption)
                    .foregroundStyle(Color.readableSecondary)
                Spacer(minLength: 6)
                Toggle(state.t("keep_awake.prevent_display_sleep"), isOn: Binding(
                    get: { state.prefs.keepAwakePreventDisplaySleep },
                    set: { state.setKeepAwakePreventDisplaySleep($0) }
                ))
                .labelsHidden()
                .accessibilityLabel(state.t("keep_awake.prevent_display_sleep"))
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .padding(8)
        .frame(width: 224)
    }
}

struct PopoverBannersView: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if let feedback = state.actionFeedback {
                feedbackBanner(feedback, isError: state.actionFeedbackIsError)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .appleReveal)
            }

            if state.showQuitFanGuard {
                quitGuardBanner
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .appleReveal)
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.actionFeedback)
    }

    func feedbackBanner(_ text: String, isError: Bool) -> some View {
        let accentColor: Color = isError ? SaumPalette.critical : SaumPalette.normal

        return SurfaceCard(padding: 10, tint: accentColor) {
            HStack(spacing: 8) {
                Image(systemName: isError ? "exclamationmark.octagon.fill" : "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(accentColor)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button {
                    state.clearTransientActionFeedback()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                        .frame(width: 24, height: 24)
                        .background(HoverHighlightBackdrop(isCapsule: true, hoverAlpha: 0.08))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.t("feedback.dismiss"))
                .help(state.t("feedback.dismiss"))
            }
        }
    }

    var quitGuardBanner: some View {
        let titleKey: String
        if state.hasManualFans && state.hasActiveBatteryOverride {
            titleKey = "quit_guard.both_title"
        } else if state.hasActiveBatteryOverride {
            titleKey = "quit_guard.battery_title"
        } else {
            titleKey = "quit_guard.title"
        }

        return SurfaceCard(padding: 12, tint: SaumPalette.warning) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(SaumPalette.warning)
                    Text(state.t(titleKey))
                        .font(.headline)
                        .foregroundStyle(.primary)
                }
                HStack(spacing: 8) {
                    Button(state.t("quit_guard.restore_safe")) {
                        state.restoreSafeOverridesAndQuit()
                    }
                    .compactPillButton(.prominent)
                    .disabled(state.isApplyingFan || state.isApplyingBattery)

                    Button(state.t("quit_guard.keep_and_quit")) {
                        state.quitKeepingOverrides()
                    }
                    .compactPillButton(.neutral)

                    Spacer()

                    Button(state.t("quit_guard.cancel")) {
                        state.showQuitFanGuard = false
                    }
                    .compactPillButton(.neutral)
                }
            }
        }
    }
}

/// Native macOS 26 Liquid Glass capsule tab bar with a pure CoreAnimation `CASpringAnimation`
/// selection pill and zero-ViewGraph `CALayer` hover highlights (0 SwiftUI animation frames).
struct PopoverTabBar: View {
    let state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tabs = state.visibleTabs
        let selectedIndex = tabs.firstIndex(of: state.selectedTab) ?? 0
        let isHighContrast = (colorSchemeContrast == .increased)

        HStack(spacing: 2) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                let isSelected = (state.selectedTab == tab)
                let alertLevel = tabAlertLevel(for: tab)

                Button {
                    guard state.selectedTab != tab else { return }
                    state.selectedTab = tab
                } label: {
                    HStack(spacing: 3) {
                        Text(tabTitle(for: tab))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(isSelected ? Color.primary : Color.readableSecondary)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isSelected)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                        if let alertLevel {
                            Image(systemName: alertLevel == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(alertLevel == .critical ? SaumPalette.critical : SaumPalette.warning)
                                .fixedSize()
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .padding(.vertical, 7.5)
                    .padding(.horizontal, 3)
                    .contentShape(Capsule())
                    .background(HoverHighlightBackdrop(isCapsule: true, hoverAlpha: colorScheme == .dark ? 0.065 : 0.050))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .accessibilityLabel(tabTitle(for: tab))
                .accessibilityValue(alertLevel.map { state.t($0 == .critical ? "health.label.critical" : "health.label.warning") } ?? "")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .background(
            TabSlidingPillBackdrop(
                tabCount: max(1, tabs.count),
                selectedIndex: selectedIndex,
                isDark: colorScheme == .dark,
                highContrast: isHighContrast,
                reduceMotion: reduceMotion
            )
            .allowsHitTesting(false)
        )
        .padding(4)
        .background(
            Color.clear
                .liquidGlassSurface(in: Capsule(), tint: nil, interactive: false)
                .allowsHitTesting(false)
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    Color.primary.opacity(isHighContrast ? 0.34 : (colorScheme == .dark ? 0.12 : 0.10)),
                    lineWidth: isHighContrast ? 1.0 : 0.6
                )
                .allowsHitTesting(false)
        )
    }

    func tabTitle(for tab: AppState.Tab) -> String {
        switch tab {
        case .overview: return state.t("tab.overview")
        case .processes: return state.t("tab.processes")
        case .battery: return state.t("tab.battery")
        case .fans: return state.t("tab.fans")
        case .startup: return state.t("tab.startup")
        case .ports: return state.t("tab.ports")
        }
    }

    func tabAlertLevel(for tab: AppState.Tab) -> HealthLevel? {
        let level: HealthLevel?
        switch tab {
        case .overview, .battery, .fans:
            // Reserve tab warning/critical indicators strictly for real anomalies, not user-chosen modes like manual fans or charge limits.
            level = nil
        case .processes: level = state.processesAlertLevel
        case .startup: level = state.startupAlertLevel
        case .ports: level = state.portsLogsAlertLevel
        }
        switch level {
        case .critical, .warning: return level
        case .healthy, .none: return nil
        }
    }
}

struct PopoverFooterBar: View {
    let state: AppState
    let showReport: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            PopoverRefreshButton(state: state)

            Spacer()

            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button(action: showReport) {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.text")
                            Text(state.t("report.preview"))
                        }
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)

                    Menu {
                        Button(state.t("settings.title")) { state.openSettings() }
                        Button(state.t("menu.check_for_updates")) { state.openSettingsForUpdateCheck() }
                        Button(state.t("memory.reclaim.menu_item")) { state.openMemoryReclaim() }
                        Button(state.t("cleaning.title")) { AppDelegate.sharedDelegate.toggleCleaningMode() }
                        Divider()
                        Button(state.t("footer.quit"), role: .destructive) { state.requestQuit() }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.callout.weight(.medium))
                            .frame(width: 14, height: 14)
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .fixedSize()
                    .help(state.t("footer.more"))
                    .accessibilityLabel(state.t("footer.more"))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct DiagnosticReportView: View {
    let state: AppState
    let close: () -> Void
    @State private var redacted = true
    @State private var summary = ""
    @State private var full = ""
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(state.t("report.preview"))
                    .font(.title3.weight(.semibold))
                Spacer()
                Button(state.t("settings.done"), action: close)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            SaumHairlineDivider(prominent: true)

            VStack(alignment: .leading, spacing: 12) {
                SurfaceCard(padding: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(state.t("report.hide_identifiers"), isOn: $redacted)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.callout)

                        SaumHairlineDivider()

                        ScrollView {
                            Text(redacted ? summary : full)
                                .font(.caption.monospaced())
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .background(
                            RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
                                .fill(Color.primary.opacity(0.045))
                                .overlay(
                                    RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
                                )
                        )
                    }
                }

                HStack {
                    Spacer()
                    Button(state.t(copied ? "footer.copied" : "footer.copy_report")) {
                        SystemActions.copyToClipboard(redacted ? summary : full)
                        copied = true
                    }
                    .compactPillButton(copied ? .positive : .prominent)
                    .disabled(summary.isEmpty)
                }
            }
            .padding(16)
        }
        .onAppear {
            summary = state.diagnosticReport(redacted: true)
            full = state.diagnosticReport(redacted: false)
        }
        .onChange(of: redacted) { _, _ in copied = false }.modifier(DiagnosticCopyFeedbackReset(copied: $copied))
    }
}

struct FooterTimestampLabel: View {
    let state: AppState

    var timestamp: Date? {
        switch state.selectedTab {
        case .startup: return state.lastStartupAuditAt
        case .ports:
            switch state.selectedPortsSection {
            case .ports: return state.lastPortsAuditAt
            case .logs: return state.lastLogsAuditAt
            case .caches: return state.lastCacheAuditAt
            }
        default: return state.lastUpdated
        }
    }

    var body: some View {
        if let updated = timestamp {
            Text(state.f("footer.updated", updated.formatted(date: .omitted, time: .standard)))
                .font(.subheadline)
                .foregroundStyle(Color.readableSecondary)
                .monospacedDigit()
        } else {
            Text(state.t("footer.sampling"))
                .font(.subheadline)
                .foregroundStyle(Color.readableSecondary)
        }
    }
}

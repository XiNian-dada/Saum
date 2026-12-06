import AppKit
import QuartzCore
import SwiftUI
import SaumCore

struct PopoverRootView: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingReport = false

    var body: some View {
        let overlayTransition: AnyTransition = reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity
                .combined(with: .offset(x: 34))
                .combined(with: .scale(scale: 0.985, anchor: .trailing)),
            removal: .opacity
                .combined(with: .offset(x: 28))
                .combined(with: .scale(scale: 0.985, anchor: .trailing))
                .animation(.easeOut(duration: 0.16))
        )
        let mainTransition: AnyTransition = reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity
                .combined(with: .offset(x: -16))
                .combined(with: .scale(scale: 0.965, anchor: .leading)),
            removal: .opacity
                .combined(with: .offset(x: -16))
                .combined(with: .scale(scale: 0.965, anchor: .leading))
                .animation(.easeOut(duration: 0.16))
        )

        ZStack {
            if showingReport {
                DiagnosticReportView(state: state) {
                    withAnimation(reduceMotion ? nil : SaumMotion.panel) {
                        showingReport = false
                    }
                }
                .transition(overlayTransition)
            } else {
                mainBody
                    .transition(mainTransition)
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : SaumMotion.panel, value: showingReport)
        .popoverWindowBackdrop(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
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
                withAnimation(reduceMotion ? nil : SaumMotion.panel) {
                    showingReport = true
                }
            }
        }
    }
}

// MARK: - Isolated Subviews (Prevent 2-second vitals ticks from re-rendering chrome/tabs)

struct PopoverHeaderBar: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var refreshSpinCount = 0
    @State private var showProfilesPopover = false
    @State private var showKeepAwakePopover = false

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

            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        showKeepAwakePopover.toggle()
                    } label: {
                        Image(systemName: state.keepAwakeState != nil ? "cup.and.saucer.fill" : "cup.and.saucer")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(
                                state.keepAwakeState != nil
                                    ? Color(red: 0.96, green: 0.72, blue: 0.26)
                                    : Color.primary
                            )
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.regular)
                    .tint(state.keepAwakeState != nil ? Color(red: 0.96, green: 0.72, blue: 0.26) : nil)
                    .help(state.keepAwakeState?.formattedStatusSummary(at: Date(), language: state.language) ?? state.t("keep_awake.help"))
                    .accessibilityLabel(state.t("keep_awake.title"))
                    .popover(isPresented: $showKeepAwakePopover, arrowEdge: .bottom) {
                        PopoverKeepAwakeMenu(state: state) {
                            showKeepAwakePopover = false
                        }
                    }

                    Button {
                        showProfilesPopover.toggle()
                    } label: {
                        Image(systemName: state.activeSystemProfile?.symbolName ?? "slider.horizontal.3")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.regular)
                    .help(state.t("settings.section.profiles"))
                    .accessibilityLabel(state.t("settings.section.profiles"))
                    .popover(isPresented: $showProfilesPopover, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(state.t("settings.section.profiles"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.readableSecondary)
                                .padding(.horizontal, 8)
                                .padding(.top, 2)
                                .padding(.bottom, 4)
                            ForEach(SystemProfile.allCases) { profile in
                                let selected = state.activeSystemProfile == profile
                                Button {
                                    state.applySystemProfile(profile)
                                    showProfilesPopover = false
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: profile.symbolName)
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(selected ? Color.accentColor : Color.readableSecondary)
                                            .frame(width: 16)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(state.t(profile.titleKey))
                                                .font(.callout.weight(.medium))
                                                .foregroundStyle(.primary)
                                            Text(state.t(profile.subtitleKey))
                                                .font(.caption)
                                                .foregroundStyle(Color.readableSecondary)
                                        }
                                        Spacer(minLength: 8)
                                        if selected {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(
                                        ZStack {
                                            RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
                                                .fill(selected ? Color.accentColor.opacity(0.12) : Color.clear)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
                                                        .strokeBorder(selected ? Color.accentColor.opacity(0.24) : .clear, lineWidth: 0.6)
                                                )
                                            HoverHighlightBackdrop(cornerRadius: SaumRadius.menuItem, hoverAlpha: 0.075)
                                        }
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                        .frame(width: 224)
                    }

                    Button {
                        if !reduceMotion {
                            withAnimation(.spring(duration: 0.50, bounce: 0.16)) {
                                refreshSpinCount += 1
                            }
                        }
                        state.refreshAllNow()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                            .rotationEffect(.degrees(reduceMotion ? 0 : Double(refreshSpinCount) * 360))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.regular)
                    .keyboardShortcut("r", modifiers: .command)
                    .help(state.t("header.refresh.help"))
                    .accessibilityLabel(state.t("header.refresh.help"))

                    Button {
                        if state.hasAvailableUnignoredUpdate {
                            state.selectedSettingsSection = .general
                        }
                        state.showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                            .overlay(alignment: .topTrailing) {
                                if state.hasAvailableUnignoredUpdate {
                                    Circle()
                                        .fill(Color.accentColor)
                                        .frame(width: 6, height: 6)
                                        .offset(x: 3, y: -2)
                                }
                            }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.regular)
                    .keyboardShortcut(",", modifiers: .command)
                    .help(
                        state.availableUnignoredUpdate.map {
                            state.f("header.settings.update_help_fmt", $0.displayVersion)
                        } ?? state.t("settings.title")
                    )
                    .accessibilityLabel(state.t("settings.title"))
                }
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

    static let warmGold = Color(red: 0.96, green: 0.72, blue: 0.26)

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

    let options: [Option] = [
        .timed(seconds: 30 * 60, titleKey: "keep_awake.preset.30m"),
        .timed(seconds: 60 * 60, titleKey: "keep_awake.preset.1h"),
        .timed(seconds: 2 * 60 * 60, titleKey: "keep_awake.preset.2h"),
        .indefinite
    ]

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
                .foregroundStyle(Self.warmGold)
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

            ForEach(options) { option in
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
                Toggle("", isOn: Binding(
                    get: { state.prefs.keepAwakePreventDisplaySleep },
                    set: { state.setKeepAwakePreventDisplaySleep($0) }
                ))
                .labelsHidden()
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
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .appleReveal)
            }

            if state.showQuitFanGuard {
                quitGuardBanner
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .appleReveal)
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.actionFeedback)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.showQuitFanGuard)
    }

    func feedbackBanner(_ text: String, isError: Bool) -> some View {
        let accentColor: Color = isError ? .red : .green

        return SurfaceCard(padding: 10, tint: accentColor) {
            HStack(spacing: 8) {
                Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(accentColor)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button {
                    state.actionFeedback = nil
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

        return SurfaceCard(padding: 12, tint: .orange) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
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
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)

                        if let alertLevel {
                            Image(systemName: alertLevel == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(alertLevel == .critical ? SaumPalette.critical : SaumPalette.warning)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7.5)
                    .padding(.horizontal, 4)
                    .contentShape(Capsule())
                    .background(
                        HoverHighlightBackdrop(
                            isCapsule: true,
                            hoverAlpha: colorScheme == .dark ? 0.065 : 0.050
                        )
                    )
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
        case .overview:
            return state.t("tab.overview")
        case .processes:
            return state.t("tab.processes")
        case .battery:
            return state.t("tab.battery")
        case .fans:
            return state.t("tab.fans")
        case .startup:
            return state.t("tab.startup")
        case .ports:
            return state.t("tab.ports")
        }
    }

    func tabAlertLevel(for tab: AppState.Tab) -> HealthLevel? {
        let level: HealthLevel?
        switch tab {
        case .overview, .battery, .fans:
            // Reserve tab warning/critical indicators strictly for real anomalies, not user-chosen modes like manual fans or charge limits.
            level = nil
        case .processes:
            level = state.processesAlertLevel
        case .startup:
            level = state.startupAlertLevel
        case .ports:
            level = state.portsLogsAlertLevel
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
            FooterTimestampLabel(state: state)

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
                        Button(state.t("settings.title")) {
                            state.showSettings = true
                        }
                        Button(state.t("menu.check_for_updates")) {
                            state.openSettingsForUpdateCheck()
                        }
                        Divider()
                        Button(state.t("footer.quit"), role: .destructive) {
                            state.requestQuit()
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.callout.weight(.medium))
                            .frame(width: 14, height: 14)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        ZStack {
                            Capsule().fill(Color.primary.opacity(0.07))
                            HoverHighlightBackdrop(isCapsule: true, hoverAlpha: 0.08)
                        }
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                    )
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
                    .font(.system(size: 14.5, weight: .semibold))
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
        .onChange(of: redacted) { _, _ in copied = false }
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

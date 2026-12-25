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

/// Owns the popover surface and its modal routing.
///
/// The main surface renders tabs through the AppKit-level two-tab LRU hosting deck, which keeps
/// only the current and previous tab hosts warm. Diagnostic reports and memory reclaim use the
/// mutually exclusive overlay route here, while AppKit sheet and modal confirmations keep priority.
struct PopoverRootView: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingReport = false
    @State private var pendingHardwareChange: ManualHardwareChange?

    private var isNonSearchTabSelected: Bool {
        switch state.selectedTab {
        case .overview, .battery, .fans: return true
        case .processes, .startup, .ports: return false
        }
    }

    private var showsDisks: Bool {
        state.isPopoverOpen && state.prefs.showOverviewDisk
    }

    private var canClosePopoverOnEscape: Bool {
        state.isPopoverOpen && isNonSearchTabSelected && !showingReport
            && !state.memoryReclaim.isPresented && state.disks.selection == nil && !state.showQuitFanGuard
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
            } else if let volume = state.disks.selection {
                DiskDetailView(state: state, volume: volume)
                    .id(volume.id)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .zIndex(1)
                    .transition(overlayTransition)
            } else {
                mainBody.transition(mainTransition)
            }
        }
        .clipped()
        .background {
            if showsDisks { DiskOverviewSampling(disks: state.disks) }
            TrustedAppleDeviceSampling(state: state)
        }
        // A change in appearance can remount the background while the disk is still selected.
        .onChange(of: showsDisks) { _, visible in
            if !visible { state.disks.update([]) }
        }
        .animation(modalAnimation, value: state.disks.selection?.id)
        .animation(modalAnimation, value: showingReport)
        .animation(modalAnimation, value: state.memoryReclaim.isPresented)
        .onChange(of: showingReport) { _, visible in if visible { state.closeMemoryReclaim() } }
        .onChange(of: state.memoryReclaim.isPresented) { _, visible in if visible { showingReport = false } }
        .popoverWindowBackdrop(colorScheme: colorScheme, reduceTransparency: reduceTransparency)
        .onAppear { state.motionBindings?.report = $showingReport }
        .manualHardwareChangeConfirmation(state: state, request: $pendingHardwareChange) { change in
            guard case .systemProfile(let profile) = change else { return }
            state.applySystemProfile(profile, confirmedHardwareChange: true)
        }
    }

    var mainBody: some View {
        VStack(spacing: 0) {
            PopoverHeaderBar(state: state, pendingHardwareChange: $pendingHardwareChange)
            PopoverBannersView(state: state)
            PopoverTabBar(state: state)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            SaumHairlineDivider(prominent: true)

            AppKitTabDeckView(state: state)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            SaumHairlineDivider(prominent: true)

            PopoverFooterBar(state: state) {
                withAnimation(reduceMotion ? nil : SaumMotion.panel) { showingReport = true }
            }
        }
        .background {
            PopoverGlobalShortcuts(
                state: state,
                showingReport: showingReport,
                onFocusProcessSearch: focusProcessSearchFromGlobalShortcut,
                onEscape: handleNonSearchEscape
            )
        }
        .onExitCommand(perform: handleNonSearchEscape)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.showQuitFanGuard)
    }

    private func focusProcessSearchFromGlobalShortcut() {
        guard state.isPopoverOpen, isNonSearchTabSelected, !showingReport, !state.memoryReclaim.isPresented,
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

private struct PopoverGlobalShortcuts: View {
    let state: AppState
    let showingReport: Bool
    let onFocusProcessSearch: () -> Void
    let onEscape: () -> Void

    private var isNonSearchTabSelected: Bool {
        switch state.selectedTab {
        case .overview, .battery, .fans: return true
        case .processes, .startup, .ports: return false
        }
    }

    private var canFocusProcessSearch: Bool {
        state.isPopoverOpen && isNonSearchTabSelected && !showingReport
            && !state.memoryReclaim.isPresented && state.visibleTabs.contains(.processes)
    }

    private var canCloseOnEscape: Bool {
        state.isPopoverOpen && isNonSearchTabSelected && !showingReport
            && !state.memoryReclaim.isPresented && state.disks.selection == nil && !state.showQuitFanGuard
    }

    var body: some View {
        ZStack {
            Button(state.t("processes.search_placeholder"), action: onFocusProcessSearch)
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!canFocusProcessSearch)
                .hidden()
            Button(state.t("feedback.dismiss"), action: onEscape)
                .keyboardShortcut(.cancelAction)
                .disabled(!canCloseOnEscape)
                .hidden()
        }
    }
}

private struct TrustedAppleDeviceSampling: View {
    let state: AppState

    private var isActive: Bool {
        state.prefs.showTrustedAppleDevices && state.isPopoverOpen && !state.showSettings
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .task(id: isActive) {
                guard isActive else { return }
                await state.trustedAppleDevices.monitorWhileVisible()
            }
    }
}

// MARK: - Isolated Subviews (Prevent 2-second vitals ticks from re-rendering chrome/tabs)

struct PopoverHeaderBar: View {
    let state: AppState
    @Binding var pendingHardwareChange: ManualHardwareChange?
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
                                    ? Color.accentColor
                                    : Color.readableSecondary
                            )
                            .popoverTool()
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .help(state.keepAwakeState?.formattedStatusSummary(at: Date(), language: state.language) ?? state.t("keep_awake.help"))
                    .accessibilityLabel(state.t("keep_awake.title"))

                    Menu {
                        if let profile = state.activeSystemProfile, let status = state.systemProfileStatus {
                            Text(state.f("settings.profiles.selection_fmt", state.t(profile.titleKey), state.t(status.titleKey)))
                            Divider()
                        }
                        ForEach(SystemProfile.allCases) { profile in
                            Button {
                                if state.requiresHardwareConfirmation(for: profile) {
                                    pendingHardwareChange = .systemProfile(profile)
                                } else {
                                    state.applySystemProfile(profile)
                                }
                            } label: {
                                Label(state.t(profile.titleKey), systemImage: profile.symbolName)
                            }
                            .disabled(state.systemProfileBusy)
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let tabs = state.visibleTabs
        let selectedIndex = tabs.firstIndex(of: state.selectedTab) ?? 0
        let isHighContrast = (colorSchemeContrast == .increased)

        let track = HStack(spacing: 2) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                let isSelected = (state.selectedTab == tab)
                let alertLevel = tabAlertLevel(for: tab)
                let title = tabTitle(for: tab)

                Button {
                    guard state.selectedTab != tab else { return }
                    state.selectedTab = tab
                } label: {
                    HStack(spacing: 3) {
                        Text(title)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .font(.callout)
                            .foregroundStyle(isSelected ? Color.primary : Color.readableSecondary)
                        if let alertLevel {
                            Circle()
                                .frame(width: 5, height: 5)
                                .foregroundStyle(alertLevel == .critical ? SaumPalette.critical : SaumPalette.warning)
                                .layoutPriority(1)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .padding(.vertical, SaumSpace.md)
                    .padding(.horizontal, 2)
                    .contentShape(Capsule())
                    .background(HoverHighlightBackdrop(isCapsule: true, hoverAlpha: colorScheme == .dark ? 0.065 : 0.050))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .help(title)
                .accessibilityLabel(title)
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

        if #available(macOS 26.0, *) {
            if reduceTransparency {
                track
                    .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                    .overlay(
                        Capsule().strokeBorder(
                            Color(nsColor: .separatorColor),
                            lineWidth: isHighContrast ? SaumStroke.increased : SaumStroke.hairline
                        )
                    )
            } else {
                track.liquidGlassCapsule()
            }
        } else {
            track
        }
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

    var body: some View {
        HStack(spacing: 8) {
            PopoverRefreshButton(state: state)

            Spacer()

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
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct FooterTimestampLabel: View {
    let state: AppState

    var timestamp: Date? {
        switch state.selectedTab {
        case .processes: return state.lastFullProcessSampleAt
        case .startup: return state.lastStartupAuditAt
        case .ports:
            switch state.activePortsSection {
            case .ports: return state.lastPortsAuditAt
            case .logs: return state.lastLogsAuditAt
            case .caches: return state.lastCacheAuditAt
            }
        default: return state.lastUpdated
        }
    }

    var label: String {
        if state.showingCaches && state.isScanningCaches { return state.t("caches.scanning") }
        guard let updated = timestamp else {
            return state.t(state.showingCaches ? "caches.not_scanned" : "footer.sampling")
        }
        let key = state.showingCaches ? "caches.last_scan_fmt" : "footer.updated"
        return state.f(key, updated.formatted(date: .omitted, time: .standard))
    }

    var body: some View {
        Text(label)
            .font(.subheadline)
            .foregroundStyle(Color.readableSecondary)
            .monospacedDigit()
    }
}

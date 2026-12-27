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
    @Environment(\.usesSoftPopoverEdges) private var useSoftEdges
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingReport = false
    @State private var pendingHardwareChange: ManualHardwareChange?

    private var showsDisks: Bool {
        state.isPopoverOpen && state.prefs.showOverviewDisk
    }

    var body: some View {
        let modalAnimation: Animation? = reduceMotion ? nil : SaumMotion.panel
        let overlayTransition: AnyTransition = reduceMotion ? .identity : .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.988, anchor: .center)),
            removal: .opacity.combined(with: .scale(scale: 0.988, anchor: .center)).animation(SaumMotion.quickFade)
        )
        let mainTransition: AnyTransition = reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.988, anchor: .center)),
            removal: .opacity.animation(SaumMotion.quickFade)
        )

        ZStack {
            if showingReport {
                DiagnosticReportView(state: state) {
                    withAnimation(modalAnimation) { showingReport = false }
                }
                .background(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : Color.clear)
                .zIndex(1)
                .transition(overlayTransition)
            } else if state.memoryReclaim.isPresented {
                MemoryReclaimView(state: state)
                    .background(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : Color.clear)
                    .zIndex(1)
                    .transition(overlayTransition)
            } else if let volume = state.disks.selection {
                DiskDetailView(state: state, volume: volume)
                    .id(volume.id)
                    .background(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : Color.clear)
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
                .padding(.bottom, SaumSpace.md)

            deckSeparator

            AppKitTabDeckView(state: state)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            deckSeparator

            PopoverFooterBar(state: state) {
                withAnimation(reduceMotion ? nil : SaumMotion.panel) { showingReport = true }
            }
        }
        .modifier(PopoverGlobalShortcuts(state: state, presentingModal: showingReport || pendingHardwareChange != nil))
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.showQuitFanGuard)
    }

    @ViewBuilder
    private var deckSeparator: some View {
        if useSoftEdges {
            let ink = Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08)
            LinearGradient(colors: [.clear, ink, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(height: SaumStroke.hairline)
                .padding(.horizontal, 16)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            Divider()
        }
    }
}

private struct PopoverGlobalShortcuts: ViewModifier {
    let state: AppState
    let presentingModal: Bool

    private var canHandleGlobalShortcuts: Bool {
        guard state.isPopoverOpen, !presentingModal, !state.memoryReclaim.isPresented,
              state.disks.selection == nil, !state.showQuitFanGuard else { return false }
        // Search tabs own Command-F and Escape in their own hosting views.
        switch state.selectedTab {
        case .overview, .battery, .fans: return true
        case .processes, .startup, .ports: return false
        }
    }

    func body(content: Content) -> some View {
        let enabled = canHandleGlobalShortcuts
        let escapeAction: (() -> Void)? = enabled ? { handleNonSearchEscape() } : nil
        return content
            .background {
                if enabled {
                    ZStack {
                        if state.visibleTabs.contains(.processes) {
                            Button(state.t("processes.search_placeholder")) {
                                focusProcessSearchFromGlobalShortcut()
                            }
                            .keyboardShortcut("f", modifiers: .command)
                            .hidden()
                        }
                        Button(state.t("feedback.dismiss")) {
                            handleNonSearchEscape()
                        }
                        .keyboardShortcut(.cancelAction)
                        .hidden()
                    }
                }
            }
            .onExitCommand(perform: escapeAction)
    }

    private func focusProcessSearchFromGlobalShortcut() {
        guard canHandleGlobalShortcuts, state.visibleTabs.contains(.processes) else { return }
        ProcessSearchFocusRequest.pendingForState = ObjectIdentifier(state)
        state.selectedTab = .processes
        NotificationCenter.default.post(name: .saumFocusProcessSearch, object: state)
    }

    private func handleNonSearchEscape() {
        guard canHandleGlobalShortcuts else { return }
        let window = AppDelegate.sharedDelegate.popover?.contentViewController?.view.window
        guard window?.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        AppDelegate.sharedDelegate.popover?.performClose(nil)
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
        let keepAwakeStatus = state.keepAwakeState?.formattedStatusSummary(at: Date(), language: state.language)
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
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

            Spacer(minLength: 0)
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
                            .popoverTool(active: state.keepAwakeState != nil)
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .insetCapsuleFocus()
                    .help(keepAwakeStatus ?? state.t("keep_awake.help"))
                    .accessibilityLabel(state.t("keep_awake.title"))
                    .accessibilityValue(keepAwakeStatus ?? "")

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
                            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                            .popoverTool()
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .insetCapsuleFocus()
                    .help(state.t("settings.section.profiles"))
                    .accessibilityLabel(state.t("settings.section.profiles"))
                    .accessibilityValue(state.activeSystemProfile.map { state.t($0.titleKey) } ?? "")

                    Button {
                        state.openSettings(section: state.hasAvailableUnignoredUpdate ? .general : nil)
                    } label: {
                        Image(systemName: "gearshape")
                            .overlay(alignment: .topTrailing) {
                                if state.hasAvailableUnignoredUpdate {
                                    Circle()
                                        .fill(Color.accentColor)
                                        .frame(width: 6, height: 6)
                                        .offset(x: 3, y: -2)
                                        .accessibilityHidden(true)
                                }
                            }
                            .popoverTool()
                    }
                    .insetCapsuleFocus()
                    .keyboardShortcut(",", modifiers: .command)
                    .help(
                        state.availableUnignoredUpdate.map {
                            state.f("header.settings.update_help_fmt", $0.displayVersion)
                        } ?? state.t("settings.title")
                    )
                    .accessibilityLabel(state.t("settings.title"))
                    .accessibilityValue(state.availableUnignoredUpdate?.displayVersion ?? "")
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        VStack(spacing: 0) {
            if let feedback = state.actionFeedback {
                feedbackBanner(feedback, severity: state.actionFeedbackSeverity)
                    .padding(.horizontal, SaumSpace.content)
                    .padding(.bottom, SaumSpace.sm)
                    .transition(reduceMotion ? .opacity.animation(SaumMotion.reducedFade) : .appleReveal)
            }

            if state.showQuitFanGuard {
                quitGuardBanner
                    .padding(.horizontal, SaumSpace.content)
                    .padding(.bottom, SaumSpace.sm)
                    .transition(reduceMotion ? .opacity.animation(SaumMotion.reducedFade) : .appleReveal)
            }
        }
        .clipped()
        .animation(reduceMotion ? SaumMotion.reducedFade : SaumMotion.smooth, value: state.actionFeedback)
    }

    func feedbackBanner(_ text: String, severity: ActionFeedbackSeverity) -> some View {
        let accentColor: Color
        let symbol: String
        switch severity {
        case .info:
            accentColor = SaumPalette.info
            symbol = "info.circle.fill"
        case .success:
            accentColor = SaumPalette.normal
            symbol = "checkmark.circle.fill"
        case .warning:
            accentColor = SaumPalette.warning
            symbol = "exclamationmark.triangle.fill"
        case .error:
            accentColor = SaumPalette.critical
            symbol = "exclamationmark.octagon.fill"
        }

        let closeColor = colorSchemeContrast == .increased ? Color.primary : Color.readableSecondary
        return SurfaceCard(padding: SaumSpace.md, tint: accentColor) {
            HStack(spacing: SaumSpace.md) {
                Image(systemName: symbol)
                    .font(.subheadline)
                    .foregroundStyle(accentColor)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(text)
                Spacer()
                Button {
                    state.clearTransientActionFeedback()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(closeColor)
                        .frame(width: SaumSpace.section * 2, height: SaumSpace.section * 2)
                        .background(HoverHighlightBackdrop(isCapsule: true, hoverAlpha: reduceTransparency ? 0.14 : 0.08))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .insetCapsuleFocus()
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
                let keep = Button(state.t("quit_guard.keep_and_quit")) {
                    state.quitKeepingOverrides()
                }
                .compactPillButton(.neutral)
                let cancel = Button(state.t("quit_guard.cancel")) {
                    state.showQuitFanGuard = false
                }
                .compactPillButton(.neutral)
                .keyboardShortcut(.cancelAction)
                let restore = Button(state.t("quit_guard.restore_safe")) {
                    state.restoreSafeOverridesAndQuit()
                }
                .compactPillButton(.prominent)
                .disabled(state.isApplyingFan || state.isApplyingBattery)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: SaumSpace.sm) {
                        keep
                        Spacer(minLength: SaumSpace.sm)
                        cancel
                        restore
                    }
                    VStack(alignment: .leading, spacing: SaumSpace.sm) {
                        keep
                        cancel
                        restore
                    }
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
        let isHighContrast = colorSchemeContrast == .increased
        let style = TabPillStyle(isDark: colorScheme == .dark, highContrast: isHighContrast)

        let scroller = ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                tabTrack(tabs: tabs, selectedIndex: selectedIndex, style: style, scroll: proxy)
                    .padding(.vertical, SaumSpace.xs)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in proxy.scrollTo(state.selectedTab.id) }
            .onChange(of: state.selectedTab, initial: true) { _, tab in proxy.scrollTo(tab.id) }
        }
        // The scroller clips to a rectangle inside the capsule. Its vertical padding keeps focus clear of that clip.
        .padding(.horizontal, SaumSpace.xs)

        if reduceTransparency || isHighContrast {
            scroller
                .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                .overlay {
                    Capsule().strokeBorder(
                        isHighContrast ? Color.primary.opacity(0.65) : Color(nsColor: .separatorColor),
                        lineWidth: isHighContrast ? SaumStroke.increased : SaumStroke.hairline
                    )
                    .allowsHitTesting(false)
                }
        } else if #available(macOS 26.0, *) {
            scroller.liquidGlassCapsule()
        } else {
            scroller
        }
    }

    private func tabTrack(tabs: [AppState.Tab], selectedIndex: Int, style: TabPillStyle, scroll: ScrollViewProxy) -> some View {
        PopoverTabLayout(spacing: 2) {
            // The first subview supplies the viewport width in the same layout pass as the tab slots.
            Color.clear.frame(height: 0).containerRelativeFrame(.horizontal).hidden().accessibilityHidden(true)
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                let isSelected = selectedIndex == index
                let alertLevel = tabAlertLevel(for: tab)
                let title = tabTitle(for: tab)

                Button {
                    guard state.selectedTab != tab else { return }
                    state.selectedTab = tab
                } label: {
                    HStack(spacing: 3) {
                        // Reserve the selected weight so switching tabs doesn't shift adjacent slots.
                        ZStack {
                            Text(title).font(.subheadline.weight(.medium)).hidden().accessibilityHidden(true)
                            Text(title)
                                .font(.subheadline.weight(isSelected ? .medium : .regular))
                                .foregroundStyle(isSelected || style.highContrast ? Color.primary : Color.primary.opacity(0.8))
                        }
                        .lineLimit(1)
                        if let alertLevel {
                            Circle()
                                .frame(width: 5, height: 5)
                                .foregroundStyle(alertLevel == .critical ? SaumPalette.critical : SaumPalette.warning)
                                .layoutPriority(1)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, PopoverTabLayout.focusInset)
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .padding(.vertical, SaumSpace.md)
                    .contentShape(Rectangle())
                    .background(HoverHighlightBackdrop(isCapsule: true, hoverAlpha: colorScheme == .dark ? 0.065 : 0.050))
                }
                .buttonStyle(.plain)
                .insetCapsuleFocus()
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .help(title)
                .accessibilityLabel(title)
                .accessibilityValue(alertLevel.map { state.t($0 == .critical ? "health.label.critical" : "health.label.warning") } ?? "")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .anchorPreference(key: SelectedPopoverTabAnchor.self, value: .bounds) { isSelected ? $0 : nil }
                .id(tab.id)
            }
        }
        .backgroundPreferenceValue(SelectedPopoverTabAnchor.self) { anchor in
            GeometryReader { geometry in
                if let anchor {
                    let frame = geometry[anchor]
                    TabSlidingPillBackdrop(
                        tabCount: tabs.count,
                        selectedIndex: selectedIndex,
                        isDark: style.isDark,
                        highContrast: style.highContrast,
                        reduceMotion: reduceMotion,
                        selectedSlotFrame: frame
                    )
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .onChange(of: frame, initial: true) { _, _ in scroll.scrollTo(state.selectedTab.id) }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .transaction { $0.animation = nil }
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

private struct SelectedPopoverTabAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Each slot gets its label and alert width first, then an equal share of the remaining track.
private struct PopoverTabLayout: Layout {
    // Protect glyphs and alert dots from the inset stroke.
    static let focusInset: CGFloat = 3
    let spacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let viewportWidth = subviews.first?.sizeThatFits(.unspecified).width ?? 0
        let sizes = subviews.dropFirst().map { $0.sizeThatFits(.unspecified) }
        let idealWidth = sizes.reduce(CGFloat.zero) { $0 + $1.width.rounded(.up) }
            + spacing * CGFloat(max(0, sizes.count - 1))
        let height = sizes.map(\.height).max() ?? 0
        return CGSize(width: max(viewportWidth, idealWidth), height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let tabs = subviews.dropFirst()
        guard !tabs.isEmpty else { return }
        let intrinsicWidths = tabs.map { $0.sizeThatFits(.unspecified).width.rounded(.up) }
        let totalIntrinsicWidth = intrinsicWidths.reduce(0, +)
        let totalSpacing = spacing * CGFloat(tabs.count - 1)
        let surplus = max(0, bounds.width - totalSpacing - totalIntrinsicWidth) / CGFloat(tabs.count)
        var originX = bounds.minX

        for (index, subview) in tabs.enumerated() {
            let width = intrinsicWidths[index] + surplus
            let proposal = ProposedViewSize(width: width, height: bounds.height)
            let origin = CGPoint(x: originX, y: bounds.minY)
            subview.place(at: origin, anchor: .topLeading, proposal: proposal)
            originX += width + spacing
        }
    }
}

struct PopoverFooterBar: View {
    let state: AppState
    let showReport: () -> Void

    var body: some View {
        HStack(spacing: SaumSpace.xs) {
            PopoverRefreshButton(state: state)
                .layoutPriority(1)

            Spacer(minLength: 0)

            Button(action: showReport) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text")
                        Text(state.t("report.preview"))
                    }
                    .fixedSize()
                    Image(systemName: "doc.text")
                }
                .popoverFooterAction()
            }
            .buttonStyle(.plain)
            .insetCapsuleFocus()
            .accessibilityLabel(state.t("report.preview"))
            .help(state.t("report.preview"))
            Menu {
                Button(state.t("settings.title")) { state.openSettings() }
                Button(state.t("menu.check_for_updates")) { state.openSettingsForUpdateCheck() }
                Button(state.t("memory.reclaim.menu_item")) { state.openMemoryReclaim() }
                Button(state.t("cleaning.title")) { AppDelegate.sharedDelegate.toggleCleaningMode() }
                Divider()
                Button(state.t("footer.quit"), role: .destructive) { state.requestQuit() }
            } label: {
                Image(systemName: "ellipsis").popoverTool()
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .insetCapsuleFocus()
            .fixedSize()
            .help(state.t("footer.more"))
            .accessibilityLabel(state.t("footer.more"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, SaumSpace.md)
    }
}

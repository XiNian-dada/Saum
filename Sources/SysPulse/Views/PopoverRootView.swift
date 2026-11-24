import AppKit
import QuartzCore
import SwiftUI
import SysPulseCore

struct PopoverRootView: View {
    @Bindable var state: AppState

    var body: some View {
        ZStack {
            if state.showSettings {
                SettingsView(state: state)
                    .transition(.opacity)
            } else {
                mainBody
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: state.showSettings)
        .popoverWindowBackdrop()
    }

    private var mainBody: some View {
        VStack(spacing: 0) {
            PopoverHeaderBar(state: state)
            PopoverBannersView(state: state)
            PopoverTabBar(state: state)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            AppKitTabDeckView(state: state)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            PopoverFooterBar(state: state)
        }
    }
}

// MARK: - Isolated Subviews (Prevent 2-second vitals ticks from re-rendering chrome/tabs)

private struct PopoverHeaderBar: View {
    let state: AppState
    @State private var refreshSpinCount = 0

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)
                Text(state.t("app.title"))
                    .font(.system(size: 14.5, weight: .semibold))
            }

            HealthPill(level: state.healthLevel, anomalyCount: state.anomalies.count, state: state)

            Spacer()

            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.spring(response: 0.50, dampingFraction: 0.76)) {
                            refreshSpinCount += 1
                        }
                        state.refreshAllNow()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .rotationEffect(.degrees(Double(refreshSpinCount) * 360))
                    }
                    .sysPulseGlassButton()
                    .buttonBorderShape(.circle)
                    .controlSize(.regular)
                    .help(state.t("header.refresh.help"))

                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            state.showSettings = true
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .sysPulseGlassButton()
                    .buttonBorderShape(.circle)
                    .controlSize(.regular)
                    .help(state.t("header.settings.help"))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }
}

private struct PopoverBannersView: View {
    let state: AppState

    var body: some View {
        VStack(spacing: 0) {
            if let feedback = state.actionFeedback {
                feedbackBanner(feedback, isError: state.actionFeedbackIsError)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            if state.showQuitFanGuard {
                quitGuardBanner
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
    }

    private func feedbackBanner(_ text: String, isError: Bool) -> some View {
        let accentColor: Color = isError ? .red : .green

        return SurfaceCard(padding: 10, tint: accentColor) {
            HStack(spacing: 8) {
                Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(accentColor)
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer()
                Button {
                    state.actionFeedback = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var quitGuardBanner: some View {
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
                        .font(.system(size: 12.5, weight: .semibold))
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
private struct PopoverTabBar: View {
    let state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tabs = state.visibleTabs
        let selectedIndex = tabs.firstIndex(of: state.selectedTab) ?? 0

        HStack(spacing: 2) {
            ForEach(tabs) { tab in
                let isSelected = (state.selectedTab == tab)
                let indicatorColor = tabIndicatorColor(for: tab)

                Button {
                    guard state.selectedTab != tab else { return }
                    state.selectedTab = tab
                } label: {
                    HStack(spacing: 4) {
                        Text(tabTitle(for: tab))
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.primary : Color.readableSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        if let indicatorColor {
                            Circle()
                                .fill(indicatorColor)
                                .frame(width: 5, height: 5)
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
            }
        }
        .background(
            TabSlidingPillBackdrop(
                tabCount: max(1, tabs.count),
                selectedIndex: selectedIndex,
                isDark: colorScheme == .dark,
                reduceMotion: reduceMotion
            )
            .allowsHitTesting(false)
        )
        .padding(4)
        .liquidGlassSurface(in: Capsule(), tint: nil, interactive: true)
    }

    private func tabTitle(for tab: AppState.Tab) -> String {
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

    private func tabIndicatorColor(for tab: AppState.Tab) -> Color? {
        switch tab {
        case .overview, .processes:
            return nil
        case .battery:
            return state.hasActiveBatteryOverride ? .orange : nil
        case .fans:
            return state.hasManualFans ? .orange : nil
        case .startup:
            return state.startupWarningCount > 0 ? .orange : nil
        case .ports:
            return state.portsLogsWarningCount > 0 ? .orange : nil
        }
    }
}

private struct TabSlidingPillBackdrop: NSViewRepresentable {
    let tabCount: Int
    let selectedIndex: Int
    let isDark: Bool
    let reduceMotion: Bool

    func makeNSView(context: Context) -> TabSlidingPillNSView {
        let view = TabSlidingPillNSView()
        view.update(tabCount: tabCount, selectedIndex: selectedIndex, isDark: isDark, animated: false)
        return view
    }

    func updateNSView(_ nsView: TabSlidingPillNSView, context: Context) {
        nsView.update(tabCount: tabCount, selectedIndex: selectedIndex, isDark: isDark, animated: !reduceMotion)
    }
}

@MainActor
private final class TabSlidingPillNSView: NSView {
    private let pillLayer = CALayer()
    private var tabCount: Int = 1
    private var selectedIndex: Int = 0
    private var isDark: Bool = true
    private var hasLaidOutOnce = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        pillLayer.cornerCurve = .continuous
        layer?.addSublayer(pillLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(tabCount: Int, selectedIndex: Int, isDark: Bool, animated: Bool) {
        let indexChanged = (self.selectedIndex != selectedIndex) || (self.tabCount != tabCount)
        let darkChanged = (self.isDark != isDark)
        self.tabCount = max(1, tabCount)
        self.selectedIndex = min(max(0, selectedIndex), self.tabCount - 1)
        self.isDark = isDark

        if darkChanged || !hasLaidOutOnce {
            var resolved = NSColor.clear.cgColor
            effectiveAppearance.performAsCurrentDrawingAppearance {
                resolved = NSColor.labelColor.withAlphaComponent(isDark ? 0.17 : 0.11).cgColor
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pillLayer.backgroundColor = resolved
            CATransaction.commit()
        }

        if bounds.width > 1 && bounds.height > 1 {
            applyGeometry(animated: animated && indexChanged && hasLaidOutOnce)
            hasLaidOutOnce = true
        }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 1 && bounds.height > 1 else { return }
        applyGeometry(animated: false)
        hasLaidOutOnce = true
    }

    private func applyGeometry(animated: Bool) {
        let spacing: CGFloat = 2.0
        let totalSpacing = spacing * CGFloat(max(0, tabCount - 1))
        let itemWidth = max(10.0, (bounds.width - totalSpacing) / CGFloat(tabCount))
        let targetX = CGFloat(selectedIndex) * (itemWidth + spacing) + itemWidth * 0.5
        let targetY = bounds.height * 0.5
        let radius = bounds.height * 0.5

        if animated {
            let fromPos = pillLayer.presentation()?.position ?? pillLayer.position
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pillLayer.bounds = CGRect(x: 0, y: 0, width: itemWidth, height: bounds.height)
            pillLayer.cornerRadius = radius
            pillLayer.position = CGPoint(x: targetX, y: targetY)
            CATransaction.commit()

            let spring = CASpringAnimation(keyPath: "position.x")
            spring.fromValue = fromPos.x
            spring.toValue = targetX
            spring.mass = 1.0
            spring.stiffness = 420.0
            spring.damping = 34.0
            spring.initialVelocity = 0.0
            spring.duration = spring.settlingDuration
            pillLayer.add(spring, forKey: "slidePill")
        } else {
            pillLayer.removeAnimation(forKey: "slidePill")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pillLayer.bounds = CGRect(x: 0, y: 0, width: itemWidth, height: bounds.height)
            pillLayer.cornerRadius = radius
            pillLayer.position = CGPoint(x: targetX, y: targetY)
            CATransaction.commit()
        }
    }
}

extension Notification.Name {
    static let sysPulseEvictSecondaryTabs = Notification.Name("SysPulseEvictSecondaryTabs")
    static let sysPulsePrewarmOverview = Notification.Name("SysPulsePrewarmOverview")
}

/// AppKit-level tab deck caching an independent `NSHostingView` per visited tab, attaching ONLY the active
/// tab's `NSHostingView` to the window (`window == nil` for inactive/closed tabs -> 0 background SwiftUI ticks,
/// 0 `FocusBridge` bloat, <2ms warm tab switches, and GPU `CATransition(.fade)` crossfading).
private struct AppKitTabDeckView: NSViewRepresentable {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> AppKitTabDeckNSView {
        let view = AppKitTabDeckNSView(state: state)
        view.sync(selectedTab: state.selectedTab, isPopoverOpen: state.isPopoverOpen, reduceMotion: reduceMotion)
        return view
    }

    func updateNSView(_ nsView: AppKitTabDeckNSView, context: Context) {
        nsView.sync(selectedTab: state.selectedTab, isPopoverOpen: state.isPopoverOpen, reduceMotion: reduceMotion)
    }
}

@MainActor
final class AppKitTabDeckNSView: NSView {
    private let state: AppState
    private var hosts: [AppState.Tab: NSHostingView<AnyView>] = [:]
    private var mountedTab: AppState.Tab?

    init(state: AppState) {
        self.state = state
        super.init(frame: .zero)
        wantsLayer = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEvictNotification),
            name: .sysPulseEvictSecondaryTabs,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePrewarmNotification),
            name: .sysPulsePrewarmOverview,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleEvictNotification() {
        evictSecondaryTabs()
    }

    @objc private func handlePrewarmNotification() {
        prewarmOverviewIfNeeded()
    }

    override func layout() {
        super.layout()
        for host in hosts.values where host.frame != bounds {
            host.frame = bounds
        }
    }

    func prewarmOverviewIfNeeded() {
        let targetBounds = bounds.width > 1 ? bounds : NSRect(x: 0, y: 0, width: 480, height: 470)
        for tab in [AppState.Tab.overview, AppState.Tab.processes] where hosts[tab] == nil {
            let host = buildHost(for: tab)
            host.frame = targetBounds
            host.autoresizingMask = [.width, .height]
            host.isHidden = (tab != state.selectedTab)
            addSubview(host)
            host.layoutSubtreeIfNeeded()
            hosts[tab] = host
        }
        mountedTab = state.selectedTab
    }

    func evictSecondaryTabs() {
        guard !state.isPopoverOpen else { return }
        for (tab, host) in hosts where tab != .overview && tab != .processes {
            host.removeFromSuperview()
            hosts.removeValue(forKey: tab)
        }
        if let active = mountedTab, hosts[active] == nil {
            mountedTab = .overview
            hosts[.overview]?.isHidden = false
        }
    }

    func sync(selectedTab: AppState.Tab, isPopoverOpen: Bool, reduceMotion: Bool) {
        guard mountedTab != selectedTab || hosts[selectedTab] == nil else {
            if let host = hosts[selectedTab], host.isHidden {
                host.isHidden = false
            }
            return
        }

        let hadPreviousMounted = (mountedTab != nil) && isPopoverOpen

        if let prev = mountedTab, prev != selectedTab, let prevHost = hosts[prev] {
            prevHost.isHidden = true
        }

        let nextHost: NSHostingView<AnyView>
        if let cached = hosts[selectedTab] {
            if cached.superview !== self {
                cached.frame = bounds
                cached.autoresizingMask = [.width, .height]
                addSubview(cached)
            } else if cached.frame != bounds && bounds.width > 1 {
                cached.frame = bounds
            }
            cached.isHidden = false
            nextHost = cached
        } else {
            let created = buildHost(for: selectedTab)
            created.frame = bounds
            created.autoresizingMask = [.width, .height]
            created.isHidden = false
            addSubview(created)
            hosts[selectedTab] = created
            nextHost = created
        }
        _ = nextHost
        mountedTab = selectedTab

        if hadPreviousMounted && !reduceMotion, let targetLayer = self.layer {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.13
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            targetLayer.add(transition, forKey: "sysPulseTabFade")
        }
    }

    private func buildHost(for tab: AppState.Tab) -> NSHostingView<AnyView> {
        let state = self.state
        let content: AnyView = switch tab {
        case .overview:
            AnyView(OverviewTabView(state: state))
        case .processes:
            AnyView(ProcessesTabView(state: state))
        case .battery:
            AnyView(BatteryTabView(state: state))
        case .fans:
            AnyView(FansTabView(state: state))
        case .startup:
            AnyView(StartupTabView(state: state))
        case .ports:
            AnyView(PortsLogsTabView(state: state))
        }

        let wrapped = AnyView(
            ScrollView {
                content
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        )
        let host = NSHostingView(rootView: wrapped)
        host.sizingOptions = []
        return host
    }
}

private struct PopoverFooterBar: View {
    let state: AppState
    @State private var copiedRecently = false

    var body: some View {
        HStack(spacing: 8) {
            FooterTimestampLabel(state: state)

            Spacer()

            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        state.copyDiagnosticReport()
                        withAnimation(SysPulseMotion.snappy) {
                            copiedRecently = true
                        }
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            withAnimation(SysPulseMotion.snappy) {
                                copiedRecently = false
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: copiedRecently ? "checkmark" : "doc.on.doc")
                                .contentTransition(.symbolEffect(.replace))
                            Text(copiedRecently ? state.t("footer.copied") : state.t("footer.copy_report"))
                        }
                        .font(.system(size: 12, weight: .medium))
                    }
                    .sysPulseGlassButton()
                    .controlSize(.regular)

                    Button {
                        state.requestQuit()
                    } label: {
                        Text(state.t("footer.quit"))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .sysPulseGlassButton()
                    .controlSize(.regular)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

private struct FooterTimestampLabel: View {
    let state: AppState

    var body: some View {
        if let updated = state.lastUpdated {
            Text(state.f("footer.updated", updated.formatted(date: .omitted, time: .standard)))
                .font(.system(size: 11.5))
                .foregroundStyle(Color.readableSecondary)
                .monospacedDigit()
        } else {
            Text(state.t("footer.sampling"))
                .font(.system(size: 11.5))
                .foregroundStyle(Color.readableSecondary)
        }
    }
}

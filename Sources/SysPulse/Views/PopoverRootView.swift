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

            ScrollView {
                PopoverActiveTabContent(state: state)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            .background(
                GPUCrossfadeTrigger(token: state.selectedTab)
                    .allowsHitTesting(false)
            )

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

/// Native macOS 26 Liquid Glass capsule tab bar with a silky spring-gliding selection pill
/// and zero-ViewGraph CALayer hover highlights.
private struct PopoverTabBar: View {
    let state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var tabNamespace
    @State private var visualSelectedTab: AppState.Tab

    init(state: AppState) {
        self.state = state
        _visualSelectedTab = State(initialValue: state.selectedTab)
    }

    var body: some View {
        let tabs = state.visibleTabs

        HStack(spacing: 2) {
            ForEach(tabs) { tab in
                let isSelected = visualSelectedTab == tab
                let indicatorColor = tabIndicatorColor(for: tab)

                Button {
                    guard state.selectedTab != tab else { return }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        visualSelectedTab = tab
                    }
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
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.17 : 0.11))
                                .matchedGeometryEffect(id: "activeGlassTab", in: tabNamespace)
                        } else {
                            HoverHighlightBackdrop(
                                isCapsule: true,
                                hoverAlpha: colorScheme == .dark ? 0.075 : 0.055
                            )
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .liquidGlassSurface(in: Capsule(), tint: nil, interactive: true)
        .onChange(of: state.selectedTab) { _, newTab in
            if visualSelectedTab != newTab {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    visualSelectedTab = newTab
                }
            }
        }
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

/// Mounts only the active tab (keeping memory footprint and FocusBridge minimal) while relying on
/// `GPUCrossfadeTrigger` (`CATransition(.fade)`) for zero-CPU 120Hz WindowServer crossfade transitions.
private struct PopoverActiveTabContent: View {
    let state: AppState

    var body: some View {
        switch state.selectedTab {
        case .overview:
            OverviewTabView(state: state)
        case .processes:
            ProcessesTabView(state: state)
        case .battery:
            BatteryTabView(state: state)
        case .fans:
            FansTabView(state: state)
        case .startup:
            StartupTabView(state: state)
        case .ports:
            PortsLogsTabView(state: state)
        }
    }
}

/// Triggers a pure CoreAnimation GPU `.fade` `CATransition` on the hosting layer whenever `token` changes —
/// smooth 120Hz crossfade with ZERO SwiftUI `InterpolatedDisplayList` CPU frames.
private struct GPUCrossfadeTrigger<Token: Equatable>: NSViewRepresentable {
    let token: Token
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    final class Coordinator {
        var lastToken: Token?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.lastToken = token
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard context.coordinator.lastToken != token else { return }
        context.coordinator.lastToken = token
        guard !reduceMotion, let targetLayer = nsView.superview?.layer ?? nsView.layer else { return }

        let transition = CATransition()
        transition.type = .fade
        transition.duration = 0.14
        transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
        targetLayer.add(transition, forKey: "sysPulseTabFade")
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

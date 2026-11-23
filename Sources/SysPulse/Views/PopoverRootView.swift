import SwiftUI
import SysPulseCore

struct PopoverRootView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabNamespace

    @State private var copiedRecently = false
    @State private var refreshSpinCount = 0
    @State private var tabTransitionForward = true

    var body: some View {
        ZStack {
            if state.showSettings {
                SettingsView(state: state)
                    .transition(settingsTransition)
            } else {
                mainBody
                    .transition(.opacity)
            }
        }
        .animation(SysPulseMotion.smooth, value: state.showSettings)
        .popoverWindowBackdrop()
    }

    private var settingsTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .trailing).combined(with: .opacity)
        )
    }

    private var tabContentTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .move(edge: tabTransitionForward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: tabTransitionForward ? .leading : .trailing).combined(with: .opacity)
        )
    }

    private var mainBody: some View {
        VStack(spacing: 0) {
            headerBar

            if let feedback = state.actionFeedback {
                feedbackBanner(feedback, isError: state.actionFeedbackIsError)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if state.showQuitFanGuard {
                quitGuardBanner
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            liquidGlassTabBar
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

            ScrollView {
                VStack(spacing: 14) {
                    activeTabContent
                        .id(state.selectedTab)
                        .transition(tabContentTransition)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .softScrollEdges()
            .animation(SysPulseMotion.smooth, value: state.selectedTab)

            footerBar
        }
        .animation(SysPulseMotion.smooth, value: state.actionFeedback != nil)
        .animation(SysPulseMotion.smooth, value: state.showQuitFanGuard)
        .onChange(of: state.selectedTab) { oldTab, newTab in
            let tabs = state.visibleTabs
            let oldIdx = tabs.firstIndex(of: oldTab) ?? 0
            let newIdx = tabs.firstIndex(of: newTab) ?? 0
            tabTransitionForward = newIdx >= oldIdx
        }
    }

    @ViewBuilder
    private var activeTabContent: some View {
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

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(state.t("app.title"))
                    .font(.system(size: 14, weight: .semibold))
            }

            HealthPill(level: state.healthLevel, anomalyCount: state.anomalies.count, state: state)

            Spacer()

            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.spring(response: 0.55, dampingFraction: 0.72)) {
                            refreshSpinCount += 1
                        }
                        state.refreshAllNow()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .rotationEffect(.degrees(Double(refreshSpinCount) * 360))
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .liquidGlassSurface(in: Circle(), interactive: true)
                    .help(state.t("header.refresh.help"))

                    Button {
                        withAnimation(SysPulseMotion.smooth) {
                            state.showSettings = true
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .liquidGlassSurface(in: Circle(), interactive: true)
                    .help(state.t("header.settings.help"))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private func feedbackBanner(_ text: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(isError ? .red : .green)
            Text(text)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button {
                withAnimation(SysPulseMotion.snappy) {
                    state.actionFeedback = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .liquidGlassSurface(
            in: RoundedRectangle(cornerRadius: 14, style: .continuous),
            tint: (isError ? Color.red : Color.green).opacity(0.18),
            interactive: false
        )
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

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(state.t(titleKey))
                    .font(.caption.weight(.semibold))
            }
            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button(state.t("quit_guard.restore_safe")) {
                        state.restoreSafeOverridesAndQuit()
                    }
                    .sysPulseGlassButton(prominent: true)
                    .controlSize(.small)
                    .disabled(state.isApplyingFan || state.isApplyingBattery)

                    Button(state.t("quit_guard.keep_and_quit")) {
                        state.quitKeepingOverrides()
                    }
                    .sysPulseGlassButton()
                    .controlSize(.small)

                    Spacer()

                    Button(state.t("quit_guard.cancel")) {
                        withAnimation(SysPulseMotion.snappy) {
                            state.showQuitFanGuard = false
                        }
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .liquidGlassSurface(
            in: RoundedRectangle(cornerRadius: 14, style: .continuous),
            tint: Color.orange.opacity(0.18),
            interactive: false
        )
    }

    private var liquidGlassTabBar: some View {
        let tabs = state.visibleTabs

        return LiquidGlassGroup(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(tabs) { tab in
                    let isSelected = state.selectedTab == tab
                    let indicatorColor = tabIndicatorColor(for: tab)

                    Button {
                        let oldIdx = tabs.firstIndex(of: state.selectedTab) ?? 0
                        let newIdx = tabs.firstIndex(of: tab) ?? 0
                        tabTransitionForward = newIdx >= oldIdx
                        withAnimation(SysPulseMotion.snappy) {
                            state.selectedTab = tab
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(tabTitle(for: tab))
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)

                            if let indicatorColor {
                                Circle()
                                    .fill(indicatorColor)
                                    .frame(width: 5, height: 5)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                        .contentShape(Capsule())
                        .background {
                            if isSelected {
                                Color.clear
                                    .liquidGlassSurface(
                                        in: Capsule(),
                                        tint: Color.accentColor.opacity(0.18),
                                        interactive: true
                                    )
                                    .matchedGeometryEffect(id: "activeTabPill", in: tabNamespace)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(0.055))
            )
            .overlay(
                Capsule()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.7)
            )
            .animation(SysPulseMotion.snappy, value: state.selectedTab)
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

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let updated = state.lastUpdated {
                Text(state.f("footer.updated", updated.formatted(date: .omitted, time: .standard)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .numericRoll(value: updated)
            } else {
                Text(state.t("footer.sampling"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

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
                        HStack(spacing: 4) {
                            Image(systemName: copiedRecently ? "checkmark" : "doc.on.doc")
                                .contentTransition(.symbolEffect(.replace))
                            Text(copiedRecently ? state.t("footer.copied") : state.t("footer.copy_report"))
                        }
                        .font(.caption)
                    }
                    .sysPulseGlassButton()
                    .controlSize(.small)

                    Button(state.t("footer.quit")) {
                        state.requestQuit()
                    }
                    .sysPulseGlassButton()
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

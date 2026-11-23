import SwiftUI
import SysPulseCore

struct PopoverRootView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

            nativeTabBar
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            ScrollView {
                VStack(spacing: 14) {
                    activeTabContent
                        .id(state.selectedTab)
                        .transition(tabContentTransition)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .softScrollEdges()

            footerBar
        }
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
                        withAnimation(.spring(response: 0.55, dampingFraction: 0.72)) {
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
                        withAnimation(SysPulseMotion.smooth) {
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

    private func feedbackBanner(_ text: String, isError: Bool) -> some View {
        let accentColor: Color = isError ? .red : .green

        return HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(accentColor)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button {
                withAnimation(SysPulseMotion.snappy) {
                    state.actionFeedback = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .liquidGlassSurface(
            in: RoundedRectangle(cornerRadius: 14, style: .continuous),
            tint: nil,
            interactive: false
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(accentColor.opacity(0.45), lineWidth: 0.9)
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

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(state.t(titleKey))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button(state.t("quit_guard.restore_safe")) {
                        state.restoreSafeOverridesAndQuit()
                    }
                    .sysPulseGlassButton(prominent: true)
                    .controlSize(.regular)
                    .disabled(state.isApplyingFan || state.isApplyingBattery)

                    Button(state.t("quit_guard.keep_and_quit")) {
                        state.quitKeepingOverrides()
                    }
                    .sysPulseGlassButton()
                    .controlSize(.regular)

                    Spacer()

                    Button(state.t("quit_guard.cancel")) {
                        withAnimation(SysPulseMotion.snappy) {
                            state.showQuitFanGuard = false
                        }
                    }
                    .sysPulseGlassButton()
                    .controlSize(.regular)
                }
            }
        }
        .padding(12)
        .liquidGlassSurface(
            in: RoundedRectangle(cornerRadius: 14, style: .continuous),
            tint: nil,
            interactive: false
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.orange.opacity(0.45), lineWidth: 0.9)
        )
    }

    private var nativeTabBar: some View {
        let tabs = state.visibleTabs

        return Picker("", selection: Binding(
            get: { state.selectedTab },
            set: { newTab in
                let oldIdx = tabs.firstIndex(of: state.selectedTab) ?? 0
                let newIdx = tabs.firstIndex(of: newTab) ?? 0
                tabTransitionForward = newIdx >= oldIdx
                withAnimation(SysPulseMotion.smooth) {
                    state.selectedTab = newTab
                }
            }
        )) {
            ForEach(tabs) { tab in
                Text(tabLabel(for: tab)).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.large)
        .labelsHidden()
    }

    private func tabLabel(for tab: AppState.Tab) -> String {
        switch tab {
        case .overview:
            return state.t("tab.overview")
        case .processes:
            return state.t("tab.processes")
        case .battery:
            let base = state.t("tab.battery")
            return state.hasActiveBatteryOverride ? "\(base) •" : base
        case .fans:
            let base = state.t("tab.fans")
            return state.hasManualFans ? "\(base) •" : base
        case .startup:
            let base = state.t("tab.startup")
            return state.startupWarningCount > 0 ? "\(base) •" : base
        case .ports:
            let base = state.t("tab.ports")
            return state.portsLogsWarningCount > 0 ? "\(base) •" : base
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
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

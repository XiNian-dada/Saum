import SwiftUI
import SysPulseCore

struct PopoverRootView: View {
    @Bindable var state: AppState
    @State private var copiedRecently = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if state.showSettings {
                settingsDrawer
                Divider()
            }

            if let feedback = state.actionFeedback {
                feedbackBanner(feedback, isError: state.actionFeedbackIsError)
                Divider()
            }

            if state.showQuitFanGuard {
                quitFanGuardBanner
                Divider()
            }

            tabPickerBar
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 6)

            ScrollView {
                VStack(spacing: 10) {
                    switch state.selectedTab {
                    case .overview:
                        OverviewTabView(state: state)
                    case .processes:
                        ProcessesTabView(state: state)
                    case .startup:
                        StartupTabView(state: state)
                    case .ports:
                        PortsLogsTabView(state: state)
                    case .fans:
                        FansTabView(state: state)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            Divider()
            footerBar
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(state.t("app.title"))
                    .font(.system(size: 13, weight: .semibold))
            }

            HealthPill(level: state.healthLevel, anomalyCount: state.anomalies.count, state: state)

            Spacer()

            Button {
                state.refreshAllNow()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .help(state.t("header.refresh.help"))

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    state.showSettings.toggle()
                }
            } label: {
                Image(systemName: state.showSettings ? "gearshape.fill" : "gearshape")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .help(state.t("header.settings.help"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var settingsDrawer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(state.t("settings.language"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $state.language) {
                    Text(state.t("settings.language.system")).tag(AppLanguage.system)
                    Text(state.t("settings.language.zhHans")).tag(AppLanguage.zhHans)
                    Text(state.t("settings.language.en")).tag(AppLanguage.en)
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }

            HStack {
                Text(state.t("settings.menubar"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $state.menuBarDisplayMode) {
                    Text(state.t("settings.menubar.compact")).tag(AppState.MenuBarDisplayMode.compactVitals)
                    Text(state.t("settings.menubar.dot")).tag(AppState.MenuBarDisplayMode.minimalDot)
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }

            HStack {
                Text(state.t("settings.runaway_threshold"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $state.runawayThresholdSeconds) {
                    Text("60s").tag(TimeInterval(60))
                    Text("180s").tag(TimeInterval(180))
                    Text("600s").tag(TimeInterval(600))
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }

            Toggle(isOn: Binding(
                get: { state.launchAtLogin },
                set: { state.setLaunchAtLogin($0) }
            )) {
                Text(state.t("settings.launch_at_login"))
                    .font(.caption)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private func feedbackBanner(_ text: String, isError: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(isError ? .red : .green)
            Text(text)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button {
                state.actionFeedback = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((isError ? Color.red : Color.green).opacity(0.08))
    }

    private var quitFanGuardBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "fan.fill")
                    .foregroundStyle(.orange)
                Text(state.t("quit_guard.title"))
                    .font(.caption.weight(.semibold))
            }
            HStack(spacing: 8) {
                Button(state.t("quit_guard.restore_and_quit")) {
                    state.restoreAutoAndQuit()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(state.isApplyingFan)

                Button(state.t("quit_guard.keep_and_quit")) {
                    state.quitKeepingFans()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button(state.t("quit_guard.cancel")) {
                    state.showQuitFanGuard = false
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.12))
    }

    private var tabPickerBar: some View {
        Picker("", selection: $state.selectedTab) {
            ForEach(AppState.Tab.allCases) { tab in
                Text(tabLabel(for: tab)).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func tabLabel(for tab: AppState.Tab) -> String {
        switch tab {
        case .overview:
            return state.t("tab.overview")
        case .processes:
            return state.t("tab.processes")
        case .startup:
            return state.startupWarningCount > 0
                ? state.f("tab.startup_count", state.startupWarningCount)
                : state.t("tab.startup")
        case .ports:
            return state.portsLogsWarningCount > 0
                ? state.f("tab.ports_count", state.portsLogsWarningCount)
                : state.t("tab.ports")
        case .fans:
            return state.hasManualFans ? state.t("tab.fans_manual") : state.t("tab.fans")
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let updated = state.lastUpdated {
                Text(state.f("footer.updated", updated.formatted(date: .omitted, time: .standard)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                Text(state.t("footer.sampling"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                state.copyDiagnosticReport()
                copiedRecently = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copiedRecently = false
                }
            } label: {
                Label(
                    copiedRecently ? state.t("footer.copied") : state.t("footer.copy_report"),
                    systemImage: copiedRecently ? "checkmark" : "doc.on.doc"
                )
                .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(state.t("footer.quit")) {
                state.requestQuit()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - Shared UI Primitives

struct SurfaceCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14))
            .clipShape(Capsule())
    }
}

struct HealthPill: View {
    let level: HealthLevel
    let anomalyCount: Int
    let state: AppState

    var body: some View {
        let color: Color = switch level {
        case .healthy: .green
        case .warning: .orange
        case .critical: .red
        }
        let text: String
        if anomalyCount == 0 {
            text = state.t("health.healthy")
        } else if level == .critical {
            text = state.f("health.critical_count", anomalyCount)
        } else {
            text = state.f("health.warning_count", anomalyCount)
        }

        return HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.13))
        .clipShape(Capsule())
    }
}

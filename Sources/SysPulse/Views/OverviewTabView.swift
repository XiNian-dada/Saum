import SwiftUI
import SysPulseCore

struct OverviewTabView: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(spacing: 10) {
            if !state.anomalies.isEmpty {
                anomaliesCard
            }

            if hasAnyVitalsCard {
                vitalsGrid
            }

            if state.prefs.showOverviewTopGroups {
                topGroupsCard
            }
        }
    }

    private var hasAnyVitalsCard: Bool {
        state.prefs.showOverviewCPU
            || state.prefs.showOverviewMemory
            || state.prefs.showOverviewDisk
            || (state.prefs.showOverviewBattery && state.battery != nil)
            || state.prefs.showOverviewNetFans
    }

    private var anomaliesCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label(state.t("overview.alerts"), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(state.healthLevel == .critical ? .red : .orange)
                    Spacer()
                    Text(state.t("overview.click_to_inspect"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                ForEach(state.anomalies) { anomaly in
                    Button {
                        state.routeToAnomaly(anomaly)
                    } label: {
                        HStack(alignment: .top, spacing: 6) {
                            Circle()
                                .fill(anomaly.severity == .critical ? Color.red : Color.orange)
                                .frame(width: 6, height: 6)
                                .padding(.top, 5)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(anomaly.title)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(anomaly.detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var vitalsGrid: some View {
        let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        return LazyVGrid(columns: columns, spacing: 8) {
            if state.prefs.showOverviewCPU { cpuCard }
            if state.prefs.showOverviewMemory { memoryCard }
            if state.prefs.showOverviewDisk { diskCard }
            if state.prefs.showOverviewBattery, let bat = state.battery { batteryCard(bat) }
            if state.prefs.showOverviewNetFans { netAndFansCard }
        }
    }

    private var cpuCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(state.t("overview.cpu"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let v = state.vitals {
                        Text(String(format: "%.1f%%", v.cpuTotalPercent))
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    } else {
                        Text("—")
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    }
                }

                if state.prefs.showOverviewSparklines && state.cpuHistory.count >= 2 {
                    SparklineView(
                        values: state.cpuHistory,
                        maxValue: 100,
                        color: (state.vitals?.cpuTotalPercent ?? 0) > 85 ? .orange : .accentColor
                    )
                } else {
                    ProgressView(value: min(100, state.vitals?.cpuTotalPercent ?? 0), total: 100)
                        .tint((state.vitals?.cpuTotalPercent ?? 0) > 85 ? .orange : .accentColor)
                }

                if let v = state.vitals {
                    HStack(spacing: 4) {
                        Text(state.f("overview.load_fmt", v.load1, v.load5, v.load15))
                        if let temp = v.socPeakTempC {
                            Text("· \(state.f("overview.soc_temp_fmt", temp))")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                } else {
                    Text("—")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var memoryCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(state.t("overview.memory"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let v = state.vitals {
                        StatusBadge(
                            text: v.memoryPressure.localizedLabel(language: state.language),
                            color: pressureColor(v.memoryPressure)
                        )
                    }
                }

                if state.prefs.showOverviewSparklines && state.memoryHistory.count >= 2 {
                    SparklineView(
                        values: state.memoryHistory,
                        maxValue: 100,
                        color: pressureColor(state.vitals?.memoryPressure ?? .normal)
                    )
                }

                if let v = state.vitals {
                    Text("\(SysPulseFormat.bytes(v.memoryUsedBytes)) / \(SysPulseFormat.bytes(v.memoryTotalBytes))")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                    Text(state.f("overview.comp_swap_fmt", SysPulseFormat.bytes(v.memoryCompressedBytes), SysPulseFormat.bytes(v.swapUsedBytes)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    Text("—")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("—")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var diskCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(state.t("overview.disk"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let v = state.vitals {
                        Text(state.f("overview.free_fmt", SysPulseFormat.bytes(v.diskFreeBytes)))
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    } else {
                        Text("—")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    }
                }

                ProgressView(value: min(100, state.vitals?.diskUsedPercent ?? 0), total: 100)
                    .tint((state.vitals?.diskUsedPercent ?? 0) > 90 ? .orange : .accentColor)

                if let v = state.vitals {
                    Text(state.f("overview.disk_io_fmt", SysPulseFormat.rate(v.diskReadBytesPerSec), SysPulseFormat.rate(v.diskWriteBytesPerSec)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    Text("—")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func batteryCard(_ bat: BatteryTelemetry) -> some View {
        let statusText: String = {
            if bat.isAdapterInhibitedSMC || state.isDischargeActive {
                return state.t("overview.battery_discharging")
            }
            if bat.isCharging {
                return state.t("overview.battery_charging")
            }
            if bat.isChargingInhibitedSMC {
                return state.t("overview.battery_paused")
            }
            return state.t("overview.battery_ac")
        }()

        return Button {
            if state.prefs.showBatteryTab {
                state.selectedTab = .battery
            }
        } label: {
            SurfaceCard {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(state.t("overview.battery"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        StatusBadge(
                            text: statusText,
                            color: (bat.isAdapterInhibitedSMC || state.isDischargeActive) ? .orange : (bat.isCharging ? .green : .secondary)
                        )
                    }

                    HStack(alignment: .firstTextBaseline) {
                        Text("\(bat.chargePercent)%")
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        Spacer()
                        if let sysW = bat.systemPowerW {
                            Text(state.f("overview.power_fmt", sysW))
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if state.prefs.chargeLimitEnabled {
                        Text(state.f("overview.battery_limit_fmt", state.prefs.chargeLimitPercent))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if let temp = bat.batteryTempC {
                        Text(String(format: "%.1f°C · %d cycles", temp, bat.cycleCount))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var netAndFansCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(state.t("overview.net_fans"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !state.fans.isEmpty {
                        StatusBadge(
                            text: (state.hasManualFans ? FanMode.manual : FanMode.auto).localizedLabel(language: state.language),
                            color: state.hasManualFans ? .orange : .green
                        )
                    }
                }

                if let v = state.vitals {
                    Text("↓ \(SysPulseFormat.rate(v.netRxBytesPerSec)) · ↑ \(SysPulseFormat.rate(v.netTxBytesPerSec))")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                } else {
                    Text("↓ — · ↑ —")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                }

                Button {
                    if state.prefs.showFansTab {
                        state.selectedTab = .fans
                    }
                } label: {
                    Text(fanSummaryText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var fanSummaryText: String {
        guard !state.fans.isEmpty else { return state.t("overview.fans_not_present") }
        if state.fans.count == 2 {
            return state.f("overview.fans_lr_fmt", state.fans[0].actualRPM, state.fans[1].actualRPM)
        }
        return state.fans.map { String(format: "#%d %.0f", $0.index, $0.actualRPM) }.joined(separator: " · ")
            + " "
            + state.t("overview.fans_rpm_suffix")
    }

    private var topGroupsCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(state.t("overview.top_groups"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $state.processSortMode) {
                        Text(state.t("processes.sort.cpu")).tag(AppState.ProcessSortMode.cpu)
                        Text(state.t("processes.sort.ram")).tag(AppState.ProcessSortMode.ram)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 110)
                }

                if state.processTreeRoots.isEmpty {
                    Text(state.t("overview.collecting_processes"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(state.processTreeRoots.prefix(6)) { node in
                        groupRow(node)
                    }
                }
            }
        }
    }

    private func groupRow(_ node: ProcessNode) -> some View {
        let title = node.entry.appGroupName ?? node.entry.name
        let hottestChildContext = node.children.first?.entry.contextDetail ?? node.children.first?.entry.name
        let subtitle = node.entry.contextDetail ?? hottestChildContext ?? "PID \(node.entry.pid)"

        return Button {
            state.inspectProcessTree(pid: node.entry.pid)
        } label: {
            HStack(spacing: 7) {
                Image(nsImage: ProcessIconCache.shared.icon(forExecutablePath: node.entry.executablePath))
                    .resizable()
                    .frame(width: 16, height: 16)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if node.totalProcessCount > 1 {
                            StatusBadge(
                                text: state.f("overview.process_count_fmt", node.totalProcessCount),
                                color: .secondary
                            )
                        }
                    }
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Text(String(format: "%.1f%%", node.totalCPUPercent))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(node.totalCPUPercent >= 85 ? .orange : .primary)
                    .frame(width: 50, alignment: .trailing)

                Text(SysPulseFormat.bytes(node.totalRSSBytes))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .trailing)

                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pressureColor(_ level: MemoryPressureLevel) -> Color {
        switch level {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        case .unknown: return .gray
        }
    }
}

import SwiftUI
import SysPulseCore

struct OverviewTabView: View {
    @Bindable var state: AppState

    private enum PrimaryVitalKind: String, Identifiable {
        case cpu, memory, disk, battery
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 14) {
            if !state.anomalies.isEmpty {
                anomaliesCard
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if !visiblePrimaryCards.isEmpty {
                primaryVitalsGrid
            }

            if state.prefs.showOverviewNetFans {
                netAndFansCard
            }

            if state.prefs.showOverviewTopGroups {
                topGroupsCard
            }
        }
        .animation(SysPulseMotion.smooth, value: state.anomalies.isEmpty)
    }

    private var visiblePrimaryCards: [PrimaryVitalKind] {
        var list: [PrimaryVitalKind] = []
        if state.prefs.showOverviewCPU { list.append(.cpu) }
        if state.prefs.showOverviewMemory { list.append(.memory) }
        if state.prefs.showOverviewDisk { list.append(.disk) }
        if state.prefs.showOverviewBattery, state.battery != nil { list.append(.battery) }
        return list
    }

    private var anomaliesCard: some View {
        SurfaceCard(padding: 14, tint: state.healthLevel == .critical ? .red : .orange) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(state.t("overview.alerts"), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(state.healthLevel == .critical ? .red : .orange)
                    Spacer()
                    Text(state.t("overview.click_to_inspect"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                }

                VStack(spacing: 4) {
                    ForEach(state.anomalies) { anomaly in
                        Button {
                            withAnimation(SysPulseMotion.snappy) {
                                state.routeToAnomaly(anomaly)
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(anomaly.severity == .critical ? Color.red : Color.orange)
                                    .frame(width: 6, height: 6)
                                    .padding(.top, 5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(anomaly.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                    Text(anomaly.detail)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Color.readableSecondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(Color.readableSecondary)
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 6)
                            .interactiveRow(cornerRadius: 10)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var primaryVitalsGrid: some View {
        let cards = visiblePrimaryCards
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

        if cards.count == 1 {
            primaryCardView(for: cards[0])
        } else if cards.count == 3 {
            VStack(spacing: 12) {
                LazyVGrid(columns: columns, spacing: 12) {
                    primaryCardView(for: cards[0])
                    primaryCardView(for: cards[1])
                }
                primaryCardView(for: cards[2])
            }
        } else {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(cards) { kind in
                    primaryCardView(for: kind)
                }
            }
        }
    }

    @ViewBuilder
    private func primaryCardView(for kind: PrimaryVitalKind) -> some View {
        switch kind {
        case .cpu:
            cpuCard
        case .memory:
            memoryCard
        case .disk:
            diskCard
        case .battery:
            if let bat = state.battery {
                batteryCard(bat)
            }
        }
    }

    private var cpuCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.t("overview.cpu"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    if let temp = state.vitals?.socPeakTempC {
                        Text(state.f("overview.soc_temp_fmt", temp))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(temp >= 85 ? .red : (temp >= 70 ? .orange : Color.readableSecondary))
                            .monospacedDigit()
                    }
                }

                if let v = state.vitals {
                    Text(String(format: "%.1f%%", v.cpuTotalPercent))
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                } else {
                    Text("—")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                }

                if state.prefs.showOverviewSparklines && state.cpuHistory.count >= 2 {
                    SparklineView(
                        values: state.cpuHistory,
                        maxValue: 100,
                        color: (state.vitals?.cpuTotalPercent ?? 0) > 85 ? .orange : .accentColor
                    )
                } else {
                    AnimatedGaugeBar(
                        progress: (state.vitals?.cpuTotalPercent ?? 0) / 100.0,
                        tint: (state.vitals?.cpuTotalPercent ?? 0) > 85 ? .orange : .accentColor
                    )
                }

                if let v = state.vitals {
                    Text(state.f("overview.load_fmt", v.load1, v.load5, v.load15))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    Text("—")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                }
            }
        }
    }

    private var memoryCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.t("overview.memory"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    if let v = state.vitals {
                        StatusBadge(
                            text: v.memoryPressure.localizedLabel(language: state.language),
                            color: pressureColor(v.memoryPressure)
                        )
                    }
                }

                if let v = state.vitals {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(SysPulseFormat.bytes(v.memoryUsedBytes))
                            .font(.system(size: 20, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text("/ \(SysPulseFormat.bytes(v.memoryTotalBytes))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(1)
                    }
                } else {
                    Text("—")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                }

                if state.prefs.showOverviewSparklines && state.memoryHistory.count >= 2 {
                    SparklineView(
                        values: state.memoryHistory,
                        maxValue: 100,
                        color: pressureColor(state.vitals?.memoryPressure ?? .normal)
                    )
                } else {
                    AnimatedGaugeBar(
                        progress: (state.vitals?.memoryUsedPercent ?? 0) / 100.0,
                        tint: pressureColor(state.vitals?.memoryPressure ?? .normal)
                    )
                }

                if let v = state.vitals {
                    Text(state.f("overview.comp_swap_fmt", SysPulseFormat.bytes(v.memoryCompressedBytes), SysPulseFormat.bytes(v.swapUsedBytes)))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    Text("—")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                }
            }
        }
    }

    private var diskCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.t("overview.disk"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    if let v = state.vitals {
                        Text(state.f("overview.used_of_fmt", v.diskUsedPercent, SysPulseFormat.bytes(v.diskTotalBytes)))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }

                if let v = state.vitals {
                    Text(state.f("overview.free_fmt", SysPulseFormat.bytes(v.diskFreeBytes)))
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    Text("—")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                }

                AnimatedGaugeBar(
                    progress: (state.vitals?.diskUsedPercent ?? 0) / 100.0,
                    tint: (state.vitals?.diskUsedPercent ?? 0) > 90 ? .orange : .accentColor
                )

                if let v = state.vitals {
                    Text(state.f("overview.disk_io_fmt", SysPulseFormat.rate(v.diskReadBytesPerSec), SysPulseFormat.rate(v.diskWriteBytesPerSec)))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    Text("—")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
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
        let tintColor: Color = (bat.isAdapterInhibitedSMC || state.isDischargeActive)
            ? .orange
            : (bat.isCharging ? .green : .accentColor)

        return Button {
            if state.prefs.showBatteryTab {
                withAnimation(SysPulseMotion.snappy) {
                    state.selectedTab = .battery
                }
            }
        } label: {
            SurfaceCard(padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(state.t("overview.battery"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.readableSecondary)
                        Spacer()
                        StatusBadge(
                            text: statusText,
                            color: (bat.isAdapterInhibitedSMC || state.isDischargeActive) ? .orange : (bat.isCharging ? .green : .secondary)
                        )
                    }

                    HStack(alignment: .firstTextBaseline) {
                        Text("\(bat.chargePercent)%")
                            .font(.system(size: 20, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Spacer()
                        if let sysW = bat.systemPowerW {
                            Text(state.f("overview.power_fmt", sysW))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                        }
                    }

                    AnimatedGaugeBar(
                        progress: Double(bat.chargePercent) / 100.0,
                        tint: tintColor
                    )

                    if state.prefs.chargeLimitEnabled {
                        Text(state.f("overview.battery_limit_fmt", state.prefs.chargeLimitPercent))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(1)
                    } else if let temp = bat.batteryTempC {
                        Text(String(format: "%.1f°C · %d", temp, bat.cycleCount))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Text("\(bat.cycleCount)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                    }
                }
            }
            .interactiveRow(cornerRadius: 16)
        }
        .buttonStyle(.plain)
    }

    private var netAndFansCard: some View {
        SurfaceCard(padding: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.readableSecondary)
                        Text(state.t("overview.net_fans"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.readableSecondary)
                    }

                    if let v = state.vitals {
                        Text("↓ \(SysPulseFormat.rate(v.netRxBytesPerSec)) · ↑ \(SysPulseFormat.rate(v.netTxBytesPerSec))")
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Text("↓ — · ↑ —")
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Rectangle()
                    .fill(Color.primary.opacity(0.09))
                    .frame(width: 1, height: 30)

                Button {
                    if state.prefs.showFansTab {
                        withAnimation(SysPulseMotion.snappy) {
                            state.selectedTab = .fans
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Image(systemName: "fan")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(state.hasManualFans ? .orange : Color.readableSecondary)
                                if !state.fans.isEmpty {
                                    StatusBadge(
                                        text: (state.hasManualFans ? FanMode.manual : FanMode.auto).localizedLabel(language: state.language),
                                        color: state.hasManualFans ? .orange : .green
                                    )
                                }
                            }
                            Text(fanSummaryText)
                                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                .foregroundStyle(.primary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }

                        if state.prefs.showFansTab {
                            Spacer(minLength: 2)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(Color.readableSecondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .interactiveRow(cornerRadius: 10)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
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
        let topRoots = Array(state.processTreeRoots.prefix(4))

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(state.t("overview.top_groups"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Picker("", selection: $state.processSortMode) {
                        Text(state.t("processes.sort.cpu")).tag(AppState.ProcessSortMode.cpu)
                        Text(state.t("processes.sort.ram")).tag(AppState.ProcessSortMode.ram)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 104)

                    if state.prefs.showProcessesTab {
                        Button {
                            withAnimation(SysPulseMotion.snappy) {
                                state.selectedTab = .processes
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(state.t("overview.view_all"))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.readableSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .interactiveRow(cornerRadius: 8)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if topRoots.isEmpty {
                    Text(state.t("overview.collecting_processes"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.readableSecondary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 2) {
                        ForEach(Array(topRoots.enumerated()), id: \.element.id) { index, node in
                            groupRow(node)
                            if index < topRoots.count - 1 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.06))
                                    .frame(height: 0.7)
                                    .padding(.leading, 32)
                            }
                        }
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
            withAnimation(SysPulseMotion.snappy) {
                state.inspectProcessTree(pid: node.entry.pid)
            }
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: ProcessIconCache.shared.icon(forExecutablePath: node.entry.executablePath))
                    .resizable()
                    .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.system(size: 12.5, weight: .medium))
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
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Text(String(format: "%.1f%%", node.totalCPUPercent))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(node.totalCPUPercent >= 85 ? .orange : .primary)
                    .frame(width: 48, alignment: .trailing)

                Text(SysPulseFormat.bytes(node.totalRSSBytes))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.readableSecondary)
                    .frame(width: 60, alignment: .trailing)

                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(Color.readableSecondary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .interactiveRow(cornerRadius: 10)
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

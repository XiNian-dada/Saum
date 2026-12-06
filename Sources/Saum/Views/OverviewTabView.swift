import SwiftUI
import SaumCore

struct OverviewTabView: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(spacing: 14) {
            OverviewAnomaliesSection(state: state)
            OverviewPrimaryVitalsSection(state: state)

            if state.prefs.showOverviewNetFans {
                OverviewNetAndFansSection(state: state)
            }

            if state.prefs.showOverviewTopGroups {
                OverviewTopGroupsSection(state: state)
            }

            if state.anomalies.isEmpty && !state.suppressedAnomalies.isEmpty {
                OverviewSuppressedFooter(state: state)
            }
        }
    }
}

private struct OverviewPrimaryVitalsSection: View {
    let state: AppState

    private enum PrimaryVitalKind: String, Identifiable {
        case cpu, memory, disk, battery
        var id: String { rawValue }
    }

    var body: some View {
        let cards = visiblePrimaryCards
        if !cards.isEmpty {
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
    }

    private var visiblePrimaryCards: [PrimaryVitalKind] {
        var list: [PrimaryVitalKind] = []
        if state.prefs.showOverviewCPU { list.append(.cpu) }
        if state.prefs.showOverviewMemory { list.append(.memory) }
        if state.prefs.showOverviewDisk { list.append(.disk) }
        if state.prefs.showOverviewBattery, state.battery != nil { list.append(.battery) }
        return list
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
                HStack(alignment: .firstTextBaseline) {
                    Text(state.t("overview.cpu"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    if let temp = state.vitals?.socPeakTempC {
                        Text(state.f("overview.soc_temp_fmt", temp))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(temp >= 95 ? SaumPalette.critical : (temp >= 75 ? SaumPalette.warning : Color.readableSecondary))
                            .monospacedDigit()
                    }
                }
                .frame(height: 18)

                Group {
                    if let v = state.vitals {
                        Text(String(format: "%.1f%%", v.cpuTotalPercent))
                            .font(.title2.weight(.semibold))
                            .monospacedDigit()
                    } else {
                        Text("—")
                            .font(.title2.weight(.semibold))
                    }
                }
                .frame(height: 24, alignment: .leading)

                Group {
                    if state.prefs.showOverviewSparklines && state.cpuHistory.count >= 2 {
                        SparklineView(
                            values: state.cpuHistory,
                            maxValue: 100,
                            color: (state.vitals?.cpuTotalPercent ?? 0) > 85 ? SaumPalette.warning : .accentColor
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(state.t("overview.cpu"))
                        .accessibilityValue(state.vitals.map { String(format: "%.1f%%", $0.cpuTotalPercent) } ?? "—")
                    } else {
                        AnimatedGaugeBar(
                            progress: (state.vitals?.cpuTotalPercent ?? 0) / 100.0,
                            tint: (state.vitals?.cpuTotalPercent ?? 0) > 85 ? SaumPalette.warning : .accentColor
                        )
                    }
                }
                .frame(height: 28, alignment: .center)

                Group {
                    if let v = state.vitals {
                        Text(state.f("overview.load_fmt", v.load1, v.load5, v.load15))
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Text("—")
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                    }
                }
                .frame(height: 15, alignment: .leading)
            }
        }
    }

    private var memoryCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(state.t("overview.memory"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    if let v = state.vitals {
                        Text(v.memoryPressure.localizedLabel(language: state.language))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(v.memoryPressure == .normal ? Color.readableSecondary : pressureColor(v.memoryPressure))
                    }
                }
                .frame(height: 18)

                Group {
                    if let v = state.vitals {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(SaumFormat.bytes(v.memoryUsedBytes))
                                .font(.title2.weight(.semibold))
                                .monospacedDigit()
                            Text("/ \(SaumFormat.bytes(v.memoryTotalBytes))")
                                .font(.subheadline)
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    } else {
                        Text("—")
                            .font(.title2.weight(.semibold))
                    }
                }
                .frame(height: 24, alignment: .leading)

                Group {
                    if state.prefs.showOverviewSparklines && state.memoryHistory.count >= 2 {
                        SparklineView(
                            values: state.memoryHistory,
                            maxValue: 100,
                            color: pressureColor(state.vitals?.memoryPressure ?? .normal)
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(state.t("overview.memory"))
                        .accessibilityValue(state.vitals.map { String(format: "%.0f%%", $0.memoryUsedPercent) } ?? "—")
                    } else {
                        AnimatedGaugeBar(
                            progress: (state.vitals?.memoryUsedPercent ?? 0) / 100.0,
                            tint: pressureColor(state.vitals?.memoryPressure ?? .normal)
                        )
                    }
                }
                .frame(height: 28, alignment: .center)

                Group {
                    if let v = state.vitals {
                        Text(state.f("overview.comp_swap_fmt", SaumFormat.bytes(v.memoryCompressedBytes), SaumFormat.bytes(v.swapUsedBytes)))
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Text("—")
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                    }
                }
                .frame(height: 15, alignment: .leading)
            }
        }
    }

    private var diskCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(state.t("overview.disk"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    if let v = state.vitals {
                        Text(state.f("overview.used_of_fmt", v.diskUsedPercent, SaumFormat.bytes(v.diskTotalBytes)))
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
                .frame(height: 18)

                Group {
                    if let v = state.vitals {
                        Text(state.f("overview.free_fmt", SaumFormat.bytes(v.diskFreeBytes)))
                            .font(.title2.weight(.semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Text("—")
                            .font(.title2.weight(.semibold))
                    }
                }
                .frame(height: 24, alignment: .leading)

                AnimatedGaugeBar(
                    progress: (state.vitals?.diskUsedPercent ?? 0) / 100.0,
                    tint: (state.vitals?.diskUsedPercent ?? 0) > 90 ? SaumPalette.warning : .accentColor
                )
                .frame(height: 28, alignment: .center)

                Group {
                    if let v = state.vitals {
                        Text(state.f("overview.disk_io_fmt", SaumFormat.rate(v.diskReadBytesPerSec), SaumFormat.rate(v.diskWriteBytesPerSec)))
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Text("—")
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                    }
                }
                .frame(height: 15, alignment: .leading)
            }
        }
    }

    private func batteryCard(_ bat: BatteryTelemetry) -> some View {
        let isAtConfiguredLimit = state.prefs.chargeLimitEnabled
            && bat.chargePercent + state.prefs.chargeHysteresisPercent >= state.prefs.chargeLimitPercent
        let isInhibitedBelowLimit = bat.isChargingInhibitedSMC && !isAtConfiguredLimit
        let statusText: String = {
            if bat.isAdapterInhibitedSMC || state.isDischargeActive {
                return state.t("overview.battery_discharging")
            }
            if !bat.isExternalConnected {
                return state.t("overview.battery_on_battery")
            }
            if bat.isCharging {
                return state.t("overview.battery_charging")
            }
            if bat.isChargingInhibitedSMC {
                return state.t(isInhibitedBelowLimit ? "overview.battery_inhibited" : "overview.battery_paused")
            }
            return state.t("overview.battery_ac")
        }()
        let statusTextColor: Color = {
            if bat.isAdapterInhibitedSMC || state.isDischargeActive || isInhibitedBelowLimit {
                return .orange
            }
            if !bat.isExternalConnected {
                return bat.chargePercent <= 20 ? .orange : Color.readableSecondary
            }
            if bat.isCharging {
                return .green
            }
            return Color.readableSecondary
        }()
        let tintColor: Color = (bat.isAdapterInhibitedSMC || state.isDischargeActive || (!bat.isExternalConnected && bat.chargePercent <= 20))
            ? .orange
            : (bat.isCharging ? .green : .accentColor)

        return Button {
            if state.prefs.showBatteryTab {
                state.selectedTab = .battery
            }
        } label: {
            SurfaceCard(padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(state.t("overview.battery"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.readableSecondary)
                        Spacer()
                        Text(statusText)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(statusTextColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(height: 18)

                    HStack(alignment: .firstTextBaseline) {
                        Text("\(bat.chargePercent)%")
                            .font(.title2.weight(.semibold))
                            .monospacedDigit()
                        Spacer()
                        if let sysW = bat.systemPowerW {
                            Text(state.f("overview.power_fmt", sysW))
                                .font(.callout.weight(.medium))
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                        }
                    }
                    .frame(height: 24, alignment: .leading)

                    AnimatedGaugeBar(
                        progress: Double(bat.chargePercent) / 100.0,
                        tint: tintColor
                    )
                    .frame(height: 28, alignment: .center)

                    Group {
                        if state.prefs.chargeLimitEnabled {
                            Text(state.f("overview.battery_limit_fmt", state.prefs.chargeLimitPercent))
                                .font(.subheadline)
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        } else if let temp = bat.batteryTempC {
                            Text(String(format: "%.1f°C · %d", temp, bat.cycleCount))
                                .font(.subheadline)
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        } else {
                            Text(verbatim: "\(bat.cycleCount)")
                                .font(.subheadline)
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                        }
                    }
                    .frame(height: 15, alignment: .leading)
                }
            }
            .interactiveRow(cornerRadius: SaumRadius.card)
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

private struct OverviewNetAndFansSection: View {
    let state: AppState

    var body: some View {
        SurfaceCard(padding: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.readableSecondary)
                        Text(state.t("overview.net_fans"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.readableSecondary)
                    }

                    if let v = state.vitals {
                        HStack(spacing: 6) {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.readableSecondary)
                                Text(SaumFormat.rate(v.netRxBytesPerSec))
                                    .monospacedDigit()
                            }
                            Text("·")
                                .foregroundStyle(Color.readableSecondary)
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.up")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.readableSecondary)
                                Text(SaumFormat.rate(v.netTxBytesPerSec))
                                    .monospacedDigit()
                            }
                        }
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    } else {
                        HStack(spacing: 6) {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.readableSecondary)
                                Text("—")
                            }
                            Text("·")
                                .foregroundStyle(Color.readableSecondary)
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.up")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.readableSecondary)
                                Text("—")
                            }
                        }
                        .font(.callout.weight(.medium))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider()
                    .frame(height: 30)

                Button {
                    if state.prefs.showFansTab {
                        state.selectedTab = .fans
                    }
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Image(systemName: "fan")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(state.hasManualFans ? SaumPalette.warning : Color.readableSecondary)
                                if !state.fans.isEmpty {
                                    Text((state.hasManualFans ? FanMode.manual : FanMode.auto).localizedLabel(language: state.language))
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(state.hasManualFans ? SaumPalette.warning : Color.readableSecondary)
                                }
                            }
                            Text(fanSummaryText)
                                .font(.callout.weight(.medium))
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
}

private struct OverviewTopGroupsSection: View {
    @Bindable var state: AppState

    var body: some View {
        let topRoots = Array(state.processTreeRoots.prefix(4))

        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(state.t("overview.top_groups"))
                        .font(.subheadline.weight(.semibold))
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
                            state.selectedTab = .processes
                        } label: {
                            HStack(spacing: 3) {
                                Text(state.t("overview.view_all"))
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.readableSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .interactiveRow(cornerRadius: SaumRadius.control)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if topRoots.isEmpty {
                    Text(state.t("overview.collecting_processes"))
                        .font(.callout)
                        .foregroundStyle(Color.readableSecondary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 2) {
                        ForEach(topRoots) { node in
                            groupRow(node)
                            if node.id != topRoots.last?.id {
                                SaumHairlineDivider(leadingInset: 32)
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
        let subtitle = node.entry.contextDetail ?? hottestChildContext ?? "PID \(SaumFormat.pid(node.entry.pid))"

        return Button {
            state.inspectProcessTree(pid: node.entry.pid)
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: ProcessIconCache.shared.icon(forExecutablePath: node.entry.executablePath))
                    .resizable()
                    .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.callout.weight(.medium))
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
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Text(String(format: "%.1f%%", node.totalCPUPercent))
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(node.totalCPUPercent >= 85 ? SaumPalette.warning : .primary)
                    .frame(width: 48, alignment: .trailing)

                Text(SaumFormat.bytes(node.totalRSSBytes))
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.readableSecondary)
                    .frame(width: 60, alignment: .trailing)

                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(Color.readableSecondary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .interactiveRow(cornerRadius: SaumRadius.row)
        }
        .buttonStyle(.plain)
    }
}

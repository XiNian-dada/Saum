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
            SurfaceCard(padding: 4) {
                VStack(spacing: 0) {
                    metricRow(cards.prefix(2))
                    if cards.count > 2 {
                        Divider().padding(.horizontal, 12)
                        metricRow(cards.dropFirst(2))
                    }
                }
            }
        }
    }

    private func metricRow(_ cards: ArraySlice<PrimaryVitalKind>) -> some View {
        let chartHeight: CGFloat = cards.contains(.cpu) || cards.contains(.memory) ? 28 : 12
        return HStack(spacing: 0) {
            ForEach(cards) { kind in
                primaryCardView(for: kind, chartHeight: chartHeight)
                    .frame(maxWidth: .infinity)
            }
        }
        .overlay {
            if cards.count == 2 {
                HStack { Divider() }.padding(.vertical, 12)
                    .allowsHitTesting(false)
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
    private func primaryCardView(for kind: PrimaryVitalKind, chartHeight: CGFloat) -> some View {
        switch kind {
        case .cpu:
            Button {
                state.temporarilyRevealedTabs.insert(.processes)
                state.processSortMode = .cpu
                state.selectedTab = .processes
            } label: {
                cpuCard
            }.buttonStyle(.plain)
        case .memory:
            Button {
                state.openMemoryReclaim()
            } label: {
                memoryCard
            }.buttonStyle(.plain)
        case .disk:
            Button {
                state.temporarilyRevealedTabs.insert(.ports)
                state.selectedPortsSection = .logs
                state.selectedTab = .ports
            } label: {
                diskCard(chartHeight: chartHeight)
            }.buttonStyle(.plain)
        case .battery:
            if let bat = state.battery {
                batteryCard(bat, chartHeight: chartHeight)
            }
        }
    }

    private func metricTile<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6, content: content)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .interactiveRow(cornerRadius: SaumRadius.subcard)
    }

    private func reading(_ value: String?, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value ?? "—")
                .font(.system(size: 21, weight: .medium))
                .layoutPriority(1)
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Color.readableSecondary)
            }
        }
        .monospacedDigit()
        .frame(height: 26, alignment: .leading)
    }

    private var cpuCard: some View {
        metricTile {
            Group {
                HStack(alignment: .firstTextBaseline) {
                    Text(state.t("overview.cpu"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    if let temp = state.vitals?.socPeakTempC {
                        Text(state.f("overview.soc_temp_fmt", PopoverTemperatureFormatter.format(temp)))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(temp >= 95 ? SaumPalette.critical : (temp >= 75 ? SaumPalette.warning : Color.readableSecondary))
                            .monospacedDigit()
                    }
                }
                .frame(height: 18)

                reading(state.vitals.map { String(format: "%.1f%%", $0.cpuTotalPercent) })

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

                vitalFooterCaption(state.vitals.map { state.f("overview.load_fmt", $0.load1, $0.load5, $0.load15) })
            }
        }
    }

    private var memoryCard: some View {
        metricTile {
            Group {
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

                reading(
                    state.vitals.map { SaumFormat.bytes($0.memoryUsedBytes) },
                    detail: state.vitals.map { "/ \(SaumFormat.bytes($0.memoryTotalBytes))" }
                )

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

                vitalFooterCaption(state.vitals.map { state.f("overview.comp_swap_fmt", SaumFormat.bytes($0.memoryCompressedBytes), SaumFormat.bytes($0.swapUsedBytes)) })
            }
        }
    }

    private func diskCard(chartHeight: CGFloat) -> some View {
        metricTile {
            Group {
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

                reading(state.vitals.map { state.f("overview.free_fmt", SaumFormat.bytes($0.diskFreeBytes)) })

                AnimatedGaugeBar(
                    progress: (state.vitals?.diskUsedPercent ?? 0) / 100.0,
                    tint: (state.vitals?.diskUsedPercent ?? 0) > 90 ? SaumPalette.warning : .accentColor,
                    height: 4
                )
                .frame(height: chartHeight)

                vitalFooterCaption(state.vitals.map { state.f("overview.disk_io_fmt", SaumFormat.rate($0.diskReadBytesPerSec), SaumFormat.rate($0.diskWriteBytesPerSec)) })
            }
        }
    }

    private func vitalFooterCaption(_ text: String?) -> some View {
        Text(text ?? "—")
            .font(.subheadline)
            .foregroundStyle(Color.readableSecondary)
            .monospacedDigit()
            .lineLimit(1)
            .frame(height: 15, alignment: .leading)
    }

    private func batteryCard(_ bat: BatteryTelemetry, chartHeight: CGFloat) -> some View {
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
        let batteryHealth = HealthLevel.battery(percent: bat.chargePercent, isCharging: bat.isCharging)
        let statusTextColor: Color = {
            if bat.isAdapterInhibitedSMC || state.isDischargeActive { return Color.readableSecondary }
            if isInhibitedBelowLimit { return SaumPalette.warning }
            if !bat.isExternalConnected { return SaumPalette.color(for: batteryHealth) }
            if bat.isCharging { return SaumPalette.normal }
            return Color.readableSecondary
        }()
        let tintColor: Color = {
            if bat.isAdapterInhibitedSMC || state.isDischargeActive { return .accentColor }
            if !bat.isExternalConnected { return SaumPalette.color(for: batteryHealth) }
            return bat.isCharging ? SaumPalette.normal : .accentColor
        }()

        return Button {
            state.temporarilyRevealedTabs.insert(.battery)
            state.selectedTab = .battery
        } label: {
            metricTile {
                Group {
                    HStack(alignment: .firstTextBaseline) {
                        Text(state.t("overview.battery"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.readableSecondary)
                        Spacer()
                        Text(statusText)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(statusTextColor)
                            .lineLimit(1)
                    }
                    .frame(height: 18)

                    HStack(alignment: .firstTextBaseline) {
                        reading("\(bat.chargePercent)%")
                        Spacer()
                        if let sysW = bat.systemPowerW {
                            Text(state.f("overview.power_fmt", sysW))
                                .font(.callout.weight(.medium))
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                        }
                    }

                    AnimatedGaugeBar(
                        progress: Double(bat.chargePercent) / 100.0,
                        tint: tintColor,
                        height: 4
                    )
                    .frame(height: chartHeight)

                    Group {
                        if state.prefs.chargeLimitEnabled {
                            Text(state.f("overview.battery_limit_fmt", state.prefs.chargeLimitPercent))
                                .font(.subheadline)
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        } else if let temp = bat.batteryTempC {
                            Text(state.f("overview.battery_temp_cycles_fmt", PopoverTemperatureFormatter.format(temp), bat.cycleCount))
                                .font(.subheadline)
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        } else {
                            Text(state.f("overview.battery_cycles_fmt", bat.cycleCount))
                                .font(.subheadline)
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                        }
                    }
                    .frame(height: 15, alignment: .leading)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func pressureColor(_ level: MemoryPressureLevel) -> Color {
        switch level {
        case .normal: return SaumPalette.normal
        case .warning: return SaumPalette.warning
        case .critical: return SaumPalette.critical
        case .unknown: return Color.readableSecondary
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
                                    .foregroundStyle(Color.readableSecondary)
                                if !state.fans.isEmpty {
                                    Text((state.hasManualFans ? FanMode.manual : FanMode.auto).localizedLabel(language: state.language))
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(Color.readableSecondary)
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
                    .labelsHidden()
                    .accessibilityLabel(state.t("overview.top_groups"))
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
        let subtitle = node.entry.contextDetail ?? hottestChildContext ?? state.f("processes.pid_label_fmt", SaumFormat.pid(node.entry.pid))

        return Button {
            state.inspectProcessTree(pid: node.entry.pid)
        } label: {
            HStack(spacing: 8) {
                ProcessIconView(executablePath: node.entry.executablePath, size: 18)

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

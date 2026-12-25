import SwiftUI
import SaumCore

struct OverviewTabView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var initialAuditPresented = false

    private var hasInitialAudit: Bool {
        state.lastStartupAuditAt != nil && state.lastPortsAuditAt != nil && state.lastLogsAuditAt != nil
    }

    var body: some View {
        VStack(spacing: SaumSpace.section) {
            if !state.anomalies.isEmpty {
                OverviewAnomaliesSection(state: state)
                    .transition(reduceMotion ? .opacity : .appleReveal)
            }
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
        // Render the first audit snapshot before animating subsequent alert changes.
        .animation(initialAuditPresented && !reduceMotion ? SaumMotion.smooth : nil, value: state.anomalies.isEmpty)
        .onChange(of: hasInitialAudit, initial: true) { _, ready in
            initialAuditPresented = ready
        }
    }
}

private struct OverviewRecentActivity: View {
    let state: AppState

    // Reuse visible vitals updates only when the normal process loop has no consumer.
    private var sampleTick: Date? {
        guard state.activityExpanded, state.isPopoverOpen, !state.isDisplaySleeping, state.selectedTab == .overview,
              !state.showSettings, !state.hasActiveFullProcessConsumer else { return nil }
        return state.lastUpdated ?? .distantPast
    }

    var body: some View {
        RecentActivityView(state: state)
            .task(id: sampleTick) {
                guard !Task.isCancelled, sampleTick != nil else { return }
                if let last = state.lastFullProcessSampleAt, (0..<5).contains(Date().timeIntervalSince(last)), !state.topProcesses.isEmpty {
                    return
                }
                await state.requestFullProcessRefresh(force: false)
            }
    }
}

private struct OverviewPrimaryVitalsSection: View {
    let state: AppState

    var body: some View {
        VStack(spacing: SaumSpace.section) {
            if state.prefs.showOverviewCPU || state.prefs.showOverviewMemory {
                HStack(spacing: 10) {
                    if state.prefs.showOverviewCPU {
                        Button {
                            state.temporarilyRevealedTabs.insert(.processes)
                            state.processSortMode = .cpu
                            state.selectedTab = .processes
                        } label: {
                            cpuCard
                        }
                    }
                    if state.prefs.showOverviewMemory {
                        Button {
                            state.openMemoryReclaim()
                        } label: {
                            memoryCard
                        }
                    }
                }
                .buttonStyle(OverviewMetricButtonStyle())
            }
            OverviewRecentActivity(state: state)
            let battery = state.prefs.showOverviewBattery ? state.battery : nil
            if state.prefs.showOverviewDisk || battery != nil || !state.trustedAppleDevices.devices.isEmpty {
                SurfaceCard(padding: 4) {
                    VStack(spacing: 0) {
                        if state.prefs.showOverviewDisk {
                            let volumes = state.disks.volumes
                            diskCard(volumes.first(where: \.isSystem))
                            ForEach(volumes.filter { !$0.isSystem }) { volume in
                                Divider().padding(.leading, 58).padding(.trailing, 12)
                                diskCard(volume)
                            }
                        }
                        if let battery {
                            if state.prefs.showOverviewDisk {
                                Divider().padding(.leading, 58).padding(.trailing, 12)
                            }
                            batteryCard(battery)
                        }
                        ForEach(state.trustedAppleDevices.devices) { device in
                            if state.prefs.showOverviewDisk || battery != nil || state.trustedAppleDevices.devices.first?.id != device.id {
                                Divider().padding(.leading, 58).padding(.trailing, 12)
                            }
                            TrustedAppleDeviceCard(state: state, monitor: state.trustedAppleDevices, device: device)
                        }
                    }
                    .buttonStyle(OverviewMetricButtonStyle())
                }
            }
        }
    }

    private func metricTile<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        SurfaceCard(padding: 0) {
            VStack(alignment: .leading, spacing: 3, content: content)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .interactiveRow(cornerRadius: SaumRadius.card)
        }
    }

    private func reading(_ value: String?, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value ?? "—")
                .font(.largeTitle.weight(.semibold))
                .layoutPriority(1)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(Color.readableSecondary)
            }
        }
        .monospacedDigit()
        .frame(minHeight: 32, alignment: .leading)
    }

    private var cpuCard: some View {
        metricTile {
            Group {
                HStack(alignment: .firstTextBaseline) {
                    Label(state.t("overview.cpu"), systemImage: "cpu")
                        .font(.body.weight(.semibold))
                    Spacer()
                    if let temp = state.vitals?.socPeakTempC {
                        let tier = ThermalSeverityTier.evaluate(celsius: temp)
                        Text(state.f("overview.soc_temp_fmt", PopoverTemperatureFormatter.format(temp)))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(tier == .critical ? SaumPalette.critical : (tier == .warning ? SaumPalette.warning : Color.readableSecondary))
                            .monospacedDigit()
                    }
                }
                .frame(height: 18)

                reading(state.vitals.map { String(format: "%.1f", $0.cpuTotalPercent) }, detail: state.vitals == nil ? nil : "%")

                Group {
                    if state.prefs.showOverviewSparklines && state.cpuHistory.count >= 2 {
                        SparklineView(
                            samples: state.cpuHistory,
                            maxValue: 100,
                            color: (state.vitals?.cpuTotalPercent ?? 0) > 85 ? SaumPalette.warning : .accentColor,
                            chartHeight: 34,
                            leader: { state.recentActivity.point(at: $0)?.leaders.first?.name }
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
                .frame(height: state.prefs.showOverviewSparklines ? 34 : 14)

                vitalFooterCaption(state.vitals.map { state.f("overview.load_fmt", $0.load1, $0.load5, $0.load15) })
            }
        }
    }

    private var memoryCard: some View {
        metricTile {
            Group {
                HStack(alignment: .firstTextBaseline) {
                    Label(state.t("overview.memory"), systemImage: "memorychip")
                        .font(.body.weight(.semibold))
                    Spacer()
                    if let v = state.vitals {
                        Text(v.memoryPressure.localizedLabel(language: state.language))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(v.memoryPressure == .normal ? Color.readableSecondary : pressureColor(v.memoryPressure))
                    }
                }
                .frame(height: 18)

                let used = state.vitals.map { SaumFormat.bytes($0.memoryUsedBytes).split(separator: " ") }
                reading(used?.first.map(String.init), detail: state.vitals.map { "\(used?.last ?? "") / \(SaumFormat.bytes($0.memoryTotalBytes))" })

                Group {
                    if state.prefs.showOverviewSparklines && state.memoryHistory.count >= 2 {
                        SparklineView(
                            samples: state.memoryHistory,
                            maxValue: 100,
                            color: pressureColor(state.vitals?.memoryPressure ?? .normal),
                            chartHeight: 34,
                            leader: { state.recentActivity.point(at: $0)?.memoryLeader?.name }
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
                .frame(height: state.prefs.showOverviewSparklines ? 34 : 14)

                vitalFooterCaption(state.vitals.map { state.f("overview.comp_swap_fmt", SaumFormat.bytes($0.memoryCompressedBytes), SaumFormat.bytes($0.swapUsedBytes)) })
            }
        }
    }

    private func diskCard(_ volume: DiskVolume?) -> some View {
        let vitals = state.vitals
        let percent = volume?.usedPercent ?? vitals?.diskUsedPercent ?? 0
        let total = volume?.totalBytes ?? vitals?.diskTotalBytes
        let free = volume?.freeBytes ?? vitals?.diskFreeBytes
        let external = volume?.isSystem == false
        let title = external ? (volume?.name ?? "") : state.t("disk.system")
        let rate = volume?.rate(in: vitals)
        return Button {
            state.disks.selection = volume
        } label: {
            OverviewCapacityRow(
                symbol: external ? "externaldrive.fill" : "internaldrive.fill",
                percent: percent,
                tint: percent > 90 ? SaumPalette.warning : .accentColor,
                title: title,
                detail: total.map { state.f("overview.used_of_fmt", percent, DiskVolume.capacity($0)) },
                value: free.map { state.f("overview.free_fmt", DiskVolume.capacity($0)) },
                caption: rate.map { state.f("overview.disk_io_fmt", SaumFormat.rate($0.readPerSec), SaumFormat.rate($0.writePerSec)) }
                    ?? volume?.fileSystem
            )
        }
        .disabled(volume == nil)
        .help(state.f("disk.open_fmt", volume?.name ?? title))
        .accessibilityHint(state.t("disk.title"))
    }

    private func vitalFooterCaption(_ text: String?) -> some View {
        Text(text ?? "—")
            .font(.subheadline)
            .foregroundStyle(Color.readableSecondary)
            .monospacedDigit()
            .lineLimit(1)
            .frame(height: 15, alignment: .leading)
    }

    private func batteryCard(_ bat: BatteryTelemetry) -> some View {
        let status = BatteryPowerStatus(bat, state: state)
        let tint = status == .inhibited ? Color.readableSecondary : status.tint(percent: bat.chargePercent)
        let description: String
        if state.prefs.chargeLimitEnabled {
            description = state.f("overview.battery_limit_fmt", state.prefs.chargeLimitPercent)
        } else if let temp = bat.batteryTempC {
            description = state.f("overview.battery_temp_cycles_fmt", PopoverTemperatureFormatter.format(temp), bat.cycleCount)
        } else {
            description = state.f("overview.battery_cycles_fmt", bat.cycleCount)
        }
        return Button {
            state.temporarilyRevealedTabs.insert(.battery)
            state.selectedTab = .battery
        } label: {
            OverviewCapacityRow(
                symbol: bat.isCharging ? "battery.100percent.bolt" : MenuBarReading.batterySymbol(percent: bat.chargePercent),
                percent: Double(bat.chargePercent),
                tint: tint,
                title: state.t("overview.battery"),
                detail: state.t(status.labelKey(compact: true)),
                value: "\(bat.chargePercent)%",
                caption: [bat.systemPowerW.map { state.f("overview.power_fmt", $0) }, description].compactMap { $0 }.joined(separator: " · "),
                detailColor: tint
            )
        }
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

struct OverviewMetricButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(reduceMotion ? nil : SaumMotion.gentle, value: configuration.isPressed)
    }
}

struct OverviewCapacityRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    let symbol: String
    let percent: Double
    let tint: Color
    let title: String
    let detail: String?
    let value: String?
    let caption: String?
    var detailColor: Color = .readableSecondary

    var body: some View {
        let clamped = min(max(percent / 100, 0), 1)
        let quantizedStep = Int((clamped * 100).rounded())
        let quantizedTrim = CGFloat(quantizedStep) / 100
        HStack(spacing: 12) {
            ZStack {
                Circle().stroke(Color.primary.opacity(contrast == .increased ? 0.24 : 0.10), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: quantizedTrim)
                    .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : SaumMotion.gentle, value: quantizedStep)
                Image(systemName: symbol).font(.body)
            }
            .frame(width: 34, height: 34)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body)
                Text(detail ?? "—").foregroundStyle(detailColor)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 3) {
                Text(value ?? "—").font(.body.weight(.semibold))
                Text(caption ?? "—").foregroundStyle(Color.readableSecondary)
            }
        }
        .font(.subheadline)
        .lineLimit(1)
        .truncationMode(.tail)
        .monospacedDigit()
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .interactiveRow(cornerRadius: SaumRadius.subcard)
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
                        Text(state.t("settings.menubar.network"))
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
                    if !state.prefs.showFansTab {
                        state.temporarilyRevealedTabs.insert(.fans)
                    }
                    state.selectedTab = .fans
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Image(systemName: "fan")
                                    .font(.caption2.weight(.semibold))
                                Text(fanTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundStyle(Color.readableSecondary)
                            Text(fanSummaryText)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.primary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }

                        Spacer(minLength: 2)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .interactiveRow(cornerRadius: SaumRadius.row)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var fanTitle: String {
        let title = state.t("tab.fans")
        guard !state.fans.isEmpty else { return title }
        let mode = state.isFanCurveDrivingFans ? "fans.mode_status.saum_curve"
            : (state.hasManualFans ? "fans.mode_status.manual" : "fans.mode_status.auto")
        return "\(title) · \(state.t(mode))"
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
    @State private var heldSlots: [OverviewProcessSlot]?

    var body: some View {
        let roots = state.processTreeRoots
        let slots = heldSlots ?? OverviewProcessSlot.top(in: roots)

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
                            state.focusedProcessPID = nil
                            state.processSearchQuery = ""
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

                if slots.isEmpty {
                    Text(state.t("overview.collecting_processes"))
                        .font(.callout)
                        .foregroundStyle(Color.readableSecondary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 2) {
                        ForEach(slots) { slot in
                            groupRow(slot, node: slot.liveNode(in: roots))
                            if slot.id != slots.last?.id {
                                Divider().padding(.leading, 32)
                            }
                        }
                    }
                    .onHover { inside in
                        heldSlots = inside ? slots : nil
                    }
                }
            }
        }
        .onChange(of: state.processSortMode) { heldSlots = nil }
        .onChange(of: state.isPopoverOpen) { heldSlots = nil }
        .onChange(of: state.selectedTab) { heldSlots = nil }
        .onDisappear { heldSlots = nil }
    }

    private func groupRow(_ slot: OverviewProcessSlot, node: ProcessNode?) -> some View {
        let entry = node?.entry ?? slot.entry
        let title = entry.appGroupName ?? entry.name
        let child = node?.children.first?.entry
        let subtitle = entry.contextDetail ?? child?.contextDetail ?? child?.name ?? state.f("processes.pid_label_fmt", SaumFormat.pid(entry.pid))

        return Button {
            guard let live = slot.liveNode(in: state.processTreeRoots) else { return }
            state.inspectProcessTree(pid: live.id)
        } label: {
            HStack(spacing: 8) {
                ProcessIconView(executablePath: entry.executablePath, size: 18)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let node, node.totalProcessCount > 1 {
                            StatusBadge(
                                text: state.f("overview.process_count_fmt", node.totalProcessCount),
                                color: .secondary
                            )
                        }
                    }
                    Text(node == nil ? state.t("overview.process_unavailable") : subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                if let node {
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
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .interactiveRow(cornerRadius: SaumRadius.row)
        }
        .buttonStyle(.plain)
        .disabled(node == nil)
    }
}

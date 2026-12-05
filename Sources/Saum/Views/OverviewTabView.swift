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

private struct OverviewAnomaliesSection: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var expandedAnomalyID: String?
    @State private var showSuppressed = false
    @State private var pendingTerminate: PendingProcessTermination?
    @State private var pendingDisableStartup: (id: String, label: String)?

    private var summaryBreakdown: String {
        var parts: [String] = []
        if state.criticalAnomalyCount > 0 {
            parts.append(state.f("health.critical_short_fmt", state.criticalAnomalyCount))
        }
        if state.warningAnomalyCount > 0 {
            parts.append(state.f("health.warning_short_fmt", state.warningAnomalyCount))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        if !state.anomalies.isEmpty || !state.suppressedAnomalies.isEmpty {
            let currentUser = NSUserName()
            SurfaceCard(padding: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    if !state.suppressedAnomalies.isEmpty {
                        HStack(spacing: 6) {
                            Text(state.t("overview.alerts"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.readableSecondary)

                            if !summaryBreakdown.isEmpty {
                                Text("· \(summaryBreakdown)")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color.readableSecondary)
                                    .monospacedDigit()
                            }

                            Spacer()

                            Button {
                                withAnimation(reduceMotion ? nil : SaumMotion.snappy) {
                                    showSuppressed.toggle()
                                }
                            } label: {
                                Text(state.f("alerts.muted_badge_fmt", state.suppressedAnomalies.count))
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.readableSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(
                                        ZStack {
                                            Capsule().fill(Color.primary.opacity(0.08))
                                            HoverHighlightBackdrop(isCapsule: true, hoverAlpha: 0.08)
                                        }
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(state.t(showSuppressed ? "common.expanded" : "common.collapsed"))
                        }
                        .padding(.horizontal, 4)
                    }

                    VStack(spacing: 4) {
                        ForEach(state.anomalies) { anomaly in
                            anomalyRow(anomaly, currentUser: currentUser)
                        }
                    }

                    if showSuppressed && !state.suppressedAnomalies.isEmpty {
                        SaumHairlineDivider()
                            .padding(.top, 2)

                        SuppressedAnomaliesList(state: state)
                    }
                }
            }
            .processTerminationDialog($pendingTerminate, state: state)
            .confirmationDialog(
                state.t("startup.confirm.disable_title"),
                isPresented: Binding(
                    get: { pendingDisableStartup != nil },
                    set: { if !$0 { pendingDisableStartup = nil } }
                )
            ) {
                if let target = pendingDisableStartup {
                    Button(state.f("startup.confirm.disable_action", target.label), role: .destructive) {
                        state.disableStartupItemByID(target.id)
                        pendingDisableStartup = nil
                    }
                }
                Button(state.t("common.cancel"), role: .cancel) {
                    pendingDisableStartup = nil
                }
            } message: {
                if let target = pendingDisableStartup {
                    Text(state.f("startup.confirm.disable_msg", target.label))
                }
            }
        }
    }

    private func anomalyRow(_ anomaly: Anomaly, currentUser: String) -> some View {
        let isExpanded = expandedAnomalyID == anomaly.id
        let dotColor: Color = anomaly.severity == .critical ? SaumPalette.critical : SaumPalette.warning

        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : SaumMotion.snappy) {
                    expandedAnomalyID = isExpanded ? nil : anomaly.id
                }
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: anomaly.severity == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(dotColor)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(anomaly.title)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(isExpanded ? 2 : 1)
                        Text(anomaly.detail)
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(isExpanded ? 2 : 1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: isExpanded)
                        .padding(.top, 3)
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 6)
                .interactiveRow(cornerRadius: SaumRadius.row)
            }
            .buttonStyle(.plain)
            .accessibilityValue(state.t(isExpanded ? "common.expanded" : "common.collapsed"))

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if !anomaly.advice.isEmpty {
                        Text(anomaly.advice)
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    actionButtons(for: anomaly, currentUser: currentUser)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                        .overlay(
                            RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
                        )
                )
                .padding(.horizontal, 4)
                .padding(.bottom, 2)
                .transition(reduceMotion ? .opacity : .appleReveal)
            }
        }
    }

    @ViewBuilder
    private func actionButtons(for anomaly: Anomaly, currentUser: String) -> some View {
        switch anomaly.target {
        case .startupItem(let id, let label, let plistPath, let canToggle):
            HStack(spacing: 6) {
                if canToggle {
                    Button(state.t("startup.disable"), role: .destructive) {
                        pendingDisableStartup = (id: id, label: label)
                    }
                    .compactPillButton(.destructive)
                }
                Button(state.t("startup.reveal_plist")) {
                    SystemActions.revealInFinder(path: plistPath)
                }
                .compactPillButton(.neutral)
                Button(state.t("alerts.action.inspect")) {
                    state.inspectStartupItem(id: id)
                }
                .compactPillButton(.neutral)
                Spacer(minLength: 0)
                Button(state.t("alerts.action.ignore")) {
                    expandedAnomalyID = nil
                    state.muteAnomaly(anomaly)
                }
                .compactPillButton(.neutral)
            }

        case .listeningPort(_, let command, let pid, _, _, let user):
            HStack(spacing: 6) {
                Button(state.t("alerts.action.view_process")) {
                    state.inspectProcessTree(pid: pid)
                }
                .compactPillButton(.prominent)
                Button(state.t("alerts.action.trust_port")) {
                    expandedAnomalyID = nil
                    state.muteAnomaly(anomaly)
                }
                .compactPillButton(.neutral)
                if let appKey = AnomalyEngine.portAppMuteKey(forPortMuteKey: anomaly.muteKey) {
                    Button(state.t("alerts.action.trust_port_app")) {
                        expandedAnomalyID = nil
                        state.muteAnomalyKey(appKey, displayName: command)
                    }
                    .compactPillButton(.neutral)
                }
                Spacer(minLength: 0)
                if user == currentUser {
                    if let forceTarget = state.forceKillEligibleTargetsByPID[pid] {
                        Button(state.t("alerts.action.force_quit"), role: .destructive) {
                            pendingTerminate = .forceKill(forceTarget)
                        }
                        .compactPillButton(.destructive)
                    } else {
                        Button(state.t("alerts.action.terminate"), role: .destructive) {
                            if let target = state.prepareProcessTermination(pid: pid, name: command) {
                                pendingTerminate = .graceful(target)
                            }
                        }
                        .compactPillButton(.destructive)
                    }
                }
            }

        case .memory:
            HStack(spacing: 6) {
                Button(state.t("alerts.action.check_memory_procs")) {
                    state.inspectMemoryConsumers()
                }
                .compactPillButton(.prominent)
                snoozeMenu(for: anomaly)
                Spacer(minLength: 0)
                Button(state.t("alerts.action.ignore")) {
                    expandedAnomalyID = nil
                    state.muteAnomaly(anomaly)
                }
                .compactPillButton(.neutral)
            }

        case .diskSpace:
            HStack(spacing: 6) {
                Button(state.t("alerts.action.scan_caches")) {
                    state.inspectDiskCaches()
                }
                .compactPillButton(.prominent)
                Button(state.t("alerts.action.storage_settings")) {
                    SystemActions.openStorageSettings()
                }
                .compactPillButton(.neutral)
                Spacer(minLength: 0)
                snoozeMenu(for: anomaly)
            }

        case .diskWrite:
            HStack(spacing: 6) {
                Button(state.t("alerts.action.view_processes")) {
                    state.routeToAnomaly(anomaly)
                }
                .compactPillButton(.prominent)
                snoozeMenu(for: anomaly)
                Spacer(minLength: 0)
                Button(state.t("alerts.action.ignore")) {
                    expandedAnomalyID = nil
                    state.muteAnomaly(anomaly)
                }
                .compactPillButton(.neutral)
            }

        case .process(let pid, let name, let canTerminate):
            HStack(spacing: 6) {
                Button(state.t("alerts.action.view_process")) {
                    state.inspectProcessTree(pid: pid)
                }
                .compactPillButton(.prominent)
                if canTerminate {
                    if let forceTarget = state.forceKillEligibleTargetsByPID[pid] {
                        Button(state.t("alerts.action.force_quit"), role: .destructive) {
                            pendingTerminate = .forceKill(forceTarget)
                        }
                        .compactPillButton(.destructive)
                    } else {
                        Button(state.t("alerts.action.terminate"), role: .destructive) {
                            if let target = state.prepareProcessTermination(pid: pid, name: name) {
                                pendingTerminate = .graceful(target)
                            }
                        }
                        .compactPillButton(.destructive)
                    }
                }
                Spacer(minLength: 0)
                snoozeMenu(for: anomaly)
                Button(state.t("alerts.action.ignore")) {
                    expandedAnomalyID = nil
                    state.muteAnomaly(anomaly)
                }
                .compactPillButton(.neutral)
            }

        case .largeLog(let path, _):
            HStack(spacing: 6) {
                Button(state.t("alerts.action.reveal_file")) {
                    SystemActions.revealInFinder(path: path)
                }
                .compactPillButton(.prominent)
                Button(state.t("alerts.action.inspect")) {
                    state.routeToAnomaly(anomaly)
                }
                .compactPillButton(.neutral)
                Spacer(minLength: 0)
                Button(state.t("alerts.action.ignore")) {
                    expandedAnomalyID = nil
                    state.muteAnomaly(anomaly)
                }
                .compactPillButton(.neutral)
            }

        case .none:
            HStack(spacing: 6) {
                Button(state.t("alerts.action.inspect")) {
                    state.routeToAnomaly(anomaly)
                }
                .compactPillButton(.neutral)
                Spacer(minLength: 0)
                Button(state.t("alerts.action.ignore")) {
                    expandedAnomalyID = nil
                    state.muteAnomaly(anomaly)
                }
                .compactPillButton(.neutral)
            }
        }
    }

    private func snoozeMenu(for anomaly: Anomaly) -> some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        return Menu {
            Button(state.t("alerts.action.snooze_1h")) {
                expandedAnomalyID = nil
                state.snoozeAnomaly(anomaly, preset: .oneHour)
            }
            Button(state.t("alerts.action.snooze_today")) {
                expandedAnomalyID = nil
                state.snoozeAnomaly(anomaly, preset: .restOfToday)
            }
            Button(state.t("alerts.action.snooze_reboot")) {
                expandedAnomalyID = nil
                state.snoozeAnomaly(anomaly, preset: .untilReboot)
            }
            if state.battery?.isExternalConnected == false {
                Divider()
                Button(state.t("alerts.action.snooze_ac")) {
                    expandedAnomalyID = nil
                    state.snoozeAnomaly(anomaly, preset: .untilPluggedIn)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(state.t("alerts.action.snooze"))
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .frame(minHeight: 26)
            .background {
                ZStack {
                    Capsule().fill(Color.primary.opacity(isHighContrast ? 0.14 : 0.10))
                    HoverHighlightBackdrop(
                        cornerRadius: 0,
                        isCapsule: true,
                        hoverColor: .labelColor,
                        hoverAlpha: 0.09
                    )
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(Color.primary.opacity(isHighContrast ? 0.48 : 0.22), lineWidth: isHighContrast ? 1.0 : 0.75)
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

private struct OverviewSuppressedFooter: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false

    var body: some View {
        SurfaceCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(reduceMotion ? nil : SaumMotion.snappy) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "bell.slash")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.readableSecondary)
                        Text(state.f("alerts.suppressed_footer_fmt", state.suppressedAnomalies.count))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.readableSecondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }
                    .padding(.vertical, 2)
                    .padding(.horizontal, 4)
                    .interactiveRow(cornerRadius: SaumRadius.control)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(state.t(isExpanded ? "common.expanded" : "common.collapsed"))

                if isExpanded {
                    SuppressedAnomaliesList(state: state)
                        .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
    }
}

private struct SuppressedAnomaliesList: View {
    let state: AppState

    private var deduplicatedSuppressed: [Anomaly] {
        var seen = Set<String>()
        return state.suppressedAnomalies.filter { seen.insert($0.muteKey).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(state.t("alerts.suppressed_header"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)
                Spacer()
                Button(state.t("alerts.restore_all")) {
                    state.restoreAllSuppressedAnomalies()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .buttonStyle(.plain)
            }

            ForEach(deduplicatedSuppressed) { anomaly in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(anomaly.title)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(1)
                        let appKey = AnomalyEngine.portAppMuteKey(forPortMuteKey: anomaly.muteKey)
                        let snoozeStatus = state.activeSnoozeStatus(for: anomaly.muteKey)
                            ?? appKey.flatMap { state.activeSnoozeStatus(for: $0) }
                        switch snoozeStatus {
                        case .timed(let remaining):
                            Text(state.f("alerts.snoozed_remaining_fmt", SaumFormat.duration(remaining, language: state.language)))
                                .font(.caption)
                                .foregroundStyle(Color.readableSecondary.opacity(0.8))
                                .monospacedDigit()
                        case .untilReboot:
                            Text(state.t("alerts.snoozed_until_reboot"))
                                .font(.caption)
                                .foregroundStyle(Color.readableSecondary.opacity(0.8))
                        case .untilPluggedIn:
                            Text(state.t("alerts.snoozed_until_ac"))
                                .font(.caption)
                                .foregroundStyle(Color.readableSecondary.opacity(0.8))
                        case nil:
                            Text(state.t("alerts.muted_permanently"))
                                .font(.caption)
                                .foregroundStyle(Color.readableSecondary.opacity(0.8))
                        }
                    }
                    Spacer()
                    Button(state.t("alerts.restore")) {
                        if state.isMuteKeySuppressed(anomaly.muteKey) {
                            state.unmuteAnomalyKey(anomaly.muteKey)
                        }
                        if let appKey = AnomalyEngine.portAppMuteKey(forPortMuteKey: anomaly.muteKey),
                           state.isMuteKeySuppressed(appKey) {
                            state.unmuteAnomalyKey(appKey)
                        }
                    }
                    .compactPillButton(.neutral)
                }
                .padding(.vertical, 3)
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

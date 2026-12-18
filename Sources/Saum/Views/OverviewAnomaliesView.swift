import SwiftUI
import SaumCore

struct OverviewAnomaliesSection: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var expandedAnomalyID: String?
    @State private var showSuppressed = false
    @State private var pendingTerminate: PendingProcessTermination?
    @State private var pendingDisableStartup: (id: String, label: String)?

    var summaryBreakdown: String {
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
        if !state.anomalies.isEmpty {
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
            .clipShape(RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous))
            .onAppear { state.motionBindings?.expandedAnomaly = $expandedAnomalyID }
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

    func anomalyRow(_ anomaly: Anomaly, currentUser: String) -> some View {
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
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .lineLimit(isExpanded ? nil : 1)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(anomaly.detail)
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(isExpanded ? 2 : 1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : SaumMotion.snappy, value: isExpanded)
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
    func actionButtons(for anomaly: Anomaly, currentUser: String) -> some View {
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
                trustMenu(for: anomaly, command: command)
                snoozeMenu(for: anomaly)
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
                Button(state.t("memory.reclaim.action_short")) {
                    state.openMemoryReclaim()
                }
                .compactPillButton(.prominent)
                Button(state.t("alerts.action.check_memory_procs")) {
                    state.inspectMemoryConsumers()
                }
                .compactPillButton(.neutral)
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

    func trustMenu(for anomaly: Anomaly, command: String) -> some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        return Menu {
            Button(state.t("alerts.action.trust_port")) {
                expandedAnomalyID = nil
                state.muteAnomaly(anomaly)
            }
            if let appKey = AnomalyEngine.portAppMuteKey(forPortMuteKey: anomaly.muteKey) {
                Button(state.t("alerts.action.trust_port_app")) {
                    expandedAnomalyID = nil
                    state.muteAnomalyKey(appKey, displayName: command)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(state.t("alerts.action.trust_menu"))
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
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    func snoozeMenu(for anomaly: Anomaly) -> some View {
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
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

struct OverviewSuppressedFooter: View {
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

struct SuppressedAnomaliesList: View {
    let state: AppState

    var deduplicatedSuppressed: [Anomaly] {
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
                            .monospacedDigit()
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

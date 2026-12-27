import SwiftUI
import SaumCore

private func uniqueSuppressedAnomalies(_ anomalies: [Anomaly]) -> [Anomaly] {
    var seen = Set<String>()
    return anomalies.filter { seen.insert($0.muteKey).inserted }
}

private struct AlertGlyph: View {
    let symbol: String
    let tint: Color
    var accented = false

    static let side: CGFloat = 22
    static let textInset = SaumSpace.sm + side + SaumSpace.md

    var body: some View {
        OverviewSymbolTile(symbol: symbol, tint: tint, size: Self.side)
            .font(.callout.weight(.semibold))
            .padding(.leading, SaumSpace.sm)
            .overlay(alignment: .leading) {
                if accented {
                    Capsule()
                        .fill(OverviewGlyphInk(tint: tint))
                        .frame(width: 2, height: 14)
                        .padding(.leading, SaumSpace.xxs)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

struct OverviewAnomaliesSection: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedAnomalyID: String?
    @State private var collapsedPrimaryAnomalyID: String?
    @State private var showAdditionalAnomalies = false
    @State private var showSuppressed = false
    @State private var pendingTerminate: PendingProcessTermination?
    @State private var pendingDisableStartup: (id: String, label: String)?

    @Environment(\.colorSchemeContrast) private var contrast
    private var secondary: Color { .overviewSecondary(contrast) }

    var summaryBreakdown: String {
        severitySummary(criticalCount: state.criticalAnomalyCount, warningCount: state.warningAnomalyCount)
    }

    private func severitySummary(for anomalies: [Anomaly]) -> String {
        var criticalCount = 0
        var warningCount = 0
        for anomaly in anomalies {
            switch anomaly.severity {
            case .critical: criticalCount += 1
            case .warning: warningCount += 1
            case .healthy: break
            }
        }
        return severitySummary(criticalCount: criticalCount, warningCount: warningCount)
    }

    private func severitySummary(criticalCount: Int, warningCount: Int) -> String {
        var parts: [String] = []
        if criticalCount > 0 {
            parts.append(state.f("health.critical_short_fmt", criticalCount))
        }
        if warningCount > 0 {
            parts.append(state.f("health.warning_short_fmt", warningCount))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        if let primaryAnomaly = state.anomalies.max(by: { $0.severity < $1.severity }) {
            let currentUser = NSUserName()
            let additionalAnomalies = state.anomalies.filter { $0.id != primaryAnomaly.id }
            let hasAdditionalAnomalies = !additionalAnomalies.isEmpty
            let suppressed = uniqueSuppressedAnomalies(state.suppressedAnomalies)
            SurfaceCard(padding: SaumSpace.list) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: SaumSpace.sm) {
                        Image(systemName: primaryAnomaly.severity == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(OverviewGlyphInk(tint: SaumPalette.color(for: primaryAnomaly.severity)))
                            .accessibilityHidden(true)

                        Text(
                            state.anomalies.count == 1
                                ? state.t("overview.needs_attention_one")
                                : state.f("overview.needs_attention_many_fmt", state.anomalies.count)
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .lineLimit(1)

                        if state.anomalies.count > 1 && !summaryBreakdown.isEmpty {
                            Text("· \(summaryBreakdown)")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(secondary)
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 0)

                        if !suppressed.isEmpty {
                            Button {
                                withAnimation(reduceMotion ? nil : SaumMotion.snappy) {
                                    showSuppressed.toggle()
                                }
                            } label: {
                                Text(state.f("alerts.muted_badge_fmt", suppressed.count))
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(secondary)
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
                                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: SaumStroke.hairline)
                                    )
                            }
                            .buttonStyle(.plain)
                            .modifier(OverviewButtonFocus(radius: SaumRadius.subcard))
                            .fixedSize()
                            .accessibilityValue(state.t(showSuppressed ? "common.expanded" : "common.collapsed"))
                        }
                    }
                    .padding(.horizontal, SaumSpace.sm)

                    anomalyRow(
                        primaryAnomaly,
                        currentUser: currentUser,
                        isPrimary: true
                    )

                    if hasAdditionalAnomalies {
                        Divider()

                        additionalAnomaliesDisclosureRow(additionalAnomalies)

                        if showAdditionalAnomalies {
                            VStack(spacing: 4) {
                                ForEach(additionalAnomalies) { anomaly in
                                    anomalyRow(anomaly, currentUser: currentUser)
                                }
                            }
                            .transition(reduceMotion ? .opacity : .appleReveal)
                        }
                    }

                    if showSuppressed && !suppressed.isEmpty {
                        Divider()
                            .padding(.top, 2)

                        SuppressedAnomaliesList(state: state, listed: suppressed)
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

    func anomalyRow(
        _ anomaly: Anomaly,
        currentUser: String,
        isPrimary: Bool = false
    ) -> some View {
        let defaultsToExpanded = isPrimary && anomaly.severity == .critical
        let isExpanded = defaultsToExpanded ? collapsedPrimaryAnomalyID != anomaly.id : expandedAnomalyID == anomaly.id
        let symbol = switch anomaly.severity {
        case .critical: "exclamationmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .healthy: "checkmark.circle.fill"
        }

        return VStack(alignment: .leading, spacing: SaumSpace.xxs) {
            Button {
                withAnimation(reduceMotion ? nil : SaumMotion.panel) {
                    if defaultsToExpanded {
                        collapsedPrimaryAnomalyID = isExpanded ? anomaly.id : nil
                    } else {
                        expandedAnomalyID = isExpanded ? nil : anomaly.id
                    }
                }
            } label: {
                HStack(alignment: .top, spacing: SaumSpace.md) {
                    AlertGlyph(symbol: symbol, tint: SaumPalette.color(for: anomaly.severity), accented: isPrimary)
                    VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                        Text(anomaly.title)
                            .font(.body.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .lineLimit(isExpanded ? nil : 1)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minHeight: AlertGlyph.side)
                            .accessibilityLabel(Text(verbatim: "\(anomaly.severity.localizedLabel(language: state.language)), \(anomaly.title)"))
                        if isExpanded {
                            Text(anomaly.detail)
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: SaumSpace.section, height: AlertGlyph.side)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, SaumSpace.xs)
                .padding(.trailing, SaumSpace.sm)
                .interactiveRow(cornerRadius: SaumRadius.row)
            }
            .buttonStyle(.plain)
            .modifier(OverviewButtonFocus())
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityValue(state.t(isExpanded ? "common.expanded" : "common.collapsed"))
            .help(anomaly.detail)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if !anomaly.advice.isEmpty {
                        Text(anomaly.advice)
                            .font(.subheadline)
                            .foregroundStyle(secondary)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    actionButtons(for: anomaly, currentUser: currentUser)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, AlertGlyph.textInset)
                .padding(.trailing, SaumSpace.sm)
                .padding(.bottom, SaumSpace.sm)
                .transition(reduceMotion ? .opacity : .appleReveal)
            }
        }
    }

    private func additionalAnomaliesDisclosureRow(_ anomalies: [Anomaly]) -> some View {
        let summary = severitySummary(for: anomalies)
        let label = summary.isEmpty ? "+\(anomalies.count)" : "+\(anomalies.count) · \(summary)"
        return Button {
            withAnimation(reduceMotion ? nil : SaumMotion.panel) {
                showAdditionalAnomalies.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Text(label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(secondary)
                    .monospacedDigit()
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(secondary)
                    .rotationEffect(.degrees(showAdditionalAnomalies ? 90 : 0))
                    .frame(width: SaumSpace.section)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, SaumSpace.sm)
            .padding(.leading, AlertGlyph.textInset)
            .padding(.trailing, SaumSpace.sm)
            .interactiveRow(cornerRadius: SaumRadius.row)
        }
        .buttonStyle(.plain)
        .modifier(OverviewButtonFocus())
        .accessibilityLabel("\(state.t("overview.alerts")), \(summary)")
        .accessibilityValue(state.t(showAdditionalAnomalies ? "common.expanded" : "common.collapsed"))
    }

    private func actionButtons(for anomaly: Anomaly, currentUser: String) -> some View {
        HStack(spacing: 6) {
            primaryActionControl(for: anomaly)

            Menu {
                secondaryActions(for: anomaly, currentUser: currentUser)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(secondary)
                    .frame(width: 24, height: 24)
                    .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.control, hoverAlpha: 0.08))
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(state.t("footer.more"))
            .accessibilityLabel(state.t("footer.more"))
        }
    }

    @ViewBuilder
    private func primaryActionControl(for anomaly: Anomaly) -> some View {
        let content = Group {
            switch anomaly.target {
            case .process(let pid, _, _), .listeningPort(_, _, let pid, _, _, _):
                Button(state.t("alerts.action.view_process")) { state.inspectProcessTree(pid: pid) }
            case .startupItem(let id, _, _, _):
                Button(state.t("alerts.action.inspect")) { state.inspectStartupItem(id: id) }
            case .memory:
                Button(state.t("memory.reclaim.action_short")) { state.openMemoryReclaim() }
            case .diskSpace:
                Button(state.t("alerts.action.scan_caches")) { state.inspectDiskCaches() }
            case .diskWrite:
                snoozeMenu(for: anomaly)
                    .menuStyle(.button)
            case .largeLog(let path, _):
                Button(state.t("alerts.action.reveal_file")) { SystemActions.revealInFinder(path: path) }
            case .none:
                Button(state.t("alerts.action.inspect")) { state.routeToAnomaly(anomaly) }
            }
        }
        if anomaly.severity == .critical {
            content
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        } else {
            content
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private func secondaryActions(for anomaly: Anomaly, currentUser: String) -> some View {
        switch anomaly.target {
        case .startupItem(let id, let label, let plistPath, let canToggle):
            Button(state.t("startup.reveal_plist")) { SystemActions.revealInFinder(path: plistPath) }
            ignoreButton(for: anomaly)
            if canToggle {
                Divider()
                Button(state.t("startup.disable"), role: .destructive) {
                    pendingDisableStartup = (id: id, label: label)
                }
            }
        case .listeningPort(_, let command, let pid, _, _, let user):
            trustMenu(for: anomaly, command: command)
            snoozeMenu(for: anomaly)
            if user == currentUser {
                Divider()
                terminationButton(pid: pid, name: command)
            }
        case .memory:
            Button(state.t("alerts.action.check_memory_procs")) { state.inspectMemoryConsumers() }
            snoozeMenu(for: anomaly)
            ignoreButton(for: anomaly)
        case .diskSpace:
            Button(state.t("alerts.action.storage_settings")) { SystemActions.openStorageSettings() }
            snoozeMenu(for: anomaly)
        case .process(let pid, let name, let canTerminate):
            snoozeMenu(for: anomaly)
            ignoreButton(for: anomaly)
            if canTerminate {
                Divider()
                terminationButton(pid: pid, name: name)
            }
        case .largeLog:
            Button(state.t("alerts.action.inspect")) { state.routeToAnomaly(anomaly) }
            ignoreButton(for: anomaly)
        case .diskWrite, .none:
            ignoreButton(for: anomaly)
        }
    }

    private func ignoreButton(for anomaly: Anomaly) -> some View {
        Button(state.t("alerts.action.ignore")) {
            expandedAnomalyID = nil
            state.muteAnomaly(anomaly)
        }
    }

    @ViewBuilder
    private func terminationButton(pid: Int32, name: String) -> some View {
        if state.terminatingPIDs.contains(pid) {
            Button(state.t("processes.quitting")) {}
                .disabled(true)
        } else if let forceTarget = state.forceKillEligibleTargetsByPID[pid] {
            Button(state.t("alerts.action.force_quit"), role: .destructive) {
                guard pendingTerminate == nil, !state.terminatingPIDs.contains(pid),
                      state.forceKillEligibleTargetsByPID[pid] == forceTarget else { return }
                pendingTerminate = .forceKill(forceTarget)
            }
        } else {
            Button(state.t("alerts.action.terminate"), role: .destructive) {
                guard pendingTerminate == nil, !state.terminatingPIDs.contains(pid) else { return }
                if let target = state.prepareProcessTermination(pid: pid, name: name) {
                    pendingTerminate = .graceful(target)
                }
            }
        }
    }

    func trustMenu(for anomaly: Anomaly, command: String) -> some View {
        Menu(state.t("alerts.action.trust_menu")) {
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
        }
    }

    func snoozeMenu(for anomaly: Anomaly) -> some View {
        Menu(state.t("alerts.action.snooze")) {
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
        }
    }
}

struct OverviewSuppressedFooter: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false

    @Environment(\.colorSchemeContrast) private var contrast
    private var secondary: Color { .overviewSecondary(contrast) }

    var body: some View {
        let suppressed = uniqueSuppressedAnomalies(state.suppressedAnomalies)
        SurfaceCard(padding: SaumSpace.list) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(reduceMotion ? nil : SaumMotion.panel) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: SaumSpace.md) {
                        AlertGlyph(symbol: "bell.slash", tint: .readableSecondary)
                        Text(state.f("alerts.suppressed_footer_fmt", suppressed.count))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(secondary)
                            .monospacedDigit()
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: SaumSpace.section)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, SaumSpace.xs)
                    .padding(.trailing, SaumSpace.sm)
                    .interactiveRow(cornerRadius: SaumRadius.control)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(OverviewButtonFocus(radius: SaumRadius.control))
                .accessibilityValue(state.t(isExpanded ? "common.expanded" : "common.collapsed"))

                if isExpanded {
                    SuppressedAnomaliesList(state: state, listed: suppressed)
                        .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
    }
}

private struct SuppressedAnomaliesList: View {
    let state: AppState
    let listed: [Anomaly]

    @Environment(\.colorSchemeContrast) private var contrast
    private var secondary: Color { .overviewSecondary(contrast) }

    private var duplicateLogNames: Set<String> {
        var seen = Set<String>()
        var duplicates = Set<String>()
        for anomaly in listed {
            if case .largeLog(_, let name) = anomaly.target, !seen.insert(name).inserted {
                duplicates.insert(name)
            }
        }
        return duplicates
    }

    var body: some View {
        let duplicateNames = duplicateLogNames
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(state.t("alerts.suppressed_header"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(secondary)
                Spacer(minLength: 0)
                if listed.count > 1 {
                    Button(state.f("alerts.restore_listed_fmt", listed.count)) {
                        state.restoreListedAlerts(Set(listed.map(\.muteKey)))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(contrast == .increased ? Color.primary : Color.accentColor)
                    .monospacedDigit()
                    .buttonStyle(.plain)
                }
            }

            ForEach(listed, id: \.muteKey) { anomaly in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                        Text(anomaly.title)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if case .largeLog(let path, let name) = anomaly.target, duplicateNames.contains(name) {
                            let directory = (path as NSString).deletingLastPathComponent
                            Text(verbatim: (directory as NSString).abbreviatingWithTildeInPath)
                                .font(.caption)
                                .foregroundStyle(secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        let appKey = AnomalyEngine.portAppMuteKey(forPortMuteKey: anomaly.muteKey)
                        if let appKey, state.isMuteKeySuppressed(appKey) {
                            Text(state.t("alerts.restore_app_scope"))
                                .font(.caption)
                                .foregroundStyle(secondary)
                        }
                        let snoozeStatus = state.activeSnoozeStatus(for: anomaly.muteKey)
                            ?? appKey.flatMap { state.activeSnoozeStatus(for: $0) }
                        switch snoozeStatus {
                        case .timed(let remaining):
                            Text(state.f("alerts.snoozed_remaining_fmt", SaumFormat.duration(remaining, language: state.language)))
                                .font(.caption)
                                .monospacedDigit()
                        case .untilReboot:
                            Text(state.t("alerts.snoozed_until_reboot"))
                                .font(.caption)
                        case .untilPluggedIn:
                            Text(state.t("alerts.snoozed_until_ac"))
                                .font(.caption)
                        case nil:
                            Text(state.t("alerts.muted_permanently"))
                                .font(.caption)
                        }
                    }
                    .foregroundStyle(secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button(state.t("alerts.restore")) {
                        state.restoreListedAlerts([anomaly.muteKey])
                    }
                    .compactPillButton(.neutral)
                    .fixedSize()
                }
                .padding(.vertical, SaumSpace.xs)
            }
        }
        .padding(.horizontal, SaumSpace.sm)
    }
}

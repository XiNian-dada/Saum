import AppKit
import SwiftUI
import SaumCore

struct ProcessRowFormatParts: Equatable, Sendable {
    let prefix: String
    let suffix: String

    init(template: String) {
        if let range = template.range(of: "%@") {
            prefix = String(template[..<range.lowerBound])
            suffix = String(template[range.upperBound...])
        } else {
            prefix = template
            suffix = ""
        }
    }

    func formatted(_ value: String) -> String {
        prefix + value + suffix
    }
}

struct ProcessRowLabels: Equatable, Sendable {
    let inspectTooltip: String
    let expandedLabel: String
    let collapsedLabel: String
    let expandChildrenFormat: ProcessRowFormatParts
    let inspectDetailFormat: ProcessRowFormatParts
    let quittingLabel: String
    let forceKillShortLabel: String
    let watchingBadgeTooltip: String
    let keepAwakeBadgeTooltip: String
    let copyPIDLabel: String
    let revealFinderLabel: String
    let copyCmdLabel: String
    let watchExitLabel: String
    let unwatchExitLabel: String
    let keepAwakeLabel: String
    let stopKeepAwakeLabel: String
    let forceQuitLabel: String
    let terminateLabel: String

    @MainActor
    init(state: AppState) {
        inspectTooltip = state.t("processes.inspect_tree")
        expandedLabel = state.t("common.expanded")
        collapsedLabel = state.t("common.collapsed")
        expandChildrenFormat = ProcessRowFormatParts(template: state.t("processes.a11y.expand_children_fmt"))
        inspectDetailFormat = ProcessRowFormatParts(template: state.t("processes.a11y.inspect_detail_fmt"))
        quittingLabel = state.t("processes.quitting")
        forceKillShortLabel = state.t("processes.force_quit_short")
        watchingBadgeTooltip = state.t("processes.watching_badge")
        keepAwakeBadgeTooltip = state.t("keep_awake.badge")
        copyPIDLabel = state.t("processes.copy_pid")
        revealFinderLabel = state.t("processes.reveal_finder")
        copyCmdLabel = state.t("processes.copy_cmd")
        watchExitLabel = state.t("processes.watch_exit")
        unwatchExitLabel = state.t("processes.unwatch_exit")
        keepAwakeLabel = state.t("keep_awake.until_process_exits")
        stopKeepAwakeLabel = state.t("keep_awake.stop_for_process")
        forceQuitLabel = state.t("processes.force_quit")
        terminateLabel = state.t("processes.terminate")
    }
}

/// Architecture: Keeps process rows Equatable and groups inspector actions around one selected process identity.
/// Performance: Hover remains layer-only, spotlight modifiers mount only when highlighted, and body never reads `ancestorChainByPID`.
/// Troubleshooting: Verify the equality fields and stable PID before diagnosing stale labels or badges.
struct ProcessRowCell: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let row: DerivedProcessRow
    let isTreeMode: Bool
    let inspectedEntry: ProcessEntry?
    let isSelected: Bool
    let isSpotlighted: Bool
    let isTerminating: Bool
    let canForceKill: Bool
    let isWatchingExit: Bool
    let isKeepingAwake: Bool
    let labels: ProcessRowLabels
    let state: AppState
    @Binding var processPendingTermination: PendingProcessTermination?
    let onToggleExpand: () -> Void
    let onToggleInspect: () -> Void
    let onRequestForceKill: () -> Void

    nonisolated static func == (lhs: ProcessRowCell, rhs: ProcessRowCell) -> Bool {
        lhs.row == rhs.row
            && lhs.isTreeMode == rhs.isTreeMode
            && lhs.inspectedEntry == rhs.inspectedEntry
            && lhs.isSelected == rhs.isSelected
            && lhs.isSpotlighted == rhs.isSpotlighted
            && lhs.isTerminating == rhs.isTerminating
            && lhs.canForceKill == rhs.canForceKill
            && lhs.isWatchingExit == rhs.isWatchingExit
            && lhs.isKeepingAwake == rhs.isKeepingAwake
            && lhs.labels == rhs.labels
    }

    var body: some View {
        let highlightActive = isSpotlighted || isSelected || row.isInspected

        VStack(alignment: .leading, spacing: 2) {
            rowHeader(highlightActive: highlightActive)
                .contextMenu { contextMenuItems }

            if let entry = inspectedEntry {
                ProcessInspectorDrawer(
                    entry: entry,
                    state: state,
                    processPendingTermination: $processPendingTermination
                )
                .padding(.leading, isTreeMode ? CGFloat(min(row.depth, 5) * 14 + 26) : 0)
                .padding(.vertical, 2)
                .transition(reduceMotion ? .opacity : .appleReveal)
            }

            if row.showDividerAfter {
                SaumHairlineDivider(leadingInset: 40)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .clipped()
        .animation(reduceMotion ? nil : SaumMotion.disclosure, value: row.isInspected)
    }

    private func rowHeader(highlightActive: Bool) -> some View {
        HStack(spacing: 6) {
            if row.hasChildren {
                Button(action: onToggleExpand) {
                    Image(systemName: "chevron.right")
                        .readableSecondaryText(font: .caption.weight(.semibold))
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : SaumMotion.panel, value: row.isExpanded)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(labels.expandChildrenFormat.formatted(row.title))
                .accessibilityValue(row.isExpanded ? labels.expandedLabel : labels.collapsedLabel)
            } else {
                Color.clear.frame(width: 24, height: 24)
            }

            Button(action: onToggleInspect) {
                HStack(spacing: 6) {
                    ProcessIconView(executablePath: row.executablePath, size: 18)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(row.title)
                                .font(.callout.weight(row.depth == 0 ? .semibold : .regular))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let childBadge = row.childBadge {
                                Text("· \(childBadge)")
                                    .readableSecondaryNumericText(font: .caption)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            if let hotBadge = row.hotBadge {
                                Text(hotBadge)
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(SaumPalette.warning)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            if isWatchingExit {
                                Image(systemName: "bell.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                                    .help(labels.watchingBadgeTooltip)
                            }
                            if isKeepingAwake {
                                Image(systemName: "cup.and.saucer.fill")
                                    .font(.caption2)
                                    .foregroundStyle(SaumPalette.info)
                                    .help(labels.keepAwakeBadgeTooltip)
                            }
                            if isTerminating {
                                Text(labels.quittingLabel)
                                    .readableSecondaryText(font: .caption.weight(.medium))
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        }
                        Text(row.subtitle)
                            .readableSecondaryNumericText()
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    if !canForceKill {
                        Text(row.cpuText)
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(row.isHighCPU ? SaumPalette.warning : .primary)
                            .frame(width: 54, alignment: .trailing)

                        Text(row.rssText)
                            .readableSecondaryNumericText(font: .callout.weight(.medium))
                            .frame(width: 64, alignment: .trailing)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(labels.inspectDetailFormat.formatted(row.title))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint(labels.inspectTooltip)
            .accessibilityValue("\(row.isInspected ? labels.expandedLabel : labels.collapsedLabel), \(row.cpuText), \(row.rssText)")

            if canForceKill {
                Button(labels.forceKillShortLabel, role: .destructive, action: onRequestForceKill)
                    .compactPillButton(.destructive)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .padding(.leading, CGFloat(min(row.depth, 5) * 14))
        .background {
            if highlightActive {
                RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .fill(Color.accentColor.opacity(isSpotlighted || isSelected ? 0.22 : 0.09))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: isSpotlighted)
            }
        }
        .overlay {
            if highlightActive {
                RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(isSpotlighted || isSelected ? 0.62 : 0.0), lineWidth: 1.2)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: isSpotlighted)
            }
        }
        .interactiveRow(cornerRadius: SaumRadius.row)
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button(labels.copyPIDLabel) {
            let pidText = SaumFormat.pid(row.id)
            SystemActions.copyToClipboard(pidText)
            let pidLabel = state.f("processes.pid_label_fmt", pidText)
            state.setActionFeedback(state.f("ports.copied_fmt", pidLabel), isError: false)
        }
        if !row.executablePath.isEmpty && row.executablePath.hasPrefix("/") {
            Button(labels.revealFinderLabel) {
                SystemActions.revealInFinder(path: row.executablePath)
            }
        }
        Button(labels.copyCmdLabel) {
            let cmd = state.ancestorChainByPID[row.id]?.last?.commandLine ?? row.executablePath
            SystemActions.copyToClipboard(cmd)
            state.setActionFeedback(state.t("feedback.cmd_copied"), isError: false)
        }
        if row.isOwnedByCurrentUser {
            Divider()
            Button {
                let name = state.ancestorChainByPID[row.id]?.last?.name ?? row.title
                state.toggleWatchProcessExit(pid: row.id, name: name)
            } label: {
                Label(
                    isWatchingExit ? labels.unwatchExitLabel : labels.watchExitLabel,
                    systemImage: isWatchingExit ? "bell.slash" : "bell"
                )
            }
            Button {
                if isKeepingAwake {
                    state.stopKeepAwake(reason: .manual)
                } else {
                    let name = state.ancestorChainByPID[row.id]?.last?.name ?? row.title
                    state.startKeepAwakeUntilProcessExits(pid: row.id, name: name)
                }
            } label: {
                Label(
                    isKeepingAwake ? labels.stopKeepAwakeLabel : labels.keepAwakeLabel,
                    systemImage: isKeepingAwake ? "cup.and.saucer" : "cup.and.saucer.fill"
                )
            }
            Divider()
            if canForceKill {
                Button(labels.forceQuitLabel, role: .destructive, action: onRequestForceKill)
            } else {
                Button(labels.terminateLabel, role: .destructive) {
                    let name = state.ancestorChainByPID[row.id]?.last?.name ?? row.title
                    if let target = state.prepareProcessTermination(pid: row.id, name: name) {
                        processPendingTermination = .graceful(target)
                    }
                }
            }
        }
    }
}

struct ProcessInspectorDrawer: View {
    let entry: ProcessEntry
    @Bindable var state: AppState
    @Binding var processPendingTermination: PendingProcessTermination?

    var body: some View {
        let chain = state.ancestorChainByPID[entry.pid] ?? [entry]
        VStack(alignment: .leading, spacing: 10) {
            let lineagePrefix = (chain.first?.ppid == 1) ? "launchd (1) › " : ""
            let lineageText = lineagePrefix + chain.map { "\($0.name) (\($0.pid))" }.joined(separator: " › ")

            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.lineage"))
                    .readableSecondaryText(font: .caption.weight(.semibold))
                Text(lineageText)
                    .font(.subheadline)
                    .monospacedDigit()
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.command"))
                    .readableSecondaryText(font: .caption.weight(.semibold))
                Text(entry.commandLine)
                    .font(.caption.monospaced())
                    .lineLimit(3)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(state.f("processes.inspector.uptime_owner", entry.elapsedText.isEmpty ? "—" : entry.elapsedText, entry.uid))
                    .readableSecondaryNumericText()
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Button(state.t("processes.copy_cmd")) {
                        SystemActions.copyToClipboard(entry.commandLine)
                        state.setActionFeedback(state.t("feedback.cmd_copied"), isError: false)
                    }
                    .compactPillButton(.neutral)

                    if !entry.executablePath.isEmpty && entry.executablePath.hasPrefix("/") {
                        Button(state.t("processes.reveal_finder")) { SystemActions.revealInFinder(path: entry.executablePath) }
                            .compactPillButton(.neutral)
                    }

                    Spacer(minLength: 0)
                }

                if entry.isOwnedByCurrentUser {
                    HStack(spacing: 6) {
                        let isWatching = state.isWatchingProcessExit(pid: entry.pid)
                        Toggle(isOn: Binding(
                            get: { isWatching },
                            set: { enabled in
                                if enabled != isWatching { state.toggleWatchProcessExit(pid: entry.pid, name: entry.name) }
                            }
                        )) {
                            Image(systemName: isWatching ? "bell.fill" : "bell")
                        }
                        .labelsHidden()
                        .toggleStyle(.button)
                        .tint(isWatching ? Color.accentColor : Color.secondary)
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                        .help(state.t(isWatching ? "processes.unwatch_exit" : "processes.watch_exit"))
                        .accessibilityLabel(state.t(isWatching ? "processes.unwatch_exit" : "processes.watch_exit"))

                        let isAwake = state.isKeepingAwakeForProcess(pid: entry.pid)
                        Toggle(isOn: Binding(
                            get: { isAwake },
                            set: { enabled in
                                if enabled && !isAwake { state.startKeepAwakeUntilProcessExits(pid: entry.pid, name: entry.name) }
                                else if !enabled && isAwake { state.stopKeepAwake() }
                            }
                        )) {
                            Image(systemName: isAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                        }
                        .labelsHidden()
                        .toggleStyle(.button)
                        .tint(isAwake ? Color.accentColor : Color.secondary)
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                        .help(state.t(isAwake ? "keep_awake.stop_for_process" : "keep_awake.until_process_exits"))
                        .accessibilityLabel(state.t(isAwake ? "keep_awake.stop_for_process" : "keep_awake.until_process_exits"))

                        Spacer(minLength: 0)

                        if let forceTarget = state.forceKillEligibleTargetsByPID[entry.pid] {
                            Button(state.t("processes.force_quit"), role: .destructive) { processPendingTermination = .forceKill(forceTarget) }
                                .compactPillButton(.destructive)
                        } else {
                            Button(state.t("processes.terminate"), role: .destructive) {
                                if let target = state.prepareProcessTermination(pid: entry.pid, name: entry.name) {
                                    processPendingTermination = .graceful(target)
                                }
                            }
                            .compactPillButton(.destructive)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
        )
    }
}

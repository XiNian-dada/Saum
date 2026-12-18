import AppKit
import SwiftUI
import SaumCore

struct ProcessRowCell: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let row: DerivedProcessRow
    let isSelected: Bool
    let isSpotlighted: Bool
    let isTerminating: Bool
    let canForceKill: Bool
    let isWatchingExit: Bool
    let isKeepingAwake: Bool
    let inspectTooltip: String
    let expandedLabel: String
    let collapsedLabel: String
    let expandChildrenFormat: String
    let inspectDetailFormat: String
    let quittingLabel: String
    let forceKillShortLabel: String
    let watchingBadgeTooltip: String
    let keepAwakeBadgeTooltip: String
    let onToggleExpand: () -> Void
    let onToggleInspect: () -> Void
    let onRequestForceKill: () -> Void

    nonisolated static func == (lhs: ProcessRowCell, rhs: ProcessRowCell) -> Bool {
        lhs.row == rhs.row && lhs.isSelected == rhs.isSelected && lhs.isSpotlighted == rhs.isSpotlighted
            && lhs.isTerminating == rhs.isTerminating && lhs.canForceKill == rhs.canForceKill
            && lhs.isWatchingExit == rhs.isWatchingExit && lhs.isKeepingAwake == rhs.isKeepingAwake
            && lhs.inspectTooltip == rhs.inspectTooltip && lhs.expandedLabel == rhs.expandedLabel
            && lhs.collapsedLabel == rhs.collapsedLabel && lhs.expandChildrenFormat == rhs.expandChildrenFormat
            && lhs.inspectDetailFormat == rhs.inspectDetailFormat && lhs.quittingLabel == rhs.quittingLabel
            && lhs.forceKillShortLabel == rhs.forceKillShortLabel && lhs.watchingBadgeTooltip == rhs.watchingBadgeTooltip
            && lhs.keepAwakeBadgeTooltip == rhs.keepAwakeBadgeTooltip
    }

    var body: some View {
        HStack(spacing: 6) {
            if row.hasChildren {
                Button(action: onToggleExpand) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: row.isExpanded)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(format: expandChildrenFormat, row.title))
                .accessibilityValue(row.isExpanded ? expandedLabel : collapsedLabel)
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
                                    .font(.caption)
                                    .foregroundStyle(Color.readableSecondary)
                                    .monospacedDigit()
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
                                    .help(watchingBadgeTooltip)
                            }
                            if isKeepingAwake {
                                Image(systemName: "cup.and.saucer.fill")
                                    .font(.caption2)
                                    .foregroundStyle(SaumPalette.info)
                                    .help(keepAwakeBadgeTooltip)
                            }
                            if isTerminating {
                                Text(quittingLabel)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.readableSecondary)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        }
                        Text(row.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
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
                            .font(.callout.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.readableSecondary)
                            .frame(width: 64, alignment: .trailing)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(inspectTooltip)
            .accessibilityLabel(String(format: inspectDetailFormat, row.title))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint(inspectTooltip)
            .accessibilityValue("\(row.isInspected ? expandedLabel : collapsedLabel), \(row.cpuText), \(row.rssText)")

            if canForceKill {
                Button(forceKillShortLabel, role: .destructive, action: onRequestForceKill)
                    .compactPillButton(.destructive)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .padding(.leading, CGFloat(min(row.depth, 5) * 14))
        .background(
            RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                .fill(Color.accentColor.opacity(isSpotlighted || isSelected ? 0.22 : (row.isInspected ? 0.09 : 0.0)))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: isSpotlighted)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(isSpotlighted || isSelected ? 0.62 : 0.0), lineWidth: 1.2)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: isSpotlighted)
        )
        .interactiveRow(cornerRadius: SaumRadius.row)
    }
}

struct ProcessInspectorDrawer: View {
    let entry: ProcessEntry
    let chain: [ProcessEntry]
    @Bindable var state: AppState
    @Binding var processPendingTermination: PendingProcessTermination?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let lineagePrefix = (chain.first?.ppid == 1) ? "launchd (1) › " : ""
            let lineageText = lineagePrefix + chain.map { "\($0.name) (\($0.pid))" }.joined(separator: " › ")

            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.lineage"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)
                Text(lineageText)
                    .font(.subheadline)
                    .monospacedDigit()
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.command"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)
                Text(entry.commandLine)
                    .font(.caption.monospaced())
                    .lineLimit(3)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(state.f("processes.inspector.uptime_owner", entry.elapsedText.isEmpty ? "—" : entry.elapsedText, entry.uid))
                    .font(.subheadline)
                    .foregroundStyle(Color.readableSecondary)
                    .monospacedDigit()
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

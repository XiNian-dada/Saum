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
    @Environment(\.colorSchemeContrast) private var contrast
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
                // Keep the inspector readable even for deeply nested processes.
                .padding(.leading, isTreeMode ? 26 : 0)
                .padding(.vertical, 2)
                .transition(reduceMotion ? .opacity : .appleReveal)
            }

            if row.showDividerAfter {
                Divider().padding(.leading, 40)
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
                                    .foregroundStyle(contrast == .increased ? Color.primary : SaumPalette.warning)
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
                            .foregroundStyle(row.isHighCPU && contrast != .increased ? SaumPalette.warning : .primary)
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
                Button(labels.forceKillShortLabel, role: .destructive, action: requestForceKill)
                    .compactPillButton(.destructive)
                    .disabled(isTerminating)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .padding(.leading, CGFloat(min(row.depth, 5) * 14))
        .background {
            if highlightActive {
                RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .fill(Color.accentColor.opacity(isSpotlighted || isSelected ? 0.22 : 0.09))
                    .animation(reduceMotion ? nil : SaumMotion.swiftEase, value: isSpotlighted)
            }
        }
        .overlay {
            if highlightActive {
                let focusStroke = isSelected && contrast == .increased ? Color.primary : Color.accentColor.opacity(isSpotlighted || isSelected ? 0.62 : 0)
                RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .strokeBorder(focusStroke, lineWidth: isSelected && contrast == .increased ? 2 : 1.2)
                    .animation(reduceMotion ? nil : SaumMotion.swiftEase, value: isSpotlighted)
            }
        }
        .interactiveRow(cornerRadius: SaumRadius.row)
    }

    private func requestForceKill() {
        guard processPendingTermination == nil, !state.terminatingPIDs.contains(row.id) else { return }
        onRequestForceKill()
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
                Button(labels.forceQuitLabel, role: .destructive, action: requestForceKill)
                    .disabled(isTerminating)
            } else {
                Button(labels.terminateLabel, role: .destructive) {
                    guard processPendingTermination == nil, !state.terminatingPIDs.contains(row.id) else { return }
                    let name = state.ancestorChainByPID[row.id]?.last?.name ?? row.title
                    if let target = state.prepareProcessTermination(pid: row.id, name: name) {
                        processPendingTermination = .graceful(target)
                    }
                }
                .disabled(isTerminating)
            }
        }
    }
}

struct ProcessInspectorDrawer: View {
    let entry: ProcessEntry
    @Bindable var state: AppState
    @Binding var processPendingTermination: PendingProcessTermination?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let chain = state.ancestorChainByPID[entry.pid] ?? [entry]
        let lineagePrefix = (chain.first?.ppid == 1) ? "launchd (1) › " : ""
        let lineageText = lineagePrefix + chain.map { "\($0.name) (\($0.pid))" }.joined(separator: " › ")
        let shape = RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
        let increased = contrast == .increased
        let captionColor: Color = increased ? .primary : .readableSecondary
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.lineage"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(captionColor)
                    .accessibilityAddTraits(.isHeader)
                Text(lineageText)
                    .font(.subheadline)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.command"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(captionColor)
                    .accessibilityAddTraits(.isHeader)
                // Keep unusually long argument lists selectable without pushing actions off the screen.
                ViewThatFits(in: .vertical) {
                    commandText
                    ScrollView(.vertical) { commandText }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: 112)
                }
                .frame(maxHeight: 112, alignment: .topLeading)
            }

            Text(state.f("processes.inspector.uptime_owner", entry.elapsedText.isEmpty ? "—" : entry.elapsedText, entry.uid))
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(captionColor)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            VStack(alignment: .leading, spacing: SaumSpace.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: SaumSpace.sm) { fileActions }
                        .fixedSize()
                    VStack(alignment: .leading, spacing: SaumSpace.sm) { fileActions }
                }
                if entry.isOwnedByCurrentUser {
                    HStack(spacing: SaumSpace.sm) {
                        processToggles
                        Spacer(minLength: 0)
                        terminationButton
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SaumSpace.section)
        .background(shape.fill(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : Color.primary.opacity(0.05)))
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: increased ? SaumStroke.increased : SaumStroke.hairline))
    }

    private var commandText: some View {
        Text(verbatim: entry.commandLine.isEmpty ? "—" : entry.commandLine)
            .font(.subheadline.monospaced())
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    @ViewBuilder
    private var fileActions: some View {
        Button(state.t("processes.copy_cmd")) {
            SystemActions.copyToClipboard(entry.commandLine)
            state.setActionFeedback(state.t("feedback.cmd_copied"), isError: false)
        }
        .compactPillButton(.neutral)
        .disabled(entry.commandLine.isEmpty)

        if entry.executablePath.hasPrefix("/") {
            Button(state.t("processes.reveal_finder")) { SystemActions.revealInFinder(path: entry.executablePath) }
                .compactPillButton(.neutral)
        }
    }

    @ViewBuilder
    private var processToggles: some View {
        let isWatching = state.isWatchingProcessExit(pid: entry.pid)
        let watchLabel = state.t(isWatching ? "processes.unwatch_exit" : "processes.watch_exit")
        Toggle(isOn: Binding(
            get: { isWatching },
            set: { enabled in
                if enabled != isWatching { state.toggleWatchProcessExit(pid: entry.pid, name: entry.name) }
            }
        )) {
            Image(systemName: isWatching ? "bell.fill" : "bell")
        }
        .toggleStyle(.button)
        .tint(isWatching ? Color.accentColor : nil)
        .frame(minWidth: 28, minHeight: 28)
        .contentShape(Rectangle())
        .help(watchLabel)
        .accessibilityLabel(watchLabel)

        let isAwake = state.isKeepingAwakeForProcess(pid: entry.pid)
        let awakeLabel = state.t(isAwake ? "keep_awake.stop_for_process" : "keep_awake.until_process_exits")
        Toggle(isOn: Binding(
            get: { isAwake },
            set: { enabled in
                if enabled && !isAwake { state.startKeepAwakeUntilProcessExits(pid: entry.pid, name: entry.name) }
                else if !enabled && isAwake { state.stopKeepAwake() }
            }
        )) {
            Image(systemName: isAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
        }
        .toggleStyle(.button)
        .tint(isAwake ? Color.accentColor : nil)
        .frame(minWidth: 28, minHeight: 28)
        .contentShape(Rectangle())
        .help(awakeLabel)
        .accessibilityLabel(awakeLabel)
    }

    private var terminationButton: some View {
        let isTerminating = state.terminatingPIDs.contains(entry.pid)
        let forceTarget = state.forceKillEligibleTargetsByPID[entry.pid]
        let actionKey = forceTarget == nil ? "processes.terminate" : "processes.force_quit"
        return Button(state.t(isTerminating ? "processes.quitting" : actionKey), role: .destructive) {
            guard processPendingTermination == nil, !state.terminatingPIDs.contains(entry.pid),
                  forceTarget == state.forceKillEligibleTargetsByPID[entry.pid] else { return }
            if let forceTarget {
                processPendingTermination = .forceKill(forceTarget)
            } else if let target = state.prepareProcessTermination(pid: entry.pid, name: entry.name) {
                processPendingTermination = .graceful(target)
            }
        }
        .compactPillButton(.destructive)
        .disabled(isTerminating)
    }
}

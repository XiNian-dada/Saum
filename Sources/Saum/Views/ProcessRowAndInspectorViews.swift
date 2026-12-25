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
                Divider().padding(.leading, isTreeMode ? 40 : SaumSpace.sm)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .clipped()
        .animation(reduceMotion ? nil : SaumMotion.disclosure, value: row.isInspected)
    }

    private func rowHeader(highlightActive: Bool) -> some View {
        // SaumFormat.bytes switches to GB at 1 GiB. Use the displayed tier, including collapsed subtree totals.
        let largeFootprint = row.rssText.hasSuffix(" GB")
        let hot = row.isHighCPU || row.hotBadge != nil
        return HStack(spacing: 6) {
            if isTreeMode && row.hasChildren {
                Button(action: onToggleExpand) {
                    Image(systemName: "chevron.right")
                        .readableSecondaryText(font: .caption.weight(.semibold))
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : SaumMotion.panel, value: row.isExpanded)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .focusEffectDisabled()
                .accessibilityLabel(labels.expandChildrenFormat.formatted(row.title))
                .accessibilityValue(row.isExpanded ? labels.expandedLabel : labels.collapsedLabel)
            } else if isTreeMode {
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
                                .truncationMode(.middle)
                            if let childBadge = row.childBadge, !isTerminating {
                                Text("· \(childBadge)")
                                    .readableSecondaryNumericText(font: .caption)
                                    .lineLimit(1)
                            }
                            if let hotBadge = row.hotBadge, !isTerminating {
                                Text(hotBadge)
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.primary)
                                    .lineLimit(1)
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
                            .font(.callout.weight(hot ? .bold : .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                            .frame(width: 54, alignment: .trailing)

                        Text(row.rssText)
                            .font(.callout.weight(largeFootprint ? .semibold : .medium))
                            .monospacedDigit()
                            .foregroundStyle(largeFootprint || contrast == .increased ? Color.primary : Color.readableSecondary)
                            .lineLimit(1)
                            .frame(width: 64, alignment: .trailing)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .focusEffectDisabled()
            .accessibilityLabel(labels.inspectDetailFormat.formatted(row.title))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint(labels.inspectTooltip)
            .accessibilityValue("\(row.isInspected ? labels.expandedLabel : labels.collapsedLabel), \(row.cpuText), \(row.rssText)")

            if canForceKill {
                Button(labels.forceKillShortLabel, role: .destructive, action: requestForceKill)
                    .compactPillButton(.destructive)
                    .insetCapsuleFocus()
                    .disabled(isTerminating)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .padding(.leading, isTreeMode ? CGFloat(min(row.depth, 5) * 10) : 0)
        .background {
            if highlightActive {
                RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .fill(Color.accentColor.opacity(isSpotlighted || isSelected ? 0.15 : 0.08))
                    .animation(reduceMotion ? nil : SaumMotion.swiftEase, value: isSpotlighted)
            } else if hot {
                RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .fill(SaumPalette.warning.opacity(0.07))
            }
        }
        .overlay {
            if isSelected || isSpotlighted {
                let focusStroke = isSelected ? SaumPalette.keyboardFocus : Color.accentColor.opacity(contrast == .increased ? 1 : 0.62)
                let width = contrast == .increased ? SaumStroke.ring : SaumStroke.focus
                RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .strokeBorder(focusStroke, lineWidth: isSelected ? width : SaumStroke.regular)
                    .animation(reduceMotion ? nil : SaumMotion.swiftEase, value: isSpotlighted)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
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
            let pidLabel = state.f("processes.pid_label_fmt", pidText)
            InstrumentClipboard.copy(pidText, success: state.f("ports.copied_fmt", pidLabel), state: state)
        }
        if !row.executablePath.isEmpty && row.executablePath.hasPrefix("/") {
            Button(labels.revealFinderLabel) {
                SystemActions.revealInFinder(path: row.executablePath)
            }
        }
        Button(labels.copyCmdLabel) {
            let cmd = state.ancestorChainByPID[row.id]?.last?.commandLine ?? row.executablePath
            InstrumentClipboard.copy(cmd, success: state.t("feedback.cmd_copied"), state: state)
        }
        if row.isOwnedByCurrentUser {
            Divider()
            Button {
                guard state.isWatchingProcessExit(pid: row.id) == isWatchingExit,
                      isWatchingExit || !state.terminatingPIDs.contains(row.id) else { return }
                let name = state.ancestorChainByPID[row.id]?.last?.name ?? row.title
                state.toggleWatchProcessExit(pid: row.id, name: name)
            } label: {
                Label(
                    isWatchingExit ? labels.unwatchExitLabel : labels.watchExitLabel,
                    systemImage: isWatchingExit ? "bell.slash" : "bell"
                )
            }
            .disabled(isTerminating && !isWatchingExit)
            Button {
                guard state.isKeepingAwakeForProcess(pid: row.id) == isKeepingAwake,
                      isKeepingAwake || !state.terminatingPIDs.contains(row.id) else { return }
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
            .disabled(isTerminating && !isKeepingAwake)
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

/// Recessed surface for selectable output and inset details on a SurfaceCard.
struct InstrumentWell: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var radius: CGFloat = SaumRadius.row

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let opaque = reduceTransparency || contrast == .increased
        let fill = scheme == .dark ? Color.black.opacity(0.18) : Color.primary.opacity(0.035)
        shape.fill(opaque ? Color(nsColor: .textBackgroundColor) : fill)
            .overlay {
                shape.strokeBorder(
                    contrast == .increased ? Color.readableSecondary : Color.primary.opacity(0.13),
                    lineWidth: contrast == .increased ? SaumStroke.increased : SaumStroke.hairline
                )
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct ProcessInspectorDrawer: View {
    let entry: ProcessEntry
    @Bindable var state: AppState
    @Binding var processPendingTermination: PendingProcessTermination?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let chain = state.ancestorChainByPID[entry.pid] ?? [entry]
        let lineagePrefix = (chain.first?.ppid == 1) ? "launchd (1) › " : ""
        let lineageText = lineagePrefix + chain.map { "\($0.name) (\($0.pid))" }.joined(separator: " › ")
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: SaumSpace.xs) {
                sectionLabel("processes.inspector.lineage", symbol: "list.bullet.indent")
                Text(lineageText)
                    .font(.callout)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Label(state.f("processes.inspector.uptime_owner", entry.elapsedText.isEmpty ? "—" : entry.elapsedText, entry.uid), systemImage: "clock")
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(contrast == .increased ? Color.primary : Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: SaumSpace.sm) {
                sectionLabel("processes.inspector.command", symbol: "terminal")
                // Keep unusually long argument lists selectable without pushing actions off the screen.
                ViewThatFits(in: .vertical) {
                    commandText
                    ScrollView(.vertical) { commandText.padding(SaumSpace.xs) }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: 112)
                        .modifier(InstrumentControlFocus())
                }
                .frame(maxHeight: 112, alignment: .topLeading)
                .padding(SaumSpace.md)
                .background(InstrumentWell())
            }

            VStack(alignment: .leading, spacing: SaumSpace.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: SaumSpace.sm) { fileActions }
                        .fixedSize()
                    VStack(alignment: .leading, spacing: SaumSpace.sm) { fileActions }
                }
                if entry.isOwnedByCurrentUser {
                    Divider()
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
        .background { drawerSurface }
    }

    private var drawerSurface: some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
        return Group {
            if reduceTransparency || contrast == .increased {
                shape.fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(shape.strokeBorder(Color.readableSecondary, lineWidth: SaumStroke.increased))
            } else {
                let rim = LinearGradient(
                    colors: [.white.opacity(scheme == .dark ? 0.32 : 0.86), Color.primary.opacity(0.09), Color.primary.opacity(0.15)],
                    startPoint: .top, endPoint: .bottom
                )
                shape.fill(.clear)
                    .liquidGlassSurface(in: shape)
                    .overlay(shape.strokeBorder(rim, lineWidth: SaumStroke.regular))
            }
        }
        .allowsHitTesting(false)
    }

    private func sectionLabel(_ key: String, symbol: String) -> some View {
        Label(state.t(key), systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.primary)
            .accessibilityAddTraits(.isHeader)
    }

    private var commandText: some View {
        Text(verbatim: entry.commandLine.isEmpty ? "—" : entry.commandLine)
            .font(.subheadline.monospaced())
            .lineSpacing(2)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    @ViewBuilder
    private var fileActions: some View {
        Button {
            InstrumentClipboard.copy(entry.commandLine, success: state.t("feedback.cmd_copied"), state: state)
        } label: {
            Label(state.t("processes.copy_cmd"), systemImage: "doc.on.doc")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .modifier(InstrumentControlFocus())
        .disabled(entry.commandLine.isEmpty)

        if entry.executablePath.hasPrefix("/") {
            Button { SystemActions.revealInFinder(path: entry.executablePath) } label: {
                Label(state.t("processes.reveal_finder"), systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .modifier(InstrumentControlFocus())
        }
    }

    @ViewBuilder
    private var processToggles: some View {
        let isTerminating = state.terminatingPIDs.contains(entry.pid)
        let isWatching = state.isWatchingProcessExit(pid: entry.pid)
        let watchLabel = state.t(isWatching ? "processes.unwatch_exit" : "processes.watch_exit")
        Toggle(isOn: Binding(
            get: { isWatching },
            set: { enabled in
                guard enabled != state.isWatchingProcessExit(pid: entry.pid),
                      !enabled || !state.terminatingPIDs.contains(entry.pid) else { return }
                state.toggleWatchProcessExit(pid: entry.pid, name: entry.name)
            }
        )) {
            Image(systemName: isWatching ? "bell.fill" : "bell")
        }
        .toggleStyle(.button)
        .tint(isWatching ? Color.accentColor : nil)
        .disabled(isTerminating && !isWatching)
        .modifier(InstrumentControlFocus())
        .frame(minWidth: 28, minHeight: 28)
        .contentShape(Rectangle())
        .help(watchLabel)
        .accessibilityLabel(watchLabel)

        let isAwake = state.isKeepingAwakeForProcess(pid: entry.pid)
        let awakeLabel = state.t(isAwake ? "keep_awake.stop_for_process" : "keep_awake.until_process_exits")
        Toggle(isOn: Binding(
            get: { isAwake },
            set: { enabled in
                guard enabled != state.isKeepingAwakeForProcess(pid: entry.pid),
                      !enabled || !state.terminatingPIDs.contains(entry.pid) else { return }
                if enabled { state.startKeepAwakeUntilProcessExits(pid: entry.pid, name: entry.name) }
                else { state.stopKeepAwake() }
            }
        )) {
            Image(systemName: isAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
        }
        .toggleStyle(.button)
        .tint(isAwake ? Color.accentColor : nil)
        .disabled(isTerminating && !isAwake)
        .modifier(InstrumentControlFocus())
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
        .insetCapsuleFocus()
        .disabled(isTerminating)
    }
}

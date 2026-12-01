import Darwin
import SwiftUI
import SaumCore

struct PortsLogsTabView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var portPendingTermination: SystemActions.ProcessTerminationTarget?

    var body: some View {
        let activeSection: AppState.PortsSubSection = (!state.prefs.showCacheScannerInPorts && state.selectedPortsSection == .caches)
            ? .ports
            : state.selectedPortsSection

        VStack(spacing: 12) {
            Picker("", selection: Binding(
                get: { activeSection },
                set: { next in
                    if reduceMotion {
                        state.selectedPortsSection = next
                    } else {
                        withAnimation(SaumMotion.panel) {
                            state.selectedPortsSection = next
                        }
                    }
                }
            )) {
                Text(verbatim: "\(state.t("ports.segment.ports")) (\(state.filteredListeningPorts.count))")
                    .tag(AppState.PortsSubSection.ports)
                Text(verbatim: "\(state.t("ports.segment.logs")) (\(state.largeLogs.count))")
                    .tag(AppState.PortsSubSection.logs)
                if state.prefs.showCacheScannerInPorts {
                    Text(state.t("ports.segment.caches"))
                        .tag(AppState.PortsSubSection.caches)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch activeSection {
                case .ports:
                    portsSection
                case .logs:
                    logsSection
                case .caches:
                    if state.prefs.showCacheScannerInPorts {
                        cachesSection
                    } else {
                        portsSection
                    }
                }
            }
            .id(activeSection)
            .transition(reduceMotion ? .opacity : .appleCardSwap)
        }
        .animation(reduceMotion ? nil : SaumMotion.panel, value: activeSection)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.hideExpectedSystemPorts)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.devCaches.count)
        .confirmationDialog(
            state.t("processes.confirm_term.title"),
            isPresented: Binding(
                get: { portPendingTermination != nil },
                set: { if !$0 { portPendingTermination = nil } }
            ),
            presenting: portPendingTermination
        ) { target in
            Button(state.f("processes.confirm_term.action", target.name, target.pid), role: .destructive) {
                state.terminateProcess(target)
                portPendingTermination = nil
            }
            Button(state.t("common.cancel"), role: .cancel) {
                portPendingTermination = nil
            }
        } message: { target in
            Text(state.f("processes.confirm_term.message", target.name, target.pid))
        }
    }

    private func auditBanner(incomplete: Bool) -> some View {
        Text(state.t(incomplete ? "audit.incomplete" : "audit.pending"))
            .font(.system(size: 12))
            .foregroundStyle(incomplete ? Color.orange : Color.readableSecondary)
    }

    private var portsSection: some View {
        let ports = state.filteredListeningPorts
        let currentUser = NSUserName()

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.t("ports.title"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Toggle(
                        state.t("ports.hide_system"),
                        isOn: reduceMotion
                            ? $state.hideExpectedSystemPorts
                            : $state.hideExpectedSystemPorts.animation(SaumMotion.smooth)
                    )
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12))
                }

                if state.lastPortsAuditAt == nil || state.portsAuditIncomplete {
                    auditBanner(incomplete: state.portsAuditIncomplete)
                }
                if ports.isEmpty, state.lastPortsAuditAt != nil, !state.portsAuditIncomplete {
                    Text(state.t("ports.empty"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.readableSecondary)
                        .padding(.vertical, 6)
                } else if !ports.isEmpty {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(ports.enumerated()), id: \.element.id) { index, port in
                            let displayName = port.displayName(language: state.language)
                            let portMuteKey = AnomalyEngine.portMuteKey(command: port.muteIdentifier, port: port.port)
                            let appMuteKey = AnomalyEngine.portAppMuteKey(command: port.muteIdentifier)
                            let isTrustedPort = port.needsNetworkWarning && state.isMuteKeySuppressed(portMuteKey)
                            let isTrustedApp = port.needsNetworkWarning && state.isMuteKeySuppressed(appMuteKey)
                            let isTrustedExposed = isTrustedPort || isTrustedApp
                            let binding = port.bindingScope.localizedLabel(language: state.language)
                            let isFocused = state.focusedPortID == port.id

                            HStack(spacing: 8) {
                                let endpoint = SaumFormat.endpoint(address: port.address, port: port.port)
                                Button {
                                    if isFocused {
                                        state.focusedPortID = nil
                                    } else {
                                        state.inspectProcessTree(pid: port.pid)
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 4) {
                                                Text(displayName)
                                                    .font(.system(size: 12.5, weight: .medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Text(verbatim: "(\(SaumFormat.pid(port.pid)))")
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(Color.readableSecondary)
                                                    .monospacedDigit()
                                                    .fixedSize()
                                            }
                                            Text(verbatim: "\(endpoint) · \(port.protocolVersion)")
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(Color.readableSecondary)
                                                .monospacedDigit()
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 4)

                                        if port.needsNetworkWarning && !isTrustedExposed {
                                            StatusBadge(text: binding, color: .orange)
                                                .fixedSize()
                                        } else {
                                            let status = isTrustedExposed ? state.t("ports.badge.trusted")
                                                : (port.isExpectedSystemService ? state.t("ports.badge.system") : nil)
                                            Text([binding, status].compactMap { $0 }.joined(separator: " · "))
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundStyle(Color.readableSecondary)
                                                .fixedSize()
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(state.t("ports.inspect_process"))

                                Menu {
                                    Button(state.t("ports.copy_tooltip")) {
                                        SystemActions.copyToClipboard(endpoint)
                                        state.actionFeedback = state.f("ports.copied_fmt", endpoint)
                                        state.actionFeedbackIsError = false
                                    }
                                    Button(state.t("ports.inspect_process")) {
                                        state.inspectProcessTree(pid: port.pid)
                                    }
                                    if port.needsNetworkWarning {
                                        Divider()
                                        Button(state.t(isTrustedPort ? "ports.untrust_tooltip" : "ports.trust_tooltip")) {
                                            if isTrustedPort {
                                                state.unmuteAnomalyKey(portMuteKey)
                                            } else {
                                                state.muteAnomalyKey(portMuteKey, displayName: "\(displayName) (:\(port.port))")
                                            }
                                        }
                                        Button(state.t(isTrustedApp ? "ports.untrust_app_tooltip" : "ports.trust_app_tooltip")) {
                                            if isTrustedApp {
                                                state.unmuteAnomalyKey(appMuteKey)
                                            } else {
                                                state.muteAnomalyKey(appMuteKey, displayName: displayName)
                                            }
                                        }
                                    }
                                    if !port.isExpectedSystemService && port.user == currentUser {
                                        Divider()
                                        Button("\(state.t("ports.terminate_process"))…", role: .destructive) {
                                            portPendingTermination = state.prepareProcessTermination(pid: port.pid, name: displayName)
                                        }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Color.readableSecondary)
                                        .frame(width: 24, height: 24)
                                        .contentShape(Rectangle())
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .accessibilityLabel(state.t("footer.more"))
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 6)
                            .background(
                                isFocused
                                    ? RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.accentColor.opacity(0.10))
                                    : nil
                            )
                            .interactiveRow(cornerRadius: 10)

                            if index < ports.count - 1 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.06))
                                    .frame(height: 0.7)
                                    .padding(.horizontal, 6)
                            }
                        }
                    }
                }
            }
        }
    }

    private var logsSection: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.t("logs.title"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Text(verbatim: "\(state.largeLogs.count)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                }

                if state.lastLogsAuditAt == nil || state.logsAuditIncomplete {
                    auditBanner(incomplete: state.logsAuditIncomplete)
                }
                if state.largeLogs.isEmpty, state.lastLogsAuditAt != nil, !state.logsAuditIncomplete {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                        Text(state.t("logs.empty"))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .padding(.vertical, 4)
                } else if !state.largeLogs.isEmpty {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(state.largeLogs.enumerated()), id: \.element.id) { index, log in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(log.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                    Text(log.path)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Color.readableSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer()

                                StatusBadge(
                                    text: SaumFormat.bytes(log.sizeBytes),
                                    color: log.sizeBytes >= 500 * 1024 * 1024 ? .red : .orange
                                )

                                Button(state.t("logs.reveal")) {
                                    SystemActions.revealInFinder(path: log.path)
                                }
                                .compactPillButton(.neutral)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 6)
                            .interactiveRow(cornerRadius: 10)

                            if index < state.largeLogs.count - 1 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.06))
                                    .frame(height: 0.7)
                                    .padding(.horizontal, 6)
                            }
                        }
                    }
                }
            }
        }
    }

    private var cachesSection: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.t("caches.title"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    HStack(spacing: 6) {
                        if state.isScanningCaches {
                            if let progress = state.cacheScanProgress {
                                Text(progress)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.readableSecondary)
                                    .monospacedDigit()
                            }
                            Button(state.t("common.cancel")) {
                                state.cancelDevCacheScan()
                            }
                            .compactPillButton(.neutral)
                        } else {
                            Button(state.t("caches.scan")) {
                                state.scanDevCachesNow()
                            }
                            .compactPillButton(.neutral)
                        }
                    }
                }

                if !state.hasScannedCaches {
                    Text(state.t("caches.hint"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                } else if state.devCaches.isEmpty {
                    Text(state.t("caches.empty"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.readableSecondary)
                        .transition(reduceMotion ? .opacity : .appleReveal)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(state.devCaches.enumerated()), id: \.element.id) { index, item in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                    Text(item.path)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Color.readableSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                StatusBadge(
                                    text: SaumFormat.bytes(item.sizeBytes),
                                    color: item.sizeBytes >= 1024 * 1024 * 1024 ? .orange : .secondary
                                )
                                Button(state.t("caches.reveal")) {
                                    SystemActions.revealInFinder(path: item.path)
                                }
                                .compactPillButton(.neutral)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 6)
                            .interactiveRow(cornerRadius: 10)

                            if index < state.devCaches.count - 1 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.06))
                                    .frame(height: 0.7)
                                    .padding(.horizontal, 6)
                            }
                        }
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
    }
}

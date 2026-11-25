import Darwin
import SwiftUI
import SysPulseCore

struct PortsLogsTabView: View {
    @Bindable var state: AppState
    @State private var portPendingTermination: ListeningPort?

    var body: some View {
        VStack(spacing: 14) {
            portsSection
            logsSection
            if state.prefs.showCacheScannerInPorts {
                cachesSection
            }
        }
        .animation(SysPulseMotion.smooth, value: state.hideExpectedSystemPorts)
        .animation(SysPulseMotion.smooth, value: state.devCaches.count)
        .confirmationDialog(
            state.t("processes.confirm_term.title"),
            isPresented: Binding(
                get: { portPendingTermination != nil },
                set: { if !$0 { portPendingTermination = nil } }
            ),
            presenting: portPendingTermination
        ) { port in
            Button(state.f("processes.confirm_term.action", port.command, port.pid), role: .destructive) {
                if let proc = state.topProcesses.first(where: { $0.pid == port.pid }) {
                    state.terminateProcess(proc)
                } else {
                    let res = SystemActions.terminateUserProcess(pid: port.pid, uid: getuid(), language: state.language)
                    if case .failure(let err) = res {
                        state.actionFeedback = err.localizedDescription
                        state.actionFeedbackIsError = true
                    } else {
                        state.actionFeedback = state.f("feedback.sigterm_fmt", port.command, port.pid)
                        state.actionFeedbackIsError = false
                        state.refreshAllNow()
                    }
                }
                portPendingTermination = nil
            }
            Button(state.t("common.cancel"), role: .cancel) {
                portPendingTermination = nil
            }
        } message: { port in
            Text(state.f("processes.confirm_term.message", port.command, port.pid))
        }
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
                    Toggle(state.t("ports.hide_system"), isOn: $state.hideExpectedSystemPorts.animation(SysPulseMotion.smooth))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12))
                }

                if ports.isEmpty {
                    Text(state.t("ports.empty"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.readableSecondary)
                        .padding(.vertical, 6)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(ports.enumerated()), id: \.element.id) { index, port in
                            let portMuteKey = AnomalyEngine.portMuteKey(command: port.command, port: port.port)
                            let isTrustedExposed = port.isExposedToNetwork
                                && !port.isExpectedSystemService
                                && state.isMuteKeySuppressed(portMuteKey)
                            let isFocused = state.focusedPortID == port.id

                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    let endpoint = SysPulseFormat.endpoint(address: port.address, port: port.port)
                                    HStack(spacing: 4) {
                                        Text(port.command)
                                            .font(.system(size: 12.5, weight: .medium))
                                        Text(verbatim: "(\(SysPulseFormat.pid(port.pid)))")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(Color.readableSecondary)
                                            .monospacedDigit()
                                    }
                                    Text(verbatim: "\(endpoint) · \(port.protocolVersion)")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Color.readableSecondary)
                                        .monospacedDigit()
                                }

                                Spacer()

                                if isTrustedExposed {
                                    StatusBadge(text: state.t("ports.badge.trusted"), color: .secondary)
                                } else if port.isExposedToNetwork && !port.isExpectedSystemService {
                                    StatusBadge(text: state.t("ports.badge.exposed"), color: .orange)
                                } else if port.isExposedToNetwork {
                                    StatusBadge(text: state.t("ports.badge.system"), color: .secondary)
                                } else {
                                    StatusBadge(text: state.t("ports.badge.local"), color: .green)
                                }

                                if port.isExposedToNetwork && !port.isExpectedSystemService {
                                    Button {
                                        if isTrustedExposed {
                                            state.unmuteAnomalyKey(portMuteKey)
                                        } else {
                                            state.muteAnomalyKey(portMuteKey, displayName: "\(port.command) (:\(port.port))")
                                        }
                                    } label: {
                                        Image(systemName: isTrustedExposed ? "bell" : "checkmark.shield")
                                            .font(.system(size: 13))
                                            .foregroundStyle(isTrustedExposed ? Color.readableSecondary : Color.accentColor)
                                            .frame(width: 26, height: 26)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(state.t(isTrustedExposed ? "ports.untrust_tooltip" : "ports.trust_tooltip"))
                                }

                                Button {
                                    state.inspectProcessTree(pid: port.pid)
                                } label: {
                                    Image(systemName: "point.3.connected.trianglepath.dotted")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.readableSecondary)
                                        .frame(width: 26, height: 26)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(state.t("ports.inspect_process"))

                                Button {
                                    let addr = SysPulseFormat.endpoint(address: port.address, port: port.port)
                                    SystemActions.copyToClipboard(addr)
                                    state.actionFeedback = state.f("ports.copied_fmt", addr)
                                    state.actionFeedbackIsError = false
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.readableSecondary)
                                        .frame(width: 26, height: 26)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(state.t("ports.copy_tooltip"))

                                if !port.isExpectedSystemService && port.user == currentUser {
                                    Button {
                                        portPendingTermination = port
                                    } label: {
                                        Image(systemName: "xmark.circle")
                                            .font(.system(size: 13))
                                            .foregroundStyle(.red)
                                            .frame(width: 26, height: 26)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(state.t("ports.terminate_process"))
                                }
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
                            .onTapGesture {
                                if isFocused {
                                    state.focusedPortID = nil
                                }
                            }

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
                    Text("\(state.largeLogs.count)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                }

                if state.largeLogs.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                        Text(state.t("logs.empty"))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .padding(.vertical, 4)
                } else {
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
                                    text: SysPulseFormat.bytes(log.sizeBytes),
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
                        .transition(.opacity)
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
                                    text: SysPulseFormat.bytes(item.sizeBytes),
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
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }
}

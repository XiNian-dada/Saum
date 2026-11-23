import Darwin
import SwiftUI
import SysPulseCore

struct PortsLogsTabView: View {
    @Bindable var state: AppState
    @State private var portPendingTermination: ListeningPort?

    var body: some View {
        VStack(spacing: 10) {
            portsSection
            logsSection
            if state.prefs.showCacheScannerInPorts {
                cachesSection
            }
        }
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
        SurfaceCard {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(state.t("ports.title"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle(state.t("ports.hide_system"), isOn: $state.hideExpectedSystemPorts)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption2)
                }

                if state.filteredListeningPorts.isEmpty {
                    Text(state.t("ports.empty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(state.filteredListeningPorts) { port in
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(port.command)
                                        .font(.caption.weight(.medium))
                                    Text("(\(port.pid))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                Text("\(port.address):\(port.port) · \(port.protocolVersion)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }

                            Spacer()

                            if port.isExposedToNetwork && !port.isExpectedSystemService {
                                StatusBadge(text: state.t("ports.badge.exposed"), color: .orange)
                            } else if port.isExposedToNetwork {
                                StatusBadge(text: state.t("ports.badge.system"), color: .secondary)
                            } else {
                                StatusBadge(text: state.t("ports.badge.local"), color: .green)
                            }

                            Button {
                                state.inspectProcessTree(pid: port.pid)
                            } label: {
                                Image(systemName: "point.3.connected.trianglepath.dotted")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(state.t("ports.inspect_process"))

                            Button {
                                let addr = "\(port.address):\(port.port)"
                                SystemActions.copyToClipboard(addr)
                                state.actionFeedback = state.f("ports.copied_fmt", addr)
                                state.actionFeedbackIsError = false
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(state.t("ports.copy_tooltip"))

                            if !port.isExpectedSystemService && port.user == NSUserName() {
                                Button {
                                    portPendingTermination = port
                                } label: {
                                    Image(systemName: "xmark.circle")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help(state.t("ports.terminate_process"))
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private var logsSection: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(state.t("logs.title"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(state.largeLogs.count)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if state.largeLogs.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                        Text(state.t("logs.empty"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(state.largeLogs) { log in
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(log.name)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Text(log.path)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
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
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private var cachesSection: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(state.t("caches.title"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(state.isScanningCaches ? state.t("caches.scanning") : state.t("caches.scan")) {
                        state.scanDevCachesNow()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(state.isScanningCaches)
                }

                if !state.hasScannedCaches {
                    Text(state.t("caches.hint"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if state.devCaches.isEmpty {
                    Text(state.t("caches.empty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.devCaches) { item in
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Text(item.path)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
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
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }
}

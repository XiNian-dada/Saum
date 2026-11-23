import SwiftUI
import SysPulseCore

struct PortsLogsTabView: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(spacing: 10) {
            portsSection
            logsSection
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
}

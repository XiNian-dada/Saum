import AppKit
import SwiftUI
import SaumCore

struct DiagnosticReportView: View {
    let state: AppState
    let close: () -> Void
    @State private var summary = ""
    @State private var full: String?
    @State private var copied = false

    private var redacted: Binding<Bool> {
        Binding(
            get: { full == nil },
            set: { hide in
                copied = false
                full = hide || !state.isPopoverOpen ? nil : state.diagnosticReport(redacted: false)
            }
        )
    }

    private func resetPreview() {
        full = nil
        copied = false
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(state.t("report.preview"))
                    .font(.title3.weight(.semibold))
                Spacer()
                Button(state.t("settings.done"), action: close)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                SurfaceCard(padding: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(state.t("report.hide_identifiers"), isOn: redacted)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.callout)

                        Divider()

                        ScrollView {
                            Text(full ?? summary)
                                .font(.callout.monospaced())
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .background(
                            RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
                                .fill(Color.primary.opacity(0.045))
                                .overlay(
                                    RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
                                )
                        )
                    }
                }

                HStack {
                    Spacer()
                    Button(state.t(copied ? "footer.copied" : "footer.copy_report")) {
                        SystemActions.copyToClipboard(full ?? summary)
                        copied = true
                    }
                    .compactPillButton(copied ? .positive : .prominent)
                    .disabled(!state.isPopoverOpen || summary.isEmpty)
                }
            }
            .padding(16)
        }
        .onChange(of: state.isPopoverOpen, initial: true) { _, open in
            resetPreview()
            if open { summary = state.diagnosticReport(redacted: true) }
        }
        // A retained, hidden host can miss the closed frame on a rapid reopen.
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.willCloseNotification)) { note in
            guard let popover = note.object as? NSPopover, popover.contentViewController is PopoverContentViewController else { return }
            resetPreview()
        }
        .modifier(DiagnosticCopyFeedbackReset(copied: $copied))
    }
}

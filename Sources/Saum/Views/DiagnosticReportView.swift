import SwiftUI
import SaumCore

struct DiagnosticReportView: View {
    let state: AppState
    let close: () -> Void
    @State private var redacted = true
    @State private var summary = ""
    @State private var full = ""
    @State private var copied = false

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

            SaumHairlineDivider(prominent: true)

            VStack(alignment: .leading, spacing: 12) {
                SurfaceCard(padding: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(state.t("report.hide_identifiers"), isOn: $redacted)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.callout)

                        SaumHairlineDivider()

                        ScrollView {
                            Text(redacted ? summary : full)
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
                        SystemActions.copyToClipboard(redacted ? summary : full)
                        copied = true
                    }
                    .compactPillButton(copied ? .positive : .prominent)
                    .disabled(summary.isEmpty)
                }
            }
            .padding(16)
        }
        .onAppear {
            summary = state.diagnosticReport(redacted: true)
            full = state.diagnosticReport(redacted: false)
        }
        .onChange(of: redacted) { _, _ in copied = false }.modifier(DiagnosticCopyFeedbackReset(copied: $copied))
    }
}

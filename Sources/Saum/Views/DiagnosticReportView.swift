import AppKit
import SwiftUI
import SaumCore

@MainActor
enum InstrumentClipboard {
    static func write(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    static func copy(_ text: String, success: String, state: AppState) {
        let copied = write(text)
        state.setActionFeedback(copied ? success : state.t("clipboard.preview.copy_failed"), isError: !copied)
    }
}

struct DiagnosticReportView: View {
    let state: AppState
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var summary = ""
    @State private var full: String?
    @State private var copied = false
    @State private var copyFailed = false

    private var redacted: Binding<Bool> {
        Binding(
            get: { full == nil },
            set: { hide in
                copied = false
                copyFailed = false
                full = hide || !state.isPopoverOpen ? nil : state.diagnosticReport(redacted: false)
            }
        )
    }

    private func resetPreview() {
        full = nil
        copied = false
        copyFailed = false
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(state.t("report.preview"))
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(state.t("settings.done")) {
                    resetPreview()
                    close()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .modifier(InstrumentControlFocus())
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            VStack(alignment: .leading, spacing: SaumSpace.section) {
                SurfaceCard(padding: SaumSpace.section) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(isOn: redacted) {
                            Label {
                                Text(state.t("report.hide_identifiers"))
                            } icon: {
                                Image(systemName: full == nil ? "lock.fill" : "lock.open")
                                    .foregroundStyle(full == nil || contrast == .increased ? Color.primary : SaumPalette.warning)
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.callout.weight(.medium))
                        .modifier(InstrumentControlFocus())
                        reportWell
                    }
                }
                copyToolbar
            }
            .padding(16)
        }
        .onChange(of: state.isPopoverOpen, initial: true) { _, open in
            resetPreview()
            summary = open ? state.diagnosticReport(redacted: true) : ""
        }
        .onDisappear { resetPreview() }
        // A retained, hidden host can miss the closed frame on a rapid reopen.
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.willCloseNotification)) { note in
            guard let popover = note.object as? NSPopover, popover.contentViewController is PopoverContentViewController else { return }
            resetPreview()
        }
        .modifier(DiagnosticCopyFeedbackReset(copied: $copied))
    }

    private var reportWell: some View {
        ScrollView {
            Text(verbatim: full ?? summary)
                .font(.callout.monospaced())
                .monospacedDigit()
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(SaumSpace.section)
        }
        .scrollBounceBehavior(.basedOnSize)
        .clipShape(RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))
        .background(InstrumentWell(radius: SaumRadius.tile))
        .modifier(InstrumentControlFocus(radius: SaumRadius.tile))
        // Redacting the report must remove the previous text immediately.
        .transaction { $0.animation = nil }
    }

    private var copyToolbar: some View {
        let status = state.t(copyFailed ? "clipboard.preview.copy_failed" : "footer.copied")
        return HStack(spacing: SaumSpace.md) {
            Spacer(minLength: 0)
            if copied || copyFailed {
                Label {
                    Text(status)
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: copyFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(contrast == .increased ? Color.primary : (copyFailed ? SaumPalette.warning : SaumPalette.normal))
                }
                .transition(.opacity)
            }
            Button(action: copyReport) {
                Label(state.t("footer.copy_report"), systemImage: "doc.on.doc")
            }
            .saumGlassButton(prominent: true)
            .insetCapsuleFocus()
            .fixedSize()
            .accessibilityValue(copied || copyFailed ? status : "")
            .disabled(!state.isPopoverOpen || summary.isEmpty)
        }
        .animation(reduceMotion ? nil : SaumMotion.quickFade, value: copied || copyFailed)
    }

    private func copyReport() {
        guard state.isPopoverOpen, !summary.isEmpty else { return }
        copied = InstrumentClipboard.write(full ?? summary)
        copyFailed = !copied
    }
}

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
    @State private var redactedCopied = false
    @State private var redactedCopyFailed = false

    private var redacted: Binding<Bool> {
        Binding(
            get: { full == nil },
            set: { hide in
                copied = false
                copyFailed = false
                redactedCopied = false
                redactedCopyFailed = false
                full = hide || !state.isPopoverOpen ? nil : state.diagnosticReport(redacted: false)
            }
        )
    }

    private func resetPreview() {
        full = nil
        copied = false
        copyFailed = false
        redactedCopied = false
        redactedCopyFailed = false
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
            .padding(.horizontal, SaumSpace.content)
            .padding(.vertical, SaumSpace.section)

            Divider()

            VStack(alignment: .leading, spacing: SaumSpace.section) {
                SurfaceCard(padding: SaumSpace.section) {
                    VStack(alignment: .leading, spacing: SaumSpace.md) {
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
            .padding(SaumSpace.content)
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
                .lineSpacing(SaumSpace.xxs)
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
        let redactedStatusVisible = redactedCopied || redactedCopyFailed
        let statusVisible = copied || copyFailed || redactedStatusVisible
        let statusKey = redactedStatusVisible
            ? (redactedCopyFailed ? "activity.copy_failed" : "activity.copy_success")
            : (copyFailed ? "clipboard.preview.copy_failed" : "footer.copied")
        let status = state.t(statusKey)
        return ViewThatFits(in: .horizontal) {
            copyToolbarRow(status: status, statusVisible: statusVisible)
            copyToolbarColumn(status: status, statusVisible: statusVisible)
        }
        .animation(SaumMotion.adaptive(SaumMotion.quickFade, reduceMotion: reduceMotion), value: statusVisible)
    }

    private func copyToolbarRow(status: String, statusVisible: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: SaumSpace.md) {
            Spacer(minLength: 0)
            copyStatusLabel(status, visible: statusVisible)
            copyReportButton(status: status)
            copyRedactedButton
        }
    }

    private func copyToolbarColumn(status: String, statusVisible: Bool) -> some View {
        VStack(alignment: .trailing, spacing: SaumSpace.sm) {
            copyStatusLabel(status, visible: statusVisible)
            HStack(spacing: SaumSpace.md) {
                copyReportButton(status: status)
                copyRedactedButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder
    private func copyStatusLabel(_ status: String, visible: Bool) -> some View {
        if visible {
            let failed = redactedCopyFailed || copyFailed
            Label {
                Text(status)
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(contrast == .increased ? Color.primary : (failed ? SaumPalette.warning : SaumPalette.normal))
            }
            .transition(.opacity)
        }
    }

    private func copyReportButton(status: String) -> some View {
        Button(action: copyReport) {
            Label(state.t("footer.copy_report"), systemImage: "doc.on.doc")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .saumGlassButton(prominent: true)
        .insetCapsuleFocus()
        .frame(maxWidth: 220)
        .accessibilityValue(copied || copyFailed ? status : "")
        .disabled(!state.isPopoverOpen || summary.isEmpty)
    }

    private var copyRedactedButton: some View {
        Button(action: copyRedactedSummary) {
            Label(state.t("report.copy_redacted"), systemImage: "lock.doc")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .saumGlassButton(prominent: false)
        .insetCapsuleFocus()
        .frame(maxWidth: 220)
        .accessibilityValue(redactedCopied || redactedCopyFailed ? state.t(redactedCopyFailed ? "activity.copy_failed" : "activity.copy_success") : "")
        .disabled(!state.isPopoverOpen)
    }

    private func copyReport() {
        guard state.isPopoverOpen, !summary.isEmpty else { return }
        redactedCopied = false
        redactedCopyFailed = false
        copied = InstrumentClipboard.write(full ?? summary)
        copyFailed = !copied
    }

    private func copyRedactedSummary() {
        let copied = InstrumentClipboard.write(state.redactedDiagnosticSnapshot())
        self.copied = false
        copyFailed = false
        redactedCopied = copied
        redactedCopyFailed = !copied
        state.setActionFeedback(
            state.t(copied ? "activity.copy_success" : "activity.copy_failed"),
            isError: !copied
        )
    }
}

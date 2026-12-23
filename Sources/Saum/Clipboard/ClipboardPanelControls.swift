import AppKit
import SaumCore
import SwiftUI

struct ClipboardRecordingControl: View {
    let monitor: ClipboardMonitor
    let appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let pause = monitor.recording.manualPause {
                Button { monitor.updateRecording(.resume) } label: {
                    HStack(spacing: 4) {
                        Text(status(pause)).font(.footnote.weight(.medium)).monospacedDigit().lineLimit(1)
                        Image(systemName: "play.circle.fill")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 24, height: 24)
                    }
                    .foregroundStyle(Color.readableSecondary)
                    .padding(.leading, 6)
                    .interactiveRow(cornerRadius: SaumRadius.control)
                }
                .buttonStyle(.plain)
                .help(appState.t("clipboard.recording.resume"))
                .accessibilityLabel(appState.t("clipboard.recording.resume"))
                .accessibilityValue(status(pause))
                .transition(.opacity)
            } else {
                Menu {
                    Button(appState.t("clipboard.recording.quarter_hour")) {
                        monitor.updateRecording(.pause(.until(.now.addingTimeInterval(900))))
                    }
                    Button(appState.t("clipboard.recording.hour")) {
                        monitor.updateRecording(.pause(.until(.now.addingTimeInterval(3600))))
                    }
                    Button(appState.t("clipboard.recording.unlock")) {
                        monitor.updateRecording(.pause(.untilUnlock))
                    }
                } label: {
                    Image(systemName: "pause.circle")
                        .font(.callout.weight(.medium))
                        .frame(width: 24, height: 24)
                        .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.control))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(appState.t("clipboard.recording.pause"))
                .accessibilityLabel(appState.t("clipboard.recording.pause"))
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: monitor.recording.manualPause)
    }

    private func status(_ pause: ClipboardRecordingState.Pause) -> String {
        switch pause {
        case .until(let date): appState.f("clipboard.recording.until_fmt", date.formatted(date: .omitted, time: .shortened))
        case .untilUnlock: appState.t("clipboard.recording.paused_unlock")
        }
    }
}

struct ClipboardShortcutHints: View {
    let appState: AppState
    let kind: ClipboardItemKind?
    let searching: Bool
    let filtered: Bool
    let autoPaste: Bool
    @State private var modifiers: NSEvent.ModifierFlags = []
    @State private var flagsMonitor: Any?

    var body: some View {
        Text(hints.joined(separator: " · "))
            .lineLimit(1)
            .onAppear {
                modifiers = NSEvent.modifierFlags
                flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                    modifiers = event.modifierFlags
                    return event
                }
            }
            .onDisappear {
                if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
                flagsMonitor = nil
            }
    }

    private var hints: [String] {
        let escape = appState.t(searching ? "clipboard.footer.clear_search" : filtered ? "clipboard.footer.all" : "clipboard.footer.close")
        guard let kind else { return [escape] }
        if modifiers.contains(.option) {
            return ["⌥↩ " + appState.t("clipboard.action.copy_only"), escape]
        }
        if modifiers.contains(.shift), kind.supportsPlainText {
            return ["⇧↩ " + appState.t(autoPaste ? "clipboard.action.paste_plain" : "clipboard.action.copy_plain"), escape]
        }
        let first = kind == .file && !searching ? "clipboard.footer.quick_look" : "clipboard.footer.navigate"
        let action = appState.t(autoPaste ? "clipboard.action.paste" : "clipboard.action.copy")
        return [appState.t(first), "↩ " + action, escape]
    }
}

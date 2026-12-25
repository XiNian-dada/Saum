import AppKit
import SwiftUI
import SaumCore

struct SettingsHotkeyRow: View {
    let state: AppState
    let action: GlobalHotkeyAction
    @Binding var isOn: Bool

    var body: some View {
        LabeledContent(state.t(action.titleKey)) {
            HStack(spacing: 8) {
                SettingsHotkeyRecorderView(state: state, action: action)
                Toggle(state.t(action.titleKey), isOn: $isOn)
                    .labelsHidden()
            }
        }
    }
}

/// Architecture: Bridges a native key recorder into SwiftUI while keeping capture state in AppKit.
/// Performance: Key events are filtered before a binding update reaches settings.
/// Troubleshooting: Check responder focus, modifier validation, and event-monitor teardown when recording stops.
struct SettingsHotkeyRecorderView: View {
    @Bindable var state: AppState
    let action: GlobalHotkeyAction
    @State private var invalid = false

    private var conflict: Bool {
        invalid || AppDelegate.sharedDelegate.hotkeyManager.conflictedActions.contains(action)
            || !state.prefs.duplicateHotkeyActions(for: state.prefs.effectiveHotkeyBinding(for: action), excluding: action).isEmpty
    }

    var body: some View {
        let language = state.language
        HStack(spacing: 5) {
            if conflict {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(SaumPalette.warning)
                    .help(L10n.string("settings.hotkeys.conflict", language: language))
                    .accessibilityLabel(L10n.string("settings.hotkeys.conflict", language: language))
            }
            ShortcutRecorderControl(
                badge: state.prefs.effectiveHotkeyBinding(for: action).shortcutBadge,
                prompt: L10n.string("settings.hotkeys.recording", language: language),
                accessibilityTitle: L10n.string(action.titleKey, language: language),
                onRecordingChanged: { recording in
                    if recording { AppDelegate.sharedDelegate.hotkeyManager.stop() } else { sync() }
                }
            ) { binding in
                if let binding, !binding.isValid || !state.prefs.duplicateHotkeyActions(for: binding, excluding: action).isEmpty {
                    invalid = true
                    return
                }
                invalid = false
                if state.prefs.customHotkeys == nil { state.prefs.customHotkeys = [:] }
                state.prefs.customHotkeys?[action] = binding
                sync()
            }
            .frame(minWidth: 108, minHeight: 24)
            if state.prefs.customHotkeys?[action] != nil {
                Button {
                    state.prefs.customHotkeys?.removeValue(forKey: action)
                    invalid = false
                    sync()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .help(L10n.string("settings.hotkeys.reset", language: language))
                .accessibilityLabel(L10n.string("settings.hotkeys.reset", language: language))
            }
        }
        .onChange(of: state.prefs.customHotkeys) { _, _ in sync() }
    }

    private func sync() {
        let delegate = AppDelegate.sharedDelegate
        delegate.hotkeyManager.sync(prefs: state.prefs, isBenchMode: delegate.isBenchMode)
    }
}

private struct ShortcutRecorderControl: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let badge: String
    let prompt: String
    let accessibilityTitle: String
    let onRecordingChanged: (Bool) -> Void
    let onBinding: (CustomHotkeyBinding?) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton()
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        button.setContentHuggingPriority(.required, for: .vertical)
        button.setContentCompressionResistancePriority(.required, for: .vertical)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
        button.isEnabled = isEnabled
        if !isEnabled { button.recording = false }
        button.badge = badge
        button.prompt = prompt
        button.onBinding = onBinding
        button.onRecordingChanged = onRecordingChanged
        button.setAccessibilityLabel(accessibilityTitle)
        if !button.recording { button.title = badge }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ShortcutRecorderButton, context: Context) -> CGSize? {
        let fitting = nsView.fittingSize
        return CGSize(width: max(108, ceil(fitting.width) + 8), height: max(24, ceil(fitting.height)))
    }
}

final class ShortcutRecorderButton: NSButton {
    var badge = ""
    var prompt = ""
    var recording = false {
        didSet {
            if recording != oldValue { onRecordingChanged?(recording) }
        }
    }
    var onBinding: ((CustomHotkeyBinding?) -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { recording = false }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseDown(with event: NSEvent) {
        beginRecording()
    }

    override func performClick(_ sender: Any?) {
        beginRecording()
    }

    private func beginRecording() {
        guard isEnabled, window?.makeFirstResponder(self) == true else { return }
        recording = true
        title = prompt
    }

    override func resignFirstResponder() -> Bool {
        recording = false
        title = badge
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording, !event.isARepeat else { return }
        defer {
            recording = false
            title = badge
            window?.makeFirstResponder(nil)
        }
        if event.keyCode == 53 { return }
        if event.keyCode == 51 || event.keyCode == 117 {
            onBinding?(nil)
            return
        }
        var modifiers: UInt32 = 0
        if event.modifierFlags.contains(.command) { modifiers |= 256 }
        if event.modifierFlags.contains(.shift) { modifiers |= 512 }
        if event.modifierFlags.contains(.option) { modifiers |= 2048 }
        if event.modifierFlags.contains(.control) { modifiers |= 4096 }
        onBinding?(CustomHotkeyBinding(keyCode: UInt32(event.keyCode), carbonModifiers: modifiers))
    }
}

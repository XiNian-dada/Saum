import AppKit
import SwiftUI
import SaumCore

struct SettingsHotkeyRow: View {
    let state: AppState
    let action: GlobalHotkeyAction
    @Binding var isOn: Bool

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                SettingsHotkeyRecorderView(state: state, action: action)
                Toggle(state.t(action.titleKey), isOn: $isOn)
                    .labelsHidden()
            }
            .fixedSize(horizontal: true, vertical: false)
        } label: {
            Text(state.t(action.titleKey))
                .fixedSize(horizontal: false, vertical: true)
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
        HStack(spacing: 6) {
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
            // Keep the recorder and switch columns aligned when a shortcut is customized.
            ZStack {
                if state.prefs.customHotkeys?[action] != nil {
                    Button {
                        state.prefs.customHotkeys?.removeValue(forKey: action)
                        invalid = false
                        sync()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.body.weight(.medium))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(state.t("settings.hotkeys.reset"))
                    .accessibilityLabel(state.t("settings.hotkeys.reset"))
                    .accessibilityHint(state.t(action.titleKey))
                }
            }
            .frame(width: 24, height: 24)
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
    @Environment(\.colorSchemeContrast) private var contrast
    let badge: String
    let prompt: String
    let accessibilityTitle: String
    let onRecordingChanged: (Bool) -> Void
    let onBinding: (CustomHotkeyBinding?) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton()
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.setContentHuggingPriority(.required, for: .vertical)
        button.setContentCompressionResistancePriority(.required, for: .vertical)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
        button.isEnabled = isEnabled
        if !isEnabled { button.recording = false }
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: contrast == .increased ? .semibold : .medium)
        button.badge = badge
        button.prompt = prompt
        button.onBinding = onBinding
        button.onRecordingChanged = onRecordingChanged
        button.setAccessibilityLabel(accessibilityTitle)
        button.refreshPresentation()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ShortcutRecorderButton, context: Context) -> CGSize? {
        let font = nsView.font ?? NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let promptWidth = (prompt as NSString).size(withAttributes: [.font: font]).width
        let badgeWidth = (badge as NSString).size(withAttributes: [.font: font]).width
        return CGSize(width: max(108, ceil(max(promptWidth, badgeWidth)) + 32), height: max(24, ceil(nsView.fittingSize.height)))
    }
}

final class ShortcutRecorderButton: NSButton {
    var badge = ""
    var prompt = ""
    private weak var observedWindow: NSWindow?
    var recording = false {
        didSet {
            guard recording != oldValue else { return }
            refreshPresentation()
            onRecordingChanged?(recording)
        }
    }
    var onBinding: ((CustomHotkeyBinding?) -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?

    deinit {
        if let observedWindow {
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.didResignKeyNotification, object: observedWindow
            )
        }
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    func refreshPresentation() {
        state = recording ? .on : .off
        title = recording ? prompt : badge
        setAccessibilityValue(title)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let observedWindow {
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.didResignKeyNotification, object: observedWindow
            )
            self.observedWindow = nil
        }
        if newWindow == nil { recording = false }
        super.viewWillMove(toWindow: newWindow)
        guard let newWindow else { return }
        observedWindow = newWindow
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidResignKey(_:)),
            name: NSWindow.didResignKeyNotification,
            object: newWindow
        )
    }

    @objc private func windowDidResignKey(_ notification: Notification) {
        recording = false
    }

    override func mouseDown(with event: NSEvent) {
        beginRecording()
    }

    override func performClick(_ sender: Any?) {
        beginRecording()
    }

    override func accessibilityPerformPress() -> Bool {
        beginRecording()
        return recording
    }

    private func beginRecording() {
        guard isEnabled, window?.makeFirstResponder(self) == true else { return }
        recording = true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        recording = false
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard !event.isARepeat else { return }
        let modifiersHeld = event.modifierFlags.intersection([.command, .option, .control])
        if event.keyCode == 48, modifiersHeld.isEmpty {
            recording = false
            if event.modifierFlags.contains(.shift) {
                window?.selectPreviousKeyView(self)
            } else {
                window?.selectNextKeyView(self)
            }
            return
        }
        guard recording else {
            if modifiersHeld.isEmpty, [36, 49, 76].contains(event.keyCode) {
                beginRecording()
            } else {
                super.keyDown(with: event)
            }
            return
        }
        defer { recording = false }
        if event.keyCode == 53 { return }
        if (event.keyCode == 51 || event.keyCode == 117),
           modifiersHeld.isEmpty,
           !event.modifierFlags.contains(.shift) {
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

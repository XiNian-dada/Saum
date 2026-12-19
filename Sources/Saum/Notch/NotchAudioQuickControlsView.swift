import AppKit
import SaumCore
import SwiftUI

/// Architecture: presents localized audio controls. AppKit anchors own the native output-menu lifecycle.
/// Invariant: benchmark mode blocks device writes and menu callbacks keep presentation state synchronized with the notch.
/// Troubleshooting: if a menu is misplaced or stays open, inspect its anchor view and presentation callback first.
struct NotchAudioOutputMenuButton: View {
    let activeSymbolName: String
    let helpText: String
    let language: AppLanguage
    let isBenchMode: Bool
    let devicesProvider: () -> [AudioOutputDeviceInfo]
    let onSelectDevice: (UInt32) -> Void
    let onMenuPresentationChanged: (Bool) -> Void

    var body: some View {
        Image(systemName: activeSymbolName)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(NotchInk.secondary)
            .frame(width: 24, height: 24)
            .contentShape(Circle())
            .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12))
            .notchControlChrome(in: Circle())
            .overlay {
                AudioOutputMenuAnchor(
                    language: language,
                    isBenchMode: isBenchMode,
                    devicesProvider: devicesProvider,
                    onSelectDevice: onSelectDevice,
                    onMenuPresentationChanged: onMenuPresentationChanged
                )
            }
            .help(helpText)
            .accessibilityLabel(helpText)
    }
}

struct NotchMicMuteButton: View {
    let micState: AudioInputMuteState
    let isMicActiveInUse: Bool
    let language: AppLanguage
    let isBenchMode: Bool
    let onToggleMute: () -> Void

    private var symbolName: String {
        micState.isMuted ? "mic.slash.fill" : "mic.fill"
    }

    private var tint: Color {
        if micState.isMuted { return SaumPalette.critical }
        return isMicActiveInUse ? SaumPalette.microphoneInUse : NotchInk.secondary
    }

    private var helpText: String {
        guard micState.canToggle else {
            return L10n.string("notch.audio.mic_unavailable", language: language)
        }
        return L10n.string(micState.isMuted ? "notch.audio.mic_unmute" : "notch.audio.mic_mute", language: language)
    }

    var body: some View {
        Button {
            guard !isBenchMode, micState.canToggle else { return }
            onToggleMute()
        } label: {
            Image(systemName: symbolName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
                .notchControlChrome(in: Circle())
        }
        .buttonStyle(NotchTactileButtonStyle())
        .disabled(!micState.canToggle || isBenchMode)
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

private struct AudioOutputMenuAnchor: NSViewRepresentable {
    let language: AppLanguage
    let isBenchMode: Bool
    let devicesProvider: () -> [AudioOutputDeviceInfo]
    let onSelectDevice: (UInt32) -> Void
    let onMenuPresentationChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectDevice: onSelectDevice)
    }

    func makeNSView(context: Context) -> AudioMenuAnchorView {
        let view = AudioMenuAnchorView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: AudioMenuAnchorView, context: Context) {
        context.coordinator.onSelectDevice = onSelectDevice
        nsView.isBenchMode = isBenchMode
        nsView.language = language
        nsView.devicesProvider = devicesProvider
        nsView.onMenuPresentationChanged = onMenuPresentationChanged
    }

    @MainActor
    final class Coordinator: NSObject {
        var onSelectDevice: (UInt32) -> Void

        init(onSelectDevice: @escaping (UInt32) -> Void) {
            self.onSelectDevice = onSelectDevice
        }

        @objc func selectDevice(_ sender: NSMenuItem) {
            guard let deviceID = sender.representedObject as? NSNumber else { return }
            onSelectDevice(deviceID.uint32Value)
        }
    }
}

@MainActor
private final class AudioMenuAnchorView: NSView {
    var coordinator: AudioOutputMenuAnchor.Coordinator?
    var isBenchMode = false
    var language: AppLanguage = .system
    var devicesProvider: () -> [AudioOutputDeviceInfo] = { [] }
    var onMenuPresentationChanged: (Bool) -> Void = { _ in }

    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard !isBenchMode else { return }
        onMenuPresentationChanged(true)
        defer { onMenuPresentationChanged(false) }
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .darkAqua)
        let devices = devicesProvider()
        if devices.isEmpty {
            let emptyItem = NSMenuItem(
                title: L10n.string("notch.audio.no_outputs", language: language),
                action: nil,
                keyEquivalent: ""
            )
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            for device in devices {
                let item = NSMenuItem(title: device.name, action: #selector(AudioOutputMenuAnchor.Coordinator.selectDevice(_:)), keyEquivalent: "")
                item.target = coordinator
                item.representedObject = NSNumber(value: device.id)
                item.state = device.isDefault ? .on : .off
                item.image = NSImage(systemSymbolName: device.symbolName, accessibilityDescription: nil)
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)
    }
}

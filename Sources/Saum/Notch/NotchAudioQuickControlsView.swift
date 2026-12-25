import AppKit
import AudioToolbox
import CoreAudio
import SaumCore
import SwiftUI

/// Keep keyboard focus inside the control, even in the narrow band beside the camera.
struct NotchMediaFocusRing<Outline: InsettableShape>: ViewModifier {
    let shape: Outline
    var onLightFace = false
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .focusEffectDisabled()
            .overlay {
                if focused {
                    shape.strokeBorder(onLightFace ? Color.black : Color.white, lineWidth: SaumStroke.glyph)
                        .padding(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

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
    @State private var menuPresented = false
    @State private var menuTarget = AudioOutputMenuAnchor.Coordinator()
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Image(systemName: activeSymbolName)
            .font(NotchType.iconCompact)
            .foregroundStyle(menuPresented || contrast == .increased ? Color.white : NotchInk.secondary)
            .frame(width: 24, height: 24)
            .contentShape(Circle())
            .notchControlChrome(
                in: Circle(),
                fill: menuPresented ? Color.accentColor.opacity(0.25) : NotchSurface.controlFill,
                topRimOpacity: menuPresented ? 0.26 : NotchSurface.controlTopRimOpacity
            )
            .animation(SaumMotion.quickFade, value: menuPresented)
            .overlay {
                AudioOutputMenuAnchor(
                    target: menuTarget,
                    language: language,
                    isBenchMode: isBenchMode,
                    devicesProvider: devicesProvider,
                    onSelectDevice: onSelectDevice,
                    onMenuPresentationChanged: { presented in
                        menuPresented = presented
                        onMenuPresentationChanged(presented)
                    }
                )
                .accessibilityHidden(true)
            }
            .focusable(!isBenchMode, interactions: .activate)
            .modifier(NotchMediaFocusRing(shape: Circle()))
            .onKeyPress(keys: [.space, .return], phases: .down) { _ in
                guard !isBenchMode, let anchor = menuTarget.anchor else { return .ignored }
                anchor.presentMenu()
                return .handled
            }
            .help(helpText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(helpText)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                if !isBenchMode { menuTarget.anchor?.presentMenu() }
            }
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
                .font(NotchType.iconCompact)
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
                .notchControlChrome(in: Circle())
        }
        .buttonStyle(NotchTactileButtonStyle())
        .modifier(NotchMediaFocusRing(shape: Circle()))
        .disabled(!micState.canToggle || isBenchMode)
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

private struct AudioOutputMenuAnchor: NSViewRepresentable {
    let target: Coordinator
    let language: AppLanguage
    let isBenchMode: Bool
    let devicesProvider: () -> [AudioOutputDeviceInfo]
    let onSelectDevice: (UInt32) -> Void
    let onMenuPresentationChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        target
    }

    func makeNSView(context: Context) -> AudioMenuAnchorView {
        let view = AudioMenuAnchorView()
        view.coordinator = context.coordinator
        context.coordinator.anchor = view
        return view
    }

    func updateNSView(_ nsView: AudioMenuAnchorView, context: Context) {
        context.coordinator.onSelectDevice = onSelectDevice
        nsView.isBenchMode = isBenchMode
        nsView.language = language
        nsView.devicesProvider = devicesProvider
        nsView.onMenuPresentationChanged = onMenuPresentationChanged
        if isBenchMode { nsView.cancelMenu() }
    }

    static func dismantleNSView(_ view: AudioMenuAnchorView, coordinator: Coordinator) {
        view.cancelMenu()
        if coordinator.anchor === view { coordinator.anchor = nil }
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var anchor: AudioMenuAnchorView?
        var onSelectDevice: (UInt32) -> Void = { _ in }

        @objc func selectDevice(_ sender: NSMenuItem) {
            guard anchor?.isBenchMode == false, let deviceID = sender.representedObject as? NSNumber else { return }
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
    private weak var activeMenu: NSMenu?

    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        presentMenu()
    }

    func cancelMenu() {
        activeMenu?.cancelTracking()
    }

    func presentMenu() {
        guard !isBenchMode, activeMenu == nil, window != nil else { return }
        let menu = NSMenu()
        activeMenu = menu
        // SwiftUI can replace the callback during the nested AppKit tracking loop.
        let notify = onMenuPresentationChanged
        notify(true)
        defer {
            activeMenu = nil
            notify(false)
        }
        menu.autoenablesItems = false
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
                // Keep AppKit's native checkmark and selection contrast independent of the tint.
                let symbol = NSImage(systemSymbolName: device.symbolName, accessibilityDescription: nil)
                if device.isDefault && !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                    let accent = NSImage.SymbolConfiguration(hierarchicalColor: .controlAccentColor)
                    item.image = symbol?.withSymbolConfiguration(accent) ?? symbol
                } else {
                    item.image = symbol
                }
                menu.addItem(item)
            }
            if let active = devices.first(where: \.isDefault), let meter = outputMeter(for: active.id) {
                menu.addItem(.separator())
                menu.addItem(meter)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)
    }

    /// Only show a snapshot when the route exposes a readable master volume.
    private func outputMeter(for id: AudioDeviceID) -> NSMenuItem? {
        typealias Property = NotchAudioMonitor.Property
        let scope = kAudioDevicePropertyScopeOutput
        let scalar = Property(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope).readValue(as: Float32.self)
            ?? Property(id, kAudioDevicePropertyVolumeScalar, scope).readValue(as: Float32.self)
        guard let scalar, scalar.isFinite else { return nil }
        let mute = Property(id, kAudioDevicePropertyMute, scope).readUInt32()
            ?? Property(id, kAudioDevicePropertyMute, scope, 1).readUInt32()
        let state = NotchVolumeState(level: Double(scalar), isMuted: (mute ?? 0) != 0)
        let view = NSHostingView(rootView: AudioOutputLevelMeter(state: state, language: language))
        view.frame = NSRect(x: 0, y: 0, width: 184, height: 28)
        view.autoresizingMask = [.width]
        let item = NSMenuItem()
        item.isEnabled = false
        item.view = view
        return item
    }
}

private struct AudioOutputLevelMeter: View {
    let state: NotchVolumeState
    let language: AppLanguage
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let percentage = Text(Double(state.percent) / 100, format: .percent.precision(.fractionLength(0)))
        HStack(spacing: SaumSpace.md) {
            Image(systemName: state.symbolName)
                .font(NotchType.iconCompact)
                .frame(width: 18)
            SaumSeamBar(
                progress: CGFloat(state.effectiveLevel),
                barHeight: SaumSeam.standardHeight,
                trackOpacity: contrast == .increased ? 0.32 : SaumSeam.engagedTrackOpacity,
                leadingColor: contrast == .increased ? .white : NotchInk.secondary,
                trailingColor: .white
            )
            .frame(height: 8)
            percentage
                .font(NotchType.caption)
                .monospacedDigit()
                .fixedSize()
                .frame(minWidth: 36, alignment: .trailing)
        }
        .foregroundStyle(NotchInk.primary)
        .padding(.horizontal, SaumSpace.section)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: NotchVolumeHUDStrip.titleText(for: state, language: language)))
        .accessibilityValue(percentage)
    }
}

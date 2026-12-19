import AppKit
import Carbon.HIToolbox
import os

/// Architecture: Keeps the Carbon Escape hotkey and workspace observer scoped to an active island pointer session.
/// Geometry invariant: The hotkey controller has no layout responsibilities and must not affect surface sizing.
/// Lifecycle invariant: Every registration is released through one locked resource teardown path.
/// Troubleshooting: Check active/pointer state, Carbon registration status, and observer retention before retrying.

private final class NotchEscapeResources: Sendable {
    private struct State: Sendable {
        var hotkey: UInt = 0
        var handler: UInt = 0
        var observer: UInt = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func update(hotkey: EventHotKeyRef?, handler: EventHandlerRef?) {
        let hotkeyBits = hotkey.map { UInt(bitPattern: $0) } ?? 0
        let handlerBits = handler.map { UInt(bitPattern: $0) } ?? 0
        state.withLock {
            $0.hotkey = hotkeyBits
            $0.handler = handlerBits
        }
    }

    func setObserver(_ observer: NSObjectProtocol) {
        let bits = UInt(bitPattern: Unmanaged.passRetained(observer as AnyObject).toOpaque())
        state.withLock { $0.observer = bits }
    }

    func tearDown() {
        state.withLock {
            if let hotkey = EventHotKeyRef(bitPattern: $0.hotkey) { UnregisterEventHotKey(hotkey) }
            if let handler = EventHandlerRef(bitPattern: $0.handler) { RemoveEventHandler(handler) }
            if let pointer = UnsafeRawPointer(bitPattern: $0.observer) {
                let observer = Unmanaged<AnyObject>.fromOpaque(pointer).takeRetainedValue()
                NSWorkspace.shared.notificationCenter.removeObserver(observer)
            }
            $0 = State()
        }
    }
}

@MainActor
final class NotchScopedEscapeHotkey {
    private static let signature: OSType = 0x534E_4553
    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var dismiss: (() -> Void)?
    private let resources = NotchEscapeResources()
    private var suspendedUntilClose = false

    deinit { resources.tearDown() }

    func sync(active: Bool, pointerInside: Bool, dismiss: @escaping () -> Void) {
        guard active, pointerInside else {
            unregister()
            suspendedUntilClose = false
            return
        }
        guard !suspendedUntilClose else { return }
        self.dismiss = dismiss
        guard hotkey == nil else { return }
        var specification = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard status == noErr, identifier.signature == 0x534E_4553 else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                let owner = Unmanaged<NotchScopedEscapeHotkey>.fromOpaque(context).takeUnretainedValue()
                let action = owner.dismiss
                owner.unregister()
                action?()
            }
            return noErr
        }
        guard InstallEventHandler(GetApplicationEventTarget(), callback, 1, &specification,
            Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr else { return }
        let identifier = EventHotKeyID(signature: Self.signature, id: 1)
        guard RegisterEventHotKey(UInt32(kVK_Escape), 0, identifier, GetApplicationEventTarget(), 0, &hotkey) == noErr else {
            resources.update(hotkey: hotkey, handler: handler)
            unregister()
            return
        }
        resources.update(hotkey: hotkey, handler: handler)
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.suspendedUntilClose = true
                self?.unregister()
            }
        }
        resources.setObserver(observer)
    }

    func unregister() {
        resources.tearDown()
        hotkey = nil
        handler = nil
        dismiss = nil
    }
}

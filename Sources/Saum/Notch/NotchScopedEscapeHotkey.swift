import AppKit
import Carbon.HIToolbox
import os
import SaumCore

/// Architecture: Keeps the Carbon Escape hotkey and workspace observer scoped to an active island pointer session.
/// Geometry invariant: The hotkey controller has no layout responsibilities and must not affect surface sizing.
/// Lifecycle invariant: Hotkey and workspace observer registrations release through locked teardown paths.
/// Troubleshooting: Check state flags, Carbon registration status, and observer retention before retrying.

private final class NotchEscapeResources: Sendable {
    private struct State: Sendable {
        var hotkey: UInt = 0
        var handler: UInt = 0
        var observer: UInt = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func updateHotkey(hotkey: EventHotKeyRef?, handler: EventHandlerRef?) {
        let hotkeyBits = hotkey.map { UInt(bitPattern: $0) } ?? 0
        let handlerBits = handler.map { UInt(bitPattern: $0) } ?? 0
        state.withLock {
            $0.hotkey = hotkeyBits
            $0.handler = handlerBits
        }
    }

    func setObserver(_ observer: NSObjectProtocol) {
        let bits = UInt(bitPattern: Unmanaged.passRetained(observer as AnyObject).toOpaque())
        let previous = state.withLock { current -> UInt in
            let old = current.observer
            current.observer = bits
            return old
        }
        if let pointer = UnsafeRawPointer(bitPattern: previous) {
            let oldObserver = Unmanaged<AnyObject>.fromOpaque(pointer).takeRetainedValue()
            NSWorkspace.shared.notificationCenter.removeObserver(oldObserver)
        }
    }

    func tearDownHotkey() {
        state.withLock {
            if let hotkey = EventHotKeyRef(bitPattern: $0.hotkey) { UnregisterEventHotKey(hotkey) }
            if let handler = EventHandlerRef(bitPattern: $0.handler) { RemoveEventHandler(handler) }
            $0.hotkey = 0
            $0.handler = 0
        }
    }

    func tearDownAll() {
        let observerBits = state.withLock { current -> UInt in
            if let hotkey = EventHotKeyRef(bitPattern: current.hotkey) { UnregisterEventHotKey(hotkey) }
            if let handler = EventHandlerRef(bitPattern: current.handler) { RemoveEventHandler(handler) }
            let oldObserver = current.observer
            current = State()
            return oldObserver
        }
        if let pointer = UnsafeRawPointer(bitPattern: observerBits) {
            let observer = Unmanaged<AnyObject>.fromOpaque(pointer).takeRetainedValue()
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}

@MainActor
final class NotchScopedEscapeHotkey {
    private static let signature: OSType = 0x534E_4553
    private var state = NotchEscapeHotkeyState()
    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var isObservingWorkspace = false
    private var dismiss: (() -> Void)?
    private let resources = NotchEscapeResources()

    deinit { resources.tearDownAll() }

    func sync(active: Bool, pointerInside: Bool, dismiss: @escaping () -> Void) {
        state.sync(active: active, pointerInside: pointerInside)
        self.dismiss = state.shouldObserveWorkspace ? dismiss : nil
        applyState()
    }

    func resumeIfSuspended() {
        guard state.isSuspended else { return }
        state.resumeIfSuspended()
        applyState()
    }

    func unregister() {
        state.reset()
        tearDownAllResources()
    }

    private func handleApplicationDidActivate(isOwnApplication: Bool) {
        state.applicationDidActivate(isOwnApplication: isOwnApplication)
        applyState()
    }

    private func applyState() {
        if !state.shouldObserveWorkspace {
            tearDownAllResources()
            return
        }
        installWorkspaceObserverIfNeeded()
        if state.shouldRegisterHotkey {
            registerHotkeyIfNeeded()
        } else {
            tearDownHotkey()
        }
    }

    private func installWorkspaceObserverIfNeeded() {
        guard !isObservingWorkspace else { return }
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let activatedPID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            let isOwnApplication = activatedPID == ProcessInfo.processInfo.processIdentifier
            MainActor.assumeIsolated {
                self?.handleApplicationDidActivate(isOwnApplication: isOwnApplication)
            }
        }
        resources.setObserver(observer)
        isObservingWorkspace = true
    }

    private func registerHotkeyIfNeeded() {
        guard hotkey == nil else { return }
        var specification = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier
            )
            guard status == noErr, identifier.signature == 0x534E_4553 else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                let owner = Unmanaged<NotchScopedEscapeHotkey>.fromOpaque(context).takeUnretainedValue()
                let action = owner.dismiss
                owner.tearDownHotkey()
                action?()
            }
            return noErr
        }
        guard InstallEventHandler(
            GetApplicationEventTarget(), callback, 1, &specification,
            Unmanaged.passUnretained(self).toOpaque(), &handler
        ) == noErr else { return }
        let identifier = EventHotKeyID(signature: Self.signature, id: 1)
        guard RegisterEventHotKey(
            UInt32(kVK_Escape), 0, identifier, GetApplicationEventTarget(), 0, &hotkey
        ) == noErr else {
            resources.updateHotkey(hotkey: hotkey, handler: handler)
            tearDownHotkey()
            return
        }
        resources.updateHotkey(hotkey: hotkey, handler: handler)
    }

    private func tearDownHotkey() {
        resources.tearDownHotkey()
        hotkey = nil
        handler = nil
    }

    private func tearDownAllResources() {
        resources.tearDownAll()
        hotkey = nil
        handler = nil
        isObservingWorkspace = false
        dismiss = nil
    }
}

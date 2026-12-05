import Carbon.HIToolbox
import Foundation
import SaumCore

/// Zero-permission global keyboard shortcut manager backed by Carbon `RegisterEventHotKey`.
/// Never requires Accessibility or Input Monitoring permissions and incurs zero background polling.
@MainActor
final class GlobalHotkeyManager {
    var onAction: ((GlobalHotkeyAction) -> Void)?

    private static let signature: OSType = 0x5359_5350 // 'SYSP'

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [GlobalHotkeyAction: EventHotKeyRef] = [:]
    private var registeredActions: Set<GlobalHotkeyAction> = []

    func sync(prefs: UserPreferences, isBenchMode: Bool) {
        guard !isBenchMode, prefs.globalHotkeysEnabled else {
            stop()
            return
        }

        var desired: Set<GlobalHotkeyAction> = []
        if prefs.hotkeyTogglePopover { desired.insert(.togglePopover) }
        if prefs.hotkeyToggleShelf { desired.insert(.toggleOverflowShelf) }
        if prefs.hotkeyToggleFocusTimer { desired.insert(.toggleFocusTimer) }
        if prefs.hotkeyToggleCollapsedLyrics { desired.insert(.toggleCollapsedLyrics) }
        if prefs.hotkeyCaptureScreenshot { desired.insert(.captureScreenshot) }

        guard desired != registeredActions else { return }

        if desired.isEmpty {
            stop()
            return
        }

        installHandlerIfNeeded()

        for removed in registeredActions.subtracting(desired) {
            if let ref = hotKeyRefs.removeValue(forKey: removed) {
                UnregisterEventHotKey(ref)
            }
        }
        for added in desired.subtracting(registeredActions) {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: Self.signature, id: added.hotkeyID)
            let status = RegisterEventHotKey(
                added.virtualKeyCode,
                added.carbonModifiers,
                hkID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs[added] = ref
            }
        }
        registeredActions = Set(hotKeyRefs.keys)
    }

    func stop() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        registeredActions.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var handler: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.carbonCallback,
            1,
            &eventSpec,
            userData,
            &handler
        )
        if status == noErr {
            eventHandlerRef = handler
        }
    }

    private static let carbonCallback: EventHandlerUPP = { _, eventRef, userData in
        guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
        var hkID = EventHotKeyID()
        let err = GetEventParameter(
            eventRef,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hkID
        )
        guard err == noErr, hkID.signature == GlobalHotkeyManager.signature else {
            return OSStatus(eventNotHandledErr)
        }
        guard let action = GlobalHotkeyAction.allCases.first(where: { $0.hotkeyID == hkID.id }) else {
            return OSStatus(eventNotHandledErr)
        }
        let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
        DispatchQueue.main.async { [weak manager] in
            manager?.onAction?(action)
        }
        return noErr
    }
}

/// Strictly scoped zero-permission `⌘V` Carbon hotkey active ONLY while the Notch Drop Shelf is open.
/// Captures `⌘V` cleanly without stealing foreground app focus or requiring Accessibility permission,
/// and unregisters immediately whenever the shelf collapses, switches phase, or loses context.
@MainActor
final class ScopedDropShelfPasteHotkey {
    var onPaste: (() -> Void)?
    var isRegistered: Bool { hotKeyRef != nil }

    private static let signature: OSType = 0x5344_5056 // 'SDPV'
    private static let hotKeyID: UInt32 = 1

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?

    func register() {
        guard hotKeyRef == nil else { return }
        if eventHandlerRef == nil {
            var eventSpec = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            let userData = Unmanaged.passUnretained(self).toOpaque()
            var handler: EventHandlerRef?
            let status = InstallEventHandler(
                GetApplicationEventTarget(),
                Self.carbonCallback,
                1,
                &eventSpec,
                userData,
                &handler
            )
            guard status == noErr, let handler else { return }
            eventHandlerRef = handler
        }

        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_V),
            UInt32(cmdKey),
            hkID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRef = ref
        }
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private static let carbonCallback: EventHandlerUPP = { _, eventRef, userData in
        guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
        var hkID = EventHotKeyID()
        let err = GetEventParameter(
            eventRef,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hkID
        )
        guard err == noErr,
              hkID.signature == ScopedDropShelfPasteHotkey.signature,
              hkID.id == ScopedDropShelfPasteHotkey.hotKeyID else {
            return OSStatus(eventNotHandledErr)
        }
        let hotkey = Unmanaged<ScopedDropShelfPasteHotkey>.fromOpaque(userData).takeUnretainedValue()
        DispatchQueue.main.async { [weak hotkey] in
            hotkey?.onPaste?()
        }
        return noErr
    }
}

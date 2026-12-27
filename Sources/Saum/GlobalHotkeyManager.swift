import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import os
import SaumCore

private final class CarbonHotKeyResources: Sendable {
    private struct State: Sendable {
        var handler: UInt = 0
        var hotkeys: [UInt] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func update(handler: EventHandlerRef?, hotkeys: [EventHotKeyRef]) {
        let snapshot = State(handler: handler.map { UInt(bitPattern: $0) } ?? 0, hotkeys: hotkeys.map { UInt(bitPattern: $0) })
        state.withLock {
            $0 = snapshot
        }
    }

    func tearDown() {
        state.withLock { resources in
            for bits in resources.hotkeys {
                if let ref = EventHotKeyRef(bitPattern: bits) { UnregisterEventHotKey(ref) }
            }
            if let ref = EventHandlerRef(bitPattern: resources.handler) { RemoveEventHandler(ref) }
            resources = State()
        }
    }
}

private enum CarbonHotKeyBridge {
    static func installPressedHandler(callback: EventHandlerUPP, owner: AnyObject) -> EventHandlerRef? {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(owner).toOpaque()
        var handler: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            userData,
            &handler
        )
        return status == noErr ? handler : nil
    }

    static func extractHotKeyID(from eventRef: EventRef?) -> EventHotKeyID? {
        guard let eventRef else { return nil }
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
        return err == noErr ? hkID : nil
    }
}

/// Zero-permission global keyboard shortcut manager backed by Carbon `RegisterEventHotKey`.
/// Never requires Accessibility or Input Monitoring permissions and incurs zero background polling.
@MainActor
@Observable
final class GlobalHotkeyManager {
    var onAction: ((GlobalHotkeyAction) -> Void)?
    private(set) var conflictedActions: Set<GlobalHotkeyAction> = []

    private nonisolated static let signature: OSType = 0x5359_5350 // 'SYSP'

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [GlobalHotkeyAction: EventHotKeyRef] = [:]
    private var lastBindings: [GlobalHotkeyAction: CustomHotkeyBinding] = [:]
    private let resources = CarbonHotKeyResources()
    private nonisolated let generation = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    deinit { resources.tearDown() }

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
        if prefs.hotkeyToggleClipboard { desired.insert(.toggleClipboardHistory) }
        if prefs.hotkeyToggleCleaningMode { desired.insert(.toggleCleaningMode) }
        if prefs.hotkeyCaptureScreenshot { desired.insert(.captureScreenshot) }

        let bindings = Dictionary(uniqueKeysWithValues: desired.map { ($0, prefs.effectiveHotkeyBinding(for: $0)) })
        if bindings != lastBindings {
            stop()
            lastBindings = bindings
        }
        retryPendingRegistrations()
    }

    func retryPendingRegistrations() {
        guard !lastBindings.isEmpty && (eventHandlerRef == nil || hotKeyRefs.count != lastBindings.count) else { return }
        if eventHandlerRef == nil {
            eventHandlerRef = CarbonHotKeyBridge.installPressedHandler(callback: Self.carbonCallback, owner: self)
        }
        guard eventHandlerRef != nil else {
            conflictedActions = Set(lastBindings.keys)
            return
        }

        for action in GlobalHotkeyAction.allCases {
            guard let binding = lastBindings[action], hotKeyRefs[action] == nil else { continue }
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: Self.signature, id: action.hotkeyID)
            let status = RegisterEventHotKey(
                binding.keyCode,
                binding.carbonModifiers,
                hkID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs[action] = ref
            }
        }
        let failures = Set(lastBindings.keys).subtracting(hotKeyRefs.keys)
        if conflictedActions != failures { conflictedActions = failures }
        if hotKeyRefs.isEmpty, let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        resources.update(handler: eventHandlerRef, hotkeys: Array(hotKeyRefs.values))
    }

    func stop() {
        generation.withLock { $0 &+= 1 }
        conflictedActions.removeAll()
        lastBindings.removeAll()
        resources.tearDown()
        hotKeyRefs.removeAll()
        eventHandlerRef = nil
    }

    private nonisolated static let carbonCallback: EventHandlerUPP = { _, eventRef, userData in
        guard let userData,
              let hkID = CarbonHotKeyBridge.extractHotKeyID(from: eventRef),
              hkID.signature == GlobalHotkeyManager.signature,
              let action = GlobalHotkeyAction.allCases.first(where: { $0.hotkeyID == hkID.id }) else {
            return OSStatus(eventNotHandledErr)
        }
        let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
        let generation = manager.generation.withLock { $0 }
        DispatchQueue.main.async { [weak manager] in
            guard let manager, manager.generation.withLock({ $0 }) == generation else { return }
            manager.onAction?(action)
        }
        return noErr
    }
}

extension AppDelegate {
    func applicationDidBecomeActive(_ notification: Notification) {
        hotkeyManager.retryPendingRegistrations()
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
    private let resources = CarbonHotKeyResources()

    deinit { resources.tearDown() }

    func register() {
        guard hotKeyRef == nil else { return }
        if eventHandlerRef == nil {
            guard let handler = CarbonHotKeyBridge.installPressedHandler(callback: Self.carbonCallback, owner: self) else {
                return
            }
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
            resources.update(handler: eventHandlerRef, hotkeys: [ref])
        } else if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    func unregister() {
        resources.tearDown()
        hotKeyRef = nil
        eventHandlerRef = nil
    }

    private static let carbonCallback: EventHandlerUPP = { _, eventRef, userData in
        guard let userData,
              let hkID = CarbonHotKeyBridge.extractHotKeyID(from: eventRef),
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

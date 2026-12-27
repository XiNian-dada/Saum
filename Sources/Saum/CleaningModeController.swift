import AppKit
import ApplicationServices
import SaumCore
import SwiftUI

/// Architecture: Owns cleaning-mode windows, event capture, lock level, and unlock-state transitions.
/// Performance: Global hooks and the progress timer exist only while the mode is active or held.
/// Troubleshooting: Confirm AX permission, event-tap state, and screen observers before diagnosing lock gaps.
@MainActor
final class CleaningModeController {
    private(set) var isActive = false
    var onActiveChanged: ((Bool) -> Void)?
    private(set) var lockLevel = CleaningLockLevel.screenAndLocalLock
    private let overlay = CleaningModeOverlayState()
    private var machine = CleaningUnlockStateMachine()
    private var windows: [NSWindow] = []
    private var previousApp: NSRunningApplication?
    private var previousPresentation: NSApplication.PresentationOptions = []
    private var cursorHidden = false
    private var localMonitor: Any?
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var screenObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var progressTimer: Timer?
    private var fadeTask: Task<Void, Never>?
    private var lastHintTime: TimeInterval = 0

    static var hasAccessibilityPermission: Bool { AXIsProcessTrusted() }

    static func requestAccessibilityPermission() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func enter(language: AppLanguage, suppressPreferencesPersistence: Bool) {
        guard !suppressPreferencesPersistence, !isActive, !NSScreen.screens.isEmpty else { return }
        previousApp = NSWorkspace.shared.frontmostApplication
        if previousApp?.processIdentifier == ProcessInfo.processInfo.processIdentifier { previousApp = nil }
        previousPresentation = NSApp.presentationOptions
        machine.reset()
        overlay.language = language
        overlay.progress = 0
        overlay.isHolding = false
        overlay.isVisible = true
        isActive = true
        onActiveChanged?(true)
        installLocalMonitor()
        installEventTap()
        NSApp.activate()
        NSApp.presentationOptions = [
            .hideDock, .hideMenuBar, .disableProcessSwitching, .disableForceQuit,
            .disableHideApplication, .disableSessionTermination
        ]
        rebuildWindows()
        if !cursorHidden {
            NSCursor.hide()
            cursorHidden = true
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildWindows() }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.exit() }
        }
        lastHintTime = ProcessInfo.processInfo.systemUptime
        scheduleFade(after: 3.5)
    }

    func exit() {
        guard isActive else { return }
        isActive = false
        progressTimer?.invalidate()
        progressTimer = nil
        fadeTask?.cancel()
        fadeTask = nil
        if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: false) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let eventTap { CFMachPortInvalidate(eventTap) }
        tapSource = nil
        eventTap = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        screenObserver = nil
        sleepObserver = nil
        windows.forEach { $0.close() }
        windows.removeAll()
        NSApp.presentationOptions = previousPresentation
        if cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
        machine.reset()
        onActiveChanged?(false)
        previousApp?.activate()
        previousApp = nil
    }

    private func rebuildWindows() {
        guard isActive else { return }
        let oldWindows = windows
        let screens = NSScreen.screens.sorted { first, second in
            first == NSScreen.main
                ? second != NSScreen.main
                : second != NSScreen.main && first.frame.origin.y > second.frame.origin.y
        }
        windows = screens.enumerated().map { index, screen in
            let window = CleaningShieldWindow(
                contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isFirst = index == 0
            window.isReleasedWhenClosed = false
            window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            window.backgroundColor = .black
            window.isOpaque = true
            window.hasShadow = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.setFrame(screen.frame, display: false)
            let content = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            content.autoresizingMask = [.width, .height]
            let hosting = NSHostingView(rootView: CleaningModeOverlayView(state: overlay))
            hosting.frame = content.bounds
            hosting.autoresizingMask = [.width, .height]
            content.addSubview(hosting)
            window.contentView = content
            window.installExitHint(Self.exitHint(language: overlay.language))
            return window
        }
        windows.dropFirst().forEach { $0.orderFrontRegardless() }
        windows.first?.makeKeyAndOrderFront(nil)
        oldWindows.forEach { $0.close() }
        if windows.isEmpty { exit() }
    }

    private static func exitHint(language: AppLanguage) -> String {
        [
            L10n.string("cleaning.unlock_hint", language: language),
            L10n.string("cleaning.emergency_hint", language: language)
        ].joined(separator: "\n")
    }

    private func installLocalMonitor() {
        let mask: NSEvent.EventTypeMask = [
            .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown,
            .rightMouseUp, .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
            .otherMouseDragged, .mouseMoved, .scrollWheel, .pressure, .systemDefined,
            .gesture, .magnify, .swipe, .rotate, .beginGesture, .endGesture, .tabletPoint, .tabletProximity
        ]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let input = Self.input(for: event)
            let shouldSwallow = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isActive else { return false }
                self.consume(input)
                return true
            }
            return shouldSwallow ? nil : event
        }
    }

    private func installEventTap() {
        setLockLevel(.screenAndLocalLock)
        guard Self.hasAccessibilityPermission else { return }
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown,
            .rightMouseUp, .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
            .otherMouseDragged, .mouseMoved, .scrollWheel, .tabletPointer, .tabletProximity,
            CGEventType(rawValue: 14)!
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    MainActor.assumeIsolated {
                        let controller = Unmanaged<CleaningModeController>.fromOpaque(context).takeUnretainedValue()
                        if controller.isActive, let tap = controller.eventTap {
                            controller.enableEventTap(tap)
                        }
                    }
                    return Unmanaged.passUnretained(event)
                }
                let input = CleaningModeController.input(for: type, event: event)
                let shouldSwallow = MainActor.assumeIsolated { () -> Bool in
                    let controller = Unmanaged<CleaningModeController>.fromOpaque(context).takeUnretainedValue()
                    guard controller.isActive else { return false }
                    controller.consume(input)
                    return true
                }
                return shouldSwallow ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return
        }
        eventTap = tap
        tapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        enableEventTap(tap)
    }

    private func enableEventTap(_ tap: CFMachPort) {
        CGEvent.tapEnable(tap: tap, enable: true)
        setLockLevel(CGEvent.tapIsEnabled(tap: tap) ? .fullHardwareLock : .screenAndLocalLock)
    }

    private func setLockLevel(_ level: CleaningLockLevel) {
        guard lockLevel != level else { return }
        lockLevel = level
        overlay.lockLevel = level
    }

    nonisolated private static func input(for event: NSEvent) -> CleaningUnlockStateMachine.Input {
        switch event.type {
        case .keyDown:
            return .keyDown(
                keyCode: event.keyCode,
                isAutoRepeat: event.isARepeat,
                modifiers: modifiers(from: event.modifierFlags)
            )
        case .keyUp:
            return .keyUp(keyCode: event.keyCode)
        case .flagsChanged:
            return .modifiersChanged(modifiers(from: event.modifierFlags))
        case .systemDefined:
            return .otherKey
        default:
            return .pointer
        }
    }

    nonisolated private static func input(for type: CGEventType, event: CGEvent) -> CleaningUnlockStateMachine.Input {
        switch type {
        case .keyDown:
            return .keyDown(
                keyCode: UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode)),
                isAutoRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                modifiers: modifiers(from: event.flags)
            )
        case .keyUp:
            return .keyUp(keyCode: UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode)))
        case .flagsChanged:
            return .modifiersChanged(modifiers(from: event.flags))
        case CGEventType(rawValue: 14)!:
            return .otherKey
        default:
            return .pointer
        }
    }

    nonisolated private static func modifiers(from flags: NSEvent.ModifierFlags) -> CleaningUnlockStateMachine.Modifiers {
        var result: CleaningUnlockStateMachine.Modifiers = []
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.shift) { result.insert(.shift) }
        return result
    }

    nonisolated private static func modifiers(from flags: CGEventFlags) -> CleaningUnlockStateMachine.Modifiers {
        var result: CleaningUnlockStateMachine.Modifiers = []
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        return result
    }

    private func consume(_ input: CleaningUnlockStateMachine.Input) {
        guard isActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if machine.handle(input, at: now) == .unlocked {
            exit()
            return
        }
        overlay.progress = machine.progress(at: now)
        overlay.isHolding = machine.holdStartedAt != nil
        overlay.isVisible = true
        if overlay.isHolding {
            fadeTask?.cancel()
            fadeTask = nil
            if progressTimer == nil {
                let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateProgress() }
                }
                progressTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        } else {
            progressTimer?.invalidate()
            progressTimer = nil
            if now - lastHintTime >= 0.2 || fadeTask == nil {
                lastHintTime = now
                scheduleFade(after: 2.5)
            }
        }
    }

    private func updateProgress() {
        let now = ProcessInfo.processInfo.systemUptime
        if machine.tick(at: now) == .unlocked {
            exit()
        } else {
            overlay.progress = machine.progress(at: now)
        }
    }

    private func scheduleFade(after delay: TimeInterval) {
        fadeTask?.cancel()
        fadeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.isActive, !self.overlay.isHolding else { return }
            self.overlay.isVisible = false
            self.fadeTask = nil
        }
    }
}

private final class CleaningShieldWindow: NSWindow {
    var isFirst = false
    override var canBecomeKey: Bool { isFirst }
    override var canBecomeMain: Bool { isFirst }

    func installExitHint(_ text: String) {
        guard let contentView else { return }
        let label = NSTextField(labelWithString: text)
        label.alignment = .center
        label.textColor = NSColor(name: nil) { appearance in
            let highContrast = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            switch highContrast {
            case .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua: return .white
            default: return .white.withAlphaComponent(0.78)
            }
        }
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = 460
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: SaumSpace.section),
            label.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -SaumSpace.section),
            label.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, constant: -2 * SaumSpace.section),
            label.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -SaumSpace.section)
        ])
    }
}

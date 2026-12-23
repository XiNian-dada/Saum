import AppKit

extension MenuBarOverflowController {
    func installDismissalMonitors() {
        guard panel?.isVisible == true, dismissalLocalMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        dismissalLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return event }
            return self.dismissShelfIfNeeded(event) ? nil : event
        }
        // Benchmark input is injected locally. Clicks in other apps would dismiss its window mid-sample.
        guard !state.suppressPreferencesPersistence else { return }
        dismissalGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { _ = self?.dismissShelfIfNeeded(event) }
        }
    }

    func removeDismissalMonitors() {
        if let monitor = dismissalLocalMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = dismissalGlobalMonitor { NSEvent.removeMonitor(monitor) }
        dismissalLocalMonitor = nil
        dismissalGlobalMonitor = nil
    }

    private func dismissShelfIfNeeded(_ event: NSEvent) -> Bool {
        guard let panel, panel.isVisible, inlineMenu == nil, forwardingTask == nil, nativeInterfaceIsOpen == nil else { return false }
        if event.type == .keyDown {
            guard event.keyCode == 53 else { return false }
            close()
            return true
        }
        let point = NSEvent.mouseLocation
        guard !panel.frame.contains(point) else { return false }
        if let button = statusItem?.button, let window = button.window,
           window.convertToScreen(button.convert(button.bounds, to: nil)).contains(point) { return false }
        close()
        return false
    }
}

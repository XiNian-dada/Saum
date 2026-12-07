import AppKit
import SaumCore

extension AppDelegate {
    func installMainMenu() {
        guard let state = appState else { return }
        let language = state.language
        let main = NSMenu()
        for (titleKey, entries) in [
            ("app.title", [("footer.quit", "terminate:", "q", false)]),
            ("menu.file", [("menu.close", "performClose:", "w", false)]),
            ("menu.edit", [("menu.undo", "undo:", "z", false), ("menu.redo", "redo:", "z", true),
                           ("menu.cut", "cut:", "x", false), ("menu.copy", "copy:", "c", false),
                           ("menu.paste", "paste:", "v", false), ("menu.select_all", "selectAll:", "a", false)])
        ] {
            let parent = main.addItem(withTitle: L10n.string(titleKey, language: language), action: nil, keyEquivalent: "")
            let menu = NSMenu(title: parent.title)
            for (key, selector, equivalent, shifted) in entries {
                let item = menu.addItem(withTitle: L10n.string(key, language: language), action: NSSelectorFromString(selector), keyEquivalent: equivalent)
                item.keyEquivalentModifierMask = shifted ? [.command, .shift] : .command
                if key == "footer.quit" {
                    item.target = self
                    item.action = #selector(quickQuit)
                }
            }
            parent.submenu = menu
        }
        NSApp.mainMenu = main
    }

    func showStatusQuickMenu() {
        guard let state = appState, let button = statusItem?.button else { return }
        let language = state.language
        let menu = NSMenu()
        func add(_ key: String, _ selector: Selector, to parent: NSMenu? = nil, tag: Int = 0, checked: Bool = false) {
            let item = (parent ?? menu).addItem(withTitle: L10n.string(key, language: language), action: selector, keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.state = checked ? .on : .off
        }
        add("menu.capture_screenshot", #selector(quickCapture))
        add("clipboard.panel.title", #selector(quickClipboard))
        menu.addItem(.separator())
        let awake = NSMenu(title: L10n.string("keep_awake.title", language: language))
        add("quick.awake.off", #selector(quickAwake(_:)), to: awake, tag: -1, checked: state.keepAwakeState == nil)
        for (key, seconds) in [("keep_awake.preset.30m", 1800), ("keep_awake.preset.1h", 3600),
                               ("keep_awake.preset.2h", 7200), ("keep_awake.preset.indefinite", 0)] {
            add(key, #selector(quickAwake(_:)), to: awake, tag: seconds)
        }
        menu.addItem(withTitle: awake.title, action: nil, keyEquivalent: "").submenu = awake
        if state.helperIsReady {
            add("quick.charge_limit", #selector(quickChargeLimit), checked: state.prefs.chargeLimitEnabled)
        }
        if NSScreen.screens.contains(where: { $0.safeAreaInsets.top > 0 }) {
            add("quick.notch", #selector(quickNotch), checked: state.prefs.notchIslandEnabled)
        }
        menu.addItem(.separator())
        add("quick.dashboard", #selector(quickDashboard))
        add("quick.settings", #selector(quickSettings))
        menu.addItem(.separator())
        add("footer.quit", #selector(quickQuit))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
    }

    @objc private func quickCapture() { triggerScreenshotCapture() }
    @objc private func quickClipboard() { toggleClipboardPanel() }
    @objc private func quickAwake(_ sender: NSMenuItem) {
        if sender.tag < 0 {
            appState?.stopKeepAwake()
        } else if sender.tag == 0 {
            appState?.startKeepAwakeIndefinitely()
        } else {
            appState?.startKeepAwake(duration: TimeInterval(sender.tag))
        }
    }
    @objc private func quickChargeLimit() {
        guard let state = appState else { return }
        state.setChargeLimitEnabled(!state.prefs.chargeLimitEnabled)
    }
    @objc private func quickNotch() {
        appState?.prefs.notchIslandEnabled.toggle()
        notchIslandController?.syncEnabledState()
    }
    @objc private func quickDashboard() { openPopoverProgrammatically(activateApp: true) }
    @objc private func quickSettings() { appState?.openSettings() }
    @objc private func quickQuit() { appState?.requestQuit() }
}

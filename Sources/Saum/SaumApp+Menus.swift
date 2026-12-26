import AppKit
import SaumCore

extension AppDelegate {
    func showOverflowBar(takingKeyboardFocus: Bool = false, asSettingsPreview: Bool = false) {
        guard let overflowController else { return }
        reopenAfterMenuBarLayout = false
        if popover?.isShown == true { popover?.close() }
        if appState?.isYieldingMenuBarSpace == true || isBarrierTemporarilyUnfolded {
            setYieldMenuBarSpace(false, scheduleAutoRestore: false)
        }
        overflowController.show(takingKeyboardFocus: takingKeyboardFocus, asSettingsPreview: asSettingsPreview)
    }

    var isStatusPanelShown: Bool {
        isPopoverVisible || overflowController?.isShown == true
    }

    var isPopoverVisible: Bool {
        popover?.isShown == true && popover?.contentViewController?.viewIfLoaded?.window?.isVisible == true
    }

    func syncStatusHighlight() {
        statusItem?.button?.highlight(isStatusPanelShown)
        // AppKit finishes tracking the status button after dispatching its action.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.statusItem?.button?.highlight(self.isStatusPanelShown)
        }
    }

    func installMainMenu() {
        guard let state = appState else { return }
        let language = state.language
        let main = NSMenu()
        for (titleKey, entries) in [
            ("app.title", [("menu.settings", "quickSettings", ",", false), ("footer.quit", "terminate:", "q", false)]),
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
                if key == "menu.settings" { item.target = self }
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
        func add(
            _ key: String,
            _ selector: Selector,
            to parent: NSMenu? = nil,
            tag: Int = 0,
            checked: Bool = false,
            keyEquivalent: String = "",
            modifiers: NSEvent.ModifierFlags = .command
        ) {
            let item = (parent ?? menu).addItem(
                withTitle: L10n.string(key, language: language),
                action: selector,
                keyEquivalent: keyEquivalent
            )
            if !keyEquivalent.isEmpty {
                item.keyEquivalentModifierMask = modifiers
            }
            item.target = self
            item.tag = tag
            item.state = checked ? .on : .off
        }
        let captureShortcut = state.prefs.hotkeyCaptureScreenshot
            ? Self.menuShortcut(for: state.prefs.effectiveHotkeyBinding(for: .captureScreenshot))
            : nil
        add(
            "menu.capture_screenshot",
            #selector(quickCapture),
            keyEquivalent: captureShortcut?.0 ?? "",
            modifiers: captureShortcut?.1 ?? .command
        )
        let clipboardShortcut = state.prefs.hotkeyToggleClipboard
            ? Self.menuShortcut(for: state.prefs.effectiveHotkeyBinding(for: .toggleClipboardHistory))
            : nil
        add(
            "clipboard.panel.title",
            #selector(quickClipboard),
            keyEquivalent: clipboardShortcut?.0 ?? "",
            modifiers: clipboardShortcut?.1 ?? .command
        )
        menu.addItem(.separator())
        add("memory.reclaim.menu_item", #selector(quickMemoryReclaim))
        let cleaningShortcut = state.prefs.globalHotkeysEnabled && state.prefs.hotkeyToggleCleaningMode
            ? Self.menuShortcut(for: state.prefs.effectiveHotkeyBinding(for: .toggleCleaningMode)) : nil
        add("cleaning.title", #selector(toggleCleaningMode), keyEquivalent: cleaningShortcut?.0 ?? "",
            modifiers: cleaningShortcut?.1 ?? .command)
        let awake = NSMenu(title: L10n.string("keep_awake.title", language: language))
        add("quick.awake.off", #selector(quickAwake(_:)), to: awake, tag: -1, checked: state.keepAwakeState == nil)
        let presets: [(String, Int, TimeInterval)] = [
            ("keep_awake.preset.30m", 1800, 1800), ("keep_awake.preset.1h", 3600, 3600),
            ("keep_awake.preset.2h", 7200, 7200), ("keep_awake.preset.indefinite", 0, 0)
        ]
        for (key, tag, duration) in presets {
            let isChecked: Bool
            switch state.keepAwakeState?.mode {
            case .timed(let activeDuration, _, _): isChecked = duration > 0 && activeDuration == duration
            case .indefinite: isChecked = duration == 0
            case .untilProcessExits, nil: isChecked = false
            }
            add(key, #selector(quickAwake(_:)), to: awake, tag: tag,
                checked: isChecked)
        }
        menu.addItem(withTitle: awake.title, action: nil, keyEquivalent: "").submenu = awake
        add("quick.charge_limit", #selector(quickChargeLimit), checked: state.prefs.chargeLimitEnabled)
        menu.items.last?.isEnabled = state.helperIsReady
        if NSScreen.screens.contains(where: { $0.safeAreaInsets.top > 0 }) {
            add("quick.notch", #selector(quickNotch), checked: state.prefs.notchIslandEnabled)
        }
        menu.addItem(.separator())
        let dashboardShortcut = state.prefs.hotkeyTogglePopover
            ? Self.menuShortcut(for: state.prefs.effectiveHotkeyBinding(for: .togglePopover))
            : nil
        add(
            "quick.dashboard",
            #selector(quickDashboard),
            keyEquivalent: dashboardShortcut?.0 ?? "",
            modifiers: dashboardShortcut?.1 ?? .command
        )
        add("quick.settings", #selector(quickSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        add("footer.quit", #selector(quickQuit), keyEquivalent: "q")
        button.highlight(true)
        let popupY = button.isFlipped ? button.bounds.maxY + 4 : button.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: popupY), in: button)
        button.highlight(isStatusPanelShown)
    }

    private static func menuShortcut(for binding: CustomHotkeyBinding) -> (String, NSEvent.ModifierFlags)? {
        guard binding.isValid else { return nil }
        let badge = binding.shortcutBadge
        let keyPart = badge.replacingOccurrences(of: "⌃", with: "")
            .replacingOccurrences(of: "⌥", with: "")
            .replacingOccurrences(of: "⇧", with: "")
            .replacingOccurrences(of: "⌘", with: "")
        let normalizedKey = keyPart == "−" ? "-" : keyPart
        guard normalizedKey.count == 1, normalizedKey.first?.isASCII == true else { return nil }
        var modifiers: NSEvent.ModifierFlags = []
        if binding.carbonModifiers & 256 != 0 { modifiers.insert(.command) }
        if binding.carbonModifiers & 512 != 0 { modifiers.insert(.shift) }
        if binding.carbonModifiers & 2048 != 0 { modifiers.insert(.option) }
        if binding.carbonModifiers & 4096 != 0 { modifiers.insert(.control) }
        return (normalizedKey.lowercased(), modifiers)
    }

    @objc private func quickCapture() { triggerScreenshotCapture() }
    @objc private func quickClipboard() { toggleClipboardPanel() }
    @objc private func quickMemoryReclaim() {
        let priorFrontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        openPopoverProgrammatically(activateApp: true)
        appState?.openMemoryReclaim(excludingFrontmostPID: priorFrontmostPID)
    }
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
        let change = ManualHardwareChange.chargeLimit(enabled: !state.prefs.chargeLimitEnabled)
        let alert = NSAlert()
        alert.messageText = state.t(change.confirmationTitleKey)
        alert.informativeText = state.t(change.confirmationMessageKey)
        alert.addButton(withTitle: state.t(change.confirmationActionTitleKey))
        alert.addButton(withTitle: state.t("common.cancel"))
        let confirmed = alert.runModal() == .alertFirstButtonReturn
        change.performIfConfirmed(confirmed) { request in
            guard case .chargeLimit(let enabled) = request else { return }
            state.setChargeLimitEnabled(enabled)
        }
    }
    @objc private func quickNotch() {
        appState?.prefs.notchIslandEnabled.toggle()
        notchIslandController?.syncEnabledState()
    }
    @objc private func quickDashboard() { openPopoverProgrammatically(activateApp: true) }
    @objc private func quickSettings() { appState?.openSettings() }

    /// Central quit coordinator used by the main menu, quick menu, and AppState footer action.
    /// A closed popover gets an independent modal guard so transient hardware state cannot be
    /// bypassed by quitting from the menu bar.
    func requestQuit() {
        guard let state = appState else {
            NSApp.terminate(nil)
            return
        }
        guard state.hasManualFans || state.hasActiveBatteryOverride || state.batteryActionIsError else {
            NSApp.terminate(nil)
            return
        }
        if isPopoverVisible {
            state.showQuitFanGuard = true
            return
        }

        let titleKey: String
        if state.hasManualFans && state.hasActiveBatteryOverride {
            titleKey = "quit_guard.both_title"
        } else if state.hasActiveBatteryOverride || state.batteryActionIsError {
            titleKey = "quit_guard.battery_title"
        } else {
            titleKey = "quit_guard.title"
        }
        let alert = NSAlert()
        alert.messageText = state.t(titleKey)
        alert.addButton(withTitle: state.t("quit_guard.restore_safe"))
        alert.addButton(withTitle: state.t("quit_guard.keep_and_quit"))
        alert.addButton(withTitle: state.t("quit_guard.cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            state.restoreSafeOverridesAndQuit()
        case .alertSecondButtonReturn:
            state.quitKeepingOverrides()
        default:
            break
        }
    }

    @objc private func quickQuit() { requestQuit() }
}

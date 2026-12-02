import AppKit
import SwiftUI
import SaumCore

extension NotchIslandController {
    func presentPowerChangeHUD(connected: Bool, percent: Int) {
        guard isSurfaceActive, model.phase != .audioConnection, model.phase != .expanded, model.phase != .nowPlaying,
              model.phase != .notificationStack, !model.isPersistentSchedulePeek else { return }
        if model.phase == .systemEvent, case .timerComplete = model.systemEvent { return }
        hudDismissTask?.cancel()

        let hud = NotchFocusHUD(
            id: UUID(),
            symbolName: connected ? "bolt.fill" : "battery.75percent",
            tint: connected ? Color(red: 0.28, green: 0.88, blue: 0.48) : Color(red: 1.0, green: 0.68, blue: 0.24),
            title: appState.t(connected ? "notch.power.connected" : "notch.power.battery"),
            subtitle: "\(percent)%",
            motionKind: connected ? .powerConnected : .powerDisconnected
        )
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : Self.hudSpring) {
            model.previewEvent = nil
            model.isPersistentSchedulePeek = false
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.focusHUD = hud
            model.phase = .focusHUD
        }
        syncPanelMousePassThrough()

        let hudID = hud.id
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled, let self, self.model.focusHUD?.id == hudID else { return }
            if self.model.phase == .focusHUD {
                self.collapse()
            }
        }
    }

    func presentFocusHUD(for focus: FocusModeState) {
        guard isSurfaceActive, model.phase != .audioConnection, model.phase != .expanded, model.phase != .nowPlaying,
              model.phase != .notificationStack, !model.isPersistentSchedulePeek else { return }
        if model.phase == .systemEvent, case .timerComplete = model.systemEvent { return }
        hudDismissTask?.cancel()

        let hud = NotchFocusHUD(
            id: UUID(),
            symbolName: focus.isActive ? focus.symbolName : "moon.zzz",
            tint: focus.isActive ? Self.color(for: focus.tint) : .secondary,
            title: focus.isActive ? focus.displayName : appState.t("notch.focus.off_title"),
            subtitle: appState.t(focus.isActive ? "notch.hud.enabled" : "notch.hud.disabled"),
            motionKind: focus.isActive ? .focusOn : .focusOff
        )
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : Self.hudSpring) {
            model.previewEvent = nil
            model.isPersistentSchedulePeek = false
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.focusHUD = hud
            model.phase = .focusHUD
        }
        syncPanelMousePassThrough()

        let hudID = hud.id
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled, let self, self.model.focusHUD?.id == hudID else { return }
            if self.model.phase == .focusHUD {
                self.collapse()
            }
        }
    }

    func presentSchedulePeek(for event: CalendarEventSummary, now: Date, persistent: Bool) {
        guard isSurfaceActive, model.phase != .expanded, model.phase != .nowPlaying else { return }

        // If the exact same persistent 3-minute countdown strip is already visible, update silently without re-animating.
        if persistent && model.phase == .schedulePeek && model.isPersistentSchedulePeek && model.previewEvent?.id == event.id {
            model.clockTick = now
            model.previewEvent = event
            startPersistentCountdownTicker(for: event)
            return
        }

        hudDismissTask?.cancel()
        hudDismissTask = nil
        restingClearanceRefreshTask?.cancel()
        restingClearanceRefreshTask = nil
        countdownTickTask?.cancel()
        countdownTickTask = nil

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : Self.hudSpring) {
            model.clockTick = now
            model.audioNotice = nil
            model.audioCardSessionID = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.usbNotice = nil
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.focusHUD = nil
            model.previewEvent = event
            model.isPersistentSchedulePeek = persistent
            model.phase = .schedulePeek
        }
        syncPanelMousePassThrough()

        if persistent {
            startPersistentCountdownTicker(for: event)
        } else {
            schedulePreviewAutoDismiss(afterSeconds: 6.5)
        }
    }

    /// Runs a lightweight 1Hz tick ONLY while the continuous final-3-minute sub-notch banner is on screen,
    /// driving smooth native rolling `m:ss` digits and collapsing cleanly the moment the event begins.
    func startPersistentCountdownTicker(for event: CalendarEventSummary) {
        countdownTickTask?.cancel()
        let eventID = event.id
        let startDate = event.startDate
        countdownTickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled,
                      let self,
                      self.isSurfaceActive,
                      self.model.phase == .schedulePeek,
                      self.model.isPersistentSchedulePeek,
                      self.model.previewEvent?.id == eventID else {
                    return
                }
                let tickNow = Date()
                self.model.clockTick = tickNow
                if tickNow >= startDate {
                    self.collapse()
                    if !self.isPreviewSurface { self.calendarMonitor.refreshIfAuthorized() }
                    return
                }
            }
        }
    }

    func schedulePreviewAutoDismiss(afterSeconds seconds: Double) {
        hudDismissTask?.cancel()
        let eventID = model.previewEvent?.id
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled,
                  let self,
                  self.model.phase == .schedulePeek,
                  !self.model.isPersistentSchedulePeek,
                  self.model.previewEvent?.id == eventID else { return }
            if !self.isPointerInsideIsland {
                self.collapse()
            }
        }
    }

    func updateScheduleDigest(from events: [CalendarEventSummary]) {
        guard isSurfaceActive, appState.prefs.notchShowCalendar else {
            model.scheduleDigest = .empty
            model.dayAgendas = []
            model.selectedDayOffset = 0
            model.visibleEventCount = 0
            if model.phase == .schedulePeek {
                collapse()
            }
            syncCountdownHintAndScheduleTick()
            syncPanelMousePassThrough()
            return
        }
        let now = Date()
        model.clockTick = now
        let agendas = NotchSchedulePlanner.buildDayAgendas(from: events, now: now)
        let digest = NotchSchedulePlanner.evaluate(
            events: events,
            now: now,
            imminentLeadMinutes: 15,
            reminderLeadMinutes: 10,
            alreadyRemindedIDs: remindedEventIDs,
            dismissedCountdownEventIDs: dismissedCountdownEventIDs
        )

        let prevHasUrgent = model.hasScheduleBadge
        let nextHasUrgent = (digest.urgentEvent != nil)
        if prevHasUrgent != nextHasUrgent {
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.hudSpring) {
                model.scheduleDigest = digest
                model.dayAgendas = agendas
            }
        } else {
            model.scheduleDigest = digest
            model.dayAgendas = agendas
        }
        model.visibleEventCount = min(2, digest.displayEvents.count)
        calendarMonitor.scheduleExactWake(at: digest.nextWakeDate)
        syncCountdownHintAndScheduleTick()
        syncPanelMousePassThrough()

        // 1. Continuous final-3-minute pre-start countdown strip owns `.schedulePeek` until event start or dismissal.
        if let countdownEvent = digest.continuousCountdownEvent {
            presentSchedulePeek(for: countdownEvent, now: now, persistent: true)
            return
        }

        // If the final 3-minute countdown window just ended (event started / rescheduled), tuck back up smoothly.
        if model.phase == .schedulePeek && model.isPersistentSchedulePeek {
            collapse()
        }

        // 2. Discrete pre-start milestones (1h / 30m / 15m / 10m / 5m) and synced iCalendar EKAlarms.
        if let due = digest.dueReminder {
            remindedEventIDs.insert(due.triggerKey)
            if remindedEventIDs.count > 96 {
                remindedEventIDs.removeFirst()
            }
            presentSchedulePeek(for: due.event, now: now, persistent: false)
        }
    }

    func installDismissMonitors() {
        removeDismissMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let mouse = NSEvent.mouseLocation
                if !self.isPointInsideIsland(mouse, currentlyInside: false) {
                    self.collapse(userInitiated: true)
                }
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Escape
                self.collapse(userInitiated: true)
                return nil
            }
            if self.model.phase == .dropShelf && !self.dropShelfPasteHotkey.isRegistered {
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if mods == .command && event.keyCode == 9 { // ⌘V
                    self.pasteFromClipboardToDropShelf()
                    return nil
                }
            }
            if self.model.phase == .expanded && self.appState.prefs.notchShowCalendar {
                if event.keyCode == 123 { // Left arrow -> previous day
                    self.stepDay(by: -1)
                    return nil
                }
                if event.keyCode == 124 { // Right arrow -> next day
                    self.stepDay(by: 1)
                    return nil
                }
            }
            return event
        }
        if model.phase == .dropShelf && !isPreviewSurface && !appState.suppressPreferencesPersistence {
            dropShelfPasteHotkey.onPaste = { [weak self] in
                guard let self, self.isSurfaceActive, self.model.phase == .dropShelf else { return }
                self.pasteFromClipboardToDropShelf()
            }
            dropShelfPasteHotkey.register()
            workspaceActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let activatedPID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated {
                    guard let self, self.model.phase == .dropShelf else { return }
                    if activatedPID != getpid() {
                        self.collapse(userInitiated: true)
                    }
                }
            }
        }
    }

    func removeDismissMonitors() {
        dropShelfPasteHotkey.unregister()
        dropShelfPasteHotkey.onPaste = nil
        if let obs = workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceActivationObserver = nil
        }
        dropShelfStatusTask?.cancel()
        dropShelfStatusTask = nil
        model.dropShelfStatusMessage = nil
        if let g = globalClickMonitor {
            NSEvent.removeMonitor(g)
            globalClickMonitor = nil
        }
        if let k = localKeyMonitor {
            NSEvent.removeMonitor(k)
            localKeyMonitor = nil
        }
    }

    // MARK: - Vertically Expanding Notification Stack (Burst-Accelerated Expiration & Hover Pause)

    func handleIncomingNotification(
        _ item: NotchNotificationItem,
        icon: NSImage?,
        axBanner: AXUIElement?,
        bypassMuteAndMode: Bool = false
    ) {
        guard isSurfaceActive else { return }
        if !bypassMuteAndMode {
            guard appState.prefs.notchNotificationMode != .off else { return }
            if appState.prefs.notchNotificationMuteInFocus && model.focusState.isActive {
                return
            }
            if !appState.prefs.notchNotificationIncludeMirroredDevices && item.isMirroredFromPhone {
                return
            }
        }
        // Respect active manual inspection (`.expanded`, `.nowPlaying`) and pinned final-3-minute countdowns.
        guard model.phase != .expanded, model.phase != .nowPlaying, !model.isPersistentSchedulePeek else { return }

        let now = Date()
        guard notificationQueue.enqueue(item, now: now) else { return }

        // enqueue also prunes expired entries when several arrivals share a run-loop turn.
        let liveIDs = Set(notificationQueue.items.map(\.id))
        notificationIcons = notificationIcons.filter { liveIDs.contains($0.key) }
        axBannerByNotificationID = axBannerByNotificationID.filter { liveIDs.contains($0.key) }
        if let icon {
            notificationIcons[item.id] = icon
        }
        if let axBanner {
            axBannerByNotificationID[item.id] = axBanner
        }

        if item.severity == .critical || !showingPeripheralNotice {
            revealNotificationStack()
        } else {
            scheduleNotificationsAfterPeripheral()
        }
    }

    func scheduleNotificationsAfterPeripheral() {
        let phase = model.phase
        let shownAt = phase == .audioConnection ? audioShownAt : usbShownAt
        guard !notificationQueue.isEmpty, let shownAt else { return }
        let earliest = shownAt.advanced(by: .milliseconds(1250))
        delayedNotificationTask?.cancel()
        if ContinuousClock.now >= earliest {
            revealNotificationStack()
        } else {
            delayedNotificationTask = Task { [weak self] in
                try? await Task.sleep(until: earliest, clock: .continuous)
                guard !Task.isCancelled, let self, isSurfaceActive, model.phase == phase, !notificationQueue.isEmpty else { return }
                revealNotificationStack()
            }
        }
    }

    func revealNotificationStack() {
        delayedNotificationTask?.cancel()
        hudDismissTask?.cancel()
        hudDismissTask = nil
        restingClearanceRefreshTask?.cancel()
        restingClearanceRefreshTask = nil
        model.hideNotificationPreview = appState.prefs.notchNotificationHidePreview
        model.notificationPrivacyMode = appState.prefs.notchNotificationPrivacyMode

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.hudSpring) {
            model.focusHUD = nil
            model.audioNotice = nil
            model.audioCardSessionID = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.usbNotice = nil
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.previewEvent = nil
            model.visibleNotifications = visibleNotificationRows()
            model.notificationOverflowCount = notificationQueue.overflowCount
            model.phase = .notificationStack
        }
        syncPanelMousePassThrough()
        if isPointerInsideIsland {
            pauseNotificationExpirationForHover()
        } else {
            scheduleNextNotificationExpiration()
        }
    }

    func scheduleNextNotificationExpiration() {
        notificationExpiryTask?.cancel()
        notificationExpiryTask = nil

        guard let nextExpiry = notificationQueue.nextExpirationDate else { return }
        let delay = max(0.04, nextExpiry.timeIntervalSinceNow)
        notificationExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.isSurfaceActive else { return }
            let removed = self.notificationQueue.pruneExpired(now: Date())
            for id in removed {
                self.notificationIcons.removeValue(forKey: id)
                self.axBannerByNotificationID.removeValue(forKey: id)
            }
            if self.notificationQueue.isEmpty {
                if self.model.phase == .notificationStack {
                    self.collapse(userInitiated: false)
                }
            } else {
                let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(rm ? .easeOut(duration: 0.14) : Self.hudSpring) {
                    self.model.visibleNotifications = self.visibleNotificationRows()
                    self.model.notificationOverflowCount = self.notificationQueue.overflowCount
                }
                self.syncPanelMousePassThrough()
                self.scheduleNextNotificationExpiration()
            }
        }
    }

    func pauseNotificationExpirationForHover() {
        notificationExpiryTask?.cancel()
        notificationExpiryTask = nil
        notificationQueue.pauseForHover(at: Date())
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.24, bounce: 0.06)) {
            model.isNotificationStackHovered = true
        }
    }

    func resumeNotificationExpirationAfterHover() {
        notificationQueue.resumeAfterHoverExit(at: Date())
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.24, bounce: 0.06)) {
            model.isNotificationStackHovered = false
        }
        scheduleNextNotificationExpiration()
    }

    func openNotificationItem(_ item: NotchNotificationItem) {
        let axBanner = axBannerByNotificationID[item.id]
        dismissNotificationItem(id: item.id)
        if item.source == .saum {
            onOpenMainPopover?()
        } else {
            NotchNotificationMonitor.activateNotification(item, axBanner: axBanner)
        }
    }

    func dismissNotificationItem(id: String) {
        _ = notificationQueue.dismiss(id: id)
        notificationIcons.removeValue(forKey: id)
        axBannerByNotificationID.removeValue(forKey: id)

        if notificationQueue.isEmpty {
            collapse(userInitiated: true)
            return
        }
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.hudSpring) {
            model.visibleNotifications = visibleNotificationRows()
            model.notificationOverflowCount = notificationQueue.overflowCount
        }
        syncPanelMousePassThrough()
        if !notificationQueue.isPausedForHover {
            scheduleNextNotificationExpiration()
        }
    }

    func dismissAllNotifications(userInitiated: Bool) {
        notificationExpiryTask?.cancel()
        notificationExpiryTask = nil
        notificationQueue.clearAll()
        axBannerByNotificationID.removeAll(keepingCapacity: false)
        notificationIcons.removeAll(keepingCapacity: false)
        if model.phase == .notificationStack {
            collapse(userInitiated: userInitiated)
        } else {
            model.visibleNotifications = []
            model.notificationOverflowCount = 0
            model.isNotificationStackHovered = false
        }
    }

    func cancelPendingTimers() {
        if isPreviewSurface { settingsPreviewTask?.cancel(); settingsPreviewTask = nil }
        usbUpdateTask?.cancel()
        delayedNotificationTask?.cancel()
        hoverEnterTask?.cancel()
        hoverEnterTask = nil
        hoverAutoExpandTask?.cancel()
        hoverAutoExpandTask = nil
        hoverLeaveTask?.cancel()
        hoverLeaveTask = nil
        hudDismissTask?.cancel()
        hudDismissTask = nil
        restingClearanceRefreshTask?.cancel()
        restingClearanceRefreshTask = nil
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = nil
        notificationExpiryTask?.cancel()
        notificationExpiryTask = nil
        countdownTickTask?.cancel()
        countdownTickTask = nil
        nowPlayingTickTask?.cancel()
        nowPlayingTickTask = nil
        volumePreviewTask?.cancel()
        volumePreviewTask = nil
    }

    static func color(for token: FocusTintToken) -> Color {
        switch token {
        case .indigo: return Color(red: 0.48, green: 0.52, blue: 1.0)
        case .blue: return Color(red: 0.34, green: 0.68, blue: 1.0)
        case .purple: return Color(red: 0.74, green: 0.50, blue: 1.0)
        case .teal: return Color(red: 0.30, green: 0.84, blue: 0.86)
        case .green: return Color(red: 0.30, green: 0.88, blue: 0.50)
        case .orange: return Color(red: 1.0, green: 0.66, blue: 0.24)
        }
    }
}

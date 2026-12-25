import AppKit
import SwiftUI
import SaumCore

extension NotchIslandController {
    // MARK: - Pointer Tracking (Top-Bezel Safe, Zero Jitter, Zero Menu Bar Interference)

    func installPointerMonitors() {
        removePointerMonitors()
        guard appState.motionBindings == nil else { return }
        dragPasteboardChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
        // NSEvent global monitors always invoke on the main thread. assumeIsolated avoids 120Hz Task heap churn.
        // CoreDrag can suppress tracking-area transitions during an external file drag.
        globalMouseDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.evaluatePointerLocation(isDragging: true)
            }
        }
        if let container = panel?.contentView as? NotchDropHostingContainerView {
            container.onPointerBoundary = { [weak self] in self?.syncPointerTracking() }
        }
        localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            if event.type == .leftMouseDragged, let self, self.model.phase == .nowPlaying,
               let panel = self.panel, event.window === panel { return event }
            self?.evaluatePointerLocation(isDragging: event.type == .leftMouseDragged)
            self?.syncPointerTracking(evaluatePointer: false)
            return event
        }
        // Fallback for clicks pinned at the absolute top bezel row (y == screen.maxY) if WindowServer routes to menu bar.
        globalNotchClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isSurfaceActive else { return }
                self.dragPasteboardChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
                switch self.model.phase {
                case .collapsed, .hoverPeek, .focusHUD, .volumeHUD:
                    let mouse = NSEvent.mouseLocation
                    guard mouse.y >= self.cachedPanelTopY - Self.canvasHeight - 24 else { return }
                    if self.isPointInsideIsland(mouse, currentlyInside: self.isPointerInsideIsland) {
                        self.handleDirectNotchTap()
                    }
                case .downloadProgress, .schedulePeek, .notificationStack, .expanded, .dropShelf, .nowPlaying, .mirror,
                     .usbConnection, .audioConnection, .airPodsShowcase, .weatherGreeting, .systemEvent:
                    break
                }
            }
        }
        globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleGlobalDragReleased()
            }
        }
        localMouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            self?.handleGlobalDragReleased()
            return event
        }
        // Zero-permission Caps Lock modifier flag observer (instant ear HUD + green left-ear glyph matching keyboard LED).
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleModifierFlagsChanged(event.modifierFlags)
            }
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleModifierFlagsChanged(event.modifierFlags)
            return event
        }
    }

    // AppKit delivers boundary events even while the transparent panel passes clicks through.
    // Only subscribe to other apps' mouse moves while the pointer is over our canvas.
    func syncPointerTracking(evaluatePointer: Bool = true) {
        let mouse = NSEvent.mouseLocation
        let visible = isSurfaceActive && !isSuppressedForCleaningMode && settingsPreview == nil
            && panel?.isVisible == true && localMouseMoveMonitor != nil
        let inside = visible && abs(mouse.x - cachedPanelMidX) <= Self.canvasWidth * 0.5
            && mouse.y >= cachedPanelTopY - Self.canvasHeight && mouse.y <= cachedPanelTopY + 16
            && !cachedOtherScreenFrames.contains { $0.contains(mouse) }
        if inside && globalMouseMoveMonitor == nil {
            globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.evaluatePointerLocation()
                    self.syncPointerTracking(evaluatePointer: false)
                }
            }
        } else if !inside, let monitor = globalMouseMoveMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMoveMonitor = nil
        }
        if evaluatePointer, visible { evaluatePointerLocation(isDragging: NSEvent.pressedMouseButtons & 1 != 0) }
    }

    func removePointerMonitors() {
        pointerApproach = IslandPointerApproach()
        (panel?.contentView as? NotchDropHostingContainerView)?.onPointerBoundary = nil
        if let monitor = globalMouseMoveMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMoveMonitor = nil
        }
        if let monitor = globalMouseDragMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseDragMonitor = nil
        }
        if let l = localMouseMoveMonitor {
            NSEvent.removeMonitor(l)
            localMouseMoveMonitor = nil
        }
        if let c = globalNotchClickMonitor {
            NSEvent.removeMonitor(c)
            globalNotchClickMonitor = nil
        }
        if let gUp = globalMouseUpMonitor {
            NSEvent.removeMonitor(gUp)
            globalMouseUpMonitor = nil
        }
        if let lUp = localMouseUpMonitor {
            NSEvent.removeMonitor(lUp)
            localMouseUpMonitor = nil
        }
        dropReleaseCleanupTask?.cancel()
        dropReleaseCleanupTask = nil
        if let gf = globalFlagsMonitor {
            NSEvent.removeMonitor(gf)
            globalFlagsMonitor = nil
        }
        if let lf = localFlagsMonitor {
            NSEvent.removeMonitor(lf)
            localFlagsMonitor = nil
        }
    }

    func handleModifierFlagsChanged(_ flags: NSEvent.ModifierFlags) {
        guard isSurfaceActive else { return }
        let isCapsOn = flags.contains(.capsLock)
        guard lastObservedCapsLock != isCapsOn else { return }
        lastObservedCapsLock = isCapsOn
        withAnimation(notchAnimation(SaumMotion.Notch.hud)) {
            model.isCapsLockActive = isCapsOn
        }
        syncPanelMousePassThrough()
        presentCapsLockHUD(enabled: isCapsOn)
    }

    func presentCapsLockHUD(enabled: Bool) {
        let hud = NotchFocusHUD(
            id: UUID(),
            symbolName: enabled ? "capslock.fill" : "capslock",
            tint: enabled ? SaumPalette.normal : .secondary,
            title: appState.t("notch.capslock.title"),
            subtitle: appState.t(enabled ? "notch.hud.enabled" : "notch.hud.disabled"),
            motionKind: enabled ? .capsOn : .capsOff
        )
        presentFocusStyleHUD(hud, duration: .milliseconds(enabled ? 1400 : 1200))
    }

    /// Evaluates hit geometry with +16pt top overhang (guarded by `cachedOtherScreenFrames` for stacked multi-display setups).
    func isPointInsideIsland(_ point: CGPoint, currentlyInside: Bool) -> Bool {
        guard isSurfaceActive, settingsPreview == nil, panel?.isVisible == true else { return false }
        let centerX = cachedPanelMidX + model.currentHorizontalOffset
        if model.isResting, point.y >= cachedPanelTopY - model.notchHeight,
           abs(point.x - centerX) > model.notchWidth / 2 + model.restingSideClearance {
            return false
        }
        return NotchSchedulePlanner.isPointerInsideIsland(
            point: point,
            panelMidX: centerX,
            panelTopY: cachedPanelTopY,
            islandWidth: model.currentWidth,
            islandHeight: model.currentHeight,
            currentlyInside: currentlyInside,
            isCollapsed: model.phase == .collapsed,
            otherScreenFrames: cachedOtherScreenFrames
        )
    }

    func isLiveExternalFileDrag() -> Bool {
        guard !NotchDropShelfOutgoingDragState.isDraggingOut else { return false }
        let pb = NSPasteboard(name: .drag)
        let cc = pb.changeCount
        // A real OS file drag always mutates `NSPasteboard(name: .drag)` after mouse-down.
        // moving a window title bar or selecting text leaves `changeCount` unchanged and never false-triggers.
        guard cc != dragPasteboardChangeCountAtMouseDown else { return false }
        if cc == cachedDragPasteboardChangeCount {
            return cachedDragHasFileURL
        }
        cachedDragPasteboardChangeCount = cc
        let types = pb.types ?? []
        cachedDragHasFileURL = types.contains(.fileURL)
            || types.contains(NSPasteboard.PasteboardType("public.file-url"))
            || types.contains(NSPasteboard.PasteboardType("NSFilenamesPboardType"))
        return cachedDragHasFileURL
    }

    func handleGlobalDragReleased() {
        dragPasteboardChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
        if model.phase == .nowPlaying { evaluatePointerLocation() }
        guard isSurfaceActive, model.phase == .dropShelf else { return }
        // Give AppKit's `performDragOperation` a brief beat to deliver dropped files before cleaning up an empty shelf.
        dropReleaseCleanupTask?.cancel()
        dropReleaseCleanupTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .dropShelf else { return }
            self.sensorDropTargeted = false
            self.panelDropTargeted = false
            if self.model.isDropTargeted {
                self.model.isDropTargeted = false
            }
            if self.model.dropShelfItems.isEmpty && !self.isPointerInsideIsland && !self.model.canUndoDropShelfClear {
                self.collapse()
            } else {
                self.syncPanelMousePassThrough()
            }
        }
    }

    func allowPointerApproach() async {
        guard !Task.isCancelled, !isPointerInsideIsland, !isPreviewSurface,
              pointerApproach.shouldWait(at: ProcessInfo.processInfo.systemUptime) else { return }
        try? await Task.sleep(for: .milliseconds(350))
    }

    func evaluatePointerLocation(isDragging: Bool = false) {
        guard isSurfaceActive, settingsPreview == nil, let p = panel, p.isVisible else { return }
        if sensorDropTargeted || panelDropTargeted {
            if p.ignoresMouseEvents { p.ignoresMouseEvents = false }
            return
        }
        let mouse = NSEvent.mouseLocation

        switch model.phase {
        case .downloadProgress, .weatherGreeting, .schedulePeek, .systemEvent, .notificationStack, .usbConnection, .audioConnection:
            if isDragging || mouse.y < cachedPanelTopY - Self.canvasHeight - 130 {
                pointerApproach = IslandPointerApproach()
            } else {
                let bounds = CGRect(x: cachedPanelMidX + model.currentHorizontalOffset - model.currentWidth / 2,
                                    y: cachedPanelTopY - model.currentHeight, width: model.currentWidth, height: model.currentHeight)
                pointerApproach.record(mouse, toward: bounds, at: ProcessInfo.processInfo.systemUptime)
            }
        default: break
        }

        // Intentional-only drop zone: wake `.dropShelf` only when a live file drag enters the physical
        // notch cutout itself (not a wide region below the menu bar), and once open keep targeting strictly
        // bounded to the visible black shelf card so nearby windows/tabs are never intercepted.
        if isDragging && appState.prefs.notchDropShelfEnabled && !isPreviewSurface && isLiveExternalFileDrag() {
            let notchCenterX = cachedPanelMidX + model.hardwareNotchCenterOffset
            let islandCenterX = cachedPanelMidX + model.currentHorizontalOffset
            let inDropZone: Bool
            if model.phase == .dropShelf {
                inDropZone = NotchDropShelfHitPolicy.isPointerInsideOpenDropShelf(
                    point: mouse,
                    centerX: islandCenterX,
                    screenTopY: cachedPanelTopY,
                    islandWidth: model.currentWidth,
                    islandHeight: model.currentHeight
                )
            } else {
                inDropZone = NotchDropShelfHitPolicy.isPointerInCollapsedTriggerZone(
                    point: mouse,
                    notchCenterX: notchCenterX,
                    screenTopY: cachedPanelTopY,
                    notchWidth: model.notchWidth,
                    notchHeight: model.notchHeight
                )
            }

            if inDropZone {
                dropReleaseCleanupTask?.cancel()
                if p.ignoresMouseEvents { p.ignoresMouseEvents = false }
                if model.phase != .dropShelf {
                    openDropShelf(targeted: true)
                } else if !model.isDropTargeted {
                    withAnimation(notchAnimation(SaumMotion.Notch.micro)) {
                        model.isDropTargeted = true
                    }
                }
                isPointerInsideIsland = true
                return
            } else {
                if !p.ignoresMouseEvents { p.ignoresMouseEvents = true }
                if model.phase == .dropShelf {
                    model.isDropTargeted = false
                    if model.dropShelfItems.isEmpty {
                        isPointerInsideIsland = false
                        collapse()
                    }
                }
            }
        }

        // Fast-path 4-bound scalar rejection: moving the cursor across external monitors or main workspace costs ~2ns.
        let halfCanvas = Self.canvasWidth * 0.5 + 24
        if mouse.y < cachedPanelTopY - Self.canvasHeight - 24
            || mouse.y > cachedPanelTopY + 24
            || mouse.x < cachedPanelMidX - halfCanvas
            || mouse.x > cachedPanelMidX + halfCanvas {
            cardShrinkAnchorRect = nil
            if isPointerInsideIsland {
                isPointerInsideIsland = false
                handlePointerExitedIsland()
                syncPanelMousePassThrough()
            }
            if !p.ignoresMouseEvents {
                p.ignoresMouseEvents = true
            }
            return
        }

        let inside = isPointInsideIsland(mouse, currentlyInside: isPointerInsideIsland)

        // Flip pass-through immediately using true shrunk bounds so intentional clicks on the notch
        // never fall through, while clicks outside the shrunk card still pass through cleanly.
        if p.ignoresMouseEvents == inside {
            p.ignoresMouseEvents = !inside
        }

        let shrinkDecision = NotchSchedulePlanner.resolveCardShrinkHover(
            pointer: mouse,
            isInsideCurrentIsland: inside,
            shrinkAnchorRect: cardShrinkAnchorRect
        )
        cardShrinkAnchorRect = shrinkDecision.nextAnchorRect
        let effectiveInside = shrinkDecision.effectiveInside

        if effectiveInside != isPointerInsideIsland {
            isPointerInsideIsland = effectiveInside
            syncPanelMousePassThrough()
            if effectiveInside {
                handlePointerEnteredIsland()
            } else {
                handlePointerExitedIsland()
            }
        }
    }

    func armCardShrinkAnchorIfNeeded(
        fromPreviousPhase previousPhase: NotchIslandPhase,
        previousWidth: CGFloat,
        previousHeight: CGFloat
    ) {
        guard isPointerInsideIsland else {
            cardShrinkAnchorRect = nil
            return
        }
        switch previousPhase {
        case .expanded, .nowPlaying, .dropShelf, .mirror:
            break
        default:
            cardShrinkAnchorRect = nil
            return
        }
        guard model.currentHeight < previousHeight - 1 || model.currentWidth < previousWidth - 1 else {
            return
        }
        let centerX = cachedPanelMidX + model.currentHorizontalOffset
        cardShrinkAnchorRect = CGRect(
            x: centerX - previousWidth * 0.5 - 12,
            y: cachedPanelTopY - previousHeight - 14,
            width: previousWidth + 24,
            height: previousHeight + 30
        )
    }

    func syncPanelMousePassThrough() {
        if let gesturePanel = panel as? NotchGesturePanel {
            let eligible = model.phase.acceptsKeyboardFocus && isSurfaceActive && !isPreviewSurface
                && !appState.suppressPreferencesPersistence && settingsPreview == nil
            gesturePanel.allowsKeyboardFocus = eligible
            let pointerInside = isPointInsideIsland(NSEvent.mouseLocation, currentlyInside: isPointerInsideIsland)
            gesturePanel.escapeHotkey.sync(active: eligible && !isAudioOutputMenuPresented, pointerInside: pointerInside) { [weak self] in
                if DropShelfTileActions.dismissPreview(in: self?.panel) {
                    self?.syncPanelMousePassThrough()
                    return
                }
                self?.collapse(userInitiated: true)
            }
        }
        guard let p = panel else { return }
        if !isSurfaceActive || isPreviewSurface || settingsPreview != nil {
            p.ignoresMouseEvents = true
            return
        }
        if sensorDropTargeted || panelDropTargeted {
            if p.ignoresMouseEvents { p.ignoresMouseEvents = false }
            return
        }
        let mouse = NSEvent.mouseLocation
        let inside = isPointInsideIsland(mouse, currentlyInside: isPointerInsideIsland)
        // Update WindowServer pass-through cleanly without stomping hover state machine transitions.
        if p.ignoresMouseEvents == inside {
            p.ignoresMouseEvents = !inside
        }
    }

    // MARK: - Two-Stage Hover Peek -> Click Expand State Machine (Debounced & Anti-Jitter)

    func handlePointerEnteredIsland() {
        hoverLeaveTask?.cancel()
        hoverLeaveTask = nil

        switch model.phase {
        case .collapsed:
            // Respect brief post-collapse cooldown so clicking Collapse / swiping up never bounces right back.
            let now = CFAbsoluteTimeGetCurrent()
            guard now >= suppressHoverUntil else { return }

            // Short 70ms dwell eliminates rapid edge jitter and accidental cursor fly-bys while still feeling instant.
            hoverEnterTask?.cancel()
            hoverEnterTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(70))
                guard !Task.isCancelled, let self, self.isSurfaceActive, self.isPointerInsideIsland, self.model.phase == .collapsed else { return }
                if self.model.showsDownloadWings, !self.model.restingLayout(isHovering: false).hidesEarBadges {
                    self.openActiveDownload()
                    return
                }
                if !self.appState.prefs.notchHoverToExpand {
                    self.enterHoverPeek()
                    try? await Task.sleep(for: .milliseconds(180))
                    guard !Task.isCancelled, self.isSurfaceActive, self.isPointerInsideIsland, self.model.phase == .hoverPeek else { return }
                    _ = self.recallDownloadOnHover()
                    return
                }
                if self.recallDownloadOnHover() { return }
                self.enterHoverPeek()

                // Stage 2 (opt-in only): If user explicitly enabled hover-to-expand, wait gracefully before opening fully.
                if self.appState.prefs.notchHoverToExpand {
                    self.hoverAutoExpandTask?.cancel()
                    self.hoverAutoExpandTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled, let self, self.isSurfaceActive, self.isPointerInsideIsland, self.model.phase == .hoverPeek else { return }
                        self.expand()
                    }
                }
            }
        case .schedulePeek:
            // Pause auto-dismiss while reading or clicking Join/Dismiss on a transient milestone strip.
            if !model.isPersistentSchedulePeek {
                hudDismissTask?.cancel()
                hudDismissTask = nil
            }
        case .downloadProgress:
            downloadDismissTask?.cancel()
        case .weatherGreeting, .systemEvent, .usbConnection, .audioConnection:
            if model.phase == .audioConnection { model.audioDetailsRevealed = true }
            hudDismissTask?.cancel()
            hudDismissTask = nil
        case .notificationStack:
            pauseNotificationExpirationForHover()
        case .hoverPeek, .focusHUD, .volumeHUD, .expanded, .dropShelf, .nowPlaying, .mirror, .airPodsShowcase:
            break
        }
    }

    func handlePointerExitedIsland(isControlledBenchmarkEvent: Bool = false) {
        hoverEnterTask?.cancel()
        hoverEnterTask = nil
        hoverAutoExpandTask?.cancel()
        hoverAutoExpandTask = nil

        switch model.phase {
        case .hoverPeek:
            hoverLeaveTask?.cancel()
            hoverLeaveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self, self.isSurfaceActive, !self.isPointerInsideIsland, self.model.phase == .hoverPeek else { return }
                self.collapse()
            }
        case .schedulePeek:
            // Persistent final-3-minute countdown stays visible until start or explicit dismissal.
            // transient milestone toasts gently auto-dismiss after cursor leaves.
            if !model.isPersistentSchedulePeek {
                schedulePreviewAutoDismiss(afterSeconds: 1.6)
            }
        case .downloadProgress:
            scheduleDownloadDismiss()
        case .weatherGreeting:
            scheduleWeatherAutoDismiss(afterSeconds: 1.6)
        case .systemEvent:
            scheduleSystemEventAutoDismiss(afterSeconds: 1.8)
        case .usbConnection, .audioConnection:
            schedulePeripheralHoverDismiss()
        case .notificationStack:
            resumeNotificationExpirationAfterHover()
        case .expanded, .dropShelf, .nowPlaying:
            if (appState.suppressPreferencesPersistence && !isControlledBenchmarkEvent) || isAudioOutputMenuPresented { return }
            if model.phase == .dropShelf && model.isDropTargeted { return }
            let targetPhase = model.phase
            hoverLeaveTask?.cancel()
            hoverLeaveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(targetPhase == .expanded ? 360 : 520))
                guard !Task.isCancelled, let self, self.isSurfaceActive, !self.isPointerInsideIsland,
                      !self.isAudioOutputMenuPresented, self.model.phase == targetPhase, !self.hasIslandControlFocus else { return }
                if targetPhase == .dropShelf && (self.model.isDropTargeted || DropShelfTileActions.isPreviewing(in: self.panel)) { return }
                self.collapse()
            }
        case .collapsed, .focusHUD, .volumeHUD, .airPodsShowcase, .mirror:
            break
        }
    }

    private var hasIslandControlFocus: Bool {
        guard let panel, panel.isVisible else { return false }
        if panel.isKeyWindow, let selection = panel.firstResponder as? DropShelfTileActions, !selection.selectedURLs.isEmpty { return true }
        guard panel.isKeyWindow || NSWorkspace.shared.isVoiceOverEnabled,
              let focused = NSApp.accessibilityFocusedUIElement as? any NSAccessibilityProtocol,
              focused.accessibilityWindow() as? NSWindow === panel else { return false }
        return focused.accessibilityRole() != .window && focused.accessibilityRole() != .group
    }

    func enterHoverPeek() {
        guard isSurfaceActive else { return }
        withAnimation(notchAnimation(SaumMotion.Notch.hoverPeek)) {
            model.phase = .hoverPeek
        }
        syncPanelMousePassThrough()
    }

    func expand() {
        guard isSurfaceActive else { return }
        stopMirrorIfNeeded()
        refreshAudioRoutingSnapshot()
        let previousPhase = model.phase
        resetRubberBandStretch(animated: false)
        cardShrinkAnchorRect = nil
        cancelTransientPhaseTasks(includeDelayedNotifications: true, includeNowPlayingTick: true)
        notificationQueue.clearAll()
        axBannerByNotificationID.removeAll(keepingCapacity: false)
        notificationIcons.removeAll(keepingCapacity: false)

        let isLateralSheetSwap = (previousPhase == .nowPlaying || previousPhase == .dropShelf || previousPhase == .mirror)
        withAnimation(notchAnimation(isLateralSheetSwap ? SaumMotion.Notch.morph : SaumMotion.Notch.expand)) {
            model.clearTransientPayloads([.allTransients, .expandedControls])
            model.clockTick = Date()
            model.phase = .expanded
        }
        syncPanelMousePassThrough()
        if model.activeTimer != nil {
            scheduleNextTimerTick()
        }
        if !isPreviewSurface { installDismissMonitors() }
    }

    func dismissSchedulePeek(suppressPersistent: Bool) {
        if suppressPersistent, model.isPersistentSchedulePeek, let evtID = model.previewEvent?.id {
            dismissedCountdownEventIDs.insert(evtID)
            if dismissedCountdownEventIDs.count > 64 {
                dismissedCountdownEventIDs.removeFirst()
            }
        }
        collapse(userInitiated: true)
    }

    func collapse(
        userInitiated: Bool = false,
        allowCountdownRestore: Bool = true,
        preservePeripheralBacklog: Bool = false
    ) {
        pointerApproach = IslandPointerApproach()
        downloadDismissTask?.cancel()
        if userInitiated {
            discardTransientBacklog(preservePeripheralBacklog: preservePeripheralBacklog)
            if model.downloadSelection.recentCompletion != nil {
                model.downloadSelection.dismissRecentCompletion()
            }
        }
        stopMirrorIfNeeded()
        (panel as? NotchGesturePanel)?.escapeHotkey.unregister()
        let previousPhase = model.phase
        resetRubberBandStretch(animated: false)
        cardShrinkAnchorRect = nil
        usbUpdateTask?.cancel()
        delayedNotificationTask?.cancel()
        let expiredNotificationIDs = notificationQueue.pruneExpired(now: Date())
        for id in expiredNotificationIDs {
            notificationIcons.removeValue(forKey: id)
            axBannerByNotificationID.removeValue(forKey: id)
        }
        let canReveal = showingPeripheralNotice || [.expanded, .nowPlaying, .dropShelf, .mirror, .airPodsShowcase].contains(previousPhase)
        let order = presentationPolicy.handoff(
            userInitiated: userInitiated, previewing: settingsPreview != nil,
            notificationWaiting: canReveal && !notificationQueue.isEmpty,
            urgentSystem: pendingSystemEvents[.timer] != nil || pendingSystemEvents[.criticalBattery] != nil,
            restoreCountdown: !isPreviewSurface && allowCountdownRestore && previousPhase != .schedulePeek && appState.prefs.notchShowCalendar
        )
        if order.first == .notification {
            revealNotificationStack()
            return
        }
        cancelTransientPhaseTasks(includeDelayedNotifications: false, includeNowPlayingTick: true)

        if userInitiated {
            suppressHoverUntil = CFAbsoluteTimeGetCurrent() + 0.35
            isPointerInsideIsland = false
        }

        notificationQueue.clearAll()
        axBannerByNotificationID.removeAll(keepingCapacity: false)

        let rm = (motionAccessibilityOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            || (previousPhase == .audioConnection && model.reduceAudioPreviewMotion)
        notificationIcons.removeAll(keepingCapacity: false)
        for next in order {
            switch next {
            case .notification, .download: continue
            case .peripheral:
                guard showNextPendingPeripheral() else { continue }
                withAnimation(rm ? SaumMotion.Notch.reducedFade : SaumMotion.Notch.morph) {
                    model.clearTransientPayloads(
                        [.allTransients, .expandedControls], preserving: [.usb, .audio, .airPodsShowcase], resetDayOffset: true
                    )
                }
            case .countdown:
                guard let countdown = model.scheduleDigest.continuousCountdownEvent,
                      !dismissedCountdownEventIDs.contains(countdown.id), countdown.startDate > Date() else { continue }
                withAnimation(rm ? SaumMotion.Notch.reducedFade : SaumMotion.Notch.morph) {
                    model.clearTransientPayloads([.allTransients, .expandedControls], preserving: [.focusHUD, .schedulePeek], resetDayOffset: true)
                }
                presentSchedulePeek(for: countdown, now: Date(), persistent: true)
            case .system:
                guard showNextPendingSystemEvent() else { continue }
            case .weather:
                guard showNextPendingWeather() else { continue }
            }
            if model.activeTimer != nil { scheduleNextTimerTick() }
            return
        }
        do {
            // Keep all payload clears inside the single collapse transaction so SwiftUI drives smooth
            // exit transitions instead of stripping the outgoing view to blank black on frame 0.
            dropUntargetTask?.cancel()
            dropUntargetTask = nil
            sensorDropTargeted = false
            panelDropTargeted = false
            if previousPhase == .nowPlaying && model.nowPlayingTrack != nil {
                refreshRestingSideClearance()
                if model.nowPlayingTrack?.isPlaying == false {
                    nowPlayingMonitor.armPauseTuckIfPaused()
                }
            }
            let download = order.contains(.download) ? takePendingDownload() : nil
            // A second key press can arrive around 100 ms into dismissal. Keep
            // enough wing width for the outgoing HUD through that first beat.
            let closingHUD = previousPhase == .volumeHUD || model.powerLayout != nil
            let collapseMotion = closingHUD ? Animation.easeInOut(duration: 0.26) : SaumMotion.Notch.collapse
            let motion = download == nil ? collapseMotion : SaumMotion.Notch.morph
            withAnimation(rm ? SaumMotion.Notch.reducedFade : motion) {
                model.clearTransientPayloads([.allTransients, .expandedControls], resetDayOffset: true)
                model.isDropTargeted = false
                model.downloadCardItem = download
                model.phase = download == nil ? .collapsed : .downloadProgress
            }
            if download != nil {
                syncPanelVisibility()
                scheduleDownloadDismiss()
            }
            onPeripheralPreviewCollapsed?()
            onPeripheralPreviewCollapsed = nil
        }
        if model.activeTimer != nil {
            scheduleNextTimerTick()
        }
        refreshRestingSideClearance()
        syncNowPlayingTick()
        syncNowPlayingLyricsIfNeeded()
        syncPanelMousePassThrough()
    }

    func stepDay(by delta: Int, haptic: Bool = false) {
        guard isSurfaceActive, model.phase == .expanded, appState.prefs.notchShowCalendar else { return }
        selectDayOffset(model.selectedDayOffset + delta, haptic: haptic)
    }

    func selectDayOffset(_ rawOffset: Int, haptic: Bool) {
        let range = NotchSchedulePlanner.defaultDayOffsetRange
        let clamped = min(max(rawOffset, range.lowerBound), range.upperBound)
        guard clamped != model.selectedDayOffset else { return }
        model.daySlideDirection = clamped > model.selectedDayOffset ? 1 : -1
        if haptic {
            performNotchHaptic(.alignment)
        }
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.selectedDayOffset = clamped
        }
        syncPanelMousePassThrough()
    }

    func handleScrollGesture(deltaY: CGFloat) {
        guard isSurfaceActive, isPointerInsideIsland else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastScrollGestureAt > 0.35 else { return }
        if deltaY > 14 {
            guard [.collapsed, .hoverPeek, .focusHUD, .volumeHUD].contains(model.phase) else { return }
            lastScrollGestureAt = now
            performNotchHaptic(.alignment)
            expand()
        } else if deltaY < -14 && model.phase != .collapsed {
            lastScrollGestureAt = now
            performNotchHaptic(.alignment)
            if model.phase == .schedulePeek { dismissSchedulePeek(suppressPersistent: true) }
            else if model.phase == .notificationStack { dismissAllNotifications(userInitiated: true) }
            else { collapse(userInitiated: true) }
        }
    }

    func handleHorizontalSwipe(_ direction: Int) {
        if model.phase == .nowPlaying {
            if direction > 0 { nextNowPlayingTrack() }
            else { previousNowPlayingTrack() }
        } else {
            stepDay(by: direction, haptic: true)
        }
    }

    func handleRubberBandChange(_ stretch: CGFloat, isDiscreteWheel: Bool) {
        rubberBandResetTask?.cancel()
        rubberBandResetTask = nil
        let clamped = max(0, min(NotchRubberBand.defaultMaxStretch, stretch))
        if clamped > 0.01 {
            model.rubberBandStretch = clamped
            if isDiscreteWheel {
                rubberBandResetTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(130))
                    guard !Task.isCancelled, let self else { return }
                    self.resetRubberBandStretch(animated: true)
                }
            }
        } else {
            resetRubberBandStretch(animated: true)
        }
    }

    func resetRubberBandStretch(animated: Bool) {
        rubberBandResetTask?.cancel()
        rubberBandResetTask = nil
        (panel as? NotchGesturePanel)?.resetRubberBand()
        guard model.rubberBandStretch != 0 else { return }
        if animated {
            withAnimation(notchAnimation(SaumMotion.Notch.expand)) {
                model.rubberBandStretch = 0
            }
        } else {
            model.rubberBandStretch = 0
        }
    }

}

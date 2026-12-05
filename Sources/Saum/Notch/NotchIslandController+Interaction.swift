import AppKit
import SwiftUI
import SaumCore

extension NotchIslandController {
    // MARK: - Pointer Tracking (Top-Bezel Safe, Zero Jitter, Zero Menu Bar Interference)

    func installPointerMonitors() {
        removePointerMonitors()
        dragPasteboardChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
        // NSEvent global monitors always invoke on the main thread; assumeIsolated avoids 120Hz Task heap churn.
        globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.evaluatePointerLocation(isDragging: event.type == .leftMouseDragged)
            }
        }
        localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.evaluatePointerLocation(isDragging: event.type == .leftMouseDragged)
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
                case .schedulePeek, .notificationStack, .expanded, .dropShelf, .nowPlaying, .usbConnection, .audioConnection, .airPodsShowcase, .weatherGreeting, .systemEvent:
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

    func removePointerMonitors() {
        if let g = globalMouseMoveMonitor {
            NSEvent.removeMonitor(g)
            globalMouseMoveMonitor = nil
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
        guard isSurfaceActive, model.phase != .audioConnection, model.phase != .expanded, model.phase != .nowPlaying,
              model.phase != .notificationStack, !model.isPersistentSchedulePeek else { return }
        if model.phase == .systemEvent, case .timerComplete = model.systemEvent { return }
        hudDismissTask?.cancel()

        let hud = NotchFocusHUD(
            id: UUID(),
            symbolName: enabled ? "capslock.fill" : "capslock",
            tint: enabled ? Color(red: 0.30, green: 0.88, blue: 0.50) : .secondary,
            title: appState.t("notch.capslock.title"),
            subtitle: appState.t(enabled ? "notch.hud.enabled" : "notch.hud.disabled"),
            motionKind: enabled ? .capsOn : .capsOff
        )
        withAnimation(notchAnimation(SaumMotion.Notch.hud)) {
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
            try? await Task.sleep(for: .milliseconds(enabled ? 1400 : 1200))
            guard !Task.isCancelled, let self, self.model.focusHUD?.id == hudID else { return }
            if self.model.phase == .focusHUD {
                self.collapse()
            }
        }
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
        // A real OS file drag always mutates `NSPasteboard(name: .drag)` after mouse-down;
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
            if self.model.dropShelfItems.isEmpty && !self.isPointerInsideIsland {
                self.collapse()
            } else {
                self.syncPanelMousePassThrough()
            }
        }
    }

    func evaluatePointerLocation(isDragging: Bool = false) {
        guard isSurfaceActive, settingsPreview == nil, let p = panel, p.isVisible else { return }
        if sensorDropTargeted || panelDropTargeted {
            if p.ignoresMouseEvents { p.ignoresMouseEvents = false }
            return
        }
        let mouse = NSEvent.mouseLocation

        // Zero-polling magnetic approach: when a live external file drag approaches the top of the notched display,
        // arm mouse hit-testing early so CoreDrag routes `draggingEntered`/`performDragOperation` on the first pixel,
        // and bloom cleanly into `.dropShelf` as the pointer enters the notch capture band.
        if isDragging && appState.prefs.notchDropShelfEnabled && !isPreviewSurface && isLiveExternalFileDrag() {
            let centerX = cachedPanelMidX + model.currentHorizontalOffset
            let dx = abs(mouse.x - centerX)
            let inBloomBand = mouse.y >= cachedPanelTopY - 140
                && mouse.y <= cachedPanelTopY + 18
                && dx <= max(model.notchWidth * 0.5 + 145, 240)
            let inApproachBand = mouse.y >= cachedPanelTopY - 240
                && mouse.y <= cachedPanelTopY + 18
                && dx <= Self.canvasWidth * 0.5 + 40

            if inBloomBand {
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
            } else if inApproachBand {
                // Pre-arm WindowServer hit-testing before the cursor crosses the peninsula boundary.
                if p.ignoresMouseEvents { p.ignoresMouseEvents = false }
                if model.phase == .dropShelf && model.isDropTargeted {
                    model.isDropTargeted = false
                }
                return
            } else if model.phase == .dropShelf {
                model.isDropTargeted = false
                if model.dropShelfItems.isEmpty {
                    isPointerInsideIsland = false
                    collapse()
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
        case .expanded, .nowPlaying, .dropShelf:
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
        case .weatherGreeting, .systemEvent:
            hudDismissTask?.cancel()
            hudDismissTask = nil
        case .notificationStack:
            pauseNotificationExpirationForHover()
        case .hoverPeek, .focusHUD, .volumeHUD, .expanded, .dropShelf, .nowPlaying, .usbConnection, .audioConnection, .airPodsShowcase:
            break
        }
    }

    func handlePointerExitedIsland() {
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
            // Persistent final-3-minute countdown stays visible until start or explicit dismissal;
            // transient milestone toasts gently auto-dismiss after cursor leaves.
            if !model.isPersistentSchedulePeek {
                schedulePreviewAutoDismiss(afterSeconds: 1.6)
            }
        case .weatherGreeting:
            scheduleWeatherAutoDismiss(afterSeconds: 1.6)
        case .systemEvent:
            scheduleSystemEventAutoDismiss(afterSeconds: 1.8)
        case .notificationStack:
            resumeNotificationExpirationAfterHover()
        case .expanded, .dropShelf, .nowPlaying:
            if appState.suppressPreferencesPersistence { return }
            if model.phase == .dropShelf && model.isDropTargeted { return }
            let targetPhase = model.phase
            hoverLeaveTask?.cancel()
            hoverLeaveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(targetPhase == .expanded ? 360 : 520))
                guard !Task.isCancelled, let self, self.isSurfaceActive, !self.isPointerInsideIsland, self.model.phase == targetPhase else { return }
                if targetPhase == .dropShelf && self.model.isDropTargeted { return }
                self.collapse()
            }
        case .collapsed, .focusHUD, .volumeHUD, .usbConnection, .audioConnection, .airPodsShowcase:
            break
        }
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
        let previousPhase = model.phase
        resetRubberBandStretch(animated: false)
        cardShrinkAnchorRect = nil
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = nil
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil
        notificationExpiryTask?.cancel()
        notificationExpiryTask = nil
        countdownTickTask?.cancel()
        countdownTickTask = nil
        nowPlayingTickTask?.cancel()
        nowPlayingTickTask = nil
        delayedNotificationTask?.cancel()
        notificationQueue.clearAll()
        axBannerByNotificationID.removeAll(keepingCapacity: false)
        notificationIcons.removeAll(keepingCapacity: false)

        let isLateralSheetSwap = (previousPhase == .nowPlaying || previousPhase == .dropShelf)
        withAnimation(notchAnimation(isLateralSheetSwap ? SaumMotion.Notch.morph : SaumMotion.Notch.expand)) {
            model.audioNotice = nil
            model.audioCardSessionID = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.usbNotice = nil
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.showTimerPresetBar = false
            model.showKeepAwakePresetBar = false
            model.visibleNotifications = []
            model.notificationOverflowCount = 0
            model.isNotificationStackHovered = false
            model.focusHUD = nil
            model.previewEvent = nil
            model.isPersistentSchedulePeek = false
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

    func collapse(userInitiated: Bool = false, allowCountdownRestore: Bool = true) {
        let previousPhase = model.phase
        resetRubberBandStretch(animated: false)
        cardShrinkAnchorRect = nil
        usbUpdateTask?.cancel()
        delayedNotificationTask?.cancel()
        // Deliver notifications accepted during the peripheral card's minimum reading time.
        if showingPeripheralNotice, !notificationQueue.isEmpty {
            revealNotificationStack()
            return
        }
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = nil
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil
        notificationExpiryTask?.cancel()
        notificationExpiryTask = nil
        countdownTickTask?.cancel()
        countdownTickTask = nil
        nowPlayingTickTask?.cancel()
        nowPlayingTickTask = nil
        removeDismissMonitors()

        if userInitiated {
            suppressHoverUntil = CFAbsoluteTimeGetCurrent() + 0.35
            isPointerInsideIsland = false
        }

        notificationQueue.clearAll()
        axBannerByNotificationID.removeAll(keepingCapacity: false)

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            || (previousPhase == .audioConnection && model.reduceAudioPreviewMotion)
        notificationIcons.removeAll(keepingCapacity: false)
        if settingsPreview == nil, showNextPendingPeripheral() {
            withAnimation(rm ? SaumMotion.Notch.reducedFade : SaumMotion.Notch.morph) {
                model.visibleNotifications = []
                model.notificationOverflowCount = 0
                model.isNotificationStackHovered = false
                model.selectedDayOffset = 0
                model.focusHUD = nil
                model.weatherNotice = nil
                model.volumeState = nil
                model.systemEvent = nil
                model.showTimerPresetBar = false
                model.showKeepAwakePresetBar = false
                model.previewEvent = nil
                model.isPersistentSchedulePeek = false
            }
            if model.activeTimer != nil { scheduleNextTimerTick() }
            return
        } else if !isPreviewSurface,
                  allowCountdownRestore,
                  !userInitiated,
                  previousPhase != .schedulePeek,
                  appState.prefs.notchShowCalendar,
                  let countdown = model.scheduleDigest.continuousCountdownEvent,
                  !dismissedCountdownEventIDs.contains(countdown.id),
                  countdown.startDate > Date() {
            // Morph directly back into the active final-3-minute countdown strip without snapping to collapsed first.
            withAnimation(rm ? SaumMotion.Notch.reducedFade : SaumMotion.Notch.morph) {
                model.visibleNotifications = []
                model.notificationOverflowCount = 0
                model.isNotificationStackHovered = false
                model.selectedDayOffset = 0
                model.usbNotice = nil
                model.audioNotice = nil
                model.audioCardSessionID = nil
                model.audioInitialPose = nil
                model.audioPlacementSteps = []
                model.audioSeamlessFromShowcase = false
                model.airPodsShowcase = nil
                model.airPodsShowcaseStage = .idle
                model.airPodsShowcaseConnecting = false
                model.airPodsShowcaseTargetWingWidth = nil
                model.airPodsShowcaseHandoffPlacement = nil
                model.weatherNotice = nil
                model.volumeState = nil
                model.systemEvent = nil
                model.showTimerPresetBar = false
                model.showKeepAwakePresetBar = false
            }
            presentSchedulePeek(for: countdown, now: Date(), persistent: true)
            if model.activeTimer != nil { scheduleNextTimerTick() }
            return
        } else if settingsPreview == nil, !userInitiated, previousPhase != .systemEvent, showNextPendingSystemEvent() {
            if model.activeTimer != nil { scheduleNextTimerTick() }
            return
        } else if settingsPreview == nil, !userInitiated, previousPhase != .weatherGreeting, showNextPendingWeather() {
            if model.activeTimer != nil { scheduleNextTimerTick() }
            return
        } else {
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
            withAnimation(rm ? SaumMotion.Notch.reducedFade : SaumMotion.Notch.collapse) {
                model.visibleNotifications = []
                model.notificationOverflowCount = 0
                model.isNotificationStackHovered = false
                model.selectedDayOffset = 0
                model.focusHUD = nil
                model.previewEvent = nil
                model.isPersistentSchedulePeek = false
                model.usbNotice = nil
                model.audioNotice = nil
                model.audioCardSessionID = nil
                model.audioInitialPose = nil
                model.audioPlacementSteps = []
                model.audioSeamlessFromShowcase = false
                model.airPodsShowcase = nil
                model.airPodsShowcaseStage = .idle
                model.airPodsShowcaseConnecting = false
                model.airPodsShowcaseTargetWingWidth = nil
                model.airPodsShowcaseHandoffPlacement = nil
                model.weatherNotice = nil
                model.volumeState = nil
                model.systemEvent = nil
                model.showTimerPresetBar = false
                model.showKeepAwakePresetBar = false
                model.isDropTargeted = false
                model.phase = .collapsed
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
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.selectedDayOffset = clamped
        }
        syncPanelMousePassThrough()
    }

    func handleScrollGesture(deltaY: CGFloat) {
        guard isSurfaceActive, isPointerInsideIsland else { return }
        // In `.expanded`, let vertical scroll flow directly into the full-day event ScrollView without collapsing.
        guard model.phase != .expanded, !(model.phase == .nowPlaying && model.showLyrics) else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastScrollGestureAt > 0.35 else { return }

        // Two-finger swipe down expands; swipe up dismisses sub-notch schedule peek or notification stack.
        if deltaY < -14 {
            lastScrollGestureAt = now
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            expand()
        } else if deltaY > 14 && (showingPeripheralNotice || model.phase == .weatherGreeting || model.phase == .systemEvent || model.phase == .volumeHUD || model.phase == .nowPlaying) {
            lastScrollGestureAt = now
            collapse(userInitiated: true)
        } else if deltaY > 14 && model.phase == .schedulePeek {
            lastScrollGestureAt = now
            dismissSchedulePeek(suppressPersistent: true)
        } else if deltaY > 14 && model.phase == .notificationStack {
            lastScrollGestureAt = now
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            dismissAllNotifications(userInitiated: true)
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

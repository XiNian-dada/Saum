import AppKit
import Observation
import SwiftUI
import SysPulseCore

/// Transient Focus HUD payload shown symmetrically in the Notch Island ear wings.
struct NotchFocusHUD: Equatable {
    let id: UUID
    let symbolName: String
    let tint: Color
    let title: String
    let subtitle: String
}

/// Presentation phase of the minimalist Notch Island.
enum NotchIslandPhase: Equatable {
    /// Flush with the physical hardware notch (plus optional ultra-compact left/right live ear wings).
    case collapsed
    /// Subtle gentle enlargement when the cursor rests on the notch, inviting an intentional click (prevents accidental expansion).
    case hoverPeek
    /// Symmetrical ear-wing toast when entering/exiting a Focus mode.
    case focusHUD
    /// Compact drop-down card just below the notch announcing an imminent calendar event with full title & countdown.
    case schedulePeek
    /// Full breathing-room minimalist expanded peninsula.
    case expanded
}

/// Observable view model driving the SwiftUI Notch Island surface with minimal redraw surface.
@MainActor
@Observable
final class NotchIslandModel {
    var hasHardwareNotch: Bool = true
    var notchWidth: CGFloat = 185
    var notchHeight: CGFloat = 32
    /// Exact subpixel offset between the physical hardware notch center (`(auxLeft.maxX + auxRight.minX)/2`)
    /// and the integer-aligned panel center (`cachedPanelMidX`), eliminating even 0.5pt Retina misalignment.
    var hardwareNotchCenterOffset: CGFloat = 0
    var phase: NotchIslandPhase = .collapsed
    var focusState: FocusModeState = .inactive
    var scheduleDigest: NotchScheduleDigest = .empty
    var calendarAccess: CalendarAccessStatus = .notDetermined
    var focusHUD: NotchFocusHUD?
    var previewEvent: CalendarEventSummary?
    var showCalendarSection: Bool = true
    var visibleEventCount: Int = 0
    /// Updated on 60s schedule ticks and expansion so countdown rings stay fresh without per-second SwiftUI churn.
    var clockTick: Date = Date()

    var hasLeftEarBadge: Bool {
        focusState.isActive
    }

    var hasRightEarBadge: Bool {
        scheduleDigest.urgentEvent != nil
    }

    /// Ultra-compact extension added exclusively to the LEFT of the hardware notch in collapsed/hoverPeek states.
    /// Uses a `22pt` Apple-Watch-style circular complication (number centered inside the ring) so the ear stays
    /// razor-slim (`32pt` Focus only, `38pt` Ring only, `60pt` both) and keeps the right bezel 100% flush with
    /// the physical hardware notch — zero overlap with right-side menu bar icons.
    var collapsedLeftEarExtension: CGFloat {
        switch (hasLeftEarBadge, hasRightEarBadge) {
        case (false, false): return 0
        case (true, false): return 32
        case (false, true): return 40
        case (true, true): return 62
        }
    }

    /// Symmetrical per-side horizontal breathing expansion applied during `hoverPeek` (`+6pt` left and `+6pt` right).
    static let hoverHorizontalExpandPerSide: CGFloat = 6

    /// Top concave ear flare radius for the current presentation phase.
    /// `NotchPeninsulaShape` insets both vertical body walls inward by `earRadius`, so collapsed/hoverPeek
    /// widths explicitly add `2 * earRadius` to keep the collapsed right vertical body wall flush with the hardware notch bezel.
    var currentEarRadius: CGFloat {
        switch phase {
        case .expanded: return 13
        case .schedulePeek: return 10
        case .hoverPeek: return 7
        case .focusHUD: return 8
        case .collapsed: return 6
        }
    }

    var collapsedLogicalWidth: CGFloat {
        // Add 2 * collapsedEarRadius (12pt) so the solid inner body spans exactly `[auxLeft.maxX - leftExt .. auxRight.minX]`.
        let collapsedEar: CGFloat = 6
        return notchWidth + collapsedLeftEarExtension + (hasHardwareNotch ? collapsedEar * 2 : 0)
    }

    /// Logical island width in points for the current presentation phase.
    var currentWidth: CGFloat {
        switch phase {
        case .expanded:
            // Wide enough to flank the hardware notch with symmetrical ~118pt ears + 10pt bezel clearance even at 100%.
            return max(492, notchWidth + 298)
        case .schedulePeek:
            return max(342, notchWidth + 148)
        case .focusHUD:
            // Compact Focus HUD wings with comfortable room for 4-char CJK / English Focus names without truncation.
            return max(notchWidth + 172, 358)
        case .hoverPeek:
            let hoverEar: CGFloat = 7
            return notchWidth + collapsedLeftEarExtension + Self.hoverHorizontalExpandPerSide * 2 + (hasHardwareNotch ? hoverEar * 2 : 0)
        case .collapsed:
            return collapsedLogicalWidth
        }
    }

    /// Horizontal offset relative to the panel center (`canvasWidth / 2`).
    /// Aligns the physical hardware notch center accurately (`hardwareNotchCenterOffset`), pins the collapsed right
    /// vertical wall at `auxRight.minX`, and keeps `hoverPeek` locked to the exact same horizontal center so left
    /// and right walls breathe outward symmetrically.
    var currentHorizontalOffset: CGFloat {
        guard hasHardwareNotch else { return 0 }
        switch phase {
        case .collapsed, .hoverPeek:
            return hardwareNotchCenterOffset - collapsedLeftEarExtension * 0.5
        case .expanded, .schedulePeek, .focusHUD:
            return hardwareNotchCenterOffset
        }
    }

    /// Logical island height in points for the current presentation phase.
    var currentHeight: CGFloat {
        switch phase {
        case .expanded:
            // Top bar now lives directly in the left/right ears flanking the hardware notch (zero wasted top void).
            let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
            let footerAndChrome: CGFloat = 58
            let calendarHeight: CGFloat = {
                guard showCalendarSection else { return 0 }
                if visibleEventCount >= 2 { return 94 }
                if visibleEventCount == 1 { return 60 }
                return 46
            }()
            return topBarHeight + footerAndChrome + calendarHeight
        case .schedulePeek:
            let topPad: CGFloat = hasHardwareNotch ? max(notchHeight + 2, 32) : 10
            let hasLocationLine = (previewEvent?.displayLocation != nil)
            return topPad + (hasLocationLine ? 70 : 56)
        case .focusHUD:
            return max(notchHeight + 2, 36)
        case .hoverPeek:
            return notchHeight + 7
        case .collapsed:
            return notchHeight
        }
    }
}

/// Manages the minimalist pure-black Notch Island (`NSPanel`), hardware notch geometry tracking,
/// Focus/Calendar monitors, and zero-interference mouse pass-through (`ignoresMouseEvents = true` whenever
/// the pointer is outside the active notch bounds so Force Touch on the menu bar is never intercepted).
@MainActor
final class NotchIslandController {
    static let canvasWidth: CGFloat = 524
    static let canvasHeight: CGFloat = 240

    // Apple-inspired fluid spring curves (calm, organic, interruptible).
    private static let hoverPeekSpring: Animation = .spring(response: 0.34, dampingFraction: 0.78)
    private static let expandSpring: Animation = .spring(response: 0.44, dampingFraction: 0.80)
    private static let collapseSpring: Animation = .spring(response: 0.38, dampingFraction: 0.86)
    private static let hudSpring: Animation = .spring(response: 0.42, dampingFraction: 0.82)

    private let appState: AppState
    let model = NotchIslandModel()

    var onOpenMainPopover: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onTriggerMenuBarShelf: (() -> Void)?

    private let focusMonitor: FocusModeMonitor
    private let calendarMonitor = CalendarEventMonitor()

    private var panel: NSPanel?
    private var screenObserver: NSObjectProtocol?
    private var globalMouseMoveMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var globalNotchClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var hoverEnterTask: Task<Void, Never>?
    private var hoverAutoExpandTask: Task<Void, Never>?
    private var hoverLeaveTask: Task<Void, Never>?
    private var hudDismissTask: Task<Void, Never>?
    private var remindedEventIDs: Set<String> = []
    private var isStarted = false
    private var isPointerInsideIsland = false
    private var lastSyncedShowCalendar: Bool?
    private var lastSyncedLanguage: AppLanguage?
    private var lastObservedExternalPower: Bool?
    private var lastScrollGestureAt: CFAbsoluteTime = 0
    private var suppressHoverUntil: CFAbsoluteTime = 0
    private var cachedPanelMidX: CGFloat = 0
    private var cachedPanelTopY: CGFloat = 0

    var isPanelAlive: Bool {
        panel != nil
    }

    var isPanelIgnoringMouseEvents: Bool {
        panel?.ignoresMouseEvents ?? true
    }

    /// Steady-state collapsed right edge of the Notch Island on its target display, or `nil` when disabled.
    /// On notched Macs this equals the physical hardware notch right bezel (`auxRight.minX`, plus the tiny 6pt top flare).
    var collapsedRightEdgeOnScreen: (screen: NSScreen, rightX: CGFloat)? {
        guard isStarted, panel != nil, let screen = targetNotchScreen() else { return nil }
        let collapsedOffset = model.hasHardwareNotch ? (model.hardwareNotchCenterOffset - model.collapsedLeftEarExtension * 0.5) : 0
        let rightEdge = cachedPanelMidX + collapsedOffset + model.collapsedLogicalWidth * 0.5
        return (screen, rightEdge)
    }

    var panelContentViewForBench: NSView? {
        panel?.contentView
    }

    init(appState: AppState) {
        self.appState = appState
        self.focusMonitor = FocusModeMonitor(language: appState.language)

        focusMonitor.onDetailedAccessChanged = { [weak self] granted in
            guard let self else { return }
            if self.appState.hasDetailedFocusAccess != granted {
                self.appState.hasDetailedFocusAccess = granted
            }
        }
        focusMonitor.onStateChange = { [weak self] newState, isTransition in
            guard let self else { return }
            self.model.focusState = newState
            self.syncPanelMousePassThrough()
            if isTransition && self.appState.prefs.notchShowFocusPrompts {
                self.presentFocusHUD(for: newState)
            }
        }

        calendarMonitor.onEventsUpdated = { [weak self] events, access in
            guard let self else { return }
            self.model.calendarAccess = access
            if self.appState.calendarAccessStatus != access {
                self.appState.calendarAccessStatus = access
            }
            self.updateScheduleDigest(from: events)
        }
    }

    func syncEnabledState() {
        let shouldRun = appState.prefs.notchIslandEnabled
        if shouldRun {
            let showCal = appState.prefs.notchShowCalendar
            let lang = appState.language
            if !isStarted {
                lastSyncedShowCalendar = showCal
                lastSyncedLanguage = lang
                start()
            } else {
                if lastSyncedLanguage != lang {
                    lastSyncedLanguage = lang
                    focusMonitor.setLanguage(lang)
                }
                if lastSyncedShowCalendar != showCal {
                    lastSyncedShowCalendar = showCal
                    model.showCalendarSection = showCal
                    if showCal {
                        calendarMonitor.start()
                    } else {
                        calendarMonitor.stop()
                        model.scheduleDigest = .empty
                        model.visibleEventCount = 0
                    }
                    syncPanelMousePassThrough()
                }
            }
        } else if isStarted {
            lastSyncedShowCalendar = nil
            lastSyncedLanguage = nil
            stop()
        }
    }

    func syncDynamicTelemetryHints() {
        guard isStarted else { return }
        if let bat = appState.battery {
            if let prevAC = lastObservedExternalPower, prevAC != bat.isExternalConnected {
                lastObservedExternalPower = bat.isExternalConnected
                presentPowerChangeHUD(connected: bat.isExternalConnected, percent: bat.chargePercent)
            } else if lastObservedExternalPower == nil {
                lastObservedExternalPower = bat.isExternalConnected
            }
        }
    }

    func refreshPermissions() {
        guard appState.prefs.notchIslandEnabled else { return }
        if appState.prefs.notchShowCalendar {
            let calStatus = CalendarEventMonitor.currentAccessStatus()
            if appState.calendarAccessStatus != calStatus {
                appState.calendarAccessStatus = calStatus
            }
            model.calendarAccess = calStatus
        }
        if isStarted {
            focusMonitor.refreshNow()
            if appState.prefs.notchShowCalendar {
                calendarMonitor.refreshIfAuthorized()
            }
        }
    }

    func requestCalendarAccess() {
        calendarMonitor.requestAccess()
    }

    func previewExpand() {
        guard isStarted else { return }
        expand()
    }

    func previewCollapse() {
        guard isStarted else { return }
        collapse()
    }

    func previewHoverPeek() {
        guard isStarted else { return }
        enterHoverPeek()
    }

    func previewFocusHUD() {
        guard isStarted else { return }
        let sample = model.focusState.isActive
            ? model.focusState
            : FocusModeState(
                isActive: true,
                modeIdentifier: "com.apple.donotdisturb.mode.default",
                displayName: appState.t("notch.focus.dnd"),
                symbolName: "moon.fill",
                tint: .indigo
            )
        presentFocusHUD(for: sample)
    }

    func previewSchedulePeek() {
        guard isStarted else { return }
        let now = Date()
        let event = model.scheduleDigest.displayEvents.first ?? CalendarEventSummary(
            id: "preview-upcoming",
            title: appState.t("notch.preview.sample_event_title"),
            startDate: now.addingTimeInterval(15 * 60),
            endDate: now.addingTimeInterval(45 * 60),
            isAllDay: false,
            calendarTitle: "Calendar",
            colorRed: 0.24,
            colorGreen: 0.58,
            colorBlue: 0.98,
            location: appState.t("notch.preview.sample_location")
        )
        presentSchedulePeek(for: event, now: now)
    }

    func injectBenchSampleData(focusActive: Bool, sampleEvents: [CalendarEventSummary]) {
        guard isStarted else { return }
        let now = Date()
        model.clockTick = now
        if focusActive {
            model.focusState = FocusModeState(
                isActive: true,
                modeIdentifier: "com.apple.focus.work",
                displayName: appState.t("notch.focus.work"),
                symbolName: "laptopcomputer",
                tint: .blue
            )
        } else {
            model.focusState = .inactive
        }
        model.calendarAccess = .authorized
        let digest = NotchSchedulePlanner.evaluate(
            events: sampleEvents,
            now: now,
            imminentLeadMinutes: 15,
            reminderLeadMinutes: 10
        )
        model.scheduleDigest = digest
        model.visibleEventCount = min(2, digest.displayEvents.count)
        syncPanelMousePassThrough()
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        isPointerInsideIsland = false
        cancelPendingTimers()
        removePointerMonitors()
        removeDismissMonitors()
        focusMonitor.stop()
        calendarMonitor.stop()

        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
        panel?.orderOut(nil)
        panel?.contentViewController = nil
        panel?.contentView = nil
        panel = nil
        remindedEventIDs.removeAll(keepingCapacity: false)
        model.phase = .collapsed
        model.focusHUD = nil
        model.previewEvent = nil
        model.scheduleDigest = .empty
        model.visibleEventCount = 0
        lastObservedExternalPower = nil
        CATransaction.flush()
    }

    // MARK: - Lifecycle & Zero-Interference Window Setup

    private func start() {
        isStarted = true
        updateScreenGeometry()
        ensurePanel()
        focusMonitor.setLanguage(appState.language)
        focusMonitor.start()
        model.showCalendarSection = appState.prefs.notchShowCalendar
        if appState.prefs.notchShowCalendar {
            calendarMonitor.start()
        } else {
            model.calendarAccess = CalendarEventMonitor.currentAccessStatus()
            model.scheduleDigest = .empty
            model.visibleEventCount = 0
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateScreenGeometry()
                self?.positionPanel()
                self?.syncPanelMousePassThrough()
            }
        }

        positionPanel()
        installPointerMonitors()
        syncPanelMousePassThrough()
        panel?.orderFrontRegardless()
    }

    private func ensurePanel() {
        if panel != nil { return }

        let rect = NSRect(x: 0, y: 0, width: Self.canvasWidth, height: Self.canvasHeight)
        let p = NotchGesturePanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.onVerticalSwipeDelta = { [weak self] deltaY in
            self?.handleScrollGesture(deltaY: deltaY)
        }
        p.onDirectNotchClick = { [weak self] in
            guard let self, self.isStarted, self.model.phase != .expanded else { return }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            self.expand()
        }
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isMovable = false
        // Start completely click/pressure transparent until the pointer actually enters the notch silhouette.
        p.ignoresMouseEvents = true

        let rootSwiftUI = NotchIslandSurfaceView(
            appState: appState,
            model: model,
            onTapNotch: { [weak self] in
                guard let self else { return }
                if self.model.phase != .expanded {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    self.expand()
                }
            },
            onOpenMainPopover: { [weak self] in
                self?.collapse()
                self?.onOpenMainPopover?()
            },
            onOpenSettings: { [weak self] in
                self?.collapse()
                self?.onOpenSettings?()
            },
            onTriggerMenuBarShelf: { [weak self] in
                self?.collapse()
                self?.onTriggerMenuBarShelf?()
            },
            onRequestCalendarAccess: { [weak self] in
                self?.requestCalendarAccess()
            },
            onCollapse: { [weak self] in
                self?.collapse(userInitiated: true)
            }
        )

        let hosting = NSHostingView(rootView: rootSwiftUI)
        hosting.frame = rect
        hosting.autoresizingMask = [.width, .height]
        p.contentView = hosting
        self.panel = p
    }

    private func updateScreenGeometry() {
        guard let screen = targetNotchScreen() else { return }
        let geo = NotchSchedulePlanner.notchGeometry(
            screenFrame: screen.frame,
            auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
            auxiliaryTopRight: screen.auxiliaryTopRightArea
        )
        model.hasHardwareNotch = geo.hasHardwareNotch
        model.notchWidth = geo.notchWidth
        // Prefer exact safeAreaInsets.top when present (matches hardware bezel bottom to the pixel).
        let safeTop = screen.safeAreaInsets.top
        model.notchHeight = (geo.hasHardwareNotch && safeTop >= 22 && safeTop <= 50) ? safeTop : geo.notchHeight
    }

    private func positionPanel() {
        guard let p = panel, let screen = targetNotchScreen() else { return }
        let trueNotchCenterX = NotchSchedulePlanner.notchCenterX(
            screenFrame: screen.frame,
            auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
            auxiliaryTopRight: screen.auxiliaryTopRightArea
        )
        let originX = round(trueNotchCenterX - Self.canvasWidth * 0.5)
        let originY = round(screen.frame.maxY - Self.canvasHeight)
        p.setFrame(
            NSRect(x: originX, y: originY, width: Self.canvasWidth, height: Self.canvasHeight),
            display: false
        )
        // Read back actual frame coordinates (constrainFrameRect is bypassed by NotchGesturePanel)
        cachedPanelMidX = p.frame.midX
        cachedPanelTopY = p.frame.maxY
        model.hardwareNotchCenterOffset = trueNotchCenterX - cachedPanelMidX
    }

    private func targetNotchScreen() -> NSScreen? {
        if let notched = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil && $0.auxiliaryTopRightArea != nil }) {
            return notched
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    // MARK: - Pointer Tracking (Top-Bezel Safe, Zero Jitter, Zero Menu Bar Interference)

    private func installPointerMonitors() {
        removePointerMonitors()
        // NSEvent global monitors always invoke on the main thread; assumeIsolated avoids 120Hz Task heap churn.
        globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.evaluatePointerLocation()
            }
        }
        localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.evaluatePointerLocation()
            return event
        }
        // Fallback for clicks pinned at the absolute top bezel row (y == screen.maxY) if WindowServer routes to menu bar.
        globalNotchClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isStarted, self.model.phase != .expanded else { return }
                let mouse = NSEvent.mouseLocation
                guard mouse.y >= self.cachedPanelTopY - Self.canvasHeight - 24 else { return }
                if self.isPointInsideIsland(mouse, currentlyInside: self.isPointerInsideIsland) {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    self.expand()
                }
            }
        }
    }

    private func removePointerMonitors() {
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
    }

    /// Evaluates hit geometry with +16pt top overhang so cursor pinned at `screen.frame.maxY` is ALWAYS inside.
    private func isPointInsideIsland(_ point: CGPoint, currentlyInside: Bool) -> Bool {
        guard panel != nil else { return false }
        return NotchSchedulePlanner.isPointerInsideIsland(
            point: point,
            panelMidX: cachedPanelMidX + model.currentHorizontalOffset,
            panelTopY: cachedPanelTopY,
            islandWidth: model.currentWidth,
            islandHeight: model.currentHeight,
            currentlyInside: currentlyInside,
            isCollapsed: model.phase == .collapsed
        )
    }

    private func evaluatePointerLocation() {
        guard isStarted, let p = panel else { return }
        let mouse = NSEvent.mouseLocation

        // Fast-path rejection: pure scalar check when cursor isn't anywhere near the top strip of the display.
        if mouse.y < cachedPanelTopY - Self.canvasHeight - 24 {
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

        // Flip pass-through immediately so intentional clicks on the notch never fall through,
        // while menu bar items outside the notch remain 100% transparent to Force Touch & clicks.
        if p.ignoresMouseEvents == inside {
            p.ignoresMouseEvents = !inside
        }

        if inside != isPointerInsideIsland {
            isPointerInsideIsland = inside
            if inside {
                handlePointerEnteredIsland()
            } else {
                handlePointerExitedIsland()
            }
        }
    }

    private func syncPanelMousePassThrough() {
        guard let p = panel else { return }
        if !isStarted {
            p.ignoresMouseEvents = true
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

    private func handlePointerEnteredIsland() {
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
                guard !Task.isCancelled, let self, self.isStarted, self.isPointerInsideIsland, self.model.phase == .collapsed else { return }
                self.enterHoverPeek()

                // Stage 2 (opt-in only): If user explicitly enabled hover-to-expand, wait gracefully before opening fully.
                if self.appState.prefs.notchHoverToExpand {
                    self.hoverAutoExpandTask?.cancel()
                    self.hoverAutoExpandTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled, let self, self.isStarted, self.isPointerInsideIsland, self.model.phase == .hoverPeek else { return }
                        self.expand()
                    }
                }
            }
        case .schedulePeek:
            // Pause auto-dismiss while reading or clicking Join on the sub-notch schedule card.
            hudDismissTask?.cancel()
            hudDismissTask = nil
        case .hoverPeek, .focusHUD, .expanded:
            break
        }
    }

    private func handlePointerExitedIsland() {
        hoverEnterTask?.cancel()
        hoverEnterTask = nil
        hoverAutoExpandTask?.cancel()
        hoverAutoExpandTask = nil

        switch model.phase {
        case .hoverPeek:
            hoverLeaveTask?.cancel()
            hoverLeaveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self, self.isStarted, !self.isPointerInsideIsland, self.model.phase == .hoverPeek else { return }
                self.collapse()
            }
        case .schedulePeek:
            // Resume gentle dismissal after cursor leaves the preview card.
            schedulePreviewAutoDismiss(afterSeconds: 1.6)
        case .expanded:
            hoverLeaveTask?.cancel()
            hoverLeaveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(360))
                guard !Task.isCancelled, let self, self.isStarted, !self.isPointerInsideIsland, self.model.phase == .expanded else { return }
                self.collapse()
            }
        case .collapsed, .focusHUD:
            break
        }
    }

    private func enterHoverPeek() {
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.hoverPeekSpring) {
            model.phase = .hoverPeek
        }
        syncPanelMousePassThrough()
    }

    private func expand() {
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()
        model.focusHUD = nil
        model.previewEvent = nil
        model.clockTick = Date()

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : Self.expandSpring) {
            model.phase = .expanded
        }
        syncPanelMousePassThrough()
        installDismissMonitors()
    }

    private func collapse(userInitiated: Bool = false) {
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()
        removeDismissMonitors()

        if userInitiated {
            suppressHoverUntil = CFAbsoluteTimeGetCurrent() + 0.35
            isPointerInsideIsland = false
        }

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.collapseSpring) {
            model.phase = .collapsed
        }
        model.focusHUD = nil
        model.previewEvent = nil
        syncPanelMousePassThrough()
    }

    private func handleScrollGesture(deltaY: CGFloat) {
        guard isStarted, isPointerInsideIsland else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastScrollGestureAt > 0.35 else { return }

        // Two-finger swipe down expands from hover/peek; swipe up collapses cleanly (Atoll / Alcove convention).
        if deltaY < -14 && model.phase != .expanded {
            lastScrollGestureAt = now
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            expand()
        } else if deltaY > 14 && model.phase == .expanded {
            lastScrollGestureAt = now
            collapse(userInitiated: true)
        }
    }

    private func presentPowerChangeHUD(connected: Bool, percent: Int) {
        guard isStarted, model.phase != .expanded else { return }
        hudDismissTask?.cancel()

        let hud = NotchFocusHUD(
            id: UUID(),
            symbolName: connected ? "bolt.fill" : "battery.75percent",
            tint: connected ? Color(red: 0.28, green: 0.88, blue: 0.48) : Color(red: 1.0, green: 0.68, blue: 0.24),
            title: appState.t(connected ? "notch.power.connected" : "notch.power.battery"),
            subtitle: "\(percent)%"
        )
        model.previewEvent = nil
        model.focusHUD = hud
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : Self.hudSpring) {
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

    private func presentFocusHUD(for focus: FocusModeState) {
        guard isStarted, model.phase != .expanded else { return }
        hudDismissTask?.cancel()

        let hud = NotchFocusHUD(
            id: UUID(),
            symbolName: focus.isActive ? focus.symbolName : "moon.zzz",
            tint: focus.isActive ? Self.color(for: focus.tint) : .secondary,
            title: focus.isActive ? focus.displayName : appState.t("notch.focus.off_title"),
            subtitle: appState.t(focus.isActive ? "notch.hud.enabled" : "notch.hud.disabled")
        )
        model.previewEvent = nil
        model.focusHUD = hud
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : Self.hudSpring) {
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

    private func presentSchedulePeek(for event: CalendarEventSummary, now: Date) {
        guard isStarted, model.phase != .expanded else { return }
        hudDismissTask?.cancel()
        model.clockTick = now
        model.focusHUD = nil
        model.previewEvent = event

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : Self.hudSpring) {
            model.phase = .schedulePeek
        }
        syncPanelMousePassThrough()
        schedulePreviewAutoDismiss(afterSeconds: 6.5)
    }

    private func schedulePreviewAutoDismiss(afterSeconds seconds: Double) {
        hudDismissTask?.cancel()
        let eventID = model.previewEvent?.id
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.model.phase == .schedulePeek, self.model.previewEvent?.id == eventID else { return }
            if !self.isPointerInsideIsland {
                self.collapse()
            }
        }
    }

    private func updateScheduleDigest(from events: [CalendarEventSummary]) {
        guard appState.prefs.notchShowCalendar else {
            model.scheduleDigest = .empty
            model.visibleEventCount = 0
            syncPanelMousePassThrough()
            return
        }
        let now = Date()
        model.clockTick = now
        let digest = NotchSchedulePlanner.evaluate(
            events: events,
            now: now,
            imminentLeadMinutes: 15,
            reminderLeadMinutes: 10,
            alreadyRemindedIDs: remindedEventIDs
        )
        model.scheduleDigest = digest
        model.visibleEventCount = min(2, digest.displayEvents.count)
        calendarMonitor.scheduleExactWake(at: digest.nextWakeDate)
        syncPanelMousePassThrough()

        if let due = digest.dueReminder {
            remindedEventIDs.insert(due.triggerKey)
            if remindedEventIDs.count > 96 {
                remindedEventIDs.removeFirst()
            }
            presentSchedulePeek(for: due.event, now: now)
        }
    }

    private func installDismissMonitors() {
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
            if event.keyCode == 53 { // Escape
                self?.collapse(userInitiated: true)
                return nil
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let g = globalClickMonitor {
            NSEvent.removeMonitor(g)
            globalClickMonitor = nil
        }
        if let k = localKeyMonitor {
            NSEvent.removeMonitor(k)
            localKeyMonitor = nil
        }
    }

    private func cancelPendingTimers() {
        hoverEnterTask?.cancel()
        hoverEnterTask = nil
        hoverAutoExpandTask?.cancel()
        hoverAutoExpandTask = nil
        hoverLeaveTask?.cancel()
        hoverLeaveTask = nil
        hudDismissTask?.cancel()
        hudDismissTask = nil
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

// MARK: - Gesture-Aware Non-Activating Notch Panel

@MainActor
private final class NotchGesturePanel: NSPanel {
    var onVerticalSwipeDelta: ((CGFloat) -> Void)?
    var onDirectNotchClick: (() -> Void)?

    // Allow placing flush with the absolute top edge of the display above the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func mouseDown(with event: NSEvent) {
        onDirectNotchClick?()
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            onVerticalSwipeDelta?(event.scrollingDeltaY)
        }
    }
}

// MARK: - Circular Schedule Countdown Ring

private struct ScheduleCountdownRing: View {
    let remainingFraction: Double
    let color: Color
    let size: CGFloat
    let lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.24), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(min(max(remainingFraction, 0.04), 1.0)))
                .stroke(
                    color,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Apple-Style Concave-Ear Peninsula Shape

private struct NotchPeninsulaShape: Shape {
    var topEarRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topEarRadius, bottomCornerRadius) }
        set {
            topEarRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let ear = min(topEarRadius, rect.width * 0.14, rect.height * 0.45)
        let br = min(bottomCornerRadius, (rect.width - ear * 2) * 0.45, rect.height * 0.65)
        var p = Path()

        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear, y: rect.minY + ear),
            control: CGPoint(x: rect.minX + ear, y: rect.minY)
        )
        p.addLine(to: CGPoint(x: rect.minX + ear, y: rect.maxY - br))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear + br, y: rect.maxY),
            control: CGPoint(x: rect.minX + ear, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX - ear - br, y: rect.maxY))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - ear, y: rect.maxY - br),
            control: CGPoint(x: rect.maxX - ear, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - ear, y: rect.minY)
        )
        p.closeSubpath()
        return p
    }
}

// MARK: - Minimalist Notch Island SwiftUI Surface

private struct NotchIslandSurfaceView: View {
    let appState: AppState
    let model: NotchIslandModel
    let onTapNotch: () -> Void
    let onOpenMainPopover: () -> Void
    let onOpenSettings: () -> Void
    let onTriggerMenuBarShelf: () -> Void
    let onRequestCalendarAccess: () -> Void
    let onCollapse: () -> Void

    private var earRadius: CGFloat {
        model.currentEarRadius
    }

    private var bottomRadius: CGFloat {
        switch model.phase {
        case .expanded: return 24
        case .schedulePeek: return 18
        case .hoverPeek: return 13
        case .focusHUD: return 14
        case .collapsed: return 10
        }
    }

    private var strokeOpacity: Double {
        switch model.phase {
        case .collapsed: return 0.0
        case .hoverPeek: return 0.14
        case .focusHUD, .schedulePeek: return 0.13
        case .expanded: return 0.12
        }
    }

    var body: some View {
        let shape = NotchPeninsulaShape(topEarRadius: earRadius, bottomCornerRadius: bottomRadius)
        let width = model.currentWidth
        let height = model.currentHeight

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                shape
                    .fill(Color.black)
                    .overlay(
                        shape
                            .stroke(
                                LinearGradient(
                                    colors: [.clear, .white.opacity(strokeOpacity)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.7
                            )
                    )
                    .shadow(
                        color: .black.opacity(model.phase == .collapsed ? 0.0 : 0.42),
                        radius: model.phase == .expanded ? 20 : (model.phase == .schedulePeek ? 14 : 8),
                        x: 0,
                        y: model.phase == .expanded ? 7 : 4
                    )

                switch model.phase {
                case .collapsed, .hoverPeek:
                    collapsedAndHoverContent
                case .focusHUD:
                    if let hud = model.focusHUD {
                        focusHUDStrip(hud)
                    }
                case .schedulePeek:
                    if let event = model.previewEvent {
                        subNotchSchedulePeek(event)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                case .expanded:
                    expandedContent
                        .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
                }
            }
            .frame(width: width, height: height)
            .clipShape(shape)
            .contentShape(Rectangle())
            .onTapGesture {
                if model.phase != .expanded {
                    onTapNotch()
                }
            }
            .offset(x: model.currentHorizontalOffset)

            Spacer(minLength: 0)
        }
        .frame(width: NotchIslandController.canvasWidth, height: NotchIslandController.canvasHeight, alignment: .top)
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Collapsed Ultra-Slim Left Ear Wing (22pt Ring Complication + Flush Right Edge)

    @ViewBuilder
    private var collapsedWingStrip: some View {
        if model.hasLeftEarBadge || model.hasRightEarBadge {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    if model.focusState.isActive {
                        Image(systemName: model.focusState.symbolName)
                            .symbolRenderingMode(.monochrome)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(NotchIslandController.color(for: model.focusState.tint))
                    }
                    if let urgent = model.scheduleDigest.urgentEvent {
                        let now = model.clockTick
                        let color = Color(red: urgent.colorRed, green: urgent.colorGreen, blue: urgent.colorBlue)
                        if urgent.isInProgress(at: now) {
                            // Larger 22pt circular countdown ring with crisp number centered inside (Apple Watch complication style)
                            ZStack {
                                ScheduleCountdownRing(
                                    remainingFraction: urgent.remainingFraction(at: now),
                                    color: color,
                                    size: 22,
                                    lineWidth: 2.2
                                )
                                Text(urgent.ringInsideRemainingLabel(at: now))
                                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            .frame(width: 22, height: 22)
                        } else {
                            // Imminent upcoming event: matching 22pt tinted circular countdown badge
                            ZStack {
                                Circle()
                                    .fill(color.opacity(0.20))
                                    .overlay(
                                        Circle()
                                            .stroke(color.opacity(0.75), lineWidth: 1.5)
                                    )
                                Text(urgent.ringInsideUpcomingLabel(at: now))
                                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            .frame(width: 22, height: 22)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.leading, earRadius)

                if model.hasHardwareNotch {
                    let rightHoverPad: CGFloat = model.phase == .hoverPeek ? NotchIslandModel.hoverHorizontalExpandPerSide : 0
                    Spacer()
                        .frame(width: model.notchWidth + rightHoverPad + earRadius)
                }
            }
            .frame(height: model.notchHeight)
        } else {
            Color.clear
                .frame(height: model.notchHeight)
        }
    }

    // MARK: - Collapsed + Hover Peek Shared Container (Zero Identity Flicker, Symmetrical Breath)

    private var collapsedAndHoverContent: some View {
        ZStack(alignment: .top) {
            collapsedWingStrip
            if model.phase == .hoverPeek {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Capsule()
                        .fill(Color.white.opacity(0.32))
                        .frame(width: 28, height: 2.5)
                        .padding(.bottom, 4.5)
                }
                .transition(.opacity)
            }
        }
        .frame(height: model.currentHeight)
    }

    // MARK: - Focus Mode Transient HUD

    private func focusHUDStrip(_ hud: NotchFocusHUD) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: hud.symbolName)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(hud.tint)
                Text(hud.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, earRadius + 11)

            Spacer()
                .frame(width: max(56, model.notchWidth - 20))

            Text(hud.subtitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.76))
                .monospacedDigit()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, earRadius + 11)
        }
        .frame(height: model.currentHeight)
    }

    // MARK: - Sub-Notch Synced iCalendar Alert Card (Drops Just Below the Notch)

    private func subNotchSchedulePeek(_ event: CalendarEventSummary) -> some View {
        let now = model.clockTick
        let color = Color(red: event.colorRed, green: event.colorGreen, blue: event.colorBlue)
        let secondsUntilStart = event.startDate.timeIntervalSince(now)
        let mins = max(0, event.minutesUntilStart(at: now))
        let displayLoc = event.displayLocation

        let subtitleLine: String = {
            if event.isAllDay {
                return "\(appState.t("notch.calendar.all_day")) · \(appState.t("notch.calendar.alarm_badge"))"
            }
            let timeRange = "\(Self.cachedTimeFormatter.string(from: event.startDate))–\(Self.cachedTimeFormatter.string(from: event.endDate))"
            if event.isInProgress(at: now) {
                return "\(timeRange) · \(appState.t("notch.calendar.in_progress"))"
            }
            if mins <= 1 {
                return "\(timeRange) · \(appState.t("notch.calendar.starting_now"))"
            }
            let lead = SysPulseFormat.remainingMinutes(secondsUntilStart, language: appState.language)
            return "\(timeRange) · \(appState.f("notch.calendar.starts_in_duration_fmt", lead))"
        }()

        let badgeText: String = {
            if event.isAllDay {
                return appState.t("notch.calendar.alarm_badge")
            }
            if event.isInProgress(at: now) || mins <= 1 {
                return appState.t("notch.calendar.now_short")
            }
            if mins >= 60 {
                let h = mins / 60
                let m = mins % 60
                return m == 0 ? "\(h)h" : "\(h)h\(m)"
            }
            return "\(mins)m"
        }()

        return HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 3.5, height: displayLoc != nil ? 42 : 30)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(event.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.96))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitleLine)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.64))
                    .monospacedDigit()
                    .lineLimit(1)
                if let loc = displayLoc {
                    HStack(spacing: 4) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(color.opacity(0.88))
                        Text(loc)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.56))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }

            Spacer(minLength: 4)

            if let url = event.meetingURL {
                Button(appState.t("notch.calendar.join")) {
                    SystemActions.openURLString(url)
                    onCollapse()
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(Color.accentColor.opacity(0.92))
                .clipShape(Capsule())
                .buttonStyle(.plain)
            } else {
                Text(badgeText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(color.opacity(0.18))
                    .clipShape(Capsule())
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            SystemActions.openCalendarApp()
            onCollapse()
        }
        .padding(.top, model.hasHardwareNotch ? max(model.notchHeight + 4, 34) : 10)
        .padding(.horizontal, earRadius + 15)
        .padding(.bottom, 12)
    }

    // MARK: - Expanded Minimalist Peninsula (Hardware-Notch Flanking Header + Airy Content)

    private var expandedContent: some View {
        let topBarHeight: CGFloat = model.hasHardwareNotch ? max(model.notchHeight, 32) : 30

        return VStack(alignment: .leading, spacing: 9) {
            // Tier 1: Flanking the hardware notch directly in the top-left & top-right ears (zero wasted top void)
            HStack(spacing: 0) {
                // Top-Left Ear: Active Focus pill or concise date
                HStack(spacing: 5) {
                    if model.focusState.isActive {
                        let tint = NotchIslandController.color(for: model.focusState.tint)
                        HStack(spacing: 4.5) {
                            Image(systemName: model.focusState.symbolName)
                                .symbolRenderingMode(.monochrome)
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(model.focusState.displayName)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundStyle(tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(tint.opacity(0.18))
                        .clipShape(Capsule())
                    } else {
                        Text(formattedShortDate)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if model.hasHardwareNotch {
                    Spacer()
                        .frame(width: model.notchWidth + 20)
                } else {
                    Spacer(minLength: 8)
                }

                // Top-Right Ear: Battery pill + Settings + Collapse
                HStack(spacing: 5) {
                    if appState.prefs.notchShowSystemPulse, let bat = appState.battery {
                        Button(action: onOpenMainPopover) {
                            HStack(spacing: 3) {
                                Image(systemName: Self.batterySymbolName(for: bat))
                                    .symbolRenderingMode(.palette)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(
                                        bat.isCharging ? Color.green : .white.opacity(0.88),
                                        .white.opacity(0.45)
                                    )
                                Text("\(bat.chargePercent)%")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.84))
                                    .appleNumericRoll(value: Double(bat.chargePercent))
                            }
                            .fixedSize()
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(appState.t("notch.action.open_syspulse"))
                    }

                    Button(action: onOpenSettings) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.66))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.09))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(appState.t("header.settings.help"))

                    Button(action: onCollapse) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.60))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.09))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(appState.t("notch.action.collapse"))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: topBarHeight)
            .padding(.top, model.hasHardwareNotch ? 0 : 6)

            // Tier 2: Airy Schedule Card (Hero current/next event + circular end countdown ring + quiet secondary line)
            if appState.prefs.notchShowCalendar {
                calendarCard
            }

            // Tier 3: Clean Single Footer Strip (CPU/RAM pulse + inline Alerts + Menu Bar Shelf trigger)
            HStack(spacing: 8) {
                if appState.prefs.notchShowSystemPulse, let v = appState.vitals {
                    Button(action: onOpenMainPopover) {
                        HStack(spacing: 8) {
                            HStack(spacing: 3.5) {
                                Image(systemName: "cpu")
                                    .symbolRenderingMode(.monochrome)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.55))
                                Text(String(format: "%.0f%%", v.cpuTotalPercent))
                                    .appleNumericRoll(value: v.cpuTotalPercent.rounded())
                            }
                            HStack(spacing: 3.5) {
                                Image(systemName: "memorychip")
                                    .symbolRenderingMode(.monochrome)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.55))
                                Text(String(format: "%.0f%%", v.memoryUsedPercent))
                                    .appleNumericRoll(value: v.memoryUsedPercent.rounded())
                            }
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.84))
                        .monospacedDigit()
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(appState.t("notch.action.open_syspulse"))
                }

                if let topAlert = appState.anomalies.first {
                    Button(action: onOpenMainPopover) {
                        HStack(spacing: 5.5) {
                            Circle()
                                .fill(topAlert.severity == .critical ? Color.red : Color.orange)
                                .frame(width: 6, height: 6)
                            Text(alertSummaryText)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.86))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background((topAlert.severity == .critical ? Color.red : Color.orange).opacity(0.14))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else if !appState.prefs.notchShowSystemPulse {
                    Button(action: onOpenMainPopover) {
                        HStack(spacing: 5) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.65))
                            Text(appState.t("notch.action.open_syspulse"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.72))
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                if appState.prefs.menuBarShelfMode != .off {
                    Button(action: onTriggerMenuBarShelf) {
                        HStack(spacing: 4) {
                            Image(systemName: appState.prefs.menuBarShelfMode == .bartenderBar ? "menubar.dock.rectangle" : "arrow.left.to.line")
                                .font(.system(size: 10.5, weight: .medium))
                            Text(shelfActionTitle)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, earRadius + 14)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var calendarCard: some View {
        let events = Array(model.scheduleDigest.displayEvents.prefix(2))
        let now = model.clockTick

        VStack(alignment: .leading, spacing: 9) {
            if model.calendarAccess != .authorized {
                HStack(spacing: 8) {
                    Image(systemName: "calendar")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.62))
                    Text(appState.t(model.calendarAccess == .denied ? "notch.calendar.denied_hint" : "notch.calendar.connect_hint"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(appState.t(model.calendarAccess == .denied ? "notch.calendar.open_settings" : "notch.calendar.connect")) {
                        onRequestCalendarAccess()
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.92))
                    .clipShape(Capsule())
                    .buttonStyle(.plain)
                }
            } else if let primary = events.first {
                let primaryColor = Color(red: primary.colorRed, green: primary.colorGreen, blue: primary.colorBlue)

                // Hero current / next event row
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(primaryColor)
                        .frame(width: 3.5, height: 34)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(primary.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.96))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(primaryEventSubtitle(primary, now: now))
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.58))
                            .monospacedDigit()
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    if let url = primary.meetingURL {
                        Button(appState.t("notch.calendar.join")) {
                            SystemActions.openURLString(url)
                            onCollapse()
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.92))
                        .clipShape(Capsule())
                        .buttonStyle(.plain)
                    } else if primary.isInProgress(at: now) {
                        // Circular end-time countdown ring for in-progress event
                        ZStack {
                            ScheduleCountdownRing(
                                remainingFraction: primary.remainingFraction(at: now),
                                color: primaryColor,
                                size: 36,
                                lineWidth: 3.0
                            )
                            Text(primary.compactRemainingLabel(at: now))
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    } else if !primary.isAllDay && primary.minutesUntilStart(at: now) <= 90 {
                        Text("\(max(1, primary.minutesUntilStart(at: now)))m")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(primaryColor)
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(primaryColor.opacity(0.18))
                            .clipShape(Capsule())
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.36))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    SystemActions.openCalendarApp()
                    onCollapse()
                }

                // Quiet single-line secondary upcoming preview (keeps visual density calm)
                if events.count >= 2 {
                    let next = events[1]
                    let nextColor = Color(red: next.colorRed, green: next.colorGreen, blue: next.colorBlue)

                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 0.7)

                    HStack(spacing: 7) {
                        Circle()
                            .fill(nextColor)
                            .frame(width: 5.5, height: 5.5)
                        Text(next.isAllDay ? appState.t("notch.calendar.all_day") : Self.cachedTimeFormatter.string(from: next.startDate))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .monospacedDigit()
                        Text(next.title)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        SystemActions.openCalendarApp()
                        onCollapse()
                    }
                }
            } else {
                Button {
                    SystemActions.openCalendarApp()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "calendar")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.55))
                        Text(appState.t("notch.calendar.empty"))
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.65))
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    // MARK: - Formatting Helpers

    private static let cachedTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let cachedZhShortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh-Hans")
        f.setLocalizedDateFormatFromTemplate("MMMd EEE")
        return f
    }()

    private static let cachedEnShortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en")
        f.setLocalizedDateFormatFromTemplate("MMMd EEE")
        return f
    }()

    private var formattedShortDate: String {
        let code = AppLanguage.resolveCode(for: appState.language)
        let formatter = (code == "zh-Hans") ? Self.cachedZhShortDateFormatter : Self.cachedEnShortDateFormatter
        return formatter.string(from: model.clockTick)
    }

    private var alertSummaryText: String {
        if appState.criticalAnomalyCount > 0 && appState.warningAnomalyCount > 0 {
            return "\(appState.f("health.critical_short_fmt", appState.criticalAnomalyCount)) · \(appState.f("health.warning_short_fmt", appState.warningAnomalyCount))"
        }
        if appState.criticalAnomalyCount > 0 {
            return appState.f("health.critical_count", appState.criticalAnomalyCount)
        }
        return appState.f("health.warning_count", appState.warningAnomalyCount)
    }

    private var shelfActionTitle: String {
        if appState.prefs.menuBarShelfMode == .bartenderBar {
            return appState.t("notch.action.overflow_bar")
        }
        return appState.t(appState.isYieldingMenuBarSpace ? "settings.shelf.restore_now" : "notch.action.yield_bar")
    }

    private static func batterySymbolName(for bat: BatteryTelemetry) -> String {
        if bat.isCharging { return "battery.100percent.bolt" }
        switch bat.chargePercent {
        case ..<15: return "battery.0percent"
        case 15..<40: return "battery.25percent"
        case 40..<65: return "battery.50percent"
        case 65..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private func primaryEventSubtitle(_ event: CalendarEventSummary, now: Date) -> String {
        let locSuffix = event.displayLocation.map { " · \($0)" } ?? ""
        if event.isAllDay {
            return appState.t("notch.calendar.all_day") + locSuffix
        }
        let range = "\(Self.cachedTimeFormatter.string(from: event.startDate))–\(Self.cachedTimeFormatter.string(from: event.endDate))"
        if event.isInProgress(at: now) {
            let remText = SysPulseFormat.remainingMinutes(event.remainingSeconds(at: now), language: appState.language)
            return "\(range)\(locSuffix) · \(appState.f("notch.calendar.ends_in_fmt", remText))"
        }
        let mins = event.minutesUntilStart(at: now)
        if mins <= 90 {
            return "\(range)\(locSuffix) · \(appState.f("notch.calendar.in_minutes_fmt", max(1, mins)))"
        }
        return range + locSuffix
    }
}

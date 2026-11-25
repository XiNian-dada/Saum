import AppKit
import Observation
import SwiftUI
import SysPulseCore

/// Transient HUD payload shown briefly in the Notch Island ear wings (e.g. Focus toggle or imminent calendar event).
struct NotchTransientHUD: Equatable {
    enum Kind: Equatable {
        case focusEntered
        case focusExited
        case calendarReminder
    }

    let id: UUID
    let kind: Kind
    let symbolName: String
    let tint: Color
    let title: String
    let subtitle: String
}

/// Presentation phase of the Notch Island.
enum NotchIslandPhase: Equatable {
    case collapsed
    case hud
    case expanded
}

/// Observable view model driving the SwiftUI Notch Island surface with minimal redraw surface.
@MainActor
@Observable
final class NotchIslandModel {
    var hasHardwareNotch: Bool = true
    var notchWidth: CGFloat = 186
    var notchHeight: CGFloat = 32
    var phase: NotchIslandPhase = .collapsed
    var focusState: FocusModeState = .inactive
    var scheduleDigest: NotchScheduleDigest = .empty
    var calendarAccess: CalendarAccessStatus = .notDetermined
    var transientHUD: NotchTransientHUD?

    var hasLeftEarBadge: Bool {
        focusState.isActive
    }

    var hasRightEarBadge: Bool {
        scheduleDigest.urgentEvent != nil
    }

    /// Logical island width in points for the current presentation phase.
    var currentWidth: CGFloat {
        switch phase {
        case .expanded:
            return max(396, notchWidth + 190)
        case .hud:
            return max(notchWidth + 168, 344)
        case .collapsed:
            if hasLeftEarBadge || hasRightEarBadge {
                // Keep ear wings symmetrical around the physical notch so the cutout stays dead-center.
                let extraPerSide: CGFloat = hasRightEarBadge ? 54 : 36
                return notchWidth + extraPerSide * 2
            }
            return notchWidth
        }
    }

    var hasActiveAlertsHint: Bool = false
    var showCalendarSection: Bool = true
    var visibleEventCount: Int = 0

    /// Logical island height in points for the current presentation phase.
    var currentHeight: CGFloat {
        switch phase {
        case .expanded:
            let topPad: CGFloat = hasHardwareNotch ? max(notchHeight + 2, 30) : 12
            let headerAndFooter: CGFloat = 68
            let calendarHeight: CGFloat = showCalendarSection ? (visibleEventCount >= 2 ? 84 : 46) : 0
            let alertHeight: CGFloat = hasActiveAlertsHint ? 36 : 0
            return topPad + headerAndFooter + calendarHeight + alertHeight
        case .hud:
            return max(notchHeight, 36)
        case .collapsed:
            return notchHeight
        }
    }
}

/// Manages the minimalist pure-black Notch Island (`NSPanel`), hardware notch geometry tracking,
/// Focus/Calendar monitors, and 120Hz hit-tested hover/click expansion without animating `NSWindow.frame`.
@MainActor
final class NotchIslandController {
    static let canvasWidth: CGFloat = 456
    static let canvasHeight: CGFloat = 272

    private let appState: AppState
    let model = NotchIslandModel()

    var onOpenMainPopover: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onTriggerMenuBarShelf: (() -> Void)?

    private let focusMonitor: FocusModeMonitor
    private let calendarMonitor = CalendarEventMonitor()

    private var panel: NSPanel?
    private var hostView: NotchPassthroughHostView?
    private var screenObserver: NSObjectProtocol?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var hoverExpandTask: Task<Void, Never>?
    private var hoverCollapseTask: Task<Void, Never>?
    private var hudDismissTask: Task<Void, Never>?
    private var remindedEventIDs: Set<String> = []
    private var isStarted = false
    private var lastSyncedShowCalendar: Bool?
    private var lastSyncedLanguage: AppLanguage?
    private var lastSyncedHasAlerts: Bool?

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
            self.syncHitRect()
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
                var needsHitSync = false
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
                    needsHitSync = true
                }
                let hasAlerts = !appState.anomalies.isEmpty
                if lastSyncedHasAlerts != hasAlerts {
                    lastSyncedHasAlerts = hasAlerts
                    model.hasActiveAlertsHint = hasAlerts
                    needsHitSync = true
                }
                if needsHitSync {
                    syncHitRect()
                }
            }
        } else if isStarted {
            lastSyncedShowCalendar = nil
            lastSyncedLanguage = nil
            lastSyncedHasAlerts = nil
            stop()
        }
    }

    func syncDynamicTelemetryHints() {
        guard isStarted else { return }
        let hasAlerts = !appState.anomalies.isEmpty
        if lastSyncedHasAlerts != hasAlerts {
            lastSyncedHasAlerts = hasAlerts
            model.hasActiveAlertsHint = hasAlerts
            syncHitRect()
        }
    }

    func refreshPermissions() {
        // Avoid eagerly loading EventKit when the Notch Island or Calendar module is turned off.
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

    var isPanelAlive: Bool {
        panel != nil
    }

    var panelContentViewForBench: NSView? {
        panel?.contentView
    }

    func previewExpand() {
        guard isStarted else { return }
        expand(immediate: true)
    }

    func previewCollapse() {
        guard isStarted else { return }
        collapse()
    }

    func injectBenchSampleData(focusActive: Bool, sampleEvents: [CalendarEventSummary]) {
        guard isStarted else { return }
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
            now: Date(),
            imminentLeadMinutes: 15,
            reminderLeadMinutes: 10
        )
        model.scheduleDigest = digest
        model.visibleEventCount = min(2, digest.displayEvents.count)
        syncHitRect()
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

    func stop() {
        guard isStarted else { return }
        isStarted = false
        cancelPendingTimers()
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
        hostView = nil
        remindedEventIDs.removeAll(keepingCapacity: false)
        model.phase = .collapsed
        model.transientHUD = nil
        model.scheduleDigest = .empty
        model.visibleEventCount = 0
        CATransaction.flush()
    }

    // MARK: - Lifecycle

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
        model.hasActiveAlertsHint = !appState.anomalies.isEmpty

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateScreenGeometry()
                self?.positionPanel()
                self?.syncHitRect()
            }
        }

        positionPanel()
        syncHitRect()
        panel?.orderFrontRegardless()
    }

    private func ensurePanel() {
        if panel != nil { return }

        let rect = NSRect(x: 0, y: 0, width: Self.canvasWidth, height: Self.canvasHeight)
        let p = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isMovable = false
        p.ignoresMouseEvents = false

        let rootSwiftUI = NotchIslandSurfaceView(
            appState: appState,
            model: model,
            onToggleExpand: { [weak self] in
                guard let self else { return }
                if self.model.phase == .expanded {
                    self.collapse()
                } else {
                    self.expand(immediate: true)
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
                self?.collapse()
            }
        )

        let hosting = NSHostingView(rootView: rootSwiftUI)
        hosting.frame = rect
        hosting.autoresizingMask = [.width, .height]

        let passthrough = NotchPassthroughHostView(frame: rect)
        passthrough.autoresizingMask = [.width, .height]
        passthrough.addSubview(hosting)
        passthrough.onHoverChanged = { [weak self] hovering in
            self?.handleHoverChange(hovering)
        }

        p.contentView = passthrough
        self.hostView = passthrough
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
        model.notchHeight = geo.notchHeight
    }

    private func positionPanel() {
        guard let p = panel, let screen = targetNotchScreen() else { return }
        let originX = round(screen.frame.midX - Self.canvasWidth * 0.5)
        let originY = round(screen.frame.maxY - Self.canvasHeight)
        p.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    private func targetNotchScreen() -> NSScreen? {
        // Prefer the built-in display with a physical notch if present, else main screen.
        if let notched = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil && $0.auxiliaryTopRightArea != nil }) {
            return notched
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    // MARK: - Hover / Expand / Collapse & HUD State Machine

    private func handleHoverChange(_ hovering: Bool) {
        if hovering {
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil

            guard appState.prefs.notchHoverToExpand, model.phase != .expanded else { return }
            hoverExpandTask?.cancel()
            hoverExpandTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(185))
                guard !Task.isCancelled, let self, self.isStarted else { return }
                self.expand(immediate: false)
            }
        } else {
            hoverExpandTask?.cancel()
            hoverExpandTask = nil

            guard model.phase == .expanded else { return }
            hoverCollapseTask?.cancel()
            hoverCollapseTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(230))
                guard !Task.isCancelled, let self, self.isStarted else { return }
                self.collapse()
            }
        }
    }

    private func expand(immediate: Bool) {
        hoverExpandTask?.cancel()
        hoverCollapseTask?.cancel()
        hudDismissTask?.cancel()
        model.transientHUD = nil

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion || immediate == false {
            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.28, bounce: 0.14)) {
                model.phase = .expanded
            }
        } else {
            withAnimation(.spring(duration: 0.26, bounce: 0.14)) {
                model.phase = .expanded
            }
        }
        syncHitRect()
        installDismissMonitors()
    }

    private func collapse() {
        hoverExpandTask?.cancel()
        hoverCollapseTask?.cancel()
        removeDismissMonitors()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.22, bounce: 0.0)) {
            model.phase = .collapsed
        }
        syncHitRect()
    }

    private func presentFocusHUD(for focus: FocusModeState) {
        guard isStarted, model.phase != .expanded else { return }
        let hud = NotchTransientHUD(
            id: UUID(),
            kind: focus.isActive ? .focusEntered : .focusExited,
            symbolName: focus.isActive ? focus.symbolName : "moon.zzz",
            tint: focus.isActive ? Self.color(for: focus.tint) : .secondary,
            title: focus.isActive ? focus.displayName : appState.t("notch.focus.off_title"),
            subtitle: appState.t(focus.isActive ? "notch.hud.enabled" : "notch.hud.disabled")
        )
        showTransientHUD(hud, durationSeconds: 2.8)
    }

    private func presentCalendarHUD(for event: CalendarEventSummary, now: Date) {
        guard isStarted, model.phase != .expanded else { return }
        let mins = max(0, event.minutesUntilStart(at: now))
        let subtitle = mins <= 1
            ? appState.t("notch.calendar.starting_now")
            : appState.f("notch.calendar.in_minutes_fmt", mins)
        let color = Color(red: event.colorRed, green: event.colorGreen, blue: event.colorBlue)
        let hud = NotchTransientHUD(
            id: UUID(),
            kind: .calendarReminder,
            symbolName: "calendar",
            tint: color,
            title: event.title,
            subtitle: subtitle
        )
        showTransientHUD(hud, durationSeconds: 3.6)
    }

    private func showTransientHUD(_ hud: NotchTransientHUD, durationSeconds: Double) {
        hudDismissTask?.cancel()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.transientHUD = hud
        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.28, bounce: 0.12)) {
            model.phase = .hud
        }
        syncHitRect()

        let hudID = hud.id
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(durationSeconds))
            guard !Task.isCancelled, let self, self.model.transientHUD?.id == hudID else { return }
            if self.model.phase == .hud {
                let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.22, bounce: 0.0)) {
                    self.model.phase = .collapsed
                }
                self.model.transientHUD = nil
                self.syncHitRect()
            }
        }
    }

    private func updateScheduleDigest(from events: [CalendarEventSummary]) {
        guard appState.prefs.notchShowCalendar else {
            model.scheduleDigest = .empty
            model.visibleEventCount = 0
            syncHitRect()
            return
        }
        let now = Date()
        let digest = NotchSchedulePlanner.evaluate(
            events: events,
            now: now,
            imminentLeadMinutes: 15,
            reminderLeadMinutes: 10,
            alreadyRemindedIDs: remindedEventIDs
        )
        model.scheduleDigest = digest
        model.visibleEventCount = min(2, digest.displayEvents.count)
        syncHitRect()

        if let reminder = digest.reminderEvent {
            remindedEventIDs.insert(reminder.id)
            if remindedEventIDs.count > 64 {
                remindedEventIDs.removeFirst()
            }
            presentCalendarHUD(for: reminder, now: now)
        }
    }

    private func syncHitRect() {
        guard let hostView else { return }
        let w = model.currentWidth + (model.phase == .expanded ? 12 : 6)
        let h = model.currentHeight + (model.phase == .expanded ? 10 : 4)
        let x = (Self.canvasWidth - w) * 0.5
        // Cocoa coordinates inside hostView: origin is bottom-left, top edge is `canvasHeight`.
        let y = Self.canvasHeight - h
        hostView.activeRect = CGRect(x: x, y: y, width: w, height: h)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.collapse()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.collapse()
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
        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
        hudDismissTask?.cancel()
        hudDismissTask = nil
    }

    static func color(for token: FocusTintToken) -> Color {
        switch token {
        case .indigo: return Color(red: 0.45, green: 0.48, blue: 1.0)
        case .blue: return Color(red: 0.30, green: 0.65, blue: 1.0)
        case .purple: return Color(red: 0.72, green: 0.48, blue: 1.0)
        case .teal: return Color(red: 0.30, green: 0.82, blue: 0.85)
        case .green: return Color(red: 0.28, green: 0.86, blue: 0.48)
        case .orange: return Color(red: 1.0, green: 0.65, blue: 0.22)
        }
    }
}

// MARK: - Precision Hit-Test Passthrough Host View

@MainActor
private final class NotchPassthroughHostView: NSView {
    var activeRect: CGRect = .zero {
        didSet {
            if activeRect != oldValue {
                updateTrackingAreas()
            }
        }
    }
    var onHoverChanged: ((Bool) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var isHovered = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard activeRect.contains(point) else {
            return nil
        }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        guard !activeRect.isEmpty else { return }
        let area = NSTrackingArea(
            rect: activeRect,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHovered else { return }
        isHovered = true
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        onHoverChanged?(false)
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

        // Start at top-left outer ear tip (flush with the top display edge).
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Concave left ear curving smoothly downward into the vertical left wall.
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear, y: rect.minY + ear),
            control: CGPoint(x: rect.minX + ear, y: rect.minY)
        )
        // Left vertical edge down to bottom-left corner.
        p.addLine(to: CGPoint(x: rect.minX + ear, y: rect.maxY - br))
        // Bottom-left continuous curve.
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear + br, y: rect.maxY),
            control: CGPoint(x: rect.minX + ear, y: rect.maxY)
        )
        // Bottom horizontal edge.
        p.addLine(to: CGPoint(x: rect.maxX - ear - br, y: rect.maxY))
        // Bottom-right continuous curve.
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - ear, y: rect.maxY - br),
            control: CGPoint(x: rect.maxX - ear, y: rect.maxY)
        )
        // Right vertical edge back up toward top-right ear.
        p.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear))
        // Concave right ear flaring smoothly outward into top display edge.
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - ear, y: rect.minY)
        )
        p.closeSubpath()
        return p
    }
}

// MARK: - Minimalist Notch Island SwiftUI View

private struct NotchIslandSurfaceView: View {
    let appState: AppState
    let model: NotchIslandModel
    let onToggleExpand: () -> Void
    let onOpenMainPopover: () -> Void
    let onOpenSettings: () -> Void
    let onTriggerMenuBarShelf: () -> Void
    let onRequestCalendarAccess: () -> Void
    let onCollapse: () -> Void

    private var earRadius: CGFloat {
        model.phase == .expanded ? 12 : 7
    }

    private var bottomRadius: CGFloat {
        switch model.phase {
        case .expanded: return 22
        case .hud: return 14
        case .collapsed: return 10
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
                                    colors: [
                                        .clear,
                                        .white.opacity(model.phase == .collapsed ? 0.0 : 0.11)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.7
                            )
                    )
                    .shadow(
                        color: .black.opacity(model.phase == .collapsed ? 0.0 : 0.42),
                        radius: model.phase == .expanded ? 18 : 10,
                        x: 0,
                        y: model.phase == .expanded ? 6 : 3
                    )

                switch model.phase {
                case .collapsed:
                    collapsedWingStrip
                case .hud:
                    if let hud = model.transientHUD {
                        transientHUDStrip(hud)
                    }
                case .expanded:
                    expandedContent
                        .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
                }
            }
            .frame(width: width, height: height)
            .clipShape(shape)
            .contentShape(shape)
            .onTapGesture {
                if model.phase != .expanded {
                    onToggleExpand()
                }
            }

            Spacer(minLength: 0)
        }
        .frame(width: NotchIslandController.canvasWidth, height: NotchIslandController.canvasHeight, alignment: .top)
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Collapsed Ear Wings (Zero Clutter)

    @ViewBuilder
    private var collapsedWingStrip: some View {
        if model.hasLeftEarBadge || model.hasRightEarBadge {
            HStack(spacing: 0) {
                // Left ear wing: subtle Focus indicator
                HStack(spacing: 4) {
                    if model.focusState.isActive {
                        Image(systemName: model.focusState.symbolName)
                            .symbolRenderingMode(.monochrome)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(NotchIslandController.color(for: model.focusState.tint))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, earRadius + 9)

                // Hardware camera notch dead-zone
                Spacer()
                    .frame(width: model.notchWidth)

                // Right ear wing: subtle imminent calendar countdown
                HStack(spacing: 4) {
                    if let urgent = model.scheduleDigest.urgentEvent {
                        let now = Date()
                        Circle()
                            .fill(Color(red: urgent.colorRed, green: urgent.colorGreen, blue: urgent.colorBlue))
                            .frame(width: 5.5, height: 5.5)
                        Text(compactCountdown(for: urgent, now: now))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, earRadius + 9)
            }
            .frame(height: model.notchHeight)
        } else {
            Color.clear
                .frame(height: model.notchHeight)
        }
    }

    // MARK: - Transient HUD Strip (Focus Enter/Exit & Calendar Reminder)

    private func transientHUDStrip(_ hud: NotchTransientHUD) -> some View {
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
            .padding(.leading, earRadius + 10)

            Spacer()
                .frame(width: max(48, model.notchWidth - 24))

            Text(hud.subtitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.76))
                .monospacedDigit()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, earRadius + 10)
        }
        .frame(height: model.currentHeight)
    }

    // MARK: - Expanded Minimalist Peninsula

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Top bar nestled cleanly beneath the physical notch
            HStack(spacing: 8) {
                if model.focusState.isActive {
                    let tint = NotchIslandController.color(for: model.focusState.tint)
                    HStack(spacing: 5) {
                        Image(systemName: model.focusState.symbolName)
                            .symbolRenderingMode(.monochrome)
                            .font(.system(size: 11, weight: .semibold))
                        Text(model.focusState.displayName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(tint.opacity(0.18))
                    .clipShape(Capsule())
                } else {
                    Text(formattedHeaderDate)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))
                        .monospacedDigit()
                }

                Spacer(minLength: 4)

                if appState.prefs.notchShowSystemPulse {
                    Button(action: onOpenMainPopover) {
                        HStack(spacing: 5) {
                            if appState.criticalAnomalyCount > 0 || appState.warningAnomalyCount > 0 {
                                Circle()
                                    .fill(appState.criticalAnomalyCount > 0 ? Color.red : Color.orange)
                                    .frame(width: 5.5, height: 5.5)
                            }
                            Text(compactCPURAMLine)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.76))
                                .monospacedDigit()
                                .lineLimit(1)
                            if let bat = appState.battery {
                                Text("·")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.45))
                                Image(systemName: Self.batterySymbolName(for: bat))
                                    .symbolRenderingMode(.palette)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(
                                        bat.isCharging ? Color.green : .white.opacity(0.92),
                                        .white.opacity(0.55)
                                    )
                                Text("\(bat.chargePercent)%")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.80))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(appState.t("notch.action.open_syspulse"))
                }

                Button(action: onOpenSettings) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help(appState.t("header.settings.help"))
            }

            // Schedule Section
            if appState.prefs.notchShowCalendar {
                calendarCard
            }

            // Compact Alert Strip (only shown when active alerts exist)
            if let topAlert = appState.anomalies.first {
                Button(action: onOpenMainPopover) {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(topAlert.severity == .critical ? Color.red : Color.orange)
                            .frame(width: 6, height: 6)
                        Text(topAlert.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if appState.anomalies.count > 1 {
                            Text("+\(appState.anomalies.count - 1)")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.62))
                                .monospacedDigit()
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background((topAlert.severity == .critical ? Color.red : Color.orange).opacity(0.16))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            // Minimal Bottom Action Strip
            HStack(spacing: 8) {
                Button(action: onOpenMainPopover) {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(appState.t("notch.action.open_syspulse"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.75))
                }
                .buttonStyle(.plain)

                Spacer()

                if appState.prefs.menuBarShelfMode != .off {
                    Button(action: onTriggerMenuBarShelf) {
                        HStack(spacing: 4) {
                            Image(systemName: appState.prefs.menuBarShelfMode == .bartenderBar ? "menubar.dock.rectangle" : "arrow.left.to.line")
                                .font(.system(size: 10.5, weight: .medium))
                            Text(shelfActionTitle)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.78))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onCollapse) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.07))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help(appState.t("notch.action.collapse"))
            }
        }
        .padding(.top, model.hasHardwareNotch ? max(model.notchHeight + 2, 30) : 12)
        .padding(.horizontal, earRadius + 14)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var calendarCard: some View {
        let events = Array(model.scheduleDigest.displayEvents.prefix(2))
        VStack(alignment: .leading, spacing: 6) {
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
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.92))
                    .clipShape(Capsule())
                    .buttonStyle(.plain)
                }
            } else if events.isEmpty {
                Button {
                    SystemActions.openCalendarApp()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "calendar")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.55))
                        Text(appState.t("notch.calendar.empty"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.65))
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                let now = Date()
                ForEach(events) { event in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color(red: event.colorRed, green: event.colorGreen, blue: event.colorBlue))
                            .frame(width: 3, height: 24)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(event.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.95))
                                .lineLimit(1)
                            Text(eventTimeSubtitle(event, now: now))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.58))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)

                        if let url = event.meetingURL {
                            Button(appState.t("notch.calendar.join")) {
                                SystemActions.openURLString(url)
                                onCollapse()
                            }
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.accentColor.opacity(0.9))
                            .clipShape(Capsule())
                            .buttonStyle(.plain)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.38))
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        SystemActions.openCalendarApp()
                        onCollapse()
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    // MARK: - Formatting Helpers

    private static let cachedTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let cachedZhHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh-Hans")
        f.setLocalizedDateFormatFromTemplate("MMMd EEE HH:mm")
        return f
    }()

    private static let cachedEnHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en")
        f.setLocalizedDateFormatFromTemplate("MMMd EEE HH:mm")
        return f
    }()

    private var formattedHeaderDate: String {
        let code = AppLanguage.resolveCode(for: appState.language)
        let formatter = (code == "zh-Hans") ? Self.cachedZhHeaderFormatter : Self.cachedEnHeaderFormatter
        return formatter.string(from: Date())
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

    private var compactCPURAMLine: String {
        guard let v = appState.vitals else { return "SysPulse" }
        return String(format: "CPU %.0f%% · RAM %.0f%%", v.cpuTotalPercent, v.memoryUsedPercent)
    }

    private var shelfActionTitle: String {
        if appState.prefs.menuBarShelfMode == .bartenderBar {
            return appState.t("notch.action.overflow_bar")
        }
        return appState.t(appState.isYieldingMenuBarSpace ? "settings.shelf.restore_now" : "notch.action.yield_bar")
    }

    private func compactCountdown(for event: CalendarEventSummary, now: Date) -> String {
        if event.isInProgress(at: now) {
            return appState.t("notch.calendar.now_short")
        }
        let mins = max(1, event.minutesUntilStart(at: now))
        return "\(mins)m"
    }

    private func eventTimeSubtitle(_ event: CalendarEventSummary, now: Date) -> String {
        if event.isAllDay {
            return appState.t("notch.calendar.all_day")
        }
        let range = "\(Self.cachedTimeFormatter.string(from: event.startDate))–\(Self.cachedTimeFormatter.string(from: event.endDate))"
        if event.isInProgress(at: now) {
            return "\(range) · \(appState.t("notch.calendar.in_progress"))"
        }
        let mins = event.minutesUntilStart(at: now)
        if mins <= 60 {
            return "\(range) · \(appState.f("notch.calendar.in_minutes_fmt", max(1, mins)))"
        }
        return range
    }
}

import AppKit
import Observation
import OSLog
import QuickLookThumbnailing
import SwiftUI
import SaumCore
import UniformTypeIdentifiers

/// Transient Focus HUD payload shown symmetrically in the Notch Island ear wings.
struct NotchFocusHUD: Equatable {
    let id: UUID
    let symbolName: String
    let tint: Color
    let title: String
    let subtitle: String
    let motionKind: NotchHUDMotionKind
    let preferredWingWidth: CGFloat

    static let iconWidth: CGFloat = 20
    static let spacing: CGFloat = 6
    static let outerInset: CGFloat = 22
    static let cutoutInset: CGFloat = 10
    static let fontSize: CGFloat = 11.5

    init(
        id: UUID,
        symbolName: String,
        tint: Color,
        title: String,
        subtitle: String,
        motionKind: NotchHUDMotionKind = .focusOn
    ) {
        self.id = id
        self.symbolName = symbolName
        self.tint = tint
        self.title = title
        self.subtitle = subtitle
        self.motionKind = motionKind
        let titleWidth = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: Self.fontSize, weight: .semibold)]).width
        let valueWidth = (subtitle as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: Self.fontSize, weight: .medium)]).width
        preferredWingWidth = ceil(max(titleWidth + Self.iconWidth + Self.spacing, valueWidth) + Self.outerInset + Self.cutoutInset)
    }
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
    case usbConnection
    case audioConnection
    /// Interactive AirPods case-open proximity showcase that shrinks & glides into `.audioConnection` on in-ear detection.
    case airPodsShowcase
    /// Gentle daily morning / midday / afternoon-evening weather greeting card.
    case weatherGreeting
    /// Apple liquid volume & mute capsule strip anchored around the hardware notch.
    case volumeHUD
    /// Unified concentric system event card (battery milestones, Bluetooth HID peripherals, network/hotspot, focus timer complete).
    case systemEvent
    /// Vertically expanding Apple-style notification stack anchored seamlessly beneath the hardware notch.
    case notificationStack
    /// Zero-overhead file drop shelf for stowing and dragging files across windows.
    case dropShelf
    /// Sanctioned, zero-polling Now Playing music controller card (Apple Music & Spotify).
    case nowPlaying
    /// Full breathing-room minimalist expanded peninsula.
    case expanded
}

enum NotchPreviewEffect: String, CaseIterable {
    case hover, expand, collapse
    case focusWork, focusDND, focusOff
    case notification, notificationPair, notificationBurst, alert
    case schedule, countdown
    case powerConnected, powerDisconnected, batteryLimitReached, batteryLow
    case capsOn, capsOff
    case usbDrive, usbIPhone, usbIPad, usbDevice, usbEject, usbDisconnect, usbUnsafeRemoval, displayConnect, displayDisconnect
    case headphonesConnect, airPodsConnect, airPodsCaseOpen, airPodsGen4Connect, airPodsMaxConnect, beatsConnect, airPodsListeningMode
    case bluetoothKeyboard, bluetoothMouse
    case volumeUp, volumeMute, brightnessDisplay
    case privacyCamera, privacyMic
    case networkHotspot, networkOffline
    case weatherSunny, weatherRainCold
    case timerComplete
    case dropShelf
    case nowPlaying

    var titleKey: String {
        switch self {
        case .expand: "settings.notch.preview_expand"
        case .focusWork: "notch.focus.work"
        case .focusDND: "notch.focus.dnd"
        case .notification: "settings.notch.preview_notif_single"
        case .notificationBurst: "settings.notch.preview_notif_stack"
        case .schedule: "settings.notch.preview_schedule"
        case .powerConnected: "notch.power.connected"
        case .powerDisconnected: "notch.power.battery"
        default: "settings.notch.preview.\(rawValue)"
        }
    }
}

struct NotchNotificationRow: Identifiable {
    let item: NotchNotificationItem
    var icon: NSImage?
    var id: String { item.id }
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
    var restingSideClearance: CGFloat = .greatestFiniteMagnitude
    var phase: NotchIslandPhase = .collapsed
    var focusState: FocusModeState = .inactive
    var isCapsLockActive: Bool = false
    var privacySensorSnapshot: PrivacySensorSnapshot = PrivacySensorSnapshot()
    var scheduleDigest: NotchScheduleDigest = .empty
    /// Complete 7-day recent agendas (`-1...5`: yesterday through +5 days) for vertical & horizontal browsing.
    var dayAgendas: [NotchDayAgenda] = []
    /// Active day offset currently viewed inside the expanded Notch Island (`0` = today; resets to `0` on collapse).
    var selectedDayOffset: Int = 0
    /// Horizontal slide direction (`+1` moving forward in days, `-1` moving backward) for directional day transitions.
    var daySlideDirection: Int = 1
    var calendarAccess: CalendarAccessStatus = .notDetermined
    var usbLayout: NotchUSBLayout?
    var usbNotice: USBConnectionNotice?
    var audioNotice: NotchAudioNotice?
    var audioInitialPose: NotchAudioNotice.Placement?
    var audioPlacementSteps: [NotchAudioNotice.Placement] = []
    var audioWingWidth: CGFloat?
    var audioDetailsRevealed = false
    var reduceAudioPreviewMotion = false
    var airPodsShowcase: AirPodsProximityMonitor.ShowcaseUpdate?
    var airPodsShowcaseMorphing = false
    var airPodsShowcaseConnecting = false
    var airPodsShowcaseTargetWingWidth: CGFloat?
    var weatherNotice: WeatherGreetingNotice?
    var weatherWingWidth: CGFloat?
    var weatherDetailsRevealed = false
    var volumeState: NotchVolumeState?
    var volumeBoundaryImpulse: Int = 0
    var systemEvent: NotchSystemEventPayload?
    var systemEventWingWidth: CGFloat?
    var systemEventDetailsRevealed = false
    var activeTimer: NotchTimerState?
    var showTimerPresetBar: Bool = false
    var dropShelfItems: [NotchDropItem] = []
    var dropShelfIcons: [UUID: NSImage] = [:]
    var dropShelfThumbnailIDs: Set<UUID> = []
    var isDropTargeted: Bool = false
    var showLyrics = false
    var showCollapsedLyrics = false
    var nowPlayingTrack: NowPlayingTrack?
    var nowPlayingArtwork: NSImage?
    var nowPlayingAccentColor: NSColor = NSColor(red: 0.98, green: 0.30, blue: 0.44, alpha: 1.0)
    var nowPlayingSkipDirection: Int = 1
    var nowPlayingLyrics: (id: MusicRecordingKey, lyrics: SongLyrics?)?
    var nowPlayingLyricsFailed = false
    var holdCollapsedLyricChin = false
    var benchLyrics: SongLyrics?
    var focusHUD: NotchFocusHUD?
    var previewEvent: CalendarEventSummary?
    /// True while `.schedulePeek` is continuously pinned for the final 3 minutes before an event starts.
    var isPersistentSchedulePeek: Bool = false
    var showCalendarSection: Bool = true
    var visibleEventCount: Int = 0
    /// Updated on 60s schedule ticks, expansion, and 1s ticks ONLY while the persistent 3-minute countdown strip is visible.
    var clockTick: Date = Date()
    /// Top-most active notifications rendered vertically beneath the notch (newest first, max 3 visible).
    var visibleNotifications: [NotchNotificationRow] = []
    /// Number of queued burst notifications beyond the visible 3-row cap.
    var notificationOverflowCount: Int = 0
    /// True while the cursor rests on the notification stack (pauses auto-dismiss and reveals privacy-hidden previews).
    var isNotificationStackHovered: Bool = false
    /// Mirrors `prefs.notchNotificationHidePreview` so height estimation adapts cleanly without cross-store churn.
    var hideNotificationPreview: Bool = false
    var notificationPrivacyMode = false

    /// Resolved agenda for the currently selected day offset, falling back cleanly if empty.
    var currentDayAgenda: NotchDayAgenda {
        if let found = dayAgendas.first(where: { $0.dayOffset == selectedDayOffset }) {
            return found
        }
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: clockTick)
        let targetDate = cal.date(byAdding: .day, value: selectedDayOffset, to: todayStart) ?? todayStart
        return NotchDayAgenda(dayOffset: selectedDayOffset, date: targetDate, primaryEvents: [], completedEvents: [])
    }

    /// Schedule (or active Focus Timer when no urgent event is present) stays on the left. Caps Lock and Focus share the right wing.
    var hasScheduleBadge: Bool {
        scheduleDigest.urgentEvent != nil
    }

    var hasTimerBadge: Bool {
        guard let activeTimer else { return false }
        return !activeTimer.isFinished(at: clockTick)
    }

    var showsPrivacyDotOnRightEar: Bool {
        privacySensorSnapshot.cameraActive || privacySensorSnapshot.microphoneActive
    }

    var showsCapsLockOnRightEar: Bool {
        isCapsLockActive && !showsPrivacyDotOnRightEar
    }

    var showsFocusOnRightEar: Bool {
        focusState.isActive && !isCapsLockActive && !showsPrivacyDotOnRightEar && nowPlayingTrack?.isPlaying != true
    }

    var showsNowPlayingArtworkOnLeftEar: Bool {
        !hasScheduleBadge && !hasTimerBadge && nowPlayingTrack != nil
    }

    var showsNowPlayingSpectrumOnRightEar: Bool {
        guard !showsPrivacyDotOnRightEar, !showsCapsLockOnRightEar, let track = nowPlayingTrack else { return false }
        return track.isPlaying || !focusState.isActive
    }

    var hasCollapsedLyricContent: Bool {
        guard showCollapsedLyrics, let track = nowPlayingTrack else { return false }
        if track.liveLyric != nil { return true }
        if track.duration > 1.0 {
            let key = MusicRecordingKey(track)
            if let loaded = nowPlayingLyrics, loaded.id == key, let lyrics = loaded.lyrics, !lyrics.lines.isEmpty {
                return true
            }
        }
        return holdCollapsedLyricChin
    }

    var hasLeftEarContent: Bool {
        hasScheduleBadge || hasTimerBadge || showsNowPlayingArtworkOnLeftEar
    }

    var hasRightEarContent: Bool {
        showsPrivacyDotOnRightEar || showsCapsLockOnRightEar || showsFocusOnRightEar || showsNowPlayingSpectrumOnRightEar
    }

    func restingLayout(isHovering: Bool) -> NotchRestingLayout {
        let isCompactMusicOnlyLeft = !hasScheduleBadge && !hasTimerBadge && showsNowPlayingArtworkOnLeftEar
        return NotchRestingLayout(
            notchWidth: notchWidth, hasSchedule: hasLeftEarContent,
            hasSystemHint: hasRightEarContent, isHovering: isHovering,
            sideClearance: restingSideClearance, compactLeftBadge: isCompactMusicOnlyLeft,
            notchHeight: notchHeight
        )
    }

    var isResting: Bool { phase == .collapsed || phase == .hoverPeek }

    var currentEarRadius: CGFloat {
        switch phase {
        case .expanded, .dropShelf, .nowPlaying: return 13
        case .airPodsShowcase: return airPodsShowcaseMorphing ? 10 : 13
        case .notificationStack: return 11
        case .schedulePeek, .usbConnection, .audioConnection, .weatherGreeting, .systemEvent: return 10
        case .focusHUD, .volumeHUD: return 8
        case .collapsed, .hoverPeek: return restingLayout(isHovering: phase == .hoverPeek).earRadius
        }
    }

    /// Logical island width in points for the current presentation phase.
    var currentWidth: CGFloat {
        switch phase {
        case .expanded:
            // Wide enough to flank the hardware notch with symmetrical ~118pt ears + 10pt bezel clearance even at 100%.
            return max(492, notchWidth + 298)
        case .dropShelf:
            return max(464, notchWidth + 270)
        case .nowPlaying:
            return max(418, notchWidth + 228)
        case .notificationStack:
            // Refined Apple notification card width anchored seamlessly to the physical notch.
            return max(396, notchWidth + 206)
        case .usbConnection: return notchWidth + 2 * (usbLayout?.wing ?? 8)
        case .audioConnection:
            // Keep the menu-bar strip aligned with the camera even as the card extends below it.
            return notchWidth + 2 * ((audioWingWidth ?? 0) + currentEarRadius)
        case .airPodsShowcase:
            if airPodsShowcaseMorphing {
                return notchWidth + 2 * ((airPodsShowcaseTargetWingWidth ?? 0) + 10)
            }
            return max(NotchAirPodsShowcaseCard.expandedWidth, notchWidth + 112)
        case .weatherGreeting:
            return notchWidth + 2 * ((weatherWingWidth ?? 0) + currentEarRadius)
        case .systemEvent:
            return notchWidth + 2 * ((systemEventWingWidth ?? 0) + currentEarRadius)
        case .volumeHUD:
            return min(NotchIslandController.canvasWidth, notchWidth + 2 * 116)
        case .schedulePeek:
            return max(336, notchWidth + 144)
        case .focusHUD:
            return min(NotchIslandController.canvasWidth, notchWidth + 2 * max(96, focusHUD?.preferredWingWidth ?? 0))
        case .collapsed, .hoverPeek:
            return restingLayout(isHovering: phase == .hoverPeek).shapeWidth
        }
    }

    /// The panel origin is rounded to a whole point. Keep the artwork centered on the actual cutout.
    var currentHorizontalOffset: CGFloat {
        hasHardwareNotch ? hardwareNotchCenterOffset : 0
    }

    /// Scrollable viewport height inside the expanded calendar card for the currently selected day.
    var expandedEventListHeight: CGFloat {
        let agenda = currentDayAgenda
        let count = agenda.totalCount
        if count <= 0 { return 34 }
        let dividerExtra: CGFloat = (!agenda.primaryEvents.isEmpty && !agenda.completedEvents.isEmpty) ? 20 : 0
        if count == 1 { return 46 }
        if count == 2 { return 88 + dividerExtra }
        if count == 3 { return 128 + dividerExtra }
        return 154
    }

    /// Estimated compact row height for a notification item using CJK/ASCII visual width so the
    /// bottom curve hugs 1-line and 2-line stacks cleanly with zero excess black void.
    func estimatedNotificationRowHeight(_ item: NotchNotificationItem) -> CGFloat {
        if notificationPrivacyMode || (hideNotificationPreview && !isNotificationStackHovered) {
            return 46
        }
        let body = item.displayBody
        if body.isEmpty {
            return 42
        }
        var visualUnits: Double = 0
        for scalar in body.unicodeScalars {
            visualUnits += scalar.isASCII ? 1.0 : 1.8
        }
        return visualUnits > 46 ? 62 : 47
    }

    /// Logical island height in points for the current presentation phase.
    var currentHeight: CGFloat {
        switch phase {
        case .expanded:
            // Top bar lives directly in the left/right ears flanking the hardware notch (zero wasted top void).
            let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
            let footerAndChrome: CGFloat = 58
            let calendarHeight: CGFloat = {
                guard showCalendarSection else { return 0 }
                if calendarAccess != .authorized {
                    return 46
                }
                // Day-strip header (34pt) + card padding (20pt) + adaptive scrollable event list height.
                return 54 + expandedEventListHeight
            }()
            return topBarHeight + footerAndChrome + calendarHeight
        case .dropShelf:
            let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
            let bodyHeight: CGFloat = dropShelfItems.isEmpty ? 104 : 138
            return topBarHeight + bodyHeight
        case .nowPlaying:
            let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
            let bodyHeight: CGFloat = (nowPlayingTrack?.duration ?? 0) > 1.0 ? 124 : 102
            return topBarHeight + bodyHeight + (showLyrics ? 68 : 0)
        case .notificationStack:
            let topBarHeight: CGFloat = max(notchHeight, 32)
            let rowsHeight = visibleNotifications.reduce(CGFloat(0)) { acc, item in
                acc + estimatedNotificationRowHeight(item.item)
            }
            let dividersHeight = CGFloat(max(0, visibleNotifications.count - 1)) * 5
            let overflowHeight: CGFloat = notificationOverflowCount > 0 ? 22 : 0
            let bottomPad: CGFloat = 14
            return min(NotchIslandController.canvasHeight - 16, topBarHeight + max(48, rowsHeight) + dividersHeight + overflowHeight + bottomPad)
        case .usbConnection:
            let detailsHeight: CGFloat = usbLayout?.usesWings == true ? 34 : 52
            return notchHeight + detailsHeight + (usbNotice?.usage == nil ? 0 : 5)
        case .audioConnection:
            guard audioDetailsRevealed else { return notchHeight }
            if audioWingWidth != nil { return notchHeight + NotchAudioConnectionCard.wideDetailsHeight }
            return notchHeight + (audioNotice?.battery?.hasEarReadings == true
                ? NotchAudioConnectionCard.crowdedEarDetailsHeight
                : NotchAudioConnectionCard.crowdedCompactDetailsHeight)
        case .airPodsShowcase:
            if airPodsShowcaseMorphing {
                if airPodsShowcaseTargetWingWidth != nil {
                    return notchHeight + NotchAudioConnectionCard.wideDetailsHeight
                }
                return notchHeight + NotchAudioConnectionCard.crowdedEarDetailsHeight
            }
            let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
            return topBarHeight + NotchAirPodsShowcaseCard.bodyHeight
        case .weatherGreeting:
            if weatherWingWidth != nil { return notchHeight + NotchWeatherGreetingCard.wideDetailsHeight }
            return notchHeight + NotchWeatherGreetingCard.crowdedDetailsHeight
        case .systemEvent:
            if systemEventWingWidth != nil { return notchHeight + NotchSystemEventCard.wideDetailsHeight }
            return notchHeight + NotchSystemEventCard.crowdedDetailsHeight
        case .volumeHUD:
            return max(notchHeight + 4, 38)
        case .schedulePeek:
            let topPad: CGFloat = hasHardwareNotch ? max(notchHeight + 2, 34) : 10
            return topPad + 50
        case .focusHUD:
            return max(notchHeight + 4, 38)
        case .collapsed, .hoverPeek:
            let isHovering = phase == .hoverPeek
            let badgeRow: CGFloat = restingLayout(isHovering: isHovering).showsBadgesBelowNotch ? 30 : 0
            let lyricChin: CGFloat = hasCollapsedLyricContent ? 24 : 0
            let hoverBreath: CGFloat = isHovering ? (hasCollapsedLyricContent ? 4 : 7) : 0
            return notchHeight + badgeRow + lyricChin + hoverBreath
        }
    }
}

/// Manages the minimalist pure-black Notch Island (`NSPanel`), hardware notch geometry tracking,
/// Focus/Calendar monitors, and zero-interference mouse pass-through (`ignoresMouseEvents = true` whenever
/// the pointer is outside the active notch bounds so Force Touch on the menu bar is never intercepted).
@MainActor
final class NotchIslandController {
    static let canvasWidth: CGFloat = 544
    static let canvasHeight: CGFloat = 336

    // Apple Dynamic Island physics (WWDC23 Springs: dampingRatio = 1 - bounce):
    // inviting elastic hover breath, liquid unfurl, crisp non-clipping tuck, and smooth in-place morphs.
    private static let hoverPeekSpring: Animation = .spring(duration: 0.38, bounce: 0.28)
    private static let expandSpring: Animation = .spring(duration: 0.46, bounce: 0.24)
    private static let collapseSpring: Animation = .spring(duration: 0.32, bounce: 0.08)
    private static let hudSpring: Animation = .spring(duration: 0.44, bounce: 0.26)
    private static let morphSpring: Animation = .spring(duration: 0.38, bounce: 0.18)

    private let appState: AppState
    let model = NotchIslandModel()

    var onOpenMainPopover: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onTriggerMenuBarShelf: (() -> Void)?
    var onNotificationAccessChanged: ((_ axGranted: Bool?, _ dbGranted: Bool) -> Void)?
    var excludedBarrierWindowIDProvider: (() -> CGWindowID?)?

    private let focusMonitor: FocusModeMonitor
    private let calendarMonitor = CalendarEventMonitor()
    private let usbMonitor = NotchUSBMonitor()
    private let audioMonitor = NotchAudioMonitor()
    private let weatherMonitor: NotchWeatherMonitor
    private let volumeMonitor = NotchVolumeMonitor()
    private let brightnessMonitor = NotchBrightnessMonitor()
    private let privacySensorMonitor = NotchPrivacySensorMonitor()
    private let networkMonitor = NotchNetworkMonitor()
    private let bluetoothHIDMonitor = NotchBluetoothHIDMonitor()
    private let nowPlayingMonitor = NotchNowPlayingMonitor()
    private let airPodsProximityMonitor = AirPodsProximityMonitor()
    private var airPodsMorphTask: Task<Void, Never>?
    private var nowPlayingTickTask: Task<Void, Never>?
    private var batteryMilestoneTracker = BatteryMilestoneTracker()
    private var pendingWeather: (notice: WeatherGreetingNotice, receivedAt: ContinuousClock.Instant)?
    private var pendingSystemEvent: (payload: NotchSystemEventPayload, receivedAt: ContinuousClock.Instant)?
    private var timerTickTask: Task<Void, Never>?
    private var lyricsLoadTask: Task<Void, Never>?
    private var lyricsLoadingKey: MusicRecordingKey?
    private var rawNowPlayingLyrics: (id: MusicRecordingKey, lyrics: SongLyrics?)?
    private static let qqTraditionalLyricsKey = "Saum.qqMusicPrefersTraditionalLyrics"
    private var qqPrefersTraditionalLyrics: Bool = false
    private var volumePreviewTask: Task<Void, Never>?
    private var volumeBoundaryStep = 0
    private var dropShelfQueue = NotchDropShelfQueue()
    private var dropShelfThumbnailTasks: [UUID: Task<Void, Never>] = [:]
    private var dropSensorPanel: NotchDropSensorPanel?
    private var sensorDropTargeted = false
    private var panelDropTargeted = false
    private var dropUntargetTask: Task<Void, Never>?
    private var dragPasteboardChangeCountAtMouseDown: Int = -1
    private var cachedDragPasteboardChangeCount: Int = -1
    private var cachedDragHasFileURL: Bool = false
    private var globalMouseUpMonitor: Any?
    private var localMouseUpMonitor: Any?
    private var dropReleaseCleanupTask: Task<Void, Never>?
    private var pendingUSB = PendingUSBNotices()
    private var usbShownAt: ContinuousClock.Instant?
    private(set) var audioShownAt: ContinuousClock.Instant?
    private var audioHoldUntil: ContinuousClock.Instant?
    private var audioReturning = false
    private var audioDisconnectGraceTask: Task<Void, Never>?
    private var pendingAudio: (
        notice: NotchAudioNotice,
        initialPose: NotchAudioNotice.Placement?,
        steps: [NotchAudioNotice.Placement],
        receivedAt: ContinuousClock.Instant
    )?
    private var displayDevices = ExternalDisplayConnections()
    private var displayChangeTask: Task<Void, Never>?
    private var deferredEjections: [UInt64: Task<Void, Never>] = [:]
    private var usbUpdateTask: Task<Void, Never>?
    private var onPeripheralPreviewCollapsed: (() -> Void)?
    private var delayedNotificationTask: Task<Void, Never>?
    private let notificationMonitor = NotchNotificationMonitor()
    private var notificationQueue = NotchNotificationQueue()
    private var notificationIcons: [String: NSImage] = [:]
    private func visibleNotificationRows() -> [NotchNotificationRow] {
        notificationQueue.visibleItems.map { NotchNotificationRow(item: $0, icon: notificationIcons[$0.id]) }
    }
    private var axBannerByNotificationID: [String: AXUIElement] = [:]
    private var notificationExpiryTask: Task<Void, Never>?
    private var lastSyncedNotificationMode: NotchNotificationMode?

    private var panel: NSPanel?
    private var screenObserver: NSObjectProtocol?
    private var globalMouseMoveMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var globalNotchClickMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var hoverEnterTask: Task<Void, Never>?
    private var hoverAutoExpandTask: Task<Void, Never>?
    private var hoverLeaveTask: Task<Void, Never>?
    private var hudDismissTask: Task<Void, Never>?
    private var restingClearanceRefreshTask: Task<Void, Never>?
    private var countdownTickTask: Task<Void, Never>?
    private(set) var settingsPreview: NotchIslandController?
    private var settingsPreviewTask: Task<Void, Never>?
    private var previewIPhoneVariantIndex = 0
    private var previewIPadVariantIndex = 0
    private let isPreviewSurface: Bool
    private let isEmbeddedShowcase: Bool
    private var remindedEventIDs: Set<String> = []
    private var dismissedCountdownEventIDs: Set<String> = []
    /// True while the user has enabled Notch Island (keeps `screenObserver` alive across clamshell / hot-plug).
    private var isStarted = false
    /// True ONLY while an active hardware-notched display is connected and the floating panel & monitors are live.
    private var isSurfaceActive = false
    private var isPointerInsideIsland = false
    private var lastSyncedShowCalendar: Bool?
    private var lastSyncedLanguage: AppLanguage?
    private var lastObservedExternalPower: Bool?
    private var lastObservedCapsLock: Bool?
    private var lastScrollGestureAt: CFAbsoluteTime = 0
    private var suppressHoverUntil: CFAbsoluteTime = 0
    private var cachedPanelMidX: CGFloat = 0
    private var cachedPanelTopY: CGFloat = 0
    private var cachedOtherScreenFrames: [CGRect] = []

    var isPanelAlive: Bool {
        panel != nil
    }

    var isPanelVisibleForBench: Bool {
        panel?.isVisible == true
    }

    var isPanelIgnoringMouseEvents: Bool {
        panel?.ignoresMouseEvents ?? true
    }

    /// Horizontal extent of the collapsed island at menu-bar glyph height.
    var collapsedHorizontalBoundsOnScreen: (screen: NSScreen, minX: CGFloat, maxX: CGFloat)? {
        guard isSurfaceActive, panel != nil, let screen = targetNotchScreen() else { return nil }
        let bodyHalfWidth = model.restingLayout(isHovering: false).bodyWidth * 0.5
        let center = cachedPanelMidX + model.currentHorizontalOffset
        return (screen, center - bodyHalfWidth, center + bodyHalfWidth)
    }

    var panelContentViewForBench: NSView? {
        panel?.contentView
    }

    private var showingPeripheralNotice: Bool {
        model.phase == .usbConnection || model.phase == .audioConnection
    }

    init(appState: AppState, isPreviewSurface: Bool = false, isEmbeddedShowcase: Bool = false) {
        self.appState = appState
        self.focusMonitor = FocusModeMonitor(language: appState.language)
        self.weatherMonitor = NotchWeatherMonitor(language: appState.language)
        self.isPreviewSurface = isPreviewSurface || isEmbeddedShowcase
        self.isEmbeddedShowcase = isEmbeddedShowcase
        guard !self.isPreviewSurface else { return }
        appState.hasHardwareNotchScreen = (Self.selectPhysicalNotchScreen() != nil)

        weatherMonitor.onGreetingReady = { [weak self] notice in
            self?.receiveWeatherGreeting(notice) ?? false
        }
        weatherMonitor.onLocationAccessChanged = { [weak self] status in
            guard let self else { return }
            if self.appState.weatherLocationAccessStatus != status {
                self.appState.weatherLocationAccessStatus = status
            }
        }
        weatherMonitor.onDetectedCityChanged = { [weak self] city in
            guard let self else { return }
            if self.appState.weatherDetectedCityName != city {
                self.appState.weatherDetectedCityName = city
            }
        }
        volumeMonitor.onVolumeChanged = { [weak self] state in
            self?.presentVolumeHUD(state)
        }
        brightnessMonitor.onBrightnessChanged = { [weak self] state in
            self?.presentVolumeHUD(state)
        }
        privacySensorMonitor.onSnapshotChanged = { [weak self] snapshot, notices in
            self?.handlePrivacySensorUpdate(snapshot: snapshot, notices: notices)
        }
        networkMonitor.onTransition = { [weak self] notice in
            self?.receiveSystemEvent(.network(notice))
        }
        bluetoothHIDMonitor.onNotice = { [weak self] notice in
            self?.receiveSystemEvent(.bluetooth(notice))
        }
        nowPlayingMonitor.onTrackChanged = { [weak self] track, artwork, tint in
            self?.handleNowPlayingUpdate(track: track, artwork: artwork, tint: tint)
        }
        nowPlayingMonitor.shouldReadDesktopLyrics = { [weak self] in
            guard let self else { return false }
            return (self.model.phase == .nowPlaying && self.model.showLyrics)
                || (self.model.isResting && self.model.showCollapsedLyrics)
        }
        nowPlayingMonitor.isCardExpanded = { [weak self] in
            self?.model.phase == .nowPlaying
        }

        usbMonitor.onNotice = { [weak self] notice in self?.receiveUSBEvent(notice) }
        usbMonitor.shouldSuppressAccessory = { [weak self] name in
            guard let self, appState.prefs.notchShowAudioConnections, !appState.suppressPreferencesPersistence else { return nil }
            return audioMonitor.recognizesUSBHeadphone(named: name)
        }
        audioMonitor.onNotice = { [weak self] notice in
            guard let self else { return }
            if self.model.phase == .airPodsShowcase,
               let showcase = self.model.airPodsShowcase,
               notice.kind == .airPods,
               (notice.model == nil || notice.model == showcase.packet.model) {
                self.airPodsProximityMonitor.noteAudioConnected(model: notice.model)
                self.handoffAirPodsShowcaseToConnected(showcase, overrideNotice: notice)
                return
            }
            self.airPodsProximityMonitor.noteAudioConnected(model: notice.model)
            self.receiveAudioEvent(notice)
        }
        audioMonitor.onUpdate = { [weak self] notice in self?.updateAudioEvent(notice) }
        audioMonitor.onRemoval = { [weak self] id in self?.removeAudioEvent(id: id) }
        audioMonitor.onListeningModeChanged = { [weak self] notice in
            self?.receiveSystemEvent(.listeningMode(notice))
        }
        airPodsProximityMonitor.onPresentShowcase = { [weak self] update in
            self?.presentAirPodsShowcase(update)
        }
        airPodsProximityMonitor.onUpdateShowcase = { [weak self] update in
            self?.updateAirPodsShowcase(update)
        }
        airPodsProximityMonitor.onHandoffToConnected = { [weak self] update in
            self?.handoffAirPodsShowcaseToConnected(update)
        }
        airPodsProximityMonitor.onDismissShowcase = { [weak self] in
            self?.dismissAirPodsShowcase()
        }
        focusMonitor.onDetailedAccessChanged = { [weak self] granted in
            guard let self else { return }
            if self.appState.hasDetailedFocusAccess != granted {
                self.appState.hasDetailedFocusAccess = granted
            }
        }
        focusMonitor.onStateChange = { [weak self] newState, isTransition in
            guard let self else { return }
            let changedEarPresence = (self.model.focusState.isActive != newState.isActive)
            if changedEarPresence {
                self.refreshRestingSideClearance(animated: false)
                let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(rm ? .easeOut(duration: 0.14) : Self.hudSpring) {
                    self.model.focusState = newState
                }
            } else {
                self.model.focusState = newState
            }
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

        notificationMonitor.onAccessStatusChanged = { [weak self] axGranted, dbGranted in
            self?.onNotificationAccessChanged?(axGranted, dbGranted)
        }
        notificationMonitor.onAXSubscriptionChanged = { [weak self] subscribed in
            self?.appState.hasNotchNotificationAXSubscription = subscribed
        }
        notificationMonitor.onNotificationReceived = { [weak self] item, icon, axBanner in
            self?.handleIncomingNotification(item, icon: icon, axBanner: axBanner)
        }
        notificationMonitor.onIconUpdated = { [weak self] id, icon in
            guard let self, self.notificationQueue.items.contains(where: { $0.id == id }) else { return }
            self.notificationIcons[id] = icon
            if let index = self.model.visibleNotifications.firstIndex(where: { $0.id == id }) {
                self.model.visibleNotifications[index].icon = icon
            }
        }
    }

    private var isSuspendedForBenchmark = false

    func setSuspendedForBenchmark(_ suspended: Bool) {
        guard isSuspendedForBenchmark != suspended else { return }
        isSuspendedForBenchmark = suspended
        if suspended { stop() } else { syncEnabledState() }
    }

    func syncEnabledState() {
        guard !isSuspendedForBenchmark else { return }
        let hasNotch = (Self.selectPhysicalNotchScreen() != nil)
        if appState.hasHardwareNotchScreen != hasNotch {
            appState.hasHardwareNotchScreen = hasNotch
        }

        let shouldRun = appState.prefs.notchIslandEnabled
        if shouldRun {
            let showCal = appState.prefs.notchShowCalendar
            let lang = appState.language
            let notifMode = appState.prefs.notchNotificationMode
            model.hideNotificationPreview = appState.prefs.notchNotificationHidePreview
            model.notificationPrivacyMode = appState.prefs.notchNotificationPrivacyMode
            if !isStarted {
                lastSyncedShowCalendar = showCal
                lastSyncedLanguage = lang
                lastSyncedNotificationMode = notifMode
                start()
            } else {
                if isSurfaceActive {
                    syncUSBMonitor()
                    syncAudioMonitor()
                    syncWeatherMonitor()
                    syncSystemEventMonitors()
                }
                if lastSyncedLanguage != lang {
                    lastSyncedLanguage = lang
                    focusMonitor.setLanguage(lang)
                }
                if lastSyncedNotificationMode != notifMode {
                    lastSyncedNotificationMode = notifMode
                    if isSurfaceActive {
                        syncNotificationMonitor()
                        if notifMode == .off && !notificationQueue.isEmpty {
                            dismissAllNotifications(userInitiated: false)
                        }
                    }
                }
                if lastSyncedShowCalendar != showCal {
                    lastSyncedShowCalendar = showCal
                    model.showCalendarSection = showCal
                    if isSurfaceActive {
                        if showCal {
                            calendarMonitor.start()
                        } else {
                            calendarMonitor.stop()
                            countdownTickTask?.cancel()
                            countdownTickTask = nil
                            if model.phase == .schedulePeek {
                                collapse()
                            }
                            model.scheduleDigest = .empty
                            model.dayAgendas = []
                            model.selectedDayOffset = 0
                            model.visibleEventCount = 0
                        }
                        syncPanelMousePassThrough()
                    }
                }
            }
        } else if isStarted {
            lastSyncedShowCalendar = nil
            lastSyncedLanguage = nil
            lastSyncedNotificationMode = nil
            stop()
        }
    }

    func syncDynamicTelemetryHints() {
        guard isSurfaceActive else { return }
        if let bat = appState.battery {
            if let prevAC = lastObservedExternalPower, prevAC != bat.isExternalConnected {
                lastObservedExternalPower = bat.isExternalConnected
                presentPowerChangeHUD(connected: bat.isExternalConnected, percent: bat.chargePercent)
            } else if lastObservedExternalPower == nil {
                lastObservedExternalPower = bat.isExternalConnected
            }
            if appState.prefs.notchShowBatteryMilestones && !appState.suppressPreferencesPersistence {
                if let milestone = batteryMilestoneTracker.update(
                    telemetry: bat,
                    chargeLimitEnabled: appState.prefs.chargeLimitEnabled,
                    chargeLimitPercent: appState.prefs.chargeLimitPercent
                ) {
                    receiveSystemEvent(.battery(milestone))
                }
            }
        }
    }

    func refreshPermissions(includeLocationStatus: Bool = false) {
        let hasNotch = (Self.selectPhysicalNotchScreen() != nil)
        if appState.hasHardwareNotchScreen != hasNotch {
            appState.hasHardwareNotchScreen = hasNotch
        }
        let calStatus = CalendarEventMonitor.currentAccessStatus()
        if appState.calendarAccessStatus != calStatus {
            appState.calendarAccessStatus = calStatus
        }
        model.calendarAccess = calStatus

        if !appState.suppressPreferencesPersistence,
           (includeLocationStatus || (appState.prefs.notchShowWeatherGreeting && appState.prefs.weatherLocationMode == .automatic)) {
            weatherMonitor.refreshLocationStatus()
        }

        guard appState.prefs.notchIslandEnabled else {
            syncNotificationMonitor()
            return
        }
        let wasSurfaceActive = isSurfaceActive
        refreshDisplayBinding()
        if wasSurfaceActive && isSurfaceActive {
            syncNotificationMonitor()
            focusMonitor.refreshNow()
            if appState.prefs.notchShowCalendar {
                calendarMonitor.refreshIfAuthorized(reload: true)
            }
        }
    }

    func requestWeatherLocationAccess() {
        guard !appState.suppressPreferencesPersistence else { return }
        weatherMonitor.requestLocationAccess()
    }

    func refreshWeatherGreetingNow() {
        guard isSurfaceActive, !appState.suppressPreferencesPersistence else { return }
        weatherMonitor.updateConfiguration(
            mode: appState.prefs.weatherLocationMode,
            manualCity: appState.prefs.weatherManualCity,
            cadence: appState.prefs.weatherGreetingCadence,
            changeAlertsEnabled: appState.prefs.notchWeatherChangeAlerts,
            language: appState.language
        )
        weatherMonitor.refreshNow()
    }

    func searchWeatherCities(query: String) async -> [SavedWeatherCity] {
        guard !appState.suppressPreferencesPersistence else { return [] }
        return await weatherMonitor.searchCities(query: query, language: appState.language)
    }

    private func syncNotificationMonitor() {
        let mode = appState.prefs.notchNotificationMode.activeMode(
            isIslandEnabled: appState.prefs.notchIslandEnabled,
            isSurfaceActive: isSurfaceActive && appState.hasHardwareNotchScreen
        )
        notificationMonitor.setMode(mode)
    }

    func requestCalendarAccess() {
        guard !appState.suppressPreferencesPersistence else { return }
        calendarMonitor.requestAccess()
    }

    /// Use the production surface and transitions with a separate queue. Real events keep their clocks and monitors.
    func playSettingsPreview(_ effect: NotchPreviewEffect, reduceAudioMotion: Bool = false) {
        guard !isSuspendedForBenchmark else { return }
        guard let screen = targetNotchScreen() else { return }
        settingsPreviewTask?.cancel()
        let preview = settingsPreview ?? NotchIslandController(appState: appState, isPreviewSurface: true)
        settingsPreview = preview
        preview.isSurfaceActive = true
        preview.onPeripheralPreviewCollapsed = nil
        preview.clearDeferredEjections()
        preview.cancelPendingTimers()
        preview.notificationQueue = NotchNotificationQueue()
        // Mirror the live resting ear state (in-progress schedule countdown ring, Focus, Caps Lock)
        // so the preview starts from and collapses seamlessly back into the user's real notch silhouette.
        preview.model.scheduleDigest = model.scheduleDigest
        preview.model.dayAgendas = model.dayAgendas
        preview.model.focusState = model.focusState
        preview.model.isCapsLockActive = model.isCapsLockActive
        preview.model.clockTick = Date()
        preview.model.selectedDayOffset = 0
        preview.model.focusHUD = nil
        preview.model.previewEvent = nil
        preview.model.isPersistentSchedulePeek = false
        preview.model.usbNotice = nil
        preview.model.audioNotice = nil
        preview.model.audioInitialPose = nil
        preview.model.audioPlacementSteps = []
        preview.model.reduceAudioPreviewMotion = reduceAudioMotion
        preview.model.weatherNotice = nil
        preview.model.weatherWingWidth = nil
        preview.model.weatherDetailsRevealed = false
        preview.model.volumeState = nil
        preview.model.volumeBoundaryImpulse = 0
        preview.model.systemEvent = nil
        preview.model.systemEventWingWidth = nil
        preview.model.systemEventDetailsRevealed = false
        preview.model.activeTimer = nil
        preview.model.showTimerPresetBar = false
        preview.model.dropShelfItems = []
        preview.model.dropShelfIcons = [:]
        preview.model.dropShelfThumbnailIDs = []
        preview.model.isDropTargeted = false
        preview.model.nowPlayingTrack = nil
        preview.model.nowPlayingArtwork = nil
        preview.model.nowPlayingLyrics = nil
        preview.model.nowPlayingLyricsFailed = false
        preview.model.nowPlayingAccentColor = NSColor(red: 0.98, green: 0.30, blue: 0.44, alpha: 1.0)
        preview.model.visibleNotifications = []
        preview.model.notificationOverflowCount = 0
        preview.model.isNotificationStackHovered = false
        preview.model.phase = .collapsed
        preview.updateScreenGeometry(for: screen)
        preview.model.showLyrics = appState.prefs.notchShowLyrics
        preview.model.showCollapsedLyrics = appState.prefs.notchShowCollapsedLyrics
        preview.model.showCalendarSection = appState.prefs.notchShowCalendar
        preview.model.calendarAccess = .authorized
        preview.ensurePanel()
        preview.positionPanel(on: screen)
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        removeDismissMonitors()
        isPointerInsideIsland = false
        if model.phase == .notificationStack, model.isNotificationStackHovered {
            resumeNotificationExpirationAfterHover()
        }
        syncPanelVisibility()
        let duration: Duration? = switch effect {
        case .focusWork, .focusOff, .focusDND, .notification: .milliseconds(3400)
        case .notificationPair, .notificationBurst, .powerConnected, .powerDisconnected: .milliseconds(2800)
        case .capsOn, .capsOff, .hover: .milliseconds(1600)
        case .collapse: .zero
        case .expand, .schedule, .countdown, .alert: .seconds(5)
        case .weatherSunny, .weatherRainCold: .milliseconds(4200)
        case .volumeUp, .volumeMute, .brightnessDisplay: .milliseconds(2400)
        case .batteryLimitReached, .batteryLow, .bluetoothKeyboard, .bluetoothMouse, .networkHotspot, .networkOffline, .privacyCamera, .privacyMic, .airPodsListeningMode:
            .milliseconds(3600)
        case .timerComplete: .milliseconds(4200)
        case .dropShelf, .nowPlaying: .seconds(4)
        case .usbDrive, .usbIPhone, .usbIPad, .usbDevice, .usbEject, .usbDisconnect, .usbUnsafeRemoval, .displayConnect, .displayDisconnect,
             .headphonesConnect, .airPodsConnect, .airPodsCaseOpen, .airPodsGen4Connect, .airPodsMaxConnect, .beatsConnect: nil
        }
        guard let duration else {
            // Let the event presenter own the same reading time and dismissal as a real attachment.
            if effect == .usbIPhone {
                preview.previewIPhoneVariantIndex = previewIPhoneVariantIndex
                previewIPhoneVariantIndex = (previewIPhoneVariantIndex + 1) % 4
            } else if effect == .usbIPad {
                preview.previewIPadVariantIndex = previewIPadVariantIndex
                previewIPadVariantIndex = (previewIPadVariantIndex + 1) % 3
            }
            preview.onPeripheralPreviewCollapsed = { [weak self] in self?.finishSettingsPreviewAfterCollapse() }
            preview.performSampleEffect(effect)
            return
        }
        // A collapse test starts expanded, including when it is the first button pressed.
        if effect == .collapse {
            preview.expand()
        } else {
            preview.performSampleEffect(effect)
        }
        settingsPreviewTask = Task { [weak self, weak preview] in
            guard !Task.isCancelled, let preview else { return }
            if effect == .collapse {
                try? await Task.sleep(for: .milliseconds(440))
                guard !Task.isCancelled else { return }
            }
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            preview.collapse()
            self?.finishSettingsPreviewAfterCollapse()
        }
    }

    private func finishSettingsPreviewAfterCollapse() {
        settingsPreviewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled else { return }
            self?.endSettingsPreview()
        }
    }

    func endSettingsPreview() {
        guard removeSettingsPreview() else { return }
        if isSurfaceActive {
            showPendingPeripheralIfPossible()
            if model.phase == .expanded { installDismissMonitors() }
        }
        syncPanelVisibility()
    }

    /// Creates the exact production `NotchIslandSurfaceView` for embedding inside the Onboarding stage
    /// (zero fake mockups, 100% identical glyphs, layout, typography, and springs to the physical notch).
    func makeEmbeddedSurfaceView() -> AnyView {
        AnyView(
            NotchIslandSurfaceView(
                previewMusic: true,
                appState: appState,
                model: model,
                onTapNotch: {},
                onOpenMainPopover: {},
                onOpenSettings: {},
                onTriggerMenuBarShelf: {},
                onRequestCalendarAccess: {},
                onDismissSchedulePeek: {},
                onSelectDayOffset: { [weak self] offset in
                    self?.model.selectedDayOffset = offset
                },
                onOpenNotification: { _ in },
                onDismissNotification: { _ in },
                onDismissAllNotifications: {},
                onStartTimer: { _ in },
                onToggleTimerPause: {},
                onCancelTimer: {},
                onToggleTimerPresets: {},
                onOpenDropShelf: {},
                onRevealDropItem: { _ in },
                onRemoveDropItem: { _ in },
                onClearDropShelf: {},
                onAirDropShelf: {},
                onOpenNowPlaying: {},
                onToggleNowPlayingPlayPause: { [weak self] in
                    self?.toggleNowPlayingPlayPause()
                },
                onPreviousNowPlayingTrack: {},
                onNextNowPlayingTrack: {},
                onSeekNowPlaying: { [weak self] fraction in
                    self?.seekNowPlaying(to: fraction)
                },
                onToggleNowPlayingLyrics: { [weak self] in
                    self?.toggleNowPlayingLyrics()
                },
                onOpenNowPlayingApp: {},
                onOpenAgendaFromMusic: {},
                onConnectAirPodsShowcase: { [weak self] in
                    self?.connectAirPodsFromShowcase()
                },
                onDismissAirPodsShowcase: { [weak self] in
                    self?.airPodsProximityMonitor.dismissManually()
                    self?.collapse(userInitiated: true)
                },
                onCollapse: {}
            )
        )
    }

    /// Plays the exact production preview choreography on this embedded showcase controller
    /// (no floating panel created, no system monitors started).
    func playEmbeddedShowcase(_ effect: NotchPreviewEffect) {
        guard isEmbeddedShowcase else { return }
        isSurfaceActive = true
        onPeripheralPreviewCollapsed = nil
        clearDeferredEjections()
        cancelPendingTimers()
        notificationQueue = NotchNotificationQueue()

        model.hasHardwareNotch = true
        model.notchWidth = 184
        model.notchHeight = 32
        model.restingSideClearance = 160
        model.hardwareNotchCenterOffset = 0
        model.clockTick = Date()
        model.selectedDayOffset = 0
        model.focusHUD = nil
        model.previewEvent = nil
        model.isPersistentSchedulePeek = false
        model.usbNotice = nil
        model.audioNotice = nil
        model.audioInitialPose = nil
        model.audioPlacementSteps = []
        model.reduceAudioPreviewMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.weatherNotice = nil
        model.weatherWingWidth = nil
        model.weatherDetailsRevealed = false
        model.volumeState = nil
        model.volumeBoundaryImpulse = 0
        model.systemEvent = nil
        model.systemEventWingWidth = nil
        model.systemEventDetailsRevealed = false
        model.activeTimer = nil
        model.showTimerPresetBar = false
        model.dropShelfItems = []
        model.dropShelfIcons = [:]
        model.dropShelfThumbnailIDs = []
        model.isDropTargeted = false
        model.nowPlayingTrack = nil
        model.nowPlayingArtwork = nil
        model.nowPlayingLyrics = nil
        model.nowPlayingLyricsFailed = false
        model.nowPlayingAccentColor = NSColor(red: 0.98, green: 0.30, blue: 0.44, alpha: 1.0)
        model.visibleNotifications = []
        model.notificationOverflowCount = 0
        model.isNotificationStackHovered = false
        model.showLyrics = appState.prefs.notchShowLyrics
        model.showCollapsedLyrics = appState.prefs.notchShowCollapsedLyrics
        model.showCalendarSection = appState.prefs.notchShowCalendar
        model.calendarAccess = .authorized
        model.phase = .collapsed

        performSampleEffect(effect)
    }

    func syncEmbeddedMusicLyrics() {
        guard isEmbeddedShowcase, isSurfaceActive else { return }
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
            model.showLyrics = appState.prefs.notchShowLyrics
            model.showCollapsedLyrics = appState.prefs.notchShowCollapsedLyrics
        }
        syncNowPlayingLyricsIfNeeded()
    }

    func showEmbeddedDisabledNotch() {
        guard isEmbeddedShowcase else { return }
        cancelPendingTimers()
        clearDeferredEjections()
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.collapseSpring) {
            model.focusHUD = nil
            model.previewEvent = nil
            model.usbNotice = nil
            model.audioNotice = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.dropShelfItems = []
            model.nowPlayingTrack = nil
            model.nowPlayingArtwork = nil
            model.nowPlayingLyrics = nil
            model.visibleNotifications = []
            model.phase = .collapsed
        }
        isSurfaceActive = false
    }

    func teardownEmbeddedShowcase() {
        guard isEmbeddedShowcase else { return }
        cancelPendingTimers()
        clearDeferredEjections()
        onPeripheralPreviewCollapsed = nil
        isSurfaceActive = false
        model.phase = .collapsed
    }

    @discardableResult
    private func removeSettingsPreview() -> Bool {
        settingsPreviewTask?.cancel()
        settingsPreviewTask = nil
        guard let preview = settingsPreview else { return false }
        preview.cancelPendingTimers()
        preview.clearDeferredEjections()
        preview.onPeripheralPreviewCollapsed = nil
        preview.isSurfaceActive = false
        preview.panel?.orderOut(nil)
        preview.panel?.contentView = nil
        preview.panel = nil
        settingsPreview = nil
        return true
    }

    private func syncPanelVisibility() {
        if let preview = settingsPreview {
            if panel?.isVisible == true { panel?.orderOut(nil) }
            panel?.ignoresMouseEvents = true
            if dropSensorPanel?.isVisible == true { dropSensorPanel?.orderOut(nil) }
            preview.showPanelIfNeeded()
        } else if isSurfaceActive {
            showPanelIfNeeded()
            syncDropSensorPanel()
            syncPanelMousePassThrough()
        }
    }

    private func showPanelIfNeeded() {
        guard let panel, !panel.isVisible else { return }
        panel.displayIfNeeded()
        panel.orderFrontRegardless()
    }

    var settingsPreviewPhase: NotchIslandPhase? { settingsPreview?.model.phase }

    func performSampleEffect(_ effect: NotchPreviewEffect) {
        switch effect {
        case .hover: enterHoverPeek()
        case .expand: expand()
        case .collapse: collapse()
        case .focusWork, .focusDND:
            let mode = effect == .focusWork ? "com.apple.focus.work" : "com.apple.donotdisturb.mode.default"
            presentFocusHUD(for: FocusDatabaseParser.resolveState(activeIdentifier: mode, configurations: [:], language: appState.language))
        case .focusOff: presentFocusHUD(for: .inactive)
        case .notification: previewSingleNotification()
        case .notificationPair: previewPairedNotifications()
        case .notificationBurst: previewStackedNotifications()
        case .alert:
            let item = NotchNotificationItem(source: .saum, bundleIdentifier: Bundle.main.bundleIdentifier,
                appName: "Saum", title: appState.t("settings.notch.preview.alert"),
                body: appState.t("notch.preview.alert_body"), severity: .warning)
            handleIncomingNotification(item, icon: NSApp.applicationIconImage, axBanner: nil, bypassMuteAndMode: true)
        case .schedule, .countdown:
            previewSchedulePeek(countdown: effect == .countdown)
        case .powerConnected, .powerDisconnected:
            presentPowerChangeHUD(connected: effect == .powerConnected, percent: appState.battery?.chargePercent ?? 80)
        case .capsOn, .capsOff: presentCapsLockHUD(enabled: effect == .capsOn)
        case .displayConnect, .displayDisconnect:
            let name = Self.externalDisplays().sorted { $0.key < $1.key }.first?.value ?? appState.t("notch.display.unnamed")
            receiveUSBEvent(USBConnectionNotice(id: 2, name: name, kind: effect == .displayConnect ? .displayConnected : .displayDisconnected))
        case .usbEject, .usbUnsafeRemoval:
            receiveUSBEvent(USBConnectionNotice(id: 1, name: appState.t("notch.usb.sample_drive"), kind: effect == .usbEject ? .ejected : .unsafeRemoval))
        case .usbDisconnect:
            receiveUSBEvent(USBConnectionNotice(id: 1, name: appState.t("notch.usb.sample_drive"), kind: .disconnected, isStorageDevice: true))
        case .usbIPhone:
            let samples: [(String, USBConnectionNotice.AppleMobileDeviceVariant)] = [
                ("iPhone 16 Pro", .iPhoneDynamicIsland),
                ("iPhone 13", .iPhoneNotch),
                ("iPhone SE", .iPhoneSE),
                ("iPhone 8", .iPhoneClassic)
            ]
            let sample = samples[previewIPhoneVariantIndex % samples.count]
            receiveUSBEvent(USBConnectionNotice(id: .random(in: 1...UInt64.max), name: sample.0, kind: .accessory, category: .iPhone, mobileVariant: sample.1))
        case .usbIPad:
            let samples: [(String, USBConnectionNotice.AppleMobileDeviceVariant)] = [
                ("iPad Pro", .iPadPro),
                ("iPad mini", .iPadMini),
                ("iPad", .iPadHomeButton)
            ]
            let sample = samples[previewIPadVariantIndex % samples.count]
            receiveUSBEvent(USBConnectionNotice(id: .random(in: 1...UInt64.max), name: sample.0, kind: .accessory, category: .iPad, mobileVariant: sample.1))
        case .usbDevice:
            receiveUSBEvent(USBConnectionNotice(id: .random(in: 1...UInt64.max), name: appState.t("notch.usb.sample_device"), kind: .accessory))
        case .usbDrive:
            let attachment = UInt64.random(in: 1...UInt64.max)
            receiveUSBEvent(USBConnectionNotice(id: attachment, name: appState.t("notch.usb.sample_model"), kind: .storageConnected))
            receiveUSBEvent(USBConnectionNotice(id: attachment, name: appState.t("notch.usb.sample_drive"), kind: .volumeReady,
                usage: .init(total: 128_000_000_000, available: 82_000_000_000)))
        case .headphonesConnect:
            receiveAudioEvent(NotchAudioNotice(id: UUID().uuidString, kind: .headphones))
        case .airPodsConnect:
            let id = UUID().uuidString
            let name = appState.t("notch.audio.preview_name")
            let battery = NotchAudioNotice.Battery(leftPercent: 82, rightPercent: 85, casePercent: 41)
            let left = NotchAudioNotice.Placement(left: true, right: false)
            receiveAudioEvent(.init(id: id, kind: .airPods, model: .airPodsPro2, productID: AirPodsModel.airPodsPro2.defaultProductID, displayName: name, battery: battery, placement: left))
            let start = ContinuousClock.now
            settingsPreviewTask?.cancel()
            settingsPreviewTask = Task { [weak self] in
                var previous = left
                for (delay, placement) in [(820, NotchAudioNotice.Placement(left: true, right: true)),
                                           (1620, .init(left: false, right: true)), (2340, .init(left: false, right: false))] {
                    try? await Task.sleep(until: start.advanced(by: .milliseconds(delay)), clock: .continuous)
                    guard !Task.isCancelled, let self, model.audioNotice?.id == id, isSurfaceActive else { return }
                    updateAudioEvent(.init(id: id, kind: .airPods, model: .airPodsPro2, productID: AirPodsModel.airPodsPro2.defaultProductID, displayName: name, battery: battery,
                                           placement: placement, previousPlacement: previous))
                    previous = placement
                }
            }
        case .airPodsCaseOpen:
            let name = appState.t("notch.audio.preview_name")
            let openPacket = AirPodsProximityPacket(
                productID: AirPodsModel.airPodsPro2.defaultProductID,
                model: .airPodsPro2,
                leftPercent: 92,
                rightPercent: 94,
                casePercent: 76,
                leftCharging: true,
                rightCharging: true,
                caseCharging: false,
                leftInEar: false,
                rightInEar: false,
                leftInCase: true,
                rightInCase: true,
                isLidOpen: true,
                lidOpenCounter: 1,
                rssi: -46
            )
            let openUpdate = AirPodsProximityMonitor.ShowcaseUpdate(
                packet: openPacket,
                displayName: name,
                isPairedToThisMac: true
            )
            presentAirPodsShowcase(openUpdate, forceImmediate: true)
            let start = ContinuousClock.now
            settingsPreviewTask?.cancel()
            settingsPreviewTask = Task { [weak self] in
                try? await Task.sleep(until: start.advanced(by: .milliseconds(2100)), clock: .continuous)
                guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .airPodsShowcase else { return }
                let wornPacket = AirPodsProximityPacket(
                    productID: openPacket.productID,
                    model: openPacket.model,
                    leftPercent: 92,
                    rightPercent: 94,
                    casePercent: 76,
                    leftCharging: false,
                    rightCharging: false,
                    caseCharging: false,
                    leftInEar: true,
                    rightInEar: true,
                    leftInCase: false,
                    rightInCase: false,
                    isLidOpen: true,
                    lidOpenCounter: 1,
                    rssi: -46
                )
                self.handoffAirPodsShowcaseToConnected(
                    AirPodsProximityMonitor.ShowcaseUpdate(
                        packet: wornPacket,
                        displayName: name,
                        isPairedToThisMac: true
                    )
                )
            }
        case .airPodsGen4Connect:
            let battery = NotchAudioNotice.Battery(leftPercent: 94, rightPercent: 92, casePercent: 78)
            receiveAudioEvent(.init(id: UUID().uuidString, kind: .airPods, model: .airPodsGen4,
                                    productID: AirPodsModel.airPodsGen4.defaultProductID, displayName: "AirPods 4",
                                    battery: battery, placement: .init(left: true, right: true)))
        case .airPodsMaxConnect:
            let battery = NotchAudioNotice.Battery(mainPercent: 88)
            receiveAudioEvent(.init(id: UUID().uuidString, kind: .airPods, model: .airPodsMax,
                                    productID: AirPodsModel.airPodsMax.defaultProductID, displayName: "AirPods Max",
                                    battery: battery))
        case .beatsConnect:
            let battery = NotchAudioNotice.Battery(leftPercent: 89, rightPercent: 91, casePercent: 64)
            receiveAudioEvent(.init(id: UUID().uuidString, kind: .airPods, model: .beatsEarbuds,
                                    productID: AirPodsModel.beatsEarbuds.defaultProductID, displayName: "Beats Fit Pro",
                                    battery: battery, placement: .init(left: true, right: true)))
        case .airPodsListeningMode:
            let name = appState.t("notch.audio.preview_name")
            let key = "preview-airpods-mode"
            receiveSystemEvent(
                .listeningMode(AirPodsListeningModeNotice(deviceKey: key, deviceName: name, mode: .noiseCancellation, previousMode: .off)),
                forceImmediate: true
            )
            volumePreviewTask?.cancel()
            volumePreviewTask = Task { @MainActor [weak self] in
                for (delayMs, nextMode, prevMode) in [(950, AirPodsListeningMode.transparency, AirPodsListeningMode.noiseCancellation),
                                                      (950, AirPodsListeningMode.adaptive, AirPodsListeningMode.transparency)] {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard !Task.isCancelled, let self, self.isSurfaceActive,
                          case .listeningMode(let cur) = self.model.systemEvent, cur.deviceKey == key else { return }
                    self.receiveSystemEvent(
                        .listeningMode(AirPodsListeningModeNotice(deviceKey: key, deviceName: name, mode: nextMode, previousMode: prevMode)),
                        forceImmediate: true
                    )
                }
            }
        case .weatherSunny:
            let city = appState.prefs.weatherManualCity?.name ?? appState.t("notch.weather.sample_city")
            let snapshot = WeatherSnapshot(
                cityName: city,
                temperatureC: 20,
                apparentTemperatureC: 20,
                dailyHighC: 22,
                dailyLowC: 15,
                precipitationProbability: 10,
                condition: .clear,
                dailyCondition: .clear,
                isDay: true
            )
            let morningDate = Calendar.current.date(bySettingHour: 8, minute: 30, second: 0, of: Date()) ?? Date()
            let notice = WeatherGreetingComposer.compose(
                snapshot: snapshot,
                slot: .morning,
                at: morningDate,
                language: appState.language
            )
            receiveWeatherGreeting(notice, forceImmediate: true)
        case .weatherRainCold:
            let city = appState.prefs.weatherManualCity?.name ?? appState.t("notch.weather.sample_city")
            let snapshot = WeatherSnapshot(
                cityName: city,
                temperatureC: 6,
                apparentTemperatureC: 3,
                dailyHighC: 9,
                dailyLowC: 4,
                precipitationProbability: 85,
                condition: .rain,
                dailyCondition: .rain,
                isDay: false
            )
            let eveningDate = Calendar.current.date(bySettingHour: 19, minute: 30, second: 0, of: Date()) ?? Date()
            let notice = WeatherGreetingComposer.compose(
                snapshot: snapshot,
                slot: .evening,
                at: eveningDate,
                language: appState.language
            )
            receiveWeatherGreeting(notice, forceImmediate: true)
        case .batteryLimitReached:
            let limit = appState.prefs.chargeLimitPercent
            receiveSystemEvent(
                .battery(BatteryMilestoneNotice(kind: .chargeLimitReached(limitPercent: limit), chargePercent: limit)),
                forceImmediate: true
            )
        case .batteryLow:
            receiveSystemEvent(
                .battery(BatteryMilestoneNotice(kind: .low20, chargePercent: 20)),
                forceImmediate: true
            )
        case .bluetoothKeyboard:
            receiveSystemEvent(
                .bluetooth(BluetoothPeripheralNotice(
                    id: "preview-bt-keyboard",
                    name: appState.t("notch.bt.sample_keyboard"),
                    kind: .keyboard,
                    event: .connected,
                    batteryPercent: 84
                )),
                forceImmediate: true
            )
        case .bluetoothMouse:
            receiveSystemEvent(
                .bluetooth(BluetoothPeripheralNotice(
                    id: "preview-bt-mouse",
                    name: appState.t("notch.bt.sample_mouse"),
                    kind: .mouse,
                    event: .lowBattery,
                    batteryPercent: 12
                )),
                forceImmediate: true
            )
        case .volumeUp:
            presentVolumeHUD(NotchVolumeState(level: 0.46, isMuted: false))
            volumePreviewTask?.cancel()
            volumePreviewTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .volumeHUD else { return }
                self.presentVolumeHUD(NotchVolumeState(level: 0.74, isMuted: false))
            }
        case .volumeMute:
            presentVolumeHUD(NotchVolumeState(level: 0.48, isMuted: false))
            volumePreviewTask?.cancel()
            volumePreviewTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .volumeHUD else { return }
                self.presentVolumeHUD(NotchVolumeState(level: 0.48, isMuted: true))
            }
        case .brightnessDisplay:
            presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 0.42, isMuted: false))
            volumePreviewTask?.cancel()
            volumePreviewTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .volumeHUD else { return }
                self.presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 0.78, isMuted: false))
            }
        case .privacyCamera:
            receiveSystemEvent(
                .privacy(PrivacySensorNotice(kind: .camera, isActive: true, deviceName: "FaceTime HD")),
                forceImmediate: true
            )
        case .privacyMic:
            receiveSystemEvent(
                .privacy(PrivacySensorNotice(kind: .microphone, isActive: true, deviceName: "MacBook Pro")),
                forceImmediate: true
            )
        case .networkHotspot:
            receiveSystemEvent(
                .network(NetworkTransitionNotice(kind: .connectedHotspot)),
                forceImmediate: true
            )
        case .networkOffline:
            receiveSystemEvent(
                .network(NetworkTransitionNotice(kind: .wentOffline)),
                forceImmediate: true
            )
        case .timerComplete:
            receiveSystemEvent(
                .timerComplete(id: UUID(), duration: 25 * 60),
                forceImmediate: true
            )
        case .dropShelf:
            let sample1 = NotchDropItem(
                url: URL(fileURLWithPath: "/tmp/Saum-Report.pdf"),
                fileName: "Saum-Report.pdf",
                isDirectory: false,
                fileSizeBytes: 420_000
            )
            let sample2 = NotchDropItem(
                url: URL(fileURLWithPath: "/tmp/Design-Mockup.png"),
                fileName: "Design-Mockup.png",
                isDirectory: false,
                fileSizeBytes: 1_280_000
            )
            model.dropShelfItems = [sample1, sample2]
            model.dropShelfIcons = [
                sample1.id: NSWorkspace.shared.icon(for: .pdf),
                sample2.id: NSWorkspace.shared.icon(for: .png)
            ]
            openDropShelf(targeted: false)
        case .nowPlaying:
            let cover = NotchNowPlayingArtworkFactory.previewCover(variant: 0)
            let sampleTrack = NowPlayingTrack(
                source: .appleMusic,
                trackID: "preview:midnight-city",
                title: "Midnight City",
                artist: "M83",
                album: "Hurry Up, We're Dreaming",
                duration: 243,
                elapsedAtSnapshot: 78,
                snapshotDate: Date(),
                isPlaying: true
            )
            model.nowPlayingTrack = sampleTrack
            model.nowPlayingArtwork = cover.image
            model.nowPlayingAccentColor = cover.accent
            openNowPlaying()
        }
    }

    func previewExpand() {
        guard isSurfaceActive else { return }
        expand()
    }

    func previewCollapse() {
        guard isSurfaceActive else { return }
        collapse(allowCountdownRestore: false)
    }

    func previewHoverPeek() {
        guard isSurfaceActive else { return }
        enterHoverPeek()
    }

    func previewFocusHUD() {
        guard isSurfaceActive else { return }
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

    func previewSchedulePeek(countdown: Bool = false) {
        guard isSurfaceActive else { return }
        let now = Date()
        let event = model.scheduleDigest.displayEvents.first ?? CalendarEventSummary(
            id: "preview-upcoming",
            title: appState.t("notch.preview.sample_event_title"),
            startDate: now.addingTimeInterval(countdown ? 5 : 15 * 60),
            endDate: now.addingTimeInterval(45 * 60),
            isAllDay: false,
            calendarTitle: "Calendar",
            colorRed: 0.24,
            colorGreen: 0.58,
            colorBlue: 0.98,
            location: appState.t("notch.preview.sample_location")
        )
        presentSchedulePeek(for: event, now: now, persistent: countdown)
    }

    func injectBenchSampleData(focusActive: Bool, sampleEvents: [CalendarEventSummary]) {
        guard isSurfaceActive else { return }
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
        model.dayAgendas = NotchSchedulePlanner.buildDayAgendas(from: sampleEvents, now: now)
        model.visibleEventCount = min(2, digest.displayEvents.count)
        syncPanelMousePassThrough()
    }

    func injectBenchNowPlaying(track: NowPlayingTrack?, artwork: NSImage?, accent: NSColor?, lyrics: SongLyrics? = nil) {
        guard isSurfaceActive else { return }
        model.benchLyrics = lyrics
        handleNowPlayingUpdate(track: track, artwork: artwork, tint: accent)
    }

    func openNowPlayingForBench() {
        openNowPlaying()
    }

    func previewSelectDayOffset(_ offset: Int) {
        guard isSurfaceActive else { return }
        selectDayOffset(offset, haptic: false)
    }

    /// Previews a single crisp Apple-style notification banner inside the Notch Island.
    func previewSingleNotification() {
        guard isSurfaceActive else { return }
        let sample = NotchNotificationItem(
            id: "preview-single-\(UUID().uuidString)",
            source: .accessibilityBanner,
            bundleIdentifier: nil,
            appName: "Antigravity",
            title: "Antigravity",
            body: appState.t("notch.notif.preview_single_body"),
            isMirroredFromPhone: false
        )
        let icon = notificationMonitor.resolveLocalAppIcon(bundleIdentifier: nil, appName: "Antigravity")
        handleIncomingNotification(sample, icon: icon, axBanner: nil, bypassMuteAndMode: true)
    }

    /// Previews a burst of stacked notifications (expanding vertically up to 3 rows + overflow, with accelerated dismissal).
    func previewStackedNotifications() {
        guard isSurfaceActive else { return }
        dismissAllNotifications(userInitiated: false)
        let now = Date()
        let samples: [NotchNotificationItem] = [
            NotchNotificationItem(
                id: "preview-stack-1-\(UUID().uuidString)",
                source: .notificationDatabase,
                appName: appState.t("notch.notif.preview_meituan_app"),
                title: appState.t("notch.notif.preview_meituan_title"),
                body: appState.t("notch.notif.preview_meituan_body"),
                isMirroredFromPhone: true,
                receivedAt: now.addingTimeInterval(-0.6)
            ),
            NotchNotificationItem(
                id: "preview-stack-2-\(UUID().uuidString)",
                source: .notificationDatabase,
                appName: "QQ",
                title: appState.t("notch.notif.preview_chat_title"),
                body: appState.t("notch.notif.preview_chat_body"),
                isMirroredFromPhone: true,
                receivedAt: now.addingTimeInterval(-0.4)
            ),
            NotchNotificationItem(
                id: "preview-stack-3-\(UUID().uuidString)",
                source: .notificationDatabase,
                appName: "bilibili",
                title: "HOMOLAB",
                body: appState.t("notch.notif.preview_video_body"),
                isMirroredFromPhone: true,
                receivedAt: now.addingTimeInterval(-0.2)
            ),
            NotchNotificationItem(
                id: "preview-stack-4-\(UUID().uuidString)",
                source: .accessibilityBanner,
                appName: "Antigravity",
                title: "Antigravity",
                body: appState.t("notch.notif.preview_single_body"),
                isMirroredFromPhone: false,
                receivedAt: now
            )
        ]
        for item in samples {
            let icon = notificationMonitor.resolveLocalAppIcon(bundleIdentifier: item.bundleIdentifier, appName: item.appName)
            handleIncomingNotification(item, icon: icon, axBanner: nil, bypassMuteAndMode: true)
        }
    }

    private func previewPairedNotifications() {
        for bundle in ["com.apple.finder", "com.apple.Safari"] {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            let item = NotchNotificationItem(source: .notificationDatabase, bundleIdentifier: bundle,
                appName: name, title: name, body: appState.t("notch.notif.preview_chat_body"))
            handleIncomingNotification(item, icon: NSWorkspace.shared.icon(forFile: url.path),
                                       axBanner: nil, bypassMuteAndMode: true)
        }
    }

    /// Deterministic notification fixture injector for UI benchmarks and visual audits.
    func injectBenchNotificationStack(count: Int) {
        guard isSurfaceActive else { return }
        dismissAllNotifications(userInitiated: false)
        if count == 2 {
            previewPairedNotifications()
        } else if count <= 1 {
            previewSingleNotification()
        } else {
            previewStackedNotifications()
        }
    }

    /// Presents a Saum-originated system alert in the Notch Island when notification response is enabled.
    func presentSaumAlert(_ anomaly: Anomaly) {
        guard isSurfaceActive, appState.prefs.notchNotificationMode != .off else { return }
        let item = NotchNotificationItem(
            id: "saum-alert-\(anomaly.id)",
            source: .saum,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            appName: "Saum",
            title: anomaly.title,
            body: anomaly.detail,
            isMirroredFromPhone: false,
            severity: anomaly.severity,
            fingerprint: "saum|\(anomaly.id)|\(anomaly.detail)"
        )
        handleIncomingNotification(item, icon: nil, axBanner: nil, bypassMuteAndMode: anomaly.severity == .critical)
    }

    func stop() {
        removeSettingsPreview()
        guard isStarted else { return }
        isStarted = false
        displayChangeTask?.cancel()
        displayDevices = ExternalDisplayConnections()
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
        deactivateSurface()
        remindedEventIDs.removeAll(keepingCapacity: false)
        dismissedCountdownEventIDs.removeAll(keepingCapacity: false)
    }

    // MARK: - Lifecycle & Multi-Screen Notched-Only Display Binding

    private func start() {
        isStarted = true
        _ = displayDevices.update(Self.externalDisplays())
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                refreshDisplayBinding()
                displayChangeTask?.cancel()
                displayChangeTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(260))
                    guard !Task.isCancelled, let self, isStarted else { return }
                    let changes = displayDevices.update(Self.externalDisplays())
                    if isSurfaceActive, appState.prefs.notchShowDisplayConnections {
                        for notice in changes { presentUSBConnection(notice) }
                    }
                }
            }
        }
        refreshDisplayBinding()
    }

    private static func externalDisplays() -> [UInt32: String] {
        var result: [UInt32: String] = [:]
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  CGDisplayIsBuiltin(number.uint32Value) == 0 else { continue }
            result[number.uint32Value] = screen.localizedName
        }
        return result
    }

    /// Binds Notch Island strictly to an active hardware-notched display.
    /// Automatically sleeps and releases all windows/monitors in clamshell or external-only mode,
    /// and resumes seamlessly the moment a notched display becomes active again.
    func refreshDisplayBinding() {
        guard isStarted else { return }
        let notchedScreen = targetNotchScreen()
        let hasNotch = (notchedScreen != nil)
        if appState.hasHardwareNotchScreen != hasNotch {
            appState.hasHardwareNotchScreen = hasNotch
        }

        guard let screen = notchedScreen else {
            removeSettingsPreview()
            if isSurfaceActive {
                deactivateSurface()
            }
            return
        }

        cachedOtherScreenFrames = NSScreen.screens
            .filter { $0 !== screen }
            .map(\.frame)

        if let preview = settingsPreview {
            preview.updateScreenGeometry(for: screen)
            preview.positionPanel(on: screen)
        }

        if !isSurfaceActive {
            activateSurface(on: screen)
        } else {
            updateScreenGeometry(for: screen)
            positionPanel(on: screen)
            syncPanelVisibility()
        }
    }

    private func activateSurface(on screen: NSScreen) {
        isSurfaceActive = true
        updateScreenGeometry(for: screen)
        ensurePanel()
        focusMonitor.setLanguage(appState.language)
        focusMonitor.start()
        syncUSBMonitor()
        syncAudioMonitor()
        syncWeatherMonitor()
        syncSystemEventMonitors()
        model.showCalendarSection = appState.prefs.notchShowCalendar
        if appState.prefs.notchShowCalendar {
            calendarMonitor.start()
        } else {
            model.calendarAccess = CalendarEventMonitor.currentAccessStatus()
            model.scheduleDigest = .empty
            model.visibleEventCount = 0
        }
        let initialCaps = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
        lastObservedCapsLock = initialCaps
        model.isCapsLockActive = initialCaps
        model.hideNotificationPreview = appState.prefs.notchNotificationHidePreview
        model.notificationPrivacyMode = appState.prefs.notchNotificationPrivacyMode
        syncNotificationMonitor()
        positionPanel(on: screen)
        installPointerMonitors()
        syncPanelVisibility()
    }

    private func deactivateSurface() {
        isSurfaceActive = false
        isPointerInsideIsland = false
        cachedOtherScreenFrames = []
        cancelPendingTimers()
        removePointerMonitors()
        removeDismissMonitors()
        focusMonitor.stop()
        calendarMonitor.stop()
        usbMonitor.stop()
        audioMonitor.stop()
        airPodsProximityMonitor.stop()
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil
        weatherMonitor.stop()
        volumeMonitor.stop()
        brightnessMonitor.stop()
        privacySensorMonitor.stop()
        networkMonitor.stop()
        bluetoothHIDMonitor.stop()
        nowPlayingMonitor.stop()
        if !isPreviewSurface { appState.onMusicSamplingTick = nil }
        nowPlayingTickTask?.cancel()
        nowPlayingTickTask = nil
        batteryMilestoneTracker.reset()
        timerTickTask?.cancel()
        timerTickTask = nil
        volumePreviewTask?.cancel()
        volumePreviewTask = nil
        pendingWeather = nil
        pendingSystemEvent = nil
        pendingAudio = nil
        audioShownAt = nil
        clearDeferredEjections()
        pendingUSB = PendingUSBNotices()
        notificationMonitor.stop()
        notificationQueue.clearAll()
        axBannerByNotificationID.removeAll(keepingCapacity: false)

        tearDownDropSensorPanel()
        dropUntargetTask?.cancel()
        dropUntargetTask = nil
        sensorDropTargeted = false
        panelDropTargeted = false

        panel?.orderOut(nil)
        panel?.contentViewController = nil
        panel?.contentView = nil
        panel = nil
        model.phase = .collapsed
        model.usbNotice = nil
        model.audioNotice = nil
        model.weatherNotice = nil
        model.weatherWingWidth = nil
        model.weatherDetailsRevealed = false
        model.volumeState = nil
        model.volumeBoundaryImpulse = 0
        model.systemEvent = nil
        model.systemEventWingWidth = nil
        model.systemEventDetailsRevealed = false
        model.activeTimer = nil
        model.showTimerPresetBar = false
        cancelDropShelfThumbnailTasks()
        dropShelfQueue.clear()
        model.dropShelfItems = []
        model.dropShelfIcons.removeAll(keepingCapacity: false)
        model.dropShelfThumbnailIDs.removeAll(keepingCapacity: false)
        model.isDropTargeted = false
        lyricsLoadTask?.cancel()
        lyricsLoadTask = nil
        lyricsLoadingKey = nil
        rawNowPlayingLyrics = nil
        model.nowPlayingTrack = nil
        model.nowPlayingArtwork = nil
        model.nowPlayingLyrics = nil
        model.nowPlayingLyricsFailed = false
        model.holdCollapsedLyricChin = false
        model.focusHUD = nil
        model.previewEvent = nil
        model.isPersistentSchedulePeek = false
        model.isCapsLockActive = false
        model.privacySensorSnapshot = PrivacySensorSnapshot()
        model.visibleNotifications = []
        model.notificationOverflowCount = 0
        notificationIcons.removeAll(keepingCapacity: false)
        model.isNotificationStackHovered = false
        model.scheduleDigest = .empty
        model.dayAgendas = []
        model.selectedDayOffset = 0
        model.visibleEventCount = 0
        lastObservedExternalPower = nil
        lastObservedCapsLock = nil
        CATransaction.flush()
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
        if isPreviewSurface { p.setAccessibilityIdentifier("SaumNotchPreview") }
        p.onVerticalSwipeDelta = { [weak self] deltaY in
            self?.handleScrollGesture(deltaY: deltaY)
        }
        p.onHorizontalDayStep = { [weak self] step in
            self?.stepDay(by: step)
        }
        p.isExpandedProvider = { [weak self] in
            self?.model.phase == .expanded || self?.model.phase == .dropShelf
        }
        p.onDirectNotchClick = { [weak self] in
            self?.handleDirectNotchTap()
        }
        p.onRightClickDismiss = { [weak self] in
            guard let self, self.isSurfaceActive else { return }
            if self.model.phase == .notificationStack {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                self.dismissAllNotifications(userInitiated: true)
            } else if self.showingPeripheralNotice
                || self.model.phase == .weatherGreeting
                || self.model.phase == .systemEvent
                || self.model.phase == .volumeHUD {
                self.collapse(userInitiated: true)
            }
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
            previewMusic: isPreviewSurface || appState.suppressPreferencesPersistence,
            appState: appState,
            model: model,
            onTapNotch: { [weak self] in
                self?.handleDirectNotchTap()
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
            onDismissSchedulePeek: { [weak self] in
                self?.dismissSchedulePeek(suppressPersistent: true)
            },
            onSelectDayOffset: { [weak self] offset in
                self?.selectDayOffset(offset, haptic: true)
            },
            onOpenNotification: { [weak self] item in
                self?.openNotificationItem(item)
            },
            onDismissNotification: { [weak self] id in
                self?.dismissNotificationItem(id: id)
            },
            onDismissAllNotifications: { [weak self] in
                self?.dismissAllNotifications(userInitiated: true)
            },
            onStartTimer: { [weak self] duration in
                self?.startTimer(duration: duration)
            },
            onToggleTimerPause: { [weak self] in
                self?.toggleTimerPause()
            },
            onCancelTimer: { [weak self] in
                self?.cancelTimer()
            },
            onToggleTimerPresets: { [weak self] in
                self?.toggleTimerPresetBar()
            },
            onOpenDropShelf: { [weak self] in
                self?.openDropShelf(targeted: false)
            },
            onRevealDropItem: { [weak self] item in
                self?.revealDropShelfItem(item)
            },
            onRemoveDropItem: { [weak self] id in
                self?.removeDropShelfItem(id: id)
            },
            onClearDropShelf: { [weak self] in
                self?.clearDropShelf()
            },
            onAirDropShelf: { [weak self] in
                self?.airDropShelfItems()
            },
            onOpenNowPlaying: { [weak self] in
                self?.openNowPlaying()
            },
            onToggleNowPlayingPlayPause: { [weak self] in
                self?.toggleNowPlayingPlayPause()
            },
            onPreviousNowPlayingTrack: { [weak self] in
                self?.previousNowPlayingTrack()
            },
            onNextNowPlayingTrack: { [weak self] in
                self?.nextNowPlayingTrack()
            },
            onSeekNowPlaying: { [weak self] fraction in
                self?.seekNowPlaying(to: fraction)
            },
            onToggleNowPlayingLyrics: { [weak self] in
                self?.toggleNowPlayingLyrics()
            },
            onOpenNowPlayingApp: { [weak self] in
                self?.openNowPlayingApp()
            },
            onOpenAgendaFromMusic: { [weak self] in
                self?.expand()
            },
            onConnectAirPodsShowcase: { [weak self] in
                self?.connectAirPodsFromShowcase()
            },
            onDismissAirPodsShowcase: { [weak self] in
                self?.airPodsProximityMonitor.dismissManually()
                self?.collapse(userInitiated: true)
            },
            onCollapse: { [weak self] in
                self?.collapse(userInitiated: true)
            }
        )

        let hosting = NSHostingView(rootView: rootSwiftUI)
        hosting.frame = rect
        hosting.autoresizingMask = [.width, .height]

        let dropContainer = NotchDropHostingContainerView(frame: rect)
        dropContainer.autoresizingMask = [.width, .height]
        dropContainer.isDropEnabled = { [weak self] in
            guard let self else { return false }
            return self.isSurfaceActive
                && !self.isPreviewSurface
                && self.appState.prefs.notchDropShelfEnabled
                && !NotchDropShelfOutgoingDragState.isDraggingOut
        }
        dropContainer.onDragHoverChanged = { [weak self] targeted in
            self?.handleDropShelfHoverChanged(targeted, fromSensor: false)
        }
        dropContainer.onFilesDropped = { [weak self] urls in
            self?.handleDroppedFiles(urls)
        }
        dropContainer.addSubview(hosting)
        p.contentView = dropContainer
        self.panel = p
    }

    private func updateScreenGeometry(for screen: NSScreen) {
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
        if let coordinates = notchMenuBarCoordinates(on: screen) {
            model.restingSideClearance = NotchRestingLayout.sideClearance(
                cutout: coordinates.cutout, menuBar: coordinates.bar,
                statusFrames: MenuBarOverflowController.visibleStatusFrames(excludingWindowIDs: excludedBarrierWindowIDs())
            )
        }
    }

    /// Resolves the active hardware-notched screen's top-bar and camera cutout coordinates in Quartz space.
    /// Always prefers a screen with valid auxiliary cutout areas so a non-notched secondary display can never
    /// cause transient cards or resting clearance queries to collapse to `nil`.
    private func resolvedNotchedScreen() -> NSScreen? {
        if let screen = panel?.screen, screen.auxiliaryTopLeftArea != nil, screen.auxiliaryTopRightArea != nil {
            return screen
        }
        return targetNotchScreen()
    }

    /// Physical display top-bar geometry for transient 2.6–5.4s floating Notch cards (`.systemEvent`,
    /// `.audioConnection`, `.weatherGreeting`, `.usbConnection`). Because these cards live on
    /// `statusWindow + 3` just like Volume/Focus/Notification/Music HUDs, they size their wings against
    /// the physical display space flanking the camera rather than letting `Saum.Primary` or transient
    /// Control Center icons crush them into the narrow below-notch fallback.
    private func peripheralMenuBarGeometry() -> (cutout: CGRect, bar: CGRect, statusFrames: [CGRect])? {
        if isEmbeddedShowcase {
            let cutout = CGRect(x: 560, y: 0, width: model.notchWidth, height: model.notchHeight)
            let bar = CGRect(x: 0, y: 0, width: 1304, height: model.notchHeight)
            return (cutout, bar, [])
        }
        guard let screen = resolvedNotchedScreen(),
              let coordinates = notchMenuBarCoordinates(on: screen) else { return nil }
        return (coordinates.cutout, coordinates.bar, [])
    }

    private func notchMenuBarCoordinates(on screen: NSScreen) -> (cutout: CGRect, bar: CGRect)? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return nil }
        let display = CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        let bar = CGRect(x: display.minX, y: display.minY, width: display.width, height: model.notchHeight)
        let cutout = CGRect(x: display.minX + left.maxX - screen.frame.minX, y: bar.minY,
                            width: right.minX - left.maxX, height: bar.height)
        return (cutout, bar)
    }

    private func positionPanel(on screen: NSScreen) {
        guard let p = panel else { return }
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
        positionDropSensorPanel(on: screen)
    }

    /// Maintains a tiny native `NSDraggingDestination` sensor panel strictly inside the physical
    /// camera notch cutout (1 level below `panel`) so Finder/Desktop CoreDrag sessions always hit-test
    /// immediately even when the main panel is collapsed (`ignoresMouseEvents = true`) or CoreDrag
    /// suppresses global `.leftMouseDragged` events. Destroyed completely when disabled.
    private func syncDropSensorPanel() {
        let shouldExist = isSurfaceActive
            && !isPreviewSurface
            && !appState.suppressPreferencesPersistence
            && settingsPreview == nil
            && appState.prefs.notchDropShelfEnabled
            && model.hasHardwareNotch
        guard shouldExist, let screen = targetNotchScreen() ?? panel?.screen else {
            tearDownDropSensorPanel()
            return
        }

        if dropSensorPanel == nil {
            let sensor = NotchDropSensorPanel(
                contentRect: NSRect(x: 0, y: 0, width: max(model.notchWidth, 160), height: max(model.notchHeight, 28)),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            sensor.isOpaque = false
            // 2% black alpha is invisible behind the black hardware camera bezel while guaranteeing
            // WindowServer / CoreDrag hit-tests the entire notch cutout across SDR & EDR displays.
            sensor.backgroundColor = NSColor.black.withAlphaComponent(0.02)
            sensor.hasShadow = false
            sensor.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
            sensor.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            sensor.hidesOnDeactivate = false
            sensor.isMovable = false
            sensor.ignoresMouseEvents = false
            sensor.onDirectNotchClick = { [weak self] in
                self?.handleDirectNotchTap()
            }

            let container = NotchDropHostingContainerView(frame: NSRect(origin: .zero, size: sensor.frame.size))
            container.autoresizingMask = [.width, .height]
            container.isDropEnabled = { [weak self] in
                guard let self else { return false }
                return self.isSurfaceActive
                    && !self.isPreviewSurface
                    && self.settingsPreview == nil
                    && self.appState.prefs.notchDropShelfEnabled
                    && !NotchDropShelfOutgoingDragState.isDraggingOut
            }
            container.onDragHoverChanged = { [weak self] targeted in
                self?.handleDropShelfHoverChanged(targeted, fromSensor: true)
            }
            container.onFilesDropped = { [weak self] urls in
                self?.handleDroppedFiles(urls)
            }
            sensor.contentView = container
            dropSensorPanel = sensor
        }

        positionDropSensorPanel(on: screen)
        if let sensor = dropSensorPanel, !sensor.isVisible {
            sensor.orderFrontRegardless()
        }
    }

    private func positionDropSensorPanel(on screen: NSScreen) {
        guard let sensor = dropSensorPanel else { return }
        let trueNotchCenterX = NotchSchedulePlanner.notchCenterX(
            screenFrame: screen.frame,
            auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
            auxiliaryTopRight: screen.auxiliaryTopRightArea
        )
        let width = round(max(model.notchWidth, 160))
        let height = round(max(model.notchHeight, 28))
        let originX = round(trueNotchCenterX - width * 0.5)
        let originY = round(screen.frame.maxY - height)
        sensor.setFrame(NSRect(x: originX, y: originY, width: width, height: height), display: false)
    }

    private func tearDownDropSensorPanel() {
        sensorDropTargeted = false
        dropSensorPanel?.orderOut(nil)
        dropSensorPanel?.contentView = nil
        dropSensorPanel = nil
    }

    private func targetNotchScreen() -> NSScreen? {
        Self.selectPhysicalNotchScreen()
    }

    private static func selectPhysicalNotchScreen() -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        var byID: [String: NSScreen] = [:]
        var descriptors: [DisplayScreenDescriptor] = []
        descriptors.reserveCapacity(screens.count)

        for (index, screen) in screens.enumerated() {
            let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let displayID = num.map { CGDirectDisplayID($0.uint32Value) }
            let id = displayID.map { String($0) } ?? "screen-\(index)"
            let isBuiltIn = displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false
            byID[id] = screen
            descriptors.append(
                DisplayScreenDescriptor(
                    id: id,
                    frame: screen.frame,
                    auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
                    auxiliaryTopRight: screen.auxiliaryTopRightArea,
                    safeAreaTop: screen.safeAreaInsets.top,
                    isBuiltIn: isBuiltIn
                )
            )
        }

        guard let selected = NotchSchedulePlanner.selectNotchedScreen(from: descriptors) else {
            return nil
        }
        return byID[selected.id]
    }

    // MARK: - Pointer Tracking (Top-Bezel Safe, Zero Jitter, Zero Menu Bar Interference)

    private func installPointerMonitors() {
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

    private func handleModifierFlagsChanged(_ flags: NSEvent.ModifierFlags) {
        guard isSurfaceActive else { return }
        let isCapsOn = flags.contains(.capsLock)
        guard lastObservedCapsLock != isCapsOn else { return }
        lastObservedCapsLock = isCapsOn
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.hudSpring) {
            model.isCapsLockActive = isCapsOn
        }
        syncPanelMousePassThrough()
        presentCapsLockHUD(enabled: isCapsOn)
    }

    private func presentCapsLockHUD(enabled: Bool) {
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
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.hudSpring) {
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
    private func isPointInsideIsland(_ point: CGPoint, currentlyInside: Bool) -> Bool {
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

    private func isLiveExternalFileDrag() -> Bool {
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

    private func handleGlobalDragReleased() {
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

    private func evaluatePointerLocation(isDragging: Bool = false) {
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
                    let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.22, bounce: 0.12)) {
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

    private func enterHoverPeek() {
        guard isSurfaceActive else { return }
        if model.phase == .collapsed && !isPreviewSurface && !appState.suppressPreferencesPersistence {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.hoverPeekSpring) {
            model.phase = .hoverPeek
        }
        syncPanelMousePassThrough()
    }

    private func expand() {
        guard isSurfaceActive else { return }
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

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : Self.expandSpring) {
            model.audioNotice = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.usbNotice = nil
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.showTimerPresetBar = false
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

    private func dismissSchedulePeek(suppressPersistent: Bool) {
        if suppressPersistent, model.isPersistentSchedulePeek, let evtID = model.previewEvent?.id {
            dismissedCountdownEventIDs.insert(evtID)
            if dismissedCountdownEventIDs.count > 64 {
                dismissedCountdownEventIDs.removeFirst()
            }
        }
        collapse(userInitiated: true)
    }

    private func collapse(userInitiated: Bool = false, allowCountdownRestore: Bool = true) {
        let previousPhase = model.phase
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
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                model.visibleNotifications = []
                model.notificationOverflowCount = 0
                model.isNotificationStackHovered = false
                model.selectedDayOffset = 0
                model.focusHUD = nil
                model.weatherNotice = nil
                model.volumeState = nil
                model.systemEvent = nil
                model.showTimerPresetBar = false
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
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                model.visibleNotifications = []
                model.notificationOverflowCount = 0
                model.isNotificationStackHovered = false
                model.selectedDayOffset = 0
                model.usbNotice = nil
                model.audioNotice = nil
                model.audioInitialPose = nil
                model.audioPlacementSteps = []
                model.airPodsShowcase = nil
                model.airPodsShowcaseMorphing = false
                model.airPodsShowcaseConnecting = false
                model.airPodsShowcaseTargetWingWidth = nil
                model.weatherNotice = nil
                model.volumeState = nil
                model.systemEvent = nil
                model.showTimerPresetBar = false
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
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.collapseSpring) {
                model.visibleNotifications = []
                model.notificationOverflowCount = 0
                model.isNotificationStackHovered = false
                model.selectedDayOffset = 0
                model.focusHUD = nil
                model.previewEvent = nil
                model.isPersistentSchedulePeek = false
                model.usbNotice = nil
                model.audioNotice = nil
                model.audioInitialPose = nil
                model.audioPlacementSteps = []
                model.airPodsShowcase = nil
                model.airPodsShowcaseMorphing = false
                model.airPodsShowcaseConnecting = false
                model.airPodsShowcaseTargetWingWidth = nil
                model.weatherNotice = nil
                model.volumeState = nil
                model.systemEvent = nil
                model.showTimerPresetBar = false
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

    private func stepDay(by delta: Int) {
        guard isSurfaceActive, model.phase == .expanded, appState.prefs.notchShowCalendar else { return }
        selectDayOffset(model.selectedDayOffset + delta, haptic: true)
    }

    private func selectDayOffset(_ rawOffset: Int, haptic: Bool) {
        let range = NotchSchedulePlanner.defaultDayOffsetRange
        let clamped = min(max(rawOffset, range.lowerBound), range.upperBound)
        guard clamped != model.selectedDayOffset else { return }
        model.daySlideDirection = clamped > model.selectedDayOffset ? 1 : -1
        if haptic {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
            model.selectedDayOffset = clamped
        }
        syncPanelMousePassThrough()
    }

    private func handleScrollGesture(deltaY: CGFloat) {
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

    private func syncUSBMonitor() {
        if appState.prefs.notchShowUSBConnections {
            usbMonitor.start()
        } else {
            usbMonitor.stop()
            clearDeferredEjections()
            pendingUSB.clear(displayEvents: false)
            if model.phase == .usbConnection, model.usbNotice?.kind.isDisplay == false { collapse() }
        }
        if !appState.prefs.notchShowDisplayConnections {
            pendingUSB.clear(displayEvents: true)
            if model.phase == .usbConnection, model.usbNotice?.kind.isDisplay == true { collapse() }
        }
    }

    private func syncAudioMonitor() {
        if appState.prefs.notchShowAudioConnections {
            if !appState.suppressPreferencesPersistence { audioMonitor.start() }
        } else {
            audioMonitor.stop()
            pendingAudio = nil
            if model.phase == .audioConnection { collapse() }
        }
        if appState.prefs.notchAirPodsCaseOpenPopup {
            if !appState.suppressPreferencesPersistence { airPodsProximityMonitor.start() }
        } else {
            airPodsProximityMonitor.stop()
            airPodsMorphTask?.cancel()
            airPodsMorphTask = nil
            if model.phase == .airPodsShowcase { collapse() }
        }
    }

    private func syncWeatherMonitor() {
        weatherMonitor.updateConfiguration(
            mode: appState.prefs.weatherLocationMode,
            manualCity: appState.prefs.weatherManualCity,
            cadence: appState.prefs.weatherGreetingCadence,
            changeAlertsEnabled: appState.prefs.notchWeatherChangeAlerts,
            language: appState.language
        )
        if appState.prefs.notchShowWeatherGreeting {
            if !appState.suppressPreferencesPersistence {
                weatherMonitor.start()
            }
        } else {
            weatherMonitor.stop()
            pendingWeather = nil
            if model.phase == .weatherGreeting { collapse() }
        }
    }

    @discardableResult
    func receiveWeatherGreeting(_ notice: WeatherGreetingNotice, forceImmediate: Bool = false) -> Bool {
        guard isSurfaceActive, isPreviewSurface || forceImmediate || appState.prefs.notchShowWeatherGreeting else { return false }
        if forceImmediate || (settingsPreview == nil && (model.phase == .collapsed || model.phase == .hoverPeek)) {
            showWeatherGreeting(notice)
        } else {
            pendingWeather = (notice, .now)
        }
        return true
    }

    @discardableResult
    private func showNextPendingWeather() -> Bool {
        guard let pendingWeather else { return false }
        self.pendingWeather = nil
        guard isPreviewSurface || appState.prefs.notchShowWeatherGreeting,
              pendingWeather.receivedAt.duration(to: .now) <= .seconds(90) else { return false }
        showWeatherGreeting(pendingWeather.notice)
        return true
    }

    private func showWeatherGreeting(_ notice: WeatherGreetingNotice) {
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()

        let start = ContinuousClock.now
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let wingWidth: CGFloat?
        if let geometry = peripheralMenuBarGeometry() {
            wingWidth = NotchWeatherGreetingCard.wingWidth(
                cutout: geometry.cutout,
                bar: geometry.bar,
                statusFrames: geometry.statusFrames
            )
        } else {
            wingWidth = nil
        }

        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : Self.hudSpring) {
            model.visibleNotifications = []
            model.notificationOverflowCount = 0
            model.isNotificationStackHovered = false
            model.usbNotice = nil
            model.audioNotice = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.focusHUD = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.previewEvent = nil
            model.isPersistentSchedulePeek = false
            model.weatherWingWidth = wingWidth
            model.weatherDetailsRevealed = reduceMotion
            model.weatherNotice = notice
            model.phase = .weatherGreeting
        }
        syncPanelMousePassThrough()

        let noticeID = notice.id
        hudDismissTask = Task { [weak self] in
            if !reduceMotion {
                try? await Task.sleep(until: start.advanced(by: .milliseconds(90)), clock: .continuous)
                guard !Task.isCancelled, let self,
                      self.model.phase == .weatherGreeting,
                      self.model.weatherNotice?.id == noticeID else { return }
                withAnimation(.spring(duration: 0.34, bounce: 0.16)) {
                    self.model.weatherDetailsRevealed = true
                }
            }
            guard let self, !self.isPreviewSurface else { return }
            try? await Task.sleep(until: start.advanced(by: .milliseconds(5400)), clock: .continuous)
            guard !Task.isCancelled,
                  self.model.phase == .weatherGreeting,
                  self.model.weatherNotice?.id == noticeID else { return }
            if !self.isPointerInsideIsland {
                self.collapse()
            }
        }
    }

    private func scheduleWeatherAutoDismiss(afterSeconds seconds: Double) {
        guard !isPreviewSurface else { return }
        hudDismissTask?.cancel()
        let noticeID = model.weatherNotice?.id
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self,
                  self.model.phase == .weatherGreeting,
                  self.model.weatherNotice?.id == noticeID else { return }
            if !self.isPointerInsideIsland {
                self.collapse()
            }
        }
    }

    // MARK: - Zero-Polling System Monitors (Volume HUD, Bluetooth HID, Network, Battery Milestones, Focus Timer)

    private func syncSystemEventMonitors() {
        let lyricsToggled = model.showLyrics != appState.prefs.notchShowLyrics
        model.showLyrics = appState.prefs.notchShowLyrics
        let nextCollapsedLyrics = appState.prefs.notchShowCollapsedLyrics
        if model.showCollapsedLyrics != nextCollapsedLyrics {
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                model.showCollapsedLyrics = nextCollapsedLyrics
                if !nextCollapsedLyrics { model.holdCollapsedLyricChin = false }
            }
            syncNowPlayingLyricsIfNeeded()
            syncNowPlayingTick()
            syncPanelMousePassThrough()
        } else if lyricsToggled {
            syncNowPlayingLyricsIfNeeded()
        }
        let allowLiveMonitors = !appState.suppressPreferencesPersistence && !isPreviewSurface

        if appState.prefs.notchShowVolumeHUD && allowLiveMonitors {
            volumeMonitor.start()
        } else {
            volumeMonitor.stop()
            if !appState.prefs.notchShowVolumeHUD, model.phase == .volumeHUD, model.volumeState?.kind == .volume {
                collapse()
            }
        }

        if appState.prefs.notchShowBrightnessHUD && allowLiveMonitors {
            brightnessMonitor.start()
        } else {
            brightnessMonitor.stop()
            if !appState.prefs.notchShowBrightnessHUD,
               model.phase == .volumeHUD,
               model.volumeState?.kind == .displayBrightness || model.volumeState?.kind == .keyboardBacklight {
                collapse()
            }
        }

        if appState.prefs.notchShowPrivacyIndicators && allowLiveMonitors {
            privacySensorMonitor.start()
        } else {
            privacySensorMonitor.stop()
            if model.privacySensorSnapshot != PrivacySensorSnapshot() {
                model.privacySensorSnapshot = PrivacySensorSnapshot()
                syncPanelMousePassThrough()
            }
            if !appState.prefs.notchShowPrivacyIndicators {
                if case .privacy = pendingSystemEvent?.payload { pendingSystemEvent = nil }
                if model.phase == .systemEvent, case .privacy = model.systemEvent { collapse() }
            }
        }

        if appState.prefs.notchShowNetworkStatus && allowLiveMonitors {
            networkMonitor.start()
        } else {
            networkMonitor.stop()
            if !appState.prefs.notchShowNetworkStatus {
                if case .network = pendingSystemEvent?.payload { pendingSystemEvent = nil }
                if model.phase == .systemEvent, case .network = model.systemEvent { collapse() }
            }
        }

        if appState.prefs.notchShowBluetoothPeripherals && allowLiveMonitors {
            bluetoothHIDMonitor.start()
        } else {
            bluetoothHIDMonitor.stop()
            if !appState.prefs.notchShowBluetoothPeripherals {
                if case .bluetooth = pendingSystemEvent?.payload { pendingSystemEvent = nil }
                if model.phase == .systemEvent, case .bluetooth = model.systemEvent { collapse() }
            }
        }

        if !appState.prefs.notchShowBatteryMilestones {
            batteryMilestoneTracker.reset()
            if case .battery = pendingSystemEvent?.payload { pendingSystemEvent = nil }
            if model.phase == .systemEvent, case .battery = model.systemEvent { collapse() }
        }

        if !appState.prefs.notchDropShelfEnabled {
            cancelDropShelfThumbnailTasks()
            dropShelfQueue.clear()
            model.dropShelfItems = []
            model.dropShelfIcons.removeAll(keepingCapacity: false)
            model.dropShelfThumbnailIDs.removeAll(keepingCapacity: false)
            sensorDropTargeted = false
            panelDropTargeted = false
            dropUntargetTask?.cancel()
            dropUntargetTask = nil
            model.isDropTargeted = false
            if model.phase == .dropShelf {
                collapse()
            }
        }
        syncDropSensorPanel()

        if appState.prefs.notchShowNowPlaying && allowLiveMonitors {
            nowPlayingMonitor.desktopArtworkEnabled = appState.prefs.notchOnlineArtwork
            nowPlayingMonitor.start()
            appState.onMusicSamplingTick = { [weak self] in self?.nowPlayingMonitor.sampleDesktopPlayers() }
        } else {
            nowPlayingMonitor.stop()
            if !isPreviewSurface { appState.onMusicSamplingTick = nil }
            nowPlayingTickTask?.cancel()
            nowPlayingTickTask = nil
            if !appState.prefs.notchShowNowPlaying {
                lyricsLoadTask?.cancel()
                lyricsLoadTask = nil
                lyricsLoadingKey = nil
                if model.nowPlayingTrack != nil || model.nowPlayingLyrics != nil {
                    model.nowPlayingTrack = nil
                    model.nowPlayingArtwork = nil
                    model.nowPlayingLyrics = nil
                    model.nowPlayingLyricsFailed = false
                    syncPanelMousePassThrough()
                }
                if model.phase == .nowPlaying {
                    collapse()
                }
            }
        }
    }

    // MARK: - Direct Tap Dispatch & Sanctioned Now Playing Card

    private func handleDirectNotchTap() {
        guard isSurfaceActive else { return }
        switch model.phase {
        case .collapsed, .hoverPeek:
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            if model.nowPlayingTrack?.isPlaying == true
                || (model.nowPlayingTrack != nil && !model.hasScheduleBadge && !model.hasTimerBadge) {
                openNowPlaying()
            } else {
                expand()
            }
        case .focusHUD, .volumeHUD:
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            expand()
        case .weatherGreeting:
            collapse(userInitiated: true)
        case .systemEvent:
            if case .timerComplete = model.systemEvent { break }
            collapse(userInitiated: true)
        case .schedulePeek, .notificationStack, .expanded, .dropShelf, .nowPlaying, .usbConnection, .audioConnection, .airPodsShowcase:
            break
        }
    }

    private func handleNowPlayingUpdate(track: NowPlayingTrack?, artwork: NSImage?, tint: NSColor?) {
        guard isSurfaceActive else { return }
        let hadTrack = model.nowPlayingTrack != nil
        let hasTrack = track != nil
        let wasPlaying = model.nowPlayingTrack?.isPlaying == true
        let nextPlaying = track?.isPlaying == true
        let changedTrack = model.nowPlayingTrack?.trackID != track?.trackID
        let shouldAnimate = (hadTrack != hasTrack) || (wasPlaying != nextPlaying) || (model.phase == .nowPlaying && changedTrack)
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if (!hadTrack && hasTrack) || (!wasPlaying && nextPlaying) {
            refreshRestingSideClearance()
        }

        let wasHoldingChin = model.hasCollapsedLyricContent
        let apply = {
            self.model.nowPlayingTrack = track
            self.model.nowPlayingArtwork = artwork
            if let tint {
                self.model.nowPlayingAccentColor = tint
            }
            if track == nil {
                self.model.holdCollapsedLyricChin = false
                self.model.nowPlayingLyrics = nil
                self.model.nowPlayingLyricsFailed = false
            } else if changedTrack {
                // Keep the collapsed chin steadily open across track skips while the next song's lyrics load
                // so the peninsula never retracts and re-expands on F9 / Next / Previous.
                self.model.holdCollapsedLyricChin = wasHoldingChin
                self.model.nowPlayingLyricsFailed = false
                if let nextTrack = track, self.model.nowPlayingLyrics?.id != MusicRecordingKey(nextTrack) {
                    self.model.nowPlayingLyrics = nil
                }
            }
            self.model.clockTick = Date()
        }
        if shouldAnimate {
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                apply()
            }
        } else {
            apply()
        }

        if track == nil {
            lyricsLoadTask?.cancel()
            lyricsLoadTask = nil
            lyricsLoadingKey = nil
            rawNowPlayingLyrics = nil
        } else if let track {
            if changedTrack, rawNowPlayingLyrics?.id != MusicRecordingKey(track) {
                rawNowPlayingLyrics = nil
            }
            observeQQMusicLyricScriptIfAvailable(for: track)
        }
        syncNowPlayingLyricsIfNeeded()

        if track == nil && model.phase == .nowPlaying {
            collapse()
        } else {
            syncNowPlayingTick()
        }
        syncPanelMousePassThrough()
    }

    func openNowPlaying() {
        guard isSurfaceActive, model.nowPlayingTrack != nil else { return }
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
        delayedNotificationTask?.cancel()

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : Self.expandSpring) {
            model.audioNotice = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.usbNotice = nil
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.focusHUD = nil
            model.previewEvent = nil
            model.isPersistentSchedulePeek = false
            model.showTimerPresetBar = false
            model.visibleNotifications = []
            model.notificationOverflowCount = 0
            model.isNotificationStackHovered = false
            model.clockTick = Date()
            model.phase = .nowPlaying
        }
        panel?.ignoresMouseEvents = false
        syncNowPlayingLyricsIfNeeded()
        syncNowPlayingTick()
        if !isPreviewSurface && !appState.suppressPreferencesPersistence { installDismissMonitors() }
    }

    private func syncNowPlayingTick() {
        guard isSurfaceActive, let track = model.nowPlayingTrack else {
            nowPlayingTickTask?.cancel()
            nowPlayingTickTask = nil
            return
        }
        let expandedNeedsTick = model.phase == .nowPlaying
            && (track.source.usesAccessibility || (track.isPlaying && track.duration > 0))
        let collapsedNeedsDesktopSync = model.isResting
            && model.showCollapsedLyrics
            && track.source.usesAccessibility
            && track.isPlaying
            && !isPreviewSurface
            && !appState.suppressPreferencesPersistence
        guard expandedNeedsTick || collapsedNeedsDesktopSync else {
            nowPlayingTickTask?.cancel()
            nowPlayingTickTask = nil
            return
        }
        guard nowPlayingTickTask == nil else { return }
        nowPlayingTickTask = Task { [weak self] in
            while !Task.isCancelled {
                let desktop = self?.model.nowPlayingTrack?.source.usesAccessibility == true
                let isExpanded = self?.model.phase == .nowPlaying
                try? await Task.sleep(for: desktop ? .milliseconds(isExpanded ? 200 : 250) : .seconds(1))
                guard !Task.isCancelled, let self else { return }
                guard isSurfaceActive, let current = model.nowPlayingTrack else {
                    nowPlayingTickTask = nil
                    return
                }
                let stillExpanded = model.phase == .nowPlaying
                    && (current.source.usesAccessibility || (current.isPlaying && current.duration > 0))
                let stillCollapsedDesktop = model.isResting
                    && model.showCollapsedLyrics
                    && current.source.usesAccessibility
                    && current.isPlaying
                    && !isPreviewSurface
                    && !appState.suppressPreferencesPersistence
                guard stillExpanded || stillCollapsedDesktop else {
                    nowPlayingTickTask = nil
                    return
                }
                if desktop && !isPreviewSurface && !appState.suppressPreferencesPersistence {
                    nowPlayingMonitor.sampleDesktopPlayers()
                }
                if model.phase == .nowPlaying {
                    let now = Date()
                    if current.isPlaying && Int(current.estimatedElapsed(at: now)) != Int(current.estimatedElapsed(at: model.clockTick)) {
                        model.clockTick = now
                    }
                }
            }
        }
    }

    private func toggleNowPlayingPlayPause() {
        guard isSurfaceActive, let cur = model.nowPlayingTrack else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        if isPreviewSurface || appState.suppressPreferencesPersistence {
            let next = cur.updating(isPlaying: !cur.isPlaying, snapshotDate: Date())
            handleNowPlayingUpdate(track: next, artwork: model.nowPlayingArtwork, tint: model.nowPlayingAccentColor)
        } else {
            nowPlayingMonitor.togglePlayPause()
        }
    }

    private func nextNowPlayingTrack() {
        guard isSurfaceActive else { return }
        model.nowPlayingSkipDirection = 1
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        if isPreviewSurface {
            cyclePreviewMusicTrack()
        } else {
            nowPlayingMonitor.nextTrack()
        }
    }

    private func previousNowPlayingTrack() {
        guard isSurfaceActive else { return }
        model.nowPlayingSkipDirection = -1
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        if isPreviewSurface {
            cyclePreviewMusicTrack()
        } else {
            nowPlayingMonitor.previousTrack()
        }
    }

    private func toggleNowPlayingLyrics() {
        guard isSurfaceActive else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if isPreviewSurface {
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                model.showLyrics.toggle()
            }
        } else {
            let next = !appState.prefs.notchShowLyrics
            appState.prefs.notchShowLyrics = next
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                model.showLyrics = next
            }
        }
        syncNowPlayingLyricsIfNeeded()
        syncPanelMousePassThrough()
    }

    func toggleCollapsedLyrics() {
        guard isSurfaceActive, appState.prefs.notchIslandEnabled, appState.prefs.notchShowNowPlaying else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let next = !appState.prefs.notchShowCollapsedLyrics
        appState.prefs.notchShowCollapsedLyrics = next
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
            model.showCollapsedLyrics = next
            if !next { model.holdCollapsedLyricChin = false }
        }
        syncNowPlayingLyricsIfNeeded()
        syncNowPlayingTick()
        syncPanelMousePassThrough()
    }

    private enum SharedLyricLookupResult: Sendable {
        case line(SongLyrics?), words(SongLyrics?), failed
    }

    /// Loads timed lyrics once per recording whenever either the expanded lyrics stage or the
    /// collapsed chin lyric strip needs them, sharing the result across both surfaces with zero duplicate requests.
    private func syncNowPlayingLyricsIfNeeded() {
        if !appState.suppressPreferencesPersistence && !isPreviewSurface {
            qqPrefersTraditionalLyrics = UserDefaults.standard.bool(forKey: Self.qqTraditionalLyricsKey)
        }
        guard isSurfaceActive, let track = model.nowPlayingTrack else {
            lyricsLoadTask?.cancel()
            lyricsLoadTask = nil
            lyricsLoadingKey = nil
            rawNowPlayingLyrics = nil
            model.nowPlayingLyrics = nil
            model.nowPlayingLyricsFailed = false
            return
        }
        let needsLyrics = model.showCollapsedLyrics || (model.phase == .nowPlaying && model.showLyrics)
        guard needsLyrics else {
            lyricsLoadTask?.cancel()
            lyricsLoadTask = nil
            lyricsLoadingKey = nil
            return
        }
        let key = MusicRecordingKey(track)
        if let benchLyrics = model.benchLyrics {
            if model.nowPlayingLyrics?.id != key || model.nowPlayingLyrics?.lyrics != benchLyrics {
                applyLoadedLyrics((key, benchLyrics), failed: false)
            }
            return
        }
        if isPreviewSurface || appState.suppressPreferencesPersistence {
            if model.nowPlayingLyrics?.id != key {
                let preview = NotchNowPlayingCardView.previewSyncedLyrics(for: track, language: appState.language)
                applyLoadedLyrics((key, preview), failed: false)
            }
            return
        }
        if model.nowPlayingLyrics?.id == key {
            if model.holdCollapsedLyricChin && track.duration > 1.0 {
                let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                    model.holdCollapsedLyricChin = false
                }
                syncPanelMousePassThrough()
            }
            return
        }
        if lyricsLoadingKey == key {
            return
        }

        lyricsLoadTask?.cancel()
        lyricsLoadingKey = key
        model.nowPlayingLyricsFailed = false
        lyricsLoadTask = Task { [weak self] in
            var loaded: SongLyrics?
            var failed = false
            await withTaskGroup(of: SharedLyricLookupResult.self) { group in
                group.addTask {
                    do { return .line(try await NotchLyrics.shared.lookup(track)) }
                    catch { return .failed }
                }
                if track.source.usesAccessibility {
                    group.addTask { .words(try? await NotchLyrics.shared.wordTiming(track)) }
                }
                for await result in group {
                    guard !Task.isCancelled else { group.cancelAll(); return }
                    switch result {
                    case .words(let lyrics?):
                        loaded = lyrics
                        await self?.publishLoadedLyrics(lyrics, for: track, key: key)
                        group.cancelAll()
                        return
                    case .line(let lyrics?):
                        loaded = lyrics
                        await self?.publishLoadedLyrics(lyrics, for: track, key: key)
                    case .failed:
                        failed = true
                    default:
                        break
                    }
                }
            }
            guard !Task.isCancelled, let self, self.lyricsLoadingKey == key else { return }
            self.lyricsLoadingKey = nil
            self.lyricsLoadTask = nil
            if loaded == nil {
                self.applyLoadedLyrics((key, nil), failed: failed)
            }
        }
    }

    private func publishLoadedLyrics(_ lyrics: SongLyrics, for track: NowPlayingTrack, key: MusicRecordingKey) async {
        guard !Task.isCancelled, isSurfaceActive, model.nowPlayingTrack.map(MusicRecordingKey.init) == key else { return }
        applyLoadedLyrics((key, lyrics), failed: false)
        if track.source == .qqMusic, track.duration == 0 || track.usesLyricClock, !lyrics.lines.isEmpty,
           let timeline = await NotchLyrics.shared.timeline(lyrics, for: track), !Task.isCancelled {
            nowPlayingMonitor.setLyricTimeline(timeline, for: track.trackID)
        }
    }

    private func applyLoadedLyrics(_ entry: (id: MusicRecordingKey, lyrics: SongLyrics?), failed: Bool) {
        rawNowPlayingLyrics = entry
        if let track = model.nowPlayingTrack, MusicRecordingKey(track) == entry.id {
            observeQQMusicLyricScriptIfAvailable(for: track)
        }
        let displayedLyrics: SongLyrics? = {
            guard let raw = entry.lyrics else { return nil }
            if model.nowPlayingTrack?.source == .qqMusic && qqPrefersTraditionalLyrics {
                return raw.convertingToTraditionalChinese()
            }
            return raw
        }()
        let displayedEntry = (id: entry.id, lyrics: displayedLyrics)
        let hasTimedLyrics = displayedLyrics.map { !$0.lines.isEmpty } ?? false
        let durationReady = (model.nowPlayingTrack?.duration ?? 0) > 1.0
        let shouldReleaseHold = hasTimedLyrics || durationReady
        let shouldAnimateChin = model.isResting && model.showCollapsedLyrics
        if shouldAnimateChin {
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                model.nowPlayingLyricsFailed = failed
                model.nowPlayingLyrics = displayedEntry
                if shouldReleaseHold { model.holdCollapsedLyricChin = false }
            }
        } else {
            model.nowPlayingLyricsFailed = failed
            model.nowPlayingLyrics = displayedEntry
            if shouldReleaseHold { model.holdCollapsedLyricChin = false }
        }
        syncPanelMousePassThrough()
    }

    /// Automatically tracks whether QQ Music is configured for Traditional Chinese lyrics whenever
    /// its foreground lyric table is visible, so minimizing QQ Music preserves Traditional script seamlessly.
    private func observeQQMusicLyricScriptIfAvailable(for track: NowPlayingTrack) {
        guard track.source == .qqMusic,
              let cue = track.liveLyric,
              let rawEntry = rawNowPlayingLyrics,
              rawEntry.id == MusicRecordingKey(track),
              let rawLyrics = rawEntry.lyrics,
              !rawLyrics.lines.isEmpty else { return }
        let elapsed = track.estimatedElapsed(at: Date())
        let nearLines: [SongLyrics.Line] = {
            if let idx = rawLyrics.frame(at: elapsed, trackDuration: track.duration)?.activeIndex {
                return [idx, idx + 1, idx - 1]
                    .filter { $0 >= 0 && $0 < rawLyrics.lines.count }
                    .map { rawLyrics.lines[$0] }
            }
            return Array(rawLyrics.lines.prefix(24))
        }()
        for line in nearLines {
            if let prefersTraditional = SongLyrics.detectsTraditionalPreference(displayed: cue.text, source: line.text) {
                if qqPrefersTraditionalLyrics != prefersTraditional {
                    qqPrefersTraditionalLyrics = prefersTraditional
                    if !appState.suppressPreferencesPersistence && !isPreviewSurface {
                        UserDefaults.standard.set(prefersTraditional, forKey: Self.qqTraditionalLyricsKey)
                    }
                    let refreshed = prefersTraditional ? rawLyrics.convertingToTraditionalChinese() : rawLyrics
                    model.nowPlayingLyrics = (rawEntry.id, refreshed)
                }
                return
            }
        }
    }

    private func excludedBarrierWindowIDs() -> Set<CGWindowID> {
        guard let wid = excludedBarrierWindowIDProvider?(), wid != 0 else { return [] }
        return [wid]
    }

    func scheduleRestingSideClearanceRefresh(delayMs: Int = 140) {
        guard isSurfaceActive, !isPreviewSurface else { return }
        restingClearanceRefreshTask?.cancel()
        restingClearanceRefreshTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self, self.isSurfaceActive else { return }
            self.refreshRestingSideClearance(animated: true)
        }
    }

    private func refreshRestingSideClearance(animated: Bool = false) {
        guard let screen = resolvedNotchedScreen(),
              let coordinates = notchMenuBarCoordinates(on: screen) else { return }
        let next = NotchRestingLayout.sideClearance(
            cutout: coordinates.cutout, menuBar: coordinates.bar,
            statusFrames: MenuBarOverflowController.visibleStatusFrames(excludingWindowIDs: excludedBarrierWindowIDs())
        )
        guard abs(next - model.restingSideClearance) >= 1.0 else { return }
        if animated && model.isResting {
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                model.restingSideClearance = next
            }
        } else {
            model.restingSideClearance = next
        }
        syncPanelMousePassThrough()
    }

    private func cyclePreviewMusicTrack() {
        let isFirst = model.nowPlayingTrack?.trackID == "preview:midnight-city"
        let cover = NotchNowPlayingArtworkFactory.previewCover(variant: isFirst ? 1 : 0)
        let track: NowPlayingTrack = isFirst
            ? NowPlayingTrack(
                source: .spotify,
                trackID: "preview:starlight",
                title: "Starlight",
                artist: "Muse",
                album: "Black Holes and Revelations",
                duration: 240,
                elapsedAtSnapshot: 42,
                snapshotDate: Date(),
                isPlaying: true
            )
            : NowPlayingTrack(
                source: .appleMusic,
                trackID: "preview:midnight-city",
                title: "Midnight City",
                artist: "M83",
                album: "Hurry Up, We're Dreaming",
                duration: 243,
                elapsedAtSnapshot: 78,
                snapshotDate: Date(),
                isPlaying: true
            )
        handleNowPlayingUpdate(track: track, artwork: cover.image, tint: cover.accent)
    }

    private func seekNowPlaying(to fraction: Double) {
        guard isSurfaceActive, let cur = model.nowPlayingTrack, cur.duration > 1.0 else { return }
        let clamped = min(max(fraction, 0), 1)
        if isPreviewSurface || appState.suppressPreferencesPersistence {
            let next = cur.updating(elapsed: clamped * cur.duration, snapshotDate: Date())
            handleNowPlayingUpdate(track: next, artwork: model.nowPlayingArtwork, tint: model.nowPlayingAccentColor)
        } else {
            nowPlayingMonitor.seek(to: clamped)
        }
    }

    private func openNowPlayingApp() {
        guard !isPreviewSurface else { return }
        nowPlayingMonitor.openSourceApp()
        collapse(userInitiated: true)
    }

    // MARK: - Notch Drop Shelf (Zero-Overhead File Drop Tray)

    func openDropShelf(targeted: Bool) {
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchDropShelfEnabled else { return }
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.expandSpring) {
            model.audioNotice = nil
            model.usbNotice = nil
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.focusHUD = nil
            model.previewEvent = nil
            model.isPersistentSchedulePeek = false
            model.showTimerPresetBar = false
            model.visibleNotifications = []
            model.notificationOverflowCount = 0
            model.isDropTargeted = targeted
            model.phase = .dropShelf
        }
        panel?.ignoresMouseEvents = false
        if !isPreviewSurface { installDismissMonitors() }
    }

    private func handleDropShelfHoverChanged(_ targeted: Bool, fromSensor: Bool) {
        guard isSurfaceActive, appState.prefs.notchDropShelfEnabled else { return }
        if fromSensor {
            sensorDropTargeted = targeted
        } else {
            panelDropTargeted = targeted
        }
        let combined = sensorDropTargeted || panelDropTargeted
        if combined {
            dropUntargetTask?.cancel()
            dropUntargetTask = nil
            dropReleaseCleanupTask?.cancel()
            hoverLeaveTask?.cancel()
            panel?.ignoresMouseEvents = false
            isPointerInsideIsland = true
            if model.phase != .dropShelf {
                openDropShelf(targeted: true)
            } else if !model.isDropTargeted {
                let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.22, bounce: 0.12)) {
                    model.isDropTargeted = true
                }
            }
        } else {
            // Brief 80ms handoff grace so moving a drag from `dropSensorPanel` onto the newly bloomed
            // main `panel` never flickers `isDropTargeted` off between `draggingExited` and `draggingEntered`.
            dropUntargetTask?.cancel()
            dropUntargetTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, let self, self.isSurfaceActive, !self.sensorDropTargeted, !self.panelDropTargeted else { return }
                self.isPointerInsideIsland = self.isPointInsideIsland(NSEvent.mouseLocation, currentlyInside: false)
                let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.22, bounce: 0.12)) {
                    self.model.isDropTargeted = false
                }
                self.syncPanelMousePassThrough()
                if self.model.phase == .dropShelf && self.model.dropShelfItems.isEmpty {
                    self.hoverLeaveTask?.cancel()
                    self.hoverLeaveTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(260))
                        guard !Task.isCancelled, let self,
                              self.model.phase == .dropShelf,
                              !self.model.isDropTargeted,
                              !self.sensorDropTargeted,
                              !self.panelDropTargeted,
                              self.model.dropShelfItems.isEmpty else { return }
                        self.collapse()
                    }
                }
            }
        }
    }

    private func handleDroppedFiles(_ urls: [URL]) {
        guard isSurfaceActive, appState.prefs.notchDropShelfEnabled else { return }
        dropUntargetTask?.cancel()
        dropUntargetTask = nil
        dropReleaseCleanupTask?.cancel()
        dropReleaseCleanupTask = nil
        sensorDropTargeted = false
        panelDropTargeted = false
        let incoming: [NotchDropItem] = urls.map { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .localizedNameKey])
            return NotchDropItem(
                url: url,
                fileName: values?.localizedName ?? url.lastPathComponent,
                isDirectory: values?.isDirectory ?? false,
                fileSizeBytes: values?.fileSize.map(Int64.init)
            )
        }
        let added = dropShelfQueue.add(incoming)
        guard added > 0 else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        syncDropShelfModel()
        if model.phase != .dropShelf {
            openDropShelf(targeted: false)
        } else {
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.22, bounce: 0.12)) {
                model.isDropTargeted = false
            }
        }
    }

    private func syncDropShelfModel() {
        let items = dropShelfQueue.items
        var icons = model.dropShelfIcons
        let validIDs = Set(items.map(\.id))
        icons = icons.filter { validIDs.contains($0.key) }
        let thumbIDs = model.dropShelfThumbnailIDs.intersection(validIDs)

        for (id, task) in dropShelfThumbnailTasks where !validIDs.contains(id) {
            task.cancel()
            dropShelfThumbnailTasks.removeValue(forKey: id)
        }

        for item in items where icons[item.id] == nil {
            let icon = NSWorkspace.shared.icon(forFile: item.url.path)
            let sized = (icon.copy() as? NSImage) ?? icon
            sized.size = NSSize(width: 34, height: 34)
            icons[item.id] = sized
        }

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
            model.dropShelfItems = items
            model.dropShelfIcons = icons
            model.dropShelfThumbnailIDs = thumbIDs
        }

        // On-demand native QuickLook thumbnail upgrade for stowed images/PDFs/videos (zero polling, auto-cancelled on removal).
        guard !isPreviewSurface, !appState.suppressPreferencesPersistence else { return }
        let scale = max(1.0, panel?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        for item in items where !item.isDirectory && !thumbIDs.contains(item.id) && dropShelfThumbnailTasks[item.id] == nil {
            guard FileManager.default.fileExists(atPath: item.url.path) else { continue }
            let itemID = item.id
            let fileURL = item.url
            dropShelfThumbnailTasks[itemID] = Task { [weak self] in
                let request = QLThumbnailGenerator.Request(
                    fileAt: fileURL,
                    size: CGSize(width: 68, height: 68),
                    scale: scale,
                    representationTypes: .thumbnail
                )
                let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
                guard !Task.isCancelled, let self else { return }
                self.dropShelfThumbnailTasks.removeValue(forKey: itemID)
                guard let rep, rep.type == .thumbnail,
                      self.dropShelfQueue.items.contains(where: { $0.id == itemID }) else { return }
                let img = rep.nsImage
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                    self.model.dropShelfIcons[itemID] = img
                    self.model.dropShelfThumbnailIDs.insert(itemID)
                }
            }
        }
    }

    private func cancelDropShelfThumbnailTasks() {
        for task in dropShelfThumbnailTasks.values {
            task.cancel()
        }
        dropShelfThumbnailTasks.removeAll(keepingCapacity: false)
    }

    private func revealDropShelfItem(_ item: NotchDropItem) {
        guard !isPreviewSurface else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    private func removeDropShelfItem(id: UUID) {
        dropShelfThumbnailTasks.removeValue(forKey: id)?.cancel()
        dropShelfQueue.remove(id: id)
        syncDropShelfModel()
        if dropShelfQueue.isEmpty && model.phase == .dropShelf {
            collapse(userInitiated: true)
        }
    }

    private func clearDropShelf() {
        cancelDropShelfThumbnailTasks()
        dropShelfQueue.clear()
        model.dropShelfItems = []
        model.dropShelfIcons.removeAll(keepingCapacity: false)
        model.dropShelfThumbnailIDs.removeAll(keepingCapacity: false)
        model.isDropTargeted = false
        if model.phase == .dropShelf {
            collapse(userInitiated: true)
        }
    }

    private func airDropShelfItems() {
        guard !isPreviewSurface else { return }
        let urls = dropShelfQueue.urls
        guard !urls.isEmpty,
              let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: urls) else {
            return
        }
        service.perform(withItems: urls)
    }

    func presentVolumeHUD(_ next: NotchVolumeState) {
        let allowed = switch next.kind {
        case .volume: isPreviewSurface || appState.prefs.notchShowVolumeHUD
        case .displayBrightness, .keyboardBacklight: isPreviewSurface || appState.prefs.notchShowBrightnessHUD
        }
        guard isSurfaceActive, allowed else { return }
        guard [.collapsed, .hoverPeek, .focusHUD, .weatherGreeting, .volumeHUD].contains(model.phase) else { return }
        hudDismissTask?.cancel()

        let alreadyVisible = (model.phase == .volumeHUD)
        let sameKind = alreadyVisible && (model.volumeState?.kind == next.kind)
        let hitMax = !next.isMuted && next.level >= 0.995
        let hitMin = next.isMuted || next.level <= 0.005
        var nextImpulse = model.volumeBoundaryImpulse
        if hitMax {
            volumeBoundaryStep += 1
            nextImpulse = volumeBoundaryStep
        } else if hitMin {
            volumeBoundaryStep += 1
            nextImpulse = -volumeBoundaryStep
        }

        if sameKind {
            // Container geometry is unchanged; mutate directly so the single-pass Animatable
            // liquid bar, speaker/sun glyphs, and numeric roll animate with zero conflicting parent transactions.
            model.volumeState = next
            model.volumeBoundaryImpulse = nextImpulse
        } else {
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(rm ? .easeOut(duration: 0.12) : (alreadyVisible ? Self.morphSpring : Self.hudSpring)) {
                model.previewEvent = nil
                model.isPersistentSchedulePeek = false
                model.weatherNotice = nil
                model.focusHUD = nil
                model.systemEvent = nil
                model.volumeState = next
                model.volumeBoundaryImpulse = nextImpulse
                model.phase = .volumeHUD
            }
        }
        syncPanelMousePassThrough()

        guard !isPreviewSurface else { return }
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1450))
            guard !Task.isCancelled, let self, self.model.phase == .volumeHUD else { return }
            self.collapse()
        }
    }

    private func handlePrivacySensorUpdate(snapshot: PrivacySensorSnapshot, notices: [PrivacySensorNotice]) {
        guard isSurfaceActive, appState.prefs.notchShowPrivacyIndicators else { return }
        let changedRestingDot = (model.showsPrivacyDotOnRightEar != (snapshot.cameraActive || snapshot.microphoneActive))
            || (model.privacySensorSnapshot.cameraActive != snapshot.cameraActive)
        if changedRestingDot {
            refreshRestingSideClearance(animated: false)
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.hudSpring) {
                model.privacySensorSnapshot = snapshot
            }
        } else {
            model.privacySensorSnapshot = snapshot
        }
        syncPanelMousePassThrough()
        if let primary = notices.first(where: { $0.kind == .camera }) ?? notices.first {
            receiveSystemEvent(.privacy(primary))
        }
    }

    func receiveSystemEvent(_ payload: NotchSystemEventPayload, forceImmediate: Bool = false) {
        guard isSurfaceActive else { return }
        let canInterruptImmediately: Bool = {
            if forceImmediate { return true }
            if case .timerComplete = payload {
                return model.phase != .expanded
            }
            if case .listeningMode = payload {
                if model.phase == .systemEvent, case .listeningMode = model.systemEvent {
                    return settingsPreview == nil
                }
            }
            return settingsPreview == nil
                && [.collapsed, .hoverPeek, .focusHUD, .weatherGreeting, .volumeHUD].contains(model.phase)
        }()
        if canInterruptImmediately {
            showSystemEvent(payload)
        } else {
            pendingSystemEvent = (payload, .now)
        }
    }

    @discardableResult
    private func showNextPendingSystemEvent() -> Bool {
        guard let pending = pendingSystemEvent else { return false }
        pendingSystemEvent = nil
        let maxAge: Duration = {
            if case .timerComplete = pending.payload { return .seconds(60) }
            return .seconds(12)
        }()
        guard pending.receivedAt.duration(to: .now) <= maxAge else { return false }
        showSystemEvent(pending.payload)
        return true
    }

    private func showSystemEvent(_ payload: NotchSystemEventPayload) {
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()

        let start = ContinuousClock.now
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let isInPlaceModeMorph: Bool = {
            guard model.phase == .systemEvent,
                  case .listeningMode(let current) = model.systemEvent,
                  case .listeningMode(let incoming) = payload else { return false }
            return current.deviceKey == incoming.deviceKey
        }()
        let wingWidth: CGFloat? = isInPlaceModeMorph
            ? model.systemEventWingWidth
            : peripheralMenuBarGeometry().flatMap {
                NotchSystemEventCard.wingWidth(cutout: $0.cutout, bar: $0.bar, statusFrames: $0.statusFrames)
            }

        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : (isInPlaceModeMorph ? Self.morphSpring : Self.hudSpring)) {
            model.visibleNotifications = []
            model.notificationOverflowCount = 0
            model.isNotificationStackHovered = false
            model.usbNotice = nil
            model.audioNotice = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.weatherNotice = nil
            model.focusHUD = nil
            model.volumeState = nil
            model.previewEvent = nil
            model.isPersistentSchedulePeek = false
            model.systemEventWingWidth = wingWidth
            model.systemEventDetailsRevealed = reduceMotion || isInPlaceModeMorph
            model.systemEvent = payload
            model.phase = .systemEvent
        }
        syncPanelMousePassThrough()

        let stableID = payload.stableID
        let holdMs: Int = switch payload {
        case .timerComplete: 12_000
        case .listeningMode: 2_600
        default: 4_200
        }
        hudDismissTask = Task { [weak self] in
            if !reduceMotion && !isInPlaceModeMorph {
                try? await Task.sleep(until: start.advanced(by: .milliseconds(90)), clock: .continuous)
                guard !Task.isCancelled, let self,
                      self.model.phase == .systemEvent,
                      self.model.systemEvent?.stableID == stableID else { return }
                withAnimation(.spring(duration: 0.34, bounce: 0.16)) {
                    self.model.systemEventDetailsRevealed = true
                }
            }
            guard let self, !self.isPreviewSurface else { return }
            try? await Task.sleep(until: start.advanced(by: .milliseconds(holdMs)), clock: .continuous)
            guard !Task.isCancelled,
                  self.model.phase == .systemEvent,
                  self.model.systemEvent?.stableID == stableID else { return }
            if !self.isPointerInsideIsland {
                self.collapse()
            }
        }
    }

    private func scheduleSystemEventAutoDismiss(afterSeconds seconds: Double) {
        guard !isPreviewSurface else { return }
        hudDismissTask?.cancel()
        let stableID = model.systemEvent?.stableID
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self,
                  self.model.phase == .systemEvent,
                  self.model.systemEvent?.stableID == stableID else { return }
            if !self.isPointerInsideIsland {
                self.collapse()
            }
        }
    }

    func toggleDefaultFocusTimer() {
        guard isSurfaceActive else { return }
        if model.activeTimer != nil {
            toggleTimerPause()
        } else {
            startTimer(duration: 25 * 60)
        }
    }

    func startTimer(duration: TimeInterval) {
        guard isSurfaceActive else { return }
        let now = Date()
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
            model.clockTick = now
            model.activeTimer = NotchTimerState(totalDuration: duration, startedAt: now)
            model.showTimerPresetBar = false
            if model.phase == .systemEvent {
                model.systemEvent = nil
                model.phase = .collapsed
            }
        }
        syncPanelMousePassThrough()
        scheduleNextTimerTick()
    }

    private func toggleTimerPause() {
        guard let current = model.activeTimer else { return }
        let now = Date()
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.12) : Self.morphSpring) {
            model.clockTick = now
            model.activeTimer = current.isPaused ? current.resumed(at: now) : current.paused(at: now)
        }
        scheduleNextTimerTick()
    }

    private func cancelTimer() {
        timerTickTask?.cancel()
        timerTickTask = nil
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
            model.activeTimer = nil
            model.showTimerPresetBar = false
        }
        syncPanelMousePassThrough()
    }

    private func toggleTimerPresetBar() {
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.12) : Self.morphSpring) {
            model.showTimerPresetBar.toggle()
        }
    }

    /// Low-CPU smart timer scheduler: wakes once per minute while collapsed (>60s),
    /// and ticks at 1Hz only while expanded or during the final 60 seconds.
    private func scheduleNextTimerTick() {
        timerTickTask?.cancel()
        timerTickTask = nil
        guard isSurfaceActive, let timer = model.activeTimer, !timer.isPaused else { return }
        let timerID = timer.id
        let totalDuration = timer.totalDuration
        let now = Date()
        let remaining = timer.remainingSeconds(at: now)
        if remaining <= 0.2 {
            model.activeTimer = nil
            syncPanelMousePassThrough()
            if !isPreviewSurface {
                NSSound(named: NSSound.Name("Glass"))?.play()
            }
            receiveSystemEvent(.timerComplete(id: UUID(), duration: totalDuration), forceImmediate: true)
            return
        }

        let sleepSeconds: TimeInterval
        if model.phase == .expanded || remaining <= 60.5 {
            let frac = remaining - floor(remaining)
            sleepSeconds = max(0.15, min(1.0, frac > 0.05 ? frac : 1.0))
        } else {
            let currentMinuteBucket = ceil(remaining / 60.0)
            let nextBoundaryRemaining = max(60.0, (currentMinuteBucket - 1.0) * 60.0)
            sleepSeconds = max(0.5, remaining - nextBoundaryRemaining + 0.05)
        }

        timerTickTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(sleepSeconds))
            guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.activeTimer?.id == timerID else { return }
            self.model.clockTick = Date()
            self.scheduleNextTimerTick()
        }
    }

    func receiveAudioEvent(_ notice: NotchAudioNotice) {
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchShowAudioConnections,
              model.audioNotice?.id != notice.id else { return }
        if settingsPreview == nil, model.phase == .collapsed || model.phase == .hoverPeek || model.phase == .weatherGreeting {
            showAudio(notice, initialPose: notice.previousPlacement, steps: [notice.placement])
        } else {
            pendingAudio = (notice, notice.previousPlacement, [notice.placement], .now)
        }
    }

    func updateAudioEvent(_ notice: NotchAudioNotice) {
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchShowAudioConnections else { return }
        if model.phase == .audioConnection, model.audioNotice?.id == notice.id {
            audioDisconnectGraceTask?.cancel()
            audioDisconnectGraceTask = nil
            let isNewPlacementStep = notice.placement != model.audioPlacementSteps.last
            if notice.previousPlacement != nil || isNewPlacementStep {
                let queuedAfterAppend = model.audioPlacementSteps.count + (isNewPlacementStep ? 1 : 0)
                let minHoldMs = notice.showsCaseReturn && queuedAfterAppend >= 2 ? 1150 : 900
                let candidateHold = ContinuousClock.now.advanced(by: .milliseconds(minHoldMs))
                audioHoldUntil = max(audioHoldUntil ?? candidateHold, candidateHold)
                if notice.previousPlacement != nil {
                    audioReturning = notice.showsCaseReturn
                }
            }
            let reduceMotion = model.reduceAudioPreviewMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.14)) {
                if isNewPlacementStep {
                    model.audioPlacementSteps.append(notice.placement)
                }
                model.audioNotice = notice
            }
        } else if var pending = pendingAudio, pending.notice.id == notice.id {
            if notice.placement != pending.steps.last {
                pending.steps.append(notice.placement)
            }
            pendingAudio = (notice, pending.initialPose, pending.steps, pending.receivedAt)
        } else if notice.previousPlacement != nil {
            receiveAudioEvent(notice)
        }
    }

    func removeAudioEvent(id: String) {
        if pendingAudio?.notice.id == id, pendingAudio?.notice.showsCaseReturn != true { pendingAudio = nil }
        if model.phase == .audioConnection, model.audioNotice?.id == id {
            if audioReturning {
                if let audioHoldUntil, audioHoldUntil > .now { return }
                // One ear already returned and the other is still tracked outside: Core Audio often
                // drops the HAL endpoint right as the second ear enters the case, ~150-600ms before
                // powerd confirms charging. Briefly hold the live card so the second ear animates
                // continuously on the same surface instead of collapsing and re-opening.
                if model.audioNotice?.placement.hasOutsideEar == true {
                    scheduleAudioDisconnectGraceCollapse(for: id)
                    return
                }
            }
            collapse()
        }
    }

    private func scheduleAudioDisconnectGraceCollapse(for id: String) {
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(950), clock: .continuous)
            guard !Task.isCancelled, let self,
                  model.phase == .audioConnection, model.audioNotice?.id == id else { return }
            audioDisconnectGraceTask = nil
            collapse()
        }
    }

    private func showAudio(
        _ notice: NotchAudioNotice,
        initialPose: NotchAudioNotice.Placement? = nil,
        steps: [NotchAudioNotice.Placement]? = nil,
        startDetailsRevealed: Bool = false
    ) {
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = nil
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil
        let start = ContinuousClock.now
        audioShownAt = start
        audioReturning = notice.showsCaseReturn
        let resolvedSteps = steps ?? [notice.placement]
        let initialHoldMs = notice.showsCaseReturn && resolvedSteps.count >= 2 ? 1150 : 900
        audioHoldUntil = notice.previousPlacement != nil ? start.advanced(by: .milliseconds(initialHoldMs)) : nil
        let reduceMotion = model.reduceAudioPreviewMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let wingWidth: CGFloat?
        if let geometry = peripheralMenuBarGeometry() {
            wingWidth = NotchAudioConnectionCard.wingWidth(
                cutout: geometry.cutout, bar: geometry.bar, statusFrames: geometry.statusFrames
            )
        } else {
            wingWidth = nil
        }
        let immediateReveal = reduceMotion || startDetailsRevealed
        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.38, bounce: 0.22)) {
            model.usbNotice = nil
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.focusHUD = nil
            model.previewEvent = nil
            model.airPodsShowcase = nil
            model.airPodsShowcaseMorphing = false
            model.airPodsShowcaseConnecting = false
            model.airPodsShowcaseTargetWingWidth = nil
            model.audioWingWidth = wingWidth
            model.audioDetailsRevealed = immediateReveal
            model.audioInitialPose = initialPose ?? notice.previousPlacement
            model.audioPlacementSteps = resolvedSteps
            model.audioNotice = notice
            model.phase = .audioConnection
        }
        if !notificationQueue.isEmpty { scheduleNotificationsAfterPeripheral() }
        syncPanelMousePassThrough()
        hudDismissTask = Task { [weak self] in
            if !immediateReveal {
                try? await Task.sleep(until: start.advanced(by: .milliseconds(130)), clock: .continuous)
                guard !Task.isCancelled, let self, model.phase == .audioConnection, model.audioNotice?.id == notice.id else { return }
                withAnimation(.spring(duration: 0.36, bounce: 0.20)) {
                    model.audioDetailsRevealed = true
                }
            }
            if self?.isEmbeddedShowcase == true { return }
            try? await Task.sleep(until: start.advanced(by: .milliseconds(2800)), clock: .continuous)
            guard !Task.isCancelled, let self, model.phase == .audioConnection, model.audioNotice?.id == notice.id else { return }
            while let deadline = audioHoldUntil, deadline > .now {
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !Task.isCancelled, model.phase == .audioConnection, model.audioNotice?.id == notice.id else { return }
            }
            collapse()
        }
    }

    // MARK: - AirPods Case-Open Proximity Showcase & Seamless Shrink-to-Wing Handoff

    func presentAirPodsShowcase(_ update: AirPodsProximityMonitor.ShowcaseUpdate, forceImmediate: Bool = false) {
        guard isSurfaceActive, isPreviewSurface || forceImmediate || appState.prefs.notchAirPodsCaseOpenPopup else { return }
        guard forceImmediate || model.phase == .collapsed || model.phase == .hoverPeek || model.phase == .airPodsShowcase else { return }
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil

        let targetWing: CGFloat? = peripheralMenuBarGeometry().flatMap {
            NotchAudioConnectionCard.wingWidth(cutout: $0.cutout, bar: $0.bar, statusFrames: $0.statusFrames)
        }
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : Self.expandSpring) {
            model.usbNotice = nil
            model.audioNotice = nil
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.focusHUD = nil
            model.previewEvent = nil
            model.airPodsShowcase = update
            model.airPodsShowcaseMorphing = false
            model.airPodsShowcaseConnecting = false
            model.airPodsShowcaseTargetWingWidth = targetWing
            model.phase = .airPodsShowcase
        }
        syncPanelMousePassThrough()
    }

    private func updateAirPodsShowcase(_ update: AirPodsProximityMonitor.ShowcaseUpdate) {
        guard isSurfaceActive, model.phase == .airPodsShowcase, !model.airPodsShowcaseMorphing else { return }
        model.airPodsShowcase = update
    }

    func handoffAirPodsShowcaseToConnected(
        _ update: AirPodsProximityMonitor.ShowcaseUpdate,
        overrideNotice: NotchAudioNotice? = nil
    ) {
        guard isSurfaceActive, model.phase == .airPodsShowcase else { return }
        airPodsMorphTask?.cancel()
        hudDismissTask?.cancel()

        let targetWing: CGFloat? = peripheralMenuBarGeometry().flatMap {
            NotchAudioConnectionCard.wingWidth(cutout: $0.cutout, bar: $0.bar, statusFrames: $0.statusFrames)
        }
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : .spring(duration: 0.52, bounce: 0.14)) {
            model.airPodsShowcase = update
            model.airPodsShowcaseTargetWingWidth = targetWing
            model.airPodsShowcaseMorphing = true
        }
        syncPanelMousePassThrough()

        let notice = overrideNotice ?? NotchAudioNotice(
            id: "proximity-\(update.packet.model.rawValue)-\(update.packet.lidOpenCounter)",
            kind: .airPods,
            model: update.packet.model,
            productID: update.packet.productID,
            displayName: update.displayName ?? defaultDisplayName(for: update.packet.model),
            battery: update.packet.audioBattery,
            placement: update.packet.audioPlacement
        )
        let morphDurationMs = rm ? 120 : 380
        airPodsMorphTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(morphDurationMs), clock: .continuous)
            guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .airPodsShowcase else { return }
            self.airPodsMorphTask = nil
            self.showAudio(
                notice,
                initialPose: notice.placement,
                steps: [notice.placement],
                startDetailsRevealed: true
            )
        }
    }

    private func dismissAirPodsShowcase() {
        guard model.phase == .airPodsShowcase else { return }
        collapse()
    }

    private func connectAirPodsFromShowcase() {
        guard model.phase == .airPodsShowcase, let showcase = model.airPodsShowcase else { return }
        model.airPodsShowcaseConnecting = true
        if !isPreviewSurface {
            airPodsProximityMonitor.connectPairedDevice(model: showcase.packet.model)
        } else {
            handoffAirPodsShowcaseToConnected(showcase)
        }
    }

    private func defaultDisplayName(for model: AirPodsModel) -> String {
        switch model {
        case .airPodsGen1_2: "AirPods"
        case .airPodsGen3: "AirPods (3)"
        case .airPodsGen4: "AirPods 4"
        case .airPodsPro1: "AirPods Pro"
        case .airPodsPro2: "AirPods Pro 2"
        case .airPodsPro3: "AirPods Pro 3"
        case .airPodsMax: "AirPods Max"
        case .beatsEarbuds: "Beats"
        case .beatsHeadphones: "Beats"
        }
    }

    @discardableResult
    private func showNextPendingUSB() -> Bool {
        guard let entry = pendingUSB.takeNext() else { return false }
        showUSB(entry.first)
        if let ready = entry.ready { presentUSBConnection(ready) }
        return true
    }

    @discardableResult
    private func showNextPendingPeripheral() -> Bool {
        if showNextPendingUSB() { return true }
        guard let pendingAudio else { return false }
        self.pendingAudio = nil
        guard isPreviewSurface || appState.prefs.notchShowAudioConnections,
              pendingAudio.receivedAt.duration(to: .now) <= .seconds(5) else { return false }
        showAudio(pendingAudio.notice, initialPose: pendingAudio.initialPose, steps: pendingAudio.steps)
        return true
    }

    private func showPendingPeripheralIfPossible() {
        guard settingsPreview == nil, model.phase == .collapsed || model.phase == .hoverPeek else { return }
        showNextPendingPeripheral()
    }

    private func clearDeferredEjections() {
        for task in deferredEjections.values { task.cancel() }
        deferredEjections.removeAll()
    }

    func receiveUSBEvent(_ notice: USBConnectionNotice) {
        deferredEjections.removeValue(forKey: notice.id)?.cancel()
        guard notice.kind == .ejected else { presentUSBConnection(notice); return }
        pendingUSB.invalidate(id: notice.id)
        if model.usbNotice?.id == notice.id { usbUpdateTask?.cancel() }
        deferredEjections[notice.id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            deferredEjections[notice.id] = nil
            presentUSBConnection(notice)
        }
    }

    private func presentUSBConnection(_ notice: USBConnectionNotice) {
        let enabled = notice.kind.isDisplay ? appState.prefs.notchShowDisplayConnections : appState.prefs.notchShowUSBConnections
        guard isSurfaceActive, isPreviewSurface || enabled else { return }
        if !notice.kind.isDeparture {
            pendingUSB.discardDisconnect(on: notice.port)
            if settingsPreview == nil, model.phase == .usbConnection, model.usbNotice?.kind.isDeparture == true {
                showUSB(notice)
                return
            }
        }
        if settingsPreview == nil, model.phase == .usbConnection, model.usbNotice?.id == notice.id {
            guard model.usbNotice != notice else { return }
            usbUpdateTask?.cancel()
            if notice.kind.isDeparture {
                pendingUSB.invalidate(id: notice.id)
                showUSB(notice)
                return
            }
            guard notice.isVolume else { return }
            let earliest = (usbShownAt ?? .now).advanced(by: .milliseconds(1000))
            if ContinuousClock.now < earliest {
                usbUpdateTask = Task { [weak self] in
                    try? await Task.sleep(until: earliest, clock: .continuous)
                    guard !Task.isCancelled, let self else { return }
                    presentUSBConnection(notice)
                }
            } else {
                showUSB(notice)
            }
        } else if settingsPreview == nil, [.collapsed, .hoverPeek, .weatherGreeting].contains(model.phase) {
            showUSB(notice)
        } else {
            pendingUSB.enqueue(notice)
            NotchUSBMonitor.log.notice("Deferred id=\(notice.id) state=\(String(describing: notice.kind), privacy: .public)")
        }
    }

    private func showUSB(_ notice: USBConnectionNotice) {
        hudDismissTask?.cancel()
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        usbUpdateTask?.cancel()
        usbShownAt = .now
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let updating = model.phase == .usbConnection && model.usbNotice?.id == notice.id
        let animation: Animation = reduceMotion ? .easeOut(duration: 0.14)
            : (updating ? Self.morphSpring : Self.hudSpring)
        // One metadata query per presentation; keep the same geometry for all stages of the attachment.
        let layout = updating ? model.usbLayout : peripheralMenuBarGeometry().map {
            NotchUSBLayout(cutout: $0.cutout, menuBar: $0.bar, statusFrames: $0.statusFrames)
        }
        withAnimation(animation) {
            model.audioNotice = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.usbLayout = layout
            model.usbNotice = notice
            model.phase = .usbConnection
        }
        if !notificationQueue.isEmpty { scheduleNotificationsAfterPeripheral() }
        NotchUSBMonitor.log.notice("Shown id=\(notice.id) state=\(String(describing: notice.kind), privacy: .public) updated=\(updating)")
        syncPanelMousePassThrough()
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: notice.kind == .unsafeRemoval ? .seconds(6) : .seconds(5))
            guard !Task.isCancelled, let self, model.phase == .usbConnection, model.usbNotice == notice else { return }
            collapse()
        }
    }

    private func presentPowerChangeHUD(connected: Bool, percent: Int) {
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

    private func presentFocusHUD(for focus: FocusModeState) {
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

    private func presentSchedulePeek(for event: CalendarEventSummary, now: Date, persistent: Bool) {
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
    private func startPersistentCountdownTicker(for event: CalendarEventSummary) {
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

    private func schedulePreviewAutoDismiss(afterSeconds seconds: Double) {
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

    private func updateScheduleDigest(from events: [CalendarEventSummary]) {
        guard isSurfaceActive, appState.prefs.notchShowCalendar else {
            model.scheduleDigest = .empty
            model.dayAgendas = []
            model.selectedDayOffset = 0
            model.visibleEventCount = 0
            if model.phase == .schedulePeek {
                collapse()
            }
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
            guard let self else { return event }
            if event.keyCode == 53 { // Escape
                self.collapse(userInitiated: true)
                return nil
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

    // MARK: - Vertically Expanding Notification Stack (Burst-Accelerated Expiration & Hover Pause)

    private func handleIncomingNotification(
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

    private func scheduleNotificationsAfterPeripheral() {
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

    private func revealNotificationStack() {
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

    private func scheduleNextNotificationExpiration() {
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

    private func pauseNotificationExpirationForHover() {
        notificationExpiryTask?.cancel()
        notificationExpiryTask = nil
        notificationQueue.pauseForHover(at: Date())
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.24, bounce: 0.06)) {
            model.isNotificationStackHovered = true
        }
    }

    private func resumeNotificationExpirationAfterHover() {
        notificationQueue.resumeAfterHoverExit(at: Date())
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.24, bounce: 0.06)) {
            model.isNotificationStackHovered = false
        }
        scheduleNextNotificationExpiration()
    }

    private func openNotificationItem(_ item: NotchNotificationItem) {
        let axBanner = axBannerByNotificationID[item.id]
        dismissNotificationItem(id: item.id)
        if item.source == .saum {
            onOpenMainPopover?()
        } else {
            NotchNotificationMonitor.activateNotification(item, axBanner: axBanner)
        }
    }

    private func dismissNotificationItem(id: String) {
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

    private func dismissAllNotifications(userInitiated: Bool) {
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

    private func cancelPendingTimers() {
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

// MARK: - Gesture-Aware Non-Activating Notch Panel

@MainActor
private final class NotchGesturePanel: NSPanel {
    var onVerticalSwipeDelta: ((CGFloat) -> Void)?
    var onHorizontalDayStep: ((Int) -> Void)?
    var isExpandedProvider: (() -> Bool)?
    var onDirectNotchClick: (() -> Void)?
    var onRightClickDismiss: (() -> Void)?

    private var horizontalAccumulatedX: CGFloat = 0
    private var horizontalConsumedInGesture = false
    private var lastHorizontalStepAt: CFAbsoluteTime = 0

    // Allow placing flush with the absolute top edge of the display above the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func mouseDown(with event: NSEvent) {
        onDirectNotchClick?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClickDismiss?()
        super.rightMouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let isExpanded = isExpandedProvider?() ?? false
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY

        if isExpanded && abs(dx) > abs(dy) && abs(dx) > 0.5 {
            // Trackpad gesture phase handling: ignore inertia momentum so 1 swipe strictly steps 1 day.
            if event.momentumPhase != [] {
                return
            }
            if event.phase == .began {
                horizontalAccumulatedX = 0
                horizontalConsumedInGesture = false
            }
            if event.phase == .ended || event.phase == .cancelled {
                horizontalAccumulatedX = 0
                horizontalConsumedInGesture = false
                return
            }
            if !horizontalConsumedInGesture {
                horizontalAccumulatedX += dx
                let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 26 : 2.5
                let now = CFAbsoluteTimeGetCurrent()
                if abs(horizontalAccumulatedX) >= threshold && (now - lastHorizontalStepAt) > 0.22 {
                    horizontalConsumedInGesture = event.phase != []
                    horizontalAccumulatedX = 0
                    lastHorizontalStepAt = now
                    // Natural scrolling: swipe fingers left (dx < 0) advances to next day (+1); right (dx > 0) goes back (-1).
                    onHorizontalDayStep?(dx < 0 ? 1 : -1)
                }
            }
            return
        }

        if event.phase == .ended || event.phase == .cancelled {
            horizontalAccumulatedX = 0
            horizontalConsumedInGesture = false
        }

        super.scrollWheel(with: event)
        if !isExpanded && abs(dy) > abs(dx) {
            onVerticalSwipeDelta?(dy)
        }
    }
}

/// Lightweight borderless sensor panel strictly sized to the physical hardware camera cutout.
/// Always accepts native CoreDrag hit-testing without obstructing any menu bar or app pixels.
@MainActor
private final class NotchDropSensorPanel: NSPanel {
    var onDirectNotchClick: (() -> Void)?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func mouseDown(with event: NSEvent) {
        onDirectNotchClick?()
        super.mouseDown(with: event)
    }
}

// MARK: - Circular Schedule Countdown Ring

private struct ScheduleCountdownRing: View {
    let remainingFraction: Double
    let color: Color
    let size: CGFloat
    let lineWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = CGFloat(min(max(remainingFraction, 0.04), 1.0))
        // Inset by half the stroke width so the outer ring edge stays strictly inside `size × size`
        // and never clips against ScrollView or tight wing bounds.
        let strokeInset = lineWidth * 0.5
        ZStack {
            Circle()
                .inset(by: strokeInset)
                .stroke(color.opacity(0.24), lineWidth: lineWidth)
            Circle()
                .inset(by: strokeInset)
                .trim(from: 0, to: clamped)
                .stroke(
                    color,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.06), value: clamped)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Apple-Style Concave-Ear Peninsula Shape

struct NotchPeninsulaShape: Shape {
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
        // Smooth Apple-style cubic Bézier handle factor (eliminates quadratic corner kink).
        let k: CGFloat = 0.58
        var p = Path()

        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Top-left concave flare into vertical wall
        p.addCurve(
            to: CGPoint(x: rect.minX + ear, y: rect.minY + ear),
            control1: CGPoint(x: rect.minX + ear * k, y: rect.minY),
            control2: CGPoint(x: rect.minX + ear, y: rect.minY + ear * (1 - k))
        )
        p.addLine(to: CGPoint(x: rect.minX + ear, y: rect.maxY - br))
        // Bottom-left smooth continuous corner
        p.addCurve(
            to: CGPoint(x: rect.minX + ear + br, y: rect.maxY),
            control1: CGPoint(x: rect.minX + ear, y: rect.maxY - br * (1 - k)),
            control2: CGPoint(x: rect.minX + ear + br * (1 - k), y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX - ear - br, y: rect.maxY))
        // Bottom-right smooth continuous corner
        p.addCurve(
            to: CGPoint(x: rect.maxX - ear, y: rect.maxY - br),
            control1: CGPoint(x: rect.maxX - ear - br * (1 - k), y: rect.maxY),
            control2: CGPoint(x: rect.maxX - ear, y: rect.maxY - br * (1 - k))
        )
        p.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear))
        // Top-right concave flare back to screen bezel
        p.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control1: CGPoint(x: rect.maxX - ear, y: rect.minY + ear * (1 - k)),
            control2: CGPoint(x: rect.maxX - ear * k, y: rect.minY)
        )
        p.closeSubpath()
        return p
    }
}

// MARK: - Minimalist Notch Island SwiftUI Surface

private struct NotchIslandSurfaceView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Namespace private var dayPillNamespace
    let previewMusic: Bool
    let appState: AppState
    let model: NotchIslandModel
    let onTapNotch: () -> Void
    let onOpenMainPopover: () -> Void
    let onOpenSettings: () -> Void
    let onTriggerMenuBarShelf: () -> Void
    let onRequestCalendarAccess: () -> Void
    let onDismissSchedulePeek: () -> Void
    let onSelectDayOffset: (Int) -> Void
    let onOpenNotification: (NotchNotificationItem) -> Void
    let onDismissNotification: (String) -> Void
    let onDismissAllNotifications: () -> Void
    let onStartTimer: (TimeInterval) -> Void
    let onToggleTimerPause: () -> Void
    let onCancelTimer: () -> Void
    let onToggleTimerPresets: () -> Void
    let onOpenDropShelf: () -> Void
    let onRevealDropItem: (NotchDropItem) -> Void
    let onRemoveDropItem: (UUID) -> Void
    let onClearDropShelf: () -> Void
    let onAirDropShelf: () -> Void
    let onOpenNowPlaying: () -> Void
    let onToggleNowPlayingPlayPause: () -> Void
    let onPreviousNowPlayingTrack: () -> Void
    let onNextNowPlayingTrack: () -> Void
    let onSeekNowPlaying: (Double) -> Void
    let onToggleNowPlayingLyrics: () -> Void
    let onOpenNowPlayingApp: () -> Void
    let onOpenAgendaFromMusic: () -> Void
    let onConnectAirPodsShowcase: () -> Void
    let onDismissAirPodsShowcase: () -> Void
    let onCollapse: () -> Void

    private var earRadius: CGFloat {
        model.currentEarRadius
    }

    private var bottomRadius: CGFloat {
        switch model.phase {
        case .expanded, .dropShelf, .nowPlaying: return 24
        case .airPodsShowcase: return model.airPodsShowcaseMorphing ? 17 : 24
        case .notificationStack: return 20
        case .schedulePeek, .usbConnection, .audioConnection, .weatherGreeting, .systemEvent: return 17
        case .hoverPeek:
            if model.hasCollapsedLyricContent { return 15 }
            let hoverBand = model.notchHeight + 7
            if model.hasScheduleBadge || model.hasTimerBadge { return min(19.5, hoverBand * 0.5) }
            return model.showsNowPlayingArtworkOnLeftEar ? min(16.5, hoverBand * 0.5) : 14
        case .focusHUD, .volumeHUD: return 14
        case .collapsed:
            if model.hasCollapsedLyricContent { return 14 }
            // True Apple concentric outer radius: matches inner circular ring (r=11 + inset=5 => 16)
            // or rounded album cover squircle (r=7 + inset=6 => 13).
            if model.hasScheduleBadge || model.hasTimerBadge { return min(15.5, model.notchHeight * 0.5) }
            if model.showsNowPlayingArtworkOnLeftEar { return 13 }
            return 11
        }
    }

    private var strokeOpacity: Double {
        switch model.phase {
        case .collapsed: return model.hasCollapsedLyricContent ? 0.08 : 0.0
        case .hoverPeek: return 0.14
        case .focusHUD, .volumeHUD, .schedulePeek, .notificationStack, .usbConnection, .audioConnection, .weatherGreeting, .systemEvent: return 0.14
        case .expanded, .dropShelf, .nowPlaying, .airPodsShowcase: return 0.12
        }
    }

    private func topAnchorTransition(offsetY: CGFloat, scale: CGFloat = 0.94) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .notchMorph(offsetY: offsetY, scale: scale, blurRadius: 5)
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

                switch model.phase {
                case .collapsed, .hoverPeek:
                    collapsedAndHoverContent
                        .transition(reduceMotion ? .opacity : .notchMorph(offsetY: 0, scale: 0.94, blurRadius: 3))
                case .focusHUD:
                    if let hud = model.focusHUD {
                        focusHUDStrip(hud)
                            .id(hud.id)
                            .transition(topAnchorTransition(offsetY: 3, scale: 0.96))
                    }
                case .usbConnection:
                    if let device = model.usbNotice {
                        usbConnectionCard(device)
                            .id(device.id)
                            .transition(topAnchorTransition(offsetY: 5, scale: 0.95))
                    }
                case .audioConnection:
                    if let notice = model.audioNotice {
                        let audioReduceMotion = reduceMotion || model.reduceAudioPreviewMotion
                        NotchAudioConnectionCard(
                            notice: notice,
                            initialPose: model.audioInitialPose,
                            placementSteps: model.audioPlacementSteps,
                            title: notice.displayName ?? appState.t(notice.kind == .headphones ? "notch.audio.headphones" : "notch.audio.airpods"),
                            language: appState.language,
                            notchWidth: model.notchWidth,
                            notchHeight: model.notchHeight,
                            wingWidth: model.audioWingWidth,
                            detailsRevealed: model.audioDetailsRevealed,
                            reduceMotion: audioReduceMotion
                        )
                        .frame(height: height, alignment: .top)
                        .id(notice.id)
                        .transition(audioReduceMotion ? .opacity : .notchMorph(offsetY: 3, scale: 0.96, blurRadius: 3))
                    }
                case .airPodsShowcase:
                    if let showcase = model.airPodsShowcase {
                        NotchAirPodsShowcaseCard(
                            packet: showcase.packet,
                            displayName: showcase.displayName ?? appState.t("notch.audio.airpods"),
                            isPairedToThisMac: showcase.isPairedToThisMac,
                            isMorphingToWing: model.airPodsShowcaseMorphing,
                            isConnecting: model.airPodsShowcaseConnecting,
                            language: appState.language,
                            notchWidth: model.notchWidth,
                            notchHeight: model.notchHeight,
                            earRadius: earRadius,
                            targetWingWidth: model.airPodsShowcaseTargetWingWidth,
                            reduceMotion: reduceMotion,
                            onConnect: onConnectAirPodsShowcase,
                            onDismiss: onDismissAirPodsShowcase
                        )
                        .frame(height: height, alignment: .top)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
                    }
                case .weatherGreeting:
                    if let notice = model.weatherNotice {
                        NotchWeatherGreetingCard(
                            notice: notice,
                            language: appState.language,
                            notchWidth: model.notchWidth,
                            notchHeight: model.notchHeight,
                            wingWidth: model.weatherWingWidth,
                            detailsRevealed: model.weatherDetailsRevealed,
                            reduceMotion: reduceMotion
                        )
                        .frame(height: height, alignment: .top)
                        .id(notice.id)
                        .transition(reduceMotion ? .opacity : .notchMorph(offsetY: 4, scale: 0.96, blurRadius: 4))
                    }
                case .volumeHUD:
                    if let volume = model.volumeState {
                        NotchVolumeHUDStrip(
                            state: volume,
                            boundaryImpulse: model.volumeBoundaryImpulse,
                            language: appState.language,
                            notchWidth: model.notchWidth,
                            hasHardwareNotch: model.hasHardwareNotch,
                            totalWidth: width,
                            totalHeight: height,
                            reduceMotion: reduceMotion
                        )
                        .transition(topAnchorTransition(offsetY: 3, scale: 0.96))
                    }
                case .systemEvent:
                    if let event = model.systemEvent {
                        NotchSystemEventCard(
                            payload: event,
                            language: appState.language,
                            notchWidth: model.notchWidth,
                            notchHeight: model.notchHeight,
                            wingWidth: model.systemEventWingWidth,
                            detailsRevealed: model.systemEventDetailsRevealed,
                            reduceMotion: reduceMotion,
                            onRestartTimer: { duration in onStartTimer(duration) },
                            onDismiss: onCollapse
                        )
                        .frame(height: height, alignment: .top)
                        .id(event.stableID)
                        .transition(reduceMotion ? .opacity : .notchMorph(offsetY: 4, scale: 0.96, blurRadius: 4))
                    }
                case .schedulePeek:
                    if let event = model.previewEvent {
                        subNotchSchedulePeek(event)
                            .transition(topAnchorTransition(offsetY: 6, scale: 0.95))
                    }
                case .notificationStack:
                    notificationStackContent
                        .transition(topAnchorTransition(offsetY: 6, scale: 0.95))
                case .dropShelf:
                    NotchDropShelfContentView(
                        items: model.dropShelfItems,
                        iconsByID: model.dropShelfIcons,
                        thumbnailIDs: model.dropShelfThumbnailIDs,
                        isDropTargeted: model.isDropTargeted,
                        language: appState.language,
                        notchWidth: model.notchWidth,
                        notchHeight: model.notchHeight,
                        hasHardwareNotch: model.hasHardwareNotch,
                        earRadius: earRadius,
                        reduceMotion: reduceMotion,
                        onRevealItem: onRevealDropItem,
                        onRemoveItem: onRemoveDropItem,
                        onClearAll: onClearDropShelf,
                        onAirDropAll: onAirDropShelf,
                        onCollapse: onCollapse
                    )
                    .transition(topAnchorTransition(offsetY: 8, scale: 0.95))
                case .nowPlaying:
                    if let track = model.nowPlayingTrack {
                        NotchNowPlayingCardView(
                            track: track,
                            artwork: model.nowPlayingArtwork,
                            accentNSColor: model.nowPlayingAccentColor,
                            clockTick: model.clockTick,
                            language: appState.language,
                            showLyrics: model.showLyrics,
                            sharedLyrics: model.nowPlayingLyrics,
                            sharedLyricsFailed: model.nowPlayingLyricsFailed,
                            skipDirection: model.nowPlayingSkipDirection,
                            notchWidth: model.notchWidth,
                            notchHeight: model.notchHeight,
                            hasHardwareNotch: model.hasHardwareNotch,
                            earRadius: earRadius,
                            reduceMotion: reduceMotion,
                            onTogglePlayPause: onToggleNowPlayingPlayPause,
                            onPreviousTrack: onPreviousNowPlayingTrack,
                            onNextTrack: onNextNowPlayingTrack,
                            onSeek: onSeekNowPlaying,
                            onToggleLyrics: onToggleNowPlayingLyrics,
                            onOpenPlayer: onOpenNowPlayingApp,
                            onOpenAgenda: onOpenAgendaFromMusic,
                            onCollapse: onCollapse
                        )
                        .transition(topAnchorTransition(offsetY: 8, scale: 0.95))
                    }
                case .expanded:
                    expandedContent
                        .transition(topAnchorTransition(offsetY: 8, scale: 0.95))
                }
            }
            .frame(width: width, height: height)
            .clipShape(shape)
            .shadow(
                color: .black.opacity(model.phase == .collapsed ? (model.hasCollapsedLyricContent ? 0.24 : 0.0) : (model.phase == .hoverPeek ? 0.48 : 0.46)),
                radius: model.phase == .collapsed ? (model.hasCollapsedLyricContent ? 7 : 0) : (model.phase == .expanded || model.phase == .dropShelf || model.phase == .nowPlaying ? 18 : (model.phase == .notificationStack ? 16 : (model.phase == .schedulePeek ? 13 : 10))),
                x: 0,
                y: model.phase == .collapsed ? (model.hasCollapsedLyricContent ? 2 : 0) : (model.phase == .expanded || model.phase == .dropShelf || model.phase == .nowPlaying || model.phase == .notificationStack ? 6 : 4)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                switch model.phase {
                case .collapsed, .hoverPeek, .focusHUD, .volumeHUD:
                    onTapNotch()
                case .weatherGreeting:
                    onCollapse()
                case .systemEvent:
                    if case .timerComplete = model.systemEvent { break }
                    onCollapse()
                case .schedulePeek, .notificationStack, .expanded, .dropShelf, .nowPlaying, .usbConnection, .audioConnection, .airPodsShowcase:
                    break
                }
            }
            .offset(x: model.currentHorizontalOffset)

            Spacer(minLength: 0)
        }
        .frame(width: NotchIslandController.canvasWidth, height: NotchIslandController.canvasHeight, alignment: .top)
        .environment(\.colorScheme, .dark)
    }

    private func usbConnectionCard(_ device: USBConnectionNotice) -> some View {
        let title = device.name.isEmpty ? appState.t(device.kind == .storageConnected ? "notch.usb.storage" : "notch.usb.unnamed") : device.name
        let status: String = switch device.kind {
        case .accessory, .storageConnected, .displayConnected: appState.t("notch.usb.state.connected")
        case .volumeReady: appState.t("notch.usb.state.ready")
        case .disconnected, .displayDisconnected: appState.t("notch.usb.state.disconnected")
        case .ejected: appState.t("notch.usb.state.ejected")
        case .unsafeRemoval: appState.t("notch.usb.state.unsafe")
        }
        let isUSBIntroduction = !device.kind.isDisplay && !device.kind.isDeparture
        // Unified hardware glyph across all states of the same device (USB drive, USB-C cable, or display).
        let glyph = NotchUSBConnectionGlyph(notice: device)
        let indicator = Group {
            if device.kind == .storageConnected || device.isVolume {
                NotchUSBConfirmationGlyph(ready: device.isVolume)
            } else {
                let isAppleMobileConnected = device.kind == .accessory && device.category.isAppleMobileDevice
                let symbol = switch device.kind {
                case .accessory, .displayConnected: "link"
                case .ejected: "eject.circle.fill"
                case .unsafeRemoval: "exclamationmark.triangle.fill"
                default: "minus.circle"
                }
                let indicatorTint: Color = switch device.kind {
                case .unsafeRemoval: .orange
                case .displayConnected: Color(red: 0.34, green: 0.68, blue: 1.0)
                case .accessory where isAppleMobileConnected: Color(red: 0.34, green: 0.68, blue: 1.0)
                case .ejected: .white.opacity(0.84)
                default: .secondary
                }
                Image(systemName: symbol)
                    .foregroundStyle(indicatorTint)
                    .symbolEffect(.bounce.up, options: .nonRepeating, value: !reduceMotion && device.kind == .ejected)
                    .symbolEffect(.bounce, options: .nonRepeating, value: !reduceMotion && (device.kind == .displayConnected || isAppleMobileConnected))
            }
        }
        .font(.system(size: 13, weight: .semibold))
        let captionTint: Color = switch device.kind {
        case .unsafeRemoval: .orange
        case .volumeReady: .white.opacity(0.88)
        case .displayConnected: .white.opacity(0.84)
        case .accessory where device.category.isAppleMobileDevice: .white.opacity(0.84)
        case .ejected: .white.opacity(0.76)
        default: .secondary
        }
        let statusTransition: AnyTransition = reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 3)).animation(.spring(duration: 0.26, bounce: 0.06).delay(0.05)),
            removal: .opacity.animation(.easeOut(duration: 0.08))
        )
        let caption = ZStack(alignment: .leading) {
            if isUSBIntroduction {
                // Reserve both localized widths so the confirmation stays anchored as the word changes.
                Text(appState.t("notch.usb.state.connected")).hidden()
                Text(appState.t("notch.usb.state.ready")).hidden()
            }
            Text(status)
                .id(status)
                .transition(statusTransition)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(captionTint)
        let nameTransition: AnyTransition = reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 3)).animation(.spring(duration: 0.28, bounce: 0.06).delay(0.05)),
            removal: .opacity.animation(.easeOut(duration: 0.07))
        )
        let name = Text(title)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.middle)
            .id(title)
            .transition(nameTransition)
        let usage = device.usage.map { usage in
            let locale = Locale(identifier: L10n.resolvedLanguageCode(for: appState.language))
            let format = ByteCountFormatStyle(style: .file, locale: locale)
            return appState.f("notch.usb.usage", usage.used.formatted(format), usage.total.formatted(format))
        }
        let detail = HStack(spacing: 8) {
            name
            if let usage, let fraction = device.usage?.fraction {
                Spacer(minLength: 0)
                NotchUSBUsageMeter(text: usage, fraction: fraction)
                    .layoutPriority(1)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 4)).animation(.spring(duration: 0.28, bounce: 0.04).delay(0.06)))
            } else if device.kind == .unsafeRemoval {
                Text(appState.t("notch.usb.eject_first"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 4)))
            }
        }
        return VStack(spacing: 0) {
            if let layout = model.usbLayout, layout.usesWings {
                // Exclude the top concave ear flare on both outer walls so left glyph and right status
                // share identical concentric breathing room between the vertical wall and the camera.
                let usableWing = max(0, layout.wing - earRadius)
                HStack(spacing: 0) {
                    glyph
                        .scaleEffect(min(1, max(0.55, (usableWing - 10) / 42)))
                        .frame(width: usableWing)
                    Color.clear.frame(width: model.notchWidth)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4.5) { indicator; caption }.fixedSize()
                        indicator
                    }
                    .padding(.horizontal, 6)
                    .frame(width: usableWing)
                }
                .padding(.horizontal, earRadius)
                .frame(height: model.notchHeight)
                detail
                    .padding(.horizontal, earRadius + 16)
                    .padding(.top, 2)
                    .padding(.bottom, 9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 3) {
                    HStack(spacing: 5) { glyph; indicator; caption }
                    detail
                }
                .padding(.horizontal, earRadius + 12)
                .padding(.top, model.notchHeight + 4)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text([status, usage, device.kind == .unsafeRemoval ? appState.t("notch.usb.eject_first") : nil]
            .compactMap { $0 }.joined(separator: ", ")))
    }

    // MARK: - Collapsed Schedule and System Badges

    @ViewBuilder
    private var collapsedWingStrip: some View {
        let isHovering = (model.phase == .hoverPeek)
        let layout = model.restingLayout(isHovering: isHovering)

        if model.hasLeftEarContent || model.hasRightEarContent {
            if layout.showsBadgesBelowNotch,
               model.showsNowPlayingArtworkOnLeftEar,
               model.showsNowPlayingSpectrumOnRightEar,
               let track = model.nowPlayingTrack {
                // Crowded menu bar fallback: render a cohesive compact Apple mini-player pill beneath the notch
                // instead of splitting two tiny icons across an empty black slab.
                HStack(spacing: 7) {
                    NotchRestingArtworkBadge(
                        artwork: model.nowPlayingArtwork,
                        accentColor: Color(nsColor: model.nowPlayingAccentColor),
                        sourceSymbol: track.source.symbolName,
                        size: 18
                    )
                    .opacity(track.isPlaying ? 1.0 : 0.65)
                    Text(verbatim: track.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(track.isPlaying ? 0.90 : 0.65))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    NotchMiniSpectrumView(
                        tint: model.nowPlayingAccentColor,
                        isPlaying: track.isPlaying,
                        reduceMotion: reduceMotion,
                        barWidth: 1.9,
                        spacing: 1.7,
                        maxHeight: 11,
                        track: track,
                        lyrics: model.nowPlayingLyrics?.id == MusicRecordingKey(track) ? model.nowPlayingLyrics?.lyrics : nil
                    )
                    .frame(width: 15, height: 13)
                    .opacity(track.isPlaying ? 1.0 : 0.50)
                }
                .padding(.horizontal, 10)
                .scaleEffect((isHovering && !reduceMotion) ? 1.04 : 1.0)
                .frame(width: model.notchWidth, height: 29)
                .padding(.top, model.notchHeight)
                .frame(height: model.currentHeight, alignment: .top)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            } else {
                let baseWing = model.restingLayout(isHovering: false).wingWidth
                let earBandHeight: CGFloat = (!layout.showsBadgesBelowNotch && !model.hasCollapsedLyricContent)
                    ? model.currentHeight
                    : model.notchHeight
                let ringSize: CGFloat = min(22, max(19, floor(min(baseWing - 10, model.notchHeight - 10))))
                let ringConcentricInset = max(4.5, (earBandHeight - ringSize) * 0.5)
                let artSize: CGFloat = min(20, max(16, floor(min(baseWing - 12, model.notchHeight - 12))))
                let artConcentricInset = max(5.0, (earBandHeight - artSize) * 0.5)
                let leftOuterInset: CGFloat = model.showsNowPlayingArtworkOnLeftEar ? artConcentricInset : ringConcentricInset
                let badgeHoverScale: CGFloat = (isHovering && !reduceMotion) ? 1.04 : 1.0
                HStack(spacing: 0) {
                    // Keep schedule and system badges on their original sides, nestled concentrically into the outer corners
                    // in both collapsed and hover-peek states (scale around the badge's own center, never shifting toward the wall).
                    ZStack(alignment: layout.showsBadgesBelowNotch ? .center : .leading) {
                        Color.clear
                        if let urgent = model.scheduleDigest.urgentEvent {
                            let now = model.clockTick
                            let color = Color(red: urgent.colorRed, green: urgent.colorGreen, blue: urgent.colorBlue)
                            let inProgress = urgent.isInProgress(at: now)
                            let comps = inProgress
                                ? urgent.ringInsideRemainingComponents(at: now, language: appState.language)
                                : urgent.ringInsideUpcomingComponents(at: now, language: appState.language)
                            let tooltipText: String = {
                                if inProgress {
                                    let rem = SaumFormat.remainingMinutes(urgent.remainingSeconds(at: now), language: appState.language)
                                    return "\(urgent.title) · \(appState.f("notch.calendar.ends_in_fmt", rem))"
                                }
                                let lead = SaumFormat.remainingMinutes(max(0, urgent.startDate.timeIntervalSince(now)), language: appState.language)
                                return "\(urgent.title) · \(appState.f("notch.calendar.starts_in_duration_fmt", lead))"
                            }()

                            ZStack {
                                if inProgress {
                                    // Solid progress countdown ring for in-progress events
                                    ScheduleCountdownRing(
                                        remainingFraction: urgent.remainingFraction(at: now),
                                        color: color,
                                        size: ringSize,
                                        lineWidth: 2.0
                                    )
                                } else {
                                    // Subtle dashed ring for imminent upcoming events (distinct from in-progress arc)
                                    Circle()
                                        .inset(by: 0.85)
                                        .fill(color.opacity(0.14))
                                        .overlay(
                                            Circle()
                                                .inset(by: 0.85)
                                                .stroke(
                                                    color.opacity(0.82),
                                                    style: StrokeStyle(lineWidth: 1.7, lineCap: .round, dash: [3.2, 2.2])
                                                )
                                        )
                                }
                                HStack(alignment: .firstTextBaseline, spacing: 0.5) {
                                    Text(verbatim: comps.value)
                                        .font(.system(size: comps.value.count >= 2 ? 7.4 : 8.2, weight: .bold, design: .rounded))
                                        .foregroundStyle(.white.opacity(0.96))
                                        .appleNumericRoll(value: Double(comps.value) ?? 0)
                                    Text(verbatim: comps.unit)
                                        .font(.system(size: 5.5, weight: .semibold, design: .rounded))
                                        .foregroundStyle(.white.opacity(0.68))
                                }
                                .lineLimit(1)
                                .fixedSize()
                            }
                            .frame(width: ringSize, height: ringSize)
                            .scaleEffect(badgeHoverScale)
                            .padding(.leading, layout.showsBadgesBelowNotch ? 0 : leftOuterInset)
                            .help(tooltipText)
                            .accessibilityLabel(tooltipText)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: 4)))
                        } else if let timer = model.activeTimer, !timer.isFinished(at: model.clockTick) {
                            let now = model.clockTick
                            let amber = Color(red: 1.0, green: 0.64, blue: 0.16)
                            let comps = timer.compactRingComponents(at: now, language: appState.language)
                            ZStack {
                                ScheduleCountdownRing(
                                    remainingFraction: timer.remainingFraction(at: now),
                                    color: timer.isPaused ? amber.opacity(0.45) : amber,
                                    size: ringSize,
                                    lineWidth: 2.0
                                )
                                HStack(alignment: .firstTextBaseline, spacing: 0.5) {
                                    Text(verbatim: comps.value)
                                        .font(.system(size: comps.value.count >= 2 ? 7.4 : 8.2, weight: .bold, design: .rounded))
                                        .foregroundStyle(.white.opacity(timer.isPaused ? 0.65 : 0.96))
                                        .appleNumericRoll(value: Double(comps.value) ?? 0)
                                    Text(verbatim: comps.unit)
                                        .font(.system(size: 5.5, weight: .semibold, design: .rounded))
                                        .foregroundStyle(.white.opacity(timer.isPaused ? 0.45 : 0.68))
                                }
                                .lineLimit(1)
                                .fixedSize()
                            }
                            .frame(width: ringSize, height: ringSize)
                            .scaleEffect(badgeHoverScale)
                            .padding(.leading, layout.showsBadgesBelowNotch ? 0 : leftOuterInset)
                            .help("\(appState.t("notch.timer.title")) · \(timer.formattedClock(at: now))")
                            .accessibilityLabel("\(appState.t("notch.timer.title")) \(timer.formattedClock(at: now))")
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: 4)))
                        } else if model.showsNowPlayingArtworkOnLeftEar, let track = model.nowPlayingTrack {
                            let concentricRadius = max(5.0, min(7.5, bottomRadius - artConcentricInset))
                            NotchRestingArtworkBadge(
                                artwork: model.nowPlayingArtwork,
                                accentColor: Color(nsColor: model.nowPlayingAccentColor),
                                sourceSymbol: track.source.symbolName,
                                size: artSize,
                                cornerRadius: concentricRadius
                            )
                            .scaleEffect((track.isPlaying || reduceMotion ? 1.0 : 0.92) * badgeHoverScale)
                            .opacity(track.isPlaying ? 1.0 : 0.64)
                            .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.34, bounce: 0.16), value: track.isPlaying)
                            .padding(.leading, layout.showsBadgesBelowNotch ? 0 : leftOuterInset)
                            .help("\(track.title)\(track.subtitle.isEmpty ? "" : " · \(track.subtitle)")")
                            .accessibilityLabel("\(track.title) \(track.subtitle)")
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: 4)))
                        }
                    }
                    .frame(width: layout.showsBadgesBelowNotch
                        ? (model.hasLeftEarContent ? (model.hasRightEarContent ? model.notchWidth / 2 : model.notchWidth) : 0)
                        : layout.wingWidth)

                    if !layout.showsBadgesBelowNotch {
                        Color.clear.frame(width: model.notchWidth)
                    }

                    let rightOuterInset: CGFloat = {
                        let maxSafeInset = max(6.0, layout.wingWidth - 20.0)
                        let ideal: CGFloat
                        if model.showsNowPlayingSpectrumOnRightEar {
                            ideal = max(6.0, (earBandHeight - 16) * 0.5)
                        } else if model.showsPrivacyDotOnRightEar {
                            ideal = max(8.0, (earBandHeight - 10) * 0.5)
                        } else {
                            ideal = max(7.0, (earBandHeight - 14) * 0.5)
                        }
                        return min(ideal, maxSafeInset)
                    }()
                    ZStack(alignment: layout.showsBadgesBelowNotch ? .center : .trailing) {
                        Color.clear
                        if model.showsPrivacyDotOnRightEar {
                            let isCam = model.privacySensorSnapshot.cameraActive
                            let dotColor = isCam
                                ? Color(red: 0.22, green: 0.86, blue: 0.44)
                                : Color(red: 1.0, green: 0.62, blue: 0.14)
                            Circle()
                                .fill(dotColor)
                                .frame(width: 6.5, height: 6.5)
                                .shadow(color: dotColor.opacity(0.65), radius: 3, x: 0, y: 0)
                                .scaleEffect(badgeHoverScale)
                                .padding(.trailing, layout.showsBadgesBelowNotch ? 0 : rightOuterInset)
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: -4)))
                        } else if model.showsCapsLockOnRightEar {
                            Image(systemName: "capslock.fill")
                                .symbolRenderingMode(.monochrome)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color(red: 0.30, green: 0.88, blue: 0.50))
                                .scaleEffect(badgeHoverScale)
                                .padding(.trailing, layout.showsBadgesBelowNotch ? 0 : rightOuterInset)
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: -4)))
                        } else if model.showsFocusOnRightEar {
                            Image(systemName: model.focusState.symbolName)
                                .symbolRenderingMode(.monochrome)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(NotchIslandController.color(for: model.focusState.tint))
                                .scaleEffect(badgeHoverScale)
                                .padding(.trailing, layout.showsBadgesBelowNotch ? 0 : rightOuterInset)
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: -4)))
                        } else if model.showsNowPlayingSpectrumOnRightEar {
                            let track = model.nowPlayingTrack
                            let playing = track?.isPlaying == true
                            let activeLyrics: SongLyrics? = track.flatMap { t in
                                model.nowPlayingLyrics?.id == MusicRecordingKey(t) ? model.nowPlayingLyrics?.lyrics : nil
                            }
                            NotchMiniSpectrumView(
                                tint: model.nowPlayingAccentColor,
                                isPlaying: playing,
                                reduceMotion: reduceMotion,
                                barWidth: 2.0,
                                spacing: 1.8,
                                maxHeight: 12,
                                track: track,
                                lyrics: activeLyrics
                            )
                            .frame(width: 16, height: 14)
                            .scaleEffect(badgeHoverScale)
                            .opacity(playing ? 1.0 : 0.48)
                            .animation(reduceMotion ? .easeOut(duration: 0.16) : .easeOut(duration: 0.24), value: playing)
                            .padding(.trailing, layout.showsBadgesBelowNotch ? 0 : rightOuterInset)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: -4)))
                        }
                    }
                    .frame(width: layout.showsBadgesBelowNotch
                        ? (model.hasRightEarContent ? (model.hasLeftEarContent ? model.notchWidth / 2 : model.notchWidth) : 0)
                        : layout.wingWidth)
                }
                .frame(height: layout.showsBadgesBelowNotch ? 29 : earBandHeight)
                .padding(.top, layout.showsBadgesBelowNotch ? model.notchHeight : 0)
                .frame(height: model.currentHeight, alignment: .top)
            }
        } else {
            Color.clear
                .frame(height: model.currentHeight)
        }
    }

    // MARK: - Collapsed + Hover Peek Shared Container (Zero Identity Flicker, Symmetrical Breath)

    private var collapsedAndHoverContent: some View {
        let isHovering = (model.phase == .hoverPeek)
        let layout = model.restingLayout(isHovering: isHovering)
        let badgeRow: CGFloat = layout.showsBadgesBelowNotch ? 30 : 0
        return ZStack(alignment: .top) {
            collapsedWingStrip
            if model.hasCollapsedLyricContent, let track = model.nowPlayingTrack {
                let rec = MusicRecordingKey(track)
                let lyrics = model.nowPlayingLyrics?.id == rec ? model.nowPlayingLyrics?.lyrics : nil
                NotchCollapsedLyricStripView(
                    track: track,
                    lyrics: lyrics,
                    accentNSColor: model.nowPlayingAccentColor,
                    reduceMotion: reduceMotion
                )
                .scaleEffect((isHovering && !reduceMotion) ? 1.06 : 1.0, anchor: .center)
                .offset(y: (isHovering && !reduceMotion) ? 2.0 : 0)
                .padding(.horizontal, max(14, earRadius + 14))
                .padding(.top, model.notchHeight + badgeRow)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
            if isHovering && !model.hasCollapsedLyricContent {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    NotchHoverHandlePill(reduceMotion: reduceMotion)
                        .padding(.bottom, 4.5)
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)).combined(with: .offset(y: -3)))
            }
        }
        .frame(height: model.currentHeight)
    }

    // MARK: - Focus Mode Transient HUD

    private func focusHUDStrip(_ hud: NotchFocusHUD) -> some View {
        let cutout = model.hasHardwareNotch ? model.notchWidth : 0
        let wing = (model.currentWidth - cutout) / 2
        return HStack(alignment: .center, spacing: 0) {
            HStack(spacing: NotchFocusHUD.spacing) {
                NotchHUDGlyph(symbolName: hud.symbolName, tint: hud.tint, kind: hud.motionKind)
                Text(hud.title)
                    .font(.system(size: NotchFocusHUD.fontSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.leading, NotchFocusHUD.outerInset)
            .padding(.trailing, NotchFocusHUD.cutoutInset)
            .frame(width: wing, alignment: .leading)
            .clipped()
            .modifier(NotchWingUnfold(edge: .leading, delay: 0.04))

            Color.clear.frame(width: cutout)

            Text(hud.subtitle)
                .font(.system(size: NotchFocusHUD.fontSize, weight: .medium))
                .foregroundStyle(.white.opacity(0.76))
                .monospacedDigit()
                .lineLimit(1)
                .padding(.leading, NotchFocusHUD.cutoutInset)
                .padding(.trailing, NotchFocusHUD.outerInset)
                .frame(width: wing, alignment: .trailing)
                .modifier(NotchWingUnfold(edge: .trailing, delay: 0.055))
        }
        .frame(height: model.currentHeight)
    }

    // MARK: - Sub-Notch Compact Schedule Strip (Milestones 1h/30m/15m/10m/5m & Persistent Final-3m Countdown)

    private func subNotchSchedulePeek(_ event: CalendarEventSummary) -> some View {
        let now = model.clockTick
        let color = Color(red: event.colorRed, green: event.colorGreen, blue: event.colorBlue)
        let secondsUntilStart = event.startDate.timeIntervalSince(now)
        let remainingSeconds = max(0, Int(ceil(secondsUntilStart)))
        let isFinalCountdown = !event.isAllDay && secondsUntilStart > 0 && secondsUntilStart <= NotchSchedulePlanner.defaultContinuousCountdownSeconds
        let mins = max(0, event.minutesUntilStart(at: now))
        let displayLoc = event.displayLocation

        let startStr = Self.cachedTimeFormatter.string(from: event.startDate)
        let timeRange = "\(startStr)–\(Self.cachedTimeFormatter.string(from: event.endDate))"

        let compactSubtitle: String = {
            if event.isAllDay {
                return "\(appState.t("notch.calendar.all_day")) · \(appState.t("notch.calendar.alarm_badge"))"
            }
            if let loc = displayLoc {
                return "\(startStr) · \(loc)"
            }
            if event.isInProgress(at: now) {
                return "\(timeRange) · \(appState.t("notch.calendar.in_progress"))"
            }
            if isFinalCountdown || mins <= 1 {
                return "\(timeRange) · \(appState.t("notch.calendar.starting_now"))"
            }
            let lead = SaumFormat.remainingMinutes(secondsUntilStart, language: appState.language)
            return "\(timeRange) · \(appState.f("notch.calendar.starts_in_duration_fmt", lead))"
        }()

        let isZh = AppLanguage.resolveCode(for: appState.language) == "zh-Hans"
        let badgeText: String = {
            if event.isAllDay {
                return appState.t("notch.calendar.alarm_badge")
            }
            if isFinalCountdown {
                let m = remainingSeconds / 60
                let s = remainingSeconds % 60
                return String(format: "%d:%02d", m, s)
            }
            if event.isInProgress(at: now) || mins <= 1 {
                return appState.t("notch.calendar.now_short")
            }
            if mins >= 60 {
                let h = mins / 60
                let m = mins % 60
                if isZh {
                    return m == 0 ? "\(h)时" : "\(h)时\(m)"
                }
                return m == 0 ? "\(h)h" : "\(h)h\(m)"
            }
            return isZh ? "\(mins)分" : "\(mins)m"
        }()

        let topBarHeight: CGFloat = model.hasHardwareNotch ? max(model.notchHeight, 32) : 0

        return VStack(spacing: 0) {
            if model.hasHardwareNotch {
                // Utilize the flanking hardware-notch ears quietly: status glyph on left, polite dismiss on right.
                HStack(spacing: 0) {
                    NotchBellGlyph(
                        symbolName: isFinalCountdown ? "timer" : "bell.badge.fill",
                        color: color.opacity(0.92),
                        triggerID: event.id,
                        shouldSwing: !isFinalCountdown
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, earRadius + 15)

                    Spacer()
                        .frame(width: model.notchWidth)

                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Button {
                            onDismissSchedulePeek()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.white.opacity(0.62))
                                .frame(width: 18, height: 18)
                                .background(
                                    ZStack {
                                        Circle().fill(Color.white.opacity(0.11))
                                        HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                    }
                                )
                                .clipShape(Circle())
                        }
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                        .help(appState.t("notch.action.collapse"))
                        .accessibilityLabel(appState.t("notch.action.collapse"))
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, earRadius + 15)
                }
                .frame(height: topBarHeight)
            }

            HStack(spacing: 9) {
                NotchScheduleAccentBar(color: color)

                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    HStack(spacing: 4) {
                        if displayLoc != nil && !event.isAllDay {
                            Image(systemName: "mappin.and.ellipse")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(color.opacity(0.85))
                        }
                        Text(compactSubtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.62))
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    if isFinalCountdown {
                        Text(badgeText)
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .foregroundStyle(color)
                            .appleNumericRoll(value: Double(remainingSeconds))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(color.opacity(0.20))
                            .overlay(
                                Capsule()
                                    .strokeBorder(color.opacity(0.38), lineWidth: 0.6)
                            )
                            .clipShape(Capsule())
                    }

                    if let url = event.meetingURL {
                        Button(appState.t("notch.calendar.join")) {
                            SystemActions.openURLString(url)
                            onDismissSchedulePeek()
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            ZStack {
                                Capsule().fill(Color.accentColor.opacity(0.92))
                                HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16)
                            }
                        )
                        .clipShape(Capsule())
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                    } else if !isFinalCountdown {
                        Text(badgeText)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(color)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(color.opacity(0.18))
                            .clipShape(Capsule())
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                SystemActions.openCalendarApp()
                onDismissSchedulePeek()
            }
            .padding(.top, model.hasHardwareNotch ? 2 : 10)
            .padding(.horizontal, earRadius + 15)
            .padding(.bottom, 11)
        }
    }

    // MARK: - Apple-Style Vertically Expanding Notification Stack

    private var notificationStackContent: some View {
        let items = model.visibleNotifications
        let totalCount = items.count + model.notificationOverflowCount
        let topBarHeight: CGFloat = max(model.notchHeight, 32)
        let hidePreview = model.notificationPrivacyMode || (model.hideNotificationPreview && !model.isNotificationStackHovered)
        let headerBellColor: Color = {
            if !model.notificationPrivacyMode, let sev = items.first?.item.severity {
                return sev == .critical ? .red : (sev == .warning ? .orange : .accentColor)
            }
            return .white.opacity(0.84)
        }()

        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    NotchBellGlyph(
                        symbolName: "bell.badge.fill",
                        color: headerBellColor,
                        triggerID: items.first?.id ?? "",
                        shouldSwing: !items.isEmpty
                    )
                    if totalCount >= 2 {
                        Text("\(totalCount)")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.86))
                            .appleNumericRoll(value: Double(totalCount))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, earRadius + 14)

                Spacer()
                    .frame(width: model.hasHardwareNotch ? model.notchWidth : 0)

                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Button(action: onDismissAllNotifications) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.78))
                            .frame(width: 18, height: 18)
                            .background(
                                ZStack {
                                    Circle().fill(Color.white.opacity(0.12))
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                }
                            )
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                    .help(appState.t(totalCount == 1 ? "notch.notif.dismiss_one" : "notch.notif.clear_all"))
                    .accessibilityLabel(appState.t(totalCount == 1 ? "notch.notif.dismiss_one" : "notch.notif.clear_all"))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, earRadius + 11)
            }
            .frame(height: topBarHeight)

            VStack(spacing: 0) {
                ForEach(items) { row in
                    NotchNotificationRowView(
                        item: row.item,
                        icon: row.icon,
                        justNowLabel: appState.t("notch.notif.just_now"),
                        hiddenPreviewLabel: appState.t("notch.notif.hidden_preview"),
                        dismissLabel: appState.t("notch.notif.dismiss_one"),
                        hidePreview: hidePreview,
                        privateTitle: model.notificationPrivacyMode ? appState.t("notch.notif.private_title") : nil,
                        onOpen: { onOpenNotification(row.item) },
                        onDismiss: { onDismissNotification(row.id) }
                    )
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .notchMorph(offsetY: 6, scale: 0.95, blurRadius: 3)
                    )

                    if row.id != items.last?.id {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 0.6)
                            .padding(.leading, 52)
                            .padding(.trailing, 8)
                            .padding(.vertical, 2)
                    }
                }

                if model.notificationOverflowCount > 0 {
                    Text(appState.f("notch.notif.more_fmt", model.notificationOverflowCount))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.50))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 4)
                }
            }
            .padding(.top, model.hasHardwareNotch ? 2 : 8)
            .padding(.horizontal, earRadius + 6)
            .padding(.bottom, 10)
        }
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
                        let batteryState = MenuBarReading.batteryState(
                            for: bat,
                            isDischargeActive: appState.isDischargeActive,
                            chargeLimitEnabled: appState.prefs.chargeLimitEnabled
                        )
                        let batteryItem = MenuBarReading.battery(bat.chargePercent, batteryState)
                            .item(icon: appState.prefs.menuBarIcons[.battery])
                        let batteryGlyph = MenuBarRenderer.darkNotchGlyph(batteryItem, scale: displayScale)
                        Button(action: onOpenMainPopover) {
                            HStack(spacing: 3.5) {
                                Image(nsImage: batteryGlyph)
                                    .interpolation(.high)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(height: 14)
                                    .opacity(batteryItem.symbolTone == .monochrome ? 0.88 : 1.0)
                                Text("\(bat.chargePercent)%")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.84))
                                    .appleNumericRoll(value: Double(bat.chargePercent))
                            }
                            .fixedSize()
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .background(
                                ZStack {
                                    Capsule().fill(Color.white.opacity(0.08))
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                                }
                            )
                            .clipShape(Capsule())
                        }
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                        .help(appState.t("notch.action.open_saum"))
                    }

                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.66))
                            .frame(width: 22, height: 22)
                            .background(
                                ZStack {
                                    Circle().fill(Color.white.opacity(0.09))
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                }
                            )
                            .clipShape(Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.90))
                    .help(appState.t("header.settings.help"))
                    .accessibilityLabel(appState.t("header.settings.help"))

                    Button(action: onCollapse) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.60))
                            .frame(width: 22, height: 22)
                            .background(
                                ZStack {
                                    Circle().fill(Color.white.opacity(0.09))
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                }
                            )
                            .clipShape(Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.90))
                    .help(appState.t("notch.action.collapse"))
                    .accessibilityLabel(appState.t("notch.action.collapse"))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: topBarHeight)
            .padding(.top, model.hasHardwareNotch ? 0 : 6)

            // Tier 2: Airy Schedule Card (Hero current/next event + circular end countdown ring + quiet secondary line)
            if appState.prefs.notchShowCalendar {
                calendarCard
                    .modifier(NotchTierReveal(delay: 0.035, offsetY: 5))
            }

            // Tier 3: Clean Single Footer Strip (Quiet CPU/RAM readout matching menu bar icons + inline Alerts + Focus Timer + Menu Bar Shelf trigger)
            HStack(spacing: 8) {
                if appState.prefs.notchShowSystemPulse, let v = appState.vitals {
                    let cpuItem = MenuBarReading.cpu(v.cpuTotalPercent)
                        .item(icon: appState.prefs.menuBarIcons[.cpu])
                    let memItem = MenuBarReading.memory(v.memoryUsedPercent, v.memoryPressure)
                        .item(icon: appState.prefs.menuBarIcons[.memory])
                    let cpuGlyph = MenuBarRenderer.darkNotchGlyph(cpuItem, scale: displayScale)
                    let memGlyph = MenuBarRenderer.darkNotchGlyph(memItem, scale: displayScale)
                    Button(action: onOpenMainPopover) {
                        HStack(spacing: 8) {
                            HStack(spacing: 3.5) {
                                Image(nsImage: cpuGlyph)
                                    .interpolation(.high)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(height: 15)
                                    .opacity(cpuItem.symbolTone == .monochrome ? 0.76 : 1.0)
                                Text(String(format: "%.0f%%", v.cpuTotalPercent))
                                    .appleNumericRoll(value: v.cpuTotalPercent.rounded())
                            }
                            HStack(spacing: 3.5) {
                                Image(nsImage: memGlyph)
                                    .interpolation(.high)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(height: 15)
                                    .opacity(memItem.symbolTone == .monochrome ? 0.76 : 1.0)
                                Text(String(format: "%.0f%%", v.memoryUsedPercent))
                                    .appleNumericRoll(value: v.memoryUsedPercent.rounded())
                            }
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.76))
                        .monospacedDigit()
                        .fixedSize()
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(appState.t("notch.action.open_saum"))
                }

                if let topAlert = appState.anomalies.first {
                    Button(action: onOpenMainPopover) {
                        HStack(spacing: 4.5) {
                            Image(systemName: topAlert.severity == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(topAlert.severity == .critical ? Color.red : Color.orange)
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
                            Text(appState.t("notch.action.open_saum"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.72))
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                if !model.showTimerPresetBar, let track = model.nowPlayingTrack {
                    let musicTint = Color(nsColor: model.nowPlayingAccentColor)
                    Button(action: onOpenNowPlaying) {
                        HStack(spacing: 4) {
                            Image(systemName: track.source.symbolName)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(musicTint)
                            NotchMiniSpectrumView(
                                tint: model.nowPlayingAccentColor,
                                isPlaying: track.isPlaying,
                                reduceMotion: reduceMotion,
                                barWidth: 1.8,
                                spacing: 1.5,
                                maxHeight: 10
                            )
                            .frame(width: 13, height: 11)
                        }
                        .padding(.horizontal, 7.5)
                        .frame(height: 22)
                        .background(
                            ZStack {
                                Capsule().fill(musicTint.opacity(0.18))
                                HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                            }
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.92))
                    .help(appState.t("notch.music.open_card"))
                    .accessibilityLabel(appState.t("notch.music.open_card"))
                }

                if !model.showTimerPresetBar && appState.prefs.notchDropShelfEnabled {
                    Button(action: onOpenDropShelf) {
                        HStack(spacing: 3.5) {
                            Image(systemName: model.dropShelfItems.isEmpty ? "tray.and.arrow.down" : "tray.full.fill")
                                .font(.system(size: 10, weight: .medium))
                            if !model.dropShelfItems.isEmpty {
                                Text(verbatim: "\(model.dropShelfItems.count)")
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                            }
                        }
                        .foregroundStyle(model.dropShelfItems.isEmpty ? .white.opacity(0.76) : Color(red: 0.34, green: 0.68, blue: 1.0))
                        .padding(.horizontal, model.dropShelfItems.isEmpty ? 7 : 8)
                        .frame(height: 22)
                        .background(
                            ZStack {
                                Capsule().fill(model.dropShelfItems.isEmpty ? Color.white.opacity(0.10) : Color(red: 0.34, green: 0.68, blue: 1.0).opacity(0.18))
                                HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                            }
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.92))
                    .help(appState.t("notch.drop.open_help"))
                    .accessibilityLabel(appState.t("notch.drop.open_help"))
                }

                footerTimerControl

                if !model.showTimerPresetBar && appState.prefs.menuBarShelfMode != .off {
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
                        .background(
                            ZStack {
                                Capsule().fill(Color.white.opacity(0.10))
                                HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                            }
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                }
            }
            .modifier(NotchTierReveal(delay: 0.065, offsetY: 4))
        }
        .padding(.horizontal, earRadius + 14)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var footerTimerControl: some View {
        let amber = Color(red: 1.0, green: 0.64, blue: 0.16)
        if let timer = model.activeTimer {
            HStack(spacing: 5) {
                Image(systemName: "timer")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(amber)
                Text(verbatim: timer.formattedClock(at: model.clockTick))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(timer.isPaused ? 0.56 : 0.92))
                    .appleNumericRoll(value: Double(Int(ceil(timer.remainingSeconds(at: model.clockTick)))))
                    .lineLimit(1)
                    .fixedSize()
                Button(action: onToggleTimerPause) {
                    Image(systemName: timer.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.82))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 16, height: 16)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                .help(appState.t(timer.isPaused ? "notch.timer.resume" : "notch.timer.pause"))

                Button(action: onCancelTimer) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white.opacity(0.68))
                        .frame(width: 16, height: 16)
                        .background(Color.white.opacity(0.10), in: Circle())
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                .help(appState.t("notch.timer.cancel"))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(amber.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(amber.opacity(0.32), lineWidth: 0.6))
            .fixedSize()
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
        } else if model.showTimerPresetBar {
            HStack(spacing: 4) {
                ForEach([5, 15, 25], id: \.self) { mins in
                    Button(appState.f("notch.timer.preset_fmt", mins)) {
                        onStartTimer(TimeInterval(mins * 60))
                    }
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.90))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        ZStack {
                            Capsule().fill(amber.opacity(0.18))
                            HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16)
                        }
                    )
                    .clipShape(Capsule())
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.92))
                }
                Button(action: onToggleTimerPresets) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(width: 20, height: 20)
                        .background(Color.white.opacity(0.10), in: Circle())
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
            }
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
        } else {
            Button(action: onToggleTimerPresets) {
                Image(systemName: "timer")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.76))
                    .frame(width: 24, height: 22)
                    .background(
                        ZStack {
                            Capsule().fill(Color.white.opacity(0.10))
                            HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                        }
                    )
                    .clipShape(Capsule())
            }
            .buttonStyle(NotchTactileButtonStyle(pressScale: 0.92))
            .help(appState.t("notch.timer.start_help"))
            .accessibilityLabel(appState.t("notch.timer.start_help"))
        }
    }

    @ViewBuilder
    private var calendarCard: some View {
        let now = model.clockTick
        let agenda = model.currentDayAgenda
        let dayRange = NotchSchedulePlanner.defaultDayOffsetRange

        VStack(alignment: .leading, spacing: 8) {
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
            } else {
                // Sleek 7-day Switcher Header (Arrows + Relative Day Label | 7 Interactive Day Pips with Event Dots)
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Button {
                            onSelectDayOffset(model.selectedDayOffset - 1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(model.selectedDayOffset > dayRange.lowerBound ? 0.78 : 0.24))
                                .frame(width: 20, height: 20)
                                .background(
                                    ZStack {
                                        Circle().fill(Color.white.opacity(model.selectedDayOffset > dayRange.lowerBound ? 0.08 : 0.03))
                                        if model.selectedDayOffset > dayRange.lowerBound {
                                            HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                        }
                                    }
                                )
                                .clipShape(Circle())
                        }
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                        .disabled(model.selectedDayOffset <= dayRange.lowerBound)
                        .help(appState.t("notch.calendar.prev_day"))
                        .accessibilityLabel(appState.t("notch.calendar.prev_day"))

                        Text(dayHeaderTitle(for: agenda))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.90))
                            .lineLimit(1)
                            .fixedSize()
                            .id(agenda.dayOffset)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .opacity.combined(with: .offset(x: model.daySlideDirection >= 0 ? 8 : -8)),
                                        removal: .opacity.combined(with: .offset(x: model.daySlideDirection >= 0 ? -8 : 8))
                                            .animation(.easeOut(duration: 0.12))
                                    )
                            )

                        Button {
                            onSelectDayOffset(model.selectedDayOffset + 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(model.selectedDayOffset < dayRange.upperBound ? 0.78 : 0.24))
                                .frame(width: 20, height: 20)
                                .background(
                                    ZStack {
                                        Circle().fill(Color.white.opacity(model.selectedDayOffset < dayRange.upperBound ? 0.08 : 0.03))
                                        if model.selectedDayOffset < dayRange.upperBound {
                                            HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                        }
                                    }
                                )
                                .clipShape(Circle())
                        }
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                        .disabled(model.selectedDayOffset >= dayRange.upperBound)
                        .help(appState.t("notch.calendar.next_day"))
                        .accessibilityLabel(appState.t("notch.calendar.next_day"))
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 3) {
                        ForEach(resolvedSevenDayAgendas) { item in
                            let isSelected = (item.dayOffset == model.selectedDayOffset)
                            let isToday = (item.dayOffset == 0)
                            let dayNum = Calendar.current.component(.day, from: item.date)
                            Button {
                                onSelectDayOffset(item.dayOffset)
                            } label: {
                                VStack(spacing: 2) {
                                    Text(verbatim: "\(dayNum)")
                                        .font(.system(size: 10, weight: isSelected ? .bold : (isToday ? .semibold : .medium), design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(
                                            isSelected
                                                ? Color.black
                                                : (isToday ? Color(red: 0.42, green: 0.74, blue: 1.0) : Color.white.opacity(item.isEmpty ? 0.40 : 0.78))
                                        )
                                    Circle()
                                        .fill(
                                            item.isEmpty
                                                ? Color.clear
                                                : (isSelected ? Color.black.opacity(0.65) : (isToday ? Color(red: 0.42, green: 0.74, blue: 1.0) : Color.white.opacity(0.55)))
                                        )
                                        .frame(width: 3, height: 3)
                                }
                                .frame(width: 24, height: 22)
                                .background {
                                    ZStack {
                                        if isToday && !isSelected {
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(Color.white.opacity(0.10))
                                        }
                                        if !isSelected {
                                            HoverHighlightBackdrop(cornerRadius: 7, hoverColor: .white, hoverAlpha: 0.12)
                                        }
                                        if isSelected {
                                            if reduceMotion {
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .fill(Color.white.opacity(0.92))
                                            } else {
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .fill(Color.white.opacity(0.92))
                                                    .matchedGeometryEffect(id: "notchDayPill", in: dayPillNamespace)
                                            }
                                        }
                                    }
                                }
                            }
                            .buttonStyle(NotchTactileButtonStyle(pressScale: 0.90))
                            .accessibilityLabel(dayHeaderTitle(for: item))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }
                .frame(height: 24)

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.7)

                // Vertically scrollable full-day event list with airy directional glide transition
                let dir: CGFloat = model.daySlideDirection >= 0 ? 1 : -1
                let dayTransition: AnyTransition = reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .offset(x: dir * 18).combined(with: .scale(scale: 0.98)).combined(with: .opacity),
                        removal: .offset(x: -dir * 14).combined(with: .scale(scale: 0.98)).combined(with: .opacity)
                    )

                Group {
                    if agenda.isEmpty {
                        Button {
                            SystemActions.openCalendarApp()
                            onCollapse()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "calendar")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.48))
                                Text(appState.t(agenda.dayOffset == 0 ? "notch.calendar.empty" : "notch.calendar.day_empty"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.white.opacity(0.62))
                                Spacer()
                            }
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(Array(agenda.primaryEvents.enumerated()), id: \.element.id) { idx, event in
                                    let isHero = (agenda.dayOffset == 0 && idx == 0)
                                    let isPastDay = (agenda.dayOffset < 0)
                                    agendaEventRow(event, now: now, isHero: isHero, isDimmed: isPastDay)
                                    if idx < agenda.primaryEvents.count - 1 {
                                        Rectangle()
                                            .fill(Color.white.opacity(0.06))
                                            .frame(height: 0.6)
                                            .padding(.leading, 12)
                                    }
                                }

                                if !agenda.completedEvents.isEmpty {
                                    HStack(spacing: 6) {
                                        Text(appState.t("notch.calendar.completed_divider"))
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.38))
                                        Rectangle()
                                            .fill(Color.white.opacity(0.08))
                                            .frame(height: 0.6)
                                    }
                                    .padding(.top, agenda.primaryEvents.isEmpty ? 0 : 4)

                                    ForEach(Array(agenda.completedEvents.enumerated()), id: \.element.id) { idx, event in
                                        agendaEventRow(event, now: now, isHero: false, isDimmed: true)
                                        if idx < agenda.completedEvents.count - 1 {
                                            Rectangle()
                                                .fill(Color.white.opacity(0.05))
                                                .frame(height: 0.6)
                                                .padding(.leading, 12)
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 1)
                            .padding(.trailing, 3)
                        }
                        .frame(height: model.expandedEventListHeight)
                    }
                }
                .id(agenda.dayOffset)
                .transition(dayTransition)
                .clipped()
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private func agendaEventRow(_ event: CalendarEventSummary, now: Date, isHero: Bool, isDimmed: Bool) -> some View {
        let color = Color(red: event.colorRed, green: event.colorGreen, blue: event.colorBlue)
        let inProgress = !isDimmed && event.isInProgress(at: now)
        let minsUntil = event.minutesUntilStart(at: now)
        let isSoonToday = !isDimmed && !event.isAllDay && !inProgress && minsUntil > 0 && minsUntil <= 90
        let showJoin = !isDimmed && event.meetingURL != nil && event.endDate > now
        let hasTrailingCountdown = !showJoin && (inProgress || isSoonToday)

        HStack(spacing: 9) {
            Button {
                SystemActions.openCalendarApp()
                onCollapse()
            } label: {
                HStack(spacing: 9) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color.opacity(isDimmed ? 0.50 : 1.0))
                        .frame(width: isHero ? 3.5 : 3.0, height: isHero ? 32 : 26)

                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(event.title)
                            .font(.system(size: isHero ? 12.8 : 12, weight: isHero ? .semibold : .medium))
                            .foregroundStyle(.white.opacity(isDimmed ? 0.50 : 0.94))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(primaryEventSubtitle(event, now: now, omitCountdown: hasTrailingCountdown || isDimmed))
                            .font(.system(size: 10.8))
                            .foregroundStyle(.white.opacity(isDimmed ? 0.36 : 0.56))
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showJoin, let url = event.meetingURL {
                Button(appState.t("notch.calendar.join")) {
                    SystemActions.openURLString(url)
                    onCollapse()
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(
                    ZStack {
                        Capsule().fill(Color.accentColor.opacity(0.92))
                        HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16)
                    }
                )
                .clipShape(Capsule())
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
            } else if inProgress {
                ZStack {
                    ScheduleCountdownRing(
                        remainingFraction: event.remainingFraction(at: now),
                        color: color,
                        size: isHero ? 36 : 30,
                        lineWidth: isHero ? 2.7 : 2.3
                    )
                    Text(verbatim: event.compactRemainingLabel(at: now, language: appState.language))
                        .font(.system(size: isHero ? 9.0 : 8.2, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.94))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            } else if isSoonToday {
                let mins = max(1, minsUntil)
                let isZh = AppLanguage.resolveCode(for: appState.language) == "zh-Hans"
                Text(verbatim: isZh ? "\(mins)分" : "\(mins)m")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(color)
                    .monospacedDigit()
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(color.opacity(0.18))
                    .clipShape(Capsule())
            }
        }
        .padding(.vertical, isHero ? 2 : 1)
    }

    private var resolvedSevenDayAgendas: [NotchDayAgenda] {
        if !model.dayAgendas.isEmpty {
            return model.dayAgendas
        }
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: model.clockTick)
        return NotchSchedulePlanner.defaultDayOffsetRange.map { offset in
            let date = cal.date(byAdding: .day, value: offset, to: todayStart) ?? todayStart
            return NotchDayAgenda(dayOffset: offset, date: date, primaryEvents: [], completedEvents: [])
        }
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

    private static let cachedZhWeekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh-Hans")
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f
    }()

    private static let cachedEnWeekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en")
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f
    }()

    private func dayHeaderTitle(for agenda: NotchDayAgenda) -> String {
        let isZh = AppLanguage.resolveCode(for: appState.language) == "zh-Hans"
        let weekday = (isZh ? Self.cachedZhWeekdayFormatter : Self.cachedEnWeekdayFormatter).string(from: agenda.date)
        switch agenda.dayOffset {
        case -1:
            return "\(appState.t("notch.calendar.day.yesterday")) · \(weekday)"
        case 0:
            return "\(appState.t("notch.calendar.day.today")) · \(weekday)"
        case 1:
            return "\(appState.t("notch.calendar.day.tomorrow")) · \(weekday)"
        default:
            let fmt = isZh ? Self.cachedZhShortDateFormatter : Self.cachedEnShortDateFormatter
            return fmt.string(from: agenda.date)
        }
    }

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

    private func primaryEventSubtitle(_ event: CalendarEventSummary, now: Date, omitCountdown: Bool = false) -> String {
        let locSuffix = event.displayLocation.map { " · \($0)" } ?? ""
        if event.isAllDay {
            return appState.t("notch.calendar.all_day") + locSuffix
        }
        let range = "\(Self.cachedTimeFormatter.string(from: event.startDate))–\(Self.cachedTimeFormatter.string(from: event.endDate))"
        if omitCountdown {
            return range + locSuffix
        }
        if event.isInProgress(at: now) {
            let remText = SaumFormat.remainingMinutes(event.remainingSeconds(at: now), language: appState.language)
            return "\(range)\(locSuffix) · \(appState.f("notch.calendar.ends_in_fmt", remText))"
        }
        let mins = event.minutesUntilStart(at: now)
        if mins > 0 && mins <= 90 {
            return "\(range)\(locSuffix) · \(appState.f("notch.calendar.in_minutes_fmt", max(1, mins)))"
        }
        return range + locSuffix
    }
}

/// Single Apple-style notification row rendered inside the Notch Island vertical stack.
private struct NotchNotificationRowView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var alertSettled = false
    let item: NotchNotificationItem
    let icon: NSImage?
    let justNowLabel: String
    let hiddenPreviewLabel: String
    let dismissLabel: String
    let hidePreview: Bool
    let privateTitle: String?
    let onOpen: () -> Void
    let onDismiss: () -> Void


    private var fallbackTint: Color {
        if let severity = item.severity {
            return severity == .critical ? .red : (severity == .warning ? .orange : .accentColor)
        }
        // Tasteful deterministic Apple palette tint per app name so fallback monograms feel distinct yet calm.
        let palette: [Color] = [
            Color(red: 0.24, green: 0.58, blue: 0.96),
            Color(red: 0.94, green: 0.44, blue: 0.56),
            Color(red: 0.30, green: 0.76, blue: 0.54),
            Color(red: 0.58, green: 0.44, blue: 0.94),
            Color(red: 0.94, green: 0.62, blue: 0.24)
        ]
        let key = item.appName.isEmpty ? item.displayHeadline : item.appName
        let hash = key.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[Int(hash.magnitude % UInt(palette.count))]
    }

    private var fallbackMonogram: String? {
        guard item.source != .saum else { return nil }
        let sourceText = item.appName.isEmpty ? item.displayHeadline : item.appName
        guard let first = sourceText.trimmingCharacters(in: .whitespacesAndNewlines).first else { return nil }
        return String(first).uppercased()
    }

    private var fallbackGlyph: String {
        if item.source == .saum {
            return item.severity == .critical ? "exclamationmark.octagon.fill" : "waveform.path.ecg"
        }
        return "app.badge.fill"
    }

    var body: some View {
        Button(action: onOpen) {
            notificationContent
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.97))
        .contextMenu { Button(dismissLabel, action: onDismiss) }
        .accessibilityAction(named: Text(dismissLabel), onDismiss)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(HoverHighlightBackdrop(cornerRadius: 11, hoverColor: .white, hoverAlpha: 0.085))
    }

    private var notificationContent: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if privateTitle != nil {
                        Image(systemName: "bell.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 34, height: 34)
                    } else if let icon {
                        // Native macOS `.icns` icons already carry Apple's squircle mask & margin; render centered
                        // with `.fit` and no conflicting outer border box so icons align cleanly with text baselines.
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [fallbackTint.opacity(0.92), fallbackTint.opacity(0.62)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                            if let monogram = fallbackMonogram {
                                Text(monogram)
                                    .font(.system(size: 15, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.96))
                            } else {
                                Image(systemName: fallbackGlyph)
                                    .symbolRenderingMode(.monochrome)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.95))
                            }
                        }
                        .frame(width: 32, height: 32)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                        )
                    }
                }

                if privateTitle == nil && item.isMirroredFromPhone {
                    ZStack {
                        Circle()
                            .fill(Color(white: 0.24))
                            .frame(width: 14, height: 14)
                        Image(systemName: "iphone")
                            .font(.system(size: 7.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .overlay(
                        Circle()
                            .stroke(Color.black, lineWidth: 1.6)
                    )
                    .offset(x: 3, y: 3)
                }
            }
            .frame(width: 34, height: 34)
            .modifier(ErrorShakeEffect(
                progress: (!reduceMotion && alertSettled && (item.severity == .warning || item.severity == .critical)) ? 1 : 0,
                amplitude: 3.8
            ))
            .onAppear {
                guard !reduceMotion, item.severity == .warning || item.severity == .critical else { return }
                withAnimation(.linear(duration: 0.44).delay(0.11)) {
                    alertSettled = true
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(privateTitle ?? item.displayHeadline)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    if privateTitle == nil {
                        Text(item.secondaryAppTag ?? justNowLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.46))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }

                Group {
                    if hidePreview {
                        Text(hiddenPreviewLabel)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .leading)))
                    } else if !item.displayBody.isEmpty {
                        Text(item.displayBody)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .leading)))
                    }
                }
                .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.08), value: hidePreview)
            }
        }
    }
}

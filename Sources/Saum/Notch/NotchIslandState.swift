import AppKit
import Observation
import SwiftUI
import SaumCore

@MainActor
final class NotchDropShelfClearUndo {
    var items: [NotchDropItem] = []
    var icons: [UUID: NSImage] = [:]
    var thumbnailIDs: Set<UUID> = []
    var task: Task<Void, Never>?
    var sharingPicker: NSSharingServicePicker?
}

/// Transient HUD payload shown in the Notch Island ear wings or centered power layout.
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
    static let fontSize: CGFloat = 12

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
        if motionKind.isPower {
            preferredWingWidth = 0
            return
        }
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
    case downloadProgress
    /// Local pre-meeting front-camera mirror anchored directly beneath the hardware notch.
    case mirror
    /// Full breathing-room minimalist expanded peninsula.
    case expanded

    var acceptsKeyboardFocus: Bool {
        self == .expanded || self == .nowPlaying || self == .dropShelf || self == .mirror
    }
}

enum NotchPreviewEffect: String, CaseIterable {
    case hover, expand, collapse
    case focusWork, focusDND, focusOff
    case notification, notificationPair, notificationBurst, alert
    case schedule, countdown
    case powerConnected, powerDisconnected, batteryLimitReached, batteryLow
    case keepAwakeLowBattery
    case capsOn, capsOff
    case usbDrive, usbIPhone, usbIPad, usbDevice, usbEject, usbDisconnect, usbUnsafeRemoval, displayConnect, displayDisconnect
    case headphonesConnect, airPodsConnect, airPodsCaseOpen, airPodsGen4Connect, airPodsMaxConnect, beatsConnect, airPodsListeningMode
    case airPodsPro3CaseOpen, airPodsPro1CaseOpen, airPodsGen4CaseOpen, airPodsGen3CaseOpen, airPodsGen1_2CaseOpen, airPodsMaxShowcase
    case powerbeatsPro2CaseOpen, beatsEarbudsCaseOpen, beatsSoloBudsCaseOpen, beatsStudioBudsPlusCaseOpen, beatsHeadphonesShowcase, beatsSolo4Showcase, beatsFlexShowcase, beatsPillShowcase
    case bluetoothKeyboard, bluetoothMouse
    case volumeUp, volumeMute, brightnessDisplay
    case privacyCamera, privacyMic, privacyScreenRecording
    case networkHotspot, networkOffline
    case weatherSunny, weatherRainCold
    case timerComplete
    case processExited
    case dropShelf
    case nowPlaying
    case downloadProgress, downloadComplete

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

enum AirPodsShowcaseHandoffStage: Equatable, Sendable {
    case idle
    case preparingHero
    case shrinkingToWing
}

/// Observable view model driving the SwiftUI Notch Island surface with minimal redraw surface.
@MainActor
@Observable
final class NotchIslandModel {
    var language: AppLanguage = .system
    var hasHardwareNotch: Bool = true
    var notchWidth: CGFloat = 185
    var notchHeight: CGFloat = 32
    /// Exact subpixel offset between the physical hardware notch center (`(auxLeft.maxX + auxRight.minX)/2`)
    /// and the integer-aligned panel center (`cachedPanelMidX`), eliminating even 0.5pt Retina misalignment.
    var hardwareNotchCenterOffset: CGFloat = 0
    var restingSideClearance: CGFloat = .greatestFiniteMagnitude
    @ObservationIgnored var onLeaveInteractiveCard: (() -> Void)?
    var phase: NotchIslandPhase = .collapsed {
        didSet {
            if oldValue != phase, oldValue.acceptsKeyboardFocus { onLeaveInteractiveCard?() }
        }
    }
    /// Elastic downward pull (`0...5pt`) driven by trackpad/wheel rubber-banding on expanded sheets.
    var rubberBandStretch: CGFloat = 0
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
    var audioCardSessionID: String?
    var audioInitialPose: NotchAudioNotice.Placement?
    var audioPlacementSteps: [NotchAudioNotice.Placement] = []
    var audioWingWidth: CGFloat?
    var audioDetailsRevealed = false
    var audioSeamlessFromShowcase = false
    var reduceAudioPreviewMotion = false
    var airPodsShowcase: AirPodsProximityMonitor.ShowcaseUpdate?
    var airPodsShowcaseStage: AirPodsShowcaseHandoffStage = .idle
    var airPodsShowcaseMorphing: Bool { airPodsShowcaseStage == .shrinkingToWing }
    var isAirPodsShowcaseHandingOff: Bool { airPodsShowcaseStage != .idle }
    var airPodsShowcaseConnecting = false
    var airPodsShowcaseTargetWingWidth: CGFloat?
    var airPodsShowcaseHandoffNotice: NotchAudioNotice?
    var weatherNotice: WeatherGreetingNotice?
    var weatherWingWidth: CGFloat?
    var weatherDetailsRevealed = false
    var volumeState: NotchVolumeState?
    var volumeBoundaryImpulse: Int = 0
    var systemEvent: NotchSystemEventPayload?
    var downloadSelection = DownloadSelectionState()
    var activeDownload: DownloadProgressItem? { downloadSelection.selectedItem }
    var activeDownloadCount: Int { downloadSelection.activeItems.count }
    var downloadCardItem: DownloadProgressItem?
    var isDownloadInteractionActive = false
    var onDownloadInteractionChanged: ((Bool) -> Void)?
    /// Lets the controller restore queue-owned notification timers when only the model payload is cleared.
    @ObservationIgnored var onNotificationsPayloadCleared: (() -> Void)?
    private var rawSystemEventWingWidth: CGFloat?
    var systemEventWingWidth: CGFloat? {
        get {
            if case .listeningMode = systemEvent {
                if let raw = rawSystemEventWingWidth {
                    return min(72, raw)
                }
                if hasHardwareNotch, restingSideClearance < 10_000 {
                    let available = restingSideClearance - 10
                    return available >= 44 ? min(72, available) : nil
                }
                return nil
            }
            return rawSystemEventWingWidth
        }
        set {
            rawSystemEventWingWidth = newValue
        }
    }
    var systemEventDetailsRevealed = false
    var activeTimer: NotchTimerState?
    var showTimerPresetBar: Bool = false
    var keepAwakeState: KeepAwakeState?
    var showKeepAwakePresetBar: Bool = false
    var showCountdownHints: Bool = true
    var activeCountdownHint: NotchCountdownHint?
    var audioRoutingSnapshot: AudioRoutingSnapshot = .empty
    var dropShelfItems: [NotchDropItem] = []
    var dropShelfIcons: [UUID: NSImage] = [:]
    var dropShelfThumbnailIDs: Set<UUID> = []
    var isDropTargeted: Bool = false
    var dropShelfStatusMessage: String?
    var canUndoDropShelfClear = false
    let dropShelfClearUndo = NotchDropShelfClearUndo()
    var showLyrics = false
    var showCollapsedLyrics = false
    var nowPlayingTrack: NowPlayingTrack?
    var nowPlayingArtwork: NSImage?
    var nowPlayingAccentColor: NSColor = NSColor(red: 0.98, green: 0.30, blue: 0.44, alpha: 1.0)
    var nowPlayingSkipDirection: Int = 1
    var nowPlayingLyrics: (id: MusicRecordingKey, lyrics: SongLyrics?)?
    var nowPlayingLyricsRevision: UInt64 = 0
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

    var hasKeepAwakeBadge: Bool {
        keepAwakeState != nil
    }

    var showsPrivacyDotOnRightEar: Bool {
        privacySensorSnapshot.hasAnyActive
    }

    var showsCapsLockOnRightEar: Bool {
        isCapsLockActive && !showsPrivacyDotOnRightEar
    }

    var showsFocusOnRightEar: Bool {
        focusState.isActive && !isCapsLockActive && !showsPrivacyDotOnRightEar && nowPlayingTrack?.isPlaying != true
    }

    var showsNowPlayingArtworkOnLeftEar: Bool {
        !hasScheduleBadge && !hasTimerBadge && !hasKeepAwakeBadge && nowPlayingTrack != nil
    }

    var showsNowPlayingSpectrumOnRightEar: Bool {
        guard !showsPrivacyDotOnRightEar, !showsCapsLockOnRightEar, let track = nowPlayingTrack else { return false }
        return track.isPlaying || !focusState.isActive
    }

    var hasCollapsedLyricContent: Bool {
        guard showCollapsedLyrics, let track = nowPlayingTrack else { return false }
        if track.liveLyric != nil { return true }
        if let loaded = nowPlayingLyrics, loaded.id == MusicRecordingKey(track), let lyrics = loaded.lyrics {
            if track.duration > 1.0, !lyrics.lines.isEmpty { return true }
            if lyrics.plain.contains(where: { !$0.isWhitespace }) { return true }
        }
        return holdCollapsedLyricChin
    }

    var hasActiveCountdownHint: Bool {
        showCountdownHints && activeCountdownHint != nil
    }

    var hasCollapsedChinContent: Bool {
        hasCollapsedLyricContent || hasActiveCountdownHint
    }

    var hasLeftEarContent: Bool {
        showsDownloadWings || hasScheduleBadge || hasTimerBadge || hasKeepAwakeBadge || showsNowPlayingArtworkOnLeftEar
    }

    var hasRightEarContent: Bool {
        showsDownloadWings || showsPrivacyDotOnRightEar || showsCapsLockOnRightEar || showsFocusOnRightEar || showsNowPlayingSpectrumOnRightEar
    }

    var showsDownloadWings: Bool {
        activeDownload != nil && !hasScheduleBadge && !hasTimerBadge && !hasKeepAwakeBadge && nowPlayingTrack == nil
            && !showsPrivacyDotOnRightEar && !showsCapsLockOnRightEar && !showsFocusOnRightEar
    }

    func restingLayout(isHovering: Bool) -> NotchRestingLayout {
        let isCompactMusicOnlyLeft = !hasScheduleBadge && !hasTimerBadge && !hasKeepAwakeBadge && showsNowPlayingArtworkOnLeftEar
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
        case .expanded, .dropShelf, .nowPlaying, .mirror: return 11
        case .airPodsShowcase: return airPodsShowcaseMorphing ? 10 : 11
        case .notificationStack, .downloadProgress: return 11
        case .schedulePeek, .usbConnection, .audioConnection, .weatherGreeting, .systemEvent: return 10
        case .focusHUD, .volumeHUD: return 8
        case .collapsed, .hoverPeek: return restingLayout(isHovering: phase == .hoverPeek).earRadius
        }
    }

    var powerLayout: NotchPowerLayout? {
        guard focusHUD?.motionKind.isPower == true else { return nil }
        return NotchPowerLayout(
            hasNotch: hasHardwareNotch, notchWidth: notchWidth, notchHeight: notchHeight,
            sideClearance: restingSideClearance, earRadius: currentEarRadius
        )
    }

    /// Logical island width in points for the current presentation phase.
    var currentWidth: CGFloat {
        let maxW = NotchIslandController.canvasWidth
        switch phase {
        case .expanded, .dropShelf:
            return NotchWidthTier.wide.width(forNotchWidth: notchWidth, maxWidth: maxW)
        case .mirror, .notificationStack, .downloadProgress:
            return NotchWidthTier.regular.width(forNotchWidth: notchWidth, maxWidth: maxW)
        case .nowPlaying:
            let regular = NotchWidthTier.regular.width(forNotchWidth: notchWidth, maxWidth: maxW)
            let preferred = NotchNowPlayingCardView.preferredWidth(
                notchWidth: notchWidth,
                hasHardwareNotch: hasHardwareNotch,
                earRadius: currentEarRadius,
                source: nowPlayingTrack?.source,
                language: language,
                maxWidth: maxW
            )
            return min(maxW, max(regular, preferred))
        case .volumeHUD:
            let regular = NotchWidthTier.regular.width(forNotchWidth: notchWidth, maxWidth: maxW)
            guard let volumeState else { return regular }
            let cutout = hasHardwareNotch ? notchWidth : 0
            let wing = max(
                NotchVolumeHUDStrip.preferredWingWidth(for: volumeState, language: language),
                NotchVolumeHUDStrip.minimumBarWingWidth
            )
            return min(maxW, max(regular, cutout + 2 * wing))
        case .schedulePeek:
            return NotchWidthTier.compact.width(forNotchWidth: notchWidth, maxWidth: maxW)
        case .focusHUD:
            if let powerLayout { return powerLayout.width }
            let compact = NotchWidthTier.compact.width(forNotchWidth: notchWidth, maxWidth: maxW)
            let needed = notchWidth + 2 * (focusHUD?.preferredWingWidth ?? 0)
            return min(maxW, max(compact, needed))
        case .usbConnection:
            let wing = (usbLayout?.usesWings == true ? usbLayout?.wing : nil) ?? currentEarRadius
            return notchWidth + 2 * wing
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
        let otpExtra: CGFloat = NotchOTPExtractor.extract(from: item.displayHeadline + "\n" + item.displayBody) != nil ? 25 : 0
        let body = item.displayBody
        if body.isEmpty {
            return 42 + otpExtra
        }
        var visualUnits: Double = 0
        for scalar in body.unicodeScalars {
            visualUnits += scalar.isASCII ? 1.0 : 1.8
        }
        return (visualUnits > 46 ? 62 : 47) + otpExtra
    }

    /// Logical island height in points for the current presentation phase.
    var currentHeight: CGFloat {
        switch phase {
        case .downloadProgress:
            return notchHeight + (downloadCardItem?.phase == .completed ? 74 : 112)
        case .expanded:
            // Top bar lives directly in the left/right ears flanking the hardware notch (zero wasted top void).
            let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
            let footerAndChrome: CGFloat = 58
            let calendarHeight: CGFloat = {
                guard showCalendarSection else { return 0 }
                if calendarAccess != .authorized {
                    return 46
                }
                // Day-strip header (28pt) + dividers/spacing (15pt) + card padding (20pt) + adaptive scrollable event list height.
                return 63 + expandedEventListHeight
            }()
            return topBarHeight + footerAndChrome + calendarHeight
        case .dropShelf:
            let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
            let bodyHeight: CGFloat = dropShelfItems.isEmpty ? 104 : 138
            return topBarHeight + bodyHeight
        case .nowPlaying:
            let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
            let bodyHeight: CGFloat = (nowPlayingTrack?.duration ?? 0) > 1.0 ? 132 : 110
            return topBarHeight + bodyHeight + (showLyrics ? 83 : 0)
        case .mirror:
            let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
            return topBarHeight + 8 + NotchMirrorView.previewHeight + 12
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
            let baseDetailsHeight: CGFloat = usbLayout?.usesWings == true ? 34 : 62
            let secondaryRowHeight: CGFloat = if usbNotice?.usage != nil {
                24
            } else if usbNotice?.kind == .unsafeRemoval {
                18
            } else {
                0
            }
            return notchHeight + baseDetailsHeight + secondaryRowHeight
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
                return notchHeight + (airPodsShowcaseHandoffNotice?.battery?.hasEarReadings == true
                    ? NotchAudioConnectionCard.crowdedEarDetailsHeight
                    : NotchAudioConnectionCard.crowdedCompactDetailsHeight)
            }
            let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
            return topBarHeight + NotchAirPodsShowcaseCard.bodyHeight
        case .weatherGreeting:
            if weatherWingWidth != nil { return notchHeight + NotchWeatherGreetingCard.wideDetailsHeight }
            return notchHeight + NotchWeatherGreetingCard.crowdedDetailsHeight
        case .systemEvent:
            if systemEventWingWidth != nil { return notchHeight + NotchSystemEventCard.wideDetailsHeight(for: systemEvent) }
            return notchHeight + NotchSystemEventCard.crowdedDetailsHeight
        case .volumeHUD:
            return max(notchHeight + 4, 38)
        case .schedulePeek:
            let topPad: CGFloat = hasHardwareNotch ? max(notchHeight + 2, 34) : 10
            return topPad + 50
        case .focusHUD:
            return powerLayout?.height ?? max(notchHeight + 4, 38)
        case .collapsed, .hoverPeek:
            let isHovering = phase == .hoverPeek
            let chinHeight: CGFloat = hasCollapsedChinContent ? 24 : 0
            let hoverBreath: CGFloat = isHovering ? (hasCollapsedChinContent ? 4 : 7) : 0
            return notchHeight + chinHeight + hoverBreath
        }
    }

    // MARK: - Unified Transient Payload Reset

    struct TransientPayloadMask: OptionSet {
        let rawValue: UInt16
        static let usb = Self(rawValue: 1 << 0)
        static let audio = Self(rawValue: 1 << 1)
        static let airPodsShowcase = Self(rawValue: 1 << 2)
        static let weather = Self(rawValue: 1 << 3)
        static let volume = Self(rawValue: 1 << 4)
        static let systemEvent = Self(rawValue: 1 << 5)
        static let focusHUD = Self(rawValue: 1 << 6)
        static let schedulePeek = Self(rawValue: 1 << 7)
        static let notifications = Self(rawValue: 1 << 8)
        static let expandedControls = Self(rawValue: 1 << 9)
        static let download = Self(rawValue: 1 << 10)

        static let allTransients: Self = [
            .usb, .audio, .airPodsShowcase, .weather, .volume,
            .systemEvent, .focusHUD, .schedulePeek, .notifications, .download
        ]
    }

    func clearAirPodsShowcase(preserveTargetGeometry: Bool = false) {
        airPodsShowcase = nil
        airPodsShowcaseStage = .idle
        if !preserveTargetGeometry {
            airPodsShowcaseConnecting = false
            airPodsShowcaseTargetWingWidth = nil
            airPodsShowcaseHandoffNotice = nil
        }
    }

    func clearTransientPayloads(
        _ mask: TransientPayloadMask = .allTransients,
        preserving: TransientPayloadMask = [],
        resetAuxiliaryLayout: Bool = false,
        resetDayOffset: Bool = false
    ) {
        let effective = mask.subtracting(preserving)
        if effective.contains(.notifications) {
            visibleNotifications = []
            notificationOverflowCount = 0
            isNotificationStackHovered = false
            onNotificationsPayloadCleared?()
        }
        if effective.contains(.usb) {
            usbNotice = nil
        }
        if effective.contains(.audio) {
            audioNotice = nil
            audioCardSessionID = nil
            audioInitialPose = nil
            audioPlacementSteps = []
            audioSeamlessFromShowcase = false
        }
        if effective.contains(.airPodsShowcase) {
            clearAirPodsShowcase()
        }
        if effective.contains(.weather) {
            weatherNotice = nil
            if resetAuxiliaryLayout {
                weatherWingWidth = nil
                weatherDetailsRevealed = false
            }
        }
        if effective.contains(.volume) {
            volumeState = nil
            if resetAuxiliaryLayout {
                volumeBoundaryImpulse = 0
            }
        }
        if effective.contains(.systemEvent) {
            systemEvent = nil
            if resetAuxiliaryLayout {
                systemEventWingWidth = nil
                systemEventDetailsRevealed = false
            }
        }
        if effective.contains(.focusHUD) {
            focusHUD = nil
        }
        if effective.contains(.download) {
            downloadCardItem = nil
            isDownloadInteractionActive = false
        }
        if effective.contains(.schedulePeek) {
            previewEvent = nil
            isPersistentSchedulePeek = false
        }
        if effective.contains(.expandedControls) {
            showTimerPresetBar = false
            showKeepAwakePresetBar = false
        }
        if resetDayOffset {
            selectedDayOffset = 0
        }
    }

    func clearDropShelfPresentation() {
        dropShelfItems = []
        dropShelfIcons.removeAll(keepingCapacity: false)
        dropShelfThumbnailIDs.removeAll(keepingCapacity: false)
        isDropTargeted = false
        dropShelfStatusMessage = nil
    }

    func clearNowPlayingPresentation(resetAccentColor: Bool = false) {
        nowPlayingTrack = nil
        nowPlayingArtwork = nil
        setNowPlayingLyrics(nil)
        nowPlayingLyricsFailed = false
        if resetAccentColor {
            nowPlayingAccentColor = NSColor(red: 0.98, green: 0.30, blue: 0.44, alpha: 1.0)
        }
    }

    func setNowPlayingLyrics(
        _ value: (id: MusicRecordingKey, lyrics: SongLyrics?)?,
        forceRevision: Bool = false
    ) {
        let changed: Bool
        switch (nowPlayingLyrics, value) {
        case (nil, nil): changed = false
        case let (current?, next?): changed = current.id != next.id || current.lyrics != next.lyrics
        default: changed = true
        }
        guard changed || forceRevision else { return }
        nowPlayingLyrics = value
        nowPlayingLyricsRevision &+= 1
    }
}

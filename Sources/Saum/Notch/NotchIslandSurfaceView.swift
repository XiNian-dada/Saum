import AppKit
import SwiftUI
import SaumCore

// MARK: - Minimalist Notch Island SwiftUI Surface

struct NotchIslandSurfaceView: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.displayScale) var displayScale
    @Namespace var dayPillNamespace
    @Namespace var nowPlayingNamespace
    @State private var completionSheenProgress: CGFloat = 0
    @State private var liquidBottomRadius: CGFloat?
    let previewMusic: Bool
    let appState: AppState
    let model: NotchIslandModel
    var reduceMotionOverride: Bool? = nil
    var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }
    var onTapNotch: () -> Void = {}
    var onOpenMainPopover: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    var onTriggerMenuBarShelf: () -> Void = {}
    var onRequestCalendarAccess: () -> Void = {}
    var onDismissSchedulePeek: () -> Void = {}
    var onSelectDayOffset: (Int) -> Void = { _ in }
    var onOpenNotification: (NotchNotificationItem) -> Void = { _ in }
    var onDismissNotification: (String) -> Void = { _ in }
    var onDismissAllNotifications: () -> Void = {}
    var onCycleNotifications: () -> Void = {}
    var onStartTimer: (TimeInterval, Bool) -> Void = { _, _ in }
    var onExtendTimer: (TimeInterval) -> Void = { _ in }
    var onToggleTimerPause: () -> Void = {}
    var onCancelTimer: () -> Void = {}
    var onToggleTimerPresets: () -> Void = {}
    var onStartKeepAwakeTimed: (TimeInterval) -> Void = { _ in }
    var onStartKeepAwakeIndefinite: () -> Void = {}
    var onStopKeepAwake: () -> Void = {}
    var onToggleKeepAwakePresets: () -> Void = {}
    var onOpenDropShelf: () -> Void = {}
    var onCaptureScreenshot: () -> Void = {}
    var onStartCleaningMode: () -> Void = {}
    var onPasteDropShelf: () -> Void = {}
    var onRevealDropItem: (NotchDropItem) -> Void = { _ in }
    var onRemoveDropItem: (UUID) -> Void = { _ in }
    var onClearDropShelf: () -> Void = {}
    var onUndoClearDropShelf: () -> Void = {}
    var onAddDropShelfFiles: () -> Void = {}
    var onAirDropShelf: () -> Void = {}
    var onExportDropShelfGIF: (NotchDropItem) -> Void = { _ in }
    var isBenchMode: Bool = false
    var mirrorController: NotchMirrorSessionController? = nil
    var audioOutputDevicesProvider: () -> [AudioOutputDeviceInfo] = { [] }
    var onSelectAudioOutputDevice: (UInt32) -> Void = { _ in }
    var onAudioOutputMenuPresentationChanged: (Bool) -> Void = { _ in }
    var onToggleMicMute: () -> Void = {}
    var onOpenMirror: () -> Void = {}
    var onOpenNowPlaying: () -> Void = {}
    var onToggleNowPlayingPlayPause: () -> Void = {}
    var onPreviousNowPlayingTrack: () -> Void = {}
    var onNextNowPlayingTrack: () -> Void = {}
    var onSeekNowPlaying: (Double) -> Void = { _ in }
    var onToggleNowPlayingLyrics: () -> Void = {}
    var onOpenNowPlayingApp: () -> Void = {}
    var onOpenAgendaFromMusic: () -> Void = {}
    var onConnectAirPodsShowcase: () -> Void = {}
    var onDismissAirPodsShowcase: () -> Void = {}
    var onAirPodsShowcaseFrontAligned: () -> Void = {}
    var onActivateProcessApp: (Int32) -> Void = { _ in }
    var onRevealDownload: (DownloadProgressItem) -> Void = { _ in }
    var onOpenDownloadFolder: (DownloadProgressItem) -> Void = { _ in }
    var onOpenDownload: () -> Void = {}
    var onCollapse: () -> Void = {}

    var earRadius: CGFloat { model.currentEarRadius }

    var bottomRadius: CGFloat {
        switch model.phase {
        case .expanded, .dropShelf, .nowPlaying, .mirror: return 24
        case .airPodsShowcase: return model.airPodsShowcaseMorphing ? 17 : 24
        case .notificationStack, .downloadProgress: return 20
        case .schedulePeek, .usbConnection, .audioConnection, .weatherGreeting, .systemEvent: return 17
        case .hoverPeek:
            if model.hasCollapsedChinContent { return 15 }
            if model.restingLayout(isHovering: true).hidesEarBadges { return 14 }
            let hoverBand = model.notchHeight + 7
            if model.hasScheduleBadge || model.hasTimerBadge || model.hasKeepAwakeBadge { return min(19.5, hoverBand * 0.5) }
            return model.showsNowPlayingArtworkOnLeftEar ? min(16.5, hoverBand * 0.5) : 14
        case .focusHUD, .volumeHUD: return 14
        case .collapsed:
            if model.hasCollapsedChinContent { return 14 }
            if model.restingLayout(isHovering: false).hidesEarBadges { return 11 }
            // True Apple concentric outer radius: matches inner circular ring (r=9 + inset=7 => 16)
            // or rounded album cover squircle (r=7 + inset=6 => 13).
            if model.hasScheduleBadge || model.hasTimerBadge || model.hasKeepAwakeBadge { return min(15.5, model.notchHeight * 0.5) }
            if model.showsNowPlayingArtworkOnLeftEar { return 13 }
            return 11
        }
    }
    var elevation: NotchElevation {
        switch model.phase {
        case .collapsed:
            return model.hasCollapsedChinContent ? .resting : .flush
        case .hoverPeek, .focusHUD, .volumeHUD, .usbConnection, .audioConnection, .weatherGreeting, .systemEvent:
            return .peek
        case .schedulePeek, .notificationStack, .downloadProgress:
            return .card
        case .expanded, .dropShelf, .nowPlaying, .mirror, .airPodsShowcase:
            return .sheet
        }
    }
    var semanticAmbientTint: Color? {
        switch model.phase {
        case .nowPlaying:
            return Color(nsColor: model.nowPlayingAccentColor)
        case .downloadProgress:
            return model.downloadCardItem?.phase == .completed ? SaumPalette.normal : nil
        case .usbConnection:
            guard let device = model.usbNotice else { return nil }
            switch device.kind {
            case .volumeReady: return SaumPalette.normal
            case .unsafeRemoval: return SaumPalette.warning
            case .displayConnected: return SaumPalette.info
            case .accessory where device.category.isAppleMobileDevice: return SaumPalette.info
            default: return nil
            }
        case .systemEvent:
            guard let event = model.systemEvent else { return nil }
            switch event {
            case .battery(let notice):
                switch notice.kind {
                case .chargeLimitReached, .fullyCharged: return SaumPalette.normal
                case .low20: return SaumPalette.warning
                case .critical10: return SaumPalette.critical
                }
            case .privacy(let notice):
                switch notice.kind {
                case .camera: return SaumPalette.cameraInUse
                case .microphone: return SaumPalette.microphoneInUse
                case .screenRecording: return SaumPalette.screenRecordingInUse
                }
            case .network(let notice):
                switch notice.kind {
                case .connectedHotspot, .restoredOnline: return SaumPalette.normal
                case .wentOffline: return SaumPalette.warning
                }
            case .bluetooth(let notice):
                switch notice.event {
                case .lowBattery: return SaumPalette.warning
                case .connected: return SaumPalette.info
                case .disconnected: return nil
                }
            case .timerComplete(_, _, let isBreak):
                return isBreak ? SaumPalette.normal : SaumPalette.warning
            case .processExited:
                return SaumPalette.normal
            case .keepAwakeReleased(let notice):
                switch notice.reason {
                case .lowBattery: return SaumPalette.warning
                case .processExited: return SaumPalette.normal
                case .manual, .timedCompleted: return Color(red: 0.96, green: 0.78, blue: 0.44)
                }
            case .listeningMode(let notice):
                switch notice.mode {
                case .noiseCancellation: return SaumPalette.info
                case .transparency: return Color(red: 0.34, green: 0.80, blue: 0.98)
                case .adaptive: return Color(red: 0.56, green: 0.62, blue: 1.0)
                case .off: return nil
                }
            }
        case .weatherGreeting:
            guard let notice = model.weatherNotice else { return nil }
            switch notice.tone {
            case .pleasant, .hot: return Color(red: 1.0, green: 0.78, blue: 0.28)
            case .rain, .cold: return Color(red: 0.42, green: 0.76, blue: 1.0)
            case .swing, .calm: return nil
            }
        case .schedulePeek:
            return model.previewEvent.map { Color(red: $0.colorRed, green: $0.colorGreen, blue: $0.colorBlue) }
        case .notificationStack:
            guard !model.notificationPrivacyMode,
                  let severity = model.visibleNotifications.first?.item.severity else { return nil }
            switch severity {
            case .critical: return SaumPalette.critical
            case .warning: return SaumPalette.warning
            case .healthy: return nil
            }
        case .collapsed, .hoverPeek, .focusHUD, .volumeHUD, .expanded, .dropShelf, .mirror, .airPodsShowcase, .audioConnection:
            return nil
        }
    }
    var completionEventID: String? {
        switch model.phase {
        case .downloadProgress:
            guard let item = model.downloadCardItem, item.phase == .completed else { return nil }
            return "download-complete-\(item.id)"
        case .usbConnection:
            guard let device = model.usbNotice, device.kind == .volumeReady else { return nil }
            return "usb-ready-\(device.id)"
        case .systemEvent:
            guard case .battery(let notice) = model.systemEvent else { return nil }
            switch notice.kind {
            case .chargeLimitReached, .fullyCharged: return "battery-done-\(notice.id.uuidString)"
            case .low20, .critical10: return nil
            }
        case .audioConnection:
            guard let sessionID = model.audioCardSessionID, !model.audioSeamlessFromShowcase else { return nil }
            return "audio-ready-\(sessionID)"
        default:
            return nil
        }
    }
    func topAnchorTransition(offsetY: CGFloat) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .notchMorph(offsetY: offsetY, scale: 0.97, blurRadius: 3)
    }

    private var interactiveTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.95, anchor: .top)),
            removal: .opacity.animation(SaumMotion.Notch.exit)
        )
    }

    var body: some View {
        let effectiveBottomRadius = reduceMotion ? bottomRadius : (liquidBottomRadius ?? bottomRadius)
        let shape = NotchPeninsulaShape(topEarRadius: earRadius, bottomCornerRadius: effectiveBottomRadius)
        let width = model.currentWidth
        let height = model.currentHeight
        let _ = (model.audioDetailsRevealed, model.audioWingWidth, model.audioCardSessionID)
        let rubberStretch: CGFloat = reduceMotion ? 0 : model.rubberBandStretch
        let renderedHeight = height + rubberStretch
        let ambientTint = semanticAmbientTint

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                shape
                    .fill(Color.black)
                    .overlay {
                        if let ambientTint {
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .clear, location: SaumEdgeLight.semanticWashStartY),
                                    .init(color: ambientTint.opacity(SaumEdgeLight.semanticWashOpacity), location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .allowsHitTesting(false)
                        }
                    }
                    .overlay(
                        shape
                            .stroke(
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear, location: 0.0),
                                        .init(color: .clear, location: 0.18),
                                        .init(color: .white.opacity(elevation.rimOpacity * 0.42), location: 0.58),
                                        .init(color: .white.opacity(elevation.rimOpacity), location: 1.0)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.0
                            )
                            .allowsHitTesting(false)
                    )
                    .overlay {
                        if let ambientTint {
                            shape
                                .stroke(
                                    LinearGradient(
                                        stops: [
                                            .init(color: .clear, location: 0.0),
                                            .init(color: .clear, location: 0.62),
                                            .init(color: ambientTint.opacity(SaumEdgeLight.semanticRimOpacity), location: 1.0)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 1.0
                                )
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        if !reduceMotion && completionEventID != nil {
                            SaumSpecularSheen(progress: completionSheenProgress, peakOpacity: SaumEdgeLight.cardSheenOpacity, bandWidthFraction: 0.32)
                        }
                    }
                    // SwiftUI can reorder a departing sibling behind equal-z content during removal.
                    .zIndex(-1)

                switch model.phase {
                case .collapsed, .hoverPeek:
                    collapsedAndHoverContent
                        .transition(.opacity)
                case .focusHUD:
                    if let hud = model.focusHUD {
                        focusHUDStrip(hud)
                            .id(hud.motionKind.isPower ? nil : hud.id)
                            .transition(hud.motionKind.isPower ? .opacity : .opacity.animation(SaumMotion.Notch.reducedFade))
                    }
                case .usbConnection:
                    if let device = model.usbNotice {
                        usbConnectionCard(device)
                            .frame(height: height, alignment: .top)
                            .id(device.id)
                            .transition(topAnchorTransition(offsetY: 4))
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
                            seamlessFromShowcase: model.audioSeamlessFromShowcase,
                            reduceMotion: audioReduceMotion
                        )
                        .frame(height: height, alignment: .top)
                        .id(model.audioCardSessionID ?? notice.id)
                        .transition(model.audioSeamlessFromShowcase
                            ? .asymmetric(insertion: .identity, removal: .opacity)
                            : (audioReduceMotion ? .opacity : .notchMorph(offsetY: 3, scale: 0.96, blurRadius: 3)))
                    }
                case .airPodsShowcase:
                    if let showcase = model.airPodsShowcase {
                        NotchAirPodsShowcaseCard(
                            packet: showcase.packet,
                            displayName: showcase.displayName ?? appState.t("notch.audio.airpods"),
                            isPairedToThisMac: showcase.isPairedToThisMac,
                            handoffStage: model.airPodsShowcaseStage,
                            isConnecting: model.airPodsShowcaseConnecting,
                            handoffNotice: model.airPodsShowcaseHandoffNotice,
                            useCustomAssets: appState.prefs.notchAirPodsUseCustomAssets,
                            language: appState.language,
                            notchWidth: model.notchWidth,
                            notchHeight: model.notchHeight,
                            earRadius: earRadius,
                            targetWingWidth: model.airPodsShowcaseTargetWingWidth,
                            reduceMotion: reduceMotion,
                            onConnect: onConnectAirPodsShowcase,
                            onDismiss: onDismissAirPodsShowcase,
                            onFrontAlignedForHandoff: onAirPodsShowcaseFrontAligned
                        )
                        .frame(height: height, alignment: .top)
                        .transition((reduceMotion || model.airPodsShowcaseMorphing) ? .opacity : .opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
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
                        .transition(.opacity)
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
                            defaultFocusMinutes: appState.prefs.primaryFocusTimerMinutes,
                            onStartTimer: { duration, isBreak in onStartTimer(duration, isBreak) },
                            onActivateProcessApp: onActivateProcessApp,
                            onDismiss: onCollapse
                        )
                        .frame(height: height, alignment: .top)
                        .id(event.presentationID)
                        .transition(reduceMotion ? .opacity : .notchMorph(offsetY: 4, scale: 0.96, blurRadius: 4))
                    }
                case .schedulePeek:
                    if let event = model.previewEvent {
                        subNotchSchedulePeek(event)
                            .transition(topAnchorTransition(offsetY: 4))
                    }
                case .notificationStack:
                    notificationStackContent
                        .transition(topAnchorTransition(offsetY: 4))
                case .dropShelf:
                    NotchDropShelfContentView(
                        items: model.dropShelfItems,
                        iconsByID: model.dropShelfIcons,
                        thumbnailIDs: model.dropShelfThumbnailIDs,
                        isDropTargeted: model.isDropTargeted,
                        statusMessage: model.dropShelfStatusMessage,
                        language: appState.language,
                        notchWidth: model.notchWidth,
                        notchHeight: model.notchHeight,
                        hasHardwareNotch: model.hasHardwareNotch,
                        earRadius: earRadius,
                        reduceMotion: reduceMotion,
                        onPasteFromClipboard: onPasteDropShelf,
                        onRevealItem: onRevealDropItem,
                        onRemoveItem: onRemoveDropItem,
                        onClearAll: onClearDropShelf,
                        onAirDropAll: onAirDropShelf,
                        onCollapse: onCollapse,
                        canUndoClear: model.canUndoDropShelfClear,
                        onUndoClear: onUndoClearDropShelf,
                        onAddFiles: onAddDropShelfFiles,
                        onExportGIF: onExportDropShelfGIF,
                        isBenchMode: isBenchMode
                    )
                    .offset(y: rubberStretch * 0.35)
                    .transition(interactiveTransition)
                case .nowPlaying:
                    if let track = model.nowPlayingTrack {
                        let activeOutputSymbol = model.audioRoutingSnapshot.outputDevices
                            .first(where: \.isDefault)?.symbolName ?? "airplayaudio"
                        NotchNowPlayingCardView(
                            track: track,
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
                            matchedNamespace: reduceMotion ? nil : nowPlayingNamespace,
                            isBenchMode: previewMusic || isBenchMode,
                            activeAudioOutputSymbol: activeOutputSymbol,
                            audioOutputDevicesProvider: audioOutputDevicesProvider,
                            onSelectAudioOutputDevice: onSelectAudioOutputDevice,
                            onAudioOutputMenuPresentationChanged: onAudioOutputMenuPresentationChanged,
                            onTogglePlayPause: onToggleNowPlayingPlayPause,
                            onPreviousTrack: onPreviousNowPlayingTrack,
                            onNextTrack: onNextNowPlayingTrack,
                            onSeek: onSeekNowPlaying,
                            onToggleLyrics: onToggleNowPlayingLyrics,
                            onOpenPlayer: onOpenNowPlayingApp,
                            onOpenAgenda: onOpenAgendaFromMusic,
                            onCollapse: onCollapse
                        )
                        .frame(width: width, height: height, alignment: .topLeading)
                        .offset(y: rubberStretch * 0.35)
                        .clipped()
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    }
                case .downloadProgress:
                    if let item = model.downloadCardItem {
                        NotchDownloadCardView(item: item, activeItems: model.downloadSelection.activeItems,
                            allowsFileAccess: !previewMusic && !isBenchMode && !appState.suppressPreferencesPersistence, reduceMotion: reduceMotion,
                            language: appState.language, earRadius: earRadius, notchHeight: model.notchHeight,
                            onReveal: {
                                guard model.phase == .downloadProgress, model.downloadCardItem == item else { return }
                                onRevealDownload(item)
                            }, onOpenFolder: { onOpenDownloadFolder(item) },
                            onSelect: { picked in
                                guard model.phase == .downloadProgress,
                                      model.downloadSelection.activeItems.contains(where: { $0.id == picked.id && $0.startedAt == picked.startedAt }),
                                      let selected = model.downloadSelection.select(id: picked.id) else { return }
                                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.2)) { model.downloadCardItem = selected }
                            },
                            fileURL: {
                                guard model.phase == .downloadProgress, model.downloadCardItem == item else { return nil }
                                return DownloadFileAccess.completedFileURL(for: item,
                                    allowsFileAccess: !previewMusic && !isBenchMode && !appState.suppressPreferencesPersistence,
                                    fileExists: { FileManager.default.fileExists(atPath: $0.path) })
                            }, onInteractionChanged: { model.onDownloadInteractionChanged?($0) }, onCollapse: onCollapse)
                            .transition(interactiveTransition)
                    }
                case .mirror:
                    if let mirrorController {
                        NotchMirrorView(
                            controller: mirrorController,
                            language: appState.language,
                            notchWidth: model.notchWidth,
                            notchHeight: model.notchHeight,
                            hasHardwareNotch: model.hasHardwareNotch,
                            earRadius: earRadius,
                            reduceMotion: reduceMotion,
                            isBenchMode: previewMusic || isBenchMode,
                            onOpenAgenda: onOpenAgendaFromMusic,
                            onCollapse: onCollapse
                        )
                        .transition(interactiveTransition)
                    }
                case .expanded:
                    expandedContent
                        .frame(width: width, height: height, alignment: .topLeading)
                        .offset(y: rubberStretch * 0.35)
                        .clipped()
                        .transition(interactiveTransition)
                }
            }
            .frame(width: width, height: renderedHeight)
            .overlay(alignment: .topLeading) { musicArtwork }
            .coordinateSpace(name: "notch.surface")
            .clipShape(shape)
            .shadow(color: .black.opacity(elevation.shadowOpacity), radius: elevation.shadowRadius, x: 0, y: elevation.shadowY)
            .onChange(of: completionEventID) { _, newValue in
                completionSheenProgress = 0
                guard newValue != nil, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: SaumEdgeLight.cardSweepDuration).delay(SaumChoreography.completionSheenDelay)) {
                    completionSheenProgress = 1.0
                }
            }
            .onAppear { liquidBottomRadius = bottomRadius }
            .onChange(of: bottomRadius) { oldValue, newValue in
                if reduceMotion {
                    liquidBottomRadius = newValue
                } else if newValue > oldValue {
                    withAnimation(SaumMotion.Notch.cornerLag) {
                        liquidBottomRadius = newValue
                    }
                } else {
                    withAnimation(SaumMotion.Notch.collapse) {
                        liquidBottomRadius = newValue
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                switch model.phase {
                case .collapsed, .hoverPeek, .focusHUD, .volumeHUD:
                    onTapNotch()
                case .weatherGreeting:
                    onCollapse()
                case .systemEvent:
                    if case .timerComplete = model.systemEvent { break }
                    if case .processExited(let notice) = model.systemEvent {
                        if let pid = notice.appToActivatePID {
                            onActivateProcessApp(pid)
                        } else {
                            onCollapse()
                        }
                        break
                    }
                    if case .keepAwakeReleased(let notice) = model.systemEvent,
                       case .processExited(_, _, let appPID, _) = notice.reason {
                        if let appPID {
                            onActivateProcessApp(appPID)
                        } else {
                            onCollapse()
                        }
                        break
                    }
                    onCollapse()
                case .downloadProgress, .schedulePeek, .notificationStack, .expanded, .dropShelf, .nowPlaying, .mirror, .usbConnection, .audioConnection, .airPodsShowcase:
                    break
                }
            }
            .offset(x: model.currentHorizontalOffset)
            Spacer(minLength: 0)
        }
        .frame(width: NotchIslandController.canvasWidth, height: NotchIslandController.canvasHeight, alignment: .top)
        .environment(\.colorScheme, .dark)
    }

    func usbConnectionCard(_ device: USBConnectionNotice) -> some View {
        let title = device.name.isEmpty ? appState.t(device.kind == .storageConnected ? "notch.usb.storage" : "notch.usb.unnamed") : device.name
        let status: String = switch device.kind {
        case .accessory, .storageConnected, .displayConnected: appState.t("notch.usb.state.connected")
        case .volumeReady: appState.t("notch.usb.state.ready")
        case .disconnected, .displayDisconnected: appState.t("notch.usb.state.disconnected")
        case .ejected: appState.t("notch.usb.state.ejected")
        case .unsafeRemoval: appState.t("notch.usb.state.unsafe")
        }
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
                case .unsafeRemoval: SaumPalette.warning
                case .displayConnected: SaumPalette.info
                case .accessory where isAppleMobileConnected: SaumPalette.info
                case .ejected: .white.opacity(0.84)
                default: .secondary
                }
                Image(systemName: symbol)
                    .foregroundStyle(indicatorTint)
                    .symbolEffect(.bounce.up, options: .nonRepeating, value: !reduceMotion && device.kind == .ejected)
                    .symbolEffect(.bounce, options: .nonRepeating, value: !reduceMotion && (device.kind == .displayConnected || isAppleMobileConnected))
            }
        }
        .font(NotchType.headline)
        let captionTint: Color = switch device.kind {
        case .unsafeRemoval: SaumPalette.warning
        case .volumeReady: .white.opacity(0.88)
        case .displayConnected: .white.opacity(0.84)
        case .accessory where device.category.isAppleMobileDevice: .white.opacity(0.84)
        case .ejected: .white.opacity(0.76)
        default: .secondary
        }
        let statusTransition: AnyTransition = reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 3)).animation(SaumMotion.Notch.content.delay(SaumChoreography.wingDelay)),
            removal: .opacity.animation(SaumMotion.Notch.exit)
        )
        let reservesStorageWidth = device.kind == .storageConnected || device.kind == .volumeReady
        let caption = ZStack(alignment: .leading) {
            if reservesStorageWidth {
                // Reserve both localized widths so the confirmation stays anchored as the word changes.
                Text(appState.t("notch.usb.state.connected")).hidden()
                Text(appState.t("notch.usb.state.ready")).hidden()
            }
            Text(status)
                .id(status)
                .transition(statusTransition)
        }
        .font(NotchType.caption)
        .foregroundStyle(captionTint)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        let nameTransition: AnyTransition = reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 3)).animation(SaumMotion.Notch.content.delay(SaumChoreography.wingDelay)),
            removal: .opacity.animation(SaumMotion.Notch.exit)
        )
        let name = Text(title)
            .font(NotchType.headline(for: appState.language))
            .lineLimit(1)
            .truncationMode(.middle)
            .id(title)
            .transition(nameTransition)
        let usage = device.usage.map { usage in
            let locale = Locale(identifier: L10n.resolvedLanguageCode(for: appState.language))
            let format = ByteCountFormatStyle(style: .file, locale: locale)
            return appState.f("notch.usb.usage", usage.used.formatted(format), usage.total.formatted(format))
        }
        let detail = VStack(spacing: 4) {
            ZStack { name }.frame(maxWidth: .infinity, minHeight: 17, alignment: .center)
            if let usage, let fraction = device.usage?.fraction {
                NotchUSBUsageMeter(text: usage, fraction: fraction)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .offset(y: 4))
                                .animation(SaumMotion.Notch.content.delay(SaumChoreography.contentDelay))
                    )
            } else if device.kind == .unsafeRemoval {
                Text(appState.t("notch.usb.eject_first"))
                    .font(NotchType.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -2)))
            }
        }
        let isClickable = (device.kind == .volumeReady && !previewMusic)
        return VStack(spacing: 0) {
            if let layout = model.usbLayout, layout.usesWings {
                let usableWing = max(0, layout.wing - earRadius)
                let badgeStrings = reservesStorageWidth ? [status, appState.t("notch.usb.state.connected"), appState.t("notch.usb.state.ready")] : [status]
                let maxCaptionWidth = badgeStrings.map { ($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]).width }.max() ?? 0
                let showsWingCaption = usableWing >= (16 + 4.5 + maxCaptionWidth * 0.85 + 8)
                HStack(spacing: 0) {
                    glyph
                        .frame(width: 42, height: device.category.isAppleMobileDevice ? 24 : 22)
                        .scaleEffect(min(1, max(0.55, (usableWing - 10) / 42)))
                        .frame(width: usableWing)
                    Color.clear.frame(width: model.notchWidth)
                    if showsWingCaption {
                        HStack(spacing: 4.5) {
                            indicator
                            caption
                        }
                        .padding(.horizontal, 4)
                        .frame(width: usableWing)
                    } else {
                        indicator
                            .frame(width: usableWing)
                    }
                }
                .padding(.horizontal, earRadius)
                .frame(height: model.notchHeight)
                detail
                    .padding(.horizontal, earRadius + 14)
                    .padding(.top, 5)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                VStack(spacing: 4) {
                    HStack(spacing: 5) {
                        glyph
                        indicator
                        caption
                    }
                    detail
                }
                .padding(.horizontal, earRadius + 12)
                .padding(.top, model.notchHeight + 4)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .foregroundStyle(.white)
        .contentShape(Rectangle())
        .onTapGesture {
            guard isClickable, let url = device.volumeURL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text([status, usage, device.kind == .unsafeRemoval ? appState.t("notch.usb.eject_first") : nil]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(isClickable ? .isButton : [])
        .accessibilityAction {
            guard isClickable, let url = device.volumeURL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}

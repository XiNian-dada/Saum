import AppKit
import SwiftUI
import SaumCore

/// Architecture: Renders one island shell and routes phase-specific payloads to focused child views.
/// Geometry invariant: The shape is built from the current earRadius and bottomRadius before child content renders.
/// Lifecycle invariant: Payload clearing and geometry changes stay in the same animation transaction.
/// Troubleshooting: Inspect phase, effective radius, and surface coordinate space before changing child layout.

// MARK: - Minimalist Notch Island SwiftUI Surface

struct NotchIslandSurfaceView: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.displayScale) var displayScale
    @Namespace var dayPillNamespace
    @Namespace var nowPlayingNamespace
    @State private var completionSheenProgress: CGFloat = 0
    @State private var liquidBottomRadius: CGFloat?
    let configuration: NotchSurfaceConfiguration
    let services: NotchSurfaceServices
    let actions: NotchSurfaceActions
    let appState: AppState
    let model: NotchIslandModel
    var previewMusic: Bool { configuration.previewMusic }
    var isBenchMode: Bool { configuration.isBenchMode }
    var reduceMotionOverride: Bool? { configuration.reduceMotionOverride }
    var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }
    var mirrorController: NotchMirrorSessionController? { services.mirrorController }
    var audioOutputDevicesProvider: () -> [AudioOutputDeviceInfo] { services.audioOutputDevicesProvider }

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
                        NotchUSBConnectionCardView(
                            device: device,
                            appState: appState,
                            model: model,
                            reduceMotion: reduceMotion,
                            previewMusic: previewMusic,
                            earRadius: earRadius
                        )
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
                            onConnect: actions.handler(.connectAirPodsShowcase),
                            onDismiss: actions.handler(.dismissAirPodsShowcase),
                            onFrontAlignedForHandoff: actions.handler(.airPodsShowcaseFrontAligned)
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
                            onStartTimer: { duration, isBreak in actions.send(.startTimer(duration, isBreak)) },
                            onActivateProcessApp: { actions.send(.activateProcessApp($0)) },
                            onDismiss: actions.handler(.collapse)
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
                        onPasteFromClipboard: actions.handler(.pasteDropShelf),
                        onRevealItem: { actions.send(.revealDropItem($0)) },
                        onRemoveItem: { actions.send(.removeDropItem($0)) },
                        onClearAll: actions.handler(.clearDropShelf),
                        onAirDropAll: actions.handler(.airDropShelf),
                        onCollapse: actions.handler(.collapse),
                        canUndoClear: model.canUndoDropShelfClear,
                        onUndoClear: actions.handler(.undoClearDropShelf),
                        onAddFiles: actions.handler(.addDropShelfFiles),
                        onExportGIF: { actions.send(.exportDropShelfGIF($0)) },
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
                            onSelectAudioOutputDevice: { actions.send(.selectAudioOutputDevice($0)) },
                            onAudioOutputMenuPresentationChanged: { actions.send(.audioOutputMenuPresentationChanged($0)) },
                            onTogglePlayPause: actions.handler(.toggleNowPlayingPlayPause),
                            onPreviousTrack: actions.handler(.previousNowPlayingTrack),
                            onNextTrack: actions.handler(.nextNowPlayingTrack),
                            onSeek: { actions.send(.seekNowPlaying($0)) },
                            onToggleLyrics: actions.handler(.toggleNowPlayingLyrics),
                            onOpenPlayer: actions.handler(.openNowPlayingApp),
                            onOpenAgenda: actions.handler(.openAgendaFromMusic),
                            onCollapse: actions.handler(.collapse)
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
                                actions.send(.revealDownload(item))
                            }, onOpenFolder: { actions.send(.openDownloadFolder(item)) },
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
                            }, onInteractionChanged: { model.onDownloadInteractionChanged?($0) }, onCollapse: actions.handler(.collapse))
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
                            onOpenAgenda: actions.handler(.openAgendaFromMusic),
                            onCollapse: actions.handler(.collapse)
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
                    actions.send(.tapNotch)
                case .weatherGreeting:
                    actions.send(.collapse)
                case .systemEvent:
                    if case .timerComplete = model.systemEvent { break }
                    if case .processExited(let notice) = model.systemEvent {
                        if let pid = notice.appToActivatePID {
                            actions.send(.activateProcessApp(pid))
                        } else {
                            actions.send(.collapse)
                        }
                        break
                    }
                    if case .keepAwakeReleased(let notice) = model.systemEvent,
                       case .processExited(_, _, let appPID, _) = notice.reason {
                        if let appPID {
                            actions.send(.activateProcessApp(appPID))
                        } else {
                            actions.send(.collapse)
                        }
                        break
                    }
                    actions.send(.collapse)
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


}

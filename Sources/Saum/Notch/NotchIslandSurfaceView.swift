import AppKit
import SwiftUI
import SaumCore

// MARK: - Minimalist Notch Island SwiftUI Surface

struct NotchIslandSurfaceView: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.displayScale) var displayScale
    @Namespace var dayPillNamespace
    @Namespace var nowPlayingNamespace
    @State private var completionSheenProgress: CGFloat = 0
    @State private var liquidBottomRadius: CGFloat?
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
    let onStartTimer: (TimeInterval, Bool) -> Void
    let onExtendTimer: (TimeInterval) -> Void
    let onToggleTimerPause: () -> Void
    let onCancelTimer: () -> Void
    let onToggleTimerPresets: () -> Void
    let onStartKeepAwakeTimed: (TimeInterval) -> Void
    let onStartKeepAwakeIndefinite: () -> Void
    let onStopKeepAwake: () -> Void
    let onToggleKeepAwakePresets: () -> Void
    let onOpenDropShelf: () -> Void
    let onCaptureScreenshot: () -> Void
    let onPasteDropShelf: () -> Void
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
    let onAirPodsShowcaseFrontAligned: () -> Void
    let onActivateProcessApp: (Int32) -> Void
    let onCollapse: () -> Void

    var earRadius: CGFloat {
        model.currentEarRadius
    }

    var bottomRadius: CGFloat {
        switch model.phase {
        case .expanded, .dropShelf, .nowPlaying: return 24
        case .airPodsShowcase: return model.airPodsShowcaseMorphing ? 17 : 24
        case .notificationStack: return 20
        case .schedulePeek, .usbConnection, .audioConnection, .weatherGreeting, .systemEvent: return 17
        case .hoverPeek:
            if model.hasCollapsedChinContent { return 15 }
            let hoverBand = model.notchHeight + 7
            if model.hasScheduleBadge || model.hasTimerBadge || model.hasKeepAwakeBadge { return min(19.5, hoverBand * 0.5) }
            return model.showsNowPlayingArtworkOnLeftEar ? min(16.5, hoverBand * 0.5) : 14
        case .focusHUD, .volumeHUD: return 14
        case .collapsed:
            if model.hasCollapsedChinContent { return 14 }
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
            model.hasCollapsedChinContent ? .resting : .flush
        case .hoverPeek, .focusHUD, .volumeHUD, .usbConnection, .audioConnection, .weatherGreeting, .systemEvent:
            .peek
        case .schedulePeek, .notificationStack:
            .card
        case .expanded, .dropShelf, .nowPlaying, .airPodsShowcase:
            .sheet
        }
    }

    private var semanticAmbientTint: Color? {
        switch model.phase {
        case .nowPlaying:
            return Color(nsColor: model.nowPlayingAccentColor)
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
        case .collapsed, .hoverPeek, .focusHUD, .volumeHUD, .expanded, .dropShelf, .airPodsShowcase, .audioConnection:
            return nil
        }
    }

    private var completionEventID: String? {
        switch model.phase {
        case .usbConnection:
            guard let device = model.usbNotice, device.kind == .volumeReady else { return nil }
            return "usb-ready-\(device.id)"
        case .systemEvent:
            guard case .battery(let notice) = model.systemEvent else { return nil }
            switch notice.kind {
            case .chargeLimitReached, .fullyCharged:
                return "battery-done-\(notice.id.uuidString)"
            case .low20, .critical10:
                return nil
            }
        case .audioConnection:
            guard let sessionID = model.audioCardSessionID, !model.audioSeamlessFromShowcase else { return nil }
            return "audio-ready-\(sessionID)"
        default:
            return nil
        }
    }

    func topAnchorTransition(offsetY: CGFloat, scale: CGFloat = 0.94) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .notchMorph(offsetY: offsetY, scale: scale, blurRadius: 5.5)
    }

    var body: some View {
        let effectiveBottomRadius = reduceMotion ? bottomRadius : (liquidBottomRadius ?? bottomRadius)
        let shape = NotchPeninsulaShape(topEarRadius: earRadius, bottomCornerRadius: effectiveBottomRadius)
        let width = model.currentWidth
        let height = model.currentHeight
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
                            SaumSpecularSheen(
                                progress: completionSheenProgress,
                                peakOpacity: SaumEdgeLight.cardSheenOpacity,
                                bandWidthFraction: 0.32
                            )
                        }
                    }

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
                            .frame(height: height, alignment: .top)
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
                            seamlessFromShowcase: model.audioSeamlessFromShowcase,
                            reduceMotion: audioReduceMotion
                        )
                        .frame(height: height, alignment: .top)
                        .id(model.audioCardSessionID ?? notice.id)
                        .transition((audioReduceMotion || model.audioSeamlessFromShowcase) ? .opacity : .notchMorph(offsetY: 3, scale: 0.96, blurRadius: 3))
                    }
                case .airPodsShowcase:
                    if let showcase = model.airPodsShowcase {
                        NotchAirPodsShowcaseCard(
                            packet: showcase.packet,
                            displayName: showcase.displayName ?? appState.t("notch.audio.airpods"),
                            isPairedToThisMac: showcase.isPairedToThisMac,
                            handoffStage: model.airPodsShowcaseStage,
                            isConnecting: model.airPodsShowcaseConnecting,
                            handoffPlacement: model.airPodsShowcaseHandoffPlacement,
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
                            defaultFocusMinutes: appState.prefs.primaryFocusTimerMinutes,
                            onStartTimer: { duration, isBreak in onStartTimer(duration, isBreak) },
                            onActivateProcessApp: onActivateProcessApp,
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
                        onCollapse: onCollapse
                    )
                    .offset(y: rubberStretch * 0.35)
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
                            matchedNamespace: reduceMotion ? nil : nowPlayingNamespace,
                            onTogglePlayPause: onToggleNowPlayingPlayPause,
                            onPreviousTrack: onPreviousNowPlayingTrack,
                            onNextTrack: onNextNowPlayingTrack,
                            onSeek: onSeekNowPlaying,
                            onToggleLyrics: onToggleNowPlayingLyrics,
                            onOpenPlayer: onOpenNowPlayingApp,
                            onOpenAgenda: onOpenAgendaFromMusic,
                            onCollapse: onCollapse
                        )
                        .offset(y: rubberStretch * 0.35)
                        .transition(topAnchorTransition(offsetY: 8, scale: 0.95))
                    }
                case .expanded:
                    expandedContent
                        .offset(y: rubberStretch * 0.35)
                        .transition(topAnchorTransition(offsetY: 8, scale: 0.95))
                }
            }
            .frame(width: width, height: renderedHeight)
            .clipShape(shape)
            .shadow(
                color: .black.opacity(elevation.shadowOpacity),
                radius: elevation.shadowRadius,
                x: 0,
                y: elevation.shadowY
            )
            .onChange(of: completionEventID) { _, newValue in
                completionSheenProgress = 0
                guard newValue != nil, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: SaumEdgeLight.cardSweepDuration).delay(SaumChoreography.completionSheenDelay)) {
                    completionSheenProgress = 1.0
                }
            }
            .onAppear {
                liquidBottomRadius = bottomRadius
            }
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
        .font(NotchType.caption)
        .foregroundStyle(captionTint)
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
            ZStack {
                name
            }
            .frame(maxWidth: .infinity, minHeight: 17, alignment: .center)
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
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 4)))
            }
        }
        return VStack(spacing: 0) {
            if let layout = model.usbLayout, layout.usesWings {
                // Exclude the top concave ear flare on both outer walls so left glyph and right status
                // share identical concentric breathing room between the vertical wall and the camera.
                let usableWing = max(0, layout.wing - earRadius)
                HStack(spacing: 0) {
                    glyph
                        .frame(width: 42, height: 22)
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
                    .padding(.horizontal, earRadius + 14)
                    .padding(.top, 5)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                VStack(spacing: 4) {
                    HStack(spacing: 5) { glyph; indicator; caption }
                    detail
                }
                .padding(.horizontal, earRadius + 12)
                .padding(.top, model.notchHeight + 4)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
                        .font(NotchType.caption.weight(.semibold))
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
                .frame(width: model.notchWidth, height: 29)
                .scaleEffect((isHovering && !reduceMotion) ? 1.018 : 1.0)
                .padding(.top, model.notchHeight)
                .frame(height: model.currentHeight, alignment: .top)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            } else {
                let baseWing = model.restingLayout(isHovering: false).wingWidth
                let earBandHeight: CGFloat = (!layout.showsBadgesBelowNotch && !model.hasCollapsedChinContent)
                    ? model.currentHeight
                    : model.notchHeight
                let ringSize: CGFloat = min(18, max(16, floor(min(baseWing - 12, model.notchHeight - 13))))
                let ringConcentricInset = max(5.5, (earBandHeight - ringSize) * 0.5)
                let artSize: CGFloat = min(20, max(16, floor(min(baseWing - 12, model.notchHeight - 12))))
                let artConcentricInset = max(5.0, (earBandHeight - artSize) * 0.5)
                let leftOuterInset: CGFloat = model.showsNowPlayingArtworkOnLeftEar ? artConcentricInset : ringConcentricInset
                let badgeHoverScale: CGFloat = (isHovering && !reduceMotion) ? 1.018 : 1.0
                HStack(spacing: 0) {
                    // Keep schedule and system badges on their original sides, nestled concentrically into the outer corners
                    // in both collapsed and hover-peek states (scale around the badge's own center, never shifting toward the wall).
                    ZStack(alignment: layout.showsBadgesBelowNotch ? .center : .leading) {
                        Color.clear
                        if let urgent = model.scheduleDigest.urgentEvent {
                            let now = model.clockTick
                            let color = Color(red: urgent.colorRed, green: urgent.colorGreen, blue: urgent.colorBlue)
                            let inProgress = urgent.isInProgress(at: now)
                            let tooltipText: String = {
                                if inProgress {
                                    let rem = SaumFormat.remainingMinutes(urgent.remainingSeconds(at: now), language: appState.language)
                                    return "\(urgent.title) · \(appState.f("notch.calendar.ends_in_fmt", rem))"
                                }
                                let lead = SaumFormat.remainingMinutes(max(0, urgent.startDate.timeIntervalSince(now)), language: appState.language)
                                return "\(urgent.title) · \(appState.f("notch.calendar.starts_in_duration_fmt", lead))"
                            }()

                            Group {
                                if inProgress {
                                    // Clean, text-free thicker countdown ring for in-progress events
                                    ScheduleCountdownRing(
                                        remainingFraction: urgent.remainingFraction(at: now),
                                        color: color,
                                        size: ringSize,
                                        lineWidth: 3.2
                                    )
                                } else {
                                    // Crisp thicker dashed ring for imminent upcoming events (no cramped inner digits)
                                    Circle()
                                        .inset(by: 1.3)
                                        .fill(color.opacity(0.12))
                                        .overlay(
                                            Circle()
                                                .inset(by: 1.3)
                                                .stroke(
                                                    color.opacity(0.86),
                                                    style: StrokeStyle(lineWidth: 2.6, lineCap: .round, dash: [3.6, 3.2])
                                                )
                                        )
                                }
                            }
                            .frame(width: ringSize, height: ringSize)
                            .scaleEffect(badgeHoverScale)
                            .padding(.leading, layout.showsBadgesBelowNotch ? 0 : leftOuterInset)
                            .help(tooltipText)
                            .accessibilityLabel(tooltipText)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: 4)))
                        } else if let timer = model.activeTimer, !timer.isFinished(at: model.clockTick) {
                            let now = model.clockTick
                            let baseTint = timer.isBreak ? SaumPalette.normal : Color(red: 1.0, green: 0.64, blue: 0.16)
                            let timerTitle = appState.t(timer.isBreak ? "notch.timer.break_title" : "notch.timer.title")
                            ScheduleCountdownRing(
                                remainingFraction: timer.remainingFraction(at: now),
                                color: timer.isPaused ? baseTint.opacity(0.45) : baseTint,
                                size: ringSize,
                                lineWidth: 3.2
                            )
                            .frame(width: ringSize, height: ringSize)
                            .scaleEffect(badgeHoverScale)
                            .padding(.leading, layout.showsBadgesBelowNotch ? 0 : leftOuterInset)
                            .help("\(timerTitle) · \(timer.formattedClock(at: now))")
                            .accessibilityLabel("\(timerTitle) \(timer.formattedClock(at: now))")
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: 4)))
                        } else if let awake = model.keepAwakeState {
                            let now = model.clockTick
                            let tint = Color(red: 0.96, green: 0.78, blue: 0.44)
                            let statusTip = "\(appState.t("keep_awake.title")) · \(awake.formattedStatusSummary(at: now, language: appState.language))"
                            ZStack {
                                if let fraction = awake.remainingFraction(at: now) {
                                    ScheduleCountdownRing(
                                        remainingFraction: fraction,
                                        color: tint.opacity(0.68),
                                        size: ringSize,
                                        lineWidth: 2.2
                                    )
                                } else {
                                    Circle()
                                        .inset(by: 1.1)
                                        .stroke(tint.opacity(0.42), lineWidth: 1.8)
                                }
                                Image(systemName: "cup.and.saucer.fill")
                                    .font(.system(size: 7.5, weight: .semibold))
                                    .foregroundStyle(tint.opacity(0.84))
                            }
                            .frame(width: ringSize, height: ringSize)
                            .scaleEffect(badgeHoverScale)
                            .padding(.leading, layout.showsBadgesBelowNotch ? 0 : leftOuterInset)
                            .help(statusTip)
                            .accessibilityLabel(statusTip)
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
                            .modifier(NotchOptionalMatchedGeometry(id: "notch.nowPlaying.artwork", namespace: reduceMotion ? nil : nowPlayingNamespace))
                            .scaleEffect((track.isPlaying || reduceMotion ? 1.0 : 0.94) * badgeHoverScale)
                            .opacity(track.isPlaying ? 1.0 : 0.64)
                            .animation(SaumMotion.Notch.adaptive(SaumMotion.Notch.emphasis, reduceMotion: reduceMotion), value: track.isPlaying)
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
                            let dotCount = (model.privacySensorSnapshot.screenRecordingActive ? 1 : 0)
                                + ((model.privacySensorSnapshot.cameraActive || model.privacySensorSnapshot.microphoneActive) ? 1 : 0)
                            ideal = dotCount > 1 ? max(6.0, (earBandHeight - 16) * 0.5) : max(8.0, (earBandHeight - 10) * 0.5)
                        } else {
                            ideal = max(7.0, (earBandHeight - 14) * 0.5)
                        }
                        return min(ideal, maxSafeInset)
                    }()
                    ZStack(alignment: layout.showsBadgesBelowNotch ? .center : .trailing) {
                        Color.clear
                        if model.showsPrivacyDotOnRightEar {
                            let snap = model.privacySensorSnapshot
                            let screenDotColor = SaumPalette.screenRecordingInUse
                            let camDotColor = SaumPalette.cameraInUse
                            let micDotColor = SaumPalette.microphoneInUse
                            let dotColors: [Color] = {
                                var result: [Color] = []
                                if snap.screenRecordingActive { result.append(screenDotColor) }
                                if snap.cameraActive {
                                    result.append(camDotColor)
                                } else if snap.microphoneActive {
                                    result.append(micDotColor)
                                }
                                return result
                            }()
                            let dotLabels: [String] = {
                                var result: [String] = []
                                if snap.screenRecordingActive { result.append(appState.t("notch.privacy.dot.screen_recording")) }
                                if snap.cameraActive {
                                    result.append(appState.t("notch.privacy.dot.camera"))
                                } else if snap.microphoneActive {
                                    result.append(appState.t("notch.privacy.dot.mic"))
                                }
                                return result
                            }()
                            let dotDiameter: CGFloat = dotColors.count > 1 ? 5.5 : 6.5
                            HStack(spacing: 3) {
                                ForEach(dotColors.indices, id: \.self) { index in
                                    let color = dotColors[index]
                                    Circle()
                                        .fill(color)
                                        .frame(width: dotDiameter, height: dotDiameter)
                                        .shadow(color: color.opacity(0.65), radius: 3, x: 0, y: 0)
                                }
                            }
                            .scaleEffect(badgeHoverScale)
                            .padding(.trailing, layout.showsBadgesBelowNotch ? 0 : rightOuterInset)
                            .help(dotLabels.joined(separator: " · "))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: dotLabels.joined(separator: " · ")))
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: -4)))
                        } else if model.showsCapsLockOnRightEar {
                            Image(systemName: "capslock.fill")
                                .symbolRenderingMode(.monochrome)
                                .font(NotchType.caption.weight(.semibold))
                                .foregroundStyle(SaumPalette.normal)
                                .frame(width: 14, height: 14)
                                .scaleEffect(badgeHoverScale)
                                .padding(.trailing, layout.showsBadgesBelowNotch ? 0 : rightOuterInset)
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: -4)))
                        } else if model.showsFocusOnRightEar {
                            Image(systemName: model.focusState.symbolName)
                                .symbolRenderingMode(.monochrome)
                                .font(NotchType.caption.weight(.semibold))
                                .foregroundStyle(NotchIslandController.color(for: model.focusState.tint))
                                .frame(width: 14, height: 14)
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
                            .modifier(NotchOptionalMatchedGeometry(id: "notch.nowPlaying.spectrum", namespace: reduceMotion ? nil : nowPlayingNamespace))
                            .scaleEffect(badgeHoverScale)
                            .opacity(playing ? 1.0 : 0.48)
                            .animation(SaumMotion.Notch.adaptive(SaumMotion.Notch.micro, reduceMotion: reduceMotion), value: playing)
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
            if model.hasActiveCountdownHint, let hint = model.activeCountdownHint {
                NotchCollapsedCountdownHintView(
                    hint: hint,
                    timerLabel: appState.t("notch.timer.title"),
                    language: appState.language,
                    reduceMotion: reduceMotion
                )
                .scaleEffect((isHovering && !reduceMotion) ? 1.02 : 1.0, anchor: .center)
                .offset(y: (isHovering && !reduceMotion) ? 2.0 : 0)
                .padding(.horizontal, max(14, earRadius + 14))
                .padding(.top, model.notchHeight + badgeRow)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            } else if model.hasCollapsedLyricContent, let track = model.nowPlayingTrack {
                let rec = MusicRecordingKey(track)
                let lyrics = model.nowPlayingLyrics?.id == rec ? model.nowPlayingLyrics?.lyrics : nil
                NotchCollapsedLyricStripView(
                    track: track,
                    lyrics: lyrics,
                    accentNSColor: model.nowPlayingAccentColor,
                    reduceMotion: reduceMotion
                )
                .scaleEffect((isHovering && !reduceMotion) ? 1.02 : 1.0, anchor: .center)
                .offset(y: (isHovering && !reduceMotion) ? 2.0 : 0)
                .padding(.horizontal, max(14, earRadius + 14))
                .padding(.top, model.notchHeight + badgeRow)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
            if isHovering && !model.hasCollapsedChinContent {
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
        let outerInset = max(NotchFocusHUD.outerInset, earRadius + 12)
        return HStack(alignment: .center, spacing: 0) {
            HStack(spacing: NotchFocusHUD.spacing) {
                NotchHUDGlyph(symbolName: hud.symbolName, tint: hud.tint, kind: hud.motionKind)
                Text(hud.title)
                    .font(NotchType.calloutTitle(for: appState.language))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                    .truncationMode(.tail)
            }
            .padding(.leading, outerInset)
            .padding(.trailing, NotchFocusHUD.cutoutInset)
            .frame(width: wing, alignment: .leading)
            .clipped()
            .modifier(NotchWingUnfold(edge: .leading, delay: SaumChoreography.wingDelay))

            Color.clear.frame(width: cutout)

            Text(hud.subtitle)
                .font(NotchType.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.76))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .padding(.leading, NotchFocusHUD.cutoutInset)
                .padding(.trailing, outerInset)
                .frame(width: wing, alignment: .trailing)
                .modifier(NotchWingUnfold(edge: .trailing, delay: SaumChoreography.trailingWingDelay))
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
            return SaumFormat.compactCountdown(minutes: mins, language: appState.language)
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
                                .font(.system(size: 10, weight: .semibold))
                                .scaleEffect(0.88)
                                .foregroundStyle(NotchInk.secondary)
                                .frame(width: 20, height: 20)
                                .background(
                                    ZStack {
                                        Circle().fill(NotchSurface.controlFill)
                                        HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                                    }
                                )
                                .overlay(NotchTopLitBorder(shape: Circle(), topOpacity: NotchSurface.controlTopRimOpacity, bottomOpacity: NotchSurface.controlBottomRimOpacity))
                                .clipShape(Circle())
                        }
                        .buttonStyle(NotchTactileButtonStyle())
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
                        .font(NotchType.calloutTitle(for: appState.language))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    HStack(spacing: 4) {
                        if displayLoc != nil && !event.isAllDay {
                            Image(systemName: "mappin.and.ellipse")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(color.opacity(0.85))
                        }
                        Text(compactSubtitle)
                            .font(NotchType.caption)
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
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(color)
                            .appleNumericRoll(value: Double(remainingSeconds))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(color.opacity(0.20))
                            .overlay(
                                Capsule()
                                    .strokeBorder(color.opacity(0.38), lineWidth: 0.5)
                            )
                            .clipShape(Capsule())
                    }

                    if let url = event.meetingURL {
                        Button(appState.t("notch.calendar.join")) {
                            SystemActions.openURLString(url)
                            onDismissSchedulePeek()
                        }
                        .font(NotchType.caption.weight(.semibold))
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
                        .buttonStyle(NotchTactileButtonStyle())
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

}

/// Subtle, low-profile single-line countdown milestone hint rendered in the 24pt sub-notch chin
/// (mirroring `NotchCollapsedLyricStripView` height and gentle cadence).
private struct NotchCollapsedCountdownHintView: View {
    let hint: NotchCountdownHint
    let timerLabel: String
    let language: AppLanguage
    let reduceMotion: Bool

    private var accentColor: Color {
        switch hint.source {
        case .schedule(_, _, let r, let g, let b):
            return Color(red: r, green: g, blue: b)
        case .timer:
            return Color(red: 1.0, green: 0.64, blue: 0.16)
        }
    }

    private var titleText: String {
        switch hint.source {
        case .schedule(_, let title, _, _, _):
            return title.trimmingCharacters(in: .whitespacesAndNewlines)
        case .timer:
            return timerLabel
        }
    }

    var body: some View {
        let remainingText = hint.formattedRemaining(language: language)
        HStack(spacing: 5.5) {
            Circle()
                .fill(accentColor.opacity(hint.isContinuous ? 0.95 : 0.80))
                .frame(width: 5.0, height: 5.0)
                .shadow(color: hint.isContinuous ? accentColor.opacity(0.55) : .clear, radius: 2.5)

            if !titleText.isEmpty {
                Text(verbatim: titleText)
                    .font(NotchType.caption)
                    .foregroundStyle(.white.opacity(0.56))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(0)

                Text(verbatim: "·")
                    .font(NotchType.micro)
                    .foregroundStyle(.white.opacity(0.32))
                    .fixedSize()
            }

            Group {
                if hint.isContinuous {
                    Text(verbatim: remainingText)
                        .appleNumericRoll(value: Double(hint.remainingSeconds))
                } else {
                    Text(verbatim: remainingText)
                }
            }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(hint.isContinuous ? accentColor.opacity(0.96) : .white.opacity(0.86))
            .lineLimit(1)
            .fixedSize()
            .layoutPriority(1)
        }
        .padding(.bottom, 3)
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: 24, alignment: .center)
        .clipped()
        .animation(reduceMotion ? nil : SaumMotion.Notch.exit, value: hint.remainingSeconds)
    }
}

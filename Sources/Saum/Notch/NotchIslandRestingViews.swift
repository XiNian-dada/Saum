import AppKit
import SwiftUI
import SaumCore

extension NotchIslandSurfaceView {
    // MARK: - Collapsed Schedule and System Badges

    @ViewBuilder
    var collapsedWingStrip: some View {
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
                            let baseTint = timer.isBreak ? SaumPalette.normal : SaumPalette.warning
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
                            let tint = SaumPalette.warning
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
                                    .font(NotchType.micro)
                                    .foregroundStyle(tint.opacity(0.84))
                            }
                            .frame(width: ringSize, height: ringSize)
                            .scaleEffect(badgeHoverScale)
                            .padding(.leading, layout.showsBadgesBelowNotch ? 0 : leftOuterInset)
                            .help(statusTip)
                            .accessibilityLabel(statusTip)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(x: 4)))
                        } else if model.showsDownloadWings, let item = model.activeDownload {
                            NotchDownloadWingView(item: item, showsValue: false)
                                .padding(.leading, layout.showsBadgesBelowNotch ? 0 : leftOuterInset)
                                .onTapGesture(perform: onOpenDownload)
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
                        } else if model.showsDownloadWings, let item = model.activeDownload {
                            NotchDownloadWingView(item: item, showsValue: true)
                                .padding(.trailing, layout.showsBadgesBelowNotch ? 0 : rightOuterInset)
                                .onTapGesture(perform: onOpenDownload)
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

    var collapsedAndHoverContent: some View {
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

    func focusHUDStrip(_ hud: NotchFocusHUD) -> some View {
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

    func subNotchSchedulePeek(_ event: CalendarEventSummary) -> some View {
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

                if !model.hasHardwareNotch {
                    Button(action: onDismissSchedulePeek) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .background(HoverHighlightBackdrop(cornerRadius: 10, hoverColor: .white, hoverAlpha: 0.12))
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .accessibilityLabel(L10n.string("notch.action.collapse", language: appState.language))
                }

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
struct NotchCollapsedCountdownHintView: View {
    let hint: NotchCountdownHint
    let timerLabel: String
    let language: AppLanguage
    let reduceMotion: Bool

    var accentColor: Color {
        switch hint.source {
        case .schedule(_, _, let r, let g, let b):
            return Color(red: r, green: g, blue: b)
        case .timer:
            return SaumPalette.warning
        }
    }

    var titleText: String {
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

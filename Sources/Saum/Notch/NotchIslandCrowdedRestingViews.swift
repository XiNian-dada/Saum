import AppKit
import SwiftUI
import SaumCore

extension NotchIslandSurfaceView {
    // MARK: - Crowded Menu Bar Below-Notch Compact Chin Strip

    @ViewBuilder
    func crowdedBelowNotchStatusStrip(isHovering: Bool) -> some View {
        let rowHeight = NotchRestingLayout.belowNotchChinHeight
        let hoverScale: CGFloat = (isHovering && !reduceMotion) ? 1.018 : 1.0
        Group {
            if model.showsNowPlayingArtworkOnLeftEar,
               model.showsNowPlayingSpectrumOnRightEar,
               let track = model.nowPlayingTrack {
                HStack(spacing: 6.5) {
                    NotchRestingArtworkBadge(
                        artwork: model.nowPlayingArtwork,
                        accentColor: Color(nsColor: model.nowPlayingAccentColor),
                        sourceSymbol: track.source.symbolName,
                        size: 16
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
                        maxHeight: 10.5,
                        track: track,
                        lyrics: model.nowPlayingLyrics?.id == MusicRecordingKey(track) ? model.nowPlayingLyrics?.lyrics : nil
                    )
                    .frame(width: 15, height: 12)
                    .opacity(track.isPlaying ? 1.0 : 0.50)
                }
            } else {
                HStack(spacing: 7) {
                    crowdedBelowNotchLeftItem
                    if model.hasLeftEarContent && model.hasRightEarContent {
                        Spacer(minLength: 4)
                    }
                    crowdedBelowNotchRightItem(solo: !model.hasLeftEarContent)
                }
                .frame(maxWidth: .infinity, alignment: (model.hasLeftEarContent && model.hasRightEarContent) ? .leading : .center)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 2)
        .frame(width: model.notchWidth, height: rowHeight, alignment: .center)
        .scaleEffect(hoverScale)
        .padding(.top, model.notchHeight)
        .frame(height: model.currentHeight, alignment: .top)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
    }

    @ViewBuilder
    private var crowdedBelowNotchLeftItem: some View {
        let now = model.clockTick
        if let urgent = model.scheduleDigest.urgentEvent {
            let color = Color(red: urgent.colorRed, green: urgent.colorGreen, blue: urgent.colorBlue)
            let inProgress = urgent.isInProgress(at: now)
            let timeLabel = inProgress
                ? urgent.compactRemainingLabel(at: now, language: appState.language)
                : SaumFormat.compactCountdown(minutes: max(1, urgent.minutesUntilStart(at: now)), language: appState.language)
            HStack(spacing: 5.5) {
                if inProgress {
                    ScheduleCountdownRing(remainingFraction: urgent.remainingFraction(at: now), color: color, size: 13.5, lineWidth: 2.5)
                } else {
                    Circle().inset(by: 1.1).stroke(color.opacity(0.86), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: [3.2, 2.8]))
                        .frame(width: 13.5, height: 13.5)
                }
                Text(verbatim: urgent.title)
                    .font(NotchType.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(verbatim: timeLabel)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(color.opacity(0.95))
                    .lineLimit(1)
                    .fixedSize()
            }
        } else if let timer = model.activeTimer, !timer.isFinished(at: now) {
            let baseTint = timer.isBreak ? SaumPalette.normal : SaumPalette.warning
            let timerTitle = appState.t(timer.isBreak ? "notch.timer.break_title" : "notch.timer.title")
            HStack(spacing: 5.5) {
                ScheduleCountdownRing(
                    remainingFraction: timer.remainingFraction(at: now),
                    color: timer.isPaused ? baseTint.opacity(0.45) : baseTint,
                    size: 13.5, lineWidth: 2.5
                )
                if !model.hasRightEarContent {
                    Text(verbatim: timerTitle)
                        .font(NotchType.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                }
                Text(verbatim: timer.formattedClock(at: now))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(baseTint.opacity(0.95))
                    .lineLimit(1)
                    .fixedSize()
            }
        } else if let awake = model.keepAwakeState {
            let tint = SaumPalette.warning
            HStack(spacing: 5) {
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint.opacity(0.90))
                Text(verbatim: awake.formattedCompactLabel(at: now, language: appState.language))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint.opacity(0.92))
                    .lineLimit(1)
            }
        } else if model.showsDownloadWings, let item = model.activeDownload {
            HStack(spacing: 5.5) {
                NotchDownloadWingView(item: item, showsValue: false)
                    .scaleEffect(0.82)
                    .frame(width: 15, height: 15)
                Text(verbatim: item.displayName)
                    .font(NotchType.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .onTapGesture(perform: onOpenDownload)
        } else if model.showsNowPlayingArtworkOnLeftEar, let track = model.nowPlayingTrack {
            HStack(spacing: 5.5) {
                NotchRestingArtworkBadge(
                    artwork: model.nowPlayingArtwork,
                    accentColor: Color(nsColor: model.nowPlayingAccentColor),
                    sourceSymbol: track.source.symbolName,
                    size: 15
                )
                Text(verbatim: track.title)
                    .font(NotchType.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    @ViewBuilder
    private func crowdedBelowNotchRightItem(solo: Bool) -> some View {
        if model.showsPrivacyDotOnRightEar {
            let snap = model.privacySensorSnapshot
            let primaryLabel = snap.screenRecordingActive
                ? appState.t("notch.privacy.dot.screen_recording")
                : (snap.cameraActive ? appState.t("notch.privacy.dot.camera") : appState.t("notch.privacy.dot.mic"))
            let primaryColor = snap.screenRecordingActive
                ? SaumPalette.screenRecordingInUse
                : (snap.cameraActive ? SaumPalette.cameraInUse : SaumPalette.microphoneInUse)
            HStack(spacing: 5) {
                Circle()
                    .fill(primaryColor)
                    .frame(width: 6.0, height: 6.0)
                    .shadow(color: primaryColor.opacity(0.65), radius: 2.5)
                if snap.screenRecordingActive && (snap.cameraActive || snap.microphoneActive) {
                    let secondColor = snap.cameraActive ? SaumPalette.cameraInUse : SaumPalette.microphoneInUse
                    Circle().fill(secondColor).frame(width: 5.5, height: 5.5)
                }
                if solo {
                    Text(verbatim: primaryLabel)
                        .font(NotchType.caption.weight(.semibold))
                        .foregroundStyle(primaryColor.opacity(0.95))
                        .lineLimit(1)
                }
            }
        } else if model.showsCapsLockOnRightEar {
            HStack(spacing: 4.5) {
                Image(systemName: "capslock.fill")
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(SaumPalette.normal)
                if solo {
                    Text(verbatim: appState.t("notch.capslock.title"))
                        .font(NotchType.caption.weight(.semibold))
                        .foregroundStyle(SaumPalette.normal.opacity(0.94))
                        .lineLimit(1)
                }
            }
        } else if model.showsFocusOnRightEar {
            let tint = NotchIslandController.color(for: model.focusState.tint)
            let focusLabel = model.focusState.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            HStack(spacing: 5) {
                Image(systemName: model.focusState.symbolName)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                if solo && !focusLabel.isEmpty {
                    Text(verbatim: focusLabel)
                        .font(NotchType.caption.weight(.semibold))
                        .foregroundStyle(tint.opacity(0.95))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        } else if model.showsDownloadWings, let item = model.activeDownload {
            NotchDownloadWingView(item: item, showsValue: true)
                .foregroundStyle(.white.opacity(0.86))
                .onTapGesture(perform: onOpenDownload)
        } else if model.showsNowPlayingSpectrumOnRightEar {
            let track = model.nowPlayingTrack
            let playing = track?.isPlaying == true
            NotchMiniSpectrumView(
                tint: model.nowPlayingAccentColor,
                isPlaying: playing,
                reduceMotion: reduceMotion,
                barWidth: 1.9,
                spacing: 1.7,
                maxHeight: 10.5,
                track: track,
                lyrics: nil
            )
            .frame(width: 15, height: 12)
            .opacity(playing ? 1.0 : 0.48)
        }
    }
}

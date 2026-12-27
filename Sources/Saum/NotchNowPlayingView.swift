import AppKit
import QuartzCore
import SwiftUI
import SaumCore

/// Architecture: Owns the expanded Now Playing card, transport controls, scrubber, and artwork badge.
/// Geometry invariant: The card keeps the hardware-notch spacer and ear inset in every phase.
/// Lifecycle invariant: Scrubbing state belongs to the card and is cleared only when the recording changes.
/// Troubleshooting: If lyrics flash or controls jump, inspect the recording identity and animation transaction.

/// Pure Metal `Canvas` 4-bar acoustic spectrum visualizer.
/// Synthesizes non-repeating multi-harmonic organic wave motion (zero mechanical 2-keyframe looping,
/// zero SwiftUI `.repeatForever` / `.blur` transition glitches on macOS 26), gently boosted by
/// real syllable phrasing when timed lyrics are loaded, and pauses automatically to 0 Hz when paused.
struct NotchMiniSpectrumView: View {
    let tint: NSColor
    let isPlaying: Bool
    let reduceMotion: Bool
    var barWidth: CGFloat = 2.2
    var spacing: CGFloat = 2.0
    var maxHeight: CGFloat = 13.0
    var track: NowPlayingTrack? = nil
    var lyrics: SongLyrics? = nil

    private static let restingFractions: [CGFloat] = [0.30, 0.50, 0.36, 0.26]
    // Center-weighted acoustic contour (bass/vocal punch in inner bars, crisp treble shimmer on outer bars).
    private static let barWeights: [Double] = [0.78, 1.00, 0.94, 0.72]
    // Incommensurate frequencies (rad/s) for organic, non-repeating ~120 BPM musical groove.
    private static let freqA: [Double] = [7.1, 8.9, 7.9, 9.7]
    private static let freqB: [Double] = [11.3, 13.7, 15.1, 12.7]
    private static let freqC: [Double] = [3.1, 2.3, 3.7, 4.1]
    private static let phaseA: [Double] = [0.2, 1.7, 3.4, 5.1]
    private static let phaseB: [Double] = [1.1, 2.9, 0.6, 4.3]

    var body: some View {
        let active = isPlaying && !reduceMotion
        let foreground = NotchLyricHighlightColor.resolve(tint)
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let vocalEnergy = active ? vocalEnergyBoost(at: timeline.date) : 0.0
            let fractions: [CGFloat] = (0..<4).map { idx in
                if reduceMotion { return max(0.42, Self.restingFractions[idx] * 1.4) }
                let waveA = sin(time * Self.freqA[idx] + Self.phaseA[idx])
                let waveB = sin(time * Self.freqB[idx] + Self.phaseB[idx]) * 0.52
                let waveC = sin(time * Self.freqC[idx] + Double(idx) * 1.3) * 0.34
                let raw = min(max((waveA + waveB + waveC + 1.86) / 3.72, 0), 1)
                let shaped = raw * raw * (3 - 2 * raw)
                let dynamicFloor = 0.22 + 0.10 * vocalEnergy
                let dynamicCeil = min(1.0, (0.86 + 0.14 * vocalEnergy) * Self.barWeights[idx])
                return CGFloat(dynamicFloor + shaped * max(0.16, dynamicCeil - dynamicFloor))
            }
            NotchSpectrumCanvas(
                tint: foreground, fractions: fractions, restingFractions: Self.restingFractions,
                barWidth: barWidth, spacing: spacing, maxHeight: maxHeight, playback: isPlaying ? 1 : 0
            )
            .animation(reduceMotion ? nil : SaumMotion.calmEase, value: isPlaying)
            .opacity(isPlaying ? 1 : 0.78)
            .animation(SaumMotion.adaptive(SaumMotion.quickFade, reduceMotion: reduceMotion), value: isPlaying)
        }
    }

    /// Computes a vocal presence envelope from timed lyrics, boosting sung phrases and settling during interludes.
    private func vocalEnergyBoost(at now: Date) -> Double {
        guard let track, track.duration > 1, let lyrics, !lyrics.lines.isEmpty else { return 0.45 }
        let elapsed = track.estimatedElapsed(at: now)
        guard let frame = lyrics.frame(at: elapsed, trackDuration: track.duration) else { return 0.45 }
        if frame.isInterlude { return 0.12 }
        if let idx = frame.activeIndex, !lyrics.lines[idx].words.isEmpty {
            for word in lyrics.lines[idx].words {
                if elapsed >= word.start && elapsed <= word.end {
                    let dur = max(0.08, word.end - word.start)
                    let u = min(max((elapsed - word.start) / dur, 0), 1)
                    // Syllabic onset punch + gentle sustain lift.
                    return 0.62 + 0.38 * sin(u * .pi)
                }
                if word.start > elapsed { break }
            }
            return 0.35
        }
        return 0.65
    }
}
private struct NotchSpectrumCanvas: View, Animatable {
    let tint: NSColor
    let fractions: [CGFloat]
    let restingFractions: [CGFloat]
    let barWidth: CGFloat
    let spacing: CGFloat
    let maxHeight: CGFloat
    var playback: CGFloat
    nonisolated var animatableData: CGFloat {
        get { playback }
        set { playback = newValue }
    }
    var body: some View {
        Canvas { context, size in
            let totalWidth = CGFloat(fractions.count) * (barWidth + spacing) - spacing
            for index in fractions.indices {
                let fraction = restingFractions[index] + (fractions[index] - restingFractions[index]) * playback
                let height = max(barWidth, maxHeight * fraction)
                let rect = CGRect(x: (size.width - totalWidth) / 2 + CGFloat(index) * (barWidth + spacing),
                                  y: (size.height - height) / 2, width: barWidth, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(Color(nsColor: tint)))
            }
        }
    }
}

/// Compact rounded album cover badge for the collapsed resting notch ear or crowded mini-player strip.
/// Uses exact 5pt inner corner radius on a 20pt cover (`11pt` outer bottom radius - `6pt` inset = `5pt` concentric).
struct NotchRestingArtworkBadge: View {
    let artwork: NSImage?
    let accentColor: Color
    let sourceSymbol: String
    var size: CGFloat = 20
    var cornerRadius: CGFloat? = nil
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let radius = cornerRadius ?? max(4.5, size * 0.25)
        let cover = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let increased = contrast == .increased
        ZStack {
            if let artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .id(ObjectIdentifier(artwork))
                    .transition(.opacity)
            } else {
                LinearGradient(
                    colors: [Color.white.opacity(0.10), accentColor.opacity(0.14)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .background(Color.black)
                Image(systemName: sourceSymbol)
                    .font(size > 20 ? NotchType.iconHero : NotchType.micro)
                    .foregroundStyle(NotchInk.primary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(cover)
        .overlay {
            NotchTopLitBorder(
                shape: cover,
                topOpacity: increased ? 0.56 : 0.24,
                bottomOpacity: increased ? 0.32 : 0.06,
                lineWidth: increased ? SaumStroke.increased : SaumStroke.hairline
            )
        }
    }
}

/// Anchored to the cover slot, independent of the shared artwork's flight between the ear and card.
private struct NotchArtworkBloom: View {
    let tint: Color
    let isPlaying: Bool
    let reduceMotion: Bool
    let topBarHeight: CGFloat
    let earRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if !reduceTransparency && contrast != .increased {
            // Peak at x = 42 under the cover. Even a reverse skip starts the text at
            // 48 + 13 - 8 = 53, leaving 3 pt of glyph overhang beyond the 8% stop.
            let top = topBarHeight
            let ear = earRadius
            RadialGradient(
                stops: [
                    .init(color: tint.opacity(0.18), location: 0),
                    .init(color: tint.opacity(0.08), location: 0.18),
                    .init(color: tint.opacity(0.04), location: 0.72),
                    .init(color: .clear, location: 1)
                ],
                center: .center, startRadius: 0, endRadius: 28
            )
            .frame(width: 56, height: 56)
            .scaleEffect(x: 1.5, y: 1)
            .frame(width: 84, height: 56)
            .clipped()
            .opacity(isPlaying ? 1 : 0.55)
            .animation(SaumMotion.Notch.adaptive(SaumMotion.calmEase, reduceMotion: reduceMotion), value: isPlaying)
            .animation(SaumMotion.Notch.adaptive(SaumMotion.calmEase, reduceMotion: reduceMotion), value: tint)
            .visualEffect { bloom, proxy in
                // Fade before either moving wall, the cutout or the curved foot can reach the light.
                let surface = proxy.bounds(of: .named("notch.surface")) ?? .zero
                let sides = min(-surface.minX, surface.maxX - proxy.size.width) - ear
                let vertical = min(-surface.minY - top, surface.maxY - proxy.size.height - 16)
                return bloom.opacity(max(0, min(1, (min(sides, vertical) - 1) / 2)))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Black Dynamic Island player card with artwork, lyrics, scrubber and transport controls.
struct NotchNowPlayingCardView: View {
    let track: NowPlayingTrack
    let accentNSColor: NSColor
    let clockTick: Date
    let language: AppLanguage
    let showLyrics: Bool
    let sharedLyrics: (id: MusicRecordingKey, lyrics: SongLyrics?)?
    let sharedLyricsFailed: Bool
    let skipDirection: Int
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let hasHardwareNotch: Bool
    let earRadius: CGFloat
    let reduceMotion: Bool
    var lyricsRevision: UInt64 = 0
    var matchedNamespace: Namespace.ID? = nil
    var isBenchMode: Bool = false
    var activeAudioOutputSymbol: String = "airplayaudio"
    var audioOutputDevicesProvider: (() -> [AudioOutputDeviceInfo])? = nil
    var onSelectAudioOutputDevice: ((UInt32) -> Void)? = nil
    var onAudioOutputMenuPresentationChanged: ((Bool) -> Void)? = nil

    let onTogglePlayPause: () -> Void
    let onPreviousTrack: () -> Void
    let onNextTrack: () -> Void
    let onSeek: (Double) -> Void
    let onToggleLyrics: () -> Void
    let onOpenPlayer: () -> Void
    let onOpenAgenda: () -> Void
    let onCollapse: () -> Void

    @State private var dragScrubFraction: Double?
    @Environment(\.colorSchemeContrast) private var contrast

    static func preferredWidth(
        notchWidth: CGFloat,
        hasHardwareNotch: Bool,
        earRadius: CGFloat,
        source: NowPlayingSource?,
        language: AppLanguage,
        maxWidth: CGFloat
    ) -> CGFloat {
        let title = (source?.name(in: language) ?? "Apple Music") as NSString
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let titleWidth = title.size(withAttributes: [.font: font]).width
        let earContent = max(80, ceil(14 + SaumSpace.sm + titleWidth + 10))
        let centerSpacer = hasHardwareNotch ? notchWidth + 16 : 8
        return min(maxWidth, centerSpacer + 2 * (earRadius + 12 + earContent))
    }

    var body: some View {
        let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
        let liveFraction = dragScrubFraction ?? track.progressFraction(at: clockTick)
        let displayedElapsed = dragScrubFraction.map { $0 * track.duration }
            ?? track.estimatedElapsed(at: clockTick)
        let canSeek = track.canSeek && track.duration > 1.0
        let slideDir: CGFloat = skipDirection >= 0 ? 1 : -1
        let recording = MusicRecordingKey(track)
        let activeLyrics = sharedLyrics?.id == recording ? sharedLyrics?.lyrics : nil
        let accentColor = Color(nsColor: NotchLyricHighlightColor.resolve(accentNSColor))

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 0) {
                Button(action: onOpenPlayer) {
                    HStack(spacing: SaumSpace.sm) {
                        Image(systemName: track.source.symbolName)
                            .font(NotchType.iconCompact)
                            .foregroundStyle(NotchInk.secondary)
                        Text(verbatim: track.source.name(in: language))
                            .font(NotchType.callout.weight(.semibold))
                            .foregroundStyle(NotchInk.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 5)
                    .frame(height: 22)
                    .contentShape(Capsule())
                }
                .buttonStyle(NotchTactileButtonStyle())
                .modifier(NotchMediaFocusRing(shape: Capsule()))
                .help(L10n.string("notch.music.open_player", language: language))
                .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.10))
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()
                    .frame(width: hasHardwareNotch ? notchWidth + 16 : 8)

                HStack(spacing: 5) {
                    Spacer(minLength: 0)

                    Button(action: onToggleLyrics) {
                        Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                            .font(NotchType.iconCompact)
                            .foregroundStyle(showLyrics ? accentColor : NotchInk.secondary)
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .frame(width: 22, height: 22)
                            .notchControlChrome(
                                in: Circle(),
                                fill: showLyrics ? Color(nsColor: accentNSColor).opacity(0.18) : NotchSurface.controlFill,
                                topRimOpacity: showLyrics ? 0.20 : NotchSurface.controlTopRimOpacity
                            )
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .modifier(NotchMediaFocusRing(shape: Circle()))
                    .help(L10n.string("notch.music.toggle_lyrics", language: language))
                    .accessibilityLabel(L10n.string("notch.music.toggle_lyrics", language: language))

                    NotchCircleIconButton(
                        systemName: "calendar",
                        helpText: L10n.string("notch.music.open_agenda", language: language),
                        action: onOpenAgenda
                    )
                    .modifier(NotchMediaFocusRing(shape: Circle()))

                    NotchCircleIconButton(
                        systemName: "chevron.up",
                        fontSize: 10,
                        helpText: L10n.string("notch.action.collapse", language: language),
                        action: onCollapse
                    )
                    .modifier(NotchMediaFocusRing(shape: Circle()))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: topBarHeight)
            .animation(nil, value: track.trackID)

            HStack(alignment: .center, spacing: 13) {
                Button(action: onOpenPlayer) {
                    Color.clear.frame(width: 48, height: 48).contentShape(Rectangle())
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.95))
                .overlay(HoverHighlightBackdrop(cornerRadius: SaumRadius.tile, hoverColor: .white, hoverAlpha: 0.12))
                .help(L10n.string("notch.music.open_player", language: language))
                .accessibilityLabel(L10n.string("notch.music.open_player", language: language))

                let subtitleText: String? = if !track.subtitle.isEmpty {
                    track.subtitle
                } else if !track.isPlaying {
                    L10n.string("notch.music.paused", language: language)
                } else {
                    nil
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: track.title)
                        .font(NotchType.title)
                        .foregroundStyle(NotchInk.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(verbatim: subtitleText ?? " ")
                        .font(NotchType.calloutMedium)
                        .foregroundStyle(contrast == .increased ? NotchInk.primary : Color.white.opacity(0.72))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .opacity(subtitleText == nil ? 0 : 1)
                        .accessibilityHidden(subtitleText == nil)
                }
                .id(track.trackID)
                .contextMenu {
                    Button(L10n.string("notch.music.copy_track", language: language)) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString([track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " — "), forType: .string)
                    }
                }
                .transition(.asymmetric(
                    insertion: reduceMotion ? .opacity : .opacity.combined(with: .offset(x: slideDir * 8)),
                    removal: .identity
                ))
                .frame(maxWidth: .infinity, alignment: .leading)

                NotchMiniSpectrumView(
                    tint: accentNSColor, isPlaying: track.isPlaying, reduceMotion: reduceMotion,
                    barWidth: 2.5, spacing: SaumSpace.xxs, maxHeight: 16,
                    track: track, lyrics: activeLyrics
                )
                .frame(width: 22, height: 18)
                .modifier(NotchOptionalMatchedGeometry(id: "notch.nowPlaying.spectrum", namespace: matchedNamespace))
            }
            .background(alignment: .leading) {
                NotchArtworkBloom(
                    tint: accentColor, isPlaying: track.isPlaying, reduceMotion: reduceMotion,
                    topBarHeight: topBarHeight, earRadius: earRadius
                )
            }

            if track.duration > 1.0 {
                NotchNowPlayingScrubberRow(
                    track: track, language: language, canSeek: canSeek,
                    liveFraction: liveFraction, displayedElapsed: displayedElapsed, reduceMotion: reduceMotion,
                    dragScrubFraction: $dragScrubFraction, onSeek: onSeek
                )
                .id(MusicRecordingKey(track))
                .transition(.identity)
                .zIndex(1)
            }

            ZStack {
                if showLyrics {
                    Group {
                        if activeLyrics != nil || track.liveLyric != nil {
                            NotchAppleMusicLyricsStage(
                                track: track, lyrics: activeLyrics,
                                externalScrubElapsed: dragScrubFraction.map { $0 * track.duration },
                                language: language, canSeek: canSeek, reduceMotion: reduceMotion,
                                lyricsRevision: lyricsRevision,
                                onSeekToTime: { seconds in
                                    guard track.duration > 1 else { return }
                                    onSeek(min(max(seconds / track.duration, 0), 1))
                                }
                            )
                        } else if sharedLyrics?.id == recording {
                            Text(verbatim: L10n.string(sharedLyricsFailed ? "notch.lyrics.failed" : "notch.lyrics.empty", language: language))
                                .font(NotchType.callout.weight(.medium))
                                .foregroundStyle(NotchInk.tertiary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .frame(height: 76)
                        } else {
                            HStack(spacing: 8) {
                                NotchLyricInterludeDots(
                                    isPlaying: track.isPlaying,
                                    reduceMotion: reduceMotion
                                )
                                .frame(width: 34, height: 14)
                                Text(verbatim: L10n.string("notch.lyrics.loading", language: language))
                                    .font(NotchType.callout.weight(.medium))
                                    .foregroundStyle(NotchInk.tertiary)
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                            .frame(height: 76)
                        }
                    }
                    .id(MusicRecordingKey(track))
                    .accessibilityIdentifier("notch.music.lyrics")
                    .transition(.identity)
                }
            }
            .frame(height: showLyrics ? 76 : 0)
            .clipped()
            .padding(.bottom, showLyrics ? 0 : -7)
            .allowsHitTesting(showLyrics)

            ZStack {
                HStack(spacing: 20) {
                    Spacer(minLength: 0)
                    NotchTransportButton(kind: .previous, reduceMotion: reduceMotion, label: L10n.string("notch.music.previous", language: language), action: onPreviousTrack)
                    NotchTransportButton(
                        kind: .playPause(isPlaying: track.isPlaying), reduceMotion: reduceMotion,
                        label: L10n.string(track.isPlaying ? "notch.music.pause" : "notch.music.play", language: language),
                        action: onTogglePlayPause
                    )
                    NotchTransportButton(kind: .next, reduceMotion: reduceMotion, label: L10n.string("notch.music.next", language: language), action: onNextTrack)
                    Spacer(minLength: 0)
                }
                if let devicesProvider = audioOutputDevicesProvider,
                   let onSelectDevice = onSelectAudioOutputDevice {
                    HStack {
                        Spacer(minLength: 0)
                        NotchAudioOutputMenuButton(
                            activeSymbolName: activeAudioOutputSymbol,
                            helpText: L10n.string("notch.audio.switch_output", language: language),
                            language: language,
                            isBenchMode: isBenchMode,
                            devicesProvider: devicesProvider,
                            onSelectDevice: onSelectDevice,
                            onMenuPresentationChanged: onAudioOutputMenuPresentationChanged ?? { _ in }
                        )
                    }
                }
            }
            .padding(.top, -2)
            .visualEffect { controls, proxy in
                // Keep the compact card fully lit and fade across the moving bottom edge.
                let room = proxy.bounds(of: .named("notch.surface")).map { $0.maxY - proxy.size.height } ?? 12
                return controls.opacity(max(0, min(1, (room + 4) / 8)))
            }
        }
        .padding(.horizontal, earRadius + 12)
        .padding(.bottom, 12)
        .visualEffect { content, proxy in
            // The shared cover stays outside this layer. Fade the metadata before
            // the moving walls reach the controls or the compact lyric takes over.
            let surface = proxy.bounds(of: .named("notch.surface")) ?? CGRect(origin: .zero, size: proxy.size)
            let horizontalRoom = (surface.width - proxy.size.width + 20) / 20
            let verticalRoom = (surface.height - topBarHeight - 60) / 40
            return content.opacity(max(0, min(1, horizontalRoom, verticalRoom)))
        }
        .onChange(of: track.trackID) { dragScrubFraction = nil }
        .accessibilityIdentifier("notch.now_playing.card")
    }
}

private struct NotchTransportButton: View {
    enum Kind: Equatable {
        case previous
        case playPause(isPlaying: Bool)
        case next
    }

    let kind: Kind
    let reduceMotion: Bool
    let label: String
    let action: () -> Void
    @State private var taps = 0
    @Environment(\.colorSchemeContrast) private var contrast

    private var symbolName: String {
        switch kind {
        case .previous: "backward.fill"
        case .playPause(let isPlaying): isPlaying ? "pause.fill" : "play.fill"
        case .next: "forward.fill"
        }
    }

    var body: some View {
        let direction: CGFloat = switch kind {
        case .previous: -1
        case .playPause: 0
        case .next: 1
        }
        let primary = direction == 0
        let shape = RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
        Button {
            if !primary { taps &+= 1 }
            action()
        } label: {
            ZStack {
                ForEach(primary ? ["play.fill", "pause.fill"] : [symbolName], id: \.self) { symbol in
                    Image(systemName: symbol)
                        .offset(x: symbol == "play.fill" ? 1.2 : 0)
                        .frame(width: 24, height: 24)
                        .scaleEffect(reduceMotion || symbol == symbolName ? 1 : 0.94)
                        .opacity(symbol == symbolName ? 1 : 0)
                }
            }
            .font(NotchType.iconLarge)
            .foregroundStyle(primary ? Color.black : NotchInk.secondary)
            .animation(SaumMotion.Notch.adaptive(SaumMotion.calmEase, reduceMotion: reduceMotion), value: kind)
            .frame(width: primary ? 34 : 36, height: 34)
            .keyframeAnimator(initialValue: CGFloat.zero, trigger: taps) { glyph, pulse in
                let renderPulse = reduceMotion ? 0 : pulse
                glyph
                    .scaleEffect(1 - renderPulse * 0.06)
                    .offset(x: direction * 3.0 * renderPulse)
                    .background(shape.fill(.white.opacity(0.18 * renderPulse)))
            } keyframes: { _ in
                CubicKeyframe(1, duration: 0.08)
                CubicKeyframe(0, duration: 0.18)
            }
            .background {
                if primary {
                    Circle()
                        .fill(LinearGradient(
                            colors: contrast == .increased ? [.white, .white] : [.white, NotchInk.primary, .white.opacity(0.84)],
                            startPoint: .top, endPoint: .bottom
                        ))
                        .overlay { NotchTopLitBorder(shape: Circle(), topOpacity: 0.80, bottomOpacity: 0.18) }
                }
                HoverHighlightBackdrop(
                    cornerRadius: SaumRadius.tile, isCapsule: primary,
                    hoverColor: .white, hoverAlpha: primary ? 0.36 : 0.11
                )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchTactileButtonStyle(pressScale: primary && !reduceMotion ? 0.95 : 1))
        .modifier(NotchMediaFocusRing(shape: RoundedRectangle(cornerRadius: primary ? 17 : SaumRadius.tile, style: .continuous), onLightFace: primary))
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Isolated scrubber row keeps hover state local to this control.
private struct NotchNowPlayingScrubberRow: View {
    let track: NowPlayingTrack
    let language: AppLanguage
    let canSeek: Bool
    let liveFraction: Double
    let displayedElapsed: TimeInterval
    let reduceMotion: Bool
    @Binding var dragScrubFraction: Double?
    let onSeek: (Double) -> Void

    @State private var isHovered = false
    @State private var hoverFraction: Double?
    @FocusState private var isFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let isEngaged = canSeek && (dragScrubFraction != nil || isHovered || isFocused)
        let previewFraction = canSeek && dragScrubFraction == nil ? hoverFraction : nil
        let previewElapsed = previewFraction.map { $0 * track.duration } ?? displayedElapsed
        let remaining = MusicScrubPosition.remaining(duration: track.duration, elapsed: previewElapsed)
        let clockWidth = max(38, CGFloat(NowPlayingTrack.formatClock(track.duration).count) * 7 + 10)
        let clockInk = isEngaged || contrast == .increased ? NotchInk.primary : Color.white.opacity(0.68)
        HStack(spacing: 8) {
            Text(verbatim: (track.usesLyricClock ? "≈" : "") + NowPlayingTrack.formatClock(previewElapsed))
                .font(NotchType.caption)
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(clockInk)
                .frame(width: clockWidth, alignment: .leading)

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                SaumSeamBar(
                    progress: CGFloat(liveFraction),
                    barHeight: isEngaged ? SaumSeam.engagedHeight : SaumSeam.standardHeight,
                    trackOpacity: isEngaged ? SaumSeam.engagedTrackOpacity : SaumSeam.trackOpacity,
                    leadingColor: Color.white.opacity(contrast == .increased ? 1 : (isEngaged ? 0.88 : 0.72)),
                    trailingColor: isEngaged || contrast == .increased ? .white : NotchInk.primary,
                    gleamIntensity: 1
                )
                .frame(height: 24)
                .overlay(alignment: .leading) {
                    if isEngaged {
                        // Preview follows the pointer. During a fine scrub only the gesture's
                        // adjusted fraction is authoritative, even if the pointer leaves the track.
                        let diameter: CGFloat = min(w, 10)
                        let x = w * CGFloat(previewFraction ?? liveFraction) - diameter / 2
                        Circle()
                            .fill(.white)
                            .overlay { Circle().strokeBorder(.black.opacity(0.32), lineWidth: SaumStroke.hairline) }
                            .frame(width: diameter, height: diameter)
                            .offset(x: min(w - diameter, max(0, x)))
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                }
                .animation(reduceMotion || dragScrubFraction != nil ? nil : SaumMotion.calmEase, value: liveFraction)
                .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: isEngaged)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard canSeek else { return }
                    switch phase {
                    case .active(let location):
                        hoverFraction = min(max(Double(location.x / w), 0), 1)
                        if !isHovered { isHovered = true }
                    case .ended:
                        hoverFraction = nil
                        isHovered = false
                    }
                }
                .onChange(of: canSeek) { _, enabled in
                    if !enabled {
                        hoverFraction = nil
                        isHovered = false
                        dragScrubFraction = nil
                    }
                }
                .modifier(MusicScrubGesture(width: w, fraction: $dragScrubFraction, hover: $hoverFraction, onSeek: onSeek))
                .help(L10n.string("notch.music.scrub_help", language: language))
            }
            .frame(height: 24)
            .padding(.vertical, -4)
            // The Canvas fill and pointer coordinates both measure from the physical left.
            .environment(\.layoutDirection, .leftToRight)
            .allowsHitTesting(canSeek)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: L10n.string("notch.music.progress", language: language)))
            .accessibilityValue(Text(verbatim: (canSeek && track.duration > 0) ? "\(NowPlayingTrack.formatClock(displayedElapsed)) / \(NowPlayingTrack.formatClock(track.duration))" : ""))
            .accessibilityHint(Text(verbatim: (canSeek && track.duration > 0) ? L10n.string("notch.music.progress_hint", language: language) : ""))
            .accessibilityAdjustableAction { direction in
                guard canSeek, track.duration > 0 else { return }
                let current = dragScrubFraction.map { $0 * track.duration } ?? displayedElapsed
                switch direction {
                case .increment: onSeek(min(max((current + 5) / track.duration, 0), 1))
                case .decrement: onSeek(min(max((current - 5) / track.duration, 0), 1))
                @unknown default: break
                }
            }
            .focusable(canSeek && track.duration > 0)
            .focused($isFocused)
            .focusEffectDisabled()
            .overlay {
                if isFocused && canSeek {
                    Capsule().strokeBorder(NotchInk.secondary, lineWidth: SaumStroke.regular)
                        .allowsHitTesting(false)
                }
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                guard canSeek, track.duration > 0, dragScrubFraction == nil,
                      press.modifiers.isDisjoint(with: [.command, .control, .shift]) else { return .ignored }
                let step: Double = press.modifiers.contains(.option) ? 1 : 5
                hoverFraction = nil
                let target = displayedElapsed + (press.key == .leftArrow ? -step : step)
                onSeek(min(max(target / track.duration, 0), 1))
                return .handled
            }
            .disabled(!(canSeek && track.duration > 0))

            Text(verbatim: "-\(NowPlayingTrack.formatClock(remaining))")
                .font(NotchType.caption)
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(clockInk)
                .frame(width: clockWidth, alignment: .trailing)
        }
    }
}

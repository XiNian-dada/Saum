import AppKit
import QuartzCore
import SwiftUI
import SaumCore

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
                tint: tint, fractions: fractions, restingFractions: Self.restingFractions,
                barWidth: barWidth, spacing: spacing, maxHeight: maxHeight, playback: isPlaying ? 1 : 0
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: isPlaying)
            .opacity(isPlaying ? 1 : 0.48)
            .animation(.easeOut(duration: 0.15), value: isPlaying)
        }
    }

    /// Computes a smooth `0...1` vocal presence envelope from timed lyrics when available
    /// It gently amplifies during active sung phrases and settles during interludes with no extra permissions.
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

    var body: some View {
        let radius = cornerRadius ?? max(4.5, size * 0.25)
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
                    colors: [Color.white.opacity(0.14), accentColor.opacity(0.24)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: sourceSymbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.68))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
        )
    }
}

struct NotchOptionalMatchedGeometry: ViewModifier {
    let id: String
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedGeometryEffect(id: id, in: namespace)
        } else {
            content
        }
    }
}

/// Pure black Apple Dynamic Island Now Playing player card with pause artwork compression,
/// interactive liquid progress scrubber, 3-line pure-white Apple Music lyrics,
/// and tactile transport controls.
struct NotchNowPlayingCardView: View {
    let track: NowPlayingTrack
    let artwork: NSImage?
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

    private var accentColor: Color { Color(nsColor: accentNSColor) }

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
        let earContent = max(80, ceil(14 + 5.5 + titleWidth + 6))
        let centerSpacer = hasHardwareNotch ? notchWidth + 16 : 8
        return min(maxWidth, centerSpacer + 2 * (earRadius + 12 + earContent))
    }

    var body: some View {
        let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
        let liveFraction = dragScrubFraction ?? track.progressFraction(at: clockTick)
        let displayedElapsed = dragScrubFraction.map { $0 * track.duration } ?? track.estimatedElapsed(at: clockTick)
        let displayedRemaining = max(0, floor(track.duration) - floor(max(0, displayedElapsed)))
        let canSeek = track.canSeek && track.duration > 1.0
        let slideDir: CGFloat = skipDirection >= 0 ? 1 : -1

        VStack(alignment: .leading, spacing: 7) {
            // Top flanking header bar (aligned with physical hardware notch)
            HStack(spacing: 0) {
                Button(action: onOpenPlayer) {
                    HStack(spacing: 5.5) {
                        Image(systemName: track.source.symbolName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(accentColor)
                        Text(verbatim: track.source.name(in: language))
                            .font(NotchType.callout.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.86))
                            .lineLimit(1)
                            .minimumScaleFactor(0.88)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(NotchTactileButtonStyle())
                .help(L10n.string("notch.music.open_player", language: language))
                .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.10))
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()
                    .frame(width: hasHardwareNotch ? notchWidth + 16 : 8)

                HStack(spacing: 5) {
                    Spacer(minLength: 0)

                    // Quick Apple Music Lyrics Toggle
                    Button(action: onToggleLyrics) {
                        Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(showLyrics ? accentColor : NotchInk.secondary)
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .frame(width: 22, height: 22)
                            .background(
                                ZStack {
                                    Circle().fill(showLyrics ? accentColor.opacity(0.22) : NotchSurface.controlFill)
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                                }
                            )
                            .overlay(
                                NotchTopLitBorder(
                                    shape: Circle(),
                                    topOpacity: showLyrics ? 0.20 : NotchSurface.controlTopRimOpacity,
                                    bottomOpacity: NotchSurface.controlBottomRimOpacity
                                )
                            )
                            .clipShape(Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .help(L10n.string("notch.music.toggle_lyrics", language: language))
                    .accessibilityLabel(L10n.string("notch.music.toggle_lyrics", language: language))

                    NotchCircleIconButton(
                        systemName: "calendar",
                        helpText: L10n.string("notch.music.open_agenda", language: language),
                        action: onOpenAgenda
                    )

                    NotchCircleIconButton(
                        systemName: "chevron.up",
                        fontSize: 10,
                        helpText: L10n.string("notch.action.collapse", language: language),
                        action: onCollapse
                    )
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: topBarHeight)

            // Hero Track Row: Cover with Apple pause-compression + Directional Track Metadata + Live GPU Spectrum
            HStack(alignment: .center, spacing: 13) {
                Button(action: onOpenPlayer) {
                    ZStack {
                        if let artwork {
                            Image(nsImage: artwork)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fill)
                                .id(ObjectIdentifier(artwork))
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                        } else {
                            LinearGradient(
                                colors: [Color.white.opacity(0.14), accentColor.opacity(0.22)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: track.source.symbolName)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.62))
                        }
                    }
                    .id(track.trackID)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(x: slideDir * 12)).combined(with: .scale(scale: 0.94)),
                        removal: .opacity.combined(with: .offset(x: -slideDir * 10)).combined(with: .scale(scale: 0.94))
                    ))
                    .animation(reduceMotion ? nil : SaumMotion.Notch.content, value: track.trackID)
                    .animation(reduceMotion ? nil : SaumMotion.Notch.content, value: artwork.map(ObjectIdentifier.init))
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                    )
                    .modifier(NotchOptionalMatchedGeometry(id: "notch.nowPlaying.artwork", namespace: matchedNamespace))
                    .scaleEffect(track.isPlaying || reduceMotion ? 1.0 : 0.94)
                    .opacity(track.isPlaying ? 1.0 : 0.80)
                    .animation(reduceMotion ? .easeOut(duration: 0.15) : SaumMotion.Notch.emphasis, value: track.isPlaying)
                    .frame(width: 48, height: 48)
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.95))
                .overlay(HoverHighlightBackdrop(cornerRadius: 12, hoverColor: .white, hoverAlpha: 0.12).allowsHitTesting(false))
                .help(L10n.string("notch.music.open_player", language: language))

                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: track.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.97))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !track.subtitle.isEmpty {
                        Text(verbatim: track.subtitle)
                            .font(NotchType.callout.weight(.medium))
                            .foregroundStyle(.white.opacity(0.56))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else if !track.isPlaying {
                        Text(verbatim: L10n.string("notch.music.paused", language: language))
                            .font(NotchType.callout.weight(.medium))
                            .foregroundStyle(.white.opacity(0.52))
                            .lineLimit(1)
                    }
                }
                .id(track.trackID)
                .contextMenu {
                    Button(L10n.string("notch.music.copy_track", language: language)) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString([track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " — "), forType: .string)
                    }
                }
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(x: slideDir * 12)).combined(with: .scale(scale: 0.97, anchor: .leading)),
                    removal: .opacity.combined(with: .offset(x: -slideDir * 10))
                ))
                .frame(maxWidth: .infinity, alignment: .leading)

                let activeLyrics: SongLyrics? = {
                    let rec = MusicRecordingKey(track)
                    return sharedLyrics?.id == rec ? sharedLyrics?.lyrics : nil
                }()
                NotchMiniSpectrumView(
                    tint: accentNSColor,
                    isPlaying: track.isPlaying,
                    reduceMotion: reduceMotion,
                    barWidth: 2.5,
                    spacing: 2.4,
                    maxHeight: 16,
                    track: track,
                    lyrics: activeLyrics
                )
                .frame(width: 22, height: 18)
                .modifier(NotchOptionalMatchedGeometry(id: "notch.nowPlaying.spectrum", namespace: matchedNamespace))
            }

            // Interactive Progress Scrubber
            if track.duration > 1.0 {
                NotchNowPlayingScrubberRow(
                    track: track,
                    language: language,
                    canSeek: canSeek,
                    liveFraction: liveFraction,
                    displayedElapsed: displayedElapsed,
                    displayedRemaining: displayedRemaining,
                    accentColor: accentColor,
                    reduceMotion: reduceMotion,
                    dragScrubFraction: $dragScrubFraction,
                    onSeek: onSeek
                )
            }

            // Apple Music Synchronized 3-Line Lyrics Stage
            if showLyrics {
                Group {
                    let recording = MusicRecordingKey(track)
                    let lyrics = sharedLyrics?.id == recording ? sharedLyrics?.lyrics : nil
                    if lyrics != nil || track.liveLyric != nil {
                        NotchAppleMusicLyricsStage(
                            track: track, lyrics: lyrics,
                            externalScrubElapsed: dragScrubFraction.map { $0 * track.duration },
                            accentNSColor: accentNSColor, language: language, canSeek: canSeek, reduceMotion: reduceMotion,
                            onSeekToTime: { seconds in
                                guard track.duration > 1 else { return }
                                onSeek(min(max(seconds / track.duration, 0), 1))
                            }
                        )
                    } else if sharedLyrics?.id == recording {
                        Text(verbatim: L10n.string(sharedLyricsFailed ? "notch.lyrics.failed" : "notch.lyrics.empty", language: language))
                            .font(NotchType.callout.weight(.medium))
                            .foregroundStyle(.white.opacity(0.48))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .frame(height: 76)
                    } else {
                        HStack(spacing: 8) {
                            NotchLyricInterludeDots(
                                tint: accentNSColor,
                                isPlaying: track.isPlaying,
                                reduceMotion: reduceMotion
                            )
                            .frame(width: 34, height: 14)
                            Text(verbatim: L10n.string("notch.lyrics.loading", language: language))
                                .font(NotchType.callout.weight(.medium))
                                .foregroundStyle(.white.opacity(0.50))
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .frame(height: 76)
                    }
                }
                .accessibilityIdentifier("notch.music.lyrics")
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 5)))
            }

            // Centered Plush Apple Dynamic Island Transport Controls (soft-rounded sculpted glyphs, zero sharp tips)
            ZStack {
                HStack(spacing: 20) {
                    Spacer(minLength: 0)
                    NotchTransportButton(
                        kind: .previous, reduceMotion: reduceMotion,
                        label: L10n.string("notch.music.previous", language: language), action: onPreviousTrack
                    )
                    NotchTransportButton(
                        kind: .playPause(isPlaying: track.isPlaying), reduceMotion: reduceMotion,
                        label: L10n.string(track.isPlaying ? "notch.music.pause" : "notch.music.play", language: language),
                        action: onTogglePlayPause
                    )
                    NotchTransportButton(
                        kind: .next, reduceMotion: reduceMotion,
                        label: L10n.string("notch.music.next", language: language), action: onNextTrack
                    )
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
        }
        .padding(.horizontal, earRadius + 12)
        .padding(.bottom, 12)
        .accessibilityIdentifier("notch.now_playing.card")
    }

    static func previewSyncedLyrics(for track: NowPlayingTrack, language: AppLanguage) -> SongLyrics? {
        let isZh = AppLanguage.resolveCode(for: language) == "zh-Hans"
        let baseMs = max(0, Int((track.elapsedAtSnapshot - 0.9) * 1000))
        func yrcLine(offsetMs: Int, tokens: [(String, Int)]) -> String {
            let lineStart = baseMs + offsetMs
            let totalDur = tokens.reduce(0) { $0 + $1.1 }
            var cursor = lineStart
            var body = "[\(lineStart),\(totalDur)]"
            for (tok, dur) in tokens {
                body += "(\(cursor),\(dur),0)\(tok)"
                cursor += dur
            }
            return body
        }
        let yrc: String = isZh
            ? [
                yrcLine(offsetMs: 0, tokens: [("末", 260), ("班", 240), ("车", 320), ("沿", 300), ("着", 260), ("海", 480), ("岸", 560), ("驶", 340), ("过", 620)]),
                yrcLine(offsetMs: 3400, tokens: [("夜", 280), ("色", 260), ("沿", 240), ("着", 240), ("霓", 360), ("虹", 420), ("温", 320), ("柔", 380), ("倾", 320), ("洒", 560)]),
                yrcLine(offsetMs: 6800, tokens: [("风", 360), ("穿", 280), ("过", 260), ("空", 340), ("旷", 380), ("的", 220), ("午", 320), ("夜", 360), ("街", 340), ("道", 580)])
            ].joined(separator: "\n")
            : [
                yrcLine(offsetMs: 0, tokens: [("Waiting ", 460), ("in ", 220), ("a ", 180), ("car ", 560), ("by ", 280), ("the ", 240), ("neon ", 540), ("shore", 720)]),
                yrcLine(offsetMs: 3400, tokens: [("Waiting ", 460), ("for ", 240), ("a ", 180), ("ride ", 560), ("in ", 240), ("the ", 220), ("dark", 780)]),
                yrcLine(offsetMs: 6800, tokens: [("The ", 240), ("city ", 460), ("is ", 260), ("my ", 320), ("church ", 580), ("tonight", 820)])
            ].joined(separator: "\n")
        return SongLyrics(wordTimed: yrc)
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

    private var direction: CGFloat {
        switch kind {
        case .previous: -1
        case .playPause: 0
        case .next: 1
        }
    }

    private var symbolName: String {
        switch kind {
        case .previous: "backward.fill"
        case .playPause(let isPlaying): isPlaying ? "pause.fill" : "play.fill"
        case .next: "forward.fill"
        }
    }

    var body: some View {
        let direction = self.direction
        let primary = direction == 0
        let shape = RoundedRectangle(cornerRadius: primary ? 17 : 10, style: .continuous)
        Button {
            taps &+= 1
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
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(primary ? Color.black.opacity(0.92) : Color.white.opacity(0.86))
                .animation(.easeInOut(duration: reduceMotion ? 0.15 : 0.22), value: kind)
                .frame(width: primary ? 34 : 36, height: 34)
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: taps) { glyph, pulse in
                    glyph
                        .scaleEffect(reduceMotion ? 1 : 1 - pulse * 0.14)
                        .offset(x: reduceMotion ? 0 : direction * 3.0 * pulse)
                        .background(shape.fill(.white.opacity(0.18 * pulse)))
                } keyframes: { _ in
                    CubicKeyframe(1, duration: 0.08)
                    CubicKeyframe(0, duration: 0.18)
                }
                .background(shape.fill(primary ? Color.white.opacity(0.94) : Color.clear))
                .background(HoverHighlightBackdrop(cornerRadius: 10, hoverColor: .white, hoverAlpha: 0.11))
                .clipShape(shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Isolated scrubber row so local hover transitions do not invalidate the whole Now Playing card.
private struct NotchNowPlayingScrubberRow: View {
    let track: NowPlayingTrack
    let language: AppLanguage
    let canSeek: Bool
    let liveFraction: Double
    let displayedElapsed: TimeInterval
    let displayedRemaining: TimeInterval
    let accentColor: Color
    let reduceMotion: Bool
    @Binding var dragScrubFraction: Double?
    let onSeek: (Double) -> Void

    @State private var isHovered = false
    @State private var hoverFraction: Double?

    var body: some View {
        let isEngaged = canSeek && (dragScrubFraction != nil || isHovered)
        let previewElapsed = dragScrubFraction == nil ? hoverFraction.map { $0 * track.duration } ?? displayedElapsed : displayedElapsed
        HStack(spacing: 8) {
            Text(verbatim: (track.usesLyricClock ? "≈" : "") + NowPlayingTrack.formatClock(previewElapsed))
                .font(NotchType.caption)
                .monospacedDigit()
                .foregroundStyle(.white.opacity(isEngaged ? 0.84 : 0.60))
                .frame(width: max(34, CGFloat(NowPlayingTrack.formatClock(track.duration).count) * 7 + 9), alignment: .leading)

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                SaumSeamBar(
                    progress: CGFloat(liveFraction),
                    barHeight: isEngaged ? SaumSeam.engagedHeight : SaumSeam.standardHeight,
                    trackOpacity: isEngaged ? SaumSeam.engagedTrackOpacity : SaumSeam.trackOpacity,
                    leadingColor: Color.white.opacity(isEngaged ? 0.96 : 0.84),
                    trailingColor: Color.white.opacity(isEngaged ? 0.96 : 0.84),
                    gleamIntensity: 0
                )
                .frame(height: 16)
                .overlay(alignment: .leading) {
                    if let hoverFraction, canSeek {
                        Rectangle().fill(.white.opacity(0.48))
                            .frame(width: 1, height: 12)
                            .offset(x: min(w - 1, max(0, w * hoverFraction)))
                            .allowsHitTesting(false)
                    }
                }
                .animation(
                    (reduceMotion || dragScrubFraction != nil) ? nil : .linear(duration: 0.25),
                    value: liveFraction
                )
                .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: isEngaged)
                .contentShape(Rectangle())
                .onHover { hovering in
                    guard canSeek else { return }
                    isHovered = hovering
                }
                .onContinuousHover { phase in
                    guard canSeek else { return }
                    switch phase {
                    case .active(let location): hoverFraction = min(max(Double(location.x / w), 0), 1)
                    case .ended: hoverFraction = nil
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            dragScrubFraction = min(max(Double(val.location.x / w), 0), 1)
                        }
                        .onEnded { val in
                            let target = min(max(Double(val.location.x / w), 0), 1)
                            dragScrubFraction = nil
                            onSeek(target)
                        }
                )
            }
            .frame(height: 16)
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
            .onKeyPress(.leftArrow) {
                guard canSeek, track.duration > 0 else { return .ignored }
                onSeek(min(max((displayedElapsed - 5) / track.duration, 0), 1))
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard canSeek, track.duration > 0 else { return .ignored }
                onSeek(min(max((displayedElapsed + 5) / track.duration, 0), 1))
                return .handled
            }
            .disabled(!(canSeek && track.duration > 0))

            Text(verbatim: "-\(NowPlayingTrack.formatClock(displayedRemaining))")
                .font(NotchType.caption)
                .monospacedDigit()
                .foregroundStyle(.white.opacity(isEngaged ? 0.84 : 0.60))
                .appleNumericRoll(value: floor(displayedRemaining))
                .frame(minWidth: 38, alignment: .trailing)
        }
    }
}

/// Deterministic offline vibrant album cover generator for Settings Preview and README showcase GIFs.
@MainActor
enum NotchNowPlayingArtworkFactory {
    static func previewCover(variant: Int = 0) -> (image: NSImage, accent: NSColor) {
        let side = 128
        let size = NSSize(width: side, height: side)
        let accent = variant == 0
            ? NSColor(red: 0.98, green: 0.38, blue: 0.56, alpha: 1.0)
            : NSColor(red: 0.22, green: 0.86, blue: 0.66, alpha: 1.0)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let gfx = NSGraphicsContext(bitmapImageRep: rep) else {
            return (NSImage(size: size), accent)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gfx
        let rect = NSRect(origin: .zero, size: size)
        let colors: [NSColor] = variant == 0
            ? [
                NSColor(red: 0.96, green: 0.28, blue: 0.48, alpha: 1.0),
                NSColor(red: 0.56, green: 0.24, blue: 0.94, alpha: 1.0),
                NSColor(red: 0.14, green: 0.12, blue: 0.34, alpha: 1.0)
            ]
            : [
                NSColor(red: 0.16, green: 0.80, blue: 0.62, alpha: 1.0),
                NSColor(red: 0.14, green: 0.44, blue: 0.92, alpha: 1.0),
                NSColor(red: 0.08, green: 0.14, blue: 0.28, alpha: 1.0)
            ]
        NSGradient(colors: colors)?.draw(in: rect, angle: -42)
        // Subtle luminous disc motif reminiscent of modern Apple Music Spatial covers
        NSColor.white.withAlphaComponent(0.18).setFill()
        NSBezierPath(ovalIn: NSRect(x: 24, y: 24, width: 80, height: 80)).fill()
        NSColor.white.withAlphaComponent(0.32).setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: 34, y: 34, width: 60, height: 60))
        ring.lineWidth = 2.0
        ring.stroke()
        if let sym = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 34, weight: .semibold).applying(.init(hierarchicalColor: .white))) {
            sym.draw(in: NSRect(x: 45, y: 43, width: 38, height: 42))
        }
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: size)
        img.addRepresentation(rep)
        return (img, accent)
    }
}

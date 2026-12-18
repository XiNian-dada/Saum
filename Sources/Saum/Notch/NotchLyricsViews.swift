import AppKit
import SwiftUI
import SaumCore

/// Pure SwiftUI GPU 3-dot Apple Music instrumental interlude breathing wave (zero SwiftUI timers).
struct NotchLyricInterludeDots: View {
    let tint: NSColor
    let isPlaying: Bool
    let reduceMotion: Bool
    var dotSize: CGFloat = 6
    var spacing: CGFloat = 6

    @State private var pulsing = false

    private var dotColor: Color {
        _ = tint
        return .white
    }

    var body: some View {
        let shouldPulse = isPlaying && !reduceMotion && pulsing
        HStack(spacing: spacing) {
            ForEach(0..<3, id: \.self) { idx in
                Circle()
                    .fill(dotColor)
                    .frame(width: dotSize, height: dotSize)
                    .scaleEffect(reduceMotion ? 1.0 : (shouldPulse ? 1.16 : 0.94))
                    .opacity(reduceMotion ? (isPlaying ? 0.78 : 0.40) : (isPlaying ? (shouldPulse ? 0.92 : 0.36) : 0.40))
                    .animation(
                        shouldPulse
                            ? .easeInOut(duration: 0.72).repeatForever(autoreverses: true).delay(Double(idx) * 0.20)
                            : (reduceMotion ? nil : .easeOut(duration: 0.16)),
                        value: shouldPulse
                    )
            }
        }
        .onAppear {
            pulsing = isPlaying && !reduceMotion
        }
        .onChange(of: isPlaying) { _, playing in
            pulsing = playing && !reduceMotion
        }
        .onChange(of: reduceMotion) { _, rm in
            pulsing = isPlaying && !rm
        }
        .onDisappear {
            pulsing = false
        }
    }
}

/// Pure GPU compositor transition (scale + vertical glide + opacity, zero `.blur()` filter toggle)
/// so Metal `Canvas` word-timed lyrics never switch offscreen rasterization or flash on line exit.
private struct LyricDepthModifier: ViewModifier {
    let offsetY: CGFloat
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale, anchor: .center)
            .offset(y: offsetY)
            .opacity(opacity)
    }
}

private extension AnyTransition {
    static var appleMusicRailEdge: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: LyricDepthModifier(offsetY: 26, scale: 0.96, opacity: 0.0),
                identity: LyricDepthModifier(offsetY: 0, scale: 1.0, opacity: 1.0)
            ),
            removal: .modifier(
                active: LyricDepthModifier(offsetY: -26, scale: 0.96, opacity: 0.0),
                identity: LyricDepthModifier(offsetY: 0, scale: 1.0, opacity: 1.0)
            )
        )
    }

    static var compactChinLyricLine: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: LyricDepthModifier(offsetY: 13, scale: 0.96, opacity: 0.0),
                identity: LyricDepthModifier(offsetY: 0, scale: 1.0, opacity: 1.0)
            ).animation(SaumMotion.Notch.content),
            removal: .modifier(
                active: LyricDepthModifier(offsetY: -13, scale: 0.96, opacity: 0.0),
                identity: LyricDepthModifier(offsetY: 0, scale: 1.0, opacity: 1.0)
            ).animation(SaumMotion.Notch.exit)
        )
    }
}

private struct LyricRailItem: Identifiable {
    enum Kind {
        case text(String, words: [SongLyrics.Word], seekTime: TimeInterval?)
        case interlude(showIntroLabel: Bool)
    }

    let id: String
    let slot: Int // -1 = previous, 0 = active, +1 = next
    let kind: Kind

    var slotID: String { String(slot) }
}

/// The stage wakes at line boundaries with Apple Music continuous vertical rail glide.
/// Every lyric line keeps a stable view identity across Next -> Active -> Previous so lines physically
/// roll upward in unison instead of fading out and re-materializing in disconnected slots.
struct NotchAppleMusicLyricsStage: View {
    let track: NowPlayingTrack
    let lyrics: SongLyrics?
    let externalScrubElapsed: TimeInterval?
    let accentNSColor: NSColor
    let language: AppLanguage
    let canSeek: Bool
    let reduceMotion: Bool
    var availableWidth: CGFloat? = nil
    let onSeekToTime: (TimeInterval) -> Void

    @State private var syncNow = Date()
    @State private var nextRailLineID: String?
    @State private var railSettlesAt: TimeInterval = 0
    @State private var stageWidth: CGFloat?

    private var resolvedStageWidth: CGFloat {
        stageWidth ?? availableWidth ?? NotchTimedLyricLine.defaultMaxWidth
    }

    private static let railMotionDuration: TimeInterval = 0.30

    private var lyricHighlightColor: Color { Color(nsColor: NotchLyricHighlightColor.resolve(accentNSColor)) }
    private var railAnimation: Animation {
        if externalScrubElapsed != nil {
            return .easeOut(duration: 0.14)
        }
        return reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: Self.railMotionDuration, bounce: 0.0)
    }

    private struct SyncTaskKey: Equatable {
        let trackID: String
        let snapshot: Date
        let elapsed: TimeInterval
        let isPlaying: Bool
        let duration: TimeInterval
        let hasWords: Bool
        let lineCount: Int
    }

    private var currentElapsed: TimeInterval {
        externalScrubElapsed ?? track.estimatedElapsed(at: syncNow)
    }

    var body: some View {
        let frame = track.duration > 1.0 ? lyrics?.frame(at: currentElapsed, trackDuration: track.duration) : nil

        Group {
            if let cue = track.liveLyric, externalScrubElapsed == nil {
                railStage(items: liveCueRailItems(cue: cue, frame: frame), stateKey: "\(track.trackID):cue:\(cue.index)")
            } else if let frame {
                let key = frame.isInterlude
                    ? "\(track.trackID):gap:\(Int((frame.lineStart * 10).rounded()))"
                    : "\(track.trackID):line:\(frame.activeIndex ?? -1)"
                railStage(items: syncedRailItems(frame), stateKey: key)
            } else if let lyrics, lyrics.lines.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    Text(verbatim: lyrics.plain)
                        .font(NotchType.body.weight(.medium))
                        .multilineTextAlignment(.center)
                        .lineSpacing(3.0)
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 4)
                        .contextMenu {
                            Button(L10n.string("notch.lyrics.copy", language: language)) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(lyrics.plain, forType: .string)
                            }
                        }
                }
                .id(track.trackID)
            } else if lyrics != nil {
                NotchLyricInterludeDots(
                    tint: accentNSColor,
                    isPlaying: track.isPlaying,
                    reduceMotion: reduceMotion
                )
                .frame(width: 34, height: 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: 76, alignment: .center)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            guard newWidth > 0 else { return }
            if stageWidth.map({ abs($0 - newWidth) > 0.5 }) ?? true {
                stageWidth = newWidth
            }
        }
        .clipped()
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .white, location: 0.06),
                    .init(color: .white, location: 0.93),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .task(id: SyncTaskKey(
            trackID: track.trackID,
            snapshot: track.snapshotDate, elapsed: track.elapsedAtSnapshot, isPlaying: track.isPlaying,
            duration: track.duration, hasWords: lyrics?.lines.first?.words.isEmpty == false, lineCount: lyrics?.lines.count ?? 0
        )) {
            syncNow = Date()
            guard track.isPlaying, track.duration > 1, let lyrics, !lyrics.lines.isEmpty else { return }
            while !Task.isCancelled {
                let elapsed = track.estimatedElapsed(at: Date())
                guard elapsed < track.duration,
                      let wake = lyrics.frame(at: elapsed, trackDuration: track.duration)?.nextWakeTime,
                      wake > elapsed, wake <= track.duration else { return }
                // Add an 8ms past-boundary cushion so macOS timer coalescing never wakes early and double-fires.
                let delay = max(0.012, wake - elapsed + 0.008)
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                withAnimation(railAnimation) {
                    syncNow = Date()
                }
            }
        }
    }

    private func matchedWords(for cueText: String, near frame: SongLyrics.Frame?) -> [SongLyrics.Word] {
        lyrics?.matchedWords(displaying: cueText, at: currentElapsed, near: frame?.activeIndex) ?? []
    }

    private func liveCueRailItems(cue: PlayerLyricCue, frame: SongLyrics.Frame?) -> [LyricRailItem] {
        var items: [LyricRailItem] = []
        if let prev = cue.previous ?? frame?.previousText, !prev.isEmpty {
            items.append(LyricRailItem(
                id: "\(track.trackID):cue:\(cue.index - 1)",
                slot: -1,
                kind: .text(prev, words: [], seekTime: frame?.previousIndex.flatMap { index in
                    guard let lyrics, lyrics.lines.indices.contains(index), lyrics.lines[index].text == prev else { return nil }
                    return lyrics.lines[index].time
                })
            ))
        }
        let words = matchedWords(for: cue.text, near: frame)
        items.append(LyricRailItem(
            id: "\(track.trackID):cue:\(cue.index)",
            slot: 0,
            kind: .text(cue.text, words: words, seekTime: nil)
        ))
        if let next = cue.next ?? frame?.nextText, !next.isEmpty {
            items.append(LyricRailItem(
                id: "\(track.trackID):cue:\(cue.index + 1)",
                slot: 1,
                kind: .text(next, words: [], seekTime: next == frame?.nextText ? frame?.nextTime : nil)
            ))
        }
        return items
    }

    private func syncedRailItems(_ frame: SongLyrics.Frame) -> [LyricRailItem] {
        var items: [LyricRailItem] = []
        if let prev = frame.previousText, !prev.isEmpty {
            let prevID = frame.previousIndex.map { "\(track.trackID):line:\($0)" }
                ?? "\(track.trackID):prev:\(prev)"
            items.append(LyricRailItem(
                id: prevID,
                slot: -1,
                kind: .text(prev, words: [], seekTime: frame.previousIndex.flatMap { index in
                    guard let lyrics, lyrics.lines.indices.contains(index) else { return nil }
                    return lyrics.lines[index].time
                })
            ))
        }
        if frame.isInterlude {
            items.append(LyricRailItem(
                id: "\(track.trackID):gap:\(Int((frame.lineStart * 10).rounded()))",
                slot: 0,
                kind: .interlude(showIntroLabel: frame.previousText == nil)
            ))
        } else if let active = frame.activeText, !active.isEmpty {
            let words = frame.activeIndex.flatMap { lyrics?.lines[$0].words } ?? []
            let activeID = frame.activeIndex.map { "\(track.trackID):line:\($0)" }
                ?? "\(track.trackID):active:\(active)"
            items.append(LyricRailItem(
                id: activeID,
                slot: 0,
                kind: .text(active, words: words, seekTime: nil)
            ))
        }
        if let next = frame.nextText, !next.isEmpty {
            let nextID = frame.nextIndex.map { "\(track.trackID):line:\($0)" }
                ?? "\(track.trackID):next:\(next)"
            items.append(LyricRailItem(
                id: nextID,
                slot: 1,
                kind: .text(next, words: [], seekTime: frame.nextTime)
            ))
        }
        return items
    }

    private func isActiveItemMultiline(in items: [LyricRailItem]) -> Bool {
        let slotWidth = resolvedStageWidth
        guard let active = items.first(where: { $0.slot == 0 }) else { return false }
        guard case .text(let text, let words, _) = active.kind else { return false }
        if !words.isEmpty {
            return NotchTimedLyricLine.estimatedIsMultiline(words: words, maxWidth: slotWidth)
        }
        let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 17, weight: .bold)]).width
        return width > max(120, slotWidth - 8)
    }

    @ViewBuilder
    private func railStage(items: [LyricRailItem], stateKey: String) -> some View {
        // The edge transition enters from below and exits above. Only a single forward
        // step follows that path. Reversals and seeks would sweep rows through one another.
        // A forward step immediately after another change can still meet those conditions.
        // Let the rail settle before reusing that path so transient rows cannot pile up.
        let isForwardStep = stateKey == nextRailLineID && externalScrubElapsed == nil
            && ProcessInfo.processInfo.systemUptime >= railSettlesAt
        let upcomingLineID = items.first(where: { $0.slot == 1 })?.id
        // Reduce Motion keeps the same focusable row at each position. Only its text crossfades.
        let slotStride: CGFloat = reduceMotion ? 29 : (isActiveItemMultiline(in: items) ? 33 : 26)
        ZStack(alignment: .center) {
            ForEach(items, id: reduceMotion ? \.slotID : \.id) { item in
                NotchRailLyricRow(
                    item: item,
                    slotStride: slotStride,
                    track: track,
                    scrub: externalScrubElapsed,
                    accentNSColor: accentNSColor,
                    highlightColor: lyricHighlightColor,
                    language: language,
                    canSeek: canSeek,
                    reduceMotion: reduceMotion,
                    availableWidth: resolvedStageWidth,
                    onSeekToTime: onSeekToTime
                )
                .zIndex(item.slot == 0 ? 2 : 1)
                .transition(reduceMotion ? .opacity : .appleMusicRailEdge)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .animation(railAnimation, value: stateKey)
        .transaction(value: stateKey) { transaction in
            guard !isForwardStep else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .onChange(of: upcomingLineID, initial: true) { _, nextID in
            nextRailLineID = nextID
        }
        .onChange(of: stateKey, initial: true) { _, _ in
            railSettlesAt = ProcessInfo.processInfo.systemUptime + Self.railMotionDuration
        }
    }
}

/// Unified GPU-composited rail row that retains identity as a lyric line glides Next -> Active -> Previous.
private struct NotchRailLyricRow: View {
    let item: LyricRailItem
    let slotStride: CGFloat
    let track: NowPlayingTrack
    let scrub: TimeInterval?
    let accentNSColor: NSColor
    let highlightColor: Color
    let language: AppLanguage
    let canSeek: Bool
    let reduceMotion: Bool
    let availableWidth: CGFloat
    let onSeekToTime: (TimeInterval) -> Void

    @State private var isHovered = false

    var body: some View {
        let isActive = (item.slot == 0)
        let seekTime: TimeInterval? = {
            guard item.slot != 0, canSeek, case .text(_, _, let t) = item.kind else { return nil }
            return t
        }()
        let interactive = (seekTime != nil)
        let isPaused = !track.isPlaying && scrub == nil

        let targetScale: CGFloat = {
            if isActive {
                return (isPaused && !reduceMotion) ? 0.965 : 1.0
            }
            return (isHovered && interactive && !reduceMotion) ? 0.80 : 0.76
        }()

        let targetOpacity: Double = {
            if isActive {
                return isPaused ? 0.76 : 1.0
            }
            if item.slot < 0 {
                return (isHovered && interactive) ? 0.74 : 0.38
            }
            return (isHovered && interactive) ? 0.74 : 0.44
        }()

        rowBody(isActive: isActive, interactive: interactive, seekTime: seekTime)
            .scaleEffect(targetScale, anchor: .center)
            .opacity(targetOpacity)
            .animation(reduceMotion ? .easeOut(duration: 0.14) : .easeOut(duration: 0.16), value: isHovered)
            .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.34, bounce: 0.0), value: isPaused)
            .offset(y: CGFloat(item.slot) * slotStride)
            .allowsHitTesting(true)
            .onChange(of: interactive) { _, canClick in
                if !canClick && isHovered {
                    isHovered = false
                }
            }
    }

    @ViewBuilder
    private func rowBody(isActive: Bool, interactive: Bool, seekTime: TimeInterval?) -> some View {
        switch item.kind {
        case .interlude(let showIntroLabel):
            HStack(spacing: 7) {
                NotchLyricInterludeDots(
                    tint: accentNSColor,
                    isPlaying: track.isPlaying,
                    reduceMotion: reduceMotion
                )
                .frame(width: 34, height: 14)

                if showIntroLabel {
                    Text(verbatim: L10n.string("notch.lyrics.intro", language: language))
                        .font(NotchType.callout.weight(.medium))
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .center)

        case .text(let text, let words, _):
            let showTimedCanvas = isActive && !reduceMotion && !words.isEmpty
            // Keep the text and timed Canvas geometrically aligned, then switch visibility in one
            // update so their glyphs never crossfade over each other.
            let content = Text(verbatim: text)
                .font(.system(size: 17, weight: .bold))
                .multilineTextAlignment(.center)
                .lineSpacing(1.5)
                .lineLimit(isActive ? 2 : 1)
                .minimumScaleFactor(0.85)
                .truncationMode(.tail)
                .foregroundStyle((isActive && !showTimedCanvas) ? highlightColor : .white)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .center)
                .opacity(showTimedCanvas ? 0 : 1)
                .overlay(alignment: .center) {
                    if showTimedCanvas {
                        NotchTimedLyricLine(
                            words: words,
                            track: track,
                            scrub: scrub,
                            accentNSColor: accentNSColor,
                            reduceMotion: reduceMotion,
                            availableWidth: availableWidth
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .transaction(value: showTimedCanvas) { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }

            // Keep a single structurally-stable view tree across Next -> Active -> Previous without
            // `.disabled(true)` dimming, while seekable rows remain keyboard-focusable and VoiceOver-activatable.
            content
                .id(reduceMotion ? item.id : "")
                .transition(.opacity)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    if let seekTime { onSeekToTime(seekTime) }
                }
                .focusable(interactive)
                .onKeyPress(keys: [.return, .space]) { _ in
                    guard let seekTime else { return .ignored }
                    onSeekToTime(seekTime)
                    return .handled
                }
                .onHover { hovering in
                    isHovered = interactive && hovering
                }
                .accessibilityLabel(Text(verbatim: text))
                .accessibilityHint(
                    seekTime.map {
                        Text(verbatim: "\(L10n.string("notch.music.progress", language: language)): \(NowPlayingTrack.formatClock($0))")
                    } ?? Text(verbatim: "")
                )
                .accessibilityAddTraits(interactive ? .isButton : [])
                .accessibilityAction {
                    if let seekTime { onSeekToTime(seekTime) }
                }
                .contextMenu {
                    Button(L10n.string("notch.lyrics.copy", language: language)) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
        }
    }
}


/// Whisper-thin single-line lyric strip rendered right beneath the hardware notch when collapsed.
/// Stays strictly on 1 row (`24pt` tall) with `12pt` semibold typography, word-by-word optical sweep
/// when QRC/YRC timings exist, feathered vertical glide mask, and 0 Hz idle wakeup when paused.
struct NotchCollapsedLyricStripView: View {
    let track: NowPlayingTrack
    let lyrics: SongLyrics?
    let accentNSColor: NSColor
    let reduceMotion: Bool

    @State private var syncNow = Date()

    private var calmAccentNSColor: NSColor { Self.calmChinAccentColor(from: accentNSColor) }
    private var lyricHighlightColor: Color { Color(nsColor: calmAccentNSColor) }
    private var lineAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : SaumMotion.Notch.content
    }

    /// Blends ~72% warm white with 28% resolved album accent (clamped to high brightness and low saturation <= 0.26)
    /// so resting collapsed-chin lyrics stay calm in peripheral vision during long coding or reading sessions.
    private static func calmChinAccentColor(from accent: NSColor) -> NSColor {
        let resolved = NotchLyricHighlightColor.resolve(accent)
        guard let rgb = resolved.usingColorSpace(.deviceRGB) ?? accent.usingColorSpace(.deviceRGB) else {
            return NSColor(calibratedWhite: 0.97, alpha: 1.0)
        }
        let r = min(max(0.72 * 1.000 + 0.28 * rgb.redComponent, 0), 1)
        let g = min(max(0.72 * 0.992 + 0.28 * rgb.greenComponent, 0), 1)
        let b = min(max(0.72 * 0.980 + 0.28 * rgb.blueComponent, 0), 1)
        let blended = NSColor(deviceRed: r, green: g, blue: b, alpha: 1.0)
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        blended.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        return NSColor(deviceHue: hue, saturation: min(sat, 0.26), brightness: max(bri, 0.94), alpha: 1.0)
    }

    private struct SyncTaskKey: Equatable {
        let trackID: String
        let snapshot: Date
        let elapsed: TimeInterval
        let isPlaying: Bool
        let duration: TimeInterval
        let lineCount: Int
    }

    private var currentElapsed: TimeInterval { track.estimatedElapsed(at: syncNow) }

    var body: some View {
        let frame = track.duration > 1.0 ? lyrics?.frame(at: currentElapsed, trackDuration: track.duration) : nil
        let stageID: String = {
            if let cue = track.liveLyric {
                return "\(track.trackID):chin:cue:\(cue.index)"
            }
            if let frame {
                return frame.isInterlude
                    ? "\(track.trackID):chin:gap:\(Int((frame.lineStart * 10).rounded()))"
                    : "\(track.trackID):chin:line:\(frame.activeIndex ?? -1)"
            }
            return "\(track.trackID):chin:empty"
        }()

        ZStack {
            if let cue = track.liveLyric {
                let words = matchedWords(for: cue.text, near: frame)
                compactLineContent(stageID: stageID, text: cue.text, words: words)
            } else if let frame {
                if frame.isInterlude {
                    NotchLyricInterludeDots(
                        tint: calmAccentNSColor,
                        isPlaying: track.isPlaying,
                        reduceMotion: reduceMotion,
                        dotSize: 4.2,
                        spacing: 4.5
                    )
                    .frame(width: 24, height: 12)
                    .padding(.bottom, 3)
                    .id(stageID)
                    .transition(reduceMotion ? .opacity : .compactChinLyricLine)
                } else if let activeText = frame.activeText {
                    let words = frame.activeIndex.flatMap { lyrics?.lines[$0].words } ?? []
                    compactLineContent(stageID: stageID, text: activeText, words: words)
                }
            } else {
                // Held chin during a track skip while the next song's lyrics load: keep calm breathing dots
                // instead of collapsing the chin or flashing an empty bar.
                NotchLyricInterludeDots(
                    tint: calmAccentNSColor,
                    isPlaying: track.isPlaying,
                    reduceMotion: reduceMotion,
                    dotSize: 4.2,
                    spacing: 4.5
                )
                .frame(width: 24, height: 12)
                .padding(.bottom, 3)
                .id("\(track.trackID):chin:loading")
                .transition(reduceMotion ? .opacity : .compactChinLyricLine)
            }
        }
        .animation(lineAnimation, value: stageID)
        .frame(maxWidth: .infinity)
        .frame(height: 24, alignment: .center)
        .clipped()
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .white, location: 0.12),
                    .init(color: .white, location: 0.86),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .task(id: SyncTaskKey(
            trackID: track.trackID,
            snapshot: track.snapshotDate,
            elapsed: track.elapsedAtSnapshot,
            isPlaying: track.isPlaying,
            duration: track.duration,
            lineCount: lyrics?.lines.count ?? 0
        )) {
            syncNow = Date()
            guard track.isPlaying, track.duration > 1, let lyrics, !lyrics.lines.isEmpty else { return }
            while !Task.isCancelled {
                let elapsed = track.estimatedElapsed(at: Date())
                guard elapsed < track.duration,
                      let wake = lyrics.frame(at: elapsed, trackDuration: track.duration)?.nextWakeTime,
                      wake > elapsed, wake <= track.duration else { return }
                let delay = max(0.012, wake - elapsed + 0.008)
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                withAnimation(lineAnimation) {
                    syncNow = Date()
                }
            }
        }
    }

    private func matchedWords(for cueText: String, near frame: SongLyrics.Frame?) -> [SongLyrics.Word] {
        lyrics?.matchedWords(displaying: cueText, at: currentElapsed, near: frame?.activeIndex) ?? []
    }

    @ViewBuilder
    private func compactLineContent(stageID: String, text: String, words: [SongLyrics.Word]) -> some View {
        Group {
            if !words.isEmpty && !reduceMotion {
                NotchCompactTimedLyricLine(
                    words: words,
                    track: track,
                    accentNSColor: calmAccentNSColor,
                    reduceMotion: reduceMotion
                )
            } else {
                Text(verbatim: text)
                    .font(NotchType.callout.weight(.semibold))
                    .foregroundStyle(lyricHighlightColor.opacity(track.isPlaying ? 0.94 : 0.56))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .padding(.bottom, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
        .id(stageID)
        .transition(reduceMotion ? .opacity : .compactChinLyricLine)
    }
}

import AppKit
import SwiftUI
import SaumCore
/// Architecture: Composes lyric stage rows and the collapsed chin strip around the timed Canvas renderers.
/// Geometry invariant: Rail rows retain their slot identity while the stage moves through the notch center.
/// Lifecycle invariant: Boundary synchronization sleeps only until the next lyric wake and cancels with the view.
/// Troubleshooting: Verify stage IDs, slot offsets, and reduce-motion branches before changing transitions.
/// Pure SwiftUI GPU 3-dot Apple Music instrumental interlude breathing wave (0 Hz when paused).
struct NotchLyricInterludeDots: View {
    let isPlaying: Bool
    let reduceMotion: Bool
    var dotSize: CGFloat = SaumSpace.sm
    var spacing: CGFloat = SaumSpace.sm
    @State private var pulsing = false

    var body: some View {
        let shouldPulse = isPlaying && !reduceMotion && pulsing
        HStack(spacing: spacing) {
            ForEach(0..<3, id: \.self) { idx in
                Circle()
                    .fill(.white)
                    .frame(width: dotSize, height: dotSize)
                    .scaleEffect(reduceMotion ? 1.0 : (shouldPulse ? 1.16 : 0.94))
                    .opacity(reduceMotion ? (isPlaying ? 0.78 : 0.40) : (isPlaying ? (shouldPulse ? 0.92 : 0.36) : 0.40))
                    .animation(
                        shouldPulse
                            ? SaumMotion.Notch.interludeDotPulse.delay(Double(idx) * 0.20)
                            : (reduceMotion ? nil : SaumMotion.quickFade),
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
private struct LyricSyncTaskKey: Equatable {
    let trackID: String
    let lyricsRevision: UInt64
    let snapshot: Date
    let elapsed: TimeInterval
    let isPlaying: Bool
    let playbackRate: Double
    let duration: TimeInterval
    let hasWords: Bool
    let lineCount: Int
}
private func hasLyricText(_ text: String) -> Bool {
    text.contains { !$0.isWhitespace }
}

private func lyricRailText(
    id: String, slot: Int, text: String, words: [SongLyrics.Word] = [], seekTime: TimeInterval? = nil
) -> LyricRailItem {
    LyricRailItem(id: id, slot: slot, kind: .text(text, words: words, seekTime: seekTime))
}
private func lyricInterludeDots(
    isPlaying: Bool,
    reduceMotion: Bool,
    dotSize: CGFloat = SaumSpace.sm,
    spacing: CGFloat = SaumSpace.sm,
    frame: CGSize = CGSize(width: 34, height: 14),
    bottomPadding: CGFloat = 0
) -> some View {
    NotchLyricInterludeDots(
        isPlaying: isPlaying, reduceMotion: reduceMotion,
        dotSize: dotSize, spacing: spacing
    )
    .frame(width: frame.width, height: frame.height)
    .padding(.bottom, bottomPadding)
}
private func copyLyricText(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
/// The stage wakes at line boundaries with Apple Music continuous vertical rail glide.
/// Every lyric line keeps a stable view identity across Next -> Active -> Previous so lines physically
/// roll upward in unison instead of fading out and re-materializing in disconnected slots.
struct NotchAppleMusicLyricsStage: View {
    let track: NowPlayingTrack
    let lyrics: SongLyrics?
    let externalScrubElapsed: TimeInterval?
    let language: AppLanguage
    let canSeek: Bool
    let reduceMotion: Bool
    var lyricsRevision: UInt64 = 0
    var availableWidth: CGFloat? = nil
    let onSeekToTime: (TimeInterval) -> Void
    @State private var syncNow = Date()
    @State private var activeRailLineID: String?
    @State private var nextRailLineID: String?
    @State private var railSettlesAt: TimeInterval = 0
    @State private var stageWidth: CGFloat?

    private var resolvedStageWidth: CGFloat {
        stageWidth ?? availableWidth ?? NotchTimedLyricLine.defaultMaxWidth
    }
    private static let railMotionDuration: TimeInterval = 0.30

    private var railAnimation: Animation {
        if externalScrubElapsed != nil { return SaumMotion.quickFade }
        return SaumMotion.adaptive(SaumMotion.Notch.lyricRail, reduceMotion: reduceMotion)
    }

    private var currentElapsed: TimeInterval {
        externalScrubElapsed ?? track.estimatedElapsed(at: syncNow)
    }
    var body: some View {
        let frame = track.duration > 1.0 ? lyrics?.frame(at: currentElapsed, trackDuration: track.duration) : nil

        Group {
            if let cue = track.liveLyric, externalScrubElapsed == nil, hasLyricText(cue.text) {
                railStage(items: liveCueRailItems(cue: cue, frame: frame), stateKey: "\(track.trackID):cue:\(cue.index)")
            } else if let frame {
                let key = frame.isInterlude
                    ? "\(track.trackID):gap:\(Int((frame.lineStart * 10).rounded()))"
                    : "\(track.trackID):line:\(frame.activeIndex ?? -1)"
                railStage(items: syncedRailItems(frame), stateKey: key, interludeStart: frame.isInterlude ? frame.lineStart : nil)
            } else if let lyrics, lyrics.lines.isEmpty, hasLyricText(lyrics.plain) {
                ScrollView(.vertical, showsIndicators: false) {
                    Text(verbatim: lyrics.plain)
                        .font(NotchType.body.weight(.medium))
                        .multilineTextAlignment(.center)
                        .lineSpacing(3.0)
                        .foregroundStyle(NotchInk.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, SaumSpace.sm)
                        .contextMenu {
                            Button(L10n.string("notch.lyrics.copy", language: language)) {
                                copyLyricText(lyrics.plain)
                            }
                        }
                }
                .id(track.trackID)
            } else {
                lyricInterludeDots(isPlaying: track.isPlaying, reduceMotion: reduceMotion)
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
        .mask(lyricVerticalMask(top: 0.06, bottom: 0.93))
        .task(id: LyricSyncTaskKey(
            trackID: track.trackID,
            lyricsRevision: lyricsRevision,
            snapshot: track.snapshotDate, elapsed: track.elapsedAtSnapshot, isPlaying: track.isPlaying,
            playbackRate: track.playbackRate, duration: track.duration,
            hasWords: lyrics?.lines.first?.words.isEmpty == false, lineCount: lyrics?.lines.count ?? 0
        )) {
            await synchronizeLyricBoundaries(track: track, lyrics: lyrics, animation: railAnimation, now: $syncNow)
        }
    }

    private func matchedWords(for cueText: String, near frame: SongLyrics.Frame?) -> [SongLyrics.Word] {
        lyrics?.matchedWords(displaying: cueText, at: currentElapsed, near: frame?.activeIndex) ?? []
    }
    private func liveCueRailItems(cue: PlayerLyricCue, frame: SongLyrics.Frame?) -> [LyricRailItem] {
        var items: [LyricRailItem] = []
        if let prev = cue.previous ?? frame?.previousText, hasLyricText(prev) {
            let seekTime = frame?.previousIndex.flatMap { (index: Int) -> TimeInterval? in
                guard let lyrics, lyrics.lines.indices.contains(index), lyrics.lines[index].text == prev else { return nil }
                return lyrics.lines[index].time
            }
            items.append(lyricRailText(id: "\(track.trackID):cue:\(cue.index - 1)", slot: -1, text: prev, seekTime: seekTime))
        }
        let words = matchedWords(for: cue.text, near: frame)
        items.append(lyricRailText(id: "\(track.trackID):cue:\(cue.index)", slot: 0, text: cue.text, words: words))
        if let next = cue.next ?? frame?.nextText, hasLyricText(next) {
            items.append(lyricRailText(
                id: "\(track.trackID):cue:\(cue.index + 1)", slot: 1, text: next,
                seekTime: next == frame?.nextText ? frame?.nextTime : nil
            ))
        }
        return items
    }
    private func syncedRailItems(_ frame: SongLyrics.Frame) -> [LyricRailItem] {
        var items: [LyricRailItem] = []
        if let prev = frame.previousText, hasLyricText(prev) {
            let prevID = frame.previousIndex.map { "\(track.trackID):line:\($0)" }
                ?? "\(track.trackID):prev:\(prev)"
            let seekTime = frame.previousIndex.flatMap { (index: Int) -> TimeInterval? in
                guard let lyrics, lyrics.lines.indices.contains(index) else { return nil }
                return lyrics.lines[index].time
            }
            items.append(lyricRailText(id: prevID, slot: -1, text: prev, seekTime: seekTime))
        }
        if frame.isInterlude {
            items.append(LyricRailItem(
                id: "\(track.trackID):gap:\(Int((frame.lineStart * 10).rounded()))",
                slot: 0,
                kind: .interlude(showIntroLabel: frame.previousText == nil)
            ))
        } else if let active = frame.activeText, hasLyricText(active) {
            let words = frame.activeIndex.flatMap { lyrics?.lines[$0].words } ?? []
            let activeID = frame.activeIndex.map { "\(track.trackID):line:\($0)" }
                ?? "\(track.trackID):active:\(active)"
            items.append(lyricRailText(id: activeID, slot: 0, text: active, words: words))
        } else {
            // A blank timed line still owns its slot. Only real gaps drive the gap transition.
            items.append(LyricRailItem(
                id: "\(track.trackID):line:\(frame.activeIndex ?? -1)", slot: 0,
                kind: .interlude(showIntroLabel: false)
            ))
        }
        if let next = frame.nextText, hasLyricText(next) {
            let nextID = frame.nextIndex.map { "\(track.trackID):line:\($0)" }
                ?? "\(track.trackID):next:\(next)"
            items.append(lyricRailText(id: nextID, slot: 1, text: next, seekTime: frame.nextTime))
        }
        return items
    }
    private func isActiveItemMultiline(in items: [LyricRailItem]) -> Bool {
        let slotWidth = resolvedStageWidth
        guard let active = items.first(where: { $0.slot == 0 }) else { return false }
        guard case .text(let text, let words, _) = active.kind else { return false }
        if text.contains(where: \.isNewline) { return true }
        if !words.isEmpty {
            return NotchTimedLyricLine.estimatedIsMultiline(words: words, maxWidth: slotWidth)
        }
        let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 17, weight: .bold)]).width
        return width > max(120, slotWidth - 8)
    }
    @ViewBuilder
    private func railStage(items: [LyricRailItem], stateKey: String, interludeStart: TimeInterval? = nil) -> some View {
        let movedPreviousUp = activeRailLineID != nil
            && items.contains { $0.slot == -1 && $0.id == activeRailLineID }
        // Interlude dots never occupy the next slot. Allow forward glide when the former active
        // line moves directly into slot -1 near the gap boundary, excluding seeks into a gap.
        let entersGap = interludeStart.map { start in
            track.isPlaying && abs(currentElapsed - start) < 1.5 && movedPreviousUp
        } ?? false
        let movedToNextLine = interludeStart == nil && movedPreviousUp
        // Settle before another single forward glide so rapid reversals cannot pile up rows.
        let isForwardStep = (stateKey == nextRailLineID || movedToNextLine || entersGap)
            && externalScrubElapsed == nil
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
            guard !reduceMotion, !isForwardStep else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .onChange(of: upcomingLineID, initial: true) { _, nextID in
            nextRailLineID = nextID
        }
        .onChange(of: stateKey, initial: true) { _, newKey in
            activeRailLineID = newKey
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
    let language: AppLanguage
    let canSeek: Bool
    let reduceMotion: Bool
    let availableWidth: CGFloat
    let onSeekToTime: (TimeInterval) -> Void
    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let isActive = (item.slot == 0)
        let seekTime: TimeInterval? = {
            guard item.slot != 0, canSeek, case .text(_, _, let t) = item.kind else { return nil }
            return t
        }()
        let interactive = (seekTime != nil)
        let isPaused = !track.isPlaying && scrub == nil
        let highlighted = interactive && (isHovered || isFocused)
        let increased = contrast == .increased

        let targetScale: CGFloat = {
            if isActive {
                return (isPaused && !reduceMotion) ? 0.965 : 1.0
            }
            return (highlighted && !reduceMotion) ? 0.80 : 0.76
        }()

        let targetOpacity: Double = {
            if isActive { return isPaused && !increased ? 0.76 : 1.0 }
            if highlighted { return increased ? 1.0 : 0.76 }
            // Give the upcoming line a little more light than the one just sung.
            if item.slot < 0 { return increased ? 0.68 : 0.38 }
            return increased ? 0.76 : 0.44
        }()

        rowBody(isActive: isActive, interactive: interactive, seekTime: seekTime)
            .scaleEffect(targetScale, anchor: .center)
            .opacity(targetOpacity)
            .animation(SaumMotion.adaptive(SaumMotion.quickFade, reduceMotion: reduceMotion), value: highlighted)
            .animation(SaumMotion.Notch.adaptive(SaumMotion.Notch.morph, reduceMotion: reduceMotion), value: isPaused)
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
                lyricInterludeDots(isPlaying: track.isPlaying, reduceMotion: reduceMotion)

                if showIntroLabel {
                    Text(verbatim: L10n.string("notch.lyrics.intro", language: language))
                        .font(NotchType.calloutMedium)
                        .foregroundStyle(contrast == .increased ? NotchInk.secondary : NotchInk.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .center)

        case .text(let text, let words, _):
            // Reduce Motion lights the whole current line. The boundary task still advances it.
            let showTimedCanvas = isActive && !reduceMotion && !words.isEmpty
            // Keep the text and timed Canvas geometrically aligned, then switch visibility in one
            // update so their glyphs never crossfade over each other.
            let content = Text(verbatim: text)
                .font(NotchType.title.bold())
                .multilineTextAlignment(.center)
                .lineSpacing(1.5)
                .lineLimit(isActive ? 2 : 1)
                .truncationMode(.tail)
                .foregroundStyle(isActive ? NotchInk.primary : .white)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .center)
                .opacity(showTimedCanvas ? 0 : 1)
                .overlay(alignment: .center) {
                    if showTimedCanvas {
                        NotchTimedLyricLine(
                            words: words,
                            track: track,
                            scrub: scrub,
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
                .focused($isFocused)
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
                        copyLyricText(text)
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
    let reduceMotion: Bool
    var lyricsRevision: UInt64 = 0

    @State private var syncNow = Date()

    private var lineAnimation: Animation {
        SaumMotion.Notch.adaptive(SaumMotion.Notch.content, reduceMotion: reduceMotion)
    }

    private var currentElapsed: TimeInterval { track.estimatedElapsed(at: syncNow) }

    var body: some View {
        let cue = track.liveLyric.flatMap { hasLyricText($0.text) ? $0 : nil }
        let frame = track.duration > 1.0 ? lyrics?.frame(at: currentElapsed, trackDuration: track.duration) : nil
        let plain: String? = {
            guard cue == nil, frame == nil, let lyrics else { return nil }
            let firstLine = lyrics.plain.drop(while: \.isWhitespace).prefix { !$0.isNewline }
            return firstLine.isEmpty ? nil : String(firstLine)
        }()
        let stageID: String = {
            if let cue {
                return "\(track.trackID):chin:cue:\(cue.index)"
            }
            if let frame {
                return frame.isInterlude
                    ? "\(track.trackID):chin:gap:\(Int((frame.lineStart * 10).rounded()))"
                    : "\(track.trackID):chin:line:\(frame.activeIndex ?? -1)"
            }
            return "\(track.trackID):chin:\(plain == nil ? "empty" : "plain")"
        }()

        ZStack {
            if let cue {
                let words = matchedWords(for: cue.text, near: frame)
                compactLineContent(stageID: stageID, text: cue.text, words: words)
            } else if let frame {
                if !frame.isInterlude, let text = frame.activeText, hasLyricText(text) {
                    let words = frame.activeIndex.flatMap { lyrics?.lines[$0].words } ?? []
                    compactLineContent(stageID: stageID, text: text, words: words)
                } else {
                    compactInterlude
                        .id(stageID)
                        .transition(reduceMotion ? .opacity : .compactChinLyricLine)
                }
            } else if let plain {
                compactLineContent(stageID: stageID, text: plain, words: [])
            } else {
                // Held chin during a track skip while the next song's lyrics load: keep calm breathing dots
                // instead of collapsing the chin or flashing an empty bar.
                compactInterlude
                    .id("\(track.trackID):chin:loading")
                    .transition(reduceMotion ? .opacity : .compactChinLyricLine)
            }
        }
        .animation(lineAnimation, value: stageID)
        .frame(maxWidth: .infinity)
        .frame(height: 24, alignment: .center)
        .clipped()
        .mask(lyricVerticalMask(top: 0.12, bottom: 0.86))
        .task(id: LyricSyncTaskKey(
            trackID: track.trackID,
            lyricsRevision: lyricsRevision,
            snapshot: track.snapshotDate,
            elapsed: track.elapsedAtSnapshot,
            isPlaying: track.isPlaying,
            playbackRate: track.playbackRate,
            duration: track.duration,
            hasWords: false,
            lineCount: lyrics?.lines.count ?? 0
        )) {
            await synchronizeLyricBoundaries(track: track, lyrics: lyrics, animation: lineAnimation, now: $syncNow)
        }
    }

    private var compactInterlude: some View {
        lyricInterludeDots(
            isPlaying: track.isPlaying, reduceMotion: reduceMotion,
            dotSize: SaumSpace.xs, spacing: SaumSpace.xs, frame: CGSize(width: 24, height: 12), bottomPadding: 3
        )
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
                    reduceMotion: reduceMotion
                )
            } else {
                Text(verbatim: text)
                    .font(NotchType.calloutSemibold)
                    .foregroundStyle(track.isPlaying ? NotchInk.primary : NotchInk.tertiary)
                    .lineLimit(1)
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

private func lyricVerticalMask(top: CGFloat, bottom: CGFloat) -> LinearGradient {
    LinearGradient(stops: [
        .init(color: .clear, location: 0),
        .init(color: .white, location: top),
        .init(color: .white, location: bottom),
        .init(color: .clear, location: 1)
    ], startPoint: .top, endPoint: .bottom)
}

/// Wakes once just past each lyric boundary. Cancellation ends the task without an idle timer.
@MainActor
private func synchronizeLyricBoundaries(track: NowPlayingTrack, lyrics: SongLyrics?, animation: Animation, now: Binding<Date>) async {
    now.wrappedValue = Date()
    guard track.isPlaying, track.duration > 1, let lyrics, !lyrics.lines.isEmpty else { return }
    while !Task.isCancelled {
        let elapsed = track.estimatedElapsed(at: Date())
        guard elapsed < track.duration,
              let wake = lyrics.frame(at: elapsed, trackDuration: track.duration)?.nextWakeTime,
              wake > elapsed, wake <= track.duration else { return }
        // Lyric timestamps advance at the track rate, so convert track time to wall time.
        // The 8ms cushion prevents an early timer wake from firing the same boundary twice.
        let sleepSeconds = max(0.012, (wake - elapsed) / max(0.0625, track.playbackRate) + 0.008)
        try? await Task.sleep(for: .seconds(sleepSeconds))
        guard !Task.isCancelled else { return }
        withAnimation(animation) { now.wrappedValue = Date() }
    }
}

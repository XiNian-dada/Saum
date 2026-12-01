import AppKit
import SwiftUI
import SaumCore

enum NotchLyricHighlightColor {
    static func resolve(_ accent: NSColor) -> NSColor {
        guard let color = accent.usingColorSpace(.sRGB),
              LyricHighlightColorPolicy.shouldUseAccent(
                red: color.redComponent,
                green: color.greenComponent,
                blue: color.blueComponent,
                alpha: color.alphaComponent
              ) else {
            return .white
        }
        return NSColor(srgbRed: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: 1)
    }
}

/// Metal-backed 60fps Apple Music Sing word-by-word lyric renderer for the expanded Now Playing card.
/// Renders per-syllable feathered left-to-right liquid illumination, pure-glyph additive outer bloom
/// + crisp source-over inner OLED halo (zero blend-mode flash on syllable completion or line exit),
/// and monotonic rising-tide elevation inside a single `Canvas`.
struct NotchTimedLyricLine: View {
    let words: [SongLyrics.Word]
    let track: NowPlayingTrack
    let scrub: TimeInterval?
    let accentNSColor: NSColor
    let reduceMotion: Bool
    var availableWidth: CGFloat = 364

    private var shouldRunDisplayLink: Bool {
        track.isPlaying && scrub == nil && !reduceMotion && !words.isEmpty
    }

    var body: some View {
        let initialLayout = LyricLineLayout.compute(words: words, maxWidth: max(120, availableWidth))
        let highlightColor = Color(nsColor: NotchLyricHighlightColor.resolve(accentNSColor))

        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldRunDisplayLink)) { timeline in
            let elapsed = scrub ?? track.estimatedElapsed(at: timeline.date)
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { ctx, size in
                let layout = abs(size.width - initialLayout.containerWidth) > 10
                    ? LyricLineLayout.compute(words: words, maxWidth: max(120, size.width))
                    : initialLayout
                drawLine(ctx: ctx, size: size, layout: layout, elapsed: elapsed, highlightColor: highlightColor)
            }
            .frame(maxWidth: .infinity)
            .frame(height: initialLayout.canvasHeight)
        }
        .scaleEffect((track.isPlaying || scrub != nil || reduceMotion) ? 1.0 : 0.965, anchor: .center)
        .opacity((track.isPlaying || scrub != nil) ? 1.0 : 0.76)
        .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.34, bounce: 0.12), value: track.isPlaying)
    }

    private func drawLine(ctx: GraphicsContext, size: CGSize, layout: LyricLineLayout, elapsed: TimeInterval, highlightColor: Color) {
        let font = Font.system(size: layout.fontSize, weight: .bold)
        let originXOffset = (size.width - layout.containerWidth) * 0.5
        let auraColor = Color(nsColor: NSColor.white.blended(withFraction: 0.62, of: accentNSColor) ?? accentNSColor)
        let crestColor = Color(nsColor: NSColor.white.blended(withFraction: 0.25, of: accentNSColor) ?? .white)

        let prepared: [(item: LyricLineLayout.PlacedWord, rect: CGRect, motion: SongLyrics.Word.Motion)] = layout.items.map { item in
            let motion = reduceMotion
                ? SongLyrics.Word.Motion(fill: elapsed >= item.word.start ? 1 : 0, lift: 0, glow: 0)
                : item.word.appleMusicMotion(at: elapsed)
            let rect = CGRect(
                x: item.rect.minX + originXOffset,
                y: item.rect.minY,
                width: item.rect.width,
                height: item.rect.height
            )
            return (item, rect, motion)
        }
        let aheadFeather: CGFloat = 11.0
        let waves = rowWaveFronts(in: prepared.map { ($0.rect, $0.motion) }, aheadFeather: aheadFeather)

        for entry in prepared {
            let wave = reduceMotion ? nil : matchingRowWave(for: entry.rect, in: waves)
            drawSyllable(
                ctx: ctx,
                size: size,
                word: entry.item.word,
                motion: entry.motion,
                rowWave: wave,
                aheadFeather: aheadFeather,
                rect: entry.rect,
                font: font,
                auraColor: auraColor,
                crestColor: crestColor,
                highlightColor: highlightColor,
                liftPoints: 1.65,
                sustainScaleFactor: 0.095,
                auraBaseRadius: 4.8,
                auraGlowRadius: 1.6,
                auraAlpha: 0.22,
                auraLayerOpacity: 0.38,
                coreHaloBaseRadius: 1.4,
                coreHaloGlowRadius: 0.5,
                coreHaloAlpha: 0.18,
                reduceMotion: reduceMotion
            )
        }
    }
}

/// Ultra-compact single-line Metal `Canvas` renderer for the collapsed Notch chin lyric strip (`24pt` tall).
/// Automatically stays on 1 crisp row (`12pt` semibold), fits comfortably inside the resting peninsula width,
/// and smoothly pans horizontally with soft edge fades only if an unusually long line exceeds the chin width.
struct NotchCompactTimedLyricLine: View {
    let words: [SongLyrics.Word]
    let track: NowPlayingTrack
    let accentNSColor: NSColor
    let reduceMotion: Bool

    private var shouldRunDisplayLink: Bool {
        track.isPlaying && !reduceMotion && !words.isEmpty
    }

    var body: some View {
        let highlightColor = Color(nsColor: NotchLyricHighlightColor.resolve(accentNSColor))
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldRunDisplayLink)) { timeline in
            let elapsed = track.estimatedElapsed(at: timeline.date)
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { ctx, size in
                drawCompactLine(ctx: ctx, size: size, elapsed: elapsed, highlightColor: highlightColor)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 24)
        }
        .opacity(track.isPlaying ? 1.0 : 0.58)
        .animation(reduceMotion ? .easeOut(duration: 0.16) : .easeOut(duration: 0.24), value: track.isPlaying)
    }

    private func drawCompactLine(ctx: GraphicsContext, size: CGSize, elapsed: TimeInterval, highlightColor: Color) {
        let layout = CompactSingleLineLayout.compute(words: words, availableWidth: max(80, size.width), canvasHeight: size.height)
        let font = Font.system(size: layout.fontSize, weight: .semibold)
        let auraColor = Color(nsColor: NSColor.white.blended(withFraction: 0.58, of: accentNSColor) ?? accentNSColor)
        let crestColor = Color(nsColor: NSColor.white.blended(withFraction: 0.22, of: accentNSColor) ?? .white)

        let overflow = max(0, layout.totalWidth - size.width)
        let scrollX: CGFloat = {
            guard overflow > 1 else { return 0 }
            // Keep the actively singing syllable gracefully centered inside the single-line viewport.
            var focusX: CGFloat = 0
            for item in layout.items {
                if elapsed <= item.word.start {
                    focusX = item.rect.minX
                    break
                } else if elapsed < item.word.end {
                    let frac = CGFloat((elapsed - item.word.start) / max(0.05, item.word.end - item.word.start))
                    focusX = item.rect.minX + item.rect.width * min(max(frac, 0), 1)
                    break
                } else {
                    focusX = item.rect.maxX
                }
            }
            let target = focusX - size.width * 0.52
            return min(max(0, target), overflow)
        }()

        let originXOffset: CGFloat = overflow > 1 ? -scrollX : (size.width - layout.totalWidth) * 0.5

        let drawContent: (inout GraphicsContext) -> Void = { targetCtx in
            let prepared: [(item: CompactSingleLineLayout.PlacedWord, rect: CGRect, motion: SongLyrics.Word.Motion)] = layout.items.map { item in
                let rect = CGRect(
                    x: item.rect.minX + originXOffset,
                    y: item.rect.minY,
                    width: item.rect.width,
                    height: item.rect.height
                )
                let motion = reduceMotion
                    ? SongLyrics.Word.Motion(fill: elapsed >= item.word.start ? 1 : 0, lift: 0, glow: 0)
                    : item.word.appleMusicMotion(at: elapsed)
                return (item, rect, motion)
            }
            let aheadFeather: CGFloat = 7.5
            let waves = rowWaveFronts(in: prepared.map { ($0.rect, $0.motion) }, aheadFeather: aheadFeather)

            for entry in prepared {
                if entry.rect.maxX < -16 || entry.rect.minX > size.width + 16 { continue }
                let wave = reduceMotion ? nil : matchingRowWave(for: entry.rect, in: waves)
                drawSyllable(
                    ctx: targetCtx,
                    size: size,
                    word: entry.item.word,
                    motion: entry.motion,
                    rowWave: wave,
                    aheadFeather: aheadFeather,
                    rect: entry.rect,
                    font: font,
                    auraColor: auraColor,
                    crestColor: crestColor,
                    highlightColor: highlightColor,
                    liftPoints: 0.95,
                    sustainScaleFactor: 0.045,
                    auraBaseRadius: 3.2,
                    auraGlowRadius: 1.0,
                    auraAlpha: 0.18,
                    auraLayerOpacity: 0.34,
                    coreHaloBaseRadius: 1.0,
                    coreHaloGlowRadius: 0.4,
                    coreHaloAlpha: 0.15,
                    reduceMotion: reduceMotion
                )
            }
        }

        if overflow > 1 {
            // Feather only the overflowing horizontal edge(s) inside an isolated pass.
            let fadeLeft = scrollX > 1
            let fadeRight = scrollX < overflow - 1
            let edgeFrac = min(0.14, 14.0 / max(40, size.width))
            var stops: [Gradient.Stop] = [
                .init(color: fadeLeft ? .clear : .white, location: 0.0)
            ]
            if fadeLeft {
                stops.append(.init(color: .white, location: edgeFrac))
            }
            if fadeRight {
                stops.append(.init(color: .white, location: 1.0 - edgeFrac))
            }
            stops.append(.init(color: fadeRight ? .clear : .white, location: 1.0))

            ctx.drawLayer { layer in
                var inner = layer
                drawContent(&inner)
                inner.blendMode = .destinationIn
                inner.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .linearGradient(
                        Gradient(stops: stops),
                        startPoint: CGPoint(x: 0, y: size.height * 0.5),
                        endPoint: CGPoint(x: size.width, y: size.height * 0.5)
                    )
                )
            }
        } else {
            var direct = ctx
            drawContent(&direct)
        }
    }
}

private struct LyricRowWave {
    let rowMidY: CGFloat
    let rowHeight: CGFloat
    let waveX: CGFloat
    let glow: Double
}

/// Computes one strictly monotonic horizontal liquid wave front per visual row so the active
/// illumination and subtle optical halo glide seamlessly across adjacent characters with zero
/// discontinuity, zero glow drop, and zero backward snap at syllable boundaries.
private func rowWaveFronts(
    in entries: [(rect: CGRect, motion: SongLyrics.Word.Motion)],
    aheadFeather: CGFloat
) -> [LyricRowWave] {
    var rows: [[(rect: CGRect, motion: SongLyrics.Word.Motion)]] = []
    for entry in entries {
        if let idx = rows.firstIndex(where: { abs($0[0].rect.midY - entry.rect.midY) <= max(entry.rect.height, $0[0].rect.height) * 0.65 }) {
            rows[idx].append(entry)
        } else {
            rows.append([entry])
        }
    }

    var waves: [LyricRowWave] = []
    waves.reserveCapacity(rows.count)
    for row in rows {
        guard let first = row.first else { continue }
        var waveX: CGFloat?
        var rowGlow: Double = 0
        var lastDoneGlow: Double = 0

        for (index, item) in row.enumerated() {
            let fill = item.motion.fill
            if fill >= 0.999 {
                let edgeX = item.rect.maxX
                waveX = max(waveX ?? edgeX, edgeX)
                lastDoneGlow = max(lastDoneGlow, item.motion.glow)
                rowGlow = max(rowGlow, item.motion.glow)
            } else if fill > 0.001 {
                let startX: CGFloat = if index == 0 {
                    item.rect.minX - aheadFeather
                } else {
                    max(row[index - 1].rect.maxX, item.rect.minX - aheadFeather)
                }
                let candidateX = startX + CGFloat(fill) * max(0, item.rect.maxX - startX)
                waveX = max(waveX ?? candidateX, candidateX)
                rowGlow = max(rowGlow, max(item.motion.glow, lastDoneGlow))
            }
        }

        if let resolvedX = waveX {
            waves.append(LyricRowWave(
                rowMidY: first.rect.midY,
                rowHeight: first.rect.height,
                waveX: resolvedX,
                glow: min(1.15, max(0, rowGlow))
            ))
        }
    }
    return waves
}

private func matchingRowWave(for rect: CGRect, in waves: [LyricRowWave]) -> LyricRowWave? {
    waves.first { abs($0.rowMidY - rect.midY) <= max(rect.height, $0.rowHeight) * 0.65 }
}

/// Shared flash-free per-syllable optical bloom painter used by both expanded and collapsed single-line lyrics.
/// Every syllable on a visual row samples the exact same continuous horizontal wave `[waveX, waveX + aheadFeather]`,
/// ensuring zero progress snap-back and seamless optical handoff across character boundaries.
private func drawSyllable(
    ctx: GraphicsContext,
    size: CGSize,
    word: SongLyrics.Word,
    motion: SongLyrics.Word.Motion,
    rowWave: LyricRowWave?,
    aheadFeather: CGFloat,
    rect: CGRect,
    font: Font,
    auraColor: Color,
    crestColor: Color,
    highlightColor: Color,
    liftPoints: CGFloat,
    sustainScaleFactor: CGFloat,
    auraBaseRadius: CGFloat,
    auraGlowRadius: CGFloat,
    auraAlpha: Double,
    auraLayerOpacity: Double,
    coreHaloBaseRadius: CGFloat,
    coreHaloGlowRadius: CGFloat,
    coreHaloAlpha: Double,
    reduceMotion: Bool
) {
    let cx = rect.midX
    let cy = rect.midY

    var wordCtx = ctx
    if !reduceMotion && motion.lift > 0.002 {
        let yLift = -liftPoints * CGFloat(motion.lift)
        let sustainSwell = max(0, motion.lift - 1.0)
        let scale = 1.0 + sustainScaleFactor * CGFloat(sustainSwell)
        wordCtx.translateBy(x: cx, y: cy + yLift)
        if scale > 1.0005 {
            wordCtx.scaleBy(x: scale, y: scale)
        }
        wordCtx.translateBy(x: -cx, y: -cy)
    }

    let drawPoint = CGPoint(x: rect.minX, y: rect.minY)
    let dim = wordCtx.resolve(
        Text(verbatim: word.text)
            .font(font)
            .foregroundStyle(.white.opacity(0.34))
    )

    if reduceMotion {
        if motion.fill >= 0.999 {
            let lit = wordCtx.resolve(Text(verbatim: word.text).font(font).foregroundStyle(highlightColor))
            wordCtx.draw(lit, at: drawPoint, anchor: .topLeading)
        } else {
            wordCtx.draw(dim, at: drawPoint, anchor: .topLeading)
        }
        return
    }

    guard let wave = rowWave else {
        wordCtx.draw(dim, at: drawPoint, anchor: .topLeading)
        return
    }

    let solidX = wave.waveX
    let fadeEndX = wave.waveX + aheadFeather

    // 1. Strictly ahead of the wave front + subtle feather: pure dim glyph.
    if rect.minX >= fadeEndX {
        wordCtx.draw(dim, at: drawPoint, anchor: .topLeading)
        return
    }

    // 2. Strictly behind the wave front (fully illuminated syllable).
    if rect.maxX <= solidX {
        let glowAmt = min(1.15, max(0, motion.glow))
        let lit = wordCtx.resolve(
            Text(verbatim: word.text)
                .font(font)
                .foregroundStyle(highlightColor.opacity(0.95 + 0.05 * min(1, glowAmt)))
        )
        if glowAmt > 0.02 {
            wordCtx.drawLayer { auraLayer in
                auraLayer.blendMode = .plusLighter
                auraLayer.addFilter(.shadow(
                    color: auraColor.opacity(auraAlpha * glowAmt),
                    radius: auraBaseRadius + auraGlowRadius * CGFloat(glowAmt),
                    x: 0, y: 0
                ))
                auraLayer.opacity = auraLayerOpacity
                auraLayer.draw(lit, at: drawPoint, anchor: .topLeading)
            }
            wordCtx.drawLayer { coreLayer in
                coreLayer.addFilter(.shadow(
                    color: crestColor.opacity(coreHaloAlpha * glowAmt),
                    radius: coreHaloBaseRadius + coreHaloGlowRadius * CGFloat(glowAmt),
                    x: 0, y: 0
                ))
                coreLayer.draw(lit, at: drawPoint, anchor: .topLeading)
            }
        } else {
            wordCtx.draw(lit, at: drawPoint, anchor: .topLeading)
        }
        return
    }

    // 3. Straddling `[solidX, fadeEndX]` — covers BOTH the actively singing character AND the
    //    leading edge of the upcoming character with one identical continuous gradient mask.
    wordCtx.draw(dim, at: drawPoint, anchor: .topLeading)

    let lit = wordCtx.resolve(
        Text(verbatim: word.text)
            .font(font)
            .foregroundStyle(highlightColor)
    )
    let activeGlow = min(1.15, max(motion.glow, wave.glow))
    let fullCanvasRect = CGRect(origin: .zero, size: size)

    if activeGlow > 0.02 {
        wordCtx.drawLayer { auraLayer in
            auraLayer.blendMode = .plusLighter
            auraLayer.drawLayer { inner in
                inner.addFilter(.shadow(
                    color: auraColor.opacity(auraAlpha * activeGlow),
                    radius: auraBaseRadius + auraGlowRadius * CGFloat(activeGlow),
                    x: 0, y: 0
                ))
                inner.opacity = auraLayerOpacity
                inner.draw(lit, at: drawPoint, anchor: .topLeading)

                inner.blendMode = .destinationIn
                inner.fill(
                    Path(fullCanvasRect),
                    with: .linearGradient(
                        Gradient(colors: [.white, .clear]),
                        startPoint: CGPoint(x: solidX - 3, y: cy),
                        endPoint: CGPoint(x: fadeEndX + 3, y: cy)
                    )
                )
            }
        }
    }

    wordCtx.drawLayer { layer in
        if activeGlow > 0.02 {
            layer.addFilter(.shadow(
                color: crestColor.opacity(coreHaloAlpha * activeGlow),
                radius: coreHaloBaseRadius + coreHaloGlowRadius * CGFloat(activeGlow),
                x: 0, y: 0
            ))
        }
        layer.draw(lit, at: drawPoint, anchor: .topLeading)

        layer.blendMode = .destinationIn
        layer.fill(
            Path(fullCanvasRect),
            with: .linearGradient(
                Gradient(colors: [.white, .clear]),
                startPoint: CGPoint(x: solidX, y: cy),
                endPoint: CGPoint(x: fadeEndX, y: cy)
            )
        )
    }
}

/// Pure, deterministic 1–2 line centered word layout engine using native AppKit font metrics.
private struct LyricLineLayout {
    struct PlacedWord {
        let word: SongLyrics.Word
        let rect: CGRect
    }

    let fontSize: CGFloat
    let containerWidth: CGFloat
    let canvasHeight: CGFloat
    let items: [PlacedWord]

    static func compute(words: [SongLyrics.Word], maxWidth: CGFloat) -> LyricLineLayout {
        let usableWidth = max(120, maxWidth - 8)
        let candidateSizes: [CGFloat] = [16.5, 15.2, 14.0, 13.0]

        for (idx, size) in candidateSizes.enumerated() {
            let layout = tryLayout(words: words, fontSize: size, maxWidth: usableWidth)
            if layout.rowCount <= 2 || idx == candidateSizes.count - 1 {
                return layout.result
            }
        }
        return tryLayout(words: words, fontSize: 13.0, maxWidth: usableWidth).result
    }

    private static func tryLayout(
        words: [SongLyrics.Word],
        fontSize: CGFloat,
        maxWidth: CGFloat
    ) -> (rowCount: Int, result: LyricLineLayout) {
        let nsFont = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [.font: nsFont]
        let lineHeight = ceil(nsFont.ascender - nsFont.descender + max(0, nsFont.leading))
        let rowSpacing: CGFloat = 1.5
        let topHeadroom: CGFloat = 8.5
        let bottomPad: CGFloat = 6.5

        var rows: [[(word: SongLyrics.Word, width: CGFloat, trimmedWidth: CGFloat)]] = [[]]
        var currentRowWidth: CGFloat = 0

        for word in words {
            let fullWidth = (word.text as NSString).size(withAttributes: attrs).width
            let trimmed = word.text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            let trimmedWidth = trimmed.count == word.text.count
                ? fullWidth
                : (trimmed as NSString).size(withAttributes: attrs).width

            if !rows[rows.count - 1].isEmpty && currentRowWidth + trimmedWidth > maxWidth {
                rows.append([])
                currentRowWidth = 0
            }
            rows[rows.count - 1].append((word, fullWidth, trimmedWidth))
            currentRowWidth += fullWidth
        }

        let visibleRows = Array(rows.prefix(2))
        var placed: [PlacedWord] = []
        placed.reserveCapacity(words.count)

        for (rowIndex, row) in visibleRows.enumerated() {
            let rowWidth: CGFloat = {
                guard !row.isEmpty else { return 0 }
                let prefix = row.dropLast().reduce(CGFloat(0)) { $0 + $1.width }
                return prefix + (row.last?.trimmedWidth ?? 0)
            }()
            var x = (maxWidth - rowWidth) * 0.5
            let y = topHeadroom + CGFloat(rowIndex) * (lineHeight + rowSpacing)
            for token in row {
                placed.append(PlacedWord(
                    word: token.word,
                    rect: CGRect(x: x, y: y, width: max(1, token.width), height: lineHeight)
                ))
                x += token.width
            }
        }

        let totalHeight = topHeadroom + CGFloat(max(1, visibleRows.count)) * lineHeight
            + CGFloat(max(0, visibleRows.count - 1)) * rowSpacing + bottomPad
        return (
            rows.count,
            LyricLineLayout(
                fontSize: fontSize,
                containerWidth: maxWidth,
                canvasHeight: totalHeight,
                items: placed
            )
        )
    }
}

/// Deterministic strictly single-line horizontal layout for the collapsed Notch chin lyric strip.
private struct CompactSingleLineLayout {
    struct PlacedWord {
        let word: SongLyrics.Word
        let rect: CGRect
    }

    let fontSize: CGFloat
    let totalWidth: CGFloat
    let items: [PlacedWord]

    static func compute(words: [SongLyrics.Word], availableWidth: CGFloat, canvasHeight: CGFloat) -> CompactSingleLineLayout {
        // Prefer 12.0pt semibold; step gently down to 11.2pt if that lets the entire line fit without panning.
        let primary = measure(words: words, fontSize: 12.0, canvasHeight: canvasHeight)
        if primary.totalWidth <= availableWidth {
            return primary
        }
        let slightlySmaller = measure(words: words, fontSize: 11.2, canvasHeight: canvasHeight)
        if slightlySmaller.totalWidth <= availableWidth {
            return slightlySmaller
        }
        return primary
    }

    private static func measure(words: [SongLyrics.Word], fontSize: CGFloat, canvasHeight: CGFloat) -> CompactSingleLineLayout {
        let nsFont = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: nsFont]
        let lineHeight = ceil(nsFont.ascender - nsFont.descender + max(0, nsFont.leading))
        // Optical vertical centering slightly biased upward from the rounded bottom lip (6pt bottom clearance).
        let y = max(2.0, floor((canvasHeight - lineHeight) * 0.5) - 1.0)

        var placed: [PlacedWord] = []
        placed.reserveCapacity(words.count)
        var x: CGFloat = 0
        for (idx, word) in words.enumerated() {
            let fullWidth = (word.text as NSString).size(withAttributes: attrs).width
            let effectiveWidth: CGFloat
            if idx == words.count - 1 {
                let trimmed = word.text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
                effectiveWidth = trimmed.count == word.text.count
                    ? fullWidth
                    : (trimmed as NSString).size(withAttributes: attrs).width
            } else {
                effectiveWidth = fullWidth
            }
            placed.append(PlacedWord(word: word, rect: CGRect(x: x, y: y, width: max(1, fullWidth), height: lineHeight)))
            x += effectiveWidth
        }
        return CompactSingleLineLayout(fontSize: fontSize, totalWidth: x, items: placed)
    }
}

import AppKit
import SwiftUI
import SaumCore
/// Architecture: Converts timed words into cached AppKit metrics and Metal Canvas glyphs for two lyric sizes.
/// Geometry invariant: Expanded rows use centered line layouts while the chin always measures one horizontal row.
/// Lifecycle invariant: Main-actor caches are bounded and clearable when the closed UI releases its caches.
/// Troubleshooting: Compare measured widths, display scale, and glyph cache keys before changing Canvas drawing.
enum NotchLyricHighlightColor {
    static func resolve(_ accent: NSColor) -> NSColor {
        guard let srgb = accent.usingColorSpace(.sRGB) else { return .white }
        let resolved = LyricHighlightColorPolicy.resolveRGB(
            red: Double(srgb.redComponent),
            green: Double(srgb.greenComponent),
            blue: Double(srgb.blueComponent),
            alpha: Double(srgb.alphaComponent)
        )
        return NSColor(srgbRed: resolved.red, green: resolved.green, blue: resolved.blue, alpha: 1.0)
    }
}
@MainActor
enum NotchLyricLayoutCache {
    private struct LyricKey: Hashable {
        let words: [SongLyrics.Word]
        let width: Int
    }
    private struct CompactKey: Hashable {
        let words: [SongLyrics.Word]
        let width: Int
        let height: Int
    }
    private static let lyricEntries = LRUCache<LyricKey, LyricLineLayout>(capacity: 16)
    private static let compactEntries = LRUCache<CompactKey, CompactSingleLineLayout>(capacity: 16)
    private static var fonts: [String: NSFont] = [:]
    @MainActor
    static func clear() {
        lyricEntries.removeAll(keepingCapacity: false)
        compactEntries.removeAll(keepingCapacity: false)
        fonts.removeAll(keepingCapacity: false)
    }

    fileprivate static func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let key = "\(size)-\(weight.rawValue)"
        if let cached = fonts[key] { return cached }
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        fonts[key] = font
        return font
    }

    fileprivate static func lyric(words: [SongLyrics.Word], width: CGFloat) -> LyricLineLayout {
        let keyWidth = Int(width.rounded())
        let key = LyricKey(words: words, width: keyWidth)
        if let cached = lyricEntries.get(key) { return cached }
        let layout = LyricLineLayout.compute(words: words, maxWidth: CGFloat(keyWidth))
        lyricEntries.set(key, value: layout)
        return layout
    }

    fileprivate static func compact(words: [SongLyrics.Word], width: CGFloat, height: CGFloat) -> CompactSingleLineLayout {
        let keyWidth = Int(width.rounded())
        let keyHeight = Int(height.rounded())
        let key = CompactKey(words: words, width: keyWidth, height: keyHeight)
        if let cached = compactEntries.get(key) { return cached }
        let layout = CompactSingleLineLayout.compute(
            words: words, availableWidth: CGFloat(keyWidth), canvasHeight: CGFloat(keyHeight)
        )
        compactEntries.set(key, value: layout)
        return layout
    }
}

private func trimmingTrailingWhitespace(_ text: String) -> String {
    String(text.reversed().drop(while: \.isWhitespace).reversed())
}

private struct NotchLyricPlacedWord {
    let word: SongLyrics.Word
    let rect: CGRect
}

private struct LyricRenderWindow {
    let items: [NotchLyricPlacedWord]
    let visualRows: [[Int]]
    let leadingEllipsis: Bool
    let trailingEllipsis: Bool
}

private struct LyricRenderPlan {
    let items: [NotchLyricPlacedWord]
    let visualRows: [[Int]]
    let rowStride: CGFloat

    func window(elapsed: TimeInterval, maxRows: Int) -> LyricRenderWindow {
        guard visualRows.count > maxRows else {
            return LyricRenderWindow(
                items: items, visualRows: visualRows,
                leadingEllipsis: false, trailingEllipsis: false
            )
        }
        var activeRow = 0
        for (rowIndex, row) in visualRows.enumerated() {
            if row.contains(where: { items[$0].word.start <= elapsed }) { activeRow = rowIndex }
        }
        let start = min(max(0, activeRow), visualRows.count - maxRows)
        let selectedRows = Array(visualRows[start..<(start + maxRows)])
        let selectedIndices = selectedRows.flatMap { $0 }
        let selected = selectedIndices.map { index in
            let item = items[index]
            return NotchLyricPlacedWord(
                word: item.word,
                rect: item.rect.offsetBy(dx: 0, dy: -CGFloat(start) * rowStride)
            )
        }
        let localRows = selectedRows.map { row in
            row.compactMap { selectedIndices.firstIndex(of: $0) }
        }
        return LyricRenderWindow(
            items: selected,
            visualRows: localRows,
            leadingEllipsis: start > 0,
            trailingEllipsis: start + maxRows < visualRows.count
        )
    }
}

private struct NotchLyricMotionEntry {
    let word: SongLyrics.Word
    let rect: CGRect
    let motion: SongLyrics.Word.Motion
}
/// Metal-backed 60fps Apple Music Sing word-by-word lyric renderer for the expanded Now Playing card.
/// Renders feathered left-to-right syllable illumination and monotonic rising-tide elevation
/// inside a single `Canvas`, using the same cached glyphs throughout each wave.
struct NotchTimedLyricLine: View {
    static let defaultMaxWidth: CGFloat = 364
    let words: [SongLyrics.Word]
    let track: NowPlayingTrack
    let scrub: TimeInterval?
    let reduceMotion: Bool
    var availableWidth: CGFloat? = nil
    @Environment(\.displayScale) private var displayScale

    static func estimatedIsMultiline(words: [SongLyrics.Word], maxWidth: CGFloat = defaultMaxWidth) -> Bool {
        LyricLineLayout.compute(words: words, maxWidth: max(120, maxWidth)).canvasHeight > 40
    }

    private var shouldRunDisplayLink: Bool {
        track.isPlaying && scrub == nil && !reduceMotion && !words.isEmpty
    }
    var body: some View {
        let resolvedWidth = max(120, availableWidth ?? Self.defaultMaxWidth)
        let initialLayout = NotchLyricLayoutCache.lyric(words: words, width: resolvedWidth)
        let highlightColor = NSColor.white

        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldRunDisplayLink)) { timeline in
            let elapsed = scrub ?? track.estimatedElapsed(at: timeline.date)
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { ctx, size in
                let layout = abs(max(120, size.width - 8) - initialLayout.containerWidth) > 10
                    ? NotchLyricLayoutCache.lyric(words: words, width: max(120, size.width))
                    : initialLayout
                drawLine(ctx: ctx, size: size, layout: layout, elapsed: elapsed, highlightColor: highlightColor)
            }
            .frame(maxWidth: .infinity)
            .frame(height: initialLayout.canvasHeight)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: words.map(\.text).joined()))
    }

    private func drawLine(ctx: GraphicsContext, size: CGSize, layout: LyricLineLayout, elapsed: TimeInterval, highlightColor: NSColor) {
        let font = NotchLyricLayoutCache.font(size: layout.fontSize, weight: .bold)
        let originXOffset = (size.width - layout.containerWidth) * 0.5
        let originYOffset = (size.height - layout.canvasHeight) * 0.5

        let window = layout.renderPlan.window(elapsed: elapsed, maxRows: 2)
        drawPreparedSyllables(
            ctx: ctx, size: size, items: window.items, visualRows: window.visualRows,
            originX: originXOffset, originY: originYOffset,
            elapsed: elapsed, font: font,
            displayScale: displayScale, highlightColor: highlightColor,
            aheadFeather: 11.0, liftPoints: 1.65, sustainScaleFactor: 0.095,
            reduceMotion: reduceMotion
        )
        if window.leadingEllipsis {
            drawLyricEllipsis(ctx: ctx, size: size, y: 8, font: font)
        }
        if window.trailingEllipsis {
            drawLyricEllipsis(ctx: ctx, size: size, y: size.height - 8, font: font)
        }
    }
}

/// Ultra-compact single-line Metal `Canvas` renderer for the collapsed Notch chin lyric strip (`24pt` tall).
/// Automatically stays on 1 crisp row (`12pt` semibold), fits comfortably inside the resting peninsula width,
/// and smoothly pans horizontally with soft edge fades only if an unusually long line exceeds the chin width.
struct NotchCompactTimedLyricLine: View {
    let words: [SongLyrics.Word]
    let track: NowPlayingTrack
    let reduceMotion: Bool
    @Environment(\.displayScale) private var displayScale

    private var shouldRunDisplayLink: Bool {
        track.isPlaying && !reduceMotion && !words.isEmpty
    }
    var body: some View {
        let highlightColor = NSColor.white
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldRunDisplayLink)) { timeline in
            let elapsed = track.estimatedElapsed(at: timeline.date)
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { ctx, size in
                drawCompactLine(ctx: ctx, size: size, elapsed: elapsed, highlightColor: highlightColor)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 24)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: words.map(\.text).joined()))
        .opacity(track.isPlaying ? 1.0 : 0.58)
        .animation(SaumMotion.Notch.adaptive(SaumMotion.calmEase, reduceMotion: reduceMotion), value: track.isPlaying)
    }

    private func drawCompactLine(ctx: GraphicsContext, size: CGSize, elapsed: TimeInterval, highlightColor: NSColor) {
        let layout = NotchLyricLayoutCache.compact(
            words: words,
            width: max(80, size.width),
            height: size.height
        )
        let font = NotchLyricLayoutCache.font(size: layout.fontSize, weight: .semibold)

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

        let drawContent: (GraphicsContext) -> Void = { targetCtx in
            drawPreparedSyllables(
                ctx: targetCtx, size: size, items: layout.items, visualRows: [[Int](0..<layout.items.count)],
                originX: originXOffset, originY: 0,
                elapsed: elapsed,
                font: font,
                displayScale: displayScale, highlightColor: highlightColor,
                aheadFeather: 7.5, liftPoints: 0.95, sustainScaleFactor: 0.045,
                reduceMotion: reduceMotion, horizontalPadding: 16
            )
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
                drawContent(layer)
                var inner = layer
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
            drawContent(ctx)
        }
    }
}

@MainActor
private func drawLyricEllipsis(ctx: GraphicsContext, size: CGSize, y: CGFloat, font: NSFont) {
    let resolved = ctx.resolve(
        Text(verbatim: "…")
            .font(.system(size: font.pointSize, weight: .bold))
            .foregroundStyle(.white.opacity(0.66))
    )
    ctx.draw(resolved, at: CGPoint(x: size.width * 0.5, y: y), anchor: .center)
}

@MainActor
private func drawPreparedSyllables(
    ctx: GraphicsContext,
    size: CGSize,
    items: [NotchLyricPlacedWord],
    visualRows: [[Int]],
    originX: CGFloat,
    originY: CGFloat,
    elapsed: TimeInterval,
    font: NSFont,
    displayScale: CGFloat,
    highlightColor: NSColor,
    aheadFeather: CGFloat,
    liftPoints: CGFloat,
    sustainScaleFactor: CGFloat,
    reduceMotion: Bool,
    horizontalPadding: CGFloat = 0
) {
    var entries: [NotchLyricMotionEntry] = []
    entries.reserveCapacity(items.count)
    for item in items {
        let motion = reduceMotion
            ? SongLyrics.Word.Motion(fill: elapsed >= item.word.start ? 1 : 0, lift: 0, glow: 0)
            : item.word.appleMusicMotion(at: elapsed)
        entries.append(NotchLyricMotionEntry(
            word: item.word,
            rect: item.rect.offsetBy(dx: originX, dy: originY),
            motion: motion
        ))
    }
    let waves = rowWaveFronts(in: entries, visualRows: visualRows, aheadFeather: aheadFeather)
    for entry in entries {
        if horizontalPadding > 0,
           entry.rect.maxX < -horizontalPadding || entry.rect.minX > size.width + horizontalPadding {
            continue
        }
        drawSyllable(
            ctx: ctx, size: size, word: entry.word, motion: entry.motion,
            rowWave: reduceMotion ? nil : matchingRowWave(for: entry.rect, in: waves),
            aheadFeather: aheadFeather, rect: entry.rect, font: font,
            displayScale: displayScale, highlightColor: highlightColor,
            liftPoints: liftPoints, sustainScaleFactor: sustainScaleFactor,
            reduceMotion: reduceMotion
        )
    }
}

private struct LyricRowWave {
    let rowMidY: CGFloat
    let rowHeight: CGFloat
    let waveX: CGFloat
}

/// Computes one strictly monotonic horizontal illumination wave per visual row so progress
/// stays continuous across adjacent syllable boundaries.
private func rowWaveFronts(
    in entries: [NotchLyricMotionEntry],
    visualRows: [[Int]] = [],
    aheadFeather: CGFloat
) -> [LyricRowWave] {
    if !visualRows.isEmpty {
        return visualRows.compactMap { row in
            guard let firstIndex = row.first, entries.indices.contains(firstIndex) else { return nil }
            let first = entries[firstIndex]
            var waveX: CGFloat?
            for (offset, index) in row.enumerated() where entries.indices.contains(index) {
                let item = entries[index]
                let fill = item.motion.fill
                if fill >= 0.999 {
                    waveX = max(waveX ?? item.rect.maxX, item.rect.maxX)
                } else if fill > 0.001 {
                    let previous = offset > 0 ? entries[row[offset - 1]].rect.maxX : item.rect.minX - aheadFeather
                    let startX = max(previous, item.rect.minX - aheadFeather)
                    let candidateX = startX + CGFloat(fill) * max(0, item.rect.maxX - startX)
                    waveX = max(waveX ?? candidateX, candidateX)
                }
            }
            guard let waveX else { return nil }
            return LyricRowWave(rowMidY: first.rect.midY, rowHeight: first.rect.height, waveX: waveX)
        }
    }
    var rows: [[NotchLyricMotionEntry]] = []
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

        for (index, item) in row.enumerated() {
            let fill = item.motion.fill
            if fill >= 0.999 {
                let edgeX = item.rect.maxX
                waveX = max(waveX ?? edgeX, edgeX)
            } else if fill > 0.001 {
                let startX: CGFloat = if index == 0 {
                    item.rect.minX - aheadFeather
                } else {
                    max(row[index - 1].rect.maxX, item.rect.minX - aheadFeather)
                }
                let candidateX = startX + CGFloat(fill) * max(0, item.rect.maxX - startX)
                waveX = max(waveX ?? candidateX, candidateX)
            }
        }

        if let resolvedX = waveX {
            waves.append(LyricRowWave(
                rowMidY: first.rect.midY,
                rowHeight: first.rect.height,
                waveX: resolvedX
            ))
        }
    }
    return waves
}

private func matchingRowWave(for rect: CGRect, in waves: [LyricRowWave]) -> LyricRowWave? {
    waves.first { abs($0.rowMidY - rect.midY) <= max(rect.height, $0.rowHeight) * 0.65 }
}

/// Shared per-syllable glyph painter for expanded and collapsed lyrics, with a continuous feathered wave mask.
/// Every syllable on a visual row samples the exact same continuous horizontal wave `[waveX, waveX + aheadFeather]`,
/// ensuring zero progress snap-back and seamless optical handoff across character boundaries.
@MainActor
private func drawSyllable(
    ctx: GraphicsContext,
    size: CGSize,
    word: SongLyrics.Word,
    motion: SongLyrics.Word.Motion,
    rowWave: LyricRowWave?,
    aheadFeather: CGFloat,
    rect: CGRect,
    font: NSFont,
    displayScale: CGFloat,
    highlightColor: NSColor,
    liftPoints: CGFloat,
    sustainScaleFactor: CGFloat,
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

    guard let glyph = NotchLyricGlyphCache.images(
        text: word.text, font: font, color: highlightColor, scale: displayScale
    ) else {
        let fallbackFont: Font = font.fontDescriptor.symbolicTraits.contains(.bold)
            ? .system(size: font.pointSize, weight: .bold)
            : .system(size: font.pointSize, weight: .semibold)
        let fallback = ctx.resolve(
            Text(verbatim: word.text).font(fallbackFont)
                .foregroundStyle(motion.fill >= 0.999 ? Color(nsColor: highlightColor) : .white.opacity(0.34))
        )
        ctx.draw(fallback, at: CGPoint(x: rect.minX, y: rect.midY), anchor: .leading)
        return
    }

    // Match the previous leading anchor's centered baseline while drawing cached device-scale glyphs.
    let glyphRect = CGRect(
        x: rect.minX - 1,
        y: rect.midY - glyph.size.height * 0.5,
        width: glyph.size.width,
        height: glyph.size.height
    )
    let drawDim = { wordCtx.draw(glyph.dim, in: glyphRect) }
    let drawLit = { (context: inout GraphicsContext, opacity: Double) in
        context.opacity = opacity
        context.draw(glyph.lit, in: glyphRect)
    }

    if reduceMotion {
        if motion.fill >= 0.999 {
            drawLit(&wordCtx, 1.0)
        } else {
            drawDim()
        }
        return
    }

    guard let wave = rowWave else {
        drawDim()
        return
    }

    let solidX = wave.waveX
    let fadeEndX = wave.waveX + aheadFeather

    // 1. Strictly ahead of the wave front + subtle feather: pure dim glyph.
    if rect.minX >= fadeEndX {
        drawDim()
        return
    }

    // 2. Strictly behind the wave front (fully illuminated syllable).
    if rect.maxX <= solidX {
        let glowAmt = min(1.15, max(0, motion.glow))
        let litOpacity = 0.95 + 0.05 * min(1, glowAmt)
        drawLit(&wordCtx, litOpacity)
        return
    }

    // 3. Straddling `[solidX, fadeEndX]` — covers BOTH the actively singing character AND the
    //    leading edge of the upcoming character with one identical continuous gradient mask.
    drawDim()
    let fullCanvasRect = CGRect(origin: .zero, size: size)

    wordCtx.drawLayer { layer in
        layer.draw(glyph.lit, in: glyphRect)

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
    let fontSize: CGFloat
    let containerWidth: CGFloat
    let canvasHeight: CGFloat
    let renderPlan: LyricRenderPlan

    var items: [NotchLyricPlacedWord] { renderPlan.items }

    static func compute(words: [SongLyrics.Word], maxWidth: CGFloat) -> LyricLineLayout {
        let usableWidth = max(120, maxWidth - 8)
        let candidateSizes: [CGFloat] = [17.0, 15.0, 13.0]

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
        let topHeadroom: CGFloat = 7.0
        let bottomPad: CGFloat = 7.0

        var rows: [[(word: SongLyrics.Word, width: CGFloat, trimmedWidth: CGFloat)]] = [[]]
        var currentRowWidth: CGFloat = 0

        for word in words {
            let fullWidth = (word.text as NSString).size(withAttributes: attrs).width
            let trimmed = trimmingTrailingWhitespace(word.text)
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

        var placed: [NotchLyricPlacedWord] = []
        placed.reserveCapacity(words.count)
        var visualRows: [[Int]] = []
        visualRows.reserveCapacity(rows.count)

        for (rowIndex, row) in rows.enumerated() {
            let rowWidth: CGFloat = {
                guard !row.isEmpty else { return 0 }
                let prefix = row.dropLast().reduce(CGFloat(0)) { $0 + $1.width }
                return prefix + (row.last?.trimmedWidth ?? 0)
            }()
            var x = (maxWidth - rowWidth) * 0.5
            let y = topHeadroom + CGFloat(rowIndex) * (lineHeight + rowSpacing)
            var rowIndices: [Int] = []
            rowIndices.reserveCapacity(row.count)
            for token in row {
                rowIndices.append(placed.count)
                placed.append(NotchLyricPlacedWord(
                    word: token.word,
                    rect: CGRect(x: x, y: y, width: max(1, token.width), height: lineHeight)
                ))
                x += token.width
            }
            visualRows.append(rowIndices)
        }

        let visibleRowCount = min(2, max(1, rows.count))
        let totalHeight = topHeadroom + CGFloat(visibleRowCount) * lineHeight
            + CGFloat(max(0, visibleRowCount - 1)) * rowSpacing + bottomPad
        return (
            rows.count,
            LyricLineLayout(
                fontSize: fontSize,
                containerWidth: maxWidth,
                canvasHeight: totalHeight,
                renderPlan: LyricRenderPlan(
                    items: placed, visualRows: visualRows, rowStride: lineHeight + rowSpacing
                )
            )
        )
    }
}

/// Deterministic strictly single-line horizontal layout for the collapsed Notch chin lyric strip.
private struct CompactSingleLineLayout {
    let fontSize: CGFloat
    let totalWidth: CGFloat
    let items: [NotchLyricPlacedWord]

    static func compute(words: [SongLyrics.Word], availableWidth: CGFloat, canvasHeight: CGFloat) -> CompactSingleLineLayout {
        // Prefer 12pt semibold, step gently down to 11pt if that lets the entire line fit without panning.
        let primary = measure(words: words, fontSize: 12.0, canvasHeight: canvasHeight)
        if primary.totalWidth <= availableWidth {
            return primary
        }
        let slightlySmaller = measure(words: words, fontSize: 11.0, canvasHeight: canvasHeight)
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

        var placed: [NotchLyricPlacedWord] = []
        placed.reserveCapacity(words.count)
        var x: CGFloat = 0
        for (idx, word) in words.enumerated() {
            let fullWidth = (word.text as NSString).size(withAttributes: attrs).width
            let effectiveWidth: CGFloat
            if idx == words.count - 1 {
                let trimmed = trimmingTrailingWhitespace(word.text)
                effectiveWidth = trimmed.count == word.text.count
                    ? fullWidth
                    : (trimmed as NSString).size(withAttributes: attrs).width
            } else {
                effectiveWidth = fullWidth
            }
            placed.append(NotchLyricPlacedWord(word: word, rect: CGRect(x: x, y: y, width: max(1, fullWidth), height: lineHeight)))
            x += effectiveWidth
        }
        return CompactSingleLineLayout(fontSize: fontSize, totalWidth: x, items: placed)
    }
}

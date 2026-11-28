import AppKit
import SwiftUI
import SysPulseCore

/// Metal-backed 60fps Apple Music Sing word-by-word lyric renderer.
/// Renders per-syllable feathered left-to-right liquid illumination, dual-layer additive optical bloom
/// (crisp inner OLED white halo + airy album-tinted atmospheric aura), buoyant vertical float (`-2.2pt`),
/// and subtle vocal scale breath inside a single `Canvas` (zero SwiftUI ViewGraph churn per frame;
/// pauses automatically to 0 Hz when paused, scrubbing, or collapsed).
struct NotchTimedLyricLine: View {
    let words: [SongLyrics.Word]
    let track: NowPlayingTrack
    let scrub: TimeInterval?
    let accentNSColor: NSColor
    let reduceMotion: Bool

    @State private var measuredWidth: CGFloat = 364

    private var shouldRunDisplayLink: Bool {
        track.isPlaying && scrub == nil && !reduceMotion && !words.isEmpty
    }

    var body: some View {
        let layout = LyricLineLayout.compute(words: words, maxWidth: max(120, measuredWidth))

        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldRunDisplayLink)) { timeline in
            let elapsed = scrub ?? track.estimatedElapsed(at: timeline.date)
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { ctx, size in
                drawLine(ctx: ctx, size: size, layout: layout, elapsed: elapsed)
            }
            .frame(maxWidth: .infinity)
            .frame(height: layout.canvasHeight)
        }
        .scaleEffect((track.isPlaying || scrub != nil || reduceMotion) ? 1.0 : 0.965, anchor: .center)
        .opacity((track.isPlaying || scrub != nil) ? 1.0 : 0.76)
        .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.34, bounce: 0.12), value: track.isPlaying)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        if abs(geo.size.width - measuredWidth) > 1 { measuredWidth = geo.size.width }
                    }
                    .onChange(of: geo.size.width) { _, w in
                        if abs(w - measuredWidth) > 1 { measuredWidth = w }
                    }
            }
        )
    }

    private func drawLine(ctx: GraphicsContext, size: CGSize, layout: LyricLineLayout, elapsed: TimeInterval) {
        let font = Font.system(size: layout.fontSize, weight: .bold)
        let originXOffset = (size.width - layout.containerWidth) * 0.5
        // Rich, airy album-tinted atmospheric light (brightened so dark covers still emit clean colored aura).
        let auraColor = Color(nsColor: NSColor.white.blended(withFraction: 0.62, of: accentNSColor) ?? accentNSColor)
        let crestColor = Color(nsColor: NSColor.white.blended(withFraction: 0.25, of: accentNSColor) ?? .white)

        for item in layout.items {
            let word = item.word
            let motion = reduceMotion
                ? SongLyrics.Word.Motion(fill: elapsed >= word.start ? 1 : 0, lift: 0, glow: 0)
                : word.appleMusicMotion(at: elapsed)

            let rect = CGRect(
                x: item.rect.minX + originXOffset,
                y: item.rect.minY,
                width: item.rect.width,
                height: item.rect.height
            )
            let cx = rect.midX
            let cy = rect.midY

            var wordCtx = ctx
            if !reduceMotion && motion.lift > 0.002 {
                // Smooth rising-tide elevation (-1.65pt) with zero jittery scale popping on normal syllables;
                // only genuinely sustained notes (lift > 1.0) breathe gently up to 1.036x.
                let yLift = -1.65 * CGFloat(motion.lift)
                let sustainSwell = max(0, motion.lift - 1.0)
                let scale = 1.0 + 0.095 * CGFloat(sustainSwell)
                wordCtx.translateBy(x: cx, y: cy + yLift)
                if scale > 1.0005 {
                    wordCtx.scaleBy(x: scale, y: scale)
                }
                wordCtx.translateBy(x: -cx, y: -cy)
            }

            let drawPoint = CGPoint(x: rect.minX, y: rect.minY)
            let glowAmt = min(1.25, max(0, motion.glow))

            if motion.fill <= 0.001 {
                let dim = wordCtx.resolve(
                    Text(verbatim: word.text)
                        .font(font)
                        .foregroundStyle(.white.opacity(0.32))
                )
                wordCtx.draw(dim, at: drawPoint, anchor: .topLeading)
                continue
            }

            if motion.fill >= 0.999 {
                let lit = wordCtx.resolve(
                    Text(verbatim: word.text)
                        .font(font)
                        .foregroundStyle(.white.opacity(0.95 + 0.05 * min(1, glowAmt)))
                )
                if !reduceMotion && glowAmt > 0.02 {
                    // Dual-layer additive optical bloom: airy outer album-color aura + crisp inner OLED white halo.
                    wordCtx.drawLayer { auraLayer in
                        auraLayer.blendMode = .plusLighter
                        auraLayer.addFilter(.shadow(
                            color: auraColor.opacity(0.42 * glowAmt),
                            radius: 8.5 + 4.0 * CGFloat(glowAmt),
                            x: 0, y: 0
                        ))
                        auraLayer.opacity = 0.65
                        auraLayer.draw(lit, at: drawPoint, anchor: .topLeading)
                    }
                    wordCtx.drawLayer { coreLayer in
                        coreLayer.blendMode = .plusLighter
                        coreLayer.addFilter(.shadow(
                            color: Color.white.opacity(0.40 * glowAmt),
                            radius: 2.5 + 1.2 * CGFloat(glowAmt),
                            x: 0, y: 0
                        ))
                        coreLayer.draw(lit, at: drawPoint, anchor: .topLeading)
                    }
                } else {
                    wordCtx.draw(lit, at: drawPoint, anchor: .topLeading)
                }
                continue
            }

            // Actively singing syllable: translucent unsung ghost + feathered liquid light wave with luminous crest.
            let dim = wordCtx.resolve(
                Text(verbatim: word.text)
                    .font(font)
                    .foregroundStyle(.white.opacity(0.32))
            )
            wordCtx.draw(dim, at: drawPoint, anchor: .topLeading)

            let lit = wordCtx.resolve(
                Text(verbatim: word.text)
                    .font(font)
                    .foregroundStyle(.white)
            )
            let w = max(1, rect.width)
            let feather = min(max(w * 0.62, 12.0), 28.0)
            let leadX = rect.minX + CGFloat(motion.fill) * (w + feather)
            let solidX = leadX - feather
            let fullCanvasRect = CGRect(origin: .zero, size: size)

            // 1. Pure glyph-shaped outer atmospheric album-color bloom (zero bounding-box rectangle)
            if !reduceMotion && glowAmt > 0.02 {
                wordCtx.drawLayer { auraLayer in
                    auraLayer.blendMode = .plusLighter
                    auraLayer.drawLayer { inner in
                        inner.addFilter(.shadow(
                            color: auraColor.opacity(0.56 * glowAmt),
                            radius: 10.5 + 4.0 * CGFloat(glowAmt),
                            x: 0, y: 0
                        ))
                        inner.opacity = 0.78
                        inner.draw(lit, at: drawPoint, anchor: .topLeading)

                        inner.blendMode = .destinationIn
                        inner.fill(
                            Path(fullCanvasRect),
                            with: .linearGradient(
                                Gradient(colors: [.white, .clear]),
                                startPoint: CGPoint(x: solidX - 8, y: cy),
                                endPoint: CGPoint(x: leadX + 8, y: cy)
                            )
                        )
                    }
                }
            }

            // 2. Crisp pure-white illuminated glyph + tight OLED stroke halo (feathered smoothly left-to-right)
            wordCtx.drawLayer { layer in
                if !reduceMotion && glowAmt > 0.02 {
                    layer.addFilter(.shadow(
                        color: crestColor.opacity(0.54 * glowAmt),
                        radius: 2.8 + 1.4 * CGFloat(glowAmt),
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
                        endPoint: CGPoint(x: leadX, y: cy)
                    )
                )
            }
        }
    }
}

/// Pure, deterministic 1–2 line centered word layout engine using native AppKit font metrics.
/// Reserves generous vertical glow headroom so additive optical bloom dissolves cleanly without clipping.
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

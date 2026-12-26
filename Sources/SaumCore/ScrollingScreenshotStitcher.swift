import CoreGraphics
import Foundation

/// Architecture: matches overlapping screenshot frames and incrementally commits detached image slices.
/// Invariants: width remains fixed, overlap is required, and total height and frame count stay bounded.
/// Troubleshooting: inspect frame dimensions, scrollbar masking, texture, and seam rows when overlaps are rejected.
public enum ScrollingStitchStatus: Sendable, Equatable {
    case initial(pixelWidth: Int, pixelHeight: Int)
    case appended(deltaPixels: Int, totalWidth: Int, totalHeight: Int, frameCount: Int)
    case unchanged(consecutiveUnchanged: Int)
    case rejectedOverlap
    case heightLimitReached(totalWidth: Int, totalHeight: Int)
    case memoryLimitReached(totalWidth: Int, totalHeight: Int)
    case allocationFailed(totalWidth: Int, totalHeight: Int)
}

public struct ScrollingStitchConfiguration: Sendable, Equatable {
    public let maxTotalHeightPixels: Int
    public let maxFrames: Int
    public let rightScrollbarIgnorePixels: Int
    public let maxUnchangedBeforeBottom: Int
    public let maxLiveBufferBytes: Int

    public init(
        maxTotalHeightPixels: Int = 24_000,
        maxFrames: Int = 60,
        rightScrollbarIgnorePixels: Int = 36,
        maxUnchangedBeforeBottom: Int = 3,
        maxLiveBufferBytes: Int = 320 * 1_024 * 1_024
    ) {
        self.maxTotalHeightPixels = maxTotalHeightPixels
        self.maxFrames = maxFrames
        self.rightScrollbarIgnorePixels = rightScrollbarIgnorePixels
        self.maxUnchangedBeforeBottom = maxUnchangedBeforeBottom
        self.maxLiveBufferBytes = maxLiveBufferBytes
    }
}

public struct ScrollingScreenshotStitcher: Sendable {
    public private(set) var totalPixelWidth = 0
    public private(set) var totalPixelHeight = 0
    public private(set) var frameCount = 0
    public private(set) var consecutiveUnchangedCount = 0

    private let configuration: ScrollingStitchConfiguration
    private var committedSlices: [CGImage] = []
    private var committedHeight = 0
    private var lastFrame: CGImage?
    private var tailStartY = 0
    private var previousSignature: FrameSignature?
    public private(set) var hasReachedMemoryLimit = false
    public private(set) var hasFailedAllocation = false

    public init(configuration: ScrollingStitchConfiguration = ScrollingStitchConfiguration()) {
        self.configuration = configuration
    }

    public var hasReachedBottom: Bool {
        consecutiveUnchangedCount >= max(configuration.maxUnchangedBeforeBottom, 1)
    }

    public var hasReachedHeightLimit: Bool {
        hasReachedMemoryLimit || hasFailedAllocation || (lastFrame != nil && (
            totalPixelHeight >= configuration.maxTotalHeightPixels || frameCount >= configuration.maxFrames
        ))
    }

    public mutating func append(_ frame: CGImage) -> ScrollingStitchStatus {
        if hasReachedHeightLimit {
            if hasReachedMemoryLimit { return .memoryLimitReached(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight) }
            if hasFailedAllocation { return .allocationFailed(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight) }
            return .heightLimitReached(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight)
        }
        let budgetHeight = maximumTotalHeight(bytesPerRow: frame.bytesPerRow, frameHeight: frame.height)
        if budgetHeight <= 0 {
            hasReachedMemoryLimit = true
            totalPixelWidth = lastFrame?.width ?? frame.width
            return .memoryLimitReached(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight)
        }
        guard let signature = FrameSignature(image: frame, ignoredRightPixels: configuration.rightScrollbarIgnorePixels) else {
            return .rejectedOverlap
        }

        guard let previousSignature, let previousFrame = lastFrame else {
            guard configuration.maxTotalHeightPixels > 0, configuration.maxFrames > 0 else {
                return .heightLimitReached(totalWidth: 0, totalHeight: 0)
            }
            let initialHeight = min(frame.height, configuration.maxTotalHeightPixels, budgetHeight)
            let baseFrame: CGImage
            if initialHeight == frame.height {
                baseFrame = frame
            } else {
                guard let cropped = Self.detachCroppedSlice(
                    frame, rect: CGRect(x: 0, y: 0, width: frame.width, height: initialHeight)
                ) else {
                    hasFailedAllocation = true
                    totalPixelWidth = frame.width
                    return .allocationFailed(totalWidth: frame.width, totalHeight: 0)
                }
                baseFrame = cropped
            }

            let seamY = Self.interiorSeamY(forHeight: baseFrame.height)
            if seamY > 0, seamY < baseFrame.height {
                guard let topSlice = Self.detachCroppedSlice(
                    baseFrame, rect: CGRect(x: 0, y: 0, width: baseFrame.width, height: seamY)
                ) else {
                    hasFailedAllocation = true
                    totalPixelWidth = frame.width
                    return .allocationFailed(totalWidth: frame.width, totalHeight: 0)
                }
                committedSlices = [topSlice]
                committedHeight = seamY
                tailStartY = seamY
            } else {
                committedSlices = []
                committedHeight = 0
                tailStartY = 0
            }
            lastFrame = baseFrame
            totalPixelWidth = baseFrame.width
            totalPixelHeight = baseFrame.height
            frameCount = 1
            self.previousSignature = signature
            hasReachedMemoryLimit = budgetHeight < configuration.maxTotalHeightPixels && initialHeight >= budgetHeight
            if hasReachedMemoryLimit {
                return .memoryLimitReached(totalWidth: baseFrame.width, totalHeight: baseFrame.height)
            }
            return .initial(pixelWidth: baseFrame.width, pixelHeight: baseFrame.height)
        }

        guard frame.width == totalPixelWidth, signature.height == previousSignature.height else {
            return .rejectedOverlap
        }

        if meanDifference(
            previousSignature,
            signature,
            matchingPreviousRows: interiorRows(height: signature.height),
            shift: 0,
            requireEqualHeight: true
        ) < 1.8 {
            consecutiveUnchangedCount += 1
            return .unchanged(consecutiveUnchanged: consecutiveUnchangedCount)
        }

        guard let delta = findDownwardShift(previousSignature, signature) else {
            return .rejectedOverlap
        }

        let allowedHeight = max(
            min(configuration.maxTotalHeightPixels, budgetHeight) - totalPixelHeight,
            0
        )
        let actualDelta = min(delta, allowedHeight)
        guard actualDelta > 0 else {
            hasReachedMemoryLimit = budgetHeight <= totalPixelHeight
            return hasReachedMemoryLimit
                ? .memoryLimitReached(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight)
                : .heightLimitReached(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight)
        }

        if actualDelta < delta {
            // Reached height cap mid-step: commit previous tail cleanly, then append only the remaining bottom rows.
            guard let finalStrip = Self.detachCroppedSlice(
                frame, rect: CGRect(x: 0, y: frame.height - delta, width: frame.width, height: actualDelta)
            ) else {
                hasFailedAllocation = true
                return .allocationFailed(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight)
            }
            if tailStartY < previousFrame.height {
                guard let prevTail = Self.detachCroppedSlice(
                   previousFrame,
                   rect: CGRect(x: 0, y: tailStartY, width: previousFrame.width, height: previousFrame.height - tailStartY)
                ) else {
                    hasFailedAllocation = true
                    return .allocationFailed(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight)
                }
                committedSlices.append(prevTail)
                committedHeight += prevTail.height
            }
            committedSlices.append(finalStrip)
            committedHeight += finalStrip.height
            lastFrame = frame
            tailStartY = frame.height
            totalPixelHeight = committedHeight
            frameCount += 1
            self.previousSignature = signature
            consecutiveUnchangedCount = 0
            hasReachedMemoryLimit = budgetHeight < configuration.maxTotalHeightPixels
                && totalPixelHeight >= budgetHeight
            return .appended(
                deltaPixels: actualDelta,
                totalWidth: totalPixelWidth,
                totalHeight: totalPixelHeight,
                frameCount: frameCount
            )
        }

        // Stitch along the clean interior seam above floating bottom chrome (e.g. scroll-to-bottom buttons / sticky footers)
        // and below sticky top headers, keeping the bottom tail uncommitted until finalize().
        let stickyTop = Self.stickyTopInset(forHeight: frame.height)
        let newTailStartY = Self.interiorSeamY(forHeight: frame.height)
        let correspondingY = tailStartY - delta

        var addedSlices: [CGImage] = []
        var addedHeight = 0

        if correspondingY >= stickyTop {
            let stripHeight = newTailStartY - correspondingY
            guard stripHeight > 0,
                  let cleanStrip = Self.detachCroppedSlice(
                      frame, rect: CGRect(x: 0, y: correspondingY, width: frame.width, height: stripHeight)
                  ) else {
                hasFailedAllocation = true
                return .allocationFailed(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight)
            }
            addedSlices.append(cleanStrip)
            addedHeight += cleanStrip.height
        } else {
            let bridgeHeight = min(stickyTop - correspondingY, previousFrame.height - tailStartY)
            if bridgeHeight > 0 {
                guard let bridgeSlice = Self.detachCroppedSlice(
                    previousFrame, rect: CGRect(x: 0, y: tailStartY, width: previousFrame.width, height: bridgeHeight)
                ) else {
                    hasFailedAllocation = true
                    return .allocationFailed(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight)
                }
                addedSlices.append(bridgeSlice)
                addedHeight += bridgeSlice.height
            }
            let currentStart = correspondingY + bridgeHeight
            let stripHeight = newTailStartY - currentStart
            if stripHeight > 0 {
                guard let cleanStrip = Self.detachCroppedSlice(
                    frame, rect: CGRect(x: 0, y: currentStart, width: frame.width, height: stripHeight)
                ) else {
                    hasFailedAllocation = true
                    return .allocationFailed(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight)
                }
                addedSlices.append(cleanStrip)
                addedHeight += cleanStrip.height
            }
        }

        committedSlices.append(contentsOf: addedSlices)
        committedHeight += addedHeight
        lastFrame = frame
        tailStartY = newTailStartY
        totalPixelHeight = committedHeight + max(frame.height - tailStartY, 0)
        frameCount += 1
        self.previousSignature = signature
        consecutiveUnchangedCount = 0
        hasReachedMemoryLimit = budgetHeight < configuration.maxTotalHeightPixels
            && totalPixelHeight >= budgetHeight
        return .appended(
            deltaPixels: actualDelta,
            totalWidth: totalPixelWidth,
            totalHeight: totalPixelHeight,
            frameCount: frameCount
        )
    }

    public func finalize() -> CGImage? {
        guard let lastFrame else { return nil }
        var allSlices = committedSlices
        if tailStartY < lastFrame.height {
            if tailStartY == 0 {
                allSlices.append(lastFrame)
            } else {
                guard let tail = Self.detachCroppedSlice(
                    lastFrame, rect: CGRect(x: 0, y: tailStartY, width: lastFrame.width, height: lastFrame.height - tailStartY)
                ) else { return nil }
                allSlices.append(tail)
            }
        }
        guard let firstSlice = allSlices.first else { return nil }
        guard allSlices.count > 1 else { return firstSlice }

        let finalHeight = allSlices.reduce(0) { $0 + $1.height }
        guard finalHeight <= maximumTotalHeight(bytesPerRow: lastFrame.bytesPerRow, frameHeight: lastFrame.height) else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: totalPixelWidth,
            height: finalHeight,
            bitsPerComponent: 8,
            bytesPerRow: totalPixelWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        var top = finalHeight
        for slice in allSlices {
            top -= slice.height
            context.draw(slice, in: CGRect(x: 0, y: top, width: slice.width, height: slice.height))
        }
        return context.makeImage()
    }

    public mutating func reset() {
        totalPixelWidth = 0
        totalPixelHeight = 0
        frameCount = 0
        consecutiveUnchangedCount = 0
        committedSlices.removeAll(keepingCapacity: false)
        committedHeight = 0
        lastFrame = nil
        tailStartY = 0
        previousSignature = nil
        hasReachedMemoryLimit = false
        hasFailedAllocation = false
    }

    package func maximumTotalHeight(bytesPerRow: Int, frameHeight: Int) -> Int {
        guard bytesPerRow > 0, frameHeight > 0, configuration.maxLiveBufferBytes > 0 else { return 0 }
        // Reserve the previous frame, detached strips (including the tail), and the final canvas.
        let budgetRows = configuration.maxLiveBufferBytes / bytesPerRow
        guard budgetRows > frameHeight else { return 0 }
        return (budgetRows - frameHeight) / 2
    }

    private static func detachCroppedSlice(_ source: CGImage, rect: CGRect) -> CGImage? {
        guard let cropped = source.cropping(to: rect) else { return nil }
        let width = cropped.width
        let height = cropped.height
        let colorSpace = cropped.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: cropped.bitsPerComponent,
            bytesPerRow: width * ((cropped.bitsPerPixel + 7) / 8),
            space: colorSpace,
            bitmapInfo: cropped.bitmapInfo.rawValue
        ) else { return nil }
        context.interpolationQuality = .none
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func stickyTopInset(forHeight height: Int) -> Int {
        min(max(Int(Double(height) * 0.14), 0), min(160, max(height - 1, 0)))
    }

    private static func interiorSeamY(forHeight height: Int) -> Int {
        guard height > 32 else { return height }
        let bottomGuard = min(max(Int(Double(height) * 0.24), 48), min(240, height / 2))
        return max(stickyTopInset(forHeight: height) + 16, height - bottomGuard)
    }

    /// Matches only the content band between sticky UI guards, using row projections before pixel comparison.
    private func findDownwardShift(_ previous: FrameSignature, _ current: FrameSignature) -> Int? {
        let height = previous.height
        let stickyTop = Self.stickyTopInset(forHeight: height)
        let stickyBottomInset = min(Int(Double(height) * 0.12), 120)
        let stickyBottom = min(max(height - stickyBottomInset, stickyTop + 1), height)
        let maximumShift = Int(Double(height) * 0.80)
        guard maximumShift >= 4 else { return nil }

        var coarse: [(shift: Int, projectionDifference: Double)] = []
        for shift in stride(from: 4, through: maximumShift, by: 4) {
            let start = max(stickyTop, shift + stickyTop)
            guard stickyBottom - start >= 16 else { continue }
            let rows = start..<stickyBottom
            guard verticalVariation(previous, rows: rows) >= 2 else { continue }
            coarse.append((shift, projectedDifference(previous, current, rows: rows, shift: shift)))
        }
        coarse.sort { $0.projectionDifference < $1.projectionDifference }
        let shortlist = coarse.prefix(16)
        guard !shortlist.isEmpty else { return nil }

        var exactCoarse: [(shift: Int, difference: Double)] = []
        for candidate in shortlist {
            let rows = max(stickyTop, candidate.shift + stickyTop)..<stickyBottom
            let difference = meanDifference(
                previous,
                current,
                matchingPreviousRows: rows,
                shift: candidate.shift,
                rowStep: 2,
                columnStep: 4
            )
            exactCoarse.append((candidate.shift, difference))
        }
        exactCoarse.sort { $0.difference < $1.difference }
        let candidates = exactCoarse.prefix(3)

        var bestShift: Int?
        var bestDifference = Double.infinity
        for candidate in candidates {
            let lower = max(4, candidate.shift - 6)
            let upper = min(maximumShift, candidate.shift + 6)
            for shift in lower...upper {
                let start = max(stickyTop, shift + stickyTop)
                guard stickyBottom - start >= 16 else { continue }
                let rows = start..<stickyBottom
                guard verticalVariation(previous, rows: rows) >= 2 else { continue }
                let difference = meanDifference(previous, current, matchingPreviousRows: rows, shift: shift)
                if difference < bestDifference {
                    bestDifference = difference
                    bestShift = shift
                }
            }
        }
        guard bestDifference <= 16 else { return nil }
        return bestShift
    }

    private func projectedDifference(
        _ lhs: FrameSignature,
        _ rhs: FrameSignature,
        rows: Range<Int>,
        shift: Int
    ) -> Double {
        let sampleCount = min(rows.count, 16)
        guard sampleCount > 0 else { return .infinity }
        var difference = 0.0
        for sample in 0..<sampleCount {
            let row = rows.lowerBound + sample * rows.count / sampleCount
            let currentRow = row - shift
            difference += lhs.rowProjectionDifference(at: row, from: rhs, row: currentRow)
        }
        return difference / Double(sampleCount)
    }

    private func interiorRows(height: Int) -> Range<Int> {
        let top = min(Int(Double(height) * 0.15), max(height - 1, 0))
        let bottom = min(max(Int(Double(height) * 0.85), top + 1), height)
        return top..<bottom
    }

    private func verticalVariation(_ signature: FrameSignature, rows: Range<Int>) -> Double {
        guard rows.count > 1 else { return 0 }
        let difference = signature.rowVariationPrefix[rows.upperBound] - signature.rowVariationPrefix[rows.lowerBound + 1]
        let samples = (rows.count - 1) * signature.columns
        return samples == 0 ? 0 : Double(difference) / Double(samples)
    }

    private func meanDifference(
        _ lhs: FrameSignature,
        _ rhs: FrameSignature,
        matchingPreviousRows rows: Range<Int>,
        shift: Int = 0,
        rowStep: Int = 1,
        columnStep: Int = 1,
        requireEqualHeight: Bool = false
    ) -> Double {
        guard lhs.columns == rhs.columns, !rows.isEmpty,
              !requireEqualHeight || lhs.height == rhs.height else { return .infinity }
        var difference = 0.0
        var samples = 0
        for row in stride(from: rows.lowerBound, to: rows.upperBound, by: max(rowStep, 1)) {
            let currentRow = row - shift
            guard currentRow >= 0, currentRow < rhs.height else { continue }
            for column in stride(from: 0, to: lhs.columns, by: max(columnStep, 1)) {
                difference += abs(
                    Double(lhs.luma[row * lhs.columns + column]) -
                        Double(rhs.luma[currentRow * rhs.columns + column])
                )
                samples += 1
            }
        }
        return samples == 0 ? .infinity : difference / Double(samples)
    }
}

struct FrameSignature: Sendable {
    let height: Int
    let columns: Int
    let luma: [UInt8]
    let rowVariationPrefix: [Int]
    let rowProjections: [UInt64]

    func rowProjectionDifference(at row: Int, from other: FrameSignature, row otherRow: Int) -> Double {
        let lhs = rowProjections[row]
        let rhs = other.rowProjections[otherRow]
        var difference = 0
        for shift in stride(from: 0, to: 64, by: 8) {
            let lhsValue = Int((lhs >> shift) & 0xFF)
            let rhsValue = Int((rhs >> shift) & 0xFF)
            difference += abs(lhsValue - rhsValue)
        }
        return Double(difference)
    }

    init?(image: CGImage, ignoredRightPixels: Int) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let left = min(4, max(width - 1, 0))
        let right = width > max(ignoredRightPixels, 0) * 3
            ? max(left + 1, width - max(ignoredRightPixels, 0))
            : width
        let sampleWidth = max(right - left, 1)
        let columns = min(sampleWidth, 256)
        guard let source = image.cropping(to: CGRect(x: left, y: 0, width: sampleWidth, height: height)),
              let narrowContext = CGContext(
            data: nil,
            width: columns,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let narrowData = narrowContext.data else { return nil }
        narrowContext.interpolationQuality = .none
        narrowContext.draw(source, in: CGRect(x: 0, y: 0, width: columns, height: height))
        let sampledPixels = UnsafeBufferPointer(
            start: narrowData.bindMemory(to: UInt8.self, capacity: narrowContext.bytesPerRow * height),
            count: narrowContext.bytesPerRow * height
        )
        var values = [UInt8](repeating: 0, count: columns * height)
        for row in 0..<height {
            let sourceStart = row * narrowContext.bytesPerRow
            let destinationStart = row * columns
            values.replaceSubrange(
                destinationStart..<(destinationStart + columns),
                with: sampledPixels[sourceStart..<(sourceStart + columns)]
            )
        }
        var rowVariationPrefix = [Int](repeating: 0, count: height + 1)
        var rowProjections = [UInt64](repeating: 0, count: height)
        let bandWidth = max(columns / 8, 1)
        for row in 0..<height {
            var projection: UInt64 = 0
            for band in 0..<8 {
                let start = band * bandWidth
                let end = band == 7 ? columns : min(start + bandWidth, columns)
                guard start < end else { continue }
                var total = 0
                for column in start..<end {
                    total += Int(values[row * columns + column])
                }
                projection |= UInt64(total / (end - start)) << (band * 8)
            }
            rowProjections[row] = projection
            guard row > 0 else { continue }
            var rowVariation = 0
            for column in 0..<columns {
                rowVariation += abs(Int(values[row * columns + column]) - Int(values[(row - 1) * columns + column]))
            }
            rowVariationPrefix[row + 1] = rowVariationPrefix[row] + rowVariation
        }
        self.height = height
        self.columns = columns
        luma = values
        self.rowVariationPrefix = rowVariationPrefix
        self.rowProjections = rowProjections
    }
}

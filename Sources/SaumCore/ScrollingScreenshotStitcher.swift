import CoreGraphics
import Foundation

public enum ScrollingStitchStatus: Sendable, Equatable {
    case initial(pixelWidth: Int, pixelHeight: Int)
    case appended(deltaPixels: Int, totalWidth: Int, totalHeight: Int, frameCount: Int)
    case unchanged(consecutiveUnchanged: Int)
    case rejectedOverlap
    case heightLimitReached(totalWidth: Int, totalHeight: Int)
}

public struct ScrollingStitchConfiguration: Sendable, Equatable {
    public let maxTotalHeightPixels: Int
    public let maxFrames: Int
    public let rightScrollbarIgnorePixels: Int
    public let maxUnchangedBeforeBottom: Int

    public init(
        maxTotalHeightPixels: Int = 24_000,
        maxFrames: Int = 60,
        rightScrollbarIgnorePixels: Int = 36,
        maxUnchangedBeforeBottom: Int = 3
    ) {
        self.maxTotalHeightPixels = maxTotalHeightPixels
        self.maxFrames = maxFrames
        self.rightScrollbarIgnorePixels = rightScrollbarIgnorePixels
        self.maxUnchangedBeforeBottom = maxUnchangedBeforeBottom
    }
}

public struct ScrollingScreenshotStitcher: Sendable {
    public private(set) var totalPixelWidth = 0
    public private(set) var totalPixelHeight = 0
    public private(set) var frameCount = 0
    public private(set) var consecutiveUnchangedCount = 0

    private let configuration: ScrollingStitchConfiguration
    private var slices: [CGImage] = []
    private var previousSignature: FrameSignature?

    public init(configuration: ScrollingStitchConfiguration = ScrollingStitchConfiguration()) {
        self.configuration = configuration
    }

    public var hasReachedBottom: Bool {
        consecutiveUnchangedCount >= max(configuration.maxUnchangedBeforeBottom, 1)
    }

    public var hasReachedHeightLimit: Bool {
        !slices.isEmpty && (totalPixelHeight >= configuration.maxTotalHeightPixels || frameCount >= configuration.maxFrames)
    }

    public mutating func append(_ frame: CGImage) -> ScrollingStitchStatus {
        guard let signature = FrameSignature(image: frame, ignoredRightPixels: configuration.rightScrollbarIgnorePixels) else {
            return .rejectedOverlap
        }

        guard let previousSignature else {
            guard configuration.maxTotalHeightPixels > 0, configuration.maxFrames > 0 else {
                return .heightLimitReached(totalWidth: 0, totalHeight: 0)
            }
            let initialHeight = min(frame.height, configuration.maxTotalHeightPixels)
            guard initialHeight == frame.height else {
                guard let cropped = frame.cropping(to: CGRect(x: 0, y: 0, width: frame.width, height: initialHeight)) else {
                    return .rejectedOverlap
                }
                slices = [cropped]
                totalPixelWidth = frame.width
                totalPixelHeight = initialHeight
                frameCount = 1
                self.previousSignature = signature
                return .initial(pixelWidth: frame.width, pixelHeight: initialHeight)
            }
            slices = [frame]
            totalPixelWidth = frame.width
            totalPixelHeight = frame.height
            frameCount = 1
            self.previousSignature = signature
            return .initial(pixelWidth: frame.width, pixelHeight: frame.height)
        }

        guard frame.width == totalPixelWidth, signature.height == previousSignature.height else {
            return .rejectedOverlap
        }
        guard !hasReachedHeightLimit else {
            return .heightLimitReached(totalWidth: totalPixelWidth, totalHeight: totalPixelHeight)
        }

        if meanDifference(previousSignature, signature, rows: interiorRows(height: signature.height)) < 1.8 {
            consecutiveUnchangedCount += 1
            return .unchanged(consecutiveUnchanged: consecutiveUnchangedCount)
        }

        guard let delta = findDownwardShift(previousSignature, signature) else {
            return .rejectedOverlap
        }

        let allowedHeight = max(configuration.maxTotalHeightPixels - totalPixelHeight, 0)
        let actualDelta = min(delta, allowedHeight)
        guard actualDelta > 0,
              let strip = frame.cropping(
                to: CGRect(x: 0, y: frame.height - delta, width: frame.width, height: actualDelta)
              ) else {
            return .rejectedOverlap
        }
        slices.append(strip)
        totalPixelHeight += actualDelta
        frameCount += 1
        self.previousSignature = signature
        consecutiveUnchangedCount = 0
        return .appended(
            deltaPixels: actualDelta,
            totalWidth: totalPixelWidth,
            totalHeight: totalPixelHeight,
            frameCount: frameCount
        )
    }

    public func finalize() -> CGImage? {
        guard let firstSlice = slices.first else { return nil }
        guard slices.count > 1 else { return firstSlice }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: totalPixelWidth,
            height: totalPixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: totalPixelWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        var top = totalPixelHeight
        for slice in slices {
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
        slices.removeAll(keepingCapacity: false)
        previousSignature = nil
    }

    private func findDownwardShift(_ previous: FrameSignature, _ current: FrameSignature) -> Int? {
        let height = previous.height
        let stickyTop = min(max(Int(Double(height) * 0.14), 0), min(160, max(height - 1, 0)))
        let stickyBottomInset = min(Int(Double(height) * 0.10), 100)
        let stickyBottom = min(max(height - stickyBottomInset, stickyTop + 1), height)
        let maximumShift = Int(Double(height) * 0.80)
        guard maximumShift >= 4 else { return nil }

        var coarse: [(shift: Int, difference: Double)] = []
        for shift in stride(from: 4, through: maximumShift, by: 4) {
            let start = max(stickyTop, shift + stickyTop)
            guard stickyBottom - start >= 16 else { continue }
            let rows = start..<stickyBottom
            guard verticalVariation(previous, rows: rows) >= 2 else { continue }
            let difference = meanDifference(previous, current, matchingPreviousRows: rows, shift: shift)
            coarse.append((shift, difference))
        }
        coarse.sort { $0.difference < $1.difference }
        let candidates = coarse.prefix(3)
        guard !candidates.isEmpty else { return nil }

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

    private func interiorRows(height: Int) -> Range<Int> {
        let top = min(Int(Double(height) * 0.15), max(height - 1, 0))
        let bottom = min(max(Int(Double(height) * 0.85), top + 1), height)
        return top..<bottom
    }

    private func verticalVariation(_ signature: FrameSignature, rows: Range<Int>) -> Double {
        guard rows.count > 1 else { return 0 }
        var difference = 0.0
        var samples = 0
        for row in rows.dropFirst() {
            for column in 0..<signature.columns {
                difference += abs(
                    Double(signature.luma[row * signature.columns + column]) -
                        Double(signature.luma[(row - 1) * signature.columns + column])
                )
                samples += 1
            }
        }
        return samples == 0 ? 0 : difference / Double(samples)
    }

    private func meanDifference(_ lhs: FrameSignature, _ rhs: FrameSignature, rows: Range<Int>) -> Double {
        guard lhs.columns == rhs.columns, lhs.height == rhs.height, !rows.isEmpty else { return .infinity }
        var difference = 0.0
        var samples = 0
        for row in rows {
            for column in 0..<lhs.columns {
                let index = row * lhs.columns + column
                difference += abs(Double(lhs.luma[index]) - Double(rhs.luma[index]))
                samples += 1
            }
        }
        return samples == 0 ? .infinity : difference / Double(samples)
    }

    private func meanDifference(
        _ lhs: FrameSignature,
        _ rhs: FrameSignature,
        matchingPreviousRows rows: Range<Int>,
        shift: Int
    ) -> Double {
        guard lhs.columns == rhs.columns, !rows.isEmpty else { return .infinity }
        var difference = 0.0
        var samples = 0
        for row in rows {
            let currentRow = row - shift
            guard currentRow >= 0, currentRow < rhs.height else { continue }
            for column in 0..<lhs.columns {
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

private struct FrameSignature: Sendable {
    let height: Int
    let columns: Int
    let luma: [UInt8]

    init?(image: CGImage, ignoredRightPixels: Int) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let left = min(4, max(width - 1, 0))
        let right = width > max(ignoredRightPixels, 0) * 3
            ? max(left + 1, width - max(ignoredRightPixels, 0))
            : width
        let sampleWidth = max(right - left, 1)
        let columns = min(sampleWidth, 256)
        var values = [UInt8](repeating: 0, count: columns * height)
        for row in 0..<height {
            for column in 0..<columns {
                let x = left + min((column * sampleWidth) / columns, sampleWidth - 1)
                let offset = (row * width + x) * 4
                let r = Int(pixels[offset]) * 54
                let g = Int(pixels[offset + 1]) * 183
                let b = Int(pixels[offset + 2]) * 19
                let lumaValue = min(255, (r + g + b) >> 8)
                values[row * columns + column] = UInt8(lumaValue)
            }
        }
        self.height = height
        self.columns = columns
        luma = values
    }
}

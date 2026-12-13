import Foundation

public struct TrendSample: Equatable, Sendable {
    public let timestamp: Date
    public let value: Double

    public init(timestamp: Date, value: Double) {
        self.timestamp = timestamp
        self.value = value
    }
}

public enum TrendHoverSelection {
    public static func index(at horizontalPosition: Double, width: Double, sampleCount: Int) -> Int? {
        guard sampleCount > 0, horizontalPosition.isFinite, width.isFinite, width > 5 else { return nil }
        let fraction = min(max((horizontalPosition - 2.5) / (width - 5), 0), 1)
        return Int((fraction * Double(sampleCount - 1)).rounded())
    }
}

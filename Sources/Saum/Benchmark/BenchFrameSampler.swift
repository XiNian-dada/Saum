import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

@available(macOS 14.0, *)
@MainActor
final class BenchFrameSampler: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Event: Codable, Sendable {
        let label: String
        let timestampMilliseconds: Double
        let frameIndex: Int
    }

    struct Summary: Codable, Sendable {
        let schemaVersion: Int
        let mode: UIBenchMode
        let source: BenchWindowHost.CaptureSource
        let targetFPS: Double
        let frameCount: Int
        let durationMilliseconds: Double
        let p50Milliseconds: Double
        let p95Milliseconds: Double
        let maxIntervalMilliseconds: Double
        let estimatedDroppedFrames: Int
        let estimatedDroppedFrameRate: Double
        let firstFrameVisible: Bool
        let firstNonBlankFrameIndex: Int?
        let intervals: [Double]
        let events: [Event]
    }

    let mode: UIBenchMode
    let source: BenchWindowHost.CaptureSource
    let targetFPS: Double
    private(set) var frameCount = 0
    private(set) var durationMilliseconds = 0.0
    private(set) var p50Milliseconds = 0.0
    private(set) var p95Milliseconds = 0.0
    private(set) var maxIntervalMilliseconds = 0.0
    private(set) var estimatedDroppedFrames = 0
    private(set) var estimatedDroppedFrameRate = 0.0
    private(set) var firstFrameVisible = false
    private(set) var firstNonBlankFrameIndex: Int?
    private(set) var intervals: [Double] = []
    private(set) var events: [Event] = []
    private var firstPresentationTime: CMTime?
    private var lastPresentationTime: CMTime?

    init(mode: UIBenchMode, source: BenchWindowHost.CaptureSource, targetFPS: Double = 60) {
        self.mode = mode
        self.source = source
        self.targetFPS = max(1, targetFPS)
        super.init()
    }

    nonisolated func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen else { return }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard timestamp.isValid else { return }
        let nonBlank = Self.sampleBufferIsNonBlank(sampleBuffer)
        Task { @MainActor [weak self] in
            self?.recordFrame(timestamp: timestamp, nonBlank: nonBlank)
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            self?.events.append(Event(
                label: "stream-stopped:\(message)",
                timestampMilliseconds: self?.durationMilliseconds ?? 0,
                frameIndex: self?.frameCount ?? 0
            ))
        }
    }

    func recordEvent(_ label: String, at timestampMilliseconds: Double? = nil) {
        events.append(Event(
            label: label,
            timestampMilliseconds: timestampMilliseconds ?? durationMilliseconds,
            frameIndex: frameCount
        ))
    }

    func recordSyntheticFrame(at timestamp: CMTime, nonBlank: Bool) {
        guard timestamp.isValid else { return }
        recordFrame(timestamp: timestamp, nonBlank: nonBlank)
    }

    func makeSummary() -> Summary {
        let computed = Self.percentiles(for: intervals)
        p50Milliseconds = computed.p50
        p95Milliseconds = computed.p95
        return Summary(
            schemaVersion: 1,
            mode: mode,
            source: source,
            targetFPS: targetFPS,
            frameCount: frameCount,
            durationMilliseconds: durationMilliseconds,
            p50Milliseconds: p50Milliseconds,
            p95Milliseconds: p95Milliseconds,
            maxIntervalMilliseconds: maxIntervalMilliseconds,
            estimatedDroppedFrames: estimatedDroppedFrames,
            estimatedDroppedFrameRate: estimatedDroppedFrameRate,
            firstFrameVisible: firstFrameVisible,
            firstNonBlankFrameIndex: firstNonBlankFrameIndex,
            intervals: intervals,
            events: events
        )
    }

    @discardableResult
    func writeMetrics(summary: Summary? = nil, to destination: URL) throws -> URL {
        let output = destination.pathExtension == "json"
            ? destination
            : destination.appendingPathComponent("motion-metrics.json")
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder.prettySorted.encode(summary ?? makeSummary())
        try data.write(to: output, options: .atomic)
        return output
    }

    private func recordFrame(timestamp: CMTime, nonBlank: Bool) {
        let seconds = timestamp.seconds
        guard seconds.isFinite else { return }
        if firstPresentationTime == nil { firstPresentationTime = timestamp }
        if let previous = lastPresentationTime {
            let delta = max(0, seconds - previous.seconds)
            let milliseconds = delta * 1000
            intervals.append(milliseconds)
            maxIntervalMilliseconds = max(maxIntervalMilliseconds, milliseconds)
            let expectedInterval = 1_000 / targetFPS
            estimatedDroppedFrames += max(0, Int(floor(milliseconds / expectedInterval)) - 1)
        }
        lastPresentationTime = timestamp
        frameCount += 1
        durationMilliseconds = max(0, (seconds - (firstPresentationTime?.seconds ?? seconds)) * 1000)
        firstFrameVisible = true
        if nonBlank, firstNonBlankFrameIndex == nil { firstNonBlankFrameIndex = frameCount - 1 }
        let total = frameCount + estimatedDroppedFrames
        estimatedDroppedFrameRate = Double(estimatedDroppedFrames) / Double(max(1, total))
    }

    private static func percentiles(for intervals: [Double]) -> (p50: Double, p95: Double) {
        guard !intervals.isEmpty else { return (0, 0) }
        let ordered = intervals.sorted()
        let p50 = ordered[min(ordered.count - 1, max(0, Int(ceil(Double(ordered.count) * 0.50)) - 1))]
        let p95 = ordered[min(ordered.count - 1, max(0, Int(ceil(Double(ordered.count) * 0.95)) - 1))]
        return (p50, p95)
    }

    nonisolated private static func sampleBufferIsNonBlank(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return false }
        guard CVPixelBufferLockBaseAddress(imageBuffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(imageBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(imageBuffer) else { return false }
        let width = CVPixelBufferGetWidth(imageBuffer)
        let height = CVPixelBufferGetHeight(imageBuffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(imageBuffer)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let stepX = max(1, width / 16)
        let stepY = max(1, height / 16)
        for y in stride(from: 0, to: height, by: stepY) {
            let row = pixels.advanced(by: y * rowBytes)
            for x in stride(from: 0, to: width, by: stepX) {
                let offset = x * 4
                if row[offset + 3] > 8 && (row[offset] > 8 || row[offset + 1] > 8 || row[offset + 2] > 8) {
                    return true
                }
            }
        }
        return false
    }
}

extension JSONEncoder {
    static var prettySorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

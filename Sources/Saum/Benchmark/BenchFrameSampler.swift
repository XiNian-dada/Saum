import CoreMedia
import CoreVideo
import Foundation
import os
import ScreenCaptureKit

@available(macOS 14.0, *)
final class BenchFrameSampler: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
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

    private struct State: Sendable {
        var frameCount = 0
        var durationMilliseconds = 0.0
        var maxIntervalMilliseconds = 0.0
        var estimatedDroppedFrames = 0
        var estimatedDroppedFrameRate = 0.0
        var firstFrameVisible = false
        var firstNonBlankFrameIndex: Int?
        var intervals: [Double] = []
        var events: [Event] = []
        var firstPresentationTime: CMTime?
        var lastPresentationTime: CMTime?
        var acceptingFrames = true
    }

    let mode: UIBenchMode
    let source: BenchWindowHost.CaptureSource
    let targetFPS: Double
    private let stateLock: OSAllocatedUnfairLock<State>

    init(mode: UIBenchMode, source: BenchWindowHost.CaptureSource, targetFPS: Double = 60) {
        self.mode = mode
        self.source = source
        self.targetFPS = max(1, targetFPS)
        stateLock = OSAllocatedUnfairLock(initialState: State())
        super.init()
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen, Self.sampleBufferIsComplete(sampleBuffer),
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              CVPixelBufferGetPixelFormatType(imageBuffer) == kCVPixelFormatType_32BGRA else { return }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard timestamp.isValid else { return }
        let nonBlank = Self.sampleBufferIsNonBlank(sampleBuffer)
        stateLock.withLock { state in
            recordFrame(state: &state, timestamp: timestamp, nonBlank: nonBlank)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let message = error.localizedDescription
        stateLock.withLock { state in
            state.events.append(Event(
                label: "stream-stopped:\(message)",
                timestampMilliseconds: state.durationMilliseconds,
                frameIndex: state.frameCount
            ))
        }
    }

    func recordEvent(_ label: String, at timestampMilliseconds: Double? = nil) {
        stateLock.withLock { state in
            state.events.append(Event(
                label: label,
                timestampMilliseconds: timestampMilliseconds ?? state.durationMilliseconds,
                frameIndex: state.frameCount
            ))
        }
    }

    func recordSyntheticFrame(at timestamp: CMTime, nonBlank: Bool) {
        guard timestamp.isValid else { return }
        stateLock.withLock { state in
            recordFrame(state: &state, timestamp: timestamp, nonBlank: nonBlank)
        }
    }

    /// Marks the sampler closed and waits for every queued sample/event to finish.
    func stopAndDrain() {
        stateLock.withLock { state in state.acceptingFrames = false }
    }

    func makeSummary() -> Summary {
        stateLock.withLock { state in
            let computed = Self.percentiles(for: state.intervals)
            return Summary(
                schemaVersion: 1,
                mode: mode,
                source: source,
                targetFPS: targetFPS,
                frameCount: state.frameCount,
                durationMilliseconds: state.durationMilliseconds,
                p50Milliseconds: computed.p50,
                p95Milliseconds: computed.p95,
                maxIntervalMilliseconds: state.maxIntervalMilliseconds,
                estimatedDroppedFrames: state.estimatedDroppedFrames,
                estimatedDroppedFrameRate: state.estimatedDroppedFrameRate,
                firstFrameVisible: state.firstFrameVisible,
                firstNonBlankFrameIndex: state.firstNonBlankFrameIndex,
                intervals: state.intervals,
                events: state.events
            )
        }
    }

    @discardableResult
    func writeMetrics(summary: Summary? = nil, to destination: URL) throws -> URL {
        let output = destination.pathExtension == "json"
            ? destination
            : destination.appendingPathComponent("metrics.json")
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder.prettySorted.encode(summary ?? makeSummary())
        try data.write(to: output, options: .atomic)
        return output
    }

    private func recordFrame(state: inout State, timestamp: CMTime, nonBlank: Bool) {
        guard state.acceptingFrames else { return }
        let seconds = timestamp.seconds
        guard seconds.isFinite else { return }
        if let previous = state.lastPresentationTime {
            guard seconds > previous.seconds else { return }
            let milliseconds = (seconds - previous.seconds) * 1000
            state.intervals.append(milliseconds)
            state.maxIntervalMilliseconds = max(state.maxIntervalMilliseconds, milliseconds)
            let expectedInterval = 1_000 / targetFPS
            state.estimatedDroppedFrames += max(0, Int(floor(milliseconds / expectedInterval)) - 1)
        } else {
            state.firstPresentationTime = timestamp
        }
        state.lastPresentationTime = timestamp
        state.frameCount += 1
        state.durationMilliseconds = max(
            0,
            (seconds - (state.firstPresentationTime?.seconds ?? seconds)) * 1000
        )
        state.firstFrameVisible = true
        if nonBlank, state.firstNonBlankFrameIndex == nil {
            state.firstNonBlankFrameIndex = state.frameCount - 1
        }
        let total = state.frameCount + state.estimatedDroppedFrames
        state.estimatedDroppedFrameRate = Double(state.estimatedDroppedFrames) / Double(max(1, total))
    }

    private static func percentiles(for intervals: [Double]) -> (p50: Double, p95: Double) {
        guard !intervals.isEmpty else { return (0, 0) }
        let ordered = intervals.sorted()
        let p50 = ordered[min(ordered.count - 1, max(0, Int(ceil(Double(ordered.count) * 0.50)) - 1))]
        let p95 = ordered[min(ordered.count - 1, max(0, Int(ceil(Double(ordered.count) * 0.95)) - 1))]
        return (p50, p95)
    }

    private static func sampleBufferIsComplete(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? SCFrameStatus else { return false }
        return status == .complete
    }

    private static func sampleBufferIsNonBlank(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              CVPixelBufferGetPixelFormatType(imageBuffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(imageBuffer, .readOnly) == kCVReturnSuccess else { return false }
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

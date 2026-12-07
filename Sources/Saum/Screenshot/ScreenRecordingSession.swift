import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import os
import SaumCore
@preconcurrency import ScreenCaptureKit

enum ScreenRecordingError: Error, LocalizedError, Sendable {
    case permissionDenied
    case displayUnavailable
    case writerSetupFailed(String)
    case noFramesCaptured
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return L10n.string("screenshot.permission.required")
        case .displayUnavailable:
            return "Display is unavailable for screen recording."
        case .writerSetupFailed(let detail):
            return detail
        case .noFramesCaptured:
            return "No video frames were captured."
        case .exportFailed(let detail):
            return detail
        }
    }
}

/// Native ScreenCaptureKit + AVAssetWriter region recorder (60fps H.264 MP4 + optional system audio).
@MainActor
final class ScreenRecordingSession {
    var onStatusChange: ((ScreenRecordingStatus) -> Void)?
    var onError: ((String) -> Void)?

    private(set) var status: ScreenRecordingStatus = .idle {
        didSet {
            if oldValue != status {
                onStatusChange?(status)
            }
        }
    }
    private(set) var outputURL: URL?

    private var stream: SCStream?
    private var pipeline: ScreenRecordingWriterPipeline?
    private var startGeneration: UInt64 = 0

    func start(region: ScreenRecordingRegion, captureAudio: Bool) async throws {
        guard status == .idle else { return }
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw ScreenRecordingError.permissionDenied
        }
        startGeneration &+= 1
        let generation = startGeneration

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenRecordingError.writerSetupFailed(error.localizedDescription)
        }
        guard !Task.isCancelled, startGeneration == generation else { return }

        guard let display = content.displays.first(where: { $0.displayID == region.displayID })
            ?? content.displays.first else {
            throw ScreenRecordingError.displayUnavailable
        }

        let bundleID = Bundle.main.bundleIdentifier
        let excludedWindows = content.windows.filter { window in
            guard let bundleID else { return false }
            return window.owningApplication?.bundleIdentifier == bundleID
        }

        let destinationURL = try Self.makeOutputURL()
        let pixelSize = region.evenPixelSize
        let pixelWidth = Int(pixelSize.width)
        let pixelHeight = Int(pixelSize.height)

        let pipeline = try ScreenRecordingWriterPipeline(
            outputURL: destinationURL,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            captureAudio: captureAudio,
            onStreamFailure: { [weak self] message in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.cancel()
                    self.onError?(message)
                }
            }
        )

        let config = SCStreamConfiguration()
        config.sourceRect = region.displayLocalPointRect
        config.width = pixelWidth
        config.height = pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 5
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = true
        config.scalesToFit = true
        config.capturesAudio = captureAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2

        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
        let stream = SCStream(filter: filter, configuration: config, delegate: pipeline)

        do {
            try stream.addStreamOutput(pipeline, type: .screen, sampleHandlerQueue: pipeline.queue)
            if captureAudio {
                try stream.addStreamOutput(pipeline, type: .audio, sampleHandlerQueue: pipeline.queue)
            }
            try await stream.startCapture()
        } catch {
            await pipeline.drainAndCancel()
            throw ScreenRecordingError.writerSetupFailed(error.localizedDescription)
        }

        guard !Task.isCancelled, startGeneration == generation else {
            try? await stream.stopCapture()
            await pipeline.drainAndCancel()
            return
        }

        self.stream = stream
        self.pipeline = pipeline
        self.outputURL = destinationURL
        self.status = .recording
    }

    func togglePause() {
        guard let pipeline else { return }
        switch status {
        case .recording:
            pipeline.setPaused(true)
            status = .paused
        case .paused:
            pipeline.setPaused(false)
            status = .recording
        case .idle, .finalizing:
            break
        }
    }

    func stop() async throws -> URL {
        guard status == .recording || status == .paused else {
            throw ScreenRecordingError.noFramesCaptured
        }
        status = .finalizing
        let activeStream = stream
        let activePipeline = pipeline
        let targetURL = outputURL
        stream = nil
        pipeline = nil

        if let activeStream {
            try? await activeStream.stopCapture()
        }
        defer { status = .idle }

        guard let activePipeline, let targetURL else {
            throw ScreenRecordingError.noFramesCaptured
        }
        try await activePipeline.finish()
        return targetURL
    }

    func cancel() async {
        startGeneration &+= 1
        let activeStream = stream
        let activePipeline = pipeline
        stream = nil
        pipeline = nil
        outputURL = nil
        status = .idle

        if let activeStream {
            try? await activeStream.stopCapture()
        }
        await activePipeline?.drainAndCancel()
    }

    private static func makeOutputURL() throws -> URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
        let folder = movies.appendingPathComponent("Saum", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(ScreenRecordingConfiguration.defaultFilename())
    }
}

/// Runs sample ingestion strictly on its private serial `queue`; drained via barrier before finish/cancel.
private final class ScreenRecordingWriterPipeline: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "com.leeinx.saum.screenrecording.writer", qos: .userInitiated)
    private let onStreamFailure: @Sendable (String) -> Void
    private let pauseFlag = OSAllocatedUnfairLock(initialState: false)
    private let finishedFlag = OSAllocatedUnfairLock(initialState: false)

    private let outputURL: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?

    private var sessionStarted = false
    private var pauseStartPTS: CMTime?
    private var pauseOffset: CMTime = .zero
    private var lastVideoPTS: CMTime = .invalid

    init(
        outputURL: URL,
        pixelWidth: Int,
        pixelHeight: Int,
        captureAudio: Bool,
        onStreamFailure: @escaping @Sendable (String) -> Void
    ) throws {
        self.outputURL = outputURL
        self.onStreamFailure = onStreamFailure
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let bitrate = ScreenRecordingConfiguration.recommendedVideoBitrate(
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            fps: 60
        )
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: pixelWidth,
            AVVideoHeightKey: pixelHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoMaxKeyFrameIntervalKey: 120,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else {
            throw ScreenRecordingError.writerSetupFailed("Cannot attach H.264 video writer input.")
        }
        writer.add(videoInput)

        var configuredAudio: AVAssetWriterInput?
        if captureAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                configuredAudio = input
            }
        }

        self.writer = writer
        self.videoInput = videoInput
        self.audioInput = configuredAudio
        super.init()
    }

    func setPaused(_ paused: Bool) {
        pauseFlag.withLock { $0 = paused }
    }

    /// Must be called only after `SCStream.stopCapture()` has returned.
    @MainActor
    func finish() async throws {
        let alreadyFinished = finishedFlag.withLock { flag -> Bool in
            if flag { return true }
            flag = true
            return false
        }
        guard !alreadyFinished else { return }
        await Self.drain(queue)

        guard sessionStarted else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            throw ScreenRecordingError.noFramesCaptured
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            let detail = writer.error?.localizedDescription ?? "Writer failed."
            try? FileManager.default.removeItem(at: outputURL)
            throw ScreenRecordingError.exportFailed(detail)
        }
    }

    /// Must be called only after `SCStream.stopCapture()` has returned (or before capture started).
    @MainActor
    func drainAndCancel() async {
        let alreadyFinished = finishedFlag.withLock { flag -> Bool in
            if flag { return true }
            flag = true
            return false
        }
        guard !alreadyFinished else { return }
        await Self.drain(queue)
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: outputURL)
    }

    private static func drain(_ targetQueue: DispatchQueue) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            targetQueue.async {
                continuation.resume()
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStreamFailure(error.localizedDescription)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finishedFlag.withLock({ $0 }),
              CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer) else {
            return
        }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid else { return }
        let isPaused = pauseFlag.withLock { $0 }

        if type == .screen {
            guard Self.isCompleteScreenFrame(sampleBuffer) else { return }
            if isPaused {
                if pauseStartPTS == nil {
                    pauseStartPTS = rawPTS
                }
                return
            }
            if let pauseStart = pauseStartPTS {
                let delta = CMTimeSubtract(rawPTS, pauseStart)
                if delta.isValid, delta > .zero {
                    pauseOffset = CMTimeAdd(pauseOffset, delta)
                }
                pauseStartPTS = nil
            }
            guard let adjusted = adjustedSampleBuffer(sampleBuffer, offset: pauseOffset) else { return }
            let adjustedPTS = CMSampleBufferGetPresentationTimeStamp(adjusted)
            if lastVideoPTS.isValid, adjustedPTS <= lastVideoPTS { return }

            if !sessionStarted {
                guard writer.status == .unknown, writer.startWriting() else { return }
                writer.startSession(atSourceTime: adjustedPTS)
                sessionStarted = true
            }
            if videoInput.isReadyForMoreMediaData {
                videoInput.append(adjusted)
                lastVideoPTS = adjustedPTS
            }
            return
        }

        if type == .audio, !isPaused, sessionStarted, let audioInput, audioInput.isReadyForMoreMediaData {
            guard let adjusted = adjustedSampleBuffer(sampleBuffer, offset: pauseOffset) else { return }
            audioInput.append(adjusted)
        }
    }

    private static func isCompleteScreenFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw) else {
            return true
        }
        return status == .complete
    }

    private func adjustedSampleBuffer(_ sampleBuffer: CMSampleBuffer, offset: CMTime) -> CMSampleBuffer? {
        guard offset.isValid, offset > .zero else { return sampleBuffer }
        var timingCount: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer,
            entryCount: 0,
            arrayToFill: nil,
            entriesNeededOut: &timingCount
        ) == noErr, timingCount > 0 else {
            return sampleBuffer
        }
        var timings = Array(repeating: CMSampleTimingInfo.invalid, count: timingCount)
        guard CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer,
            entryCount: timingCount,
            arrayToFill: &timings,
            entriesNeededOut: &timingCount
        ) == noErr else {
            return sampleBuffer
        }
        for index in 0..<timings.count {
            if timings[index].presentationTimeStamp.isValid {
                timings[index].presentationTimeStamp = CMTimeSubtract(timings[index].presentationTimeStamp, offset)
            }
            if timings[index].decodeTimeStamp.isValid {
                timings[index].decodeTimeStamp = CMTimeSubtract(timings[index].decodeTimeStamp, offset)
            }
        }
        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: timings.count,
            sampleTimingArray: &timings,
            sampleBufferOut: &copy
        ) == noErr else {
            return nil
        }
        return copy
    }
}

import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import os
import SaumCore
@preconcurrency import ScreenCaptureKit

/// Stop callback delivery before draining the writer queue, which may still retain captured sample buffers.
@MainActor
func stopScreenshotStream(_ stream: SCStream?) async {
    guard let stream else { return }
    try? await stream.stopCapture()
}

func screenshotContentFilter(content: SCShareableContent, display: SCDisplay) -> SCContentFilter {
    let bundleID = Bundle.main.bundleIdentifier
    let applications = content.applications.filter { application in
        guard let bundleID else { return false }
        return application.bundleIdentifier == bundleID
    }
    let windows = content.windows.filter { window in
        guard let bundleID else { return false }
        return window.owningApplication?.bundleIdentifier == bundleID
    }
    return applications.isEmpty
        ? SCContentFilter(display: display, excludingWindows: windows)
        : SCContentFilter(display: display, excludingApplications: applications, exceptingWindows: [])
}

func isCompleteScreenCaptureFrame(
    _ sampleBuffer: CMSampleBuffer,
    unmarkedFramesAreComplete: Bool
) -> Bool {
    guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]],
          let statusRaw = attachments.first?[.status] as? Int,
          let status = SCFrameStatus(rawValue: statusRaw) else {
        return unmarkedFramesAreComplete
    }
    return status == .complete
}

/// Architecture: owns the stream and serial AVAssetWriter pipeline for one region recording.
/// Coordinates: capture source rectangles are display-local points scaled to even output pixels.
/// Troubleshooting: stop SCStream delivery before draining the writer queue or deleting partial output.
@MainActor
final class ScreenRecordingSession {
    var onStatusChange: ((ScreenRecordingStatus) -> Void)?
    var onError: ((ScreenRecordingError) -> Void)?

    private(set) var status: ScreenRecordingStatus = .idle {
        didSet {
            if oldValue != status {
                onStatusChange?(status)
            }
        }
    }
    private(set) var outputURL: URL?
    private(set) var isAudioAvailable = false
    private(set) var isAudioMuted = false

    private var stream: SCStream?
    private var pipeline: ScreenRecordingWriterPipeline?
    private var pipelineID: UUID?
    private var startGeneration: UInt64 = 0
    private var cancellationTask: Task<Void, Never>?

    func start(region: ScreenRecordingRegion, configuration: ScreenRecordingConfiguration = .init()) async throws {
        guard status == .idle else { return }
        isAudioAvailable = false
        isAudioMuted = false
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

        guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
            throw ScreenRecordingError.displayUnavailable
        }

        let displayBounds = CGRect(x: 0, y: 0, width: display.width, height: display.height)
        let sourceRect = region.pixelAlignedSourceRect
        guard displayBounds.contains(region.displayLocalPointRect), displayBounds.contains(sourceRect),
              sourceRect.width >= 2, sourceRect.height >= 2 else {
            throw ScreenRecordingError.displayUnavailable
        }
        let destinationURL = try Self.makeOutputURL()
        let outputSize = region.evenPixelSize
        let pixelWidth = Int(outputSize.width)
        let pixelHeight = Int(outputSize.height)

        let filter = screenshotContentFilter(content: content, display: display)

        for actualCaptureAudio in configuration.capturesSystemAudio ? [true, false] : [false] {
            guard !Task.isCancelled, startGeneration == generation else { return }
            let config = SCStreamConfiguration()
            config.sourceRect = sourceRect
            config.width = pixelWidth
            config.height = pixelHeight
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            config.queueDepth = 5
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.showsCursor = true
            config.scalesToFit = true
            config.excludesCurrentProcessAudio = true
            config.capturesAudio = actualCaptureAudio
            if actualCaptureAudio {
                config.sampleRate = 48_000
                config.channelCount = 2
            }
            let attemptID = UUID()
            var attemptPipeline: ScreenRecordingWriterPipeline?
            var attemptStream: SCStream?
            do {
                let pipeline = try ScreenRecordingWriterPipeline(
                    outputURL: Self.partialOutputURL(for: destinationURL),
                    finalURL: destinationURL,
                    pixelWidth: pixelWidth,
                    pixelHeight: pixelHeight,
                    captureAudio: actualCaptureAudio,
                    onStreamFailure: { [weak self] failure in
                        Task { @MainActor [weak self] in
                            guard let self, self.pipelineID == attemptID else { return }
                            await self.cancel()
                            self.onError?(failure)
                        }
                    }
                )
                attemptPipeline = pipeline
                let stream = SCStream(filter: filter, configuration: config, delegate: pipeline)
                attemptStream = stream
                try stream.addStreamOutput(pipeline, type: .screen, sampleHandlerQueue: pipeline.queue)
                if actualCaptureAudio {
                    try stream.addStreamOutput(pipeline, type: .audio, sampleHandlerQueue: pipeline.queue)
                }
                try await stream.startCapture()
                if let failure = pipeline.failureError {
                    throw failure
                }
                guard !Task.isCancelled, startGeneration == generation else {
                    await stopScreenshotStream(stream)
                    await pipeline.drainAndCancel()
                    return
                }
                self.stream = stream
                self.pipeline = pipeline
                self.pipelineID = attemptID
                self.outputURL = destinationURL
                self.isAudioAvailable = actualCaptureAudio
                self.status = .recording
                return
            } catch {
                await stopScreenshotStream(attemptStream)
                if let attemptPipeline {
                    await attemptPipeline.drainAndCancel()
                }
                guard !Task.isCancelled, startGeneration == generation else { return }
                if !actualCaptureAudio {
                    if let recordingError = error as? ScreenRecordingError {
                        throw recordingError
                    }
                    throw ScreenRecordingError.writerSetupFailed(error.localizedDescription)
                }
            }
        }
    }

    func start(region: ScreenRecordingRegion, captureAudio: Bool) async throws {
        try await start(
            region: region,
            configuration: ScreenRecordingConfiguration(capturesSystemAudio: captureAudio)
        )
    }

    func setAudioMuted(_ muted: Bool) {
        isAudioMuted = muted
        pipeline?.setAudioMuted(muted)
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
        let active = detachActiveCapture(clearOutput: false)

        await stopScreenshotStream(active.stream)
        defer { status = .idle }

        guard let activePipeline = active.pipeline, let targetURL = active.outputURL else {
            throw ScreenRecordingError.noFramesCaptured
        }
        try await activePipeline.finish()
        return targetURL
    }

    func cancel() async {
        if let cancellationTask {
            await cancellationTask.value
            return
        }
        startGeneration &+= 1
        let active = detachActiveCapture(clearOutput: true)
        status = .idle
        let task = Task { @MainActor in
            await stopScreenshotStream(active.stream)
            await active.pipeline?.drainAndCancel()
        }
        cancellationTask = task
        await task.value
        cancellationTask = nil
    }

    private func detachActiveCapture(
        clearOutput: Bool
    ) -> (stream: SCStream?, pipeline: ScreenRecordingWriterPipeline?, outputURL: URL?) {
        let active = (stream, pipeline, outputURL)
        stream = nil
        pipeline = nil
        pipelineID = nil
        isAudioAvailable = false
        isAudioMuted = false
        if clearOutput { outputURL = nil }
        return active
    }

    private static func makeOutputURL() throws -> URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
        let folder = movies.appendingPathComponent("Saum", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let filename = ScreenRecordingConfiguration.collisionFreeRecordingFilename(
            defaultFilename: ScreenRecordingConfiguration.defaultFilename(),
            fileExists: { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
        )
        return folder.appendingPathComponent(filename)
    }

    private static func partialOutputURL(for finalURL: URL) -> URL {
        finalURL.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).saum-recording.partial.mp4")
    }
}

/// Runs sample ingestion on the private serial queue and drains via barrier before finish or cancel.
private final class ScreenRecordingWriterPipeline: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "com.leeinx.saum.screenrecording.writer", qos: .userInitiated)
    private let logger = Logger(subsystem: "com.leeinx.saum", category: "screen-recording")
    private let onStreamFailure: @Sendable (ScreenRecordingError) -> Void
    private let pauseFlag = OSAllocatedUnfairLock(initialState: false)
    private let audioMutedFlag = OSAllocatedUnfairLock(initialState: false)
    private let finishedFlag = OSAllocatedUnfairLock(initialState: false)
    private let failureErrorFlag = OSAllocatedUnfairLock<ScreenRecordingError?>(initialState: nil)

    var failureError: ScreenRecordingError? { failureErrorFlag.withLock { $0 } }

    private let outputURL: URL
    private let finalURL: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audioInput: AVAssetWriterInput?

    private var sessionStarted = false
    private var sessionStartPTS: CMTime = .invalid
    private var sessionEndPTS: CMTime = .invalid
    private var pauseStartPTS: CMTime?
    private var pauseOffset: CMTime = .zero
    private var lastVideoPTS: CMTime = .invalid
    private var lastAudioPTS: CMTime = .invalid

    init(
        outputURL: URL,
        finalURL: URL,
        pixelWidth: Int,
        pixelHeight: Int,
        captureAudio: Bool,
        onStreamFailure: @escaping @Sendable (ScreenRecordingError) -> Void
    ) throws {
        self.outputURL = outputURL
        self.finalURL = finalURL
        self.onStreamFailure = onStreamFailure
        if FileManager.default.fileExists(atPath: outputURL.path) {
            throw ScreenRecordingError.writerSetupFailed(CocoaError(.fileWriteFileExists).localizedDescription)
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
            throw ScreenRecordingError.videoWriterUnavailable
        }
        writer.add(videoInput)
        let pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: pixelWidth,
                kCVPixelBufferHeightKey as String: pixelHeight
            ]
        )

        var configuredAudio: AVAssetWriterInput?
        if captureAudio {
            var channelLayout = AudioChannelLayout()
            channelLayout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
            let channelLayoutData = withUnsafeBytes(of: &channelLayout) { Data($0) }
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
                AVChannelLayoutKey: channelLayoutData
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else {
                writer.cancelWriting()
                throw ScreenRecordingError.audioWriterUnavailable
            }
            writer.add(input)
            configuredAudio = input
        }

        self.writer = writer
        self.videoInput = videoInput
        self.pixelBufferAdaptor = pixelBufferAdaptor
        self.audioInput = configuredAudio
        super.init()
    }

    func setPaused(_ paused: Bool) {
        pauseFlag.withLock { $0 = paused }
    }

    func setAudioMuted(_ muted: Bool) {
        audioMutedFlag.withLock { $0 = muted }
    }

    /// Must be called only after `SCStream.stopCapture()` has returned.
    @MainActor
    func finish() async throws {
        let alreadyFinished = finishedFlag.withLock { flag -> Bool in
            if flag { return true }
            flag = true
            return false
        }
        await Self.drain(queue)

        if alreadyFinished {
            if writer.status == .completed, FileManager.default.fileExists(atPath: finalURL.path) { return }
            try failWriter(failureError ?? .writerStopped)
        }

        guard sessionStarted else {
            discardOutput()
            throw ScreenRecordingError.noFramesCaptured
        }
        guard writer.status == .writing else {
            try failWriter(.writerNotRecording)
        }
        if sessionEndPTS.isValid, sessionEndPTS > sessionStartPTS {
            writer.endSession(atSourceTime: sessionEndPTS)
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            let detail = writer.error?.localizedDescription ?? ""
            try failWriter(.exportFailed(detail))
        }
        try promoteCompletedOutput()
    }

    /// Must be called only after `SCStream.stopCapture()` has returned (or before capture started).
    @MainActor
    func drainAndCancel() async {
        finishedFlag.withLock { $0 = true }
        await Self.drain(queue)
        discardOutput()
    }

    private func discardOutput() {
        writer.cancelWriting()
        Self.removePartialOutput(at: outputURL, logger: logger)
    }

    private static func removePartialOutput(at outputURL: URL, logger: Logger) {
        do {
            try FileManager.default.removeItem(at: outputURL)
        } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
            return
        } catch {
            logger.error("Could not remove partial recording \(outputURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .private)")
        }
    }

    private func failWriter(_ error: ScreenRecordingError) throws -> Never {
        discardOutput()
        throw error
    }

    private func promoteCompletedOutput() throws {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
              let fileSize = attributes[.size] as? NSNumber,
              fileSize.intValue > 0 else {
            try failWriter(.exportFailed(""))
        }
        do {
            try FileManager.default.moveItem(at: outputURL, to: finalURL)
        } catch {
            logger.error("Could not promote recording file: \(error.localizedDescription, privacy: .public)")
            throw ScreenRecordingError.exportFailed(error.localizedDescription)
        }
    }

    private static func drain(_ targetQueue: DispatchQueue) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            targetQueue.async {
                continuation.resume()
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        failPipeline(.streamFailed(error.localizedDescription))
    }

    private func failPipeline(_ error: ScreenRecordingError) {
        let failureErrorFlag = self.failureErrorFlag
        let shouldNotify = finishedFlag.withLock { flag -> Bool in
            guard !flag else { return false }
            failureErrorFlag.withLock { $0 = error }
            flag = true
            return true
        }
        if shouldNotify {
            onStreamFailure(error)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finishedFlag.withLock({ $0 }),
              CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer) else {
            return
        }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isNumeric else { return }
        let isPaused = pauseFlag.withLock { $0 }
        if isPaused {
            if pauseStartPTS == nil {
                pauseStartPTS = rawPTS
            }
            return
        }

        if type == .screen {
            guard isCompleteScreenCaptureFrame(sampleBuffer, unmarkedFramesAreComplete: false),
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            if let pauseStart = pauseStartPTS {
                let delta = CMTimeSubtract(rawPTS, pauseStart)
                if delta.isValid, delta > .zero {
                    pauseOffset = CMTimeAdd(pauseOffset, delta)
                }
                pauseStartPTS = nil
            }
            let adjustedPTS = CMTimeSubtract(rawPTS, pauseOffset)
            guard adjustedPTS.isNumeric else { return }
            if lastVideoPTS.isValid, adjustedPTS <= lastVideoPTS { return }

            if !sessionStarted {
                guard writer.status == .unknown else {
                    if writer.status == .failed {
                        failPipeline(.writerStartFailed(writer.error?.localizedDescription ?? ""))
                    }
                    return
                }
                guard writer.startWriting() else {
                    failPipeline(.writerStartFailed(writer.error?.localizedDescription ?? ""))
                    return
                }
                writer.startSession(atSourceTime: adjustedPTS)
                sessionStartPTS = adjustedPTS
                sessionStarted = true
            }
            guard writer.status == .writing else {
                if writer.status == .failed {
                    failPipeline(.videoFrameEncodeFailed(writer.error?.localizedDescription ?? ""))
                }
                return
            }
            if videoInput.isReadyForMoreMediaData {
                if pixelBufferAdaptor.append(pixelBuffer, withPresentationTime: adjustedPTS) {
                    lastVideoPTS = adjustedPTS
                    let duration = CMSampleBufferGetDuration(sampleBuffer)
                    updateSessionEnd(at: adjustedPTS, duration: duration.isNumeric && duration > .zero ? duration : CMTime(value: 1, timescale: 60))
                } else if writer.status == .failed {
                    failPipeline(.videoFrameEncodeFailed(writer.error?.localizedDescription ?? ""))
                }
            }
            return
        }

        if type == .audio {
            guard !audioMutedFlag.withLock({ $0 }), pauseStartPTS == nil,
                  sessionStarted, writer.status == .writing, let audioInput,
                  let adjusted = adjustedSampleBuffer(sampleBuffer, offset: pauseOffset) else { return }
            let adjustedPTS = CMSampleBufferGetPresentationTimeStamp(adjusted)
            guard adjustedPTS.isNumeric, sessionStartPTS.isValid, adjustedPTS >= sessionStartPTS,
                  !lastAudioPTS.isValid || adjustedPTS > lastAudioPTS,
                  audioInput.isReadyForMoreMediaData else { return }
            if audioInput.append(adjusted) {
                lastAudioPTS = adjustedPTS
                updateSessionEnd(at: adjustedPTS, duration: CMSampleBufferGetDuration(adjusted))
            } else if writer.status == .failed {
                failPipeline(.audioFrameEncodeFailed(writer.error?.localizedDescription ?? ""))
            }
        }
    }

    private func updateSessionEnd(at timestamp: CMTime, duration: CMTime) {
        let end = duration.isNumeric && duration > .zero ? CMTimeAdd(timestamp, duration) : timestamp
        if !sessionEndPTS.isValid || end > sessionEndPTS {
            sessionEndPTS = end
        }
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
            return nil
        }
        var timings = Array(repeating: CMSampleTimingInfo.invalid, count: timingCount)
        guard CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer,
            entryCount: timingCount,
            arrayToFill: &timings,
            entriesNeededOut: &timingCount
        ) == noErr else {
            return nil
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

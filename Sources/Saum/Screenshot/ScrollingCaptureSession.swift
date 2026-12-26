import AppKit
import ApplicationServices
import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import os
import SaumCore
@preconcurrency import ScreenCaptureKit

struct ScrollingCaptureProgress: Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    let frameCount: Int
    let reachedBottom: Bool
    let reachedHeightLimit: Bool
    var stopHintKey: String? = nil
    let previewImage: CGImage?
}

struct ScrollingCaptureResult {
    let pngData: Data
    let image: NSImage
    let pixelWidth: Int
    let pixelHeight: Int
}

enum ScrollingCaptureOutputError: Error {
    case noFrames, compositionFailed, pngEncodingFailed

    var localizationKey: String {
        switch self {
        case .noFrames: "screenshot.recording.error.no_frames"
        case .compositionFailed: "screenshot.scroll.error.composition"
        case .pngEncodingFailed: "screenshot.scroll.error.png_encoding"
        }
    }
}

/// Captures a live scrolling display region via ScreenCaptureKit and stitches frames off the main thread.
/// Architecture: detaches the SCStream before the serial stitcher finalizes its independently owned image.
/// Coordinates: frame matching and stitching operate on captured top-left pixel buffers.
/// Troubleshooting: detach capture references before stopping the stream, then reset the serial stitcher pipeline.
@MainActor
final class ScrollingCaptureSession {
    var onProgress: ((ScrollingCaptureProgress) -> Void)?
    var onAutoScrollChanged: ((Bool) -> Void)?
    var onError: ((String) -> Void)?
    private(set) var previewImage: NSImage?

    private(set) var isActive = false
    private(set) var isAutoScrolling = false
    let canAutoScroll: Bool

    private var stream: SCStream?
    private var pipeline: ScrollingStitchPipeline?
    private var scrollTimer: DispatchSourceTimer?
    private var activeRegion: ScreenRecordingRegion?
    private var startGeneration: UInt64 = 0
    private var lastReportedFrameCount = 0
    private var idleAutoScrollTicks = 0

    init() {
        canAutoScroll = AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }

    func start(region: ScreenRecordingRegion) async throws {
        guard !isActive else { return }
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
            throw ScreenRecordingError.scrollSelectionInvalid
        }

        let displayBounds = CGRect(x: 0, y: 0, width: display.width, height: display.height)
        guard region.displayLocalPointRect.width > 0, region.displayLocalPointRect.height > 0,
              displayBounds.contains(region.displayLocalPointRect) else {
            throw ScreenRecordingError.scrollSelectionInvalid
        }
        let sourceRect = region.pixelAlignedSourceRect
        guard displayBounds.contains(sourceRect), sourceRect.width >= 2, sourceRect.height >= 2,
              let pixelWidth = Int(exactly: region.pixelSize.width),
              let pixelHeight = Int(exactly: region.pixelSize.height), pixelWidth >= 2, pixelHeight >= 2 else {
            throw ScreenRecordingError.scrollSelectionInvalid
        }

        let pipeline = ScrollingStitchPipeline(
            backingScale: region.backingScale,
            onProgress: { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.isActive, self.startGeneration == generation else { return }
                    if let preview = progress.previewImage {
                        self.previewImage = NSImage(cgImage: preview, size: NSSize(width: preview.width, height: preview.height))
                    }
                    if progress.frameCount > self.lastReportedFrameCount {
                        self.lastReportedFrameCount = progress.frameCount
                        self.idleAutoScrollTicks = 0
                    }
                    if progress.reachedBottom || progress.reachedHeightLimit {
                        self.setAutoScrolling(false)
                    }
                    self.onProgress?(progress)
                }
            },
            onFailure: { [weak self] message in
                Task { @MainActor [weak self] in
                    guard let self, self.isActive, self.startGeneration == generation else { return }
                    await self.cancel()
                    self.onError?(message)
                }
            }
        )

        let config = SCStreamConfiguration()
        guard CGDisplayIsActive(region.displayID) != 0,
              let screen = NSScreen.screens.first(where: { ScreenshotCaptureSession.displayID(for: $0) == region.displayID }),
              CGRect(origin: .zero, size: screen.frame.size).contains(sourceRect),
              screen.frame.contains(region.globalAppKitRect) else {
            throw ScreenRecordingError.scrollSelectionInvalid
        }
        config.sourceRect = sourceRect
        config.width = pixelWidth
        config.height = pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: 6)
        config.queueDepth = 3
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.scalesToFit = true
        config.capturesAudio = false

        let filter = screenshotContentFilter(content: content, display: display)
        let stream = SCStream(filter: filter, configuration: config, delegate: pipeline)

        do {
            try stream.addStreamOutput(pipeline, type: .screen, sampleHandlerQueue: pipeline.queue)
            try await stream.startCapture()
        } catch {
            await stopScreenshotStream(stream)
            pipeline.reset()
            throw ScreenRecordingError.writerSetupFailed(error.localizedDescription)
        }

        guard !Task.isCancelled, startGeneration == generation else {
            await stopScreenshotStream(stream)
            pipeline.reset()
            return
        }

        self.stream = stream
        self.pipeline = pipeline
        self.activeRegion = region
        self.lastReportedFrameCount = 0
        self.idleAutoScrollTicks = 0
        self.isActive = true

        if canAutoScroll {
            setAutoScrolling(true)
        }
    }

    func toggleAutoScroll() {
        guard isActive, canAutoScroll, pipeline?.currentProgress(markBottom: false).reachedHeightLimit == false else { return }
        setAutoScrolling(!isAutoScrolling)
    }

    func finish() async throws -> ScrollingCaptureResult {
        guard isActive else { throw ScrollingCaptureOutputError.noFrames }
        setAutoScrolling(false)
        isActive = false
        previewImage = nil
        let active = detachActiveCapture()
        let scaleX = active.region?.backingScale ?? 2.0
        let scaleY = active.region?.backingScaleY ?? scaleX

        await stopScreenshotStream(active.stream)
        guard let activePipeline = active.pipeline else { throw ScrollingCaptureOutputError.noFrames }
        let progress = activePipeline.currentProgress(markBottom: false)
        guard let cgImage = await activePipeline.finalizeAndReset() else {
            if progress.frameCount == 0, progress.stopHintKey == nil { throw ScrollingCaptureOutputError.noFrames }
            throw ScrollingCaptureOutputError.compositionFailed
        }

        let logicalSize = NSSize(
            width: CGFloat(cgImage.width) / scaleX,
            height: CGFloat(cgImage.height) / scaleY
        )
        let pngData = await Task.detached(priority: .userInitiated) {
            let rep = NSBitmapImageRep(cgImage: cgImage)
            rep.size = logicalSize
            return rep.representation(using: .png, properties: [:])
        }.value
        guard let pngData else { throw ScrollingCaptureOutputError.pngEncodingFailed }
        let nsImage = NSImage(cgImage: cgImage, size: logicalSize)
        return ScrollingCaptureResult(
            pngData: pngData,
            image: nsImage,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height
        )
    }

    func cancel() async {
        previewImage = nil
        startGeneration &+= 1
        setAutoScrolling(false)
        isActive = false
        let active = detachActiveCapture()
        await stopScreenshotStream(active.stream)
        active.pipeline?.reset()
    }

    private func detachActiveCapture() -> (stream: SCStream?, pipeline: ScrollingStitchPipeline?, region: ScreenRecordingRegion?) {
        let active = (stream, pipeline, activeRegion)
        stream = nil
        pipeline = nil
        activeRegion = nil
        return active
    }

    private func setAutoScrolling(_ enabled: Bool) {
        isAutoScrolling = enabled
        onAutoScrollChanged?(enabled)
        scrollTimer?.cancel()
        scrollTimer = nil
        guard enabled, let region = activeRegion else { return }
        idleAutoScrollTicks = 0

        let stepPoints = Int32(min(max(region.displayLocalPointRect.height * 0.28, 110), 320))
        let primaryMaxY = (NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first)?
            .frame.maxY ?? 0
        let centerAppKit = CGPoint(x: region.globalAppKitRect.midX, y: region.globalAppKitRect.midY)
        // AppKit screen Y grows upward while CGEvent's Quartz screen origin is at the primary display's top.
        let quartzCenter = CGPoint(x: centerAppKit.x, y: primaryMaxY - centerAppKit.y)

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(450), repeating: .milliseconds(300), leeway: .milliseconds(40))
        timer.setEventHandler { [weak self] in
            guard let self, self.isActive, self.isAutoScrolling else { return }
            guard self.lastReportedFrameCount >= 1 else { return }

            self.idleAutoScrollTicks += 1
            if self.idleAutoScrollTicks >= 4 {
                self.setAutoScrolling(false)
                if let activePipeline = self.pipeline {
                    let snapshot = activePipeline.currentProgress(markBottom: true)
                    self.onProgress?(snapshot)
                }
                return
            }

            Self.postSmoothScroll(at: quartzCenter, deltaPixels: -stepPoints)
        }
        scrollTimer = timer
        timer.resume()
    }

    private static func postSmoothScroll(at quartzPoint: CGPoint, deltaPixels: Int32) {
        let source = CGEventSource(stateID: .combinedSessionState)
        if let scroll = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 1,
            wheel1: deltaPixels,
            wheel2: 0,
            wheel3: 0
        ) {
            scroll.location = quartzPoint
            scroll.post(tap: .cgSessionEventTap)
        }
    }
}

private struct StitchPipelineState: Sendable {
    var pixelWidth = 0
    var pixelHeight = 0
    var frameCount = 0
    var reachedBottom = false
    var reachedHeightLimit = false
    var stopHintKey: String?
    var isStopped = false
    var preview: CGImage?
}

private final class ScrollingStitchPipeline: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let queue = DispatchQueue(label: "com.leeinx.saum.scrolling.stitcher", qos: .userInitiated)
    private let onProgress: @Sendable (ScrollingCaptureProgress) -> Void
    private let onFailure: @Sendable (String) -> Void
    private let state: OSAllocatedUnfairLock<StitchPipelineState>
    private let stitcherLock: OSAllocatedUnfairLock<ScrollingScreenshotStitcher>

    init(
        backingScale: CGFloat,
        onProgress: @escaping @Sendable (ScrollingCaptureProgress) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        let ignoreScrollbar = max(24, Int((20 * max(1, backingScale)).rounded()))
        let stitcher = ScrollingScreenshotStitcher(
            configuration: ScrollingStitchConfiguration(
                maxTotalHeightPixels: 24_000,
                maxFrames: 60,
                rightScrollbarIgnorePixels: ignoreScrollbar,
                maxUnchangedBeforeBottom: 3
            )
        )
        self.onProgress = onProgress
        self.onFailure = onFailure
        self.stitcherLock = OSAllocatedUnfairLock(initialState: stitcher)
        self.state = OSAllocatedUnfairLock(initialState: StitchPipelineState())
        super.init()
    }

    func currentProgress(markBottom: Bool) -> ScrollingCaptureProgress {
        state.withLock { box in
            ScrollingCaptureProgress(
                pixelWidth: box.pixelWidth,
                pixelHeight: box.pixelHeight,
                frameCount: box.frameCount,
                reachedBottom: markBottom || box.reachedBottom,
                reachedHeightLimit: box.reachedHeightLimit,
                stopHintKey: box.stopHintKey,
                previewImage: box.preview
            )
        }
    }

    func finalizeAndReset() async -> CGImage? {
        state.withLock { box in
            box.isStopped = true
            box.preview = nil
        }
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                let result = stitcherLock.withLock { stitcher -> CGImage? in
                    let image = stitcher.finalize()
                    stitcher.reset()
                    return image
                }
                continuation.resume(returning: result)
            }
        }
    }

    func reset() {
        state.withLock { box in
            box.isStopped = true
            box.preview = nil
            box.pixelWidth = 0
            box.pixelHeight = 0
            box.frameCount = 0
            box.reachedBottom = false
            box.reachedHeightLimit = false
            box.stopHintKey = nil
        }
        queue.async { [self] in
            stitcherLock.withLock { $0.reset() }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onFailure(error.localizedDescription)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        let (isStopped, previousPreview) = state.withLock { ($0.isStopped, $0.preview) }
        guard !isStopped,
              type == .screen,
              CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer),
              isCompleteScreenCaptureFrame(sampleBuffer, unmarkedFramesAreComplete: true),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let frameHeight = CVPixelBufferGetHeight(pixelBuffer)
        let hasFrameBudget = stitcherLock.withLock {
            $0.maximumTotalHeight(bytesPerRow: bytesPerRow, frameHeight: frameHeight) > 0
        }
        guard hasFrameBudget else {
            stopAppending(hintKey: "screenshot.scroll.hint.memory_limit")
            return
        }
        guard let cgImage = Self.makeIndependentCGImage(from: pixelBuffer) else {
            stopAppending(hintKey: "screenshot.scroll.hint.allocation_failed")
            return
        }

        let outcome = stitcherLock.withLock { stitcher -> (
            status: ScrollingStitchStatus,
            frameAdvanced: Bool,
            width: Int,
            height: Int,
            frameCount: Int,
            reachedBottom: Bool,
            reachedHeightLimit: Bool,
            stopHintKey: String?
        ) in
            let previousFrameCount = stitcher.frameCount
            let status = stitcher.append(cgImage)
            let hint: String?
            if stitcher.hasFailedAllocation { hint = "screenshot.scroll.hint.allocation_failed" }
            else if stitcher.hasReachedMemoryLimit { hint = "screenshot.scroll.hint.memory_limit" }
            else { hint = nil }
            return (
                status: status,
                frameAdvanced: stitcher.frameCount > previousFrameCount,
                width: stitcher.totalPixelWidth,
                height: stitcher.totalPixelHeight,
                frameCount: stitcher.frameCount,
                reachedBottom: stitcher.hasReachedBottom,
                reachedHeightLimit: stitcher.hasReachedHeightLimit,
                stopHintKey: hint
            )
        }

        switch outcome.status {
        case .initial, .appended, .heightLimitReached, .memoryLimitReached, .allocationFailed:
            let preview = outcome.frameAdvanced
                ? Self.makeThumbnail(cgImage, previous: previousPreview, totalHeight: outcome.height) : nil
            let snapshot = ScrollingCaptureProgress(
                pixelWidth: outcome.width,
                pixelHeight: outcome.height,
                frameCount: outcome.frameCount,
                reachedBottom: outcome.reachedBottom,
                reachedHeightLimit: outcome.reachedHeightLimit,
                stopHintKey: outcome.stopHintKey,
                previewImage: preview
            )
            let stillActive = state.withLock { box -> Bool in
                guard !box.isStopped else { return false }
                box.pixelWidth = snapshot.pixelWidth
                box.pixelHeight = snapshot.pixelHeight
                box.frameCount = snapshot.frameCount
                box.reachedBottom = snapshot.reachedBottom
                box.reachedHeightLimit = snapshot.reachedHeightLimit
                box.stopHintKey = snapshot.stopHintKey
                box.isStopped = snapshot.reachedHeightLimit
                if let preview { box.preview = preview }
                return true
            }
            if stillActive {
                onProgress(snapshot)
            }
        case .unchanged:
            guard !state.withLock({ $0.isStopped }) else { return }
            let snapshot = ScrollingCaptureProgress(
                pixelWidth: outcome.width,
                pixelHeight: outcome.height,
                frameCount: outcome.frameCount,
                reachedBottom: outcome.reachedBottom,
                reachedHeightLimit: outcome.reachedHeightLimit,
                previewImage: nil
            )
            onProgress(snapshot)
        case .rejectedOverlap:
            return
        }
    }

    private func stopAppending(hintKey: String) {
        let changed = state.withLock { box -> Bool in
            guard !box.isStopped else { return false }
            box.isStopped = true
            box.reachedHeightLimit = true
            box.stopHintKey = hintKey
            return true
        }
        if changed { onProgress(currentProgress(markBottom: false)) }
    }

    private static func makeThumbnail(_ image: CGImage, previous: CGImage?, totalHeight: Int) -> CGImage? {
        let width = min(96, image.width)
        let scale = CGFloat(width) / CGFloat(image.width)
        let height = max(1, Int((CGFloat(totalHeight) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .low
        if let previous {
            context.draw(previous, in: CGRect(x: 0, y: height - previous.height, width: width, height: previous.height))
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(image.height) * scale))
        return context.makeImage()
    }

    private static func makeIndependentCGImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        // SCStream reuses pixel buffers after callbacks, so copy bytes before unlocking or handing work off.
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }

        let byteCount = bytesPerRow * height
        guard let copy = malloc(byteCount) else { return nil }
        memcpy(copy, baseAddress, byteCount)
        guard let provider = CGDataProvider(dataInfo: nil, data: copy, size: byteCount, releaseData: { _, bytes, _ in
            free(UnsafeMutableRawPointer(mutating: bytes))
        }) else {
            free(copy)
            return nil
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}

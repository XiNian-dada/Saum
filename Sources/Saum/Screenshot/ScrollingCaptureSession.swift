import AppKit
import ApplicationServices
import CoreGraphics
import CoreMedia
import CoreVideo
import os
import SaumCore
@preconcurrency import ScreenCaptureKit

struct ScrollingCaptureProgress: Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    let frameCount: Int
    let reachedBottom: Bool
    let reachedHeightLimit: Bool
    let previewImage: CGImage?
}

struct ScrollingCaptureResult {
    let pngData: Data
    let image: NSImage
    let pixelWidth: Int
    let pixelHeight: Int
}

/// Captures a live scrolling display region via ScreenCaptureKit and stitches frames off the main thread.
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

        guard let display = content.displays.first(where: { $0.displayID == region.displayID })
            ?? content.displays.first else {
            throw ScreenRecordingError.displayUnavailable
        }

        let bundleID = Bundle.main.bundleIdentifier
        let saumApps = content.applications.filter { application in
            guard let bundleID else { return false }
            return application.bundleIdentifier == bundleID
        }
        let excludedWindows = content.windows.filter { window in
            guard let bundleID else { return false }
            return window.owningApplication?.bundleIdentifier == bundleID
        }

        let sourceRect = ScreenRecordingConfiguration.clampedSourceRect(
            region.displayLocalPointRect,
            displaySize: CGSize(width: display.width, height: display.height)
        )
        let pixelWidth = max(2, Int((sourceRect.width * region.backingScale).rounded()))
        let pixelHeight = max(2, Int((sourceRect.height * region.backingScale).rounded()))

        let pipeline = ScrollingStitchPipeline(
            backingScale: region.backingScale,
            onProgress: { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.isActive else { return }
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
                    guard let self else { return }
                    await self.cancel()
                    self.onError?(message)
                }
            }
        )

        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = pixelWidth
        config.height = pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: 6)
        config.queueDepth = 3
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.scalesToFit = true
        config.capturesAudio = false

        let filter = saumApps.isEmpty
            ? SCContentFilter(display: display, excludingWindows: excludedWindows)
            : SCContentFilter(display: display, excludingApplications: saumApps, exceptingWindows: [])
        let stream = SCStream(filter: filter, configuration: config, delegate: pipeline)

        do {
            try stream.addStreamOutput(pipeline, type: .screen, sampleHandlerQueue: pipeline.queue)
            try await stream.startCapture()
        } catch {
            pipeline.reset()
            throw ScreenRecordingError.writerSetupFailed(error.localizedDescription)
        }

        guard !Task.isCancelled, startGeneration == generation else {
            try? await stream.stopCapture()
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
        guard isActive, canAutoScroll else { return }
        setAutoScrolling(!isAutoScrolling)
    }

    func finish() async -> ScrollingCaptureResult? {
        guard isActive else { return nil }
        setAutoScrolling(false)
        isActive = false
        previewImage = nil
        let activeStream = stream
        let activePipeline = pipeline
        let scale = activeRegion?.backingScale ?? 2.0
        stream = nil
        pipeline = nil
        activeRegion = nil

        if let activeStream {
            try? await activeStream.stopCapture()
        }
        guard let activePipeline, let cgImage = await activePipeline.finalizeAndReset() else {
            return nil
        }

        let logicalSize = NSSize(
            width: CGFloat(cgImage.width) / max(1, scale),
            height: CGFloat(cgImage.height) / max(1, scale)
        )
        let pngData = await Task.detached(priority: .userInitiated) {
            let rep = NSBitmapImageRep(cgImage: cgImage)
            rep.size = logicalSize
            return rep.representation(using: .png, properties: [:])
        }.value
        guard let pngData else { return nil }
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
        let activeStream = stream
        let activePipeline = pipeline
        stream = nil
        pipeline = nil
        activeRegion = nil
        if let activeStream {
            try? await activeStream.stopCapture()
        }
        activePipeline?.reset()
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
    var stitcher: ScrollingScreenshotStitcher
    var isStopped = false
    var preview: CGImage?
}

private final class ScrollingStitchPipeline: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let queue = DispatchQueue(label: "com.leeinx.saum.scrolling.stitcher", qos: .userInitiated)
    private let onProgress: @Sendable (ScrollingCaptureProgress) -> Void
    private let onFailure: @Sendable (String) -> Void
    private let state: OSAllocatedUnfairLock<StitchPipelineState>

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
        self.state = OSAllocatedUnfairLock(initialState: StitchPipelineState(stitcher: stitcher))
        super.init()
    }

    func currentProgress(markBottom: Bool) -> ScrollingCaptureProgress {
        state.withLock { box in
            ScrollingCaptureProgress(
                pixelWidth: box.stitcher.totalPixelWidth,
                pixelHeight: box.stitcher.totalPixelHeight,
                frameCount: box.stitcher.frameCount,
                reachedBottom: markBottom || box.stitcher.hasReachedBottom,
                reachedHeightLimit: box.stitcher.hasReachedHeightLimit,
                previewImage: box.preview
            )
        }
    }

    func finalizeAndReset() async -> CGImage? {
        let lock = state
        return await Task.detached(priority: .userInitiated) {
            lock.withLock { box in
                box.isStopped = true
                box.preview = nil
                let image = box.stitcher.finalize()
                box.stitcher.reset()
                return image
            }
        }.value
    }

    func reset() {
        state.withLock { box in
            box.isStopped = true
            box.preview = nil
            box.stitcher.reset()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onFailure(error.localizedDescription)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer),
              Self.isCompleteFrame(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let cgImage = Self.makeIndependentCGImage(from: pixelBuffer) else {
            return
        }

        let snapshot: ScrollingCaptureProgress? = state.withLock { box in
            guard !box.isStopped else { return nil }
            let previousFrameCount = box.stitcher.frameCount
            let status = box.stitcher.append(cgImage)
            switch status {
            case .initial, .appended, .heightLimitReached:
                let preview = box.stitcher.frameCount > previousFrameCount
                    ? Self.makeThumbnail(cgImage, previous: box.preview, totalHeight: box.stitcher.totalPixelHeight) : nil
                box.preview = preview ?? box.preview
                return ScrollingCaptureProgress(
                    pixelWidth: box.stitcher.totalPixelWidth,
                    pixelHeight: box.stitcher.totalPixelHeight,
                    frameCount: box.stitcher.frameCount,
                    reachedBottom: box.stitcher.hasReachedBottom,
                    reachedHeightLimit: box.stitcher.hasReachedHeightLimit,
                    previewImage: preview
                )
            case .unchanged:
                return ScrollingCaptureProgress(
                    pixelWidth: box.stitcher.totalPixelWidth,
                    pixelHeight: box.stitcher.totalPixelHeight,
                    frameCount: box.stitcher.frameCount,
                    reachedBottom: box.stitcher.hasReachedBottom,
                    reachedHeightLimit: box.stitcher.hasReachedHeightLimit,
                    previewImage: nil
                )
            case .rejectedOverlap:
                return nil
            }
        }
        if let snapshot {
            onProgress(snapshot)
        }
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

    private static func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else {
            return true
        }
        return status == .complete
    }

    private static func makeIndependentCGImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }

        let copiedData = Data(bytes: baseAddress, count: bytesPerRow * height)
        guard let provider = CGDataProvider(data: copiedData as CFData) else { return nil }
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

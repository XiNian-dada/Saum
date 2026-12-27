import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

struct BenchBitmap {
    let bitmap: NSBitmapImageRep
    let source: BenchWindowHost.CaptureSource
}

/// Captures deterministic benchmark surfaces. Diagnose missing frames through
/// `CAPTURE_*` logs and confirm Screen Capture access before changing fallbacks.
extension UIBenchmarkRunner {
    @discardableResult
    func saveBitmap(
        _ bitmap: NSBitmapImageRep, name: String, event: String = "CAPTURE_SAVED",
        size: NSSize? = nil, canRetryWithAppKit: Bool = false
    ) -> Bool {
        guard let directory = captureDirectory else { return false }
        let path = directory.appendingPathComponent(name)
        let saved = autoreleasepool { () -> Bool in
            guard let data = bitmap.representation(using: .png, properties: [:]) else { return false }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: path)
                return true
            } catch {
                return false
            }
        }
        guard saved else {
            // A WindowServer snapshot can still be recovered by the AppKit path below.
            if !canRetryWithAppKit {
                log("CAPTURE_WRITE_FAILED \(name)")
                recordAssertionFailure("Could not save screenshot name=\(name)")
            }
            return false
        }
        let dimensions = size.map { " size=\(Int($0.width))x\(Int($0.height))" } ?? ""
        log("\(event) \(path.path)\(dimensions)")
        return true
    }

    func prepareBenchmarkCapture(_ view: NSView) {
        view.window?.layoutIfNeeded()
        view.window?.displayIfNeeded()
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }

    func capturePanelSnapshot(_ view: NSView?, filename: String, grayscaleFilename: String? = nil) {
        guard let view else { return }
        captureCompositedSnapshot(
            view,
            filename: filename,
            background: nil,
            grayscaleFilename: grayscaleFilename,
            source: .appKitFallback
        )
    }

    func captureWindowBitmap(
        _ window: NSWindow,
        fallbackView: NSView,
        filter: SCContentFilter?,
        requireWindowServer: Bool = false
    ) async -> BenchBitmap? {
        if let filter {
            let configuration = SCStreamConfiguration()
            configuration.width = Int((window.frame.width * window.backingScaleFactor).rounded())
            configuration.height = Int((window.frame.height * window.backingScaleFactor).rounded())
            configuration.ignoreShadowsSingleWindow = true
            configuration.showsCursor = false
            if let image = try? await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: configuration
            ) {
                return BenchBitmap(bitmap: NSBitmapImageRep(cgImage: image), source: .windowServer)
            }
        }
        if requireWindowServer {
            log("CAPTURE_WINDOW_SERVER_REQUIRED window=\(window.windowNumber)")
            return nil
        }
        fallbackView.layoutSubtreeIfNeeded()
        guard let bitmap = fallbackView.bitmapImageRepForCachingDisplay(in: fallbackView.bounds) else { return nil }
        fallbackView.cacheDisplay(in: fallbackView.bounds, to: bitmap)
        return BenchBitmap(bitmap: bitmap, source: .appKitFallback)
    }

    func captureAuditPopoverSnapshot(
        filename: String, fallbackBackground: NSColor, grayscaleFilename: String? = nil,
        settlingFor milliseconds: Int = 280, beforeCapture: (() -> Void)? = nil
    ) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
        beforeCapture?()
        try? await Task.sleep(for: .milliseconds(60))
        await capturePopoverSnapshot(
            filename: filename, fallbackBackground: fallbackBackground, grayscaleFilename: grayscaleFilename
        )
    }

    func captureSettingsWindowSnapshot(
        filename: String, appearance: NSAppearance? = nil, settlingFor milliseconds: Int = 0
    ) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
        guard let window = featureHooks?.settingsWindowProvider() else { return }
        if let appearance { window.appearance = appearance }
        await captureWindowSnapshot(window, filename: filename)
    }

    func scrollActiveScrollViewToBottom(in rootView: NSView) -> Bool {
        let scrollViews = benchmarkViews(NSScrollView.self, in: rootView, pruningHidden: true)
            .filter { $0.documentView != nil }
        guard let scrollView = scrollViews.max(by: { $0.bounds.height < $1.bounds.height }) else { return false }
        return scrollBenchmarkScrollView(scrollView, to: 1)
    }

    func scrollBenchmarkScrollView(_ scrollView: NSScrollView, to fraction: CGFloat) -> Bool {
        guard let document = scrollView.documentView else { return false }
        let maximum = max(0, document.bounds.height - scrollView.contentView.bounds.height)
        let offset = maximum * min(1, max(0, fraction))
        let y = document.isFlipped ? offset : maximum - offset
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        return maximum > 0
    }

    func capturePopoverSnapshot(
        filename: String, settlingFor milliseconds: Int, fallbackBackground: NSColor?
    ) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
        await capturePopoverSnapshot(filename: filename, fallbackBackground: fallbackBackground)
    }

    func capturePopoverSnapshot(
        filename: String, fallbackBackground: NSColor? = nil, grayscaleFilename: String? = nil
    ) async {
        guard let window = currentPopoverWindow else { return }
        await captureWindowSnapshot(window, filename: filename, fallbackBackground: fallbackBackground, grayscaleFilename: grayscaleFilename)
    }

    func captureWindowSnapshot(
        _ window: NSWindow,
        filename: String,
        fallbackBackground: NSColor? = nil,
        grayscaleFilename: String? = nil,
        requireWindowServer: Bool = false
    ) async {
        guard captureDirectory != nil, let view = window.contentView else { return }
        prepareBenchmarkCapture(view)
        let filter = await windowCapture(for: window)?.filter
        if let frame = await captureWindowBitmap(
            window,
            fallbackView: view,
            filter: filter,
            requireWindowServer: requireWindowServer
        ) {
            // Bound temporary TIFF/PNG data to this frame, even in a long capture sequence.
            let saved = autoreleasepool {
                let rep = frame.bitmap
                let size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
                let event = frame.source == .windowServer
                    ? "CAPTURE_SAVED_WINDOW_SERVER" : "CAPTURE_SAVED_APPKIT_FALLBACK"
                guard saveBitmap(rep, name: filename, event: event, size: size, canRetryWithAppKit: true) else { return false }
                guard let grayscaleFilename else { return true }
                guard let gray = rep.converting(to: .genericGray, renderingIntent: .perceptual) else { return false }
                return saveBitmap(gray, name: grayscaleFilename, event: "CAPTURE_SAVED_GRAY", canRetryWithAppKit: true)
            }
            if saved { return }
        }
        if requireWindowServer {
            recordAssertionFailure("WindowServer capture unavailable name=\(filename)")
            return
        }
        log("CAPTURE_APPKIT_FALLBACK \(filename)")
        captureCompositedSnapshot(
            view,
            filename: filename,
            background: fallbackBackground,
            grayscaleFilename: grayscaleFilename,
            source: .appKitFallback
        )
    }

    func tabDeck(in view: NSView) -> AppKitTabDeckNSView? {
        benchmarkView(AppKitTabDeckNSView.self, in: view)
    }

    func captureCompositedSnapshot(
        _ view: NSView,
        filename: String,
        background: NSColor?,
        grayscaleFilename: String? = nil,
        expectedSize: NSSize? = nil,
        source: BenchWindowHost.CaptureSource? = nil
    ) {
        guard captureDirectory != nil else { return }
        autoreleasepool {
            prepareBenchmarkCapture(view)
            let bounds = view.bounds
            if let expectedSize, bounds.size != expectedSize {
                recordAssertionFailure("Panel capture size mismatch name=\(filename) expected=\(expectedSize) actual=\(bounds.size)")
                return
            }
            guard bounds.width > 1, bounds.height > 1,
                  let rawRep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
                recordAssertionFailure("AppKit capture unavailable name=\(filename)")
                return
            }
            view.cacheDisplay(in: bounds, to: rawRep)

            let finalRep: NSBitmapImageRep
            if let bg = background {
                let w = rawRep.pixelsWide
                let h = rawRep.pixelsHigh
                guard let composited = makeBitmap(width: CGFloat(w), height: CGFloat(h)) else {
                    recordAssertionFailure("Could not allocate screenshot name=\(filename)")
                    return
                }
                let img = NSImage(size: NSSize(width: w, height: h))
                img.addRepresentation(rawRep)
                withBenchmarkBitmapContext(composited) {
                    bg.setFill()
                    NSRect(x: 0, y: 0, width: w, height: h).fill()
                    img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
                }
                finalRep = composited
            } else {
                finalRep = rawRep
            }

            let event = source == .appKitFallback ? "CAPTURE_SAVED_APPKIT_FALLBACK" : "CAPTURE_SAVED"
            saveBitmap(finalRep, name: filename, event: event, size: bounds.size)

            guard let grayName = grayscaleFilename else { return }
            guard let grayRep = finalRep.converting(to: .genericGray, renderingIntent: .perceptual) else {
                recordAssertionFailure("Could not convert screenshot to grayscale name=\(grayName)")
                return
            }
            saveBitmap(grayRep, name: grayName, event: "CAPTURE_SAVED_GRAY")
        }
    }

    func captureUSBInsertion(_ controller: NotchIslandController, prefix: String) async {
        guard captureDirectory != nil, let view = controller.panelContentViewForBench else { return }
        let start = ContinuousClock.now
        for ms in [100, 150, 190, 220, 250, 280, 320, 370, 420, 480] {
            try? await Task.sleep(until: start.advanced(by: .milliseconds(ms)), clock: .continuous)
            captureViewSnapshot(view, filename: "\(prefix)_\(ms).png")
        }
    }

    func observeUSBMount(_ controller: NotchIslandController, prefix: String) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while controller.model.usbNotice?.kind != .volumeReady, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let mount = ContinuousClock.now
        if captureDirectory != nil, let view = controller.panelContentViewForBench {
            for ms in [45, 105, 165, 225] {
                try? await Task.sleep(until: mount.advanced(by: .milliseconds(ms)), clock: .continuous)
                captureViewSnapshot(view, filename: "\(prefix)_mark_\(ms).png")
            }
        }
        try? await Task.sleep(until: mount.advanced(by: .milliseconds(330)), clock: .continuous)
    }

    func captureViewSnapshot(_ view: NSView, filename: String) {
        captureCompositedSnapshot(view, filename: filename, background: nil, source: .appKitFallback)
    }

    /// Captures deterministic 25fps frame sequences of Notch Island animations for README showcase GIFs.
}

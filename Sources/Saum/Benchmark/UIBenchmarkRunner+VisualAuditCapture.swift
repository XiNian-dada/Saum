import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

/// Captures deterministic benchmark surfaces. Diagnose missing frames through
/// `CAPTURE_*` logs and confirm Screen Capture access before changing fallbacks.
extension UIBenchmarkRunner {
    @discardableResult
    func saveBitmap(
        _ bitmap: NSBitmapImageRep, name: String, event: String = "CAPTURE_SAVED",
        size: NSSize? = nil, failureName: String? = nil
    ) -> Bool {
        guard let directory = captureDirectory,
              let data = bitmap.representation(using: .png, properties: [:]) else { return false }
        let path = directory.appendingPathComponent(name)
        var writeFailed = false
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: path)
        } catch {
            writeFailed = true
        }
        if writeFailed, let failureName {
            log("CAPTURE_WRITE_FAILED \(failureName)")
            return false
        }
        let dimensions = size.map { " size=\(Int($0.width))x\(Int($0.height))" } ?? ""
        log("\(event) \(path.path)\(dimensions)")
        return !writeFailed
    }

    func prepareBenchmarkCapture(_ view: NSView) {
        view.window?.layoutIfNeeded()
        view.window?.displayIfNeeded()
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }

    func capturePanelSnapshot(_ view: NSView?, filename: String, grayscaleFilename: String? = nil) {
        guard let view else { return }
        captureCompositedSnapshot(view, filename: filename, background: nil, grayscaleFilename: grayscaleFilename)
    }

    func captureWindowBitmap(
        _ window: NSWindow, fallbackView: NSView, filter: SCContentFilter?
    ) async -> (bitmap: NSBitmapImageRep, windowServer: Bool)? {
        if let filter {
            let configuration = SCStreamConfiguration()
            configuration.width = Int((window.frame.width * window.backingScaleFactor).rounded())
            configuration.height = Int((window.frame.height * window.backingScaleFactor).rounded())
            configuration.ignoreShadowsSingleWindow = true
            configuration.showsCursor = false
            if let image = try? await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: configuration
            ) {
                return (NSBitmapImageRep(cgImage: image), true)
            }
        }
        fallbackView.layoutSubtreeIfNeeded()
        guard let bitmap = fallbackView.bitmapImageRepForCachingDisplay(in: fallbackView.bounds) else { return nil }
        fallbackView.cacheDisplay(in: fallbackView.bounds, to: bitmap)
        return (bitmap, false)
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
        _ window: NSWindow, filename: String, fallbackBackground: NSColor? = nil, grayscaleFilename: String? = nil
    ) async {
        guard let dir = captureDirectory, let view = window.contentView else { return }
        prepareBenchmarkCapture(view)
        if let image = await captureWindowServerImage(window) {
            let rep = NSBitmapImageRep(cgImage: image)
            if let png = rep.representation(using: .png, properties: [:]) {
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let path = dir.appendingPathComponent(filename)
                    try png.write(to: path)
                    log("CAPTURE_SAVED_WINDOW_SERVER \(path.path) size=\(image.width)x\(image.height)")
                    if let grayscaleFilename,
                       let gray = rep.converting(to: .genericGray, renderingIntent: .perceptual),
                       let grayPNG = gray.representation(using: .png, properties: [:]) {
                        try grayPNG.write(to: dir.appendingPathComponent(grayscaleFilename))
                    }
                    return
                } catch {
                    log("CAPTURE_WRITE_FAILED \(filename)")
                }
            }
        }
        log("CAPTURE_APPKIT_FALLBACK \(filename)")
        captureCompositedSnapshot(view, filename: filename, background: fallbackBackground, grayscaleFilename: grayscaleFilename)
    }

    func tabDeck(in view: NSView) -> AppKitTabDeckNSView? {
        benchmarkView(AppKitTabDeckNSView.self, in: view)
    }

    func captureWindowServerImage(_ window: NSWindow) async -> CGImage? {
        guard let capture = await windowCapture(for: window) else { return nil }
        return try? await SCScreenshotManager.captureImage(contentFilter: capture.filter, configuration: capture.configuration)
    }

    func captureCompositedSnapshot(
        _ view: NSView,
        filename: String,
        background: NSColor?,
        grayscaleFilename: String? = nil
    ) {
        guard let dir = captureDirectory else { return }
        autoreleasepool {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            prepareBenchmarkCapture(view)
            let bounds = view.bounds
            guard bounds.width > 1, bounds.height > 1,
                  let rawRep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
                return
            }
            view.cacheDisplay(in: bounds, to: rawRep)

            let finalRep: NSBitmapImageRep
            if let bg = background {
                let w = rawRep.pixelsWide
                let h = rawRep.pixelsHigh
                guard let composited = makeBitmap(width: CGFloat(w), height: CGFloat(h)) else { return }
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

            saveBitmap(finalRep, name: filename, size: bounds.size)

            if let grayName = grayscaleFilename,
               let grayRep = finalRep.converting(to: .genericGray, renderingIntent: .perceptual) {
                saveBitmap(grayRep, name: grayName, event: "CAPTURE_SAVED_GRAY")
            }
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
        captureCompositedSnapshot(view, filename: filename, background: nil)
    }

    /// Captures deterministic 25fps frame sequences of Notch Island animations for README showcase GIFs.
}

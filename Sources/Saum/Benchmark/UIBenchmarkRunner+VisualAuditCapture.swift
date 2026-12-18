import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

extension UIBenchmarkRunner {
    func scrollActiveScrollViewToBottom(in rootView: NSView) -> Bool {
        let scrollViews = benchmarkViews(NSScrollView.self, in: rootView, pruningHidden: true)
            .filter { $0.documentView != nil }
        guard let sv = scrollViews.max(by: { $0.bounds.height < $1.bounds.height }),
              let doc = sv.documentView else {
            return false
        }
        let maxY = max(0, doc.bounds.height - sv.contentView.bounds.height)
        let targetPoint = doc.isFlipped ? NSPoint(x: 0, y: maxY) : NSPoint(x: 0, y: 0)
        sv.contentView.scroll(to: targetPoint)
        sv.reflectScrolledClipView(sv.contentView)
        return maxY > 0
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
        window.layoutIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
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
            view.layoutSubtreeIfNeeded()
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
                guard let composited = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: w,
                    pixelsHigh: h,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ) else { return }
                let img = NSImage(size: NSSize(width: w, height: h))
                img.addRepresentation(rawRep)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: composited)
                bg.setFill()
                NSRect(x: 0, y: 0, width: w, height: h).fill()
                img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
                NSGraphicsContext.restoreGraphicsState()
                finalRep = composited
            } else {
                finalRep = rawRep
            }

            if let pngData = finalRep.representation(using: .png, properties: [:]) {
                let dest = dir.appendingPathComponent(filename)
                try? pngData.write(to: dest)
                log("CAPTURE_SAVED \(dest.path) size=\(Int(bounds.width))x\(Int(bounds.height))")
            }

            if let grayName = grayscaleFilename,
               let grayRep = finalRep.converting(to: .genericGray, renderingIntent: .perceptual),
               let grayData = grayRep.representation(using: .png, properties: [:]) {
                let dest = dir.appendingPathComponent(grayName)
                try? grayData.write(to: dest)
                log("CAPTURE_SAVED_GRAY \(dest.path)")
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
        guard let dir = captureDirectory else { return }
        autoreleasepool {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            view.layoutSubtreeIfNeeded()
            let bounds = view.bounds
            guard bounds.width > 1, bounds.height > 1,
                  let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
                return
            }
            view.cacheDisplay(in: bounds, to: rep)
            guard let pngData = rep.representation(using: .png, properties: [:]) else { return }
            let dest = dir.appendingPathComponent(filename)
            try? pngData.write(to: dest)
            log("CAPTURE_SAVED \(dest.path) size=\(Int(bounds.width))x\(Int(bounds.height))")
        }
    }

    /// Captures deterministic 25fps frame sequences of Notch Island animations for README showcase GIFs.
}

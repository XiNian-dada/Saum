import AppKit
import CoreGraphics
import CoreMedia
import ScreenCaptureKit

@MainActor
final class BenchWindowHost {
    enum Placement: Sendable {
        case background(anchorWindowNumber: Int?)
        case interactive
    }

    enum CaptureSource: String, Codable, Sendable {
        case windowServer
        case appKitFallback
    }

    enum HostError: LocalizedError {
        case screenCapturePermissionDenied
        case windowNotVisible(Int)
        case windowMissing(Int)
        case screenCaptureUnavailable(String)

        var errorDescription: String? {
            switch self {
            case .screenCapturePermissionDenied:
                return "Screen Capture permission was denied"
            case .windowNotVisible(let number):
                return "Benchmark window \(number) is not visible"
            case .windowMissing(let number):
                return "Benchmark window \(number) is missing from the WindowServer"
            case .screenCaptureUnavailable(let message):
                return "Screen Capture could not enumerate the benchmark window: \(message)"
            }
        }
    }

    final class Surface {
        weak var window: NSPanel?
        let placement: Placement

        init(window: NSPanel, placement: Placement) {
            self.window = window
            self.placement = placement
        }
    }

    struct CaptureTarget {
        let window: NSWindow
        let windowID: CGWindowID
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
        let targetFPS: Double
    }

    let mode: UIBenchMode
    private var surfaces: [ObjectIdentifier: Surface] = [:]

    init(mode: UIBenchMode) {
        self.mode = mode
    }

    func makePanel(
        contentRect: NSRect,
        placement: Placement? = nil,
        backgroundColor: NSColor = .clear
    ) -> NSPanel {
        let resolved = placement ?? defaultPlacement
        let style: NSWindow.StyleMask = switch resolved {
        case .background: [.borderless, .nonactivatingPanel]
        case .interactive: [.borderless]
        }
        let panel = NSPanel(contentRect: contentRect, styleMask: style, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = backgroundColor.alphaComponent >= 1
        panel.backgroundColor = backgroundColor
        configureExistingWindow(panel, placement: resolved)
        return panel
    }

    func present(_ panel: NSPanel, placement: Placement? = nil) {
        let resolved = placement ?? defaultPlacement
        configureExistingWindow(panel, placement: resolved)
        surfaces[ObjectIdentifier(panel)] = Surface(window: panel, placement: resolved)
        switch resolved {
        case .background:
            panel.orderBack(nil)
        case .interactive:
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func configureExistingWindow(_ window: NSWindow, placement: Placement? = nil) {
        let resolved = placement ?? defaultPlacement
        switch resolved {
        case .background(let anchorWindowNumber):
            if window is NSPanel {
                window.styleMask = [.borderless, .nonactivatingPanel]
            } else {
                window.styleMask = [.borderless]
            }
            window.ignoresMouseEvents = true
            window.level = NSWindow.Level(rawValue: min(NSWindow.Level.normal.rawValue - 1, 0))
            window.collectionBehavior = [.stationary, .ignoresCycle]
            window.hidesOnDeactivate = false
            if let anchorWindowNumber, let anchor = NSApp.window(withWindowNumber: anchorWindowNumber) {
                window.order(.below, relativeTo: anchor.windowNumber)
            }
        case .interactive:
            window.ignoresMouseEvents = false
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        }
    }

    func captureTarget(for window: NSWindow) async throws -> CaptureTarget {
        let number = window.windowNumber
        guard number > 0, let windowID = CGWindowID(exactly: number), windowID != kCGNullWindowID else {
            throw HostError.windowMissing(number)
        }
        guard window.isVisible else { throw HostError.windowNotVisible(number) }
        let content: SCShareableContent
        do {
            if #available(macOS 14.4, *) {
                content = try await SCShareableContent.currentProcess
            } else {
                guard CGPreflightScreenCaptureAccess() else { throw HostError.screenCapturePermissionDenied }
                content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            }
        } catch let error as HostError {
            throw error
        } catch {
            if !CGPreflightScreenCaptureAccess() { throw HostError.screenCapturePermissionDenied }
            throw HostError.screenCaptureUnavailable(error.localizedDescription)
        }
        guard window.isVisible else { throw HostError.windowNotVisible(number) }
        guard let target = content.windows.first(where: { $0.windowID == windowID }) else {
            throw HostError.windowMissing(number)
        }
        let configuration = SCStreamConfiguration()
        let targetFPS = maximumFramesPerSecond(for: window)
        configuration.width = max(1, Int((target.frame.width * window.backingScaleFactor).rounded()))
        configuration.height = max(1, Int((target.frame.height * window.backingScaleFactor).rounded()))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.captureResolution = .best
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(Int32(targetFPS)))
        configuration.scalesToFit = true
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return CaptureTarget(
            window: window,
            windowID: windowID,
            filter: SCContentFilter(desktopIndependentWindow: target),
            configuration: configuration,
            targetFPS: targetFPS
        )
    }

    private func maximumFramesPerSecond(for window: NSWindow) -> Double {
        let screen = window.screen ?? NSScreen.screens.first { $0.frame.intersects(window.frame) }
        guard let framesPerSecond = screen?.maximumFramesPerSecond else { return 60 }
        return framesPerSecond >= 120 ? 120 : 60
    }

    @discardableResult
    func assertBackgroundInvariants(_ window: NSWindow) -> Bool {
        guard mode == .background else { return true }
        let forbidden: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return window.styleMask.contains(.borderless)
            && (!(window is NSPanel) || window.styleMask.contains(.nonactivatingPanel))
            && window.ignoresMouseEvents
            && window.level.rawValue <= NSWindow.Level.normal.rawValue
            && !window.collectionBehavior.contains(forbidden)
            && !window.isKeyWindow
            && !window.isMainWindow
    }

    func close(_ window: NSWindow) {
        surfaces.removeValue(forKey: ObjectIdentifier(window))
        window.orderOut(nil)
        window.close()
    }

    func closeAll() {
        let windows = surfaces.values.compactMap(\.window)
        surfaces.removeAll()
        windows.forEach { window in
            window.orderOut(nil)
            window.close()
        }
    }

    private var defaultPlacement: Placement {
        mode == .background ? .background(anchorWindowNumber: nil) : .interactive
    }
}

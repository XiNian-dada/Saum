import AppKit
import ImageIO
@preconcurrency import ScreenCaptureKit
import SaumCore

enum ScreenshotImageEncoder {
    static func encode(_ image: CGImage, type: CFString, quality: Double? = nil) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type, 1, nil) else { return nil }
        let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, options)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

/// Errors emitted while preparing or capturing an active display screenshot.
enum ScreenshotCaptureError: Error, LocalizedError, Sendable {
    case permissionDenied
    case noDisplayAvailable
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return L10n.string("screenshot.permission.required")
        case .noDisplayAvailable:
            return "No active display is available for screenshot capture."
        case .captureFailed(let detail):
            return detail
        }
    }
}

/// Captures a frozen high-DPI snapshot of the display under the cursor along with
/// visible window metadata in AppKit global screen coordinates.
@MainActor
enum ScreenshotCaptureSession {
    struct CapturedDisplay {
        let screen: NSScreen
        let image: CGImage
        let windowCandidates: [ScreenshotWindowCandidate]
    }

    static func captureActiveDisplay(
        excludingBundleID: String? = Bundle.main.bundleIdentifier
    ) async throws -> CapturedDisplay {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenshotCaptureError.permissionDenied
        }

        let mouseLocation = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first else {
            throw ScreenshotCaptureError.noDisplayAvailable
        }

        guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            throw ScreenshotCaptureError.noDisplayAvailable
        }
        let displayID = CGDirectDisplayID(screenNumber.uint32Value)
        let primaryScreenMaxY = (NSScreen.screens.first ?? screen).frame.maxY

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenshotCaptureError.captureFailed(error.localizedDescription)
        }

        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenshotCaptureError.noDisplayAvailable
        }

        var saumWindows: [SCWindow] = []
        var candidates: [ScreenshotWindowCandidate] = []
        candidates.reserveCapacity(content.windows.count)

        for window in content.windows {
            let bundleID = window.owningApplication?.bundleIdentifier
            let ownerName = window.owningApplication?.applicationName ?? ""

            if let excludingBundleID, bundleID == excludingBundleID {
                saumWindows.append(window)
                continue
            }

            if ownerName == "Dock"
                || bundleID == "com.apple.dock"
                || ownerName == "Window Server"
                || ownerName == "WindowServer"
                || window.windowLayer < 0
                || window.frame.width < 24
                || window.frame.height < 24 {
                continue
            }

            let appKitRect = ScreenshotSelectionGeometry.quartzToAppKitRect(
                window.frame,
                primaryScreenMaxY: primaryScreenMaxY
            )

            guard appKitRect.intersects(screen.frame) else { continue }

            candidates.append(
                ScreenshotWindowCandidate(
                    windowID: window.windowID,
                    ownerName: ownerName,
                    title: window.title ?? "",
                    frame: appKitRect
                )
            )
        }

        let backingScale = max(1.0, screen.backingScaleFactor)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((screen.frame.width * backingScale).rounded()))
        config.height = max(1, Int((screen.frame.height * backingScale).rounded()))
        config.showsCursor = false
        config.scalesToFit = false

        let filter = SCContentFilter(display: scDisplay, excludingWindows: saumWindows)

        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return CapturedDisplay(screen: screen, image: image, windowCandidates: candidates)
        } catch {
            throw ScreenshotCaptureError.captureFailed(error.localizedDescription)
        }
    }
}

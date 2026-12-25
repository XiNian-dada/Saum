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
            return L10n.string("screenshot.error.no_display")
        case .captureFailed(let detail):
            return detail
        }
    }
}

/// Captures frozen high-DPI snapshots of connected displays along with
/// visible window metadata in AppKit global screen coordinates.
@MainActor
enum ScreenshotCaptureSession {
    struct CapturedDisplay {
        let displayID: CGDirectDisplayID
        let screen: NSScreen
        let image: CGImage
        let windowCandidates: [ScreenshotWindowCandidate]
    }

    struct CapturedSession {
        let primaryDisplayID: CGDirectDisplayID
        let displays: [CapturedDisplay]
        let uncapturedScreens: [NSScreen]
    }

    private struct DisplayCaptureOutcome: Sendable {
        let displayID: CGDirectDisplayID
        let result: Result<CGImage, Error>
    }

    private struct DisplayCaptureTarget {
        let displayID: CGDirectDisplayID
        let screen: NSScreen
        let candidates: [ScreenshotWindowCandidate]
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
    }

    static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(screenNumber.uint32Value)
    }

    static func captureAllDisplays(
        excludingBundleID: String? = Bundle.main.bundleIdentifier
    ) async throws -> CapturedSession {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenshotCaptureError.permissionDenied
        }

        let allScreens = NSScreen.screens
        let mouseLocation = NSEvent.mouseLocation
        guard let primaryScreen = allScreens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
            ?? allScreens.first,
            let primaryDisplayID = displayID(for: primaryScreen) else {
            throw ScreenshotCaptureError.noDisplayAvailable
        }
        let primaryScreenMaxY = (allScreens.first ?? primaryScreen).frame.maxY

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenshotCaptureError.captureFailed(error.localizedDescription)
        }

        let scDisplaysByID = Dictionary(
            content.displays.map { ($0.displayID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard scDisplaysByID[primaryDisplayID] != nil else {
            throw ScreenshotCaptureError.noDisplayAvailable
        }

        let (saumWindows, allCandidates) = partitionShareableWindows(
            content.windows,
            excludingBundleID: excludingBundleID,
            primaryScreenMaxY: primaryScreenMaxY
        )

        var targets: [DisplayCaptureTarget] = []
        var uncapturedScreens: [NSScreen] = []
        for screen in allScreens {
            guard let id = displayID(for: screen), let scDisplay = scDisplaysByID[id] else {
                uncapturedScreens.append(screen)
                continue
            }
            let backingScale = max(1.0, screen.backingScaleFactor)
            let config = SCStreamConfiguration()
            config.width = max(1, Int((screen.frame.width * backingScale).rounded()))
            config.height = max(1, Int((screen.frame.height * backingScale).rounded()))
            config.showsCursor = false
            config.scalesToFit = false
            let filter = SCContentFilter(display: scDisplay, excludingWindows: saumWindows)
            let screenCandidates = allCandidates.filter { $0.frame.intersects(screen.frame) }
            targets.append(DisplayCaptureTarget(
                displayID: id,
                screen: screen,
                candidates: screenCandidates,
                filter: filter,
                configuration: config
            ))
        }

        let outcomes = await withTaskGroup(of: DisplayCaptureOutcome.self) { group in
            for target in targets {
                let id = target.displayID
                let filter = target.filter
                let config = target.configuration
                group.addTask {
                    do {
                        let image = try await SCScreenshotManager.captureImage(
                            contentFilter: filter,
                            configuration: config
                        )
                        return DisplayCaptureOutcome(displayID: id, result: .success(image))
                    } catch {
                        return DisplayCaptureOutcome(displayID: id, result: .failure(error))
                    }
                }
            }
            var collected: [CGDirectDisplayID: Result<CGImage, Error>] = [:]
            for await outcome in group {
                collected[outcome.displayID] = outcome.result
            }
            return collected
        }

        var capturedDisplays: [CapturedDisplay] = []
        for target in targets {
            switch outcomes[target.displayID] {
            case .success(let image):
                capturedDisplays.append(CapturedDisplay(
                    displayID: target.displayID,
                    screen: target.screen,
                    image: image,
                    windowCandidates: target.candidates
                ))
            case .failure(let error):
                if target.displayID == primaryDisplayID {
                    throw ScreenshotCaptureError.captureFailed(error.localizedDescription)
                }
                uncapturedScreens.append(target.screen)
            case nil:
                if target.displayID == primaryDisplayID {
                    throw ScreenshotCaptureError.noDisplayAvailable
                }
                uncapturedScreens.append(target.screen)
            }
        }

        guard capturedDisplays.contains(where: { $0.displayID == primaryDisplayID }) else {
            throw ScreenshotCaptureError.noDisplayAvailable
        }

        return CapturedSession(
            primaryDisplayID: primaryDisplayID,
            displays: capturedDisplays,
            uncapturedScreens: uncapturedScreens
        )
    }

    static func captureActiveDisplay(
        excludingBundleID: String? = Bundle.main.bundleIdentifier
    ) async throws -> CapturedDisplay {
        let session = try await captureAllDisplays(excludingBundleID: excludingBundleID)
        guard let primary = session.displays.first(where: { $0.displayID == session.primaryDisplayID })
            ?? session.displays.first else {
            throw ScreenshotCaptureError.noDisplayAvailable
        }
        return primary
    }

    private static func partitionShareableWindows(
        _ windows: [SCWindow],
        excludingBundleID: String?,
        primaryScreenMaxY: CGFloat
    ) -> (excluded: [SCWindow], candidates: [ScreenshotWindowCandidate]) {
        var saumWindows: [SCWindow] = []
        var candidates: [ScreenshotWindowCandidate] = []
        candidates.reserveCapacity(windows.count)

        for window in windows {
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
            candidates.append(
                ScreenshotWindowCandidate(
                    windowID: window.windowID,
                    ownerName: ownerName,
                    title: window.title ?? "",
                    frame: appKitRect
                )
            )
        }
        return (saumWindows, candidates)
    }
}

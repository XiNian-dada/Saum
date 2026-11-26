import CoreGraphics
import Foundation

/// Metadata snapshot for a single macOS menu bar status item window (`kCGStatusWindowLevel == 25`).
public struct StatusBarWindowSnapshot: Sendable, Equatable, Identifiable {
    public var id: UInt32 { windowID }
    public let windowID: UInt32
    public let ownerPID: Int32
    public let ownerName: String
    public let windowTitle: String
    public let bounds: CGRect
    public let isOnscreen: Bool
    public let layer: Int

    public init(
        windowID: UInt32,
        ownerPID: Int32,
        ownerName: String,
        windowTitle: String = "",
        bounds: CGRect,
        isOnscreen: Bool,
        layer: Int = 25
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.windowTitle = windowTitle
        self.bounds = bounds
        self.isOnscreen = isOnscreen
        self.layer = layer
    }

    public var displayName: String {
        let trimmedTitle = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty && !trimmedTitle.hasPrefix("Item-") {
            return trimmedTitle
        }
        let trimmedOwner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOwner.isEmpty {
            return trimmedOwner
        }
        return "Item #\(windowID)"
    }
}

/// Pure geometric planner for menu bar overflow selection, barrier safety, and right-edge safe zone sizing.
public enum MenuBarOverflowPlanner {
    /// Expected macOS status bar window layer (`CGWindowLevelForKey(.statusWindow)`).
    public static let statusWindowLayer = 25

    /// Ensures the hide barrier is strictly to the left of the primary SysPulse status item before expanding it to
    /// hide left-side icons, preventing SysPulse from accidentally pushing itself off-screen.
    public static func canSafelyCollapseBarrier(barrierMinX: CGFloat, mainItemMinX: CGFloat) -> Bool {
        barrierMinX.isFinite && mainItemMinX.isFinite && (barrierMinX + 1.0 < mainItemMinX)
    }

    /// Recommends a default right-side safe zone width that stays clear of both the hardware notch and third-party
    /// notch overlays (such as Atoll).
    public static func recommendedRightZoneWidth(
        screenMaxX: CGFloat,
        auxiliaryTopRightMinX: CGFloat?,
        extraNotchClearance: CGFloat = 120
    ) -> Double {
        let base: CGFloat
        if let auxMinX = auxiliaryTopRightMinX, screenMaxX > auxMinX {
            base = (screenMaxX - auxMinX) - extraNotchClearance
        } else {
            base = 640
        }
        let clamped = min(max(base, 360), 1100)
        return (Double(clamped) / 10.0).rounded() * 10.0
    }

    /// Computes the leftmost `NSStatusItem Preferred Position` among visible macOS system menu bar suites
    /// (Control Center, TextInputMenuAgent, SystemUIServer, Spotlight, Siri) so Clean Minimal mode can anchor
    /// SysPulse and its hide barrier directly to the left of all system icons with zero synthetic dragging.
    public static func systemLeftBoundaryPreferredPosition(
        fromSuites suites: [[String: Any]],
        fallback: Double = 360.0
    ) -> Double {
        let prefix = "NSStatusItem Preferred Position "
        var maxPos: Double = 0
        for dict in suites {
            for (key, rawValue) in dict where key.hasPrefix(prefix) {
                let itemName = String(key.dropFirst(prefix.count))
                // Respect Control Center's explicit visibility flags when present (`VisibleCC <item> == 0` -> hidden).
                if let visibleFlag = dict["NSStatusItem VisibleCC \(itemName)"] as? NSNumber,
                   visibleFlag.intValue == 0 {
                    continue
                }
                if let visibleFlag = dict["NSStatusItem Visible \(itemName)"] as? NSNumber,
                   visibleFlag.intValue == 0 {
                    continue
                }
                let pos: Double? = (rawValue as? NSNumber)?.doubleValue
                if let pos, pos.isFinite, pos > 20, pos <= 900 {
                    maxPos = max(maxPos, pos)
                }
            }
        }
        return maxPos > 0 ? maxPos : fallback
    }

    /// Computes tightly paired `NSStatusItem Preferred Position` values for Clean Minimal mode:
    /// `primary` snaps immediately left of the leftmost macOS system icon, and `barrier` snaps immediately
    /// left of `primary` (with only a 2pt sort-key gap so no third-party icon can wedge between them).
    public static func cleanMinimalAnchorPositions(
        systemLeftBoundary: Double
    ) -> (primary: Double, barrier: Double) {
        let clamped = min(max(systemLeftBoundary.isFinite ? systemLeftBoundary : 360.0, 120.0), 900.0)
        return (primary: clamped + 3.0, barrier: clamped + 5.0)
    }

    /// Selects status bar item windows that should be collected into the Bartender-style overflow shelf:
    /// - Filters strictly to top menu bar strip items (`layer == 25`, status bar height & y band).
    /// - Excludes SysPulse's own primary item and hide-barrier item (works on both macOS 14/15 direct ownership
    ///   and macOS 26 ControlCenter-hosted proxy windows via geometric frame matching).
    /// - Includes any item that is off-screen (`!isOnscreen`, e.g. pushed behind the notch or a `10_000pt` barrier)
    ///   OR whose left edge extends further from the right edge of the display than `rightSafeZoneWidth`.
    public static func selectOverflowWindows(
        from candidates: [StatusBarWindowSnapshot],
        displayBounds: CGRect,
        rightSafeZoneWidth: Double,
        ownPID: Int32,
        excludedRects: [CGRect]
    ) -> [StatusBarWindowSnapshot] {
        let menuBarTopMinY = displayBounds.minY - 6.0
        let menuBarTopMaxY = displayBounds.minY + 12.0
        let safeThreshold = max(120.0, CGFloat(rightSafeZoneWidth))

        var matched: [StatusBarWindowSnapshot] = []
        matched.reserveCapacity(candidates.count)

        for win in candidates {
            guard win.layer == statusWindowLayer else { continue }
            guard win.ownerPID != ownPID else { continue }

            let rect = win.bounds
            // Filter out popovers, menus, or ultra-wide barrier windows (> 420pt).
            guard rect.height >= 14.0 && rect.height <= 48.0 else { continue }
            guard rect.width >= 6.0 && rect.width <= 420.0 else { continue }
            guard rect.minY >= menuBarTopMinY && rect.minY <= menuBarTopMaxY else { continue }
            // Allow far-left offscreen coordinates (`x ≈ -10_000`) created when the `10_000pt` hide barrier is active.
            guard rect.maxX >= displayBounds.minX - 24_000.0 && rect.minX <= displayBounds.maxX + 4.0 else { continue }

            // Exclude SysPulse's own status items even when hosted by macOS 26 ControlCenter.
            if excludedRects.contains(where: { rectsRoughlyMatch($0, rect) }) {
                continue
            }

            let distanceFromRight = displayBounds.maxX - rect.minX
            if !win.isOnscreen || distanceFromRight > safeThreshold {
                matched.append(win)
            }
        }

        // Preserve natural left-to-right visual order along the menu bar.
        return matched.sorted { lhs, rhs in
            if abs(lhs.bounds.minX - rhs.bounds.minX) > 0.5 {
                return lhs.bounds.minX < rhs.bounds.minX
            }
            return lhs.windowID < rhs.windowID
        }
    }

    /// Matches a live AX item to a WindowServer status item, including hidden items and secondary displays.
    public static func matchesAccessibilityFrame(_ axFrame: CGRect, windowFrame: CGRect) -> Bool {
        guard !axFrame.isEmpty, !windowFrame.isEmpty else { return false }
        return abs(axFrame.midX - windowFrame.midX) <= 6
            && abs(axFrame.midY - windowFrame.midY) <= 5
            && abs(axFrame.width - windowFrame.width) <= 16
    }

    /// Control Center draws a separate copy on each display. Only match an item whose offset
    /// from SysPulse's corresponding anchor and whose width both agree.
    public static func menuBarCopies(
        of item: StatusBarWindowSnapshot,
        relativeTo anchor: StatusBarWindowSnapshot,
        otherAnchors: [StatusBarWindowSnapshot],
        windows: [StatusBarWindowSnapshot]
    ) -> [StatusBarWindowSnapshot] {
        guard item.ownerPID == anchor.ownerPID,
              abs(item.bounds.minY - anchor.bounds.minY) <= 4 else { return [] }
        let offset = item.bounds.minX - anchor.bounds.minX
        return otherAnchors.compactMap { other in
            guard other.ownerPID == anchor.ownerPID, abs(other.bounds.minY - anchor.bounds.minY) > 48 else {
                return nil
            }
            let matches = windows.filter { candidate in
                candidate.ownerPID == item.ownerPID && candidate.windowID != other.windowID
                    && abs(candidate.bounds.minY - other.bounds.minY) <= 4
                    && abs(candidate.bounds.minX - (other.bounds.minX + offset)) <= 4
                    && abs(candidate.bounds.width - item.bounds.width) <= 3
            }
            return matches.count == 1 ? matches.first : nil
        }
    }

    private static func rectsRoughlyMatch(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        guard !lhs.isEmpty && !rhs.isEmpty else { return false }
        let xClose = abs(lhs.minX - rhs.minX) <= 6.0
        let widthClose = abs(lhs.width - rhs.width) <= 10.0
        if xClose && widthClose {
            return true
        }
        // Also match if one completely covers the other along X with near-identical center.
        let overlap = lhs.intersection(rhs)
        if !overlap.isNull && overlap.width >= min(lhs.width, rhs.width) * 0.85 {
            return true
        }
        return false
    }

    /// Guards SkyLight composite/window image capture against invalid, zero, or oversized barrier rects.
    public static func isValidOffscreenCaptureBounds(_ bounds: CGRect, scale: CGFloat) -> Bool {
        guard !bounds.isNull, !bounds.isEmpty else { return false }
        guard bounds.origin.x.isFinite,
              bounds.origin.y.isFinite,
              bounds.size.width.isFinite,
              bounds.size.height.isFinite,
              scale.isFinite,
              scale > 0 else {
            return false
        }
        guard bounds.width >= 4.0, bounds.height >= 4.0 else { return false }
        let pixelWidth = bounds.width * scale
        let pixelHeight = bounds.height * scale
        return pixelWidth <= 8192.0 && pixelHeight <= 2048.0
    }

    /// Resolves a safe menu bar click point from a fresh WindowServer snapshot on the shelf's display.
    public static func nativeClickPoint(
        original: StatusBarWindowSnapshot,
        current: StatusBarWindowSnapshot?,
        displayBounds: CGRect,
        notchRightEdge: CGFloat?,
        ownerFrame: CGRect? = nil
    ) -> CGPoint? {
        guard let current,
              current.windowID == original.windowID,
              current.ownerPID > 0,
              current.ownerPID == original.ownerPID,
              current.layer == statusWindowLayer,
              current.isOnscreen else {
            return nil
        }

        let frame = current.bounds
        if let ownerFrame, !matchesAccessibilityFrame(ownerFrame, windowFrame: frame) { return nil }
        guard (6...420).contains(frame.width),
              (14...48).contains(frame.height),
              frame.minY >= displayBounds.minY - 6,
              frame.minY <= displayBounds.minY + 12,
              frame.minX > displayBounds.minX + 1,
              frame.maxX <= displayBounds.maxX else {
            return nil
        }
        // A status item hidden behind the hardware notch can still report onscreen.
        if let notchRightEdge, frame.minX < notchRightEdge + 2 {
            return nil
        }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return displayBounds.contains(center) ? center : nil
    }

    /// Reserve the whole shelf and a small gap, even when the system panel grows taller than the remaining space.
    public static func areaBelowShelf(_ shelf: CGRect, on display: CGRect) -> CGRect {
        let top = min(display.maxY, max(display.minY, shelf.maxY + 4))
        return CGRect(x: display.minX + 4, y: top, width: max(0, display.width - 8), height: display.maxY - top)
    }

    /// Both the shelf anchor and the usable display bounds use Quartz global coordinates.
    public static func panelOrigin(at anchor: CGPoint, size: CGSize, visibleBounds: CGRect, centered: Bool = false) -> CGPoint {
        let left = centered ? anchor.x - size.width / 2 : anchor.x
        return CGPoint(x: max(visibleBounds.minX, min(left, visibleBounds.maxX - size.width)),
                       y: max(visibleBounds.minY, min(anchor.y, visibleBounds.maxY - size.height)))
    }

    /// Allows for WindowServer's coordinate rounding without mistaking user movement for our warp.
    public static func isCursor(_ cursor: CGPoint, atNativeClickPoint point: CGPoint) -> Bool {
        let dx = cursor.x - point.x
        let dy = cursor.y - point.y
        return dx * dx + dy * dy <= 4
    }

    /// Returns whether an onscreen window newly appeared as a clicked status item's menu, popover, or panel.
    public static func isOpenedInterfaceWindow(
        windowID: UInt32,
        ownerPID: Int32,
        layer: Int,
        bounds: CGRect,
        baselineOnScreenIDs: Set<UInt32>,
        primaryPIDs: Set<Int32>,
        proxyPID: Int32?,
        anchoredTo itemBounds: CGRect? = nil
    ) -> Bool {
        guard !baselineOnScreenIDs.contains(windowID),
              bounds.width >= 36,
              bounds.height > 40 else {
            return false
        }
        if let itemBounds {
            // Windows such as Settings can be a click reaction too, but they don't depend on the status item.
            guard bounds.minY <= itemBounds.maxY + 60,
                  bounds.minY >= itemBounds.minY - 8,
                  bounds.maxX >= itemBounds.minX - 32,
                  bounds.minX <= itemBounds.maxX + 32 else { return false }
        }
        if primaryPIDs.contains(ownerPID) {
            return true
        }
        if let proxyPID, ownerPID == proxyPID, layer == 101 || layer == 100 {
            return true
        }
        return false
    }
}

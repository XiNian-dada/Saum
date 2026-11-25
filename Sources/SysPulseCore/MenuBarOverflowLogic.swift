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

    /// Selects status bar item windows that should be collected into the Bartender-style overflow shelf:
    /// - Filters strictly to top menu bar strip items (`layer == 25`, status bar height & y band).
    /// - Excludes SysPulse's own primary item and hide-barrier item (works on both macOS 14/15 direct ownership
    ///   and macOS 26 ControlCenter-hosted proxy windows via geometric frame matching).
    /// - Includes any item that is off-screen (`!isOnscreen`, e.g. pushed behind the notch/barrier) OR whose left
    ///   edge extends further from the right edge of the display than `rightSafeZoneWidth`.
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
            guard rect.maxX >= displayBounds.minX - 600.0 && rect.minX <= displayBounds.maxX + 4.0 else { continue }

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
}

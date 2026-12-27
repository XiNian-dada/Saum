import CoreGraphics
import Foundation

/// Architecture: applies geometry and metadata rules to menu bar item identification and overflow planning.
/// Invariants: positions must be finite and visible, and Control Center proxy ownership requires title inspection.
/// Troubleshooting: inspect WindowServer layers, bounds, and preference visibility keys when items appear misplaced.
/// Metadata snapshot for a menu bar window. WindowServer reports status items at layer 25.
/// macOS 26 may report third-party proxies hosted by Control Center rather than their owning app.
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
    public enum BarrierPlacement: Equatable, Sendable {
        case sameStrip
        case differentDisplay
        case unresolved
    }
    /// WindowServer's status-item geometry layer (`CGWindowLevelForKey(.statusWindow)`).
    /// On macOS 26, Control Center can own proxy windows for both built-in items and third-party apps.
    public static let statusWindowLayer = 25

    /// Matches Saum's hide-barrier status item title (plus legacy titles retained for compatibility).
    public static func isHideBarrierWindowTitle(_ title: String) -> Bool {
        ["Saum.Barrier", "Saum.HideBarrier", "SysPulse.Barrier", "SysPulse.HideBarrier"].contains(title)
    }

    /// Ensures the hide barrier is left of Saum's primary item before it expands and pushes Saum off-screen.
    public static func canSafelyCollapseBarrier(barrierMinX: CGFloat, mainItemMinX: CGFloat) -> Bool {
        barrierMinX.isFinite && mainItemMinX.isFinite && (barrierMinX + 1.0 < mainItemMinX)
    }

    /// Confirms both items share a display strip before comparing X coordinates during multi-monitor focus changes.
    public static func areOnSameMenuBarStrip(barrierFrame: CGRect, mainFrame: CGRect) -> Bool {
        barrierFrame.minY.isFinite && mainFrame.minY.isFinite && abs(barrierFrame.minY - mainFrame.minY) <= 8.0
    }

    /// Classifies the barrier against the primary item without trusting `NSScreen` for an off-screen window.
    /// Display IDs win when both are reliable. Geometry is used only when it can identify one unambiguous strip.
    public static func barrierPlacement(
        mainFrame: CGRect,
        barrierFrame: CGRect,
        mainDisplayID: CGDirectDisplayID?,
        barrierDisplayID: CGDirectDisplayID?,
        displayFrames: [CGDirectDisplayID: CGRect],
        lastConfirmedDisplayID: CGDirectDisplayID?
    ) -> BarrierPlacement {
        guard finiteMenuBarFrame(mainFrame), finiteMenuBarFrame(barrierFrame) else { return .unresolved }
        if let mainDisplayID, let barrierDisplayID, mainDisplayID != 0, barrierDisplayID != 0 {
            return mainDisplayID == barrierDisplayID && areOnSameMenuBarStrip(
                barrierFrame: barrierFrame, mainFrame: mainFrame
            ) ? .sameStrip : .differentDisplay
        }

        let sameY = areOnSameMenuBarStrip(barrierFrame: barrierFrame, mainFrame: mainFrame)
        guard sameY else { return .unresolved }
        let mainCandidates = displayFrames.filter { _, frame in
            finiteMenuBarFrame(frame) && frame.contains(CGPoint(x: mainFrame.midX, y: mainFrame.midY))
        }.map(\.key)
        if mainCandidates.count == 1 {
            let mainID = mainCandidates[0]
            if let barrierDisplayID, barrierDisplayID != 0 {
                return barrierDisplayID == mainID ? .sameStrip : .differentDisplay
            }
            if let lastConfirmedDisplayID, lastConfirmedDisplayID != mainID {
                return .differentDisplay
            }
            return .sameStrip
        }
        if let lastConfirmedDisplayID,
           let mainFrameForLast = displayFrames[lastConfirmedDisplayID],
           finiteMenuBarFrame(mainFrameForLast),
           mainFrameForLast.contains(CGPoint(x: mainFrame.midX, y: mainFrame.midY)) {
            let otherCandidates = displayFrames.filter { id, frame in
                id != lastConfirmedDisplayID && finiteMenuBarFrame(frame)
                    && frame.contains(CGPoint(x: barrierFrame.midX, y: barrierFrame.midY))
            }
            return otherCandidates.isEmpty ? .sameStrip : .differentDisplay
        }
        return .unresolved
    }

    private static func finiteMenuBarFrame(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isEmpty
            && [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy(\.isFinite)
    }

    /// Determines whether the floating overflow shelf should close automatically after interacting with
    /// a third-party menu or popover opened from the shelf.
    public static func shouldDismissShelfAfterNativeInterface(
        interfaceClosed: Bool,
        openedNormalAppWindow: Bool,
        mouseDownCountChanged: Bool,
        pointerInsideShelf: Bool
    ) -> Bool {
        if openedNormalAppWindow { return true }
        return interfaceClosed && mouseDownCountChanged && !pointerInsideShelf
    }

    /// Recommends a right-side safe zone clear of the hardware notch and third-party overlays such as Atoll.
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

    /// Maximum plausible system preference position. Hide barriers can shift items above 10,000 points.
    /// Lower limits strand previously displaced icons.
    public static let maxPlausiblePreferredPosition: Double = 25_000.0

    /// Default offset past a system icon's right edge when its live width is unknown.
    public static let defaultSystemItemPrimaryOffset: Double = 24.0

    private static func isStatusItemGeometry(_ bounds: CGRect) -> Bool {
        (14.0...48.0).contains(bounds.height) && (6.0...420.0).contains(bounds.width)
    }

    private static func isInMenuBarStrip(_ window: StatusBarWindowSnapshot, displayBounds: CGRect) -> Bool {
        let bounds = window.bounds
        guard bounds.minY >= displayBounds.minY - 6.0, bounds.minY <= displayBounds.minY + 12.0 else { return false }
        // The barrier can move hidden items far beyond the display. Only visible items must belong to it.
        return !window.isOnscreen || displayBounds.contains(CGPoint(x: bounds.midX, y: bounds.midY))
    }

    private static func visiblePreferredPositions(in values: [String: Any]) -> [(name: String, position: Double)] {
        let prefix = "NSStatusItem Preferred Position "
        return values.compactMap { key, rawValue in
            guard key.hasPrefix(prefix) else { return nil }
            let name = String(key.dropFirst(prefix.count))
            for key in ["NSStatusItem VisibleCC \(name)", "NSStatusItem Visible \(name)"] {
                if let visible = values[key] as? NSNumber, visible.intValue == 0 { return nil }
            }
            guard let position = (rawValue as? NSNumber)?.doubleValue, position.isFinite,
                  position > 20.0, position <= maxPlausiblePreferredPosition else { return nil }
            return (name, position)
        }
    }

    /// Places primary past the icon midpoint while keeping primary and barrier before the next item's right edge.
    public static func systemItemPrimaryOffset(forWidth width: Double?) -> Double {
        guard let width, width.isFinite, width >= 12.0, width <= 240.0 else {
            return defaultSystemItemPrimaryOffset
        }
        let raw = max(width * 0.65, width - 6.0)
        return min(raw, width - 2.5)
    }

    private static let builtInControlCenterPrefixes: [String] = [
        "clock",
        "bentobox",
        "wifi",
        "wi-fi",
        "bluetooth",
        "battery",
        "sound",
        "focusmodes",
        "focus",
        "nowplaying",
        "screenmirroring",
        "screencapture",
        "screenrecording",
        "screensharing",
        "airdrop",
        "display",
        "stagemanager",
        "spotlight",
        "siri",
        "timemachine",
        "vpn",
        "userswitcher",
        "accessibilityshortcuts",
        "keyboardbrightness",
        "hearing",
        "liverecognition",
        "weather",
        "audiovideomodule"
    ]

    /// Identifies built-in system icons that Clean Bar must keep visible rather than tucking behind its barrier.
    public static func isBuiltInSystemStatusItem(
        _ snapshot: StatusBarWindowSnapshot,
        resolvedBundleID: String? = nil
    ) -> Bool {
        if let bundleID = resolvedBundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !bundleID.isEmpty {
            if bundleID == "com.apple.controlcenter" {
                // On macOS 26 Control Center proxies both built-in items and third-party apps.
                // fall through to inspect `windowTitle` below.
            } else {
                return bundleID.hasPrefix("com.apple.")
            }
        }

        let owner = snapshot.ownerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if owner == "textinputmenuagent"
            || owner == "systemuiserver"
            || owner == "spotlight"
            || owner == "siri"
            || owner == "airplayuiagent"
            || owner == "weathermenu" {
            return true
        }

        let isControlCenterHost = resolvedBundleID?.lowercased() == "com.apple.controlcenter"
            || owner.contains("controlcenter")
            || owner.contains("control center")
            || owner.contains("控制中心")

        guard isControlCenterHost else { return false }

        let title = snapshot.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !title.isEmpty, !title.hasPrefix("item-") else { return false }
        if title.hasPrefix("com.apple.") && title != "com.apple.controlcenter" {
            return true
        }
        return builtInControlCenterPrefixes.contains { prefix in
            title == prefix || title.hasPrefix("\(prefix)-") || title.hasPrefix("\(prefix).")
        }
    }

    /// Resolves generic primary-display `Item-*` windows by matching offsets to named Control Center proxies on other displays.
    public static func peerBundleIdentifiersByWindowID(
        in windows: [StatusBarWindowSnapshot],
        primaryDisplayBounds: CGRect
    ) -> [UInt32: String] {
        let stripWindows = windows.filter { win in
            win.layer == statusWindowLayer
                && isStatusItemGeometry(win.bounds)
        }
        let primaryStrip = stripWindows.filter { isInMenuBarStrip($0, displayBounds: primaryDisplayBounds) }
        guard let primaryAnchor = primaryStrip.max(by: { $0.bounds.maxX < $1.bounds.maxX }) else {
            return [:]
        }

        // Cluster secondary menu bar strips by `minY` (each display's menu bar sits at its own `minY`).
        var secondaryStrips: [[StatusBarWindowSnapshot]] = []
        for win in stripWindows where abs(win.bounds.minY - primaryAnchor.bounds.minY) > 48.0
            && win.ownerPID == primaryAnchor.ownerPID {
            if let idx = secondaryStrips.firstIndex(where: { abs($0[0].bounds.minY - win.bounds.minY) <= 6.0 }) {
                secondaryStrips[idx].append(win)
            } else {
                secondaryStrips.append([win])
            }
        }
        guard !secondaryStrips.isEmpty else { return [:] }

        let secondaryAnchors: [(anchor: StatusBarWindowSnapshot, items: [StatusBarWindowSnapshot])] = secondaryStrips.compactMap { strip in
            guard let anchor = strip.max(by: { $0.bounds.maxX < $1.bounds.maxX }) else { return nil }
            return (anchor, strip)
        }

        var resolved: [UInt32: String] = [:]
        for win in primaryStrip {
            let title = win.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard title.isEmpty || title.hasPrefix("Item-") else { continue }
            let offset = win.bounds.minX - primaryAnchor.bounds.minX
            var matchedBundleIDs: Set<String> = []
            for (secAnchor, secItems) in secondaryAnchors {
                let targetX = secAnchor.bounds.minX + offset
                let matches = secItems.filter { candidate in
                    candidate.windowID != secAnchor.windowID
                        && abs(candidate.bounds.minX - targetX) <= 4.0
                        && abs(candidate.bounds.width - win.bounds.width) <= 3.0
                }
                if matches.count == 1 {
                    let candTitle = matches[0].windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if candTitle.contains(".") {
                        matchedBundleIDs.insert(candTitle)
                    }
                }
            }
            if matchedBundleIDs.count == 1, let bid = matchedBundleIDs.first {
                resolved[win.windowID] = bid
            }
        }
        return resolved
    }

    /// Finds the rightmost visible system preference position for anchoring Saum and its barrier in Clean Minimal mode.
    public static func systemLeftBoundaryPreferredPosition(
        fromSuites suites: [[String: Any]],
        fallback: Double = 360.0
    ) -> Double {
        var maxPos: Double = 0
        for dict in suites {
            for item in visiblePreferredPositions(in: dict) {
                maxPos = max(maxPos, item.position)
            }
        }
        return maxPos > 0 ? maxPos : fallback
    }

    /// Places primary beyond the leftmost system icon's midpoint and the barrier `2pt` after primary.
    public static func cleanMinimalAnchorPositions(
        systemLeftBoundary: Double,
        leftmostSystemItemWidth: Double? = nil
    ) -> (primary: Double, barrier: Double) {
        let clamped = min(
            max(systemLeftBoundary.isFinite ? systemLeftBoundary : 360.0, 120.0),
            maxPlausiblePreferredPosition
        )
        let offset = systemItemPrimaryOffset(forWidth: leftmostSystemItemWidth)
        let primary = clamped + offset
        return (primary: primary, barrier: primary + 2.0)
    }

    /// Combines saved system sort keys with live built-in windows, including newly enabled items without saved positions.
    public static func cleanMinimalAnchorPositions(
        fromSuites suites: [(domain: String, values: [String: Any])],
        liveWindows: [StatusBarWindowSnapshot],
        primaryDisplayBounds: CGRect,
        fallback: Double = 360.0
    ) -> (primary: Double, barrier: Double) {
        let peerBundleIDs = peerBundleIdentifiersByWindowID(
            in: liveWindows,
            primaryDisplayBounds: primaryDisplayBounds
        )
        let primaryStrip = liveWindows.filter { win in
            win.layer == statusWindowLayer
                && isStatusItemGeometry(win.bounds)
                && isInMenuBarStrip(win, displayBounds: primaryDisplayBounds)
        }

        var bestPrimary: Double = 0

        // Source A: System suite `NSStatusItem Preferred Position` entries (matched to live width when available).
        for suite in suites {
            let lowerDomain = suite.domain.lowercased()
            for item in visiblePreferredPositions(in: suite.values) {
                let itemName = item.name
                let matchedWin = primaryStrip.first { win in
                    if !itemName.hasPrefix("Item-"),
                       win.windowTitle.caseInsensitiveCompare(itemName) == .orderedSame {
                        return true
                    }
                    if let peer = peerBundleIDs[win.windowID],
                       peer.lowercased() == lowerDomain {
                        return true
                    }
                    if lowerDomain == "com.apple.textinputmenuagent",
                       win.ownerName.lowercased().contains("textinputmenuagent") {
                        return true
                    }
                    if lowerDomain == "com.apple.spotlight",
                       win.ownerName.lowercased() == "spotlight" {
                        return true
                    }
                    if lowerDomain == "com.apple.siri",
                       win.ownerName.lowercased() == "siri" {
                        return true
                    }
                    return false
                }
                let matchedWidth = matchedWin.map { Double($0.bounds.width) }
                let candidate = item.position + systemItemPrimaryOffset(forWidth: matchedWidth)
                bestPrimary = max(bestPrimary, candidate)
            }
        }

        // Source B: Live ONSCREEN built-in system windows on the primary display (catches system icons with no plist key yet).
        // Offscreen windows are intentionally excluded here so barrier-shifted coordinates (`+5016pt + Primary.width`)
        // cannot overshoot adjacent third-party apps' `Preferred Position` sort keys.
        let menuBarRightEdge = max(
            primaryDisplayBounds.maxX,
            primaryStrip.map(\.bounds.maxX).max() ?? primaryDisplayBounds.maxX
        )
        for win in primaryStrip where win.isOnscreen && win.bounds.minX >= primaryDisplayBounds.minX - 4.0 {
            guard isBuiltInSystemStatusItem(win, resolvedBundleID: peerBundleIDs[win.windowID]) else {
                continue
            }
            let rightEdgeDist = max(0.0, Double(menuBarRightEdge - win.bounds.maxX))
            let candidate = rightEdgeDist + systemItemPrimaryOffset(forWidth: Double(win.bounds.width))
            bestPrimary = max(bestPrimary, candidate)
        }

        if bestPrimary <= 0 {
            return cleanMinimalAnchorPositions(systemLeftBoundary: fallback)
        }
        let clampedPrimary = min(max(bestPrimary, 120.0), maxPlausiblePreferredPosition + 240.0)
        return (primary: clampedPrimary, barrier: clampedPrimary + 2.0)
    }

    /// Follows Control Center's normalized primary only after system suites drop any higher barrier-shifted positions.
    public static func barrierPreferredPositionAfterPrimaryPlaced(
        seededPrimary: Double,
        currentPrimaryPreferredPosition: Double?,
        primaryWidth: Double,
        freshSystemPrimaryBoundary: Double? = nil
    ) -> Double {
        let minAllowed = max(freshSystemPrimaryBoundary ?? 0.0, 0.0)
        if let current = currentPrimaryPreferredPosition,
           current.isFinite,
           current > 20.0,
           abs(current - seededPrimary) > 20.0,
           current + 20.0 >= minAllowed {
            let safeWidth = (primaryWidth.isFinite && primaryWidth >= 12.0) ? min(primaryWidth, 120.0) : 24.0
            return current + systemItemPrimaryOffset(forWidth: safeWidth)
        }
        return max(seededPrimary, minAllowed) + 2.0
    }

    /// Returns built-in primary-strip icons left of Saum.Primary, including icons hidden behind the barrier.
    public static func hiddenBuiltInSystemItems(
        in windows: [StatusBarWindowSnapshot],
        displayBounds: CGRect,
        barrierBounds: CGRect?,
        primaryBounds: CGRect
    ) -> [StatusBarWindowSnapshot] {
        guard !primaryBounds.isEmpty else { return [] }
        let peerBundleIDs = peerBundleIdentifiersByWindowID(in: windows, primaryDisplayBounds: displayBounds)

        var excluded = [primaryBounds]
        if let barrierBounds, !barrierBounds.isEmpty {
            excluded.append(barrierBounds)
        }

        return windows.filter { win in
            guard win.layer == statusWindowLayer else { return false }
            let rect = win.bounds
            guard isStatusItemGeometry(rect) else { return false }
            guard isInMenuBarStrip(win, displayBounds: displayBounds) else { return false }
            if excluded.contains(where: { rectsRoughlyMatch($0, rect) }) { return false }
            let title = win.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            // macOS dynamically inserts transient AudioVideoModule privacy/capture indicators left of
            // third-party items without a Preferred Position key, so an onscreen one cannot be re-sorted right of Primary.
            if (title == "audiovideomodule" || title.hasPrefix("audiovideomodule-") || title.hasPrefix("audiovideomodule.")),
               win.isOnscreen && rect.minX >= displayBounds.minX - 4.0 {
                return false
            }
            guard isBuiltInSystemStatusItem(win, resolvedBundleID: peerBundleIDs[win.windowID]) else {
                return false
            }
            return rect.midX < primaryBounds.minX - 1.0
        }
    }

    /// Selects third-party status windows outside the right safe zone or off-screen for the overflow shelf.
    /// Preserves built-in controls and excludes Saum's items across direct and Control Center proxy ownership.
    public static func selectOverflowWindows(
        from candidates: [StatusBarWindowSnapshot],
        displayBounds: CGRect,
        rightSafeZoneWidth: Double,
        ownPID: Int32,
        excludedRects: [CGRect]
    ) -> [StatusBarWindowSnapshot] {
        let safeThreshold = max(120.0, CGFloat(rightSafeZoneWidth))
        let peerBundleIDs = peerBundleIdentifiersByWindowID(in: candidates, primaryDisplayBounds: displayBounds)

        var matched: [StatusBarWindowSnapshot] = []
        matched.reserveCapacity(candidates.count)

        for win in candidates {
            guard win.layer == statusWindowLayer else { continue }
            guard win.ownerPID != ownPID else { continue }

            let rect = win.bounds
            // Filter out popovers, menus, or ultra-wide barrier windows (> 420pt).
            guard isStatusItemGeometry(rect) else { continue }
            guard isInMenuBarStrip(win, displayBounds: displayBounds) else { continue }
            // Allow far-left offscreen coordinates (`x ≈ -10_000`) created when the `10_000pt` hide barrier is active.
            guard rect.maxX >= displayBounds.minX - 24_000.0 && rect.minX <= displayBounds.maxX + 4.0 else { continue }

            // Exclude Saum's own status items even when hosted by macOS 26 ControlCenter.
            if excludedRects.contains(where: { rectsRoughlyMatch($0, rect) }) {
                continue
            }

            // Never collect built-in macOS system components (Control Center, Clock, Wi-Fi, Focus, Input Source, etc.).
            if isBuiltInSystemStatusItem(win, resolvedBundleID: peerBundleIDs[win.windowID]) {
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

    /// Identifies stale Control Center `Item-*` proxies with no pixels and no resolved external owner.
    public static func isOrphanedControlCenterProxy(
        _ snapshot: StatusBarWindowSnapshot,
        isControlCenterHost: Bool,
        hasCapturedImage: Bool,
        canCaptureImages: Bool,
        hasResolvedExternalOwner: Bool,
        canResolveOwners: Bool
    ) -> Bool {
        guard isControlCenterHost else { return false }
        let title = snapshot.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard title.isEmpty || title.hasPrefix("item-") else { return false }
        guard !hasCapturedImage, !hasResolvedExternalOwner else { return false }
        return canCaptureImages || canResolveOwners
    }

    /// Returns off-screen overflow items to reveal, excluding intentionally collected visible items.
    public static func offscreenOverflowItemsToReveal(
        _ snapshots: [StatusBarWindowSnapshot]
    ) -> [StatusBarWindowSnapshot] {
        snapshots.filter { !$0.isOnscreen && $0.layer == statusWindowLayer }
    }

    /// Finds items still outside visible bounds. WindowServer may mark notch-clipped windows onscreen.
    public static func unrevealedStatusItemIDs(
        expected: [StatusBarWindowSnapshot],
        current: [StatusBarWindowSnapshot],
        displayBounds: CGRect
    ) -> Set<UInt32> {
        Set(expected.compactMap { item in
            let isVisible = current.contains { live in
                guard live.windowID == item.windowID, live.ownerPID == item.ownerPID,
                      live.layer == statusWindowLayer, live.isOnscreen else { return false }
                return displayBounds.contains(live.bounds)
            }
            return isVisible ? nil : item.windowID
        })
    }

    /// Matches a live AX item to a WindowServer status item, including hidden items and secondary displays.
    public static func matchesAccessibilityFrame(_ axFrame: CGRect, windowFrame: CGRect) -> Bool {
        guard !axFrame.isEmpty, !windowFrame.isEmpty else { return false }
        return abs(axFrame.midX - windowFrame.midX) <= 6
            && abs(axFrame.midY - windowFrame.midY) <= 5
            && abs(axFrame.width - windowFrame.width) <= 16
    }

    /// Matches Control Center's per-display copies by offset from Saum's anchor and item width.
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

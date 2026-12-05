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

    /// Matches Saum's hide-barrier status item title (plus legacy titles retained for compatibility).
    public static func isHideBarrierWindowTitle(_ title: String) -> Bool {
        title == "Saum.Barrier"
            || title == "Saum.HideBarrier"
            || title == "SysPulse.Barrier"
            || title == "SysPulse.HideBarrier"
    }

    /// Ensures the hide barrier is strictly to the left of the primary Saum status item before expanding it to
    /// hide left-side icons, preventing Saum from accidentally pushing itself off-screen.
    public static func canSafelyCollapseBarrier(barrierMinX: CGFloat, mainItemMinX: CGFloat) -> Bool {
        barrierMinX.isFinite && mainItemMinX.isFinite && (barrierMinX + 1.0 < mainItemMinX)
    }

    /// Ensures the hide barrier and primary Saum status item currently sit on the same display's menu bar strip
    /// before comparing horizontal X coordinates across displays during multi-monitor focus transitions.
    public static func areOnSameMenuBarStrip(barrierFrame: CGRect, mainFrame: CGRect) -> Bool {
        barrierFrame.minY.isFinite && mainFrame.minY.isFinite && abs(barrierFrame.minY - mainFrame.minY) <= 8.0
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

    /// Maximum plausible `NSStatusItem Preferred Position` value when scanning system suites.
    /// A `5,000–10,000pt` hide barrier can temporarily push system items to `5,300–11,000pt`,
    /// so we must not silently discard values `> 900` or previously displaced icons get trapped forever.
    public static let maxPlausiblePreferredPosition: Double = 25_000.0

    /// Default offset past a system item's right-edge `Preferred Position` when its live window width is unknown.
    /// `24pt` clears the midpoint of standard `28–46pt` system icons (Spotlight, Sound, Wi-Fi, Input Source)
    /// while staying strictly to the right of the adjacent third-party item's right edge.
    public static let defaultSystemItemPrimaryOffset: Double = 24.0

    /// Computes an offset from a status item's right-edge `Preferred Position` that lands strictly past its
    /// horizontal midpoint (`width / 2`) while keeping both `primary` and `barrier` (`+2pt`) strictly before
    /// the next item's right edge (`width`).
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

    /// Returns whether a status bar window represents a built-in macOS system icon (Clock, Control Center,
    /// Wi-Fi, Input Source, Battery, Sound, Bluetooth, Focus, Spotlight, Siri, etc.) that Clean Bar mode
    /// must keep visible on the top menu bar rather than tucking behind the hide barrier.
    public static func isBuiltInSystemStatusItem(
        _ snapshot: StatusBarWindowSnapshot,
        resolvedBundleID: String? = nil
    ) -> Bool {
        if let bundleID = resolvedBundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !bundleID.isEmpty {
            if bundleID == "com.apple.controlcenter" {
                // On macOS 26 Control Center proxies both built-in items and third-party apps;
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

    /// Resolves owning bundle identifiers for generic `"Item-0"` status windows on the primary display by matching
    /// their horizontal offset relative to each display's rightmost status window (`Clock`) against secondary displays
    /// (where macOS 26 Control Center labels each proxy window with its bundle identifier).
    public static func peerBundleIdentifiersByWindowID(
        in windows: [StatusBarWindowSnapshot],
        primaryDisplayBounds: CGRect
    ) -> [UInt32: String] {
        let stripWindows = windows.filter { win in
            win.layer == statusWindowLayer
                && win.bounds.height >= 14.0 && win.bounds.height <= 48.0
                && win.bounds.width >= 6.0 && win.bounds.width <= 420.0
        }
        let primaryMinY = primaryDisplayBounds.minY - 6.0
        let primaryMaxY = primaryDisplayBounds.minY + 12.0
        let primaryStrip = stripWindows.filter { $0.bounds.minY >= primaryMinY && $0.bounds.minY <= primaryMaxY }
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

    /// Computes the leftmost `NSStatusItem Preferred Position` among visible macOS system menu bar suites
    /// (Control Center, TextInputMenuAgent, SystemUIServer, Spotlight, Siri) so Clean Minimal mode can anchor
    /// Saum and its hide barrier directly to the left of all system icons with zero synthetic dragging.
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
                if let pos, pos.isFinite, pos > 20, pos <= maxPlausiblePreferredPosition {
                    maxPos = max(maxPos, pos)
                }
            }
        }
        return maxPos > 0 ? maxPos : fallback
    }

    /// Computes tightly paired `NSStatusItem Preferred Position` values for Clean Minimal mode:
    /// `primary` clears the leftmost macOS system icon's midpoint (preventing Control Center from snapping
    /// Saum to the right of Wi-Fi or Input Source), and `barrier` snaps `2pt` left of `primary` so no
    /// third-party icon can wedge between them.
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

    /// Computes Clean Minimal anchor positions combining BOTH macOS system preference suites (which preserve
    /// sort-key order even when an icon was previously shifted past `5,000pt` by a hide barrier) AND live
    /// onscreen built-in system windows (which catch freshly-enabled system icons such as Wi-Fi or Battery
    /// that do not yet have a persisted `NSStatusItem Preferred Position` key).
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
        let primaryMinY = primaryDisplayBounds.minY - 6.0
        let primaryMaxY = primaryDisplayBounds.minY + 12.0
        let primaryStrip = liveWindows.filter { win in
            win.layer == statusWindowLayer
                && win.bounds.height >= 14.0 && win.bounds.height <= 48.0
                && win.bounds.width >= 6.0 && win.bounds.width <= 420.0
                && win.bounds.minY >= primaryMinY && win.bounds.minY <= primaryMaxY
        }

        let prefix = "NSStatusItem Preferred Position "
        var bestPrimary: Double = 0

        // Source A: System suite `NSStatusItem Preferred Position` entries (matched to live width when available).
        for suite in suites {
            let lowerDomain = suite.domain.lowercased()
            for (key, rawValue) in suite.values where key.hasPrefix(prefix) {
                let itemName = String(key.dropFirst(prefix.count))
                if let visibleFlag = suite.values["NSStatusItem VisibleCC \(itemName)"] as? NSNumber,
                   visibleFlag.intValue == 0 {
                    continue
                }
                if let visibleFlag = suite.values["NSStatusItem Visible \(itemName)"] as? NSNumber,
                   visibleFlag.intValue == 0 {
                    continue
                }
                guard let pos = (rawValue as? NSNumber)?.doubleValue,
                      pos.isFinite, pos > 20.0, pos <= maxPlausiblePreferredPosition else {
                    continue
                }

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
                let candidate = pos + systemItemPrimaryOffset(forWidth: matchedWidth)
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

    /// Computes the barrier's `Preferred Position` right after Control Center has placed `Saum.Primary`.
    /// Only follows Control Center's normalized `Primary` coordinate when the macOS system suites themselves
    /// are no longer at higher barrier-shifted sort keys (preventing the barrier from jumping right of Wi-Fi
    /// if Control Center updated `Primary` before normalizing `com.apple.controlcenter`).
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

    /// Returns any built-in macOS system icons on the primary menu bar that ended up to the left of
    /// `Saum.Primary` (including icons pushed offscreen behind the hide barrier).
    public static func hiddenBuiltInSystemItems(
        in windows: [StatusBarWindowSnapshot],
        displayBounds: CGRect,
        barrierBounds: CGRect?,
        primaryBounds: CGRect
    ) -> [StatusBarWindowSnapshot] {
        guard !primaryBounds.isEmpty else { return [] }
        let peerBundleIDs = peerBundleIdentifiersByWindowID(in: windows, primaryDisplayBounds: displayBounds)
        let menuBarTopMinY = displayBounds.minY - 6.0
        let menuBarTopMaxY = displayBounds.minY + 12.0

        var excluded = [primaryBounds]
        if let barrierBounds, !barrierBounds.isEmpty {
            excluded.append(barrierBounds)
        }

        return windows.filter { win in
            guard win.layer == statusWindowLayer else { return false }
            let rect = win.bounds
            guard rect.height >= 14.0 && rect.height <= 48.0 else { return false }
            guard rect.width >= 6.0 && rect.width <= 420.0 else { return false }
            guard rect.minY >= menuBarTopMinY && rect.minY <= menuBarTopMaxY else { return false }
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

    /// Selects status bar item windows that should be collected into the Bartender-style overflow shelf:
    /// - Filters strictly to top menu bar strip items (`layer == 25`, status bar height & y band).
    /// - Excludes Saum's own primary item and hide-barrier item (works on both macOS 14/15 direct ownership
    ///   and macOS 26 ControlCenter-hosted proxy windows via geometric frame matching).
    /// - Excludes built-in macOS system components (Control Center, Clock, Wi-Fi, Focus, Input Source, etc.)
    ///   so system controls are never tucked into the overflow shelf.
    /// - Includes any remaining third-party item that is off-screen (`!isOnscreen`, e.g. pushed behind the notch
    ///   or a `10_000pt` barrier) OR whose left edge extends further from the right edge than `rightSafeZoneWidth`.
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
        let peerBundleIDs = peerBundleIdentifiersByWindowID(in: candidates, primaryDisplayBounds: displayBounds)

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

    /// Identifies dead/orphaned macOS 26 Control Center proxy windows (`windowTitle` empty or `"Item-*"`)
    /// left behind when a menu bar app terminated abruptly: transparent backing store (no captured pixels)
    /// and no live external owning process resolved via Accessibility or peer-display matching.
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

    /// Returns the off-screen overflow items that a temporary yield must bring back onto this display.
    /// Only snapshots currently reported off-screen are tracked, so intentionally collected items in the
    /// right safe zone do not make a yield appear to fail.
    public static func offscreenOverflowItemsToReveal(
        _ snapshots: [StatusBarWindowSnapshot]
    ) -> [StatusBarWindowSnapshot] {
        snapshots.filter { !$0.isOnscreen && $0.layer == statusWindowLayer }
    }

    /// Returns tracked items that have not actually reappeared in the visible display bounds.
    /// The WindowServer `isOnscreen` bit alone is insufficient because notch/edge-clipped windows can
    /// still be reported on-screen.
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

    /// Control Center draws a separate copy on each display. Only match an item whose offset
    /// from Saum's corresponding anchor and whose width both agree.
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

import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import ScreenCaptureKit
import SwiftUI
import SaumCore

/// Architecture: Discovers shelf items from window snapshots and AX identity, then commits stable entries.
/// Performance: Scans use bounded work and cached items. Do not add synchronous app-wide AX walks.
/// Troubleshooting: Missing tiles usually trace to permission, capture capability, or owner-frame matching.
extension MenuBarOverflowController {
    func reloadItems(force: Bool = false) {
        guard isShown else { return }
        activeLoadTask?.cancel()
        activeLoadTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.activeLoadTask = nil } }
            guard let screen = self.activeMenuBarScreen() else {
                self.clearShelfSnapshots()
                return
            }
            let scale = screen.backingScaleFactor
            let appearance = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
            let windows = await Self.statusWindowsForShelf()
            guard !Task.isCancelled, self.isShown else { return }
            let snapshots = self.scanOverflowSnapshots(on: screen, windows: windows)
            self.requiresVisibleIcon.formIntersection(snapshots.map(\.windowID))
            let sameRendering = scale == self.lastScanScale && appearance == self.lastScanAppearance
            if !force, sameRendering, let lastScan = self.lastScan,
               lastScan.duration(to: .now) < .seconds(3), snapshots == self.lastRawSnapshots {
                self.isLoading = false
                if self.capturedItems.isEmpty { self.updatePanelContent() }
                return
            }
            let previous = self.capturedItems
            self.lastScan = nil
            let owners = snapshots.map { snapshot in
                Self.applicationIdentified(by: [snapshot] + self.menuBarCopies(of: snapshot, in: windows))
            }
            let canCapture = self.state.hasScreenRecordingPermission
            let canResolve = self.state.hasAccessibilityPermission
            async let extras = Self.discoverExtras(enabled: canResolve && !snapshots.isEmpty)
            let images = canCapture ? await Self.captureCGImages(for: snapshots, scale: scale) : [:]
            guard !Task.isCancelled, self.isShown else { return }
            struct CandidateEntry {
                let snapshot: StatusBarWindowSnapshot
                let owner: NSRunningApplication?
                let isControlCenterHost: Bool
                let item: CapturedOverflowItem
            }
            var candidateEntries: [CandidateEntry] = []
            candidateEntries.reserveCapacity(snapshots.count)
            var provisionalItems: [CapturedOverflowItem] = []
            provisionalItems.reserveCapacity(snapshots.count)
            for (snapshot, owner) in zip(snapshots, owners) {
                if let ownerBundle = owner?.bundleIdentifier,
                   MenuBarOverflowPlanner.isBuiltInSystemStatusItem(snapshot, resolvedBundleID: ownerBundle) {
                    continue
                }
                let hostBundle = NSRunningApplication(processIdentifier: snapshot.ownerPID)?.bundleIdentifier?.lowercased()
                let isControlCenterHost = hostBundle == "com.apple.controlcenter"
                let cached = previous.first {
                    $0.id == snapshot.windowID && $0.snapshot.ownerPID == snapshot.ownerPID
                        && $0.snapshot.windowTitle == snapshot.windowTitle && $0.snapshot.bounds.size == snapshot.bounds.size
                        && (owner == nil || owner?.processIdentifier == $0.resolvedPID)
                }
                let image = images[snapshot.windowID].map { NSImage(cgImage: $0, size: snapshot.bounds.size) }
                    ?? (sameRendering && canCapture ? cached?.image : nil)
                let ownerIsSystemHost = owner?.bundleIdentifier?.lowercased() == "com.apple.controlcenter"
                    || owner?.bundleIdentifier?.lowercased() == "com.apple.systemuiserver"
                let ownerIcon = image == nil ? ((ownerIsSystemHost ? nil : owner?.icon) ?? cached?.fallbackAppIcon) : nil
                let fallback = image == nil && ownerIcon == nil ? Self.resolveFallbackBadge(for: snapshot) : (nil, nil)
                let item = CapturedOverflowItem(
                    snapshot: snapshot,
                    image: image,
                    fallbackAppIcon: ownerIcon ?? fallback.0,
                    fallbackSymbolName: fallback.1,
                    resolvedAppName: cached?.resolvedAppName ?? (ownerIsSystemHost ? nil : owner?.localizedName),
                    resolvedPID: owner?.processIdentifier ?? cached?.resolvedPID,
                    axMenuBarItem: canResolve ? cached?.axMenuBarItem : nil
                )
                candidateEntries.append(CandidateEntry(
                    snapshot: snapshot,
                    owner: owner,
                    isControlCenterHost: isControlCenterHost,
                    item: item
                ))
                let hasExternalOwner = (owner != nil && owner?.processIdentifier != snapshot.ownerPID)
                    || (cached?.resolvedPID != nil && cached?.resolvedPID != snapshot.ownerPID)
                let hideProvisionally = MenuBarOverflowPlanner.isOrphanedControlCenterProxy(
                    snapshot,
                    isControlCenterHost: isControlCenterHost,
                    hasCapturedImage: image != nil,
                    canCaptureImages: canCapture,
                    hasResolvedExternalOwner: hasExternalOwner,
                    canResolveOwners: canResolve
                )
                if !hideProvisionally {
                    provisionalItems.append(item)
                }
            }
            self.capturedItems = provisionalItems
            // A hidden proxy may still resolve to a real app. Avoid briefly announcing an empty shelf.
            self.isLoading = provisionalItems.isEmpty && canResolve && !candidateEntries.isEmpty
            self.updatePanelContent()
            let resolved = await extras
            guard !Task.isCancelled, self.isShown else { return }
            var finalItems: [CapturedOverflowItem] = []
            finalItems.reserveCapacity(candidateEntries.count)
            var matchedAny = false
            for entry in candidateEntries {
                let copies = self.menuBarCopies(of: entry.snapshot, in: windows)
                let extra = Self.matchExtraItem(for: entry.snapshot, copies: copies, in: resolved, owner: entry.owner)
                let finalItem: CapturedOverflowItem
                let hasExternalOwner: Bool
                if let extra {
                    let extraApp = NSRunningApplication(processIdentifier: extra.pid)
                    let extraBundle = extraApp?.bundleIdentifier?.lowercased()
                    if MenuBarOverflowPlanner.isBuiltInSystemStatusItem(entry.snapshot, resolvedBundleID: extraBundle) {
                        continue
                    }
                    let extraIsSystemHost = extraBundle == "com.apple.controlcenter"
                        || extraBundle == "com.apple.systemuiserver"
                    hasExternalOwner = extra.pid != entry.snapshot.ownerPID
                    matchedAny = true
                    finalItem = CapturedOverflowItem(
                        snapshot: entry.item.snapshot,
                        image: entry.item.image,
                        fallbackAppIcon: entry.item.image == nil
                            ? ((!extraIsSystemHost ? extraApp?.icon : nil) ?? entry.item.fallbackAppIcon)
                            : nil,
                        fallbackSymbolName: entry.item.fallbackSymbolName,
                        resolvedAppName: extraIsSystemHost ? entry.item.resolvedAppName : extra.appName,
                        resolvedPID: extraIsSystemHost ? entry.item.resolvedPID : extra.pid,
                        axMenuBarItem: extra.axItem
                    )
                } else {
                    hasExternalOwner = entry.owner != nil && entry.owner?.processIdentifier != entry.snapshot.ownerPID
                    finalItem = entry.item
                }
                if MenuBarOverflowPlanner.isOrphanedControlCenterProxy(
                    entry.snapshot,
                    isControlCenterHost: entry.isControlCenterHost,
                    hasCapturedImage: finalItem.image != nil,
                    canCaptureImages: canCapture,
                    hasResolvedExternalOwner: hasExternalOwner,
                    canResolveOwners: canResolve
                ) {
                    continue
                }
                finalItems.append(finalItem)
            }
            let itemsChanged = self.isLoading || matchedAny || finalItems.map(\.id) != self.capturedItems.map(\.id)
            self.isLoading = false
            self.capturedItems = finalItems
            self.lastRawSnapshots = snapshots
            self.lastScan = .now
            self.lastScanScale = scale
            self.lastScanAppearance = appearance
            if itemsChanged { self.updatePanelContent() }
        }
    }
    /// Includes off-screen status-item windows because hidden menu extras still need discovery.
    /// This path deliberately uses optionAll, unlike interaction checks that care about visible windows.
    nonisolated static func statusWindowsForShelf() async -> [StatusBarWindowSnapshot] {
        scanRawStatusWindows()
    }
    /// Uses optionOnScreenOnly for geometry that must represent currently visible status items.
    nonisolated static func visibleStatusFrames(excludingWindowIDs: Set<CGWindowID> = []) -> [CGRect] {
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var frames: [CGRect] = []
        frames.reserveCapacity(16)
        for dict in rawList {
            guard let layer = dict[kCGWindowLayer as String] as? Int,
                  layer == MenuBarOverflowPlanner.statusWindowLayer,
                  let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            if !excludingWindowIDs.isEmpty,
               let wid = dict[kCGWindowNumber as String] as? UInt32,
               excludingWindowIDs.contains(wid) {
                continue
            }
            let alpha = (dict[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.01 else { continue }
            let windowTitle = (dict[kCGWindowName as String] as? String) ?? ""
            if MenuBarOverflowPlanner.isHideBarrierWindowTitle(windowTitle) { continue }
            frames.append(bounds)
        }
        return frames
    }
    /// Defaults to optionAll so off-screen menu extras remain discoverable. Use optionOnScreenOnly for visible geometry.
    nonisolated static func scanRawStatusWindows(windowID: CGWindowID? = nil, options: CGWindowListOption = .optionAll) -> [StatusBarWindowSnapshot] {
        let options: CGWindowListOption = windowID == nil ? options : .optionIncludingWindow
        guard let rawList = CGWindowListCopyWindowInfo(options, windowID ?? kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var results: [StatusBarWindowSnapshot] = []
        results.reserveCapacity(32)
        for dict in rawList {
            guard let layer = dict[kCGWindowLayer as String] as? Int,
                  layer == MenuBarOverflowPlanner.statusWindowLayer,
                  let wid = dict[kCGWindowNumber as String] as? UInt32,
                  let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            let ownerPID = (dict[kCGWindowOwnerPID as String] as? Int32) ?? 0
            let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
            let windowTitle = (dict[kCGWindowName as String] as? String) ?? ""
            let isOnscreen = (dict[kCGWindowIsOnscreen as String] as? Bool) ?? false
            results.append(
                StatusBarWindowSnapshot(
                    windowID: wid,
                    ownerPID: ownerPID,
                    ownerName: ownerName,
                    windowTitle: windowTitle,
                    bounds: bounds,
                    isOnscreen: isOnscreen,
                    layer: layer
                )
            )
        }
        return results
    }
    func scanOverflowSnapshots(on screen: NSScreen, windows: [StatusBarWindowSnapshot]) -> [StatusBarWindowSnapshot] {
        let displayQuartz = cocoaToQuartz(screen.frame)
        var excluded: [CGRect] = []
        if let mainFrame = statusItem?.button?.window?.frame, abs(mainFrame.maxY - screen.frame.maxY) <= 12 {
            excluded.append(cocoaToQuartz(mainFrame))
        }
        if let barrierFrame = barrierStatusItem?.button?.window?.frame, abs(barrierFrame.maxY - screen.frame.maxY) <= 12 {
            excluded.append(cocoaToQuartz(barrierFrame))
        }
        // On another display, Control Center may use our autosave name or bundle ID for a proxy.
        let ownNames = Set([statusItem?.autosaveName, barrierStatusItem?.autosaveName, Bundle.main.bundleIdentifier].compactMap { $0 })
        return MenuBarOverflowPlanner.selectOverflowWindows(
            from: windows,
            displayBounds: displayQuartz,
            rightSafeZoneWidth: state.prefs.menuBarOverflowRightZonePt,
            ownPID: getpid(),
            excludedRects: excluded
        ).filter { !ownNames.contains($0.windowTitle) && !MenuBarOverflowPlanner.isHideBarrierWindowTitle($0.windowTitle) }
    }
    /// Captures WindowServer window surfaces through SkyLight's CGS window-list image service.
    /// CGWindowList provides status-item metadata, while this API can capture known off-screen menu extras by window ID.
    enum SkyLightWindowCapture {
        private typealias SLWindowListCreateImageFromArrayFn = @convention(c) (
            CGRect,
            CFArray,
            UInt32
        ) -> Unmanaged<CGImage>?
        private nonisolated static let windowListCreateImageFromArray: SLWindowListCreateImageFromArrayFn? = {
            let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
            guard let handle = dlopen(path, RTLD_LAZY),
                  let symbol = dlsym(handle, "SLWindowListCreateImageFromArray") else {
                return nil
            }
            return unsafeBitCast(symbol, to: SLWindowListCreateImageFromArrayFn.self)
        }()
        nonisolated static var isAvailable: Bool {
            windowListCreateImageFromArray != nil
        }
        nonisolated static func captureWindows(
            _ windowIDs: [UInt32],
            bounds: CGRect,
            scale: CGFloat
        ) -> CGImage? {
            guard !windowIDs.isEmpty,
                  let fn = windowListCreateImageFromArray,
                  MenuBarOverflowPlanner.isValidOffscreenCaptureBounds(bounds, scale: scale) else {
                return nil
            }
            var rawPointers: [UnsafeRawPointer?] = windowIDs.map { UnsafeRawPointer(bitPattern: UInt($0)) }
            let windowArray: CFArray? = rawPointers.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return nil }
                return CFArrayCreate(nil, base, buffer.count, nil)
            }
            guard let windowArray else { return nil }
            let option = CGWindowImageOption.boundsIgnoreFraming.rawValue
            return fn(.null, windowArray, option)?.takeRetainedValue()
        }
    }
    nonisolated static func captureCGImages(
        for snapshots: [StatusBarWindowSnapshot],
        scale: CGFloat
    ) async -> [UInt32: CGImage] {
        guard !snapshots.isEmpty, !Task.isCancelled else { return [:] }
        var captured: [UInt32: CGImage] = [:]
        captured.reserveCapacity(snapshots.count)
        if SkyLightWindowCapture.isAvailable {
            let unionBounds = snapshots.reduce(CGRect.null) { $0.union($1.bounds) }
            if !unionBounds.isNull,
               let composite = SkyLightWindowCapture.captureWindows(
                   snapshots.map(\.windowID),
                   bounds: unionBounds,
                   scale: scale
               ),
               unionBounds.width > 0,
               unionBounds.height > 0 {
                let scaleX = CGFloat(composite.width) / unionBounds.width
                let scaleY = CGFloat(composite.height) / unionBounds.height
                let scaleConsistent = abs(scaleX - scaleY) <= 0.15
                    && (abs(scaleX - scale) <= 0.25 || abs(scaleX - 1.0) <= 0.15)
                if scaleConsistent {
                    for snap in snapshots {
                        if Task.isCancelled { break }
                        let rawX = Int(((snap.bounds.minX - unionBounds.minX) * scaleX).rounded(.down))
                        let rawY = Int(((snap.bounds.minY - unionBounds.minY) * scaleY).rounded(.down))
                        let rawW = Int((snap.bounds.width * scaleX).rounded())
                        let rawH = Int((snap.bounds.height * scaleY).rounded())
                        let cropX = max(0, min(composite.width, rawX))
                        let cropY = max(0, min(composite.height, rawY))
                        let cropW = min(max(0, rawW), composite.width - cropX)
                        let cropH = min(max(0, rawH), composite.height - cropY)
                        guard cropW > 0, cropH > 0,
                              let cropped = composite.cropping(
                                  to: CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
                              ),
                              Self.hasVisiblePixels(cropped) else {
                            continue
                        }
                        captured[snap.windowID] = cropped
                    }
                }
            }
            for snap in snapshots where captured[snap.windowID] == nil {
                if Task.isCancelled { break }
                if let cg = SkyLightWindowCapture.captureWindows([snap.windowID], bounds: snap.bounds, scale: scale),
                   Self.hasVisiblePixels(cg) {
                    captured[snap.windowID] = cg
                }
            }
            return captured
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard !Task.isCancelled else { return [:] }
            var scByID: [UInt32: SCWindow] = [:]
            scByID.reserveCapacity(content.windows.count)
            for win in content.windows {
                scByID[win.windowID] = win
            }
            for snap in snapshots where snap.isOnscreen {
                if Task.isCancelled { break }
                guard let scWin = scByID[snap.windowID], scWin.owningApplication?.processID == snap.ownerPID,
                      MenuBarOverflowPlanner.isValidOffscreenCaptureBounds(snap.bounds, scale: scale) else { continue }
                let logicalSize = snap.bounds.size
                let pxW = max(1, Int((logicalSize.width * scale).rounded()))
                let pxH = max(1, Int((logicalSize.height * scale).rounded()))
                let filter = SCContentFilter(desktopIndependentWindow: scWin)
                let cfg = SCStreamConfiguration()
                cfg.width = pxW
                cfg.height = pxH
                cfg.scalesToFit = true
                cfg.showsCursor = false
                cfg.backgroundColor = .clear
                if let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg),
                   Self.hasVisiblePixels(cg) {
                    captured[snap.windowID] = cg
                }
            }
            return captured
        } catch {
            return captured
        }
    }
    nonisolated static func hasVisiblePixels(_ cgImage: CGImage) -> Bool {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return false }
        let sampleW = min(w, 24)
        let sampleH = min(h, 24)
        var buffer = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: &buffer,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return true
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
        for idx in stride(from: 3, to: buffer.count, by: 4) {
            if buffer[idx] > 18 {
                return true
            }
        }
        return false
    }
    static func resolveFallbackBadge(for snap: StatusBarWindowSnapshot) -> (NSImage?, String?) {
        let lowerOwner = snap.ownerName.lowercased()
        let lowerTitle = snap.windowTitle.lowercased()
        let isSystemHost = NSRunningApplication(processIdentifier: snap.ownerPID)?.bundleIdentifier == "com.apple.controlcenter"
            || lowerOwner.contains("controlcenter")
            || lowerOwner.contains("control center")
            || lowerOwner.contains("systemuiserver")
            || lowerOwner.contains("windowserver")
        if !isSystemHost, let running = NSRunningApplication(processIdentifier: snap.ownerPID), let icon = running.icon {
            return (icon, nil)
        }
        if lowerTitle.contains("wifi") || lowerTitle.contains("wi-fi") { return (nil, "wifi") }
        if lowerTitle.contains("bluetooth") { return (nil, "dot.radiowaves.left.and.right") }
        if lowerTitle.contains("battery") { return (nil, "battery.100percent") }
        if lowerTitle.contains("sound") || lowerTitle.contains("audio") { return (nil, "speaker.wave.2.fill") }
        if lowerTitle.contains("focus") || lowerTitle.contains("dnd") { return (nil, "moon.fill") }
        if lowerTitle.contains("clock") { return (nil, "clock") }
        if lowerTitle.contains("display") || lowerTitle.contains("screen") { return (nil, "display") }
        if lowerTitle.contains("spotlight") { return (nil, "magnifyingglass") }
        if lowerTitle.contains("siri") { return (nil, "sparkles") }
        if lowerTitle.contains("nowplaying") { return (nil, "play.circle") }
        if lowerTitle.contains("timemachine") { return (nil, "clock.arrow.circlepath") }
        if lowerTitle.contains("input") || lowerTitle.contains("keyboard") { return (nil, "keyboard") }
        return (nil, nil)
    }
    struct ResolvedExtraItem {
        let pid: pid_t
        let appName: String
        let frame: CGRect?
        let axItem: AXUIElement
    }
    nonisolated static func discoverExtras(enabled: Bool) async -> sending [ResolvedExtraItem] {
        guard enabled, !Task.isCancelled else { return [] }
        return await discoverExtras(in: NSWorkspace.shared.runningApplications, parallelism: 4)
    }
    nonisolated static func discoverExtras(in apps: [NSRunningApplication], parallelism: Int) async -> sending [ResolvedExtraItem] {
        guard !Task.isCancelled else { return [] }
        guard parallelism > 1, apps.count >= 8 else { return resolveExtraMenuBarItems(in: apps) }
        let middle = apps.count / 2
        async let first = discoverExtras(in: Array(apps[..<middle]), parallelism: parallelism / 2)
        let last = await discoverExtras(in: Array(apps[middle...]), parallelism: parallelism / 2)
        return await first + last
    }
    nonisolated static func resolveExtraMenuBarItems(in apps: [NSRunningApplication]) -> sending [ResolvedExtraItem] {
        AXElementHelpers.ensureSystemWideTimeout()
        let ownPID = getpid()
        var results: [ResolvedExtraItem] = []
        results.reserveCapacity(16)
        for app in apps {
            if Task.isCancelled { break }
            let pid = app.processIdentifier
            guard pid > 0, pid != ownPID else { continue }
            let bid = app.bundleIdentifier ?? ""
            let appEl = AXUIElementCreateApplication(pid)
            AXElementHelpers.stampTimeout(appEl, 0.04)
            guard let menuBar = AXElementHelpers.element(appEl, kAXExtrasMenuBarAttribute, timeout: 0.04) else { continue }
            AXElementHelpers.stampTimeout(menuBar, 0.04)
            let children = axChildren(menuBar, timeout: 0.04)
            guard !children.isEmpty else { continue }
            let appName = app.localizedName ?? bid
            let isControlCenter = bid.lowercased() == "com.apple.controlcenter"
            for child in children {
                if Task.isCancelled { return [] }
                AXElementHelpers.stampTimeout(child, 0.04)
                guard AXElementHelpers.string(child, kAXRoleAttribute, timeout: 0.04) != kAXPopoverRole as String else {
                    continue
                }
                if isControlCenter {
                    let axID = AXElementHelpers.string(child, kAXIdentifierAttribute, timeout: 0.04)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let axDesc = AXElementHelpers.string(child, kAXDescriptionAttribute, timeout: 0.04)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let axTitle = AXElementHelpers.string(child, kAXTitleAttribute, timeout: 0.04)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if (axID.isEmpty && axDesc.isEmpty && axTitle.isEmpty)
                        || axID.lowercased().hasPrefix("com.apple.menuextra.") {
                        continue
                    }
                }
                let resolvedName = isControlCenter
                    ? (AXElementHelpers.string(child, kAXDescriptionAttribute, timeout: 0.04) ?? appName)
                    : appName
                results.append(
                    ResolvedExtraItem(
                        pid: pid,
                        appName: resolvedName,
                        frame: AXElementHelpers.frame(of: child, timeout: 0.04),
                        axItem: child
                    )
                )
            }
        }
        return results
    }
    static func matchExtraItem(
        for snap: StatusBarWindowSnapshot,
        copies: [StatusBarWindowSnapshot],
        in extras: [ResolvedExtraItem],
        owner: NSRunningApplication?
    ) -> ResolvedExtraItem? {
        let host = NSRunningApplication(processIdentifier: snap.ownerPID)?.bundleIdentifier
        let isProxy = host == "com.apple.controlcenter" || host == "com.apple.systemuiserver"
        if let owner {
            let owned = extras.filter { $0.pid == owner.processIdentifier }
            if owned.count == 1 { return owned.first }
            let matches = owned.filter { extra in
                guard let frame = extra.frame else { return false }
                return ([snap] + copies).contains {
                    MenuBarOverflowPlanner.matchesAccessibilityFrame(frame, windowFrame: $0.bounds)
                }
            }
            return matches.count == 1 ? matches.first : nil
        }
        let matches = extras.filter {
            guard let frame = $0.frame else { return false }
            return ([snap] + copies).contains { MenuBarOverflowPlanner.matchesAccessibilityFrame(frame, windowFrame: $0.bounds) }
        }
        let owners = matches.filter { $0.pid == snap.ownerPID }
        guard isProxy else { return owners.count == 1 ? owners.first : nil }
        let apps = matches.filter { $0.pid != snap.ownerPID }
        if apps.count == 1 { return apps.first }
        return apps.isEmpty && owners.count == 1 ? owners.first : nil
    }
    func menuBarCopies(
        of item: StatusBarWindowSnapshot,
        in windows: [StatusBarWindowSnapshot]
    ) -> [StatusBarWindowSnapshot] {
        guard let bundleID = Bundle.main.bundleIdentifier,
              NSRunningApplication(processIdentifier: item.ownerPID)?.bundleIdentifier == "com.apple.controlcenter"
        else { return [] }
        for status in [barrierStatusItem, statusItem] {
            guard let name = status?.autosaveName,
                  let own = windows.first(where: {
                      $0.ownerPID == item.ownerPID && $0.windowTitle == name
                          && abs($0.bounds.minY - item.bounds.minY) <= 4
                  }) else { continue }
            if status === barrierStatusItem && item.bounds.maxX > own.bounds.minX { continue }
            let related = windows.filter {
                $0.windowTitle == bundleID && abs($0.bounds.width - own.bounds.width) <= 3
            }
            let copies = MenuBarOverflowPlanner.menuBarCopies(
                of: item, relativeTo: own, otherAnchors: related, windows: windows
            )
            if !copies.isEmpty { return copies }
        }
        return []
    }
    static func applicationIdentified(by copies: [StatusBarWindowSnapshot]) -> NSRunningApplication? {
        let identifiers = Set(copies.map(\.windowTitle).filter { $0.contains(".") })
        guard identifiers.count == 1, let identifier = identifiers.first else { return nil }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        guard apps.count == 1, let app = apps.first, app.processIdentifier != getpid() else { return nil }
        return app
    }
    nonisolated static func axRect(of element: AXUIElement) -> CGRect? {
        AXElementHelpers.frame(of: element)
    }
    nonisolated static func axString(_ element: AXUIElement, _ attr: String) -> String? {
        AXElementHelpers.string(element, attr)
    }
    nonisolated static func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        AXElementHelpers.element(element, attribute)
    }
    nonisolated static func axChildren(_ element: AXUIElement) -> [AXUIElement] {
        axChildren(element, timeout: AXElementHelpers.defaultElementTimeout)
    }
    nonisolated static func axChildren(_ element: AXUIElement, timeout: Float) -> [AXUIElement] {
        AXElementHelpers.children(of: element, timeout: timeout, fallbackOnFailure: true) ?? []
    }
}

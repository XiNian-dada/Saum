import AppKit
import ApplicationServices
import Darwin
import Foundation
import os
@preconcurrency import ScreenCaptureKit
import SQLite3
import SaumCore
/// Architecture: Presents one event-driven notification monitor over AX banners and the optional usernoted database.
/// Geometry invariant: Banner crops use the captured window frame and never alter notification card layout.
/// Lifecycle invariant: Every observer, task, icon request, and capture is invalidated by stop or generation change.
/// Troubleshooting: Check mode, access status, observer PID, and icon generation before investigating card rendering.
/// Event-driven macOS notification observer powering Notch Island notification responses.
/// Supports two opt-in system backends (plus `.saumOnly` / `.off` with zero overhead):
/// - Scheme A (`.accessibilityBanner`): `AXObserver` attached to `NotificationCenter` (`com.apple.notificationcenterui`),
///   zero polling, millisecond latency, optional banner-icon crop for iPhone mirrored apps, and native AX click forwarding.
/// - Scheme B (`.notificationDatabase`): Kernel `DispatchSource` watching `usernoted` `db2` WAL writes with read-only
///   `sqlite3` queries (requires Full Disk Access), capturing even notifications whose native banners are disabled.
@MainActor
final class NotchNotificationMonitor {
    var onNotificationReceived: ((NotchNotificationItem, NSImage?, AXUIElement?) -> Void)?
    var onIconUpdated: ((_ notificationID: String, _ icon: NSImage) -> Void)?
    var onAccessStatusChanged: ((_ axGranted: Bool?, _ dbGranted: Bool) -> Void)?
    var onAXSubscriptionChanged: ((Bool) -> Void)?
    private(set) var mode: NotchNotificationMode = .off
    var hasAccessibilityAccess: Bool?
    var hasNotificationDBAccess = false

    // MARK: Scheme A (AXObserver) state
    var axObserver: AXObserver?
    var axAppElement: AXUIElement?
    var watchedNCPID: pid_t = 0
    var workspaceLaunchObserver: NSObjectProtocol?
    var axDebounceTask: Task<Void, Never>?
    var axPendingRescan = false
    var axPendingElement: AXUIElement?
    var seenBannerUUIDs: [String: Date] = [:]
    var axGeneration = 0
    var iconCaptureTask: Task<Void, Never>?
    var activeIconCaptureIdentity: String?
    var activeIconCaptureGeneration: Int?
    var pendingIconCaptures: [IconCaptureRequest] = []
    static let maxPendingIconCaptures = 4
    struct IconCaptureRequest {
        let identity: String
        let itemID: String
        let iconKey: String
        let bannerElement: AXUIElement
        let ncPID: pid_t
        let generation: Int
        let fallbackFrame: CGRect?
    }

    static let maxLocalizedAppCacheEntries = 128
    var localizedAppCache = LRUCache<String, LocalizedAppInfo>(capacity: NotchNotificationMonitor.maxLocalizedAppCacheEntries)

    struct LocalizedAppInfo: Sendable {
        let url: URL?
        let name: String?
    }
    // MARK: Scheme B (usernoted WAL DispatchSource) state
    let dbReader = DBReader()
    var dbDirSource: DispatchSourceFileSystemObject?
    var dbFileSource: DispatchSourceFileSystemObject?
    var dbWalSource: DispatchSourceFileSystemObject?
    var dbInitTask: Task<Void, Never>?
    var dbWatchTask: Task<Void, Never>?
    var dbReadTask: Task<Void, Never>?
    var dbPendingRescan = false
    var dbHighWaterRecID: Int64?
    var resolvedDBPath: String?
    var dbGeneration: UInt64 { dbReader.generation.withLock { $0 } }

    // Bounded icon cache (max 24 small 32x32pt icons, cleared on stop/idle).
    var iconLoadGeneration: UInt64 = 0
    var iconCache = LRUCache<String, NSImage>(capacity: NotchNotificationMonitor.maxCachedIcons)
    var notificationIconLoader: NotificationIconLoader?
    var pendingNotificationIcons: [String: NotificationIconRequest] = [:]
    static let maxCachedIcons = 24
    static let maxPendingNotificationIconIDs = 12
    struct NotificationIconRequest {
        let task: Task<Void, Never>
        var notificationIDs: [String]
    }

    // MARK: - Lifecycle & Mode Switching

    /// The selected backend owns delivery. Database access failure stays visible in its access status.
    /// Within AX mode, explicit banner nodes win over legacy small-window candidates, and an open
    /// notification sidebar suppresses that window so desktop widgets and history never become banners.
    func setMode(_ newMode: NotchNotificationMode) {
        if mode != newMode {
            stop()
            mode = newMode
        }
        switch mode {
        case .accessibilityBanner:
            let granted = AXIsProcessTrusted()
            updateAccessStatus(ax: granted, db: false)
            if granted && axObserver == nil {
                startAXBackend()
            } else if !granted && (axObserver != nil || workspaceLaunchObserver != nil) {
                stopAXBackend()
            }
        case .notificationDatabase:
            refreshDBBackend()
        case .off, .saumOnly:
            break
        }
    }

    isolated deinit {
        onAXSubscriptionChanged = nil
        onAccessStatusChanged = nil
        stop()
    }

    func stop() {
        mode = .off
        stopAXBackend()
        stopDBBackend()
        updateAccessStatus(ax: nil, db: false)
        iconCache.removeAll(keepingCapacity: false)
    }

    func trimIdleCaches() {
        iconCache.removeAll(keepingCapacity: false)
        localizedAppCache.removeAll(keepingCapacity: false)
        if !seenBannerUUIDs.isEmpty {
            let now = Date()
            seenBannerUUIDs = seenBannerUUIDs.filter { now.timeIntervalSince($0.value) < 120 }
            if seenBannerUUIDs.isEmpty {
                seenBannerUUIDs.removeAll(keepingCapacity: false)
            }
        }
    }

    func updateAccessStatus(ax: Bool?, db: Bool) {
        guard hasAccessibilityAccess != ax || hasNotificationDBAccess != db else { return }
        hasAccessibilityAccess = ax
        hasNotificationDBAccess = db
        onAccessStatusChanged?(ax, db)
    }
    /// Activates the source application or forwards a native press to the live macOS banner (including iPhone Mirroring).
    static func activateNotification(_ item: NotchNotificationItem, axBanner: AXUIElement?) {
        if let banner = axBanner, AXIsProcessTrusted() {
            let err = AXUIElementPerformAction(banner, kAXPressAction as CFString)
            if err == .success {
                return
            }
        }
        if let bid = item.bundleIdentifier, !bid.isEmpty,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
            return
        }
        let targetName = item.appName.lowercased()
        if !targetName.isEmpty,
           let running = NSWorkspace.shared.runningApplications.first(where: { app in
               (app.localizedName?.lowercased() == targetName)
                   || (app.bundleIdentifier?.lowercased().hasSuffix(".\(targetName)") == true)
           }) {
            running.activate(options: [])
        }
    }
    // MARK: - Scheme A: Accessibility AXObserver on NotificationCenter

    func startAXBackend() {
        stopAXBackend()
        let generation = axGeneration

        workspaceLaunchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.apple.notificationcenterui" else {
                return
            }
            MainActor.assumeIsolated {
                guard let self, self.axGeneration == generation else { return }
                self.attachAXObserver(toPID: app.processIdentifier)
            }
        }

        if let ncApp = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == "com.apple.notificationcenterui"
        }) {
            attachAXObserver(toPID: ncApp.processIdentifier)
        }
    }

    func attachAXObserver(toPID pid: pid_t) {
        onAXSubscriptionChanged?(false)
        if let oldObserver = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(oldObserver), .commonModes)
            axObserver = nil
        }
        axAppElement = nil
        watchedNCPID = 0

        guard pid > 0, AXIsProcessTrusted() else { return }

        let callback: AXObserverCallback = { observer, element, notification, refcon in
            guard let refcon else { return }
            let monitor = Unmanaged<NotchNotificationMonitor>.fromOpaque(refcon).takeUnretainedValue()
            let notifName = notification as String
            let capturedElement = element
            MainActor.assumeIsolated {
                guard monitor.axObserver === observer else { return }
                monitor.handleAXEvent(element: capturedElement, notification: notifName)
            }
        }

        var observer: AXObserver?
        let createErr = AXObserverCreate(pid, callback, &observer)
        guard createErr == .success, let observer else { return }

        let appEl = AXUIElementCreateApplication(pid)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let names = [kAXWindowCreatedNotification, kAXCreatedNotification, kAXLayoutChangedNotification]
        let registered = names.map { AXObserverAddNotification(observer, appEl, $0 as CFString, selfPtr) }
            .contains { $0 == .success || $0 == .notificationAlreadyRegistered }
        guard registered else { return }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        axObserver = observer
        axAppElement = appEl
        watchedNCPID = pid
        onAXSubscriptionChanged?(true)
    }
    func stopAXBackend() {
        axGeneration &+= 1
        onAXSubscriptionChanged?(false)
        axDebounceTask?.cancel()
        axDebounceTask = nil
        iconCaptureTask?.cancel()
        iconCaptureTask = nil
        activeIconCaptureIdentity = nil
        activeIconCaptureGeneration = nil
        pendingIconCaptures.removeAll(keepingCapacity: false)
        axPendingRescan = false
        axPendingElement = nil
        seenBannerUUIDs.removeAll(keepingCapacity: false)
        if let obs = workspaceLaunchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceLaunchObserver = nil
        }
        if let observer = axObserver {
            if let appEl = axAppElement {
                for name in [kAXWindowCreatedNotification, kAXCreatedNotification, kAXLayoutChangedNotification] {
                    _ = AXObserverRemoveNotification(observer, appEl, name as CFString)
                }
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            axObserver = nil
        }
        axAppElement = nil
        watchedNCPID = 0
    }
    func handleAXEvent(element: AXUIElement, notification: String) {
        guard mode == .accessibilityBanner else { return }
        let isImmediateCreate = (notification == (kAXWindowCreatedNotification as String))
            || (notification == (kAXCreatedNotification as String))

        // Non-starving leading-edge coalescer: during macOS 26 slide-in `AXLayoutChanged` bursts,
        // never cancel the in-flight scan timer (which previously starved display by 1–2s).
        if axDebounceTask != nil {
            axPendingRescan = true
            if isImmediateCreate || axPendingElement == nil {
                axPendingElement = element
            } else if let pending = axPendingElement, !CFEqual(pending, element),
                      Self.isBannerSubrole(AXElementHelpers.string(element, kAXSubroleAttribute)) {
                axPendingElement = element
            }
            return
        }

        scheduleAXScan(element: element, delayMs: isImmediateCreate ? 25 : 40)
    }
    func scheduleAXScan(element: AXUIElement, delayMs: Int) {
        axDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, self.mode == .accessibilityBanner else { return }
            self.inspectAXBannerCandidate(element)
            self.axDebounceTask = nil

            if self.axPendingRescan {
                self.axPendingRescan = false
                let nextEl = self.axPendingElement ?? element
                self.axPendingElement = nil
                self.scheduleAXScan(element: nextEl, delayMs: 60)
            }
        }
    }

    private static func isBannerSubrole(_ subrole: String?) -> Bool {
        subrole == "AXNotificationCenterBanner" || subrole == "AXNotificationCenterAlert"
    }

    func inspectAXBannerCandidate(_ element: AXUIElement) {
        guard AXIsProcessTrusted() else { return }

        // Resolve candidate NotificationCenter windows:
        // On macOS 15/26, NotificationCenter renders banners inside a full-screen `AXWindow/AXSystemDialog`
        // (e.g. 1728x1117), while desktop widgets live in `AXWindow/AXUnknown`.
        var windowsToCheck: [AXUIElement] = []
        let subrole = AXElementHelpers.string(element, kAXSubroleAttribute)
        if Self.isBannerSubrole(subrole) {
            emitParsedBanner((element, AXElementHelpers.string(element, kAXIdentifierAttribute), subrole))
            return
        }
        let isWindow = AXElementHelpers.string(element, kAXRoleAttribute) == (kAXWindowRole as String)
        if isWindow {
            windowsToCheck.append(element)
        }

        if let appEl = axAppElement {
            for window in Self.axElements(appEl, kAXWindowsAttribute).prefix(8) {
                guard !windowsToCheck.contains(where: { CFEqual($0, window) }) else { continue }
                windowsToCheck.append(window)
            }
        }

        var bannerNodes: [AXBannerCandidate] = []
        for window in windowsToCheck {
            let isEventWindow = isWindow && CFEqual(element, window)
            let windowSubrole = isEventWindow ? subrole : AXElementHelpers.string(window, kAXSubroleAttribute)
            let standalone = Self.isStandaloneBannerWindow(window)
            guard isEventWindow || standalone || windowSubrole == (kAXSystemDialogSubrole as String)
                || Self.isBannerSubrole(windowSubrole) else { continue }
            let scan = Self.scanAXWindow(window, subrole: windowSubrole)
            if scan.isSidebarOpen || (standalone && scan.containsDesktopWidget) { continue }
            if !scan.bannerNodes.isEmpty {
                bannerNodes.append(contentsOf: scan.bannerNodes)
            } else if standalone {
                // Legacy macOS 14 standalone small banner window fallback.
                bannerNodes.append((window, scan.windowIdentifier, windowSubrole))
            }
        }

        for candidate in bannerNodes {
            emitParsedBanner(candidate)
        }
    }

    private func emitParsedBanner(_ candidate: AXBannerCandidate) {
        let now = Date()
        let bannerEl = candidate.element
        let bannerID = candidate.identifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let bannerID, !bannerID.isEmpty, let seenAt = seenBannerUUIDs[bannerID],
           now.timeIntervalSince(seenAt) < 120 { return }

        let extracted = Self.extractAXBanner(from: candidate)
        guard let item = NotificationCenterAXParser.parse(extracted, now: now) else { return }
        // An incomplete slide-in can be retried on the next layout notification.
        if !seenBannerUUIDs.isEmpty {
            seenBannerUUIDs = seenBannerUUIDs.filter { now.timeIntervalSince($0.value) < 120 }
        }
        if let bannerID, !bannerID.isEmpty { seenBannerUUIDs[bannerID] = now }

        let iconKey = Self.iconCacheKey(bundleIdentifier: item.bundleIdentifier, appName: item.appName)
        let localIcon = iconCache.get(iconKey)
        onNotificationReceived?(item, localIcon, bannerEl)
        if localIcon == nil {
            let fallbackName = item.title == item.appName ? nil : item.title
            loadNotificationIcon(for: item, key: iconKey, knownURL: nil, fallbackAppName: fallbackName)
        }

        // Capture is serialized and the latest pending banner replaces older requests.
        if localIcon == nil && CGPreflightScreenCaptureAccess() {
            let identity = bannerID.flatMap { $0.isEmpty ? nil : $0 } ?? item.id
            let request = IconCaptureRequest(
                identity: identity,
                itemID: item.id,
                iconKey: iconKey,
                bannerElement: bannerEl,
                ncPID: watchedNCPID,
                generation: axGeneration,
                fallbackFrame: AXElementHelpers.frame(of: bannerEl)
            )
            scheduleIconCapture(request)
        }
    }

    private func scheduleIconCapture(_ request: IconCaptureRequest) {
        guard request.generation == axGeneration else { return }
        if (activeIconCaptureIdentity == request.identity
            && activeIconCaptureGeneration == request.generation)
            || pendingIconCaptures.contains(where: { $0.identity == request.identity }) {
            return
        }
        guard activeIconCaptureIdentity == nil else {
            if pendingIconCaptures.count >= Self.maxPendingIconCaptures {
                pendingIconCaptures.removeFirst()
            }
            pendingIconCaptures.append(request)
            return
        }
        startIconCapture(request)
    }

    private func startIconCapture(_ request: IconCaptureRequest) {
        activeIconCaptureIdentity = request.identity
        activeIconCaptureGeneration = request.generation
        iconCaptureTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self,
                  self.axGeneration == request.generation else {
                self?.finishIconCapture(request)
                return
            }
            guard self.iconCache.get(request.iconKey) == nil else {
                self.finishIconCapture(request)
                return
            }
            let frame = AXElementHelpers.frame(of: request.bannerElement) ?? request.fallbackFrame
            if let frame,
               let image = await Self.captureBannerIcon(ncPID: request.ncPID, expectedFrame: frame),
               !Task.isCancelled,
               self.axGeneration == request.generation {
                self.cacheIcon(image, forKey: request.iconKey)
                self.onIconUpdated?(request.itemID, image)
            }
            self.finishIconCapture(request)
        }
    }

    private func finishIconCapture(_ request: IconCaptureRequest) {
        guard activeIconCaptureIdentity == request.identity, activeIconCaptureGeneration == request.generation else { return }
        iconCaptureTask = nil
        activeIconCaptureIdentity = nil
        activeIconCaptureGeneration = nil
        while !pendingIconCaptures.isEmpty {
            let next = pendingIconCaptures.removeFirst()
            if next.generation == axGeneration {
                startIconCapture(next)
                return
            }
        }
    }

    private typealias AXBannerCandidate = (element: AXUIElement, identifier: String?, subrole: String?)

    private struct AXWindowScan {
        var windowIdentifier: String?
        var bannerNodes: [AXBannerCandidate] = []
        var containsDesktopWidget = false
        var isSidebarOpen = false
    }

    /// Reads each node's identifier, subrole, frame and child list at most once per window scan.
    private static func scanAXWindow(_ window: AXUIElement, subrole windowSubrole: String?) -> AXWindowScan {
        var result = AXWindowScan()
        walkAXTree(window, maxDepth: 7, maxNodes: 80) { node, depth in
            guard !result.isSidebarOpen else { return false }
            let identifier = AXElementHelpers.string(node, kAXIdentifierAttribute)
            if depth == 0 { result.windowIdentifier = identifier }
            if identifier?.hasPrefix("widget-local:") == true {
                result.containsDesktopWidget = true
            }
            if identifier == "widgets-overlay-view",
               let frame = AXElementHelpers.frame(of: node), frame.width > 80, frame.height > 80 {
                result.isSidebarOpen = true
                return false
            }
            let subrole = depth == 0 ? windowSubrole : AXElementHelpers.string(node, kAXSubroleAttribute)
            if isBannerSubrole(subrole) {
                result.bannerNodes.append((node, identifier, subrole))
                return false
            }
            return identifier != "widgets-overlay-view" && identifier?.hasPrefix("widget-local:") != true
                && !result.isSidebarOpen
        }
        return result
    }

    private static func extractAXBanner(from candidate: AXBannerCandidate) -> NotificationCenterAXParser.ExtractedBanner {
        var texts: [String] = []
        var descriptions: [String] = []
        var appHint: String?
        let (root, bannerID, subrole) = candidate
        let bannerDesc = AXElementHelpers.string(root, kAXDescriptionAttribute)
        var explicitTitle: String?
        var explicitSubtitle: String?
        var explicitBody: String?

        walkAXTree(root, maxDepth: 7, maxNodes: 64) { node, depth in
            let role = AXElementHelpers.string(node, kAXRoleAttribute)
            let desc = depth == 0 ? bannerDesc : AXElementHelpers.string(node, kAXDescriptionAttribute)
            if let desc, !desc.isEmpty {
                descriptions.append(desc)
                if role == (kAXImageRole as String), appHint == nil { appHint = desc }
            }

            if role == (kAXStaticTextRole as String) {
                let text = AXElementHelpers.string(node, kAXValueAttribute) ?? AXElementHelpers.string(node, kAXTitleAttribute)
                if let text, !text.isEmpty {
                    texts.append(text)
                    let ident = depth == 0 ? bannerID : AXElementHelpers.string(node, kAXIdentifierAttribute)
                    switch ident {
                    case "title": if explicitTitle == nil { explicitTitle = text }
                    case "subtitle": if explicitSubtitle == nil { explicitSubtitle = text }
                    case "body": if explicitBody == nil { explicitBody = text }
                    default: break
                    }
                }
            } else if role == (kAXGroupRole as String) || role == (kAXWindowRole as String),
                      let title = AXElementHelpers.string(node, kAXTitleAttribute),
                      !title.isEmpty, title != "Notification Center", title != "通知中心", appHint == nil {
                appHint = title
            }
            return true
        }
        return NotificationCenterAXParser.ExtractedBanner(
            texts: texts,
            axDescriptions: descriptions,
            windowSubrole: subrole,
            appHint: appHint,
            identifier: bannerID,
            explicitTitle: explicitTitle,
            explicitSubtitle: explicitSubtitle,
            explicitBody: explicitBody,
            bannerDescription: bannerDesc
        )
    }

    /// Bounds each accessibility traversal and lets a visitor prune irrelevant subtrees.
    private static func walkAXTree(
        _ root: AXUIElement, maxDepth: Int, maxNodes: Int,
        visit: (AXUIElement, Int) -> Bool
    ) {
        var visited = 0
        func walk(_ node: AXUIElement, depth: Int) {
            guard depth <= maxDepth, visited < maxNodes else { return }
            visited += 1
            guard visit(node, depth) else { return }
            for child in axElements(node, kAXChildrenAttribute) {
                if visited >= maxNodes { break }
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
    }

    private static func axElements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func isStandaloneBannerWindow(_ window: AXUIElement) -> Bool {
        guard let frame = AXElementHelpers.frame(of: window) else { return false }
        return (200...520).contains(frame.width) && (42...260).contains(frame.height)
    }

    /// Captures a single tiny icon crop from the left side of a live `NotificationCenter` banner
    /// (supports both macOS 14 standalone banner windows and macOS 15/26 full-screen overlay windows).
    nonisolated static func captureBannerIcon(ncPID: pid_t, expectedFrame: CGRect) async -> NSImage? {
        guard ncPID > 0, expectedFrame.width >= 100, expectedFrame.height >= 30 else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let bannerCenter = CGPoint(x: expectedFrame.midX, y: expectedFrame.midY)
            guard let target = content.windows.first(where: { win in
                guard win.owningApplication?.processID == ncPID else { return false }
                let exactMatch = abs(win.frame.width - expectedFrame.width) < 40
                    && abs(win.frame.height - expectedFrame.height) < 40
                let fullOverlayMatch = win.frame.width >= 800
                    && win.frame.height >= 500
                    && win.frame.contains(bannerCenter)
                return exactMatch || fullOverlayMatch
            }) else {
                return nil
            }
            let scale: CGFloat = 2.0
            let fullW = max(1, Int((target.frame.width * scale).rounded()))
            let fullH = max(1, Int((target.frame.height * scale).rounded()))
            let filter = SCContentFilter(desktopIndependentWindow: target)
            let cfg = SCStreamConfiguration()
            cfg.width = fullW
            cfg.height = fullH
            cfg.scalesToFit = true
            cfg.showsCursor = false
            cfg.backgroundColor = .clear

            let fullImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            // Compute actual pixel scale dynamically from the captured bitmap vs window frame geometry.
            let scaleX = target.frame.width > 0 ? CGFloat(fullImage.width) / target.frame.width : scale
            let scaleY = target.frame.height > 0 ? CGFloat(fullImage.height) / target.frame.height : scale
            let relMinX = max(0, expectedFrame.minX - target.frame.minX)
            let relMinY = max(0, expectedFrame.minY - target.frame.minY)
            // macOS 15/26 notification banner app icon sits at ~12pt left inset, ~38pt square, vertically centered.
            let iconPt: CGFloat = min(38, max(24, expectedFrame.height - 16))
            let iconW = min(Int((iconPt * scaleX).rounded()), fullImage.width)
            let iconH = min(Int((iconPt * scaleY).rounded()), fullImage.height)
            let cropX = min(max(0, Int(((relMinX + 12) * scaleX).rounded())), max(0, fullImage.width - iconW))
            let cropY = min(max(0, Int(((relMinY + (expectedFrame.height - iconPt) * 0.5) * scaleY).rounded())), max(0, fullImage.height - iconH))
            let cropRect = CGRect(x: cropX, y: cropY, width: iconW, height: iconH)
            // A subimage retains its parent. Cache only pixels drawn into an icon-sized bitmap.
            guard let cropped = fullImage.cropping(to: cropRect),
                  let bitmap = CGContext(
                      data: nil, width: cropped.width, height: cropped.height,
                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return nil }
            bitmap.setBlendMode(.copy)
            bitmap.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
            guard let icon = bitmap.makeImage() else { return nil }
            return NSImage(cgImage: icon, size: NSSize(width: 32, height: 32))
        } catch {
            return nil
        }
    }

}

import AppKit
import ApplicationServices
import Darwin
import Foundation
import os
@preconcurrency import ScreenCaptureKit
import SQLite3
import SaumCore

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

    // MARK: Scheme B (usernoted WAL DispatchSource) state
    let dbReader = DBReader()
    var dbDirSource: DispatchSourceFileSystemObject?
    var dbFileSource: DispatchSourceFileSystemObject?
    var dbWalSource: DispatchSourceFileSystemObject?
    var dbInitTask: Task<Void, Never>?
    var dbReadTask: Task<Void, Never>?
    var dbPendingRescan = false
    var dbHighWaterRecID: Int64?
    var resolvedDBPath: String?
    var dbGeneration: UInt64 { dbReader.generation.withLock { $0 } }

    // Bounded icon cache (max 24 small 32x32pt icons; cleared on stop/idle).
    var iconCache: [String: NSImage] = [:]
    var iconCacheOrder: [String] = []
    var iconLookup = LocalAppIconLookup()
    var notificationIconLoader: NotificationIconLoader?
    var pendingNotificationIcons: [String: NotificationIconRequest] = [:]
    static let maxCachedIcons = 24
    static let maxPendingNotificationIconIDs = 12

    struct NotificationIconRequest {
        let task: Task<Void, Never>
        var notificationIDs: [String]
    }

    // MARK: - Lifecycle & Mode Switching

    func setMode(_ newMode: NotchNotificationMode) {
        if mode != newMode {
            stop()
            mode = newMode
        }
        let access = mode.probeAccess(accessibility: AXIsProcessTrusted) {
            Self.locateUserNotedDatabasePath().flatMap { Self.canOpenReadOnly($0) ? $0 : nil }
        }
        switch access {
        case .accessibility(let granted):
            updateAccessStatus(ax: granted, db: false)
            if granted && axObserver == nil {
                startAXBackend()
            } else if !granted && (axObserver != nil || workspaceLaunchObserver != nil) {
                stopAXBackend()
            }
        case .database(let path):
            if path != resolvedDBPath {
                stopDBBackend()
                resolvedDBPath = path
            }
            updateAccessStatus(ax: nil, db: path != nil)
            if let path, dbInitTask == nil, dbDirSource == nil, dbFileSource == nil, dbWalSource == nil {
                startDBBackend(path: path)
            }
        case .none:
            break
        }
    }

    func stop() {
        mode = .off
        stopAXBackend()
        stopDBBackend()
        resolvedDBPath = nil
        updateAccessStatus(ax: nil, db: false)
        iconCache.removeAll(keepingCapacity: false)
        iconCacheOrder.removeAll(keepingCapacity: false)
        iconLookup = LocalAppIconLookup()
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
        axPendingRescan = false
        axPendingElement = nil
        seenBannerUUIDs.removeAll(keepingCapacity: false)
        if let obs = workspaceLaunchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceLaunchObserver = nil
        }
        if let observer = axObserver {
            if let appEl = axAppElement {
                _ = AXObserverRemoveNotification(observer, appEl, kAXWindowCreatedNotification as CFString)
                _ = AXObserverRemoveNotification(observer, appEl, kAXCreatedNotification as CFString)
                _ = AXObserverRemoveNotification(observer, appEl, kAXLayoutChangedNotification as CFString)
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
            let incomingSubrole = Self.axStringAttribute(element, kAXSubroleAttribute)
            let isHighPriority = isImmediateCreate
                || incomingSubrole == "AXNotificationCenterBanner"
                || incomingSubrole == "AXNotificationCenterAlert"
            if axPendingElement == nil || isHighPriority {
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

    func inspectAXBannerCandidate(_ element: AXUIElement) {
        guard AXIsProcessTrusted() else { return }

        // Resolve candidate NotificationCenter windows:
        // On macOS 15/26, NotificationCenter renders banners inside a full-screen `AXWindow/AXSystemDialog`
        // (e.g. 1728x1117), while desktop widgets live in `AXWindow/AXUnknown`.
        var windowsToCheck: [AXUIElement] = []
        let role = Self.axStringAttribute(element, kAXRoleAttribute)
        let subrole = Self.axStringAttribute(element, kAXSubroleAttribute)
        if subrole == "AXNotificationCenterBanner" || subrole == "AXNotificationCenterAlert" {
            emitParsedBanner(from: element)
            return
        } else if role == (kAXWindowRole as String) {
            windowsToCheck.append(element)
        }

        if let appEl = axAppElement {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &value) == .success,
               let wins = value as? [AXUIElement] {
                for w in wins.prefix(8) {
                    let wSub = Self.axStringAttribute(w, kAXSubroleAttribute)
                    // Prioritize NotificationCenter system dialog overlay; skip desktop widget windows (`AXUnknown`).
                    if wSub == (kAXSystemDialogSubrole as String) || wSub == "AXNotificationCenterBanner" || wSub == "AXNotificationCenterAlert" {
                        windowsToCheck.append(w)
                    } else if let frame = Self.axWindowFrame(w),
                              frame.width >= 200, frame.width <= 520, frame.height >= 42, frame.height <= 260,
                              !Self.isDesktopWidgetWindow(w) {
                        windowsToCheck.append(w)
                    }
                }
            }
        }

        var bannerNodes: [AXUIElement] = []
        for win in windowsToCheck {
            // If Notification Center's sidebar widgets panel is expanded/visible, the user opened the drawer manually.
            if Self.isNotificationSidebarOpen(in: win) {
                continue
            }
            let nested = Self.findBannerElements(in: win)
            if !nested.isEmpty {
                bannerNodes.append(contentsOf: nested)
            } else if let frame = Self.axWindowFrame(win),
                      frame.width >= 200, frame.width <= 520, frame.height >= 42, frame.height <= 260,
                      !Self.isDesktopWidgetWindow(win) {
                // Legacy macOS 14 standalone small banner window fallback
                bannerNodes.append(win)
            }
        }

        for bannerEl in bannerNodes {
            emitParsedBanner(from: bannerEl)
        }
    }

    func emitParsedBanner(from bannerEl: AXUIElement) {
        let now = Date()
        if !seenBannerUUIDs.isEmpty {
            seenBannerUUIDs = seenBannerUUIDs.filter { now.timeIntervalSince($0.value) < 120 }
        }

        let extracted = Self.extractAXBanner(from: bannerEl)
        if let rawID = extracted.identifier, !rawID.isEmpty {
            if seenBannerUUIDs[rawID] != nil {
                return
            }
            seenBannerUUIDs[rawID] = now
        }

        guard let item = NotificationCenterAXParser.parse(extracted, now: now) else { return }

        let iconKey = Self.iconCacheKey(bundleIdentifier: item.bundleIdentifier, appName: item.appName)
        let localIcon = iconCache[iconKey]
        onNotificationReceived?(item, localIcon, bannerEl)
        if localIcon == nil {
            let fallbackName = item.title == item.appName ? nil : item.title
            loadNotificationIcon(for: item, key: iconKey, knownURL: nil, fallbackAppName: fallbackName)
        }

        // If no local Mac icon exists (common for iPhone mirrored apps) and Screen Recording is granted,
        // wait briefly for macOS's banner slide-in animation to settle, re-read its final AX rect on @MainActor,
        // and crop just the 38pt icon.
        if localIcon == nil && CGPreflightScreenCaptureAccess() {
            let itemID = item.id
            let ncPID = watchedNCPID
            let generation = axGeneration
            let fallbackFrame = Self.axWindowFrame(bannerEl)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard let self, self.axGeneration == generation else { return }
                let settledFrame = Self.axWindowFrame(bannerEl) ?? fallbackFrame
                guard let bannerFrame = settledFrame else { return }
                guard let cropped = await Self.captureBannerIcon(ncPID: ncPID, expectedFrame: bannerFrame) else { return }
                guard self.axGeneration == generation else { return }
                self.cacheIcon(cropped, forKey: Self.iconCacheKey(bundleIdentifier: item.bundleIdentifier, appName: item.appName))
                self.onIconUpdated?(itemID, cropped)
            }
        }
    }

    /// Recursively locates macOS 15/26 `AXNotificationCenterBanner` / `AXNotificationCenterAlert` nodes
    /// inside NotificationCenter's full-screen `AXSystemDialog` overlay window.
    static func findBannerElements(in root: AXUIElement) -> [AXUIElement] {
        var found: [AXUIElement] = []
        var visited = 0
        let maxNodes = 80
        let maxDepth = 7

        func walk(_ node: AXUIElement, depth: Int) {
            guard depth <= maxDepth, visited < maxNodes else { return }
            visited += 1

            let sub = axStringAttribute(node, kAXSubroleAttribute)
            if sub == "AXNotificationCenterBanner" || sub == "AXNotificationCenterAlert" {
                found.append(node)
                return
            }

            let ident = axStringAttribute(node, kAXIdentifierAttribute) ?? ""
            if ident.hasPrefix("widget-local:") || ident == "widgets-overlay-view" {
                return
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    if visited >= maxNodes { break }
                    walk(child, depth: depth + 1)
                }
            }
        }

        walk(root, depth: 0)
        return found
    }

    /// Detects desktop widget windows hosted by `NotificationCenter` (`widget-local:*`) so they are never treated as alerts.
    static func isDesktopWidgetWindow(_ window: AXUIElement) -> Bool {
        var visited = 0
        func check(_ node: AXUIElement, depth: Int) -> Bool {
            guard depth <= 3, visited < 16 else { return false }
            visited += 1
            if let ident = axStringAttribute(node, kAXIdentifierAttribute), ident.hasPrefix("widget-local:") {
                return true
            }
            var chRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &chRef) == .success,
               let ch = chRef as? [AXUIElement] {
                for c in ch {
                    if check(c, depth: depth + 1) { return true }
                }
            }
            return false
        }
        return check(window, depth: 0)
    }

    /// Detects when the user manually pulled open the Notification Center sidebar (`widgets-overlay-view` has non-zero size).
    static func isNotificationSidebarOpen(in window: AXUIElement) -> Bool {
        var visited = 0
        func check(_ node: AXUIElement, depth: Int) -> Bool {
            guard depth <= 5, visited < 32 else { return false }
            visited += 1
            if axStringAttribute(node, kAXIdentifierAttribute) == "widgets-overlay-view",
               let frame = axWindowFrame(node),
               frame.width > 80 && frame.height > 80 {
                return true
            }
            var chRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &chRef) == .success,
               let ch = chRef as? [AXUIElement] {
                for c in ch {
                    if check(c, depth: depth + 1) { return true }
                }
            }
            return false
        }
        return check(window, depth: 0)
    }

    static func extractAXBanner(from root: AXUIElement) -> NotificationCenterAXParser.ExtractedBanner {
        var texts: [String] = []
        var descriptions: [String] = []
        var appHint: String?
        let subrole = axStringAttribute(root, kAXSubroleAttribute)
        let bannerID = axStringAttribute(root, kAXIdentifierAttribute)
        let bannerDesc = axStringAttribute(root, kAXDescriptionAttribute)
        var explicitTitle: String?
        var explicitSubtitle: String?
        var explicitBody: String?

        var visited = 0
        let maxNodes = 64
        let maxDepth = 7

        func walk(_ node: AXUIElement, depth: Int) {
            guard depth <= maxDepth, visited < maxNodes else { return }
            visited += 1

            let role = axStringAttribute(node, kAXRoleAttribute)
            let ident = axStringAttribute(node, kAXIdentifierAttribute)
            let desc = axStringAttribute(node, kAXDescriptionAttribute)
            if let desc, !desc.isEmpty {
                descriptions.append(desc)
                if role == (kAXImageRole as String), appHint == nil {
                    appHint = desc
                }
            }

            if role == (kAXStaticTextRole as String) {
                let text = axStringAttribute(node, kAXValueAttribute) ?? axStringAttribute(node, kAXTitleAttribute)
                if let text, !text.isEmpty {
                    texts.append(text)
                    switch ident {
                    case "title":
                        if explicitTitle == nil { explicitTitle = text }
                    case "subtitle":
                        if explicitSubtitle == nil { explicitSubtitle = text }
                    case "body":
                        if explicitBody == nil { explicitBody = text }
                    default:
                        break
                    }
                }
            } else if role == (kAXGroupRole as String) || role == (kAXWindowRole as String) {
                if let title = axStringAttribute(node, kAXTitleAttribute),
                   !title.isEmpty,
                   title != "Notification Center",
                   title != "通知中心",
                   appHint == nil {
                    appHint = title
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    if visited >= maxNodes { break }
                    walk(child, depth: depth + 1)
                }
            }
        }

        walk(root, depth: 0)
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

    static func axStringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        AXElementHelpers.string(element, attribute)
    }

    static func axWindowFrame(_ window: AXUIElement) -> CGRect? {
        AXElementHelpers.frame(of: window)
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
            guard let cropped = fullImage.cropping(to: cropRect) else { return nil }
            return NSImage(cgImage: cropped, size: NSSize(width: 32, height: 32))
        } catch {
            return nil
        }
    }

}

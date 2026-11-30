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
    private var hasAccessibilityAccess: Bool?
    private var hasNotificationDBAccess = false

    // MARK: Scheme A (AXObserver) state
    private var axObserver: AXObserver?
    private var axAppElement: AXUIElement?
    private var watchedNCPID: pid_t = 0
    private var workspaceLaunchObserver: NSObjectProtocol?
    private var axDebounceTask: Task<Void, Never>?
    private var axPendingRescan = false
    private var axPendingElement: AXUIElement?
    private var seenBannerUUIDs: [String: Date] = [:]
    private var axGeneration = 0

    // MARK: Scheme B (usernoted WAL DispatchSource) state
    private let dbReader = DBReader()
    private var dbDirSource: DispatchSourceFileSystemObject?
    private var dbFileSource: DispatchSourceFileSystemObject?
    private var dbWalSource: DispatchSourceFileSystemObject?
    private var dbInitTask: Task<Void, Never>?
    private var dbReadTask: Task<Void, Never>?
    private var dbPendingRescan = false
    private var dbHighWaterRecID: Int64?
    private var resolvedDBPath: String?
    private var dbGeneration: UInt64 { dbReader.generation.withLock { $0 } }

    // Bounded icon cache (max 24 small 32x32pt icons; cleared on stop/idle).
    private var iconCache: [String: NSImage] = [:]
    private var iconCacheOrder: [String] = []
    private var iconLookup = LocalAppIconLookup()
    private var notificationIconLoader: NotificationIconLoader?
    private var pendingNotificationIcons: [String: NotificationIconRequest] = [:]
    private static let maxCachedIcons = 24
    private static let maxPendingNotificationIconIDs = 12

    private struct NotificationIconRequest {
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

    private func updateAccessStatus(ax: Bool?, db: Bool) {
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

    private func startAXBackend() {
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

    private func attachAXObserver(toPID pid: pid_t) {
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

    private func stopAXBackend() {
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

    private func handleAXEvent(element: AXUIElement, notification: String) {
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

    private func scheduleAXScan(element: AXUIElement, delayMs: Int) {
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

    private func inspectAXBannerCandidate(_ element: AXUIElement) {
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

    private func emitParsedBanner(from bannerEl: AXUIElement) {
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
    private static func findBannerElements(in root: AXUIElement) -> [AXUIElement] {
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
    private static func isDesktopWidgetWindow(_ window: AXUIElement) -> Bool {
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
    private static func isNotificationSidebarOpen(in window: AXUIElement) -> Bool {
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

    private static func extractAXBanner(from root: AXUIElement) -> NotificationCenterAXParser.ExtractedBanner {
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

    private static func axStringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private static func axWindowFrame(_ window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    /// Captures a single tiny icon crop from the left side of a live `NotificationCenter` banner
    /// (supports both macOS 14 standalone banner windows and macOS 15/26 full-screen overlay windows).
    nonisolated private static func captureBannerIcon(ncPID: pid_t, expectedFrame: CGRect) async -> NSImage? {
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

    // MARK: - Scheme B: usernoted SQLite WAL DispatchSource (Zero Polling, Read-Only)

    private func startDBBackend(path dbPath: String) {
        let reader = dbReader
        let generation = dbGeneration
        dbInitTask = Task { [weak self] in
            let baseline = await reader.read(generation: generation) { Self.readMaxRecordID(dbPath: dbPath) }
            guard !Task.isCancelled, let self, self.mode == .notificationDatabase else { return }
            self.dbInitTask = nil
            self.dbHighWaterRecID = baseline
            self.installDBFileWatchers(dbPath: dbPath)
            self.scheduleDBIncrementalRead()
        }
    }

    private func installDBFileWatchers(dbPath: String) {
        let dirPath = (dbPath as NSString).deletingLastPathComponent
        let walPath = dbPath + "-wal"
        let generation = dbGeneration

        // Deliver tiny kernel vnode notifications on `.main` (matches `@MainActor` cleanly; all
        // actual SQLite reads are dispatched off-main via `DBReader`).
        let dirFD = Darwin.open(dirPath, O_EVTONLY)
        if dirFD >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: dirFD,
                eventMask: [.write, .extend, .rename, .attrib],
                queue: .main
            )
            src.setEventHandler { [weak self] in
                guard let self, self.dbGeneration == generation else { return }
                if self.dbWalSource == nil {
                    self.attachWALWatcher(walPath: walPath)
                }
                self.scheduleDBIncrementalRead()
            }
            src.setCancelHandler {
                Darwin.close(dirFD)
            }
            src.resume()
            dbDirSource = src
        }

        let dbFD = Darwin.open(dbPath, O_EVTONLY)
        if dbFD >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: dbFD,
                eventMask: [.write, .extend, .attrib],
                queue: .main
            )
            src.setEventHandler { [weak self] in
                guard let self, self.dbGeneration == generation else { return }
                self.scheduleDBIncrementalRead()
            }
            src.setCancelHandler {
                Darwin.close(dbFD)
            }
            src.resume()
            dbFileSource = src
        }

        attachWALWatcher(walPath: walPath)
    }

    private func attachWALWatcher(walPath: String) {
        dbWalSource?.cancel()
        dbWalSource = nil
        let generation = dbGeneration
        let walFD = Darwin.open(walPath, O_EVTONLY)
        if walFD >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: walFD,
                eventMask: [.write, .extend, .attrib, .delete, .rename],
                queue: .main
            )
            src.setEventHandler { [weak self, weak src] in
                guard let self, self.dbGeneration == generation else { return }
                if let flags = src?.data, flags.contains(.delete) || flags.contains(.rename) {
                    self.dbWalSource?.cancel()
                    self.dbWalSource = nil
                    self.attachWALWatcher(walPath: walPath)
                }
                self.scheduleDBIncrementalRead()
            }
            src.setCancelHandler {
                Darwin.close(walFD)
            }
            src.resume()
            dbWalSource = src
        }
    }

    private func stopDBBackend() {
        dbReader.generation.withLock { $0 &+= 1 }
        for request in pendingNotificationIcons.values { request.task.cancel() }
        pendingNotificationIcons.removeAll(keepingCapacity: false)
        notificationIconLoader = nil
        dbInitTask?.cancel()
        dbInitTask = nil
        dbReadTask?.cancel()
        dbReadTask = nil
        dbPendingRescan = false
        dbHighWaterRecID = nil
        dbDirSource?.cancel()
        dbDirSource = nil
        dbFileSource?.cancel()
        dbFileSource = nil
        dbWalSource?.cancel()
        dbWalSource = nil
    }

    private func scheduleDBIncrementalRead() {
        guard mode == .notificationDatabase, let dbPath = resolvedDBPath else { return }
        if dbReadTask != nil {
            dbPendingRescan = true
            return
        }
        let generation = dbGeneration
        dbReadTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.dbReadTask = nil } }
            if self.dbHighWaterRecID == nil {
                let baseline = await self.dbReader.read(generation: generation) { Self.readMaxRecordID(dbPath: dbPath) }
                guard !Task.isCancelled, let baseline else { return }
                self.dbHighWaterRecID = baseline
            }
            // A vnode event can precede SQLite's commit marker. Read immediately, then
            // recheck once after the burst. There is no timer while the database is idle.
            var needsCommitCheck = true
            while let sinceID = self.dbHighWaterRecID {
                if self.dbPendingRescan { needsCommitCheck = true }
                self.dbPendingRescan = false
                let rows = await self.dbReader.read(generation: generation) {
                    Self.readNewRecords(dbPath: dbPath, afterRecID: sinceID)
                }
                guard !Task.isCancelled, let rows else { return }
                for row in rows {
                    self.dbHighWaterRecID = row.recID
                    if let data = row.data { self.deliverRecord(row, data: data) }
                }
                if rows.count == Self.dbPageSize { continue }
                if !self.dbPendingRescan && !needsCommitCheck { break }
                needsCommitCheck = false
                try? await Task.sleep(for: .milliseconds(30))
                guard !Task.isCancelled else { return }
            }
        }
    }

    private func deliverRecord(_ row: RawDBRecord, data: Data) {
        let localURL: URL? = row.appIdentifier.flatMap { bid in
            bid.isEmpty ? nil : NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
        }
        let localInstalled: Bool? = row.appIdentifier.flatMap { bid in
            bid.isEmpty ? nil : (localURL != nil)
        }
        if var item = UserNotedRecordParser.parseRecordPayload(
            recordID: row.recID,
            appIdentifier: row.appIdentifier,
            data: data,
            deliveredTimestamp: row.deliveredDate,
            isInstalledLocally: localInstalled
        ) {
            if let localURL {
                let localizedAppName = FileManager.default.displayName(atPath: localURL.path)
                    .replacingOccurrences(of: ".app", with: "")
                if !localizedAppName.isEmpty && localizedAppName != item.appName {
                    item = NotchNotificationItem(
                        id: item.id,
                        source: item.source,
                        bundleIdentifier: item.bundleIdentifier,
                        appName: localizedAppName,
                        title: item.title,
                        subtitle: item.subtitle,
                        body: item.body,
                        isMirroredFromPhone: item.isMirroredFromPhone,
                        severity: item.severity,
                        receivedAt: item.receivedAt,
                        expiresAt: item.expiresAt,
                        fingerprint: item.fingerprint
                    )
                }
            }
            let key = Self.iconCacheKey(bundleIdentifier: item.bundleIdentifier, appName: item.appName)
            let cached = iconCache[key]
            // Text can be shown with the built-in placeholder; cold app discovery and icon loading
            // must not hold up notification delivery or run on the database/UI executor.
            onNotificationReceived?(item, cached, nil)
            if cached == nil { loadNotificationIcon(for: item, key: key, knownURL: localURL) }
        }
    }

    private func loadNotificationIcon(
        for item: NotchNotificationItem,
        key: String,
        knownURL: URL?,
        fallbackAppName: String? = nil
    ) {
        guard mode != .off, onIconUpdated != nil, !key.isEmpty else { return }
        if var request = pendingNotificationIcons[key] {
            // Prioritize the newest rows without retaining an unbounded list during a burst.
            if request.notificationIDs.count == Self.maxPendingNotificationIconIDs {
                request.notificationIDs.removeFirst()
            }
            request.notificationIDs.append(item.id)
            pendingNotificationIcons[key] = request
            return
        }
        guard pendingNotificationIcons.count < Self.maxCachedIcons else { return }
        let loader = notificationIconLoader ?? NotificationIconLoader()
        notificationIconLoader = loader
        let generation = dbGeneration
        let bundleIdentifier = item.bundleIdentifier
        let appName = item.appName
        let task = Task { [weak self] in
            let icon = await loader.load(
                bundleIdentifier: bundleIdentifier,
                appName: appName,
                knownURL: knownURL,
                fallbackAppName: fallbackAppName
            )
            guard let self, !Task.isCancelled, dbGeneration == generation else { return }
            guard let request = pendingNotificationIcons.removeValue(forKey: key), let icon else { return }
            cacheIcon(icon, forKey: key)
            for id in request.notificationIDs { onIconUpdated?(id, icon) }
        }
        pendingNotificationIcons[key] = NotificationIconRequest(task: task, notificationIDs: [item.id])
    }

    private actor NotificationIconLoader {
        private let queue = DispatchSerialQueue(label: "com.leeinx.saum.notch.notification-icons", qos: .utility)
        nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
        private var lookup = LocalAppIconLookup()

        func load(bundleIdentifier: String?, appName: String, knownURL: URL?, fallbackAppName: String?) -> NSImage? {
            guard !Task.isCancelled else { return nil }
            if let image = lookup.load(bundleIdentifier: bundleIdentifier, appName: appName, knownURL: knownURL) {
                return image
            }
            guard !Task.isCancelled, let fallbackAppName, fallbackAppName != appName else { return nil }
            return lookup.load(bundleIdentifier: nil, appName: fallbackAppName)
        }
    }

    nonisolated private static let dbPageSize = 8

    private struct RawDBRecord: Sendable {
        let recID: Int64
        let appIdentifier: String?
        let data: Data?
        let deliveredDate: Double?
    }

    private final class DBReader: Sendable {
        let generation = OSAllocatedUnfairLock(initialState: UInt64(0))
        private let queue = DispatchQueue(label: "com.leeinx.saum.notch.usernoted", qos: .userInitiated)

        func read<Result: Sendable>(generation: UInt64, _ read: @escaping @Sendable () -> Result?) async -> Result? {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    // A stopped source may have already queued a read behind another SQLite operation.
                    guard self.generation.withLock({ $0 == generation }) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: read())
                }
            }
        }
    }

    nonisolated private static func readMaxRecordID(dbPath: String) -> Int64? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 150)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(rec_id), 0) FROM record", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return sqlite3_column_int64(stmt, 0)
        }
        return nil
    }

    nonisolated private static func readNewRecords(dbPath: String, afterRecID: Int64) -> [RawDBRecord] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 150)

        let primarySQL = """
        SELECT r.rec_id, a.identifier, r.data, r.delivered_date
        FROM record r
        LEFT JOIN app a ON r.app_id = a.app_id
        WHERE r.rec_id > ?
        ORDER BY r.rec_id ASC
        LIMIT \(dbPageSize)
        """
        let fallbackSQL = """
        SELECT r.rec_id, a.identifier, r.data, NULL
        FROM record r
        LEFT JOIN app a ON r.app_id = a.app_id
        WHERE r.rec_id > ?
        ORDER BY r.rec_id ASC
        LIMIT \(dbPageSize)
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, primarySQL, -1, &stmt, nil) != SQLITE_OK {
            stmt = nil
            guard sqlite3_prepare_v2(db, fallbackSQL, -1, &stmt, nil) == SQLITE_OK else {
                return []
            }
        }
        guard let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, afterRecID)

        var results: [RawDBRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let recID = sqlite3_column_int64(stmt, 0)
            let identifier: String? = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
            let blobLen = Int(sqlite3_column_bytes(stmt, 2))
            let data = (1...512 * 1024).contains(blobLen) ? sqlite3_column_blob(stmt, 2).map { Data(bytes: $0, count: blobLen) } : nil
            let delivered: Double? = (sqlite3_column_type(stmt, 3) == SQLITE_NULL) ? nil : sqlite3_column_double(stmt, 3)
            results.append(RawDBRecord(recID: recID, appIdentifier: identifier, data: data, deliveredDate: delivered))
        }
        return results
    }

    nonisolated static func locateUserNotedDatabasePath() -> String? {
        let fm = FileManager.default
        let modern = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db")
            .path
        if fm.fileExists(atPath: modern) {
            return modern
        }

        // Fallback for macOS 14 (`DARWIN_USER_DIR/com.apple.notificationcenter/db2/db`)
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let len = confstr(_CS_DARWIN_USER_DIR, &buf, buf.count)
        if len > 0 {
            let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let userDir = String(decoding: bytes, as: UTF8.self)
            let legacy = (userDir as NSString).appendingPathComponent("com.apple.notificationcenter/db2/db")
            if fm.fileExists(atPath: legacy) {
                return legacy
            }
        }
        return nil
    }

    nonisolated private static func canOpenReadOnly(_ path: String) -> Bool {
        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        Darwin.close(fd)
        return true
    }

    // MARK: - Bounded Local App Icon Resolution

    func resolveLocalAppIcon(bundleIdentifier: String?, appName: String) -> NSImage? {
        resolveIcon(bundleIdentifier: bundleIdentifier, appName: appName)
    }

    private static func iconCacheKey(bundleIdentifier: String?, appName: String) -> String {
        let identifier = bundleIdentifier ?? ""
        return (identifier.isEmpty ? appName : identifier).lowercased()
    }

    private func resolveIcon(bundleIdentifier: String?, appName: String) -> NSImage? {
        let key = Self.iconCacheKey(bundleIdentifier: bundleIdentifier, appName: appName)
        if let cached = iconCache[key] { return cached }
        guard let icon = iconLookup.load(bundleIdentifier: bundleIdentifier, appName: appName) else { return nil }
        cacheIcon(icon, forKey: key)
        return icon
    }

    private func cacheIcon(_ image: NSImage, forKey key: String) {
        guard !key.isEmpty else { return }
        if iconCache[key] == nil {
            iconCacheOrder.append(key)
            if iconCacheOrder.count > Self.maxCachedIcons {
                let evicted = iconCacheOrder.removeFirst()
                iconCache.removeValue(forKey: evicted)
            }
        }
        iconCache[key] = image
    }
}

/// Owns app discovery and icon loading on a dedicated utility executor, never the UI or database executor.
private struct LocalAppIconLookup {
    private var localizedAppURLIndex: [String: URL]?

    mutating func load(bundleIdentifier: String?, appName: String, knownURL: URL? = nil) -> NSImage? {
        var resolvedURL = knownURL
        if resolvedURL == nil, let bid = bundleIdentifier, !bid.isEmpty {
            resolvedURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
        }
        if resolvedURL == nil && !appName.isEmpty {
            let target = appName.lowercased()
            if let running = NSWorkspace.shared.runningApplications.first(where: { app in
                if app.localizedName?.lowercased() == target { return true }
                if let fileName = app.bundleURL?.deletingPathExtension().lastPathComponent.lowercased(),
                   fileName == target {
                    return true
                }
                return false
            }), let url = running.bundleURL {
                resolvedURL = url
            } else {
                for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities"] {
                    let candidate = URL(fileURLWithPath: "\(dir)/\(appName).app")
                    if FileManager.default.fileExists(atPath: candidate.path) {
                        resolvedURL = candidate
                        break
                    }
                }
                if resolvedURL == nil {
                    resolvedURL = lookupLocalizedAppURL(named: target)
                }
            }
        }

        guard let url = resolvedURL else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 32, height: 32)
        return icon
    }

    /// Lazily indexes localized display names of installed `.app` bundles (e.g. `"脚本编辑器"` -> `Script Editor.app`,
    /// `"信息"` -> `Messages.app`) so non-running localized macOS apps can still resolve their native icons.
    private mutating func lookupLocalizedAppURL(named lowercasedName: String) -> URL? {
        if localizedAppURLIndex == nil {
            var index: [String: URL] = [:]
            let fm = FileManager.default
            let dirs = [
                "/Applications",
                "/System/Applications",
                "/System/Applications/Utilities",
                fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
            ]
            for dir in dirs {
                guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for entry in entries where entry.hasSuffix(".app") {
                    let url = URL(fileURLWithPath: dir).appendingPathComponent(entry)
                    let display = fm.displayName(atPath: url.path)
                        .replacingOccurrences(of: ".app", with: "")
                        .lowercased()
                    if !display.isEmpty && index[display] == nil {
                        index[display] = url
                    }
                    let stem = url.deletingPathExtension().lastPathComponent.lowercased()
                    if !stem.isEmpty && index[stem] == nil {
                        index[stem] = url
                    }
                }
            }
            localizedAppURLIndex = index
        }
        return localizedAppURLIndex?[lowercasedName]
    }
}

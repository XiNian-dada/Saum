import AppKit
import ApplicationServices
import Darwin
import Foundation
@preconcurrency import ScreenCaptureKit
import SQLite3
import SysPulseCore

/// Event-driven macOS notification observer powering Notch Island notification responses.
/// Supports two opt-in system backends (plus `.sysPulseOnly` / `.off` with zero overhead):
/// - Scheme A (`.accessibilityBanner`): `AXObserver` attached to `NotificationCenter` (`com.apple.notificationcenterui`),
///   zero polling, millisecond latency, optional banner-icon crop for iPhone mirrored apps, and native AX click forwarding.
/// - Scheme B (`.notificationDatabase`): Kernel `DispatchSource` watching `usernoted` `db2` WAL writes with read-only
///   `sqlite3` queries (requires Full Disk Access), capturing even notifications whose native banners are disabled.
@MainActor
final class NotchNotificationMonitor {
    var onNotificationReceived: ((NotchNotificationItem, NSImage?, AXUIElement?) -> Void)?
    var onIconUpdated: ((_ notificationID: String, _ icon: NSImage) -> Void)?
    var onAccessStatusChanged: ((_ axGranted: Bool, _ dbGranted: Bool) -> Void)?

    private(set) var mode: NotchNotificationMode = .off
    private(set) var hasAccessibilityAccess: Bool = AXIsProcessTrusted()
    private(set) var hasNotificationDBAccess: Bool = false

    // MARK: Scheme A (AXObserver) state
    private var axObserver: AXObserver?
    private var axAppElement: AXUIElement?
    private var watchedNCPID: pid_t = 0
    private var workspaceLaunchObserver: NSObjectProtocol?
    private var axDebounceTask: Task<Void, Never>?

    // MARK: Scheme B (usernoted WAL DispatchSource) state
    private let dbQueue = DispatchQueue(label: "com.syspulse.notch.usernoted", qos: .utility)
    private var dbDirSource: DispatchSourceFileSystemObject?
    private var dbWalSource: DispatchSourceFileSystemObject?
    private var dbInitTask: Task<Void, Never>?
    private var dbDebounceTask: Task<Void, Never>?
    private var dbHighWaterRecID: Int64 = 0
    private var resolvedDBPath: String?

    // Bounded icon cache (max 24 small 32x32pt icons; cleared on stop/idle).
    private var iconCache: [String: NSImage] = [:]
    private var iconCacheOrder: [String] = []
    private static let maxCachedIcons = 24

    // MARK: - Lifecycle & Mode Switching

    func setMode(_ newMode: NotchNotificationMode) {
        if mode == newMode {
            refreshPermissionsAndRestartIfNeeded()
            return
        }
        stop()
        mode = newMode
        refreshPermissions()
        startActiveBackend()
    }

    func stop() {
        stopAXBackend()
        stopDBBackend()
        iconCache.removeAll(keepingCapacity: false)
        iconCacheOrder.removeAll(keepingCapacity: false)
    }

    func refreshPermissions() {
        let ax = AXIsProcessTrusted()
        let dbPath = Self.locateUserNotedDatabasePath()
        resolvedDBPath = dbPath
        let dbOK = dbPath.map { Self.canOpenReadOnly($0) } ?? false

        let changed = (hasAccessibilityAccess != ax) || (hasNotificationDBAccess != dbOK)
        hasAccessibilityAccess = ax
        hasNotificationDBAccess = dbOK
        if changed {
            onAccessStatusChanged?(ax, dbOK)
        }
    }

    func refreshPermissionsAndRestartIfNeeded() {
        let prevAX = hasAccessibilityAccess
        let prevDB = hasNotificationDBAccess
        refreshPermissions()
        switch mode {
        case .accessibilityBanner:
            if hasAccessibilityAccess && (axObserver == nil || !prevAX) {
                startAXBackend()
            } else if !hasAccessibilityAccess && axObserver != nil {
                stopAXBackend()
            }
        case .notificationDatabase:
            if hasNotificationDBAccess && (dbDirSource == nil || !prevDB) {
                startDBBackend()
            } else if !hasNotificationDBAccess && dbDirSource != nil {
                stopDBBackend()
            }
        case .off, .sysPulseOnly:
            break
        }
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

    private func startActiveBackend() {
        switch mode {
        case .off, .sysPulseOnly:
            break
        case .accessibilityBanner:
            startAXBackend()
        case .notificationDatabase:
            startDBBackend()
        }
    }

    // MARK: - Scheme A: Accessibility AXObserver on NotificationCenter

    private func startAXBackend() {
        stopAXBackend()
        guard AXIsProcessTrusted() else {
            hasAccessibilityAccess = false
            return
        }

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
                self?.attachAXObserver(toPID: app.processIdentifier)
            }
        }

        if let ncApp = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == "com.apple.notificationcenterui"
        }) {
            attachAXObserver(toPID: ncApp.processIdentifier)
        }
    }

    private func attachAXObserver(toPID pid: pid_t) {
        if let oldObserver = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(oldObserver), .commonModes)
            axObserver = nil
        }
        axAppElement = nil
        watchedNCPID = 0

        guard pid > 0, AXIsProcessTrusted() else { return }

        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let monitor = Unmanaged<NotchNotificationMonitor>.fromOpaque(refcon).takeUnretainedValue()
            let notifName = notification as String
            let capturedElement = element
            MainActor.assumeIsolated {
                monitor.handleAXEvent(element: capturedElement, notification: notifName)
            }
        }

        var observer: AXObserver?
        let createErr = AXObserverCreate(pid, callback, &observer)
        guard createErr == .success, let observer else { return }

        let appEl = AXUIElementCreateApplication(pid)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        _ = AXObserverAddNotification(observer, appEl, kAXWindowCreatedNotification as CFString, selfPtr)
        _ = AXObserverAddNotification(observer, appEl, kAXLayoutChangedNotification as CFString, selfPtr)

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        axObserver = observer
        axAppElement = appEl
        watchedNCPID = pid
    }

    private func stopAXBackend() {
        axDebounceTask?.cancel()
        axDebounceTask = nil
        if let obs = workspaceLaunchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceLaunchObserver = nil
        }
        if let observer = axObserver {
            if let appEl = axAppElement {
                _ = AXObserverRemoveNotification(observer, appEl, kAXWindowCreatedNotification as CFString)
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
        // Debounce rapid layout churn by 70ms so macOS finishes populating the banner's static texts.
        axDebounceTask?.cancel()
        let captured = element
        let isWindowCreated = (notification == (kAXWindowCreatedNotification as String))
        axDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(isWindowCreated ? 55 : 90))
            guard !Task.isCancelled, let self, self.mode == .accessibilityBanner else { return }
            self.inspectAXBannerCandidate(captured)
        }
    }

    private func inspectAXBannerCandidate(_ element: AXUIElement) {
        guard AXIsProcessTrusted() else { return }

        // Resolve candidate windows: either the newly created window itself, or visible banner windows of NotificationCenter.
        var windowsToCheck: [AXUIElement] = []
        let role = Self.axStringAttribute(element, kAXRoleAttribute)
        if role == (kAXWindowRole as String) {
            windowsToCheck.append(element)
        } else if let appEl = axAppElement {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &value) == .success,
               let wins = value as? [AXUIElement] {
                windowsToCheck = Array(wins.prefix(4))
            }
        }

        for win in windowsToCheck {
            guard let frame = Self.axWindowFrame(win) else { continue }
            // Filter strictly to macOS toast banners (typically ~320–420pt wide, ~55–180pt tall, near top-right).
            // Excludes full-height Notification Center sidebar drawers (> 380pt tall) and tiny helper overlays.
            guard frame.width >= 200, frame.width <= 520, frame.height >= 42, frame.height <= 260 else {
                continue
            }

            let extracted = Self.extractAXBanner(from: win)
            guard let item = NotificationCenterAXParser.parse(extracted) else { continue }

            let localIcon = resolveIcon(bundleIdentifier: item.bundleIdentifier, appName: item.appName)
            onNotificationReceived?(item, localIcon, win)

            // If no local Mac icon exists (common for iPhone mirrored apps) and Screen Recording is granted,
            // asynchronously capture just the tiny 40x40 icon region from the live NotificationCenter banner.
            if localIcon == nil && CGPreflightScreenCaptureAccess() {
                let itemID = item.id
                let bannerFrame = frame
                let ncPID = watchedNCPID
                Task { [weak self] in
                    guard let cropped = await Self.captureBannerIcon(ncPID: ncPID, expectedFrame: bannerFrame) else { return }
                    guard let self, self.mode == .accessibilityBanner else { return }
                    self.cacheIcon(cropped, forKey: item.appName.lowercased())
                    self.onIconUpdated?(itemID, cropped)
                }
            }
        }
    }

    private static func extractAXBanner(from root: AXUIElement) -> NotificationCenterAXParser.ExtractedBanner {
        var texts: [String] = []
        var descriptions: [String] = []
        var appHint: String?
        let subrole = axStringAttribute(root, kAXSubroleAttribute)
        var visited = 0
        let maxNodes = 96
        let maxDepth = 9

        func walk(_ node: AXUIElement, depth: Int) {
            guard depth <= maxDepth, visited < maxNodes else { return }
            visited += 1

            let role = axStringAttribute(node, kAXRoleAttribute)
            let desc = axStringAttribute(node, kAXDescriptionAttribute)
            if let desc, !desc.isEmpty {
                descriptions.append(desc)
                if role == (kAXImageRole as String), appHint == nil {
                    appHint = desc
                }
            }

            if role == (kAXStaticTextRole as String) {
                if let val = axStringAttribute(node, kAXValueAttribute), !val.isEmpty {
                    texts.append(val)
                } else if let title = axStringAttribute(node, kAXTitleAttribute), !title.isEmpty {
                    texts.append(title)
                }
            } else if role == (kAXGroupRole as String) || role == (kAXWindowRole as String) {
                if let title = axStringAttribute(node, kAXTitleAttribute), !title.isEmpty, appHint == nil {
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
            appHint: appHint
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

    /// Captures a single tiny icon crop from the left side of a live `NotificationCenter` banner window
    /// (used ONLY when Screen Recording is already granted and no local macOS `.app` icon exists, e.g. iPhone Mirroring).
    nonisolated private static func captureBannerIcon(ncPID: pid_t, expectedFrame: CGRect) async -> NSImage? {
        guard ncPID > 0 else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let target = content.windows.first(where: { win in
                win.owningApplication?.processID == ncPID
                    && abs(win.frame.width - expectedFrame.width) < 40
                    && abs(win.frame.height - expectedFrame.height) < 40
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
            // macOS notification banner app icon sits on the left inset (~12–16pt from left, vertically centered, ~38pt square).
            let iconSidePx = min(Int(40 * scale), min(fullImage.width, fullImage.height))
            let cropX = min(max(0, Int(13 * scale)), max(0, fullImage.width - iconSidePx))
            let cropY = max(0, (fullImage.height - iconSidePx) / 2)
            let cropRect = CGRect(x: cropX, y: cropY, width: iconSidePx, height: iconSidePx)
            guard let cropped = fullImage.cropping(to: cropRect) else { return nil }
            return NSImage(cgImage: cropped, size: NSSize(width: 32, height: 32))
        } catch {
            return nil
        }
    }

    // MARK: - Scheme B: usernoted SQLite WAL DispatchSource (Zero Polling, Read-Only)

    private func startDBBackend() {
        stopDBBackend()
        guard let dbPath = Self.locateUserNotedDatabasePath() else {
            hasNotificationDBAccess = false
            return
        }
        resolvedDBPath = dbPath
        guard Self.canOpenReadOnly(dbPath) else {
            hasNotificationDBAccess = false
            return
        }
        hasNotificationDBAccess = true

        // Seed high-water mark asynchronously on `dbQueue` via a `nonisolated` helper so no
        // `@MainActor`-isolated closure ever executes on a background queue under Swift 6.
        let queue = self.dbQueue
        dbInitTask = Task { [weak self] in
            let maxID = await Self.readMaxRecordIDAsync(dbPath: dbPath, queue: queue) ?? 0
            guard !Task.isCancelled, let self, self.mode == .notificationDatabase else { return }
            self.dbHighWaterRecID = maxID
            self.installDBFileWatchers(dbPath: dbPath)
        }
    }

    private func installDBFileWatchers(dbPath: String) {
        let dirPath = (dbPath as NSString).deletingLastPathComponent
        let walPath = dbPath + "-wal"

        // Deliver tiny kernel vnode notifications on `.main` (matches `@MainActor` cleanly; all
        // actual SQLite reads are dispatched off-main via `nonisolated static func fetchNewRecordsAsync`).
        let dirFD = Darwin.open(dirPath, O_EVTONLY)
        if dirFD >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: dirFD,
                eventMask: [.write, .extend, .rename, .attrib],
                queue: .main
            )
            src.setEventHandler { [weak self] in
                self?.scheduleDBIncrementalRead()
            }
            src.setCancelHandler {
                Darwin.close(dirFD)
            }
            src.resume()
            dbDirSource = src
        }

        let walFD = Darwin.open(walPath, O_EVTONLY)
        if walFD >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: walFD,
                eventMask: [.write, .extend, .attrib],
                queue: .main
            )
            src.setEventHandler { [weak self] in
                self?.scheduleDBIncrementalRead()
            }
            src.setCancelHandler {
                Darwin.close(walFD)
            }
            src.resume()
            dbWalSource = src
        }
    }

    private func stopDBBackend() {
        dbInitTask?.cancel()
        dbInitTask = nil
        dbDebounceTask?.cancel()
        dbDebounceTask = nil
        dbDirSource?.cancel()
        dbDirSource = nil
        dbWalSource?.cancel()
        dbWalSource = nil
    }

    private func scheduleDBIncrementalRead() {
        guard mode == .notificationDatabase, let dbPath = resolvedDBPath else { return }
        dbDebounceTask?.cancel()
        let sinceID = dbHighWaterRecID
        dbDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, let self, self.mode == .notificationDatabase else { return }
            let rows = await Self.fetchNewRecordsAsync(dbPath: dbPath, afterRecID: sinceID, queue: self.dbQueue)
            guard !Task.isCancelled, self.mode == .notificationDatabase else { return }
            for row in rows {
                if row.recID > self.dbHighWaterRecID {
                    self.dbHighWaterRecID = row.recID
                }
                let localInstalled: Bool? = row.appIdentifier.flatMap { bid in
                    bid.isEmpty ? nil : (NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) != nil)
                }
                if let item = UserNotedRecordParser.parseRecordPayload(
                    recordID: row.recID,
                    appIdentifier: row.appIdentifier,
                    data: row.data,
                    deliveredTimestamp: row.deliveredDate,
                    isInstalledLocally: localInstalled
                ) {
                    let icon = self.resolveIcon(bundleIdentifier: item.bundleIdentifier, appName: item.appName)
                    self.onNotificationReceived?(item, icon, nil)
                }
            }
        }
    }

    private struct RawDBRecord: Sendable {
        let recID: Int64
        let appIdentifier: String?
        let data: Data
        let deliveredDate: Double?
    }

    nonisolated private static func readMaxRecordIDAsync(
        dbPath: String,
        queue: DispatchQueue
    ) async -> Int64? {
        await withCheckedContinuation { cont in
            queue.async {
                cont.resume(returning: readMaxRecordID(dbPath: dbPath))
            }
        }
    }

    nonisolated private static func fetchNewRecordsAsync(
        dbPath: String,
        afterRecID: Int64,
        queue: DispatchQueue
    ) async -> [RawDBRecord] {
        await withCheckedContinuation { cont in
            queue.async {
                cont.resume(returning: readNewRecords(dbPath: dbPath, afterRecID: afterRecID))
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
        LIMIT 8
        """
        let fallbackSQL = """
        SELECT r.rec_id, a.identifier, r.data, NULL
        FROM record r
        LEFT JOIN app a ON r.app_id = a.app_id
        WHERE r.rec_id > ?
        ORDER BY r.rec_id ASC
        LIMIT 8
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
            guard let blobPtr = sqlite3_column_blob(stmt, 2) else { continue }
            let blobLen = Int(sqlite3_column_bytes(stmt, 2))
            guard blobLen > 0, blobLen <= 512 * 1024 else { continue }
            let data = Data(bytes: blobPtr, count: blobLen)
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

    private func resolveIcon(bundleIdentifier: String?, appName: String) -> NSImage? {
        let cacheKey = (bundleIdentifier?.isEmpty == false ? bundleIdentifier! : appName).lowercased()
        if !cacheKey.isEmpty, let cached = iconCache[cacheKey] {
            return cached
        }

        var resolvedURL: URL?
        if let bid = bundleIdentifier, !bid.isEmpty {
            resolvedURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
        }
        if resolvedURL == nil && !appName.isEmpty {
            let target = appName.lowercased()
            if let running = NSWorkspace.shared.runningApplications.first(where: {
                $0.localizedName?.lowercased() == target
            }), let url = running.bundleURL {
                resolvedURL = url
            } else {
                let candidate = URL(fileURLWithPath: "/Applications/\(appName).app")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    resolvedURL = candidate
                }
            }
        }

        guard let url = resolvedURL else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 32, height: 32)
        if !cacheKey.isEmpty {
            cacheIcon(icon, forKey: cacheKey)
        }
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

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
extension NotchNotificationMonitor {
    // MARK: - Scheme B: usernoted SQLite WAL DispatchSource (Zero Polling, Read-Only)

    func startDBBackend(path dbPath: String) {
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

    func installDBFileWatchers(dbPath: String) {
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

    func attachWALWatcher(walPath: String) {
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

    func cancelPendingIconLoads() {
        iconLoadGeneration &+= 1
        for request in pendingNotificationIcons.values { request.task.cancel() }
        pendingNotificationIcons.removeAll(keepingCapacity: false)
        notificationIconLoader = nil
    }

    func stopDBBackend() {
        dbReader.generation.withLock { $0 &+= 1 }
        cancelPendingIconLoads()
        dbInitTask?.cancel()
        dbInitTask = nil
        dbReadTask?.cancel()
        dbReadTask = nil
        dbPendingRescan = false
        dbHighWaterRecID = nil
        localizedAppCache.removeAll(keepingCapacity: false)
        localizedAppCacheOrder.removeAll(keepingCapacity: false)
        dbDirSource?.cancel()
        dbDirSource = nil
        dbFileSource?.cancel()
        dbFileSource = nil
        dbWalSource?.cancel()
        dbWalSource = nil
    }

    func scheduleDBIncrementalRead() {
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
                    Self.readAndParseNewRecords(dbPath: dbPath, afterRecID: sinceID)
                }
                guard !Task.isCancelled, let rows else { return }
                for row in rows {
                    self.dbHighWaterRecID = row.recID
                    if let item = row.item { self.deliverRecord(item) }
                }
                if rows.count == Self.dbPageSize { continue }
                if !self.dbPendingRescan && !needsCommitCheck { break }
                needsCommitCheck = false
                try? await Task.sleep(for: .milliseconds(30))
                guard !Task.isCancelled else { return }
            }
        }
    }

    func deliverRecord(_ parsedItem: NotchNotificationItem) {
        let bundleID = LocalAppIconLookup.normalizedBundleIdentifier(parsedItem.bundleIdentifier)
        let appInfo = bundleID.flatMap { localizedAppInfo(for: $0) }
        let item = localizedNotificationItem(
            parsedItem,
            localizedName: appInfo?.name,
            isInstalledLocally: appInfo?.url != nil
        )
        let key = Self.iconCacheKey(bundleIdentifier: item.bundleIdentifier, appName: item.appName)
        let cached = iconCache[key]
        // Text can be shown with the built-in placeholder, keeping cold icon loading off the UI executor.
        onNotificationReceived?(item, cached, nil)
        if cached == nil {
            loadNotificationIcon(for: item, key: key, knownURL: appInfo?.url)
        }
    }

    private func localizedAppInfo(for bundleID: String) -> LocalizedAppInfo {
        let key = bundleID.lowercased()
        if let cached = localizedAppCache[key] { return cached }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let name = url.map {
            FileManager.default.displayName(atPath: $0.path)
                .replacingOccurrences(of: ".app", with: "")
        }
        let result = LocalizedAppInfo(url: url, name: name)
        localizedAppCache[key] = result
        localizedAppCacheOrder.append(key)
        if localizedAppCacheOrder.count > Self.maxLocalizedAppCacheEntries {
            let evicted = localizedAppCacheOrder.removeFirst()
            localizedAppCache.removeValue(forKey: evicted)
        }
        return result
    }

    private func localizedNotificationItem(
        _ item: NotchNotificationItem,
        localizedName: String?,
        isInstalledLocally: Bool
    ) -> NotchNotificationItem {
        let fallbackName = item.appName
        let appName = localizedName.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName
        let thirdPartyBundle = item.bundleIdentifier.map { identifier in
            !identifier.isEmpty
                && !identifier.lowercased().hasPrefix("com.apple.")
                && !identifier.lowercased().hasPrefix("_system_center_")
        } ?? false
        return NotchNotificationItem(
            id: item.id,
            source: item.source,
            bundleIdentifier: item.bundleIdentifier,
            appName: appName,
            title: item.title,
            subtitle: item.subtitle,
            body: item.body,
            isMirroredFromPhone: item.isMirroredFromPhone || (!isInstalledLocally && thirdPartyBundle),
            severity: item.severity,
            receivedAt: item.receivedAt,
            expiresAt: item.expiresAt,
            fingerprint: item.fingerprint
        )
    }

    func loadNotificationIcon(
        for item: NotchNotificationItem,
        key: String,
        knownURL: URL?,
        fallbackAppName: String? = nil,
        isPreview: Bool = false
    ) {
        guard isPreview || mode != .off, onIconUpdated != nil, !key.isEmpty else { return }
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
        let generation = iconLoadGeneration
        let bundleIdentifier = item.bundleIdentifier
        let appName = item.appName
        let task = Task { [weak self] in
            let icon = await loader.load(
                bundleIdentifier: bundleIdentifier,
                appName: appName,
                knownURL: knownURL,
                fallbackAppName: fallbackAppName
            )
            guard let self, !Task.isCancelled, iconLoadGeneration == generation else { return }
            guard let request = pendingNotificationIcons.removeValue(forKey: key), let icon else { return }
            cacheIcon(icon, forKey: key)
            for id in request.notificationIDs { onIconUpdated?(id, icon) }
        }
        pendingNotificationIcons[key] = NotificationIconRequest(task: task, notificationIDs: [item.id])
    }

    actor NotificationIconLoader {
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

        func trimIdleCaches() {
            lookup.trimIdleCaches()
        }
    }

    nonisolated static let dbPageSize = 8

    struct RawDBRecord: Sendable {
        let recID: Int64
        let appIdentifier: String?
        let data: Data?
        let deliveredDate: Double?
    }

    struct ParsedDBRecord: Sendable {
        let recID: Int64
        let item: NotchNotificationItem?
    }

    final class DBReader: Sendable {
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

    nonisolated static func readMaxRecordID(dbPath: String) -> Int64? {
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

    nonisolated static func readNewRecords(dbPath: String, afterRecID: Int64) -> [RawDBRecord] {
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

    nonisolated static func readAndParseNewRecords(
        dbPath: String,
        afterRecID: Int64
    ) -> [ParsedDBRecord] {
        readNewRecords(dbPath: dbPath, afterRecID: afterRecID).map { row in
            let item = row.data.flatMap { data in
                UserNotedRecordParser.parseRecordPayload(
                    recordID: row.recID,
                    appIdentifier: row.appIdentifier,
                    data: data,
                    deliveredTimestamp: row.deliveredDate
                )
            }
            return ParsedDBRecord(recID: row.recID, item: item)
        }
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

    nonisolated static func canOpenReadOnly(_ path: String) -> Bool {
        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        Darwin.close(fd)
        return true
    }

    // MARK: - Bounded Local App Icon Resolution

    // Preview surfaces have no live notification backend. Keep icon discovery off the animation path.
    func previewIcon(for item: NotchNotificationItem) -> NSImage? {
        let key = Self.iconCacheKey(bundleIdentifier: item.bundleIdentifier, appName: item.appName)
        if let cached = iconCache[key] { return cached }
        loadNotificationIcon(for: item, key: key, knownURL: nil, isPreview: true)
        return nil
    }

    static func iconCacheKey(bundleIdentifier: String?, appName: String) -> String {
        let identifier = LocalAppIconLookup.normalizedBundleIdentifier(bundleIdentifier) ?? ""
        return (identifier.isEmpty ? appName : identifier).lowercased()
    }

    func cacheIcon(_ image: NSImage, forKey key: String) {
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
struct LocalAppIconLookup {
    var localizedAppURLIndex: [String: URL]?

    mutating func trimIdleCaches() {
        localizedAppURLIndex = nil
    }

    nonisolated static func normalizedBundleIdentifier(_ raw: String?) -> String? {
        guard var id = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        let prefix = "_system_center_:"
        if id.lowercased().hasPrefix(prefix) {
            id = String(id.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return id.isEmpty ? nil : id
    }

    mutating func load(bundleIdentifier: String?, appName: String, knownURL: URL? = nil) -> NSImage? {
        var resolvedURL = knownURL
        var fallbackLiveIcon: NSImage?
        if resolvedURL == nil, let bid = Self.normalizedBundleIdentifier(bundleIdentifier) {
            resolvedURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
            if resolvedURL == nil,
               let running = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first {
                resolvedURL = running.bundleURL
                fallbackLiveIcon = running.icon
            }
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
            }) {
                resolvedURL = running.bundleURL
                fallbackLiveIcon = fallbackLiveIcon ?? running.icon
            }
            if resolvedURL == nil {
                let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
                let fastDirs = [
                    "/Applications", "/System/Applications", "/System/Applications/Utilities",
                    "/System/Library/CoreServices", "/System/Library/CoreServices/Applications", userApps
                ]
                for dir in fastDirs {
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

        if let url = resolvedURL {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 32, height: 32)
            return icon
        }
        if let live = fallbackLiveIcon?.copy() as? NSImage {
            live.size = NSSize(width: 32, height: 32)
            return live
        }
        return nil
    }

    /// Lazily indexes localized display names of installed `.app` bundles (e.g. `"脚本编辑器"` -> `Script Editor.app`,
    /// `"访达"` -> `Finder.app`) so non-running localized macOS apps and system services resolve their native icons.
    private mutating func lookupLocalizedAppURL(named lowercasedName: String) -> URL? {
        if localizedAppURLIndex == nil {
            var index: [String: URL] = [:]
            let fm = FileManager.default
            let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
            let rootDirs = [
                "/Applications",
                "/System/Applications",
                "/System/Applications/Utilities",
                "/System/Library/CoreServices",
                "/System/Library/CoreServices/Applications",
                userApps
            ]
            let nestedRoots: Set<String> = ["/Applications", userApps]
            func registerApp(_ url: URL) {
                let display = fm.displayName(atPath: url.path)
                    .replacingOccurrences(of: ".app", with: "")
                    .lowercased()
                if !display.isEmpty && index[display] == nil { index[display] = url }
                let stem = url.deletingPathExtension().lastPathComponent.lowercased()
                if !stem.isEmpty && index[stem] == nil { index[stem] = url }
                if let bundle = Bundle(url: url) {
                    for key in ["CFBundleDisplayName", "CFBundleName"] {
                        if let name = (bundle.localizedInfoDictionary?[key] as? String
                            ?? bundle.object(forInfoDictionaryKey: key) as? String)?
                            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                           !name.isEmpty, index[name] == nil {
                            index[name] = url
                        }
                    }
                }
            }
            for dir in rootDirs {
                guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for entry in entries {
                    let fullURL = URL(fileURLWithPath: dir).appendingPathComponent(entry)
                    if entry.hasSuffix(".app") {
                        registerApp(fullURL)
                    } else if nestedRoots.contains(dir),
                              let subEntries = try? fm.contentsOfDirectory(atPath: fullURL.path) {
                        for sub in subEntries where sub.hasSuffix(".app") {
                            registerApp(fullURL.appendingPathComponent(sub))
                        }
                    }
                }
            }
            localizedAppURLIndex = index
        }
        return localizedAppURLIndex?[lowercasedName]
    }
}

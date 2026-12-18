import Foundation

/// Origin channel of a Notch Island notification item.
public enum NotchNotificationSource: String, Sendable, Equatable {
    case saum
    case accessibilityBanner
    case notificationDatabase
}

extension NotchNotificationMode {
    package enum Access {
        case none
        case accessibility(Bool)
        case database(path: String?)
    }

    package func activeMode(isIslandEnabled: Bool, isSurfaceActive: Bool) -> Self {
        isIslandEnabled && isSurfaceActive ? self : .off
    }

    package func probeAccess(accessibility: () -> Bool, database: () -> String?) -> Access {
        switch self {
        case .off, .saumOnly: .none
        case .accessibilityBanner: .accessibility(accessibility())
        case .notificationDatabase: .database(path: database())
        }
    }
}

/// Lightweight, normalized notification item rendered in the Notch Island vertical stack.
public struct NotchNotificationItem: Sendable, Identifiable, Equatable {
    public let id: String
    public let source: NotchNotificationSource
    public let bundleIdentifier: String?
    public let appName: String
    public let title: String
    public let subtitle: String?
    public let body: String
    public let isMirroredFromPhone: Bool
    public let severity: HealthLevel?
    public let receivedAt: Date
    public var expiresAt: Date
    public let fingerprint: String

    public init(
        id: String = UUID().uuidString,
        source: NotchNotificationSource,
        bundleIdentifier: String? = nil,
        appName: String,
        title: String,
        subtitle: String? = nil,
        body: String,
        isMirroredFromPhone: Bool = false,
        severity: HealthLevel? = nil,
        receivedAt: Date = Date(),
        expiresAt: Date? = nil,
        fingerprint: String? = nil
    ) {
        let cleanApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSub = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)

        self.id = id
        self.source = source
        self.bundleIdentifier = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appName = cleanApp
        self.title = cleanTitle.isEmpty ? cleanApp : cleanTitle
        self.subtitle = (cleanSub?.isEmpty == false) ? cleanSub : nil
        self.body = cleanBody
        self.isMirroredFromPhone = isMirroredFromPhone
        self.severity = severity
        self.receivedAt = receivedAt
        self.expiresAt = expiresAt ?? receivedAt.addingTimeInterval(NotchNotificationQueue.singleItemLifetime)
        self.fingerprint = fingerprint ?? Self.makeFingerprint(
            bundleIdentifier: bundleIdentifier,
            appName: cleanApp,
            title: cleanTitle,
            body: cleanBody
        )
    }

    public static func makeFingerprint(
        bundleIdentifier: String?,
        appName: String,
        title: String,
        body: String
    ) -> String {
        let origin = (bundleIdentifier?.isEmpty == false ? bundleIdentifier! : appName).lowercased()
        let normTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normBody = body.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(origin)|\(normTitle)|\(normBody)"
    }

    /// Canonical and app-name alias fingerprints so in-process Saum alerts, `usernoted` DB records
    /// (carrying `bundleIdentifier`), and AX banners (carrying only `appName`) deduplicate seamlessly.
    public var dedupeFingerprints: [String] {
        var keys = [fingerprint]
        if bundleIdentifier?.isEmpty == false && !appName.isEmpty {
            let nameKey = Self.makeFingerprint(bundleIdentifier: nil, appName: appName, title: title, body: body)
            if nameKey != fingerprint {
                keys.append(nameKey)
            }
        }
        return keys
    }

    /// Primary headline shown on the top line of a notification row.
    public var displayHeadline: String {
        if !title.isEmpty { return title }
        if !appName.isEmpty { return appName }
        return "Notification"
    }

    /// Optional trailing source tag when `title` differs from `appName` (e.g., chat sender vs app name).
    public var secondaryAppTag: String? {
        guard !appName.isEmpty,
              appName.caseInsensitiveCompare(displayHeadline) != .orderedSame else {
            return nil
        }
        return appName
    }

    /// Combined concise body text (`subtitle · body` when both exist).
    public var displayBody: String {
        if let sub = subtitle, !sub.isEmpty, sub.caseInsensitiveCompare(displayHeadline) != .orderedSame {
            if body.isEmpty { return sub }
            return "\(sub) · \(body)"
        }
        return body
    }
}

/// Deterministic vertical notification stack with burst-accelerated expiration, deduplication,
/// hover pause, and crisp post-hover dismissal.
public struct NotchNotificationQueue: Sendable, Equatable {
    public static let maxVisibleCount = 3
    public static let singleItemLifetime: TimeInterval = 3.2
    public static let twoItemNewLifetime: TimeInterval = 2.6
    public static let burstNewLifetime: TimeInterval = 2.2
    public static let twoItemOlderCap: TimeInterval = 1.7
    public static let burstOlderCap: TimeInterval = 1.25
    public static let postHoverExitCap: TimeInterval = 0.85
    public static let dedupeWindow: TimeInterval = 4.0

    public private(set) var items: [NotchNotificationItem] = []
    public private(set) var isPausedForHover: Bool = false
    private var pausedAt: Date?
    private var recentFingerprints: [String: Date] = [:]
    private var lastFingerprintPruneAt: Date?

    public init() {}

    /// Top-most `maxVisibleCount` notifications (newest first) rendered vertically beneath the notch.
    public var visibleItems: [NotchNotificationItem] {
        Array(items.prefix(Self.maxVisibleCount))
    }

    /// Number of additional active notifications beyond the visible 3-row cap.
    public var overflowCount: Int {
        max(0, items.count - Self.maxVisibleCount)
    }

    public var isEmpty: Bool {
        items.isEmpty
    }

    /// Advances the hidden notification page so the next queued burst becomes visible.
    public mutating func rotateOverflowPage() {
        guard items.count > Self.maxVisibleCount else { return }
        let visiblePage = Array(items.prefix(Self.maxVisibleCount))
        items.removeFirst(Self.maxVisibleCount)
        items.append(contentsOf: visiblePage)
    }

    var recentFingerprintCount: Int {
        recentFingerprints.count
    }

    /// Earliest expiration timestamp among active items (`nil` while paused for hover or empty).
    public var nextExpirationDate: Date? {
        guard !isPausedForHover else { return nil }
        return items.map(\.expiresAt).min()
    }

    /// Inserts a new notification at the top of the vertical stack, deduplicating rapid repeats
    /// and accelerating older items' expiry whenever multiple notifications arrive in a short burst.
    /// Returns `true` when accepted, `false` when deduplicated.
    @discardableResult
    public mutating func enqueue(_ rawItem: NotchNotificationItem, now: Date = Date()) -> Bool {
        pruneRecentFingerprints(now: now)
        let candidateKeys = rawItem.dedupeFingerprints
        for key in candidateKeys {
            if let lastSeen = recentFingerprints[key],
               now.timeIntervalSince(lastSeen) < Self.dedupeWindow {
                return false
            }
        }
        for key in candidateKeys {
            recentFingerprints[key] = now
        }

        if !isPausedForHover {
            _ = pruneExpired(now: now)
        }

        let resultingCount = items.count + 1
        let newLifetime: TimeInterval = {
            if resultingCount <= 1 { return Self.singleItemLifetime }
            if resultingCount == 2 { return Self.twoItemNewLifetime }
            return Self.burstNewLifetime
        }()

        // Accelerate older notifications so burst waves clear briskly instead of lingering on screen.
        if !items.isEmpty {
            let olderCap = resultingCount >= 3 ? Self.burstOlderCap : Self.twoItemOlderCap
            let capDate = now.addingTimeInterval(olderCap)
            for idx in items.indices {
                if items[idx].expiresAt > capDate {
                    items[idx].expiresAt = capDate
                }
            }
        }

        var item = rawItem
        item.expiresAt = now.addingTimeInterval(newLifetime)
        items.insert(item, at: 0)

        // Cap total retained burst queue cleanly to prevent unbounded memory growth during storms.
        if items.count > 12 {
            items.removeLast(items.count - 12)
        }
        return true
    }

    /// Removes all expired items as of `now` (no-op while hovered). Returns removed IDs.
    @discardableResult
    public mutating func pruneExpired(now: Date = Date()) -> [String] {
        guard !isPausedForHover else { return [] }
        let expiredIDs = items.filter { $0.expiresAt <= now }.map(\.id)
        if !expiredIDs.isEmpty {
            items.removeAll { $0.expiresAt <= now }
        }
        return expiredIDs
    }

    /// Freezes all expiration countdowns while the user hovers to read or click a notification.
    public mutating func pauseForHover(at now: Date = Date()) {
        guard !isPausedForHover else { return }
        isPausedForHover = true
        pausedAt = now
    }

    /// Resumes expiration after the cursor leaves, clamping remaining lifetimes to a crisp exit window.
    public mutating func resumeAfterHoverExit(at now: Date = Date()) {
        guard isPausedForHover else { return }
        let freezeDelta = max(0, pausedAt.map { now.timeIntervalSince($0) } ?? 0)
        isPausedForHover = false
        pausedAt = nil

        let exitCap = now.addingTimeInterval(Self.postHoverExitCap)
        for idx in items.indices {
            let shifted = items[idx].expiresAt.addingTimeInterval(freezeDelta)
            items[idx].expiresAt = min(shifted, exitCap)
        }
    }

    /// Dismisses a single notification by ID.
    @discardableResult
    public mutating func dismiss(id: String) -> Bool {
        let before = items.count
        items.removeAll { $0.id == id }
        return items.count != before
    }

    /// Clears the entire stack immediately (e.g. clicking the notch dismiss button or right-clicking).
    public mutating func clearAll() {
        items.removeAll(keepingCapacity: false)
        isPausedForHover = false
        pausedAt = nil
    }

    private mutating func pruneRecentFingerprints(now: Date) {
        guard !recentFingerprints.isEmpty else { return }
        if let lastFingerprintPruneAt,
           now.timeIntervalSince(lastFingerprintPruneAt) < Self.dedupeWindow {
            return
        }
        recentFingerprints = recentFingerprints.filter { now.timeIntervalSince($0.value) < Self.dedupeWindow }
        lastFingerprintPruneAt = now
    }
}

/// Pure parser for Accessibility (`AXUIElement`) text & metadata extracted from macOS `NotificationCenter` banners.
public enum NotificationCenterAXParser {
    private static let ignoredChromeLabels: Set<String> = [
        "close", "options", "clear", "clear all", "reply", "open", "view", "dismiss", "mute",
        "show less", "show more", "notifications", "notification center", "banner",
        "关闭", "选项", "清除", "全部清除", "回复", "打开", "查看", "忽略", "静音",
        "收起", "展开", "通知", "通知中心", "横幅", "更多选项"
    ]

    public struct ExtractedBanner: Sendable, Equatable {
        public let texts: [String]
        public let axDescriptions: [String]
        public let windowSubrole: String?
        public let appHint: String?
        public let identifier: String?
        public let explicitTitle: String?
        public let explicitSubtitle: String?
        public let explicitBody: String?
        public let bannerDescription: String?

        public init(
            texts: [String],
            axDescriptions: [String] = [],
            windowSubrole: String? = nil,
            appHint: String? = nil,
            identifier: String? = nil,
            explicitTitle: String? = nil,
            explicitSubtitle: String? = nil,
            explicitBody: String? = nil,
            bannerDescription: String? = nil
        ) {
            self.texts = texts
            self.axDescriptions = axDescriptions
            self.windowSubrole = windowSubrole
            self.appHint = appHint
            self.identifier = identifier
            self.explicitTitle = explicitTitle
            self.explicitSubtitle = explicitSubtitle
            self.explicitBody = explicitBody
            self.bannerDescription = bannerDescription
        }
    }

    public static func parse(_ banner: ExtractedBanner, now: Date = Date()) -> NotchNotificationItem? {
        // Reject historical Notification Center sidebar entries ("20分钟前", "1小时前", "3m ago", "昨天")
        // so opening the Notification Center drawer never replays stale items as fresh alerts.
        if banner.texts.contains(where: { isHistoricalTimestamp($0) }) {
            return nil
        }

        let cleanExplicitTitle = normalizeText(banner.explicitTitle)
        let cleanExplicitSub = normalizeText(banner.explicitSubtitle)
        let cleanExplicitBody = normalizeText(banner.explicitBody)

        let mirrored = detectPhoneMirroring(
            texts: banner.texts + [banner.bannerDescription ?? ""],
            descriptions: banner.axDescriptions
        )
        let itemID: String = {
            if let rawID = banner.identifier?.trimmingCharacters(in: .whitespacesAndNewlines), !rawID.isEmpty {
                return "ax-\(rawID)"
            }
            return UUID().uuidString
        }()

        // Fast-path for macOS 15/26 structured `AXNotificationCenterBanner` nodes (`id=title` / `id=subtitle` / `id=body`).
        if cleanExplicitTitle != nil || cleanExplicitBody != nil {
            let title = cleanExplicitTitle ?? cleanExplicitBody ?? ""
            let body = (cleanExplicitTitle != nil) ? (cleanExplicitBody ?? "") : ""
            guard !title.isEmpty || !body.isEmpty else { return nil }

            let inferredApp = inferAppName(
                fromBannerDescription: banner.bannerDescription,
                title: title,
                subtitle: cleanExplicitSub,
                body: body
            )
            let appHint = normalizeText(banner.appHint).flatMap { isChromeOrTimestamp($0) ? nil : $0 }
            let appName = inferredApp ?? appHint ?? title

            return NotchNotificationItem(
                id: itemID,
                source: .accessibilityBanner,
                bundleIdentifier: nil,
                appName: appName,
                title: title,
                subtitle: cleanExplicitSub,
                body: body,
                isMirroredFromPhone: mirrored,
                severity: nil,
                receivedAt: now
            )
        }

        var cleaned: [String] = []
        cleaned.reserveCapacity(banner.texts.count)
        var seenLower: Set<String> = []

        for raw in banner.texts {
            guard let trimmed = normalizeText(raw) else { continue }
            guard !isChromeOrTimestamp(trimmed) else { continue }
            let key = trimmed.lowercased()
            if seenLower.insert(key).inserted {
                cleaned.append(trimmed)
            }
        }

        guard !cleaned.isEmpty else { return nil }

        // Resolve appName / title / subtitle / body cleanly across macOS 14–26 banner layouts.
        let appHint = normalizeText(banner.appHint)
        let validAppHint = appHint.flatMap { isChromeOrTimestamp($0) ? nil : $0 }

        let appName: String
        let title: String
        let subtitle: String?
        let body: String

        if cleaned.count == 1 {
            appName = validAppHint ?? cleaned[0]
            title = cleaned[0]
            subtitle = nil
            body = ""
        } else if cleaned.count == 2 {
            appName = validAppHint ?? cleaned[0]
            title = cleaned[0]
            subtitle = nil
            body = cleaned[1]
        } else if cleaned.count == 3 {
            // Common macOS AX order: either [AppName, Title, Body] or [Title, Subtitle, Body]
            if let hint = validAppHint, hint.caseInsensitiveCompare(cleaned[0]) != .orderedSame {
                appName = hint
                title = cleaned[0]
                subtitle = cleaned[1]
                body = cleaned[2]
            } else {
                appName = cleaned[0]
                title = cleaned[1]
                subtitle = nil
                body = cleaned[2]
            }
        } else {
            appName = validAppHint ?? cleaned[0]
            if let hint = validAppHint, hint.caseInsensitiveCompare(cleaned[0]) != .orderedSame {
                title = cleaned[0]
                subtitle = cleaned[1]
                body = cleaned.dropFirst(2).joined(separator: " ")
            } else {
                title = cleaned[1]
                subtitle = cleaned[2]
                body = cleaned.dropFirst(3).joined(separator: " ")
            }
        }

        return NotchNotificationItem(
            id: itemID,
            source: .accessibilityBanner,
            bundleIdentifier: nil,
            appName: appName,
            title: title,
            subtitle: subtitle,
            body: body,
            isMirroredFromPhone: mirrored,
            severity: nil,
            receivedAt: now
        )
    }

    private static func normalizeText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw
            .replacingOccurrences(of: "\u{200E}", with: "")
            .replacingOccurrences(of: "\u{200F}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Extracts the localized application name prefixed by macOS 15/26 on `AXNotificationCenterBanner.AXDescription`
    /// (e.g. `"QQ 好友名, 你好"` -> `"QQ"`, `"脚本编辑器 ProbeTitle, ProbeBody"` -> `"脚本编辑器"`).
    public static func inferAppName(
        fromBannerDescription description: String?,
        title: String,
        subtitle: String?,
        body: String
    ) -> String? {
        guard let desc = normalizeText(description) else { return nil }
        let anchors = [title, subtitle, body].compactMap { normalizeText($0) }.filter { !$0.isEmpty }
        for anchor in anchors {
            if let range = desc.range(of: anchor) {
                var prefix = String(desc[..<range.lowerBound])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ",，:：-·")))
                // Strip trailing iPhone mirroring suffixes if present before the title.
                for suffix in ["来自 iPhone", "来自iPhone", "来自 iPad", "来自iPad", "from iPhone", "from iPad"] {
                    if prefix.localizedCaseInsensitiveContains(suffix),
                       let r = prefix.range(of: suffix, options: .caseInsensitive) {
                        prefix = String(prefix[..<r.lowerBound])
                            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ",，:：-·")))
                    }
                }
                if !prefix.isEmpty && prefix.count <= 48 && !isChromeOrTimestamp(prefix) {
                    return prefix
                }
            }
        }
        return nil
    }

    public static func isHistoricalTimestamp(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return false }
        if lower == "昨天" || lower == "yesterday" { return true }
        for suffix in ["分钟前", "小时前", "天前", "周前"] {
            if lower.hasSuffix(suffix) {
                let prefix = lower.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty && prefix.allSatisfy(\.isNumber) {
                    return true
                }
            }
        }
        for suffix in ["m ago", "h ago", "d ago", "w ago"] {
            if lower.hasSuffix(suffix) {
                let prefix = lower.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty && prefix.allSatisfy(\.isNumber) {
                    return true
                }
            }
        }
        return false
    }

    static func isChromeOrTimestamp(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        if ignoredChromeLabels.contains(lower) { return true }

        // Relative notification timestamps ("刚刚", "3分钟前", "1小时前", "now", "3m ago", "2h ago")
        if lower == "刚刚" || lower == "现在" || lower == "now" || lower == "just now" {
            return true
        }
        if lower.hasSuffix("分钟前") || lower.hasSuffix("小时前") || lower.hasSuffix("秒前") {
            let prefix = lower
                .replacingOccurrences(of: "分钟前", with: "")
                .replacingOccurrences(of: "小时前", with: "")
                .replacingOccurrences(of: "秒前", with: "")
                .trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty && prefix.allSatisfy(\.isNumber) {
                return true
            }
        }
        if lower.hasSuffix("m ago") || lower.hasSuffix("h ago") || lower.hasSuffix("s ago") {
            let prefix = lower.dropLast(5).trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty && prefix.allSatisfy(\.isNumber) {
                return true
            }
        }
        return false
    }

    private static func detectPhoneMirroring(texts: [String], descriptions: [String]) -> Bool {
        let haystack = (texts + descriptions).joined(separator: " ").lowercased()
        if haystack.contains("from iphone")
            || haystack.contains("from ipad")
            || haystack.contains("from another device")
            || haystack.contains("来自 iphone")
            || haystack.contains("来自iphone")
            || haystack.contains("来自 ipad")
            || haystack.contains("来自ipad")
            || haystack.contains("来自其他设备")
            || haystack.contains("iphone mirroring")
            || haystack.contains("iphone 镜像")
            || haystack.contains("continuitynotification") {
            return true
        }
        return false
    }
}

/// Pure binary-plist parser for macOS `usernoted` `db2/db` `record.data` payloads (Scheme B).
public enum UserNotedRecordParser {
    public static func parseRecordPayload(
        recordID: Int64,
        appIdentifier: String?,
        data: Data,
        deliveredTimestamp: Double?,
        isInstalledLocally: Bool? = nil,
        now: Date = Date()
    ) -> NotchNotificationItem? {
        guard !data.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }

        let req = (plist["req"] as? [String: Any]) ?? plist
        let rawTitle = (req["titl"] as? String) ?? (req["title"] as? String) ?? ""
        let rawSub = (req["subt"] as? String) ?? (req["subtitle"] as? String)
        let rawBody = (req["body"] as? String) ?? ""

        let cleanTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSub = rawSub?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanTitle.isEmpty || !cleanBody.isEmpty || (cleanSub?.isEmpty == false) else {
            return nil
        }

        let bundleID = nonEmpty(appIdentifier)
            ?? nonEmpty(plist["app"] as? String)
            ?? nonEmpty(req["app"] as? String)

        let mirrored = detectPhoneMirroring(
            plist: plist,
            req: req,
            bundleIdentifier: bundleID,
            isInstalledLocally: isInstalledLocally
        )
        let appName = friendlyAppName(fromBundleIdentifier: bundleID, fallbackTitle: cleanTitle)

        let receivedDate: Date = {
            if let ts = deliveredTimestamp, ts > 0 {
                return Date(timeIntervalSinceReferenceDate: ts)
            }
            return now
        }()

        return NotchNotificationItem(
            id: "usernoted-\(recordID)",
            source: .notificationDatabase,
            bundleIdentifier: bundleID,
            appName: appName,
            title: cleanTitle.isEmpty ? appName : cleanTitle,
            subtitle: cleanSub,
            body: cleanBody,
            isMirroredFromPhone: mirrored,
            severity: nil,
            receivedAt: receivedDate
        )
    }

    public static func friendlyAppName(fromBundleIdentifier bundleID: String?, fallbackTitle: String) -> String {
        guard let bid = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !bid.isEmpty else {
            return fallbackTitle.isEmpty ? "Notification" : fallbackTitle
        }
        let segments = bid.split(separator: ".").map(String.init)
        if let last = segments.last, !last.isEmpty {
            let lower = last.lowercased()
            let genericTails: Set<String> = ["app", "mac", "macos", "desktop", "client", "ios", "iphone"]
            if genericTails.contains(lower), segments.count >= 2 {
                return prettifyIdentifierToken(segments[segments.count - 2])
            }
            return prettifyIdentifierToken(last)
        }
        return bid
    }

    private static func prettifyIdentifierToken(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        if raw.contains(where: \.isUppercase) {
            return raw
        }
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }

    private static func detectPhoneMirroring(
        plist: [String: Any],
        req: [String: Any],
        bundleIdentifier: String?,
        isInstalledLocally: Bool?
    ) -> Bool {
        if let srce = (plist["srce"] as? String) ?? (req["srce"] as? String),
           srce.lowercased().contains("iphone")
            || srce.lowercased().contains("ipad")
            || srce.lowercased().contains("continuity") {
            return true
        }
        if let orig = (plist["orig"] as? String) ?? (req["orig"] as? String),
           orig.lowercased().contains("iphone")
            || orig.lowercased().contains("ipad")
            || orig.lowercased().contains("ios") {
            return true
        }
        if let mirroredFlag = (plist["mirrored"] as? Bool) ?? (req["mirrored"] as? Bool), mirroredFlag {
            return true
        }
        if let bid = bundleIdentifier?.lowercased(),
           bid.contains("continuity") || bid.hasPrefix("com.apple.iphone.") {
            return true
        }
        // Inspect nested userInfo / continuity markers if present.
        if let userInfo = (req["user"] as? [String: Any]) ?? (plist["user"] as? [String: Any]) {
            for key in userInfo.keys {
                let lower = key.lowercased()
                if lower.contains("iphone") || lower.contains("ipad") || lower.contains("mirrored") || lower.contains("continuity") {
                    return true
                }
            }
        }
        // A third-party bundle identifier that is not installed on this Mac strongly indicates an iPhone/iPad mirrored app.
        if let installed = isInstalledLocally, !installed,
           let bid = bundleIdentifier?.lowercased(),
           !bid.isEmpty,
           !bid.hasPrefix("com.apple."),
           !bid.hasPrefix("_system_center_") {
            return true
        }
        return false
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

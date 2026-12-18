import Foundation

// MARK: - Release Version & Update Channels

/// Release update channel selectable in General settings.
public enum UpdateChannel: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Stable releases only (`draft == false && prerelease == false`).
    case stable
    /// Includes GitHub pre-releases (`beta`, `rc`) alongside newer stable releases.
    case beta

    public var id: String { rawValue }
}

/// Semantic version parsed from Git tags (`v1.0.0`, `v1.1.0-beta.1`) or `CFBundleShortVersionString`,
/// paired with optional Apple-style release codename display (e.g. `Primrose 1.0`, `Primrose 1.1-beta.1`).
public struct AppVersionInfo: Equatable, Hashable, Comparable, Sendable {
    public static let fallbackShortVersion = "1.1.0"
    public static let fallbackCodename = "Camellia"
    public static let fallbackBuildNumber = "24"

    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int = 0, prerelease: String? = nil) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
        let trimmed = prerelease?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.prerelease = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    /// Parses strings like `"1.0.0"`, `"v1.0.0"`, `"v1.1.0-beta.1"`, or `"1.0"`.
    public init?(parsing raw: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        // Strip optional SemVer build metadata (`+build`).
        if let plusIndex = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plusIndex])
        }

        let corePart: String
        let prereleasePart: String?
        if let dashIndex = cleaned.firstIndex(of: "-") {
            corePart = String(cleaned[..<dashIndex])
            let suffix = String(cleaned[cleaned.index(after: dashIndex)...])
            guard !suffix.isEmpty else { return nil }
            prereleasePart = suffix
        } else {
            corePart = cleaned
            prereleasePart = nil
        }

        let components = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 2 || components.count == 3 else { return nil }
        guard let maj = Int(components[0]), maj >= 0,
              let min = Int(components[1]), min >= 0 else {
            return nil
        }
        let pat: Int
        if components.count == 3 {
            guard let parsedPatch = Int(components[2]), parsedPatch >= 0 else { return nil }
            pat = parsedPatch
        } else {
            pat = 0
        }

        self.major = maj
        self.minor = min
        self.patch = pat
        self.prerelease = prereleasePart
    }

    public var isPrerelease: Bool {
        prerelease != nil
    }

    /// Canonical numeric SemVer string (`1.0.0`, `1.1.0-beta.1`).
    public var semanticVersion: String {
        let base = "\(major).\(minor).\(patch)"
        if let prerelease {
            return "\(base)-\(prerelease)"
        }
        return base
    }

    /// Canonical Git tag (`v1.0.0`, `v1.1.0-beta.1`).
    public var canonicalTag: String {
        "v\(semanticVersion)"
    }

    /// Concise minor-focused numeric string used next to a codename (`1.0`, `1.1`, `1.0.1`, `1.1-beta.1`).
    public var shortDisplayNumber: String {
        let base = patch == 0 ? "\(major).\(minor)" : "\(major).\(minor).\(patch)"
        if let prerelease {
            return "\(base)-\(prerelease)"
        }
        return base
    }

    /// Formats the user-facing display label, e.g. `"Primrose 1.0"` or `"Primrose 1.1-beta.1"`,
    /// falling back to `"v0.7.1"` when no codename is attached.
    public func displayName(codename: String?) -> String {
        if let trimmed = codename?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return "\(trimmed) \(shortDisplayNumber)"
        }
        return canonicalTag
    }

    /// Extracts a release codename (e.g. `"Primrose"`) from a GitHub Release title such as
    /// `"Saum Primrose 1.0 (v1.0.0) — The Edge, refined."` or `"Saum Primrose 1.1-beta.1"`.
    public static func extractCodename(fromReleaseTitle title: String?) -> String? {
        guard let title else { return nil }
        let primaryClause = title
            .components(separatedBy: "—").first?
            .components(separatedBy: " - ").first ?? title
        let tokens = primaryClause.split(whereSeparator: { $0.isWhitespace })
        for rawToken in tokens {
            let token = String(rawToken).trimmingCharacters(in: CharacterSet(charactersIn: "()[]·•:,"))
            guard token.count >= 3 else { continue }
            let lower = token.lowercased()
            if lower == "saum" || lower == "release" || lower == "version" || lower == "macos" {
                continue
            }
            if lower.hasPrefix("v"), lower.dropFirst().first?.isNumber == true {
                continue
            }
            if token.first?.isLetter == true,
               token.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-") }) {
                return token
            }
        }
        return nil
    }

    public static func < (lhs: AppVersionInfo, rhs: AppVersionInfo) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (nil, .some):
            // Stable release is newer than any pre-release of the same major.minor.patch.
            return false
        case (.some, nil):
            return true
        case (.some(let lPre), .some(let rPre)):
            let lParts = lPre.split(separator: ".")
            let rParts = rPre.split(separator: ".")
            let count = min(lParts.count, rParts.count)
            for idx in 0..<count {
                let lp = lParts[idx]
                let rp = rParts[idx]
                if lp == rp { continue }
                if let li = Int(lp), let ri = Int(rp) {
                    return li < ri
                }
                if Int(lp) != nil { return true }
                if Int(rp) != nil { return false }
                return lp.localizedStandardCompare(rp) == .orderedAscending
            }
            return lParts.count < rParts.count
        }
    }
}

/// Snapshot of the currently running app bundle's version metadata.
public struct InstalledReleaseInfo: Equatable, Sendable {
    public let version: AppVersionInfo
    public let codename: String?
    public let buildNumber: String
    public let displayVersion: String

    public init(version: AppVersionInfo, codename: String?, buildNumber: String, displayVersion: String) {
        self.version = version
        self.codename = codename
        self.buildNumber = buildNumber
        self.displayVersion = displayVersion
    }

    public static func fromBundle(_ bundle: Bundle = .main) -> InstalledReleaseInfo {
        let info = bundle.infoDictionary ?? [:]
        let rawShort = (info["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedVersion = rawShort.flatMap(AppVersionInfo.init(parsing:))
            ?? AppVersionInfo(parsing: AppVersionInfo.fallbackShortVersion)!
        let build = (info["CFBundleVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBuild = (build?.isEmpty == false) ? build! : AppVersionInfo.fallbackBuildNumber

        let rawCodename = (info["SaumReleaseCodename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let codename: String? = (rawCodename?.isEmpty == false)
            ? rawCodename
            : (rawShort == nil ? AppVersionInfo.fallbackCodename : nil)

        let rawDisplay = (info["SaumReleaseDisplayVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = (rawDisplay?.isEmpty == false)
            ? rawDisplay!
            : parsedVersion.displayName(codename: codename)

        return InstalledReleaseInfo(
            version: parsedVersion,
            codename: codename,
            buildNumber: resolvedBuild,
            displayVersion: display
        )
    }
}

// MARK: - GitHub Releases Payload & Update Evaluator

public struct GitHubReleaseAsset: Decodable, Equatable, Sendable {
    public let name: String
    public let browserDownloadURL: String
    public let size: Int64

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }

    public init(name: String, browserDownloadURL: String, size: Int64) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
    }
}

public struct GitHubReleasePayload: Decodable, Equatable, Sendable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let draft: Bool
    public let prerelease: Bool
    public let htmlURL: String
    public let publishedAt: String?
    public let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case draft
        case prerelease
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case assets
    }

    public init(
        tagName: String,
        name: String? = nil,
        body: String? = nil,
        draft: Bool = false,
        prerelease: Bool = false,
        htmlURL: String,
        publishedAt: String? = nil,
        assets: [GitHubReleaseAsset] = []
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.draft = draft
        self.prerelease = prerelease
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.assets = assets
    }
}

/// Verified update candidate selected from GitHub Releases for the current architecture and channel.
public struct AppUpdateCandidate: Equatable, Sendable {
    public let tagName: String
    public let version: AppVersionInfo
    public let codename: String?
    public let displayVersion: String
    public let isPrerelease: Bool
    public let publishedAt: Date?
    public let releaseNotesSummary: String
    public let releasePageURL: URL
    public let dmgDownloadURL: URL?
    public let dmgFilename: String?
    public let dmgSizeBytes: Int64?

    public init(
        tagName: String,
        version: AppVersionInfo,
        codename: String?,
        displayVersion: String,
        isPrerelease: Bool,
        publishedAt: Date?,
        releaseNotesSummary: String,
        releasePageURL: URL,
        dmgDownloadURL: URL?,
        dmgFilename: String?,
        dmgSizeBytes: Int64?
    ) {
        self.tagName = tagName
        self.version = version
        self.codename = codename
        self.displayVersion = displayVersion
        self.isPrerelease = isPrerelease
        self.publishedAt = publishedAt
        self.releaseNotesSummary = releaseNotesSummary
        self.releasePageURL = releasePageURL
        self.dmgDownloadURL = dmgDownloadURL
        self.dmgFilename = dmgFilename
        self.dmgSizeBytes = dmgSizeBytes
    }
}

/// Pure, zero-I/O release selection, architecture DMG matching, URL validation, and throttling logic.
public enum AppUpdateEvaluator {
    public static let githubOwner = "XiNian-dada"
    public static let githubRepo = "Saum"
    public static let releasesEndpoint = URL(string: "https://api.github.com/repos/XiNian-dada/Saum/releases?per_page=15")!
    public static let releasesPageURL = URL(string: "https://github.com/XiNian-dada/Saum/releases")!
    public static let automaticCheckInterval: TimeInterval = 24 * 60 * 60

    public static var currentArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    public static func shouldPerformAutomaticCheck(
        enabled: Bool,
        lastCheckedAt: Date?,
        now: Date = Date(),
        minimumInterval: TimeInterval = automaticCheckInterval
    ) -> Bool {
        guard enabled else { return false }
        guard let lastCheckedAt else { return true }
        return now.timeIntervalSince(lastCheckedAt) >= minimumInterval
    }

    public static func selectUpdate(
        from releases: [GitHubReleasePayload],
        currentVersion: AppVersionInfo,
        channel: UpdateChannel,
        architecture: String = currentArchitecture,
        skippedTag: String? = nil,
        ignoreSkipped: Bool = false
    ) -> AppUpdateCandidate? {
        var best: (version: AppVersionInfo, release: GitHubReleasePayload, isPre: Bool)?

        for release in releases {
            guard !release.draft else { continue }
            guard let version = AppVersionInfo(parsing: release.tagName) else { continue }
            let isPre = release.prerelease || version.isPrerelease
            if channel == .stable && isPre { continue }
            guard version > currentVersion else { continue }
            guard sanitizedGitHubURL(from: release.htmlURL) != nil else { continue }

            if let existing = best {
                if version > existing.version {
                    best = (version, release, isPre)
                }
            } else {
                best = (version, release, isPre)
            }
        }

        guard let chosen = best else { return nil }
        if !ignoreSkipped, let skippedTag, skippedTag == chosen.release.tagName {
            return nil
        }
        guard let pageURL = sanitizedGitHubURL(from: chosen.release.htmlURL) else { return nil }

        let matchedAsset = matchingDMGAsset(in: chosen.release.assets, architecture: architecture)
        let dmgURL = matchedAsset.flatMap { sanitizedGitHubURL(from: $0.browserDownloadURL) }
        let codename = AppVersionInfo.extractCodename(fromReleaseTitle: chosen.release.name)
        let display = chosen.version.displayName(codename: codename)

        return AppUpdateCandidate(
            tagName: chosen.release.tagName,
            version: chosen.version,
            codename: codename,
            displayVersion: display,
            isPrerelease: chosen.isPre,
            publishedAt: parseISO8601Date(chosen.release.publishedAt),
            releaseNotesSummary: summarizeReleaseNotes(chosen.release.body),
            releasePageURL: pageURL,
            dmgDownloadURL: dmgURL,
            dmgFilename: dmgURL != nil ? matchedAsset?.name : nil,
            dmgSizeBytes: dmgURL != nil ? matchedAsset?.size : nil
        )
    }

    /// Accepts only HTTPS links hosted on GitHub or GitHub's official release-asset CDNs.
    public static func sanitizedGitHubURL(from raw: String) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return nil
        }
        if host == "github.com" || host == "objects.githubusercontent.com" || host == "release-assets.githubusercontent.com" {
            return url
        }
        if host.hasSuffix(".githubusercontent.com") {
            return url
        }
        return nil
    }

    /// Strips release boilerplate (`Downloads`, `SHA-256 Checksums`, CI footers, fenced code blocks)
    /// into a compact, readable summary for the Settings update card.
    public static func summarizeReleaseNotes(
        _ body: String?,
        maxLines: Int = 8,
        maxCharacters: Int = 520
    ) -> String {
        guard let body else { return "" }
        let normalized = body.replacingOccurrences(of: "\r\n", with: "\n")
        var lines: [String] = []
        var inCodeFence = false

        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence { continue }
            if trimmed.isEmpty { continue }

            let lower = trimmed.lowercased()
            if lower.hasPrefix("### downloads") || lower.hasPrefix("## downloads")
                || lower.hasPrefix("### sha-256") || lower.hasPrefix("## sha-256")
                || lower.hasPrefix("> built & verified") {
                break
            }
            // Skip redundant top title echoing the app name.
            if lower.hasPrefix("## saum ") || lower.hasPrefix("# saum ") {
                continue
            }

            let cleaned = trimmed
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
            lines.append(cleaned)
            if lines.count >= maxLines {
                break
            }
        }

        let joined = lines.joined(separator: "\n")
        guard joined.count > maxCharacters else { return joined }
        let endIdx = joined.index(joined.startIndex, offsetBy: max(1, maxCharacters - 1))
        return String(joined[..<endIdx]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    private static func matchingDMGAsset(in assets: [GitHubReleaseAsset], architecture: String) -> GitHubReleaseAsset? {
        let archLower = architecture.lowercased()
        let archToken = "-macos-\(archLower).dmg"
        if let exact = assets.first(where: { $0.name.lowercased().hasSuffix(archToken) }) {
            return exact
        }
        if let loose = assets.first(where: {
            let lower = $0.name.lowercased()
            return lower.hasSuffix(".dmg") && lower.contains(archLower)
        }) {
            return loose
        }
        return nil
    }

    /// Accepts GitHub timestamps with fractional seconds or the older whole-second form.
    private static func parseISO8601Date(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = formatter.date(from: raw) {
            return parsed
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }
}

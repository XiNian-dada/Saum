import Darwin
import Foundation

// MARK: - Launchd Startup Agent & Daemon Models

/// Launchd plist directory scope.
public enum StartupScope: String, Sendable, Equatable {
    case userAgent
    case globalAgent
    case globalDaemon

    public var domain: StartupDomain { self == .globalDaemon ? .system : .gui }

    public var displayName: String {
        localizedDisplayName(language: .system)
    }

    public func localizedDisplayName(language: AppLanguage = .system) -> String {
        switch self {
        case .userAgent: return L10n.string("startup.scope.user", language: language)
        case .globalAgent: return L10n.string("startup.scope.global_agent", language: language)
        case .globalDaemon: return L10n.string("startup.scope.daemon", language: language)
        }
    }
}

/// Target `launchctl` service domain (`gui/<uid>` vs privileged `system`).
public enum StartupDomain: Hashable, Sendable {
    case gui
    case system

    public func target(userID: UInt32) -> String {
        self == .system ? "system" : "gui/\(userID)"
    }
}

public enum StartupRuntimeState: Sendable, Equatable {
    case unknown
    case notLoaded
    case loaded
    case running

    public func localizedLabel(language: AppLanguage = .system) -> String {
        let key: String
        switch self {
        case .unknown: key = "startup.badge.runtime_unknown"
        case .notLoaded: key = "startup.badge.idle"
        case .loaded: key = "startup.badge.loaded"
        case .running: key = "startup.badge.running"
        }
        return L10n.string(key, language: language)
    }
}

public enum StartupEnablement: Sendable, Equatable {
    case unknown
    case enabled
    case disabled

    public func localizedLabel(language: AppLanguage = .system) -> String? {
        switch self {
        case .enabled: return nil
        case .disabled: return L10n.string("startup.badge.disabled", language: language)
        case .unknown: return L10n.string("startup.badge.enablement_unknown", language: language)
        }
    }
}

/// Diagnosed startup configuration or runtime issue.
/// Note: `launchd` reports `-9` (`SIGKILL`) during normal Jetsam/idle-exit reclamation of XPC/agent
/// services, so `.nonZeroExit(-9)` is intentionally treated as `.healthy` rather than a warning.
public enum StartupIssue: Sendable, Equatable {
    case none
    case crashLoop(runs: Int, exitCode: Int)
    case brokenPlist(reason: String)
    case missingExecutable(path: String)
    case nonZeroExit(code: Int)

    public var hasProblem: Bool {
        severity != .healthy
    }

    /// launchctl reports signal termination as a negative status. Keep the signal distinct from an exit code.
    public static func exitDescription(_ code: Int, language: AppLanguage) -> String {
        if code == -Int(SIGPIPE) { return L10n.string("startup.exit.sigpipe", language: language) }
        if code < 0 { return L10n.format("startup.exit.signal_fmt", language: language, code.magnitude) }
        return L10n.format("startup.badge.exit_fmt", language: language, code)
    }

    public var severity: HealthLevel {
        switch self {
        case .none: return .healthy
        case .crashLoop: return .critical
        case .brokenPlist, .missingExecutable: return .warning
        case .nonZeroExit(let code): return code == -9 ? .healthy : .warning
        }
    }
}

/// Inspected LaunchAgent or LaunchDaemon item.
public struct StartupItem: Sendable, Identifiable, Equatable {
    public let id: String
    public let label: String
    public let scope: StartupScope
    public let plistPath: String
    public let executablePath: String?
    public let runtimeState: StartupRuntimeState
    public let pid: Int32?
    public let enablement: StartupEnablement
    public let lastExitCode: Int?
    public let runs: Int?
    public let keepAlive: Bool
    public let runAtLoad: Bool
    public let issue: StartupIssue
    public let isThirdParty: Bool

    public var domain: StartupDomain { scope.domain }
    public var isSMCHelper: Bool { domain == .system && label == SMCHelperProtocol.helperLabel }
    public var hasSMCHelperExitIssue: Bool {
        guard isSMCHelper else { return false }
        switch issue {
        case .crashLoop, .nonZeroExit: return issue.hasProblem
        default: return false
        }
    }
    public var isLoaded: Bool { runtimeState == .loaded || runtimeState == .running }
    public var isRunning: Bool { runtimeState == .running }
    public var isDisabled: Bool { enablement == .disabled }

    public init(
        id: String,
        label: String,
        scope: StartupScope,
        plistPath: String,
        executablePath: String?,
        isLoaded: Bool,
        isRunning: Bool,
        pid: Int32?,
        isDisabled: Bool,
        lastExitCode: Int?,
        runs: Int?,
        keepAlive: Bool,
        runAtLoad: Bool,
        issue: StartupIssue,
        isThirdParty: Bool
    ) {
        self.init(
            id: id,
            label: label,
            scope: scope,
            plistPath: plistPath,
            executablePath: executablePath,
            runtimeState: isRunning ? .running : (isLoaded ? .loaded : .notLoaded),
            pid: pid,
            enablement: isDisabled ? .disabled : .enabled,
            lastExitCode: lastExitCode,
            runs: runs,
            keepAlive: keepAlive,
            runAtLoad: runAtLoad,
            issue: issue,
            isThirdParty: isThirdParty
        )
    }

    public init(
        id: String,
        label: String,
        scope: StartupScope,
        plistPath: String,
        executablePath: String?,
        runtimeState: StartupRuntimeState,
        pid: Int32?,
        enablement: StartupEnablement,
        lastExitCode: Int?,
        runs: Int?,
        keepAlive: Bool,
        runAtLoad: Bool,
        issue: StartupIssue,
        isThirdParty: Bool
    ) {
        self.id = id
        self.label = label
        self.scope = scope
        self.plistPath = plistPath
        self.executablePath = executablePath
        self.runtimeState = runtimeState
        self.pid = pid
        self.enablement = enablement
        self.lastExitCode = lastExitCode
        self.runs = runs
        self.keepAlive = keepAlive
        self.runAtLoad = runAtLoad
        self.issue = issue
        self.isThirdParty = isThirdParty
    }

    public var canToggleInUserDomain: Bool {
        domain == .gui && enablement != .unknown
    }

    public struct DisplayIdentity: Sendable, Equatable {
        public let title: String
        public let identifier: String?
        public let disambiguator: String?

        public init(title: String, identifier: String?, disambiguator: String?) {
            self.title = title
            self.identifier = identifier
            self.disambiguator = disambiguator
        }
    }

    /// Resolves the friendly app title (if inside an `.app` bundle) plus the underlying launchd label.
    public var baseDisplayIdentity: (title: String, identifier: String?) {
        if let exec = executablePath {
            let parts = exec.split(separator: "/")
            if let appPart = parts.first(where: { $0.hasSuffix(".app") }) {
                let appName = String(appPart.dropLast(4))
                if !appName.isEmpty && appName.caseInsensitiveCompare(label) != .orderedSame {
                    return (appName, label)
                }
            }
        }
        return (label, nil)
    }

    /// Resolves display identities for a list of startup items, adding a compact suffix from `label`
    /// ONLY when multiple items share the same display title with distinct launchd labels.
    public static func resolvedDisplayIdentities(for items: [StartupItem], language: AppLanguage = .system) -> [String: DisplayIdentity] {
        var bases: [String: (title: String, identifier: String?)] = [:]
        bases.reserveCapacity(items.count)
        var groupsByTitle: [String: [StartupItem]] = [:]

        for item in items {
            let base: (title: String, identifier: String?) = item.isSMCHelper
                ? (L10n.string("startup.smc_helper", language: language), item.label)
                : item.baseDisplayIdentity
            bases[item.id] = base
            groupsByTitle[base.title.lowercased(), default: []].append(item)
        }

        var result: [String: DisplayIdentity] = [:]
        result.reserveCapacity(items.count)

        for (_, group) in groupsByTitle {
            let uniqueLabels = Set(group.map { $0.label.lowercased() })
            guard group.count > 1, uniqueLabels.count > 1 else {
                for item in group {
                    let base = bases[item.id] ?? (item.label, nil)
                    result[item.id] = DisplayIdentity(title: base.title, identifier: base.identifier, disambiguator: nil)
                }
                continue
            }

            let tokenized: [(item: StartupItem, segments: [String])] = group.map { item in
                let stripped = item.label.hasSuffix(".plist") ? String(item.label.dropLast(6)) : item.label
                let segs = stripped.split(separator: ".").map(String.init)
                return (item, segs)
            }

            var commonPrefixCount = 0
            if let first = tokenized.first?.segments {
                let minLen = tokenized.map(\.segments.count).min() ?? 0
                while commonPrefixCount < minLen {
                    let candidate = first[commonPrefixCount].lowercased()
                    if tokenized.allSatisfy({ $0.segments[commonPrefixCount].lowercased() == candidate }) {
                        commonPrefixCount += 1
                    } else {
                        break
                    }
                }
            }

            let lastSegCounts: [String: Int] = tokenized.reduce(into: [:]) { acc, entry in
                if let last = entry.segments.last?.lowercased() {
                    acc[last, default: 0] += 1
                }
            }

            for (item, segs) in tokenized {
                let base = bases[item.id] ?? (item.label, nil)
                let suffix: String
                if commonPrefixCount > 0 {
                    let tail = segs.dropFirst(commonPrefixCount).joined(separator: ".")
                    if !tail.isEmpty {
                        suffix = tail
                    } else if let last = segs.last, !last.isEmpty {
                        suffix = last
                    } else {
                        suffix = item.label
                    }
                } else if let last = segs.last,
                          !last.isEmpty,
                          (lastSegCounts[last.lowercased()] ?? 0) == 1,
                          last.caseInsensitiveCompare(base.title) != .orderedSame {
                    suffix = last
                } else {
                    suffix = item.label
                }

                result[item.id] = DisplayIdentity(
                    title: base.title,
                    identifier: base.identifier,
                    disambiguator: suffix.isEmpty ? nil : suffix
                )
            }
        }

        return result
    }
}

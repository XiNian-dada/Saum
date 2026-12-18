import Foundation

// MARK: - Network Port, Log, Developer Cache & Partial Audit Models

/// The scope of the local socket binding. Network reachability also depends on routing and firewall rules.
public enum TCPListenerBindingScope: Sendable, Equatable {
    case loopback
    case wildcard
    case interface
    case unknown

    public var includesNonLoopback: Bool { self == .wildcard || self == .interface }

    public func localizedLabel(language: AppLanguage = .system) -> String {
        let key: String
        switch self {
        case .loopback: key = "ports.badge.local"
        case .wildcard: key = "ports.badge.wildcard"
        case .interface: key = "ports.badge.interface"
        case .unknown: key = "ports.badge.unknown"
        }
        return L10n.string(key, language: language)
    }
}

/// Active TCP listening socket reported by `lsof`, enriched with Darwin process display name resolution.
public struct ListeningPort: Sendable, Identifiable, Equatable {
    public let id: String
    public let command: String
    public let rawCommand: String
    public let hasReliableName: Bool
    public let pid: Int32
    public let user: String
    public let protocolVersion: String
    public let address: String
    public let port: Int
    public let bindingScope: TCPListenerBindingScope
    public let isExpectedSystemService: Bool

    public var isExposedToNetwork: Bool { bindingScope.includesNonLoopback }
    public var needsNetworkWarning: Bool { isExposedToNetwork && !isExpectedSystemService }

    public init(
        id: String,
        command: String,
        rawCommand: String? = nil,
        hasReliableName: Bool = true,
        pid: Int32,
        user: String,
        protocolVersion: String,
        address: String,
        port: Int,
        isExpectedSystemService: Bool
    ) {
        self.id = id
        self.command = command
        self.rawCommand = rawCommand ?? command
        self.hasReliableName = hasReliableName
        self.pid = pid
        self.user = user
        self.protocolVersion = protocolVersion
        self.address = address
        self.port = port
        self.bindingScope = NetworkLogAuditor.bindingScope(for: address)
        self.isExpectedSystemService = isExpectedSystemService
    }

    @available(*, deprecated, message: "TCP binding scope is derived from the listener address.")
    public init(
        id: String,
        command: String,
        rawCommand: String? = nil,
        hasReliableName: Bool = true,
        pid: Int32,
        user: String,
        protocolVersion: String,
        address: String,
        port: Int,
        isExposedToNetwork _: Bool,
        isExpectedSystemService: Bool
    ) {
        self.init(
            id: id,
            command: command,
            rawCommand: rawCommand,
            hasReliableName: hasReliableName,
            pid: pid,
            user: user,
            protocolVersion: protocolVersion,
            address: address,
            port: port,
            isExpectedSystemService: isExpectedSystemService
        )
    }

    private var normalizedReliableCommand: String? {
        guard hasReliableName else { return nil }
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Human-readable display name aligned with the Processes tab; falls back cleanly to `"进程 <PID>"` / `"Process <PID>"`
    /// when `lsof` emitted truncated/garbled bytes and Darwin process resolution was unavailable.
    public func displayName(language: AppLanguage = .system) -> String {
        normalizedReliableCommand ?? L10n.format("ports.unknown_process_fmt", language: language, pid)
    }

    /// Stable identifier token for mute/trust rules (never persists raw garbled escape bytes).
    public var muteIdentifier: String {
        normalizedReliableCommand ?? "pid-\(pid)"
    }
}

/// Large log file discovered in `~/Library/Logs`.
public struct LargeLogEntry: Sendable, Identifiable, Equatable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let sizeBytes: UInt64
    public let modifiedAt: Date?

    public init(path: String, name: String, sizeBytes: UInt64, modifiedAt: Date?) {
        self.path = path
        self.name = name
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
    }
}

/// Developer cache directory entry discovered during on-demand scans.
public struct CacheEntry: Sendable, Identifiable, Equatable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let sizeBytes: UInt64

    public init(name: String, path: String, sizeBytes: UInt64) {
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
    }
}

/// Audit results can contain useful entries even when one underlying inspection source was unavailable.
public struct AuditSnapshot<Entry: Sendable>: Sendable {
    public let entries: [Entry]
    public let isComplete: Bool

    public init(entries: [Entry], isComplete: Bool) {
        self.entries = entries
        self.isComplete = isComplete
    }
}

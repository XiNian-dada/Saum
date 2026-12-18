import Foundation

// MARK: - Process Sampling, Hierarchy & Energy Impact Models

/// Instantaneous per-PID process row with resolved bundle/helper identity context, Energy Impact,
/// and sustained runaway-CPU duration tracking.
///
/// Note: `commandLine` automatically falls back to `executablePath` when full argument strings are
/// unavailable (e.g. compact `ps` or unprivileged cross-UID Darwin queries) so search predicates
/// always have a non-empty target string.
public struct ProcessEntry: Sendable, Identifiable, Equatable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let ppid: Int32
    public let uid: UInt32
    public let cpuPercent: Double
    public let energyImpact: Double
    public let rssBytes: UInt64
    public let elapsedText: String
    public let name: String
    public let executablePath: String
    public let commandLine: String
    public let appGroupName: String?
    public let contextDetail: String?
    public let isOwnedByCurrentUser: Bool
    public let sustainedHighCPUSeconds: TimeInterval

    public init(
        pid: Int32,
        ppid: Int32,
        uid: UInt32,
        cpuPercent: Double,
        energyImpact: Double? = nil,
        rssBytes: UInt64,
        elapsedText: String,
        name: String,
        executablePath: String,
        commandLine: String = "",
        appGroupName: String? = nil,
        contextDetail: String? = nil,
        isOwnedByCurrentUser: Bool,
        sustainedHighCPUSeconds: TimeInterval
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.cpuPercent = cpuPercent
        self.energyImpact = energyImpact ?? cpuPercent
        self.rssBytes = rssBytes
        self.elapsedText = elapsedText
        self.name = name
        self.executablePath = executablePath
        self.commandLine = commandLine.isEmpty ? executablePath : commandLine
        self.appGroupName = appGroupName
        self.contextDetail = contextDetail
        self.isOwnedByCurrentUser = isOwnedByCurrentUser
        self.sustainedHighCPUSeconds = sustainedHighCPUSeconds
    }
}

/// Hierarchical process tree node pairing `entry`'s own metrics with recursive subtree totals
/// (`totalCPUPercent`, `totalEnergyImpact`, `totalRSSBytes`, `totalProcessCount`).
/// When filtered by search queries, subtree totals intentionally preserve the full unfiltered
/// group cost so parent app rows still reflect true resource consumption.
public struct ProcessNode: Sendable, Identifiable, Equatable {
    public var id: Int32 { entry.pid }
    public let entry: ProcessEntry
    public let children: [ProcessNode]
    public let totalCPUPercent: Double
    public let totalEnergyImpact: Double
    public let totalRSSBytes: UInt64
    public let totalProcessCount: Int
    public let ancestorNames: [String]

    public init(
        entry: ProcessEntry,
        children: [ProcessNode],
        totalCPUPercent: Double,
        totalEnergyImpact: Double? = nil,
        totalRSSBytes: UInt64,
        totalProcessCount: Int,
        ancestorNames: [String]
    ) {
        self.entry = entry
        self.children = children
        self.totalCPUPercent = totalCPUPercent
        self.totalEnergyImpact = totalEnergyImpact ?? totalCPUPercent
        self.totalRSSBytes = totalRSSBytes
        self.totalProcessCount = totalProcessCount
        self.ancestorNames = ancestorNames
    }
}

/// App or process group that currently exceeds the significant Energy Impact threshold in the Battery tab.
public struct HighEnergyAppItem: Sendable, Identifiable, Equatable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let displayName: String
    public let executablePath: String
    public let energyImpact: Double
    public let cpuPercent: Double
    public let processCount: Int
    public let isSystemService: Bool

    public init(
        pid: Int32,
        displayName: String,
        executablePath: String,
        energyImpact: Double,
        cpuPercent: Double,
        processCount: Int,
        isSystemService: Bool
    ) {
        self.pid = pid
        self.displayName = displayName
        self.executablePath = executablePath
        self.energyImpact = energyImpact
        self.cpuPercent = cpuPercent
        self.processCount = processCount
        self.isSystemService = isSystemService
    }
}

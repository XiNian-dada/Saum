import Foundation

/// Architecture: derives memory fractions, filters reclaim candidates, and records before-and-after outcomes.
/// Invariants: protected system processes and active user processes are excluded, and fractions remain bounded.
/// Troubleshooting: inspect process ancestry, app context, and memory totals when candidates are missing or misranked.
public struct MemoryBreakdown: Sendable, Equatable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let cachedBytes: UInt64
    public let freeBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let pressure: MemoryPressureLevel
    public let appFraction: Double
    public let wiredFraction: Double
    public let compressedFraction: Double
    public let cachedFraction: Double
    public let freeFraction: Double
    public let swapFraction: Double

    public var hasSignificantSwap: Bool { swapUsedBytes >= 1_073_741_824 }
    public var hasMeaningfulCache: Bool { cachedBytes >= 268_435_456 }

    public init(vitals: SystemVitals) {
        totalBytes = vitals.memoryTotalBytes
        usedBytes = vitals.memoryUsedBytes
        appBytes = vitals.memoryAppBytes
        wiredBytes = vitals.memoryWiredBytes
        compressedBytes = vitals.memoryCompressedBytes
        cachedBytes = vitals.memoryCachedBytes
        swapUsedBytes = vitals.swapUsedBytes
        swapTotalBytes = vitals.swapTotalBytes
        pressure = vitals.memoryPressure
        let accounted = usedBytes.addingReportingOverflow(cachedBytes)
        freeBytes = !accounted.overflow && totalBytes > accounted.partialValue ? totalBytes - accounted.partialValue : 0
        swapFraction = swapTotalBytes == 0 ? 0 : min(1, Double(swapUsedBytes) / Double(swapTotalBytes))

        guard totalBytes > 0 else {
            appFraction = 0
            wiredFraction = 0
            compressedFraction = 0
            cachedFraction = 0
            freeFraction = 0
            return
        }
        let componentTotal = Double(appBytes) + Double(wiredBytes) + Double(compressedBytes) + Double(cachedBytes)
        let denominator = max(Double(totalBytes), componentTotal)
        appFraction = min(1, Double(appBytes) / denominator)
        wiredFraction = min(max(0, 1 - appFraction), Double(wiredBytes) / denominator)
        compressedFraction = min(max(0, 1 - (appFraction + wiredFraction)), Double(compressedBytes) / denominator)
        let usedFraction = appFraction + wiredFraction + compressedFraction
        cachedFraction = min(max(0, 1 - usedFraction), Double(cachedBytes) / denominator)
        freeFraction = max(0, 1 - (usedFraction + cachedFraction))
    }
}

public struct MemoryReclaimAppContext: Sendable, Equatable {
    public let isRegularApp: Bool
    public let bundleIdentifier: String?

    public init(isRegularApp: Bool, bundleIdentifier: String?) {
        self.isRegularApp = isRegularApp
        self.bundleIdentifier = bundleIdentifier
    }
}

public struct MemoryReclaimCandidate: Identifiable, Sendable, Equatable, Hashable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let displayName: String
    public let executablePath: String
    public let bundleIdentifier: String?
    public let totalMemoryBytes: UInt64
    public let processCount: Int
    public let isGUIApp: Bool
    public let contextDetail: String?

    public init(
        pid: Int32,
        displayName: String,
        executablePath: String,
        bundleIdentifier: String?,
        totalMemoryBytes: UInt64,
        processCount: Int,
        isGUIApp: Bool,
        contextDetail: String?
    ) {
        self.pid = pid
        self.displayName = displayName
        self.executablePath = executablePath
        self.bundleIdentifier = bundleIdentifier
        self.totalMemoryBytes = totalMemoryBytes
        self.processCount = processCount
        self.isGUIApp = isGUIApp
        self.contextDetail = contextDetail
    }
}

public enum MemoryReclaimPlanner {
    public static let defaultMinAppMemoryBytes: UInt64 = 64 * 1024 * 1024
    public static let defaultMinBackgroundMemoryBytes: UInt64 = 256 * 1024 * 1024
    public static let defaultMaxCount: Int = 10

    private static let protectedBundleIdentifiers: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.systemuiserver", "com.apple.windowmanager",
        "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.loginwindow", "com.apple.spotlight",
        "com.apple.coreservicesuiagent", "com.apple.securityagent", "com.apple.universalcontrol",
        "com.apple.wallpaper.agent", "com.apple.textinputmenuagent", "com.apple.airplayuiagent"
    ]
    private static let protectedProcessNames: Set<String> = [
        "launchd", "windowserver", "loginwindow", "dock", "finder", "systemuiserver", "controlcenter",
        "notificationcenter", "cfprefsd", "distnoted", "mds", "mds_stores", "kernel_task", "coreaudiod",
        "bluetoothd", "airportd", "usereventagent", "trustd", "secd", "securityd", "siri", "spotlight", "universalcontrol"
    ]
    private static let protectedBackgroundPrefixes = [
        "/System/Library/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/System/Volumes/Preboot/"
    ]

    public static func candidates(
        from roots: [ProcessNode],
        currentPID: Int32,
        frontmostPID: Int32?,
        appContextByPID: [Int32: MemoryReclaimAppContext],
        minAppMemoryBytes: UInt64 = defaultMinAppMemoryBytes,
        minBackgroundMemoryBytes: UInt64 = defaultMinBackgroundMemoryBytes,
        maxCount: Int = defaultMaxCount
    ) -> [MemoryReclaimCandidate] {
        guard maxCount > 0 else { return [] }
        let candidates = roots.compactMap { node -> MemoryReclaimCandidate? in
            let entry = node.entry
            guard entry.isOwnedByCurrentUser, entry.pid > 1, entry.pid != currentPID, entry.pid != frontmostPID,
                  !containsProtectedPID(node, currentPID: currentPID, frontmostPID: frontmostPID),
                  !protectedProcessNames.contains(entry.name.lowercased()) else { return nil }
            let context = appContextByPID[entry.pid]
            if isProtectedInputMethod(executablePath: entry.executablePath, bundleIdentifier: context?.bundleIdentifier) {
                return nil
            }
            if let bundleIdentifier = context?.bundleIdentifier?.lowercased(),
               protectedBundleIdentifiers.contains(bundleIdentifier) {
                return nil
            }
            let isGUIApp = context?.isRegularApp == true
            if isGUIApp {
                guard node.totalRSSBytes >= minAppMemoryBytes else { return nil }
            } else {
                guard node.totalRSSBytes >= minBackgroundMemoryBytes,
                      !protectedBackgroundPrefixes.contains(where: entry.executablePath.hasPrefix) else { return nil }
            }
            return MemoryReclaimCandidate(
                pid: entry.pid,
                displayName: entry.appGroupName ?? entry.name,
                executablePath: entry.executablePath,
                bundleIdentifier: context?.bundleIdentifier,
                totalMemoryBytes: node.totalRSSBytes,
                processCount: node.totalProcessCount,
                isGUIApp: isGUIApp,
                contextDetail: entry.contextDetail ?? node.children.first?.entry.contextDetail
            )
        }
        return Array(candidates.sorted { first, second in
            if first.totalMemoryBytes != second.totalMemoryBytes {
                return first.totalMemoryBytes > second.totalMemoryBytes
            }
            let nameOrder = first.displayName.localizedCaseInsensitiveCompare(second.displayName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return first.pid < second.pid
        }.prefix(max(0, maxCount)))
    }

    private static func isProtectedInputMethod(executablePath: String, bundleIdentifier: String?) -> Bool {
        if executablePath.contains("/Library/Input Methods/") {
            return true
        }
        guard let lowered = bundleIdentifier?.lowercased() else { return false }
        return lowered.hasPrefix("com.apple.inputmethod.")
            || lowered.contains(".inputmethod.")
            || lowered.hasSuffix(".inputmethod")
    }

    private static func containsProtectedPID(_ node: ProcessNode, currentPID: Int32, frontmostPID: Int32?) -> Bool {
        node.entry.pid == currentPID || node.entry.pid == frontmostPID
            || node.children.contains { containsProtectedPID($0, currentPID: currentPID, frontmostPID: frontmostPID) }
    }
}

public struct MemoryReclaimSnapshot: Sendable, Equatable {
    public let usedBytes: UInt64
    public let cachedBytes: UInt64
    public let compressedBytes: UInt64
    public let swapUsedBytes: UInt64
    public let capturedAt: Date

    public init(
        usedBytes: UInt64,
        cachedBytes: UInt64,
        compressedBytes: UInt64,
        swapUsedBytes: UInt64,
        capturedAt: Date = Date()
    ) {
        self.usedBytes = usedBytes
        self.cachedBytes = cachedBytes
        self.compressedBytes = compressedBytes
        self.swapUsedBytes = swapUsedBytes
        self.capturedAt = capturedAt
    }

    public init(vitals: SystemVitals, capturedAt: Date = Date()) {
        self.init(
            usedBytes: vitals.memoryUsedBytes,
            cachedBytes: vitals.memoryCachedBytes,
            compressedBytes: vitals.memoryCompressedBytes,
            swapUsedBytes: vitals.swapUsedBytes,
            capturedAt: capturedAt
        )
    }
}

public enum MemoryReclaimActionKind: Sendable, Equatable {
    case fileCachePurge
    case gracefulQuit(requestedCount: Int, exitedCount: Int)
}

public struct MemoryReclaimOutcome: Sendable, Equatable {
    public let kind: MemoryReclaimActionKind
    public let before: MemoryReclaimSnapshot
    public let after: MemoryReclaimSnapshot
    public let completedAt: Date

    public var cachedReleasedBytes: UInt64 { before.cachedBytes > after.cachedBytes ? before.cachedBytes - after.cachedBytes : 0 }
    public var usedReducedBytes: UInt64 { before.usedBytes > after.usedBytes ? before.usedBytes - after.usedBytes : 0 }
    public var swapReducedBytes: UInt64 { before.swapUsedBytes > after.swapUsedBytes ? before.swapUsedBytes - after.swapUsedBytes : 0 }

    public init(
        kind: MemoryReclaimActionKind,
        before: MemoryReclaimSnapshot,
        after: MemoryReclaimSnapshot,
        completedAt: Date = Date()
    ) {
        self.kind = kind
        self.before = before
        self.after = after
        self.completedAt = completedAt
    }
}

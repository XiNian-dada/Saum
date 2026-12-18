import Foundation

extension ProcessMonitor {
    static func listUserPIDs(uid: UInt32) -> [Int32] {
        collectUserPIDs(uid: uid)
    }

    func resolveLightweightIdentity(
        pid: Int32, startAbstime: UInt64, path: String, reused: Bool
    ) -> CachedIdentity {
        if !reused,
           let cached = cachedIdentityByPID[pid],
           Self.isSameProcessInstance(
               cached, uid: currentUID, startAbstime: startAbstime,
               startTimeSec: 0, startTimeUsec: 0, knownPath: path
           ) {
            guard cached.startAbstime == 0 && startAbstime != 0 else { return cached }
            return CachedIdentity(
                uid: cached.uid, startAbstime: startAbstime,
                startTimeSec: cached.startTimeSec, startTimeUsec: cached.startTimeUsec,
                hasFullArgs: cached.hasFullArgs, commandLine: cached.commandLine,
                name: cached.name, executablePath: cached.executablePath,
                appGroupName: cached.appGroupName, contextDetail: cached.contextDetail
            )
        }
        let parsed = Self.extractIdentity(fromCommandLine: path, knownExecutablePath: path)
        return CachedIdentity(
            uid: currentUID, startAbstime: startAbstime, startTimeSec: 0, startTimeUsec: 0,
            hasFullArgs: false, commandLine: path, name: parsed.name,
            executablePath: parsed.executablePath, appGroupName: parsed.appGroupName,
            contextDetail: parsed.contextDetail
        )
    }

    /// Releases full-snapshot command-line buffers and system-process metric caches while
    /// preserving `previousRusage` and `cachedPathsByPID` for zero-gap background CPU tracking.
    public func trimIdleCaches() {
        cachedSystemMetricsByPID.removeAll(keepingCapacity: false)
        lastSystemPSRefreshAt = nil

        guard !cachedIdentityByPID.isEmpty else {
            cachedIdentityByPID.removeAll(keepingCapacity: false)
            return
        }

        var compacted: [Int32: CachedIdentity] = [:]
        compacted.reserveCapacity(cachedIdentityByPID.count)
        for (pid, identity) in cachedIdentityByPID {
            let minimalCommand = identity.executablePath.isEmpty ? identity.name : identity.executablePath
            if !minimalCommand.isEmpty && identity.commandLine.utf8.count > minimalCommand.utf8.count {
                compacted[pid] = CachedIdentity(
                    uid: identity.uid,
                    startAbstime: identity.startAbstime,
                    startTimeSec: identity.startTimeSec,
                    startTimeUsec: identity.startTimeUsec,
                    hasFullArgs: false,
                    commandLine: minimalCommand,
                    name: identity.name,
                    executablePath: identity.executablePath,
                    appGroupName: identity.appGroupName,
                    contextDetail: identity.contextDetail
                )
            } else {
                compacted[pid] = identity
            }
        }
        cachedIdentityByPID = compacted
    }
}

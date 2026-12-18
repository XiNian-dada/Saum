import Foundation

extension ProcessMonitor {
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

import Foundation

extension ProcessMonitor {
    func systemBaselineIsFresh(at now: Date) -> Bool {
        guard let last = lastSystemPSRefreshAt else { return false }
        let age = now.timeIntervalSince(last)
        return age >= 0 && age < systemPSRefreshInterval
    }

    private func discardExpiredSystemMetrics(at now: Date) {
        guard lastSystemPSRefreshAt != nil, !systemBaselineIsFresh(at: now) else { return }
        cachedSystemMetricsByPID.removeAll(keepingCapacity: false)
        lastSystemPSRefreshAt = nil
    }

    /// Samples current-UID processes with Darwin `proc_pid_rusage` for low-cost anomaly detection.
    public func sampleLightweightUserProcesses(now: Date = Date()) -> [ProcessEntry] {
        discardExpiredSystemMetrics(at: now)
        let pids = Self.collectUserPIDs(uid: currentUID)
        let hotThreshold = min(20.0, tracker.cpuThresholdPercent)
        var nextRusage: [Int32: RusageSample] = [:]
        nextRusage.reserveCapacity(pids.count)
        var candidates: [LightweightCandidate] = []
        candidates.reserveCapacity(min(pids.count, 8))
        var trackerInputs: [RunawayCPUTracker.SampleInput] = []
        trackerInputs.reserveCapacity(min(pids.count, 8))

        for pid in pids where pid > 0 {
            let rusage = Self.readProcessRusage(pid: pid)
            guard rusage.ok == 0 else { continue }
            let ri = rusage.info
            let totalTicks = ri.ri_user_time &+ ri.ri_system_time
            let idleWkups = ri.ri_pkg_idle_wkups
            let startAbstime = ri.ri_proc_start_abstime
            let prevSample = previousRusage[pid]
            let isReusedPID = prevSample.map {
                $0.startAbstime != 0 && startAbstime != 0 && $0.startAbstime != startAbstime
            } ?? false
            let (cpuPercent, energyImpact): (Double, Double)
            if isReusedPID {
                (cpuPercent, energyImpact) = (0, 0)
            } else {
                (cpuPercent, energyImpact) = computeDeltaMetrics(
                    pid: pid,
                    totalTicks: totalTicks,
                    idleWakeups: idleWkups,
                    startAbstime: startAbstime,
                    now: now
                )
            }
            nextRusage[pid] = RusageSample(
                cpuTicks: totalTicks,
                idleWakeups: idleWkups,
                startAbstime: startAbstime,
                timestamp: now,
                lastCPUPercent: cpuPercent,
                lastEnergyImpact: energyImpact
            )
            guard cpuPercent >= hotThreshold else { continue }

            let path: String
            let cpuRegressed = prevSample.map { totalTicks < $0.cpuTicks } ?? false
            let probe = ProcessPathProbeState(
                path: cachedPathsByPID[pid] ?? "",
                probedAt: pathProbeDatesByPID[pid]
            ).shouldProbe(now: now, reused: isReusedPID, cpuRegressed: cpuRegressed)
            let livePath = probe ? Self.readProcessPath(pid: pid) : ""
            path = probe ? livePath : (cachedPathsByPID[pid] ?? "")
            if probe { pathProbeDatesByPID[pid] = now }
            if !path.isEmpty { cachedPathsByPID[pid] = path }
            let identity = resolveLightweightIdentity(
                pid: pid, startAbstime: startAbstime, path: path, reused: isReusedPID
            )
            cachedIdentityByPID[pid] = identity

            trackerInputs.append(RunawayCPUTracker.SampleInput(pid: pid, name: identity.name, cpuPercent: cpuPercent))
            let footprintBytes = ri.ri_phys_footprint > 0 ? ri.ri_phys_footprint : ri.ri_resident_size
            candidates.append(
                LightweightCandidate(
                    pid: pid,
                    cpuPercent: cpuPercent,
                    energyImpact: energyImpact,
                    footprintBytes: footprintBytes
                )
            )
        }
        previousRusage = nextRusage
        if !pathProbeDatesByPID.isEmpty {
            pathProbeDatesByPID = pathProbeDatesByPID.filter { nextRusage[$0.key] != nil }
        }
        if !cachedPathsByPID.isEmpty {
            cachedPathsByPID = cachedPathsByPID.filter { nextRusage[$0.key] != nil }
        }
        if !cachedIdentityByPID.isEmpty {
            cachedIdentityByPID = cachedIdentityByPID.filter { nextRusage[$0.key] != nil }
        }
        let sustainedMap = tracker.update(samples: trackerInputs, at: now)

        // Closed background anomaly check only constructs ProcessEntry structs for active or sustained-CPU processes.
        var activeEntries: [ProcessEntry] = []
        for cand in candidates {
            let sustained = sustainedMap[cand.pid] ?? 0
            guard cand.cpuPercent >= 20.0 || sustained > 0,
                  let identity = cachedIdentityByPID[cand.pid] else { continue }
            activeEntries.append(
                ProcessEntryBuilder.make(
                    pid: cand.pid,
                    ppid: 0,
                    uid: currentUID,
                    identity: identity,
                    cpuPercent: cand.cpuPercent,
                    energyImpact: cand.energyImpact,
                    rssBytes: cand.footprintBytes,
                    elapsedText: "",
                    isOwnedByCurrentUser: true,
                    sustainedHighCPUSeconds: sustained
                )
            )
        }
        return activeEntries
    }

    /// Drop full argv strings but keep unexpired numeric baselines so reopening needn't launch ps.
    public func trimIdleCaches(now: Date = Date()) {
        discardExpiredSystemMetrics(at: now)

        guard !cachedIdentityByPID.isEmpty else {
            cachedIdentityByPID.removeAll(keepingCapacity: false)
            return
        }

        var compacted: [Int32: CachedIdentity] = [:]
        compacted.reserveCapacity(cachedIdentityByPID.count)
        for (pid, identity) in cachedIdentityByPID {
            compacted[pid] = ProcessIdentityResolver.trimmed(identity)
        }
        cachedIdentityByPID = compacted
    }
}

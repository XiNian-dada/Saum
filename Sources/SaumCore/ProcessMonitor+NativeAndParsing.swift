import Darwin
import Foundation

/// Native-first sampling helpers with ps fallback support.
extension ProcessMonitor {
    /// Reads raw counters only. Sampling windows and failure policies remain with each caller.
    static func readProcessRusage(
        pid: Int32,
        provider: ((Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6))? = nil
    ) -> (ok: Int32, err: Int32, info: rusage_info_v6) {
        if let provider { return provider(pid) }
        var info = rusage_info_v6()
        errno = 0
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            proc_pid_rusage(
                pid,
                RUSAGE_INFO_V6,
                UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: rusage_info_t?.self)
            )
        }
        return (result, errno, info)
    }

    func trySampleFullNativeHotPath(
        kinfoList: [NativeKInfoProc],
        now: Date,
        argsProvider: ((Int32) -> String?)?,
        pathProvider: ((Int32) -> String)?,
        rusageProvider: ((Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6))?
    ) -> [ProcessEntry]? {
        let ownPID = getpid()
        let transientProbes: Set<String> = ["ps", "lsof", "launchctl", "saum-smc"]
        let nowSec = Int64(now.timeIntervalSince1970)
        let resolvePath = pathProvider ?? { Self.readProcessPath(pid: $0) }
        let readRusage: (Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6) = { targetPID in
            Self.readProcessRusage(pid: targetPID, provider: rusageProvider)
        }

        var nextRusage: [Int32: RusageSample] = [:]
        nextRusage.reserveCapacity(kinfoList.count)
        var nextPaths: [Int32: String] = [:]
        nextPaths.reserveCapacity(kinfoList.count)
        var nextPathProbeDates: [Int32: Date] = [:]
        nextPathProbeDates.reserveCapacity(kinfoList.count)
        var nextIdentityCache: [Int32: CachedIdentity] = [:]
        nextIdentityCache.reserveCapacity(kinfoList.count)
        var nextSystemMetrics: [Int32: CachedSystemMetrics] = [:]
        nextSystemMetrics.reserveCapacity(kinfoList.count / 2)

        // Reuse one mutable procargs buffer. Swift Array CoW separates shared storage only when mutated.
        var scratchArgsBuf: [UInt8] = []
        var userRusageSucceeded = 0
        var nonUserSeen = 0

        struct PendingEntry {
            let pid: Int32
            let ppid: Int32
            let uid: UInt32
            let cpuPercent: Double
            let energyImpact: Double
            let rssBytes: UInt64
            let elapsedText: String
            let identity: CachedIdentity
            let isOwnedByCurrentUser: Bool
        }

        var pending: [PendingEntry] = []
        pending.reserveCapacity(kinfoList.count)
        var trackerInputs: [RunawayCPUTracker.SampleInput] = []
        trackerInputs.reserveCapacity(kinfoList.count)

        for kp in kinfoList {
            let pid = kp.pid
            let isOwned = (kp.uid == currentUID)
            var startAbstime: UInt64 = 0
            var cpuPercent: Double = 0
            var energyImpact: Double = 0
            var memoryBytes: UInt64 = 0
            var isReusedPID = false
            var cpuRegressed = false

            if let cachedId = cachedIdentityByPID[pid],
               cachedId.startTimeSec != 0,
               (cachedId.startTimeSec != kp.startTimeSec || cachedId.startTimeUsec != kp.startTimeUsec) {
                isReusedPID = true
            }

            if isOwned {
                let rusageRes = readRusage(pid)
                if rusageRes.ok != 0 {
                    if rusageRes.err == ESRCH {
                        // Process exited between `KERN_PROC_ALL` and `proc_pid_rusage`: omit dead ghost instead of publishing 0%/0B.
                        continue
                    }
                    // Any non-ESRCH failure on a live current-user process means native metrics are incomplete:
                    // abort native hot path without mutating caches/tracker and fall back cleanly to `/bin/ps`.
                    return nil
                }

                let ri = rusageRes.info
                userRusageSucceeded += 1
                startAbstime = ri.ri_proc_start_abstime
                if let prev = previousRusage[pid],
                   prev.startAbstime != 0 && startAbstime != 0 && prev.startAbstime != startAbstime {
                    isReusedPID = true
                }
                memoryBytes = ri.ri_phys_footprint > 0 ? ri.ri_phys_footprint : ri.ri_resident_size
                let totalTicks = ri.ri_user_time &+ ri.ri_system_time
                let idleWkups = ri.ri_pkg_idle_wkups

                if !isReusedPID, let prev = previousRusage[pid] {
                    if totalTicks < prev.cpuTicks {
                        cpuRegressed = true
                    }
                    let dt = now.timeIntervalSince(prev.timestamp)
                    if dt >= 0.10 && dt <= 60.0 {
                        let metrics = computeDeltaMetrics(
                            pid: pid,
                            totalTicks: totalTicks,
                            idleWakeups: idleWkups,
                            startAbstime: startAbstime,
                            now: now
                        )
                        cpuPercent = metrics.cpuPercent
                        energyImpact = metrics.energyImpact
                    } else if dt >= 0 && dt < 0.10 {
                        cpuPercent = prev.lastCPUPercent
                        energyImpact = prev.lastEnergyImpact
                    } else {
                        // Stale or backward-jumped rusage baseline cannot compute accurate CPU deltas: fall back to `/bin/ps`.
                        return nil
                    }
                }

                nextRusage[pid] = RusageSample(
                    cpuTicks: totalTicks,
                    idleWakeups: idleWkups,
                    startAbstime: startAbstime,
                    timestamp: now,
                    lastCPUPercent: cpuPercent,
                    lastEnergyImpact: energyImpact
                )
            } else {
                nonUserSeen += 1
                if let sysCached = cachedSystemMetricsByPID[pid],
                   sysCached.uid == kp.uid,
                   sysCached.startTimeSec != 0,
                   sysCached.startTimeSec == kp.startTimeSec,
                   sysCached.startTimeUsec == kp.startTimeUsec {
                    cpuPercent = sysCached.cpuPercent
                    energyImpact = sysCached.cpuPercent
                    memoryBytes = sysCached.rssBytes
                    nextSystemMetrics[pid] = sysCached
                }
            }

            // Reuse the 60s path-probe TTL for unchanged live instances instead of calling `proc_pidpath` on every PID each tick.
            let identity: CachedIdentity
            let cachedPath = isReusedPID ? "" : (cachedPathsByPID[pid] ?? "")
            let knownCachedPath = !cachedPath.isEmpty
                ? cachedPath
                : (isReusedPID ? "" : (cachedIdentityByPID[pid]?.executablePath ?? ""))
            let prevProbeDate = isReusedPID ? nil : pathProbeDatesByPID[pid]
            let shouldProbePath = ProcessPathProbeState(path: knownCachedPath, probedAt: prevProbeDate)
                .shouldProbe(now: now, reused: isReusedPID, cpuRegressed: cpuRegressed)
            let observedPath: String
            if shouldProbePath {
                observedPath = resolvePath(pid)
                nextPathProbeDates[pid] = now
            } else {
                observedPath = knownCachedPath
                if let prevProbeDate {
                    nextPathProbeDates[pid] = prevProbeDate
                }
            }
            if !isReusedPID,
               let hit = cachedIdentityByPID[pid],
               (hit.hasFullArgs || !isOwned),
               Self.isSameProcessInstance(
                   hit,
                   uid: kp.uid,
                   startAbstime: startAbstime,
                   startTimeSec: kp.startTimeSec,
                   startTimeUsec: kp.startTimeUsec,
                   knownPath: observedPath.isEmpty ? nil : observedPath
               ) {
                if (hit.startTimeSec == 0 && kp.startTimeSec != 0) || (hit.startAbstime == 0 && startAbstime != 0) {
                    identity = ProcessIdentityResolver.enriched(
                        hit,
                        startAbstime: startAbstime,
                        startTimeSec: kp.startTimeSec,
                        startTimeUsec: kp.startTimeUsec
                    )
                } else {
                    identity = hit
                }
                if !observedPath.isEmpty {
                    nextPaths[pid] = observedPath
                } else if !identity.executablePath.isEmpty {
                    nextPaths[pid] = identity.executablePath
                } else if let cachedPath = cachedPathsByPID[pid] {
                    nextPaths[pid] = cachedPath
                }
            } else {
                let path: String
                path = !observedPath.isEmpty ? observedPath : (isReusedPID ? "" : (cachedPathsByPID[pid] ?? ""))
                if !path.isEmpty {
                    nextPaths[pid] = path
                }

                let fullArgs: String?
                if isOwned {
                    if let customArgs = argsProvider {
                        fullArgs = customArgs(pid)
                    } else {
                        fullArgs = Self.readProcessCommandLine(pid: pid, scratchBuffer: &scratchArgsBuf)
                    }
                } else {
                    fullArgs = nil
                }

                let commandLine: String
                let hasFullArgs: Bool
                if let fullArgs, !fullArgs.isEmpty {
                    commandLine = fullArgs
                    hasFullArgs = true
                } else if !path.isEmpty {
                    commandLine = path
                    hasFullArgs = false
                } else {
                    commandLine = kp.comm
                    hasFullArgs = false
                }

                identity = ProcessIdentityResolver.makeCachedIdentity(
                    uid: kp.uid,
                    startAbstime: startAbstime,
                    startTimeSec: kp.startTimeSec,
                    startTimeUsec: kp.startTimeUsec,
                    hasFullArgs: hasFullArgs,
                    commandLine: commandLine,
                    knownExecutablePath: path.isEmpty ? nil : path,
                    fallbackName: kp.comm,
                    fallbackExecutablePath: path
                )
            }

            if kp.ppid == ownPID && transientProbes.contains(identity.name) {
                continue
            }

            nextIdentityCache[pid] = identity

            // Only feed freshly measured user-owned CPU samples into RunawayCPUTracker so carried-forward
            // non-user baselines cannot fabricate sustained runaway CPU alerts between periodic system refreshes.
            if isOwned {
                trackerInputs.append(RunawayCPUTracker.SampleInput(pid: pid, name: identity.name, cpuPercent: cpuPercent))
            }

            let elapsed = Self.formatElapsedTime(startTimeSec: kp.startTimeSec, nowSec: nowSec)
            pending.append(
                PendingEntry(
                    pid: pid,
                    ppid: kp.ppid,
                    uid: kp.uid,
                    cpuPercent: cpuPercent,
                    energyImpact: energyImpact,
                    rssBytes: memoryBytes,
                    elapsedText: elapsed,
                    identity: identity,
                    isOwnedByCurrentUser: isOwned
                )
            )
        }

        // Require at least one live current-user rusage sample and a populated system baseline when non-user PIDs exist.
        guard userRusageSucceeded > 0 else {
            return nil
        }
        if nonUserSeen > 0 && cachedSystemMetricsByPID.isEmpty {
            return nil
        }

        previousRusage = nextRusage
        cachedPathsByPID = nextPaths
        pathProbeDatesByPID = nextPathProbeDates
        cachedIdentityByPID = nextIdentityCache
        cachedSystemMetricsByPID = nextSystemMetrics

        let sustainedMap = tracker.update(samples: trackerInputs, at: now)

        var finalized: [ProcessEntry] = []
        finalized.reserveCapacity(pending.count)
        for item in pending {
            finalized.append(
                ProcessEntryBuilder.make(
                    pid: item.pid,
                    ppid: item.ppid,
                    uid: item.uid,
                    identity: item.identity,
                    cpuPercent: item.cpuPercent,
                    energyImpact: item.energyImpact,
                    rssBytes: item.rssBytes,
                    elapsedText: item.elapsedText,
                    isOwnedByCurrentUser: item.isOwnedByCurrentUser,
                    sustainedHighCPUSeconds: sustainedMap[item.pid] ?? 0
                )
            )
        }
        return finalized
    }

    @inline(__always)
    /// Computes `(cpuPercent, energyImpact)` from `proc_pid_rusage` deltas.
    /// Energy Impact mirrors Activity Monitor: `(cpu_us + pkg_idle_wkups * 200us) / elapsed_us * 100`.
    func computeDeltaMetrics(
        pid: Int32,
        totalTicks: UInt64,
        idleWakeups: UInt64,
        startAbstime: UInt64,
        now: Date
    ) -> (cpuPercent: Double, energyImpact: Double) {
        guard let prev = previousRusage[pid] else { return (0, 0) }
        if prev.startAbstime != 0 && startAbstime != 0 && prev.startAbstime != startAbstime {
            return (0, 0)
        }
        let dt = now.timeIntervalSince(prev.timestamp)
        guard dt > 0.05 else { return (0, 0) }

        let dTicks = totalTicks >= prev.cpuTicks ? (totalTicks - prev.cpuTicks) : 0
        let dWkups = idleWakeups >= prev.idleWakeups ? (idleWakeups - prev.idleWakeups) : 0

        let deltaNS = Double(dTicks) * Double(timebaseNumer) / Double(timebaseDenom)
        let cpuPct = max(0, (deltaNS / (dt * 1_000_000_000.0)) * 100.0)
        let wakeupTaxUs = Double(dWkups) * 200.0
        let impact = max(0, ((deltaNS / 1000.0) + wakeupTaxUs) / (dt * 1_000_000.0) * 100.0)
        return (cpuPct, impact)
    }


    func collectFullNativeMetrics(
        nativeOverrides: [Int32: NativeRusageOverride]?,
        fetchedKInfo: [NativeKInfoProc]?,
        now: Date,
        pathProvider: (@Sendable (Int32) -> String)?,
        rusageProvider: (@Sendable (Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6))?
    ) -> FullNativeMetricsBuffer {
        var buffer = FullNativeMetricsBuffer()
        if let nativeOverrides {
            for (pid, ov) in nativeOverrides {
                if let cpu = ov.cpuPercent { buffer.rusageCPUByPID[pid] = cpu }
                if let impact = ov.energyImpact { buffer.rusageEnergyByPID[pid] = impact }
                if let fp = ov.footprintBytes { buffer.rusageFootprintByPID[pid] = fp }
                if ov.startAbstime != 0 { buffer.startAbstimeByPID[pid] = ov.startAbstime }
            }
            return buffer
        }

        let resolvePath = pathProvider ?? { Self.readProcessPath(pid: $0) }
        if let kinfoList = fetchedKInfo, !kinfoList.isEmpty {
            let cap = kinfoList.count
            buffer.nextPaths.reserveCapacity(cap)
            buffer.nextRusage.reserveCapacity(cap)
            buffer.startAbstimeByPID.reserveCapacity(cap)
            buffer.startTimeByPID.reserveCapacity(cap)
            buffer.rusageFootprintByPID.reserveCapacity(cap)

            for kp in kinfoList {
                let pid = kp.pid
                buffer.startTimeByPID[pid] = (kp.startTimeSec, kp.startTimeUsec)
                var isReusedPID = false
                if let cachedId = cachedIdentityByPID[pid],
                   cachedId.startTimeSec != 0,
                   (cachedId.startTimeSec != kp.startTimeSec || cachedId.startTimeUsec != kp.startTimeUsec) {
                    isReusedPID = true
                }
                // Only invoke `proc_pid_rusage` for current-user processes. Other UIDs return EPERM unprivileged.
                if kp.uid == currentUID {
                    recordRusageSample(pid: pid, isReusedPID: &isReusedPID, now: now, rusageProvider: rusageProvider, into: &buffer)
                }
                cacheResolvedPath(pid: pid, isReusedPID: isReusedPID, now: now, resolvePath: resolvePath, into: &buffer.nextPaths)
            }
        } else {
            let livePIDs = Self.listAllPIDs()
            let cap = livePIDs.count
            buffer.nextPaths.reserveCapacity(cap)
            buffer.nextRusage.reserveCapacity(cap)
            buffer.startAbstimeByPID.reserveCapacity(cap)
            buffer.rusageFootprintByPID.reserveCapacity(cap)

            for pid in livePIDs where pid > 0 {
                var isReusedPID = false
                recordRusageSample(pid: pid, isReusedPID: &isReusedPID, now: now, rusageProvider: rusageProvider, into: &buffer)
                cacheResolvedPath(pid: pid, isReusedPID: isReusedPID, now: now, resolvePath: resolvePath, into: &buffer.nextPaths)
            }
        }
        return buffer
    }

    func recordRusageSample(
        pid: Int32,
        isReusedPID: inout Bool,
        now: Date,
        rusageProvider: (@Sendable (Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6))?,
        into buffer: inout FullNativeMetricsBuffer
    ) {
        let rusageRes = Self.readProcessRusage(pid: pid, provider: rusageProvider)
        guard rusageRes.ok == 0 else { return }

        let ri = rusageRes.info
        let startAbstime = ri.ri_proc_start_abstime
        if startAbstime != 0 {
            buffer.startAbstimeByPID[pid] = startAbstime
        }
        if let prev = previousRusage[pid],
           prev.startAbstime != 0 && startAbstime != 0 && prev.startAbstime != startAbstime {
            isReusedPID = true
        }
        if ri.ri_phys_footprint > 0 {
            buffer.rusageFootprintByPID[pid] = ri.ri_phys_footprint
        }

        let totalTicks = ri.ri_user_time &+ ri.ri_system_time
        let idleWkups = ri.ri_pkg_idle_wkups
        var measuredCPU = 0.0
        var measuredImpact = 0.0
        if !isReusedPID, let prev = previousRusage[pid] {
            let dt = now.timeIntervalSince(prev.timestamp)
            if dt > 0.05 {
                let metrics = computeDeltaMetrics(
                    pid: pid,
                    totalTicks: totalTicks,
                    idleWakeups: idleWkups,
                    startAbstime: startAbstime,
                    now: now
                )
                measuredCPU = metrics.cpuPercent
                measuredImpact = metrics.energyImpact
                buffer.rusageEnergyByPID[pid] = metrics.energyImpact
                // Use exact Mach-timebase CPU % (same counter as Activity Monitor) over 1.2s..15s windows.
                if dt >= 1.2 && dt <= 15.0 {
                    buffer.rusageCPUByPID[pid] = metrics.cpuPercent
                }
            } else {
                measuredCPU = prev.lastCPUPercent
                measuredImpact = prev.lastEnergyImpact
            }
        }
        buffer.nextRusage[pid] = RusageSample(
            cpuTicks: totalTicks,
            idleWakeups: idleWkups,
            startAbstime: startAbstime,
            timestamp: now,
            lastCPUPercent: measuredCPU,
            lastEnergyImpact: measuredImpact
        )
    }

    func cacheResolvedPath(pid: Int32, isReusedPID: Bool, now: Date, resolvePath: (Int32) -> String, into nextPaths: inout [Int32: String]) {
        let cached = cachedPathsByPID[pid] ?? ""
        let shouldProbe = ProcessPathProbeState(path: cached, probedAt: pathProbeDatesByPID[pid])
            .shouldProbe(now: now, reused: isReusedPID, cpuRegressed: false)
        let livePath = shouldProbe ? resolvePath(pid) : ""
        guard shouldProbe else {
            nextPaths[pid] = cached
            return
        }
        pathProbeDatesByPID[pid] = now
        if !livePath.isEmpty { nextPaths[pid] = livePath } else if !isReusedPID, !cached.isEmpty { nextPaths[pid] = cached }
    }
}

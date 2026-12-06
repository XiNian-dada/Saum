import Darwin
import Foundation

/// Tracks consecutive high-CPU durations per `(pid, name)` pair to flag runaway processes.
public enum FullProcessSampleOutcome: Sendable, Equatable {
    case complete([ProcessEntry])
    case degradedLightweight([ProcessEntry])
}

/// Which backend path produced the most recent full process snapshot (for diagnostics and A/B benchmarking).
public enum FullProcessSampleBackend: String, Sendable, Equatable {
    case nativeHotPath
    case psSeed
    case psPeriodicSystemRefresh
    case psFallback
    case degradedLightweight
}

/// Process sampler supporting lightweight native `libproc` polling, zero-fork `KERN_PROC_ALL` + `KERN_PROCARGS2`
/// warm full snapshots, and `/bin/ps` seed/fallback snapshots with hierarchy & Energy Impact.
public actor ProcessMonitor {
    struct RusageSample {
        let cpuTicks: UInt64
        let idleWakeups: UInt64
        let startAbstime: UInt64
        let timestamp: Date
        let lastCPUPercent: Double
        let lastEnergyImpact: Double
    }

    struct CachedIdentity {
        let uid: UInt32
        let startAbstime: UInt64
        let startTimeSec: Int64
        let startTimeUsec: Int32
        let hasFullArgs: Bool
        let commandLine: String
        let name: String
        let executablePath: String
        let appGroupName: String?
        let contextDetail: String?
    }

    struct CachedSystemMetrics {
        let uid: UInt32
        let startTimeSec: Int64
        let startTimeUsec: Int32
        let cpuPercent: Double
        let rssBytes: UInt64
    }

    struct NativeKInfoProc: Sendable, Equatable {
        let pid: Int32
        let ppid: Int32
        let uid: UInt32
        let startTimeSec: Int64
        let startTimeUsec: Int32
        let comm: String
    }

    struct LightweightCandidate {
        let pid: Int32
        let cpuPercent: Double
        let energyImpact: Double
        let footprintBytes: UInt64
    }

    struct NativeRusageOverride: Sendable {
        let cpuPercent: Double?
        let energyImpact: Double?
        let footprintBytes: UInt64?
        let startAbstime: UInt64
    }

    var tracker: RunawayCPUTracker
    var previousRusage: [Int32: RusageSample] = [:]
    var cachedPathsByPID: [Int32: String] = [:]
    var cachedIdentityByPID: [Int32: CachedIdentity] = [:]
    var cachedSystemMetricsByPID: [Int32: CachedSystemMetrics] = [:]
    var hasCompletedFullSeed = false
    var lastSystemPSRefreshAt: Date?
    public private(set) var lastFullSampleBackend: FullProcessSampleBackend?
    let systemPSRefreshInterval: TimeInterval
    let enableNativeHotPath: Bool
    let currentUID: UInt32
    let timebaseNumer: UInt64
    let timebaseDenom: UInt64
    static let cappedArgMax: Int = {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctl(&mib, 2, &argmax, &size, nil, 0) == 0, argmax > 0 {
            return min(Int(argmax), 1_048_576)
        }
        return 262_144
    }()

    public init(
        cpuThresholdPercent: Double = 85.0,
        systemPSRefreshInterval: TimeInterval = 30.0,
        enableNativeHotPath: Bool = true
    ) {
        self.tracker = RunawayCPUTracker(cpuThresholdPercent: cpuThresholdPercent)
        self.systemPSRefreshInterval = max(0, systemPSRefreshInterval)
        self.enableNativeHotPath = enableNativeHotPath
        self.currentUID = getuid()
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        self.timebaseNumer = UInt64(tb.numer > 0 ? tb.numer : 1)
        self.timebaseDenom = UInt64(tb.denom > 0 ? tb.denom : 1)
    }

    func cachedIdentityEntryCount() -> Int {
        cachedIdentityByPID.count
    }

    /// Lightweight zero-fork native sampler for background runaway-CPU & Energy Impact tracking (user-owned processes).
    public func sampleLightweightUserProcesses(now: Date = Date()) -> [ProcessEntry] {
        let pids = Self.listAllPIDs()
        var nextRusage: [Int32: RusageSample] = [:]
        nextRusage.reserveCapacity(pids.count)
        var nextPaths: [Int32: String] = [:]
        nextPaths.reserveCapacity(pids.count)
        var nextIdentityCache: [Int32: CachedIdentity] = [:]
        nextIdentityCache.reserveCapacity(pids.count)
        var candidates: [LightweightCandidate] = []
        candidates.reserveCapacity(pids.count)
        var trackerInputs: [RunawayCPUTracker.SampleInput] = []
        trackerInputs.reserveCapacity(pids.count)

        for pid in pids where pid > 0 {
            var ri = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &ri) { ptr in
                proc_pid_rusage(
                    pid,
                    RUSAGE_INFO_V6,
                    UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self)
                )
            }
            guard ok == 0 else { continue }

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

            let path: String
            if !isReusedPID, let cached = cachedPathsByPID[pid] {
                path = cached
            } else {
                path = Self.readProcessPath(pid: pid)
            }
            if !path.isEmpty {
                nextPaths[pid] = path
            }

            let identity: CachedIdentity
            if !isReusedPID,
               let cachedId = cachedIdentityByPID[pid],
               Self.isSameProcessInstance(
                   cachedId,
                   uid: currentUID,
                   startAbstime: startAbstime,
                   startTimeSec: 0,
                   startTimeUsec: 0,
                   knownPath: path
               ) {
                if cachedId.startAbstime == 0 && startAbstime != 0 {
                    identity = CachedIdentity(
                        uid: cachedId.uid,
                        startAbstime: startAbstime,
                        startTimeSec: cachedId.startTimeSec,
                        startTimeUsec: cachedId.startTimeUsec,
                        hasFullArgs: cachedId.hasFullArgs,
                        commandLine: cachedId.commandLine,
                        name: cachedId.name,
                        executablePath: cachedId.executablePath,
                        appGroupName: cachedId.appGroupName,
                        contextDetail: cachedId.contextDetail
                    )
                } else {
                    identity = cachedId
                }
            } else {
                let parsed = Self.extractIdentity(fromCommandLine: path, knownExecutablePath: path)
                identity = CachedIdentity(
                    uid: currentUID,
                    startAbstime: startAbstime,
                    startTimeSec: 0,
                    startTimeUsec: 0,
                    hasFullArgs: false,
                    commandLine: path,
                    name: parsed.name,
                    executablePath: parsed.executablePath,
                    appGroupName: parsed.appGroupName,
                    contextDetail: parsed.contextDetail
                )
            }
            nextIdentityCache[pid] = identity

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
        cachedPathsByPID = nextPaths
        cachedIdentityByPID = nextIdentityCache
        let sustainedMap = tracker.update(samples: trackerInputs, at: now)

        // Closed background anomaly check only constructs ProcessEntry structs for active or sustained-CPU processes.
        var activeEntries: [ProcessEntry] = []
        for cand in candidates {
            let sustained = sustainedMap[cand.pid] ?? 0
            guard cand.cpuPercent >= 20.0 || sustained > 0,
                  let identity = nextIdentityCache[cand.pid] else { continue }
            activeEntries.append(
                ProcessEntry(
                    pid: cand.pid,
                    ppid: 0,
                    uid: currentUID,
                    cpuPercent: cand.cpuPercent,
                    energyImpact: cand.energyImpact,
                    rssBytes: cand.footprintBytes,
                    elapsedText: "",
                    name: identity.name,
                    executablePath: identity.executablePath,
                    commandLine: identity.commandLine,
                    appGroupName: identity.appGroupName,
                    contextDetail: identity.contextDetail,
                    isOwnedByCurrentUser: true,
                    sustainedHighCPUSeconds: sustained
                )
            )
        }
        return activeEntries
    }

    /// Full process snapshot using incremental `/bin/ps` (`etime=` without `args=` after seed — 2× faster, 5× smaller stdout)
    /// fetching `args=` ONLY for newly spawned PIDs, merged with zero-fork `proc_pid_rusage` Mach-timebase deltas.
    public func sampleFullProcesses(now: Date = Date()) async -> [ProcessEntry] {
        switch await sampleFullProcessesOutcome(now: now) {
        case .complete(let entries), .degradedLightweight(let entries):
            return entries
        }
    }

    /// Full process snapshot that explicitly distinguishes a complete snapshot from a degraded lightweight fallback.
    /// Uses zero-fork `KERN_PROC_ALL` + `proc_pid_rusage` + incremental `KERN_PROCARGS2` on warm ticks,
    /// retaining `/bin/ps` for initial seed, periodic non-user system metric refresh, or incomplete native data.
    public func sampleFullProcessesOutcome(now: Date = Date()) async -> FullProcessSampleOutcome {
        await sampleFullProcessesOutcome(
            now: now,
            psRunner: { args, timeout in
                await CommandRunner.run(
                    executable: "/bin/ps",
                    arguments: args,
                    timeout: timeout,
                    captureStderr: false
                )
            },
            nativeOverrides: nil
        )
    }

    func sampleFullProcessesOutcome(
        now: Date = Date(),
        psRunner: @escaping @Sendable ([String], TimeInterval) async -> CommandResult,
        nativeOverrides: [Int32: NativeRusageOverride]?,
        kinfoProvider: (@Sendable () -> [NativeKInfoProc]?)? = nil,
        argsProvider: (@Sendable (Int32) -> String?)? = nil,
        pathProvider: (@Sendable (Int32) -> String)? = nil,
        rusageProvider: (@Sendable (Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6))? = nil
    ) async -> FullProcessSampleOutcome {
        let isInitialSeed = !hasCompletedFullSeed || cachedIdentityByPID.isEmpty
        let systemBaselineFresh: Bool = {
            guard let last = lastSystemPSRefreshAt else { return false }
            let age = now.timeIntervalSince(last)
            return age >= 0 && age < systemPSRefreshInterval
        }()
        let canAttemptNativeHotPath = enableNativeHotPath
            && nativeOverrides == nil
            && !isInitialSeed
            && systemBaselineFresh
            && !previousRusage.isEmpty

        let fetchedKInfo: [NativeKInfoProc]?
        if nativeOverrides == nil {
            if let kinfoProvider {
                fetchedKInfo = kinfoProvider()
            } else {
                fetchedKInfo = Self.listAllKInfoProcs()
            }
        } else {
            fetchedKInfo = nil
        }

        // Fast zero-fork native hot path: `KERN_PROC_ALL` + `proc_pid_rusage` (user UIDs) + `KERN_PROCARGS2` (cache misses only).
        if canAttemptNativeHotPath,
           let kinfoList = fetchedKInfo,
           !kinfoList.isEmpty,
           let nativeEntries = trySampleFullNativeHotPath(
               kinfoList: kinfoList,
               now: now,
               argsProvider: argsProvider,
               pathProvider: pathProvider,
               rusageProvider: rusageProvider
           ) {
            lastFullSampleBackend = .nativeHotPath
            return .complete(nativeEntries)
        }

        let psReason: FullProcessSampleBackend = isInitialSeed
            ? .psSeed
            : (canAttemptNativeHotPath ? .psFallback : .psPeriodicSystemRefresh)

        let psArgs = [
            "-axo",
            isInitialSeed
                ? "pid=,ppid=,uid=,%cpu=,rss=,etime=,args="
                : "pid=,ppid=,uid=,%cpu=,rss=,etime="
        ]
        async let psResultTask = psRunner(psArgs, 4.0)

        var nextPaths: [Int32: String] = [:]
        var nextRusage: [Int32: RusageSample] = [:]
        var startAbstimeByPID: [Int32: UInt64] = [:]
        var startTimeByPID: [Int32: (sec: Int64, usec: Int32)] = [:]
        var rusageCPUByPID: [Int32: Double] = [:]
        var rusageEnergyByPID: [Int32: Double] = [:]
        var rusageFootprintByPID: [Int32: UInt64] = [:]

        if let nativeOverrides {
            for (pid, ov) in nativeOverrides {
                if let cpu = ov.cpuPercent { rusageCPUByPID[pid] = cpu }
                if let impact = ov.energyImpact { rusageEnergyByPID[pid] = impact }
                if let fp = ov.footprintBytes { rusageFootprintByPID[pid] = fp }
                if ov.startAbstime != 0 { startAbstimeByPID[pid] = ov.startAbstime }
            }
        } else {
            let resolvePath = pathProvider ?? { Self.readProcessPath(pid: $0) }
            if let kinfoList = fetchedKInfo, !kinfoList.isEmpty {
                nextPaths.reserveCapacity(kinfoList.count)
                nextRusage.reserveCapacity(kinfoList.count)
                startAbstimeByPID.reserveCapacity(kinfoList.count)
                startTimeByPID.reserveCapacity(kinfoList.count)
                rusageFootprintByPID.reserveCapacity(kinfoList.count)

                for kp in kinfoList {
                    let pid = kp.pid
                    startTimeByPID[pid] = (kp.startTimeSec, kp.startTimeUsec)

                    var isReusedPID = false
                    if let cachedId = cachedIdentityByPID[pid],
                       cachedId.startTimeSec != 0,
                       (cachedId.startTimeSec != kp.startTimeSec || cachedId.startTimeUsec != kp.startTimeUsec) {
                        isReusedPID = true
                    }

                    // Only invoke `proc_pid_rusage` for current-user processes; non-owned UIDs always return EPERM unprivileged.
                    if kp.uid == currentUID {
                        let rusageRes: (ok: Int32, err: Int32, info: rusage_info_v6)
                        if let rusageProvider {
                            rusageRes = rusageProvider(pid)
                        } else {
                            var rawRI = rusage_info_v6()
                            errno = 0
                            let rawOK = withUnsafeMutablePointer(to: &rawRI) { ptr in
                                proc_pid_rusage(
                                    pid,
                                    RUSAGE_INFO_V6,
                                    UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self)
                                )
                            }
                            rusageRes = (rawOK, errno, rawRI)
                        }
                        if rusageRes.ok == 0 {
                            let ri = rusageRes.info
                            let startAbstime = ri.ri_proc_start_abstime
                            if startAbstime != 0 {
                                startAbstimeByPID[pid] = startAbstime
                            }
                            if let prev = previousRusage[pid],
                               prev.startAbstime != 0 && startAbstime != 0 && prev.startAbstime != startAbstime {
                                isReusedPID = true
                            }
                            if ri.ri_phys_footprint > 0 {
                                rusageFootprintByPID[pid] = ri.ri_phys_footprint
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
                                    rusageEnergyByPID[pid] = metrics.energyImpact
                                    // Use exact Mach-timebase CPU % (same counter as Activity Monitor) over 1.2s..15s windows.
                                    if dt >= 1.2 && dt <= 15.0 {
                                        rusageCPUByPID[pid] = metrics.cpuPercent
                                    }
                                } else {
                                    measuredCPU = prev.lastCPUPercent
                                    measuredImpact = prev.lastEnergyImpact
                                }
                            }
                            nextRusage[pid] = RusageSample(
                                cpuTicks: totalTicks,
                                idleWakeups: idleWkups,
                                startAbstime: startAbstime,
                                timestamp: now,
                                lastCPUPercent: measuredCPU,
                                lastEnergyImpact: measuredImpact
                            )
                        }
                    }

                    if !isReusedPID, let cached = cachedPathsByPID[pid] {
                        nextPaths[pid] = cached
                    } else {
                        let p = resolvePath(pid)
                        if !p.isEmpty {
                            nextPaths[pid] = p
                        }
                    }
                }
            } else {
                let livePIDs = Self.listAllPIDs()
                nextPaths.reserveCapacity(livePIDs.count)
                nextRusage.reserveCapacity(livePIDs.count)
                startAbstimeByPID.reserveCapacity(livePIDs.count)
                rusageFootprintByPID.reserveCapacity(livePIDs.count)

                for pid in livePIDs where pid > 0 {
                    let rusageRes: (ok: Int32, err: Int32, info: rusage_info_v6)
                    if let rusageProvider {
                        rusageRes = rusageProvider(pid)
                    } else {
                        var rawRI = rusage_info_v6()
                        errno = 0
                        let rawOK = withUnsafeMutablePointer(to: &rawRI) { ptr in
                            proc_pid_rusage(
                                pid,
                                RUSAGE_INFO_V6,
                                UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self)
                            )
                        }
                        rusageRes = (rawOK, errno, rawRI)
                    }

                    var isReusedPID = false
                    if rusageRes.ok == 0 {
                        let ri = rusageRes.info
                        let startAbstime = ri.ri_proc_start_abstime
                        if startAbstime != 0 {
                            startAbstimeByPID[pid] = startAbstime
                        }
                        if let prev = previousRusage[pid],
                           prev.startAbstime != 0 && startAbstime != 0 && prev.startAbstime != startAbstime {
                            isReusedPID = true
                        }

                        if ri.ri_phys_footprint > 0 {
                            rusageFootprintByPID[pid] = ri.ri_phys_footprint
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
                                rusageEnergyByPID[pid] = metrics.energyImpact
                                // Use exact Mach-timebase CPU % (same counter as Activity Monitor) over 1.2s..15s windows.
                                if dt >= 1.2 && dt <= 15.0 {
                                    rusageCPUByPID[pid] = metrics.cpuPercent
                                }
                            } else {
                                measuredCPU = prev.lastCPUPercent
                                measuredImpact = prev.lastEnergyImpact
                            }
                        }
                        nextRusage[pid] = RusageSample(
                            cpuTicks: totalTicks,
                            idleWakeups: idleWkups,
                            startAbstime: startAbstime,
                            timestamp: now,
                            lastCPUPercent: measuredCPU,
                            lastEnergyImpact: measuredImpact
                        )
                    }

                    if !isReusedPID, let cached = cachedPathsByPID[pid] {
                        nextPaths[pid] = cached
                    } else {
                        let p = resolvePath(pid)
                        if !p.isEmpty {
                            nextPaths[pid] = p
                        }
                    }
                }
            }
        }

        let result = await psResultTask
        if result.cancelled || Task.isCancelled {
            lastFullSampleBackend = .degradedLightweight
            return .degradedLightweight([])
        }
        guard result.exitCode == 0 && !result.timedOut && !result.truncated else {
            lastFullSampleBackend = .degradedLightweight
            return .degradedLightweight(sampleLightweightUserProcesses(now: now))
        }

        var nextIdentityCache: [Int32: CachedIdentity] = [:]
        nextIdentityCache.reserveCapacity(max(64, nextPaths.count))

        let ownPID = getpid()
        let transientProbes: Set<String> = ["ps", "lsof", "launchctl", "saum-smc"]

        let rawPrelim: [ProcessEntry]
        if isInitialSeed {
            rawPrelim = Self.parsePSOutput(
                result.stdout,
                currentUID: currentUID,
                sustainedByPID: [:],
                knownPathsByPID: nextPaths,
                startAbstimeByPID: startAbstimeByPID,
                startTimeByPID: startTimeByPID,
                cachedIdentityByPID: cachedIdentityByPID,
                updatedIdentityCache: &nextIdentityCache
            )
        } else {
            var missingPIDs: [Int32] = []
            let compactRows = Self.parseCompactPSOutput(
                result.stdout,
                ownPID: ownPID,
                knownPathsByPID: nextPaths,
                startAbstimeByPID: startAbstimeByPID,
                startTimeByPID: startTimeByPID,
                cachedIdentityByPID: cachedIdentityByPID,
                missingPIDs: &missingPIDs
            )

            // Resolve full `args=` ONLY for newly spawned or reused PIDs not yet valid in cache.
            if !missingPIDs.isEmpty {
                let chunkSize = 80
                var startIdx = 0
                while startIdx < missingPIDs.count {
                    if Task.isCancelled {
                        lastFullSampleBackend = .degradedLightweight
                        return .degradedLightweight([])
                    }
                    let endIdx = min(missingPIDs.count, startIdx + chunkSize)
                    let pidArg = missingPIDs[startIdx..<endIdx].map(String.init).joined(separator: ",")
                    let deltaRes = await psRunner(
                        ["-o", "pid=,ppid=,uid=,%cpu=,rss=,etime=,args=", "-p", pidArg],
                        2.5
                    )
                    if deltaRes.cancelled || Task.isCancelled {
                        lastFullSampleBackend = .degradedLightweight
                        return .degradedLightweight([])
                    }
                    if deltaRes.exitCode == 0
                        && !deltaRes.timedOut
                        && !deltaRes.truncated
                        && !deltaRes.stdout.isEmpty {
                        _ = Self.parsePSOutput(
                            deltaRes.stdout,
                            currentUID: currentUID,
                            sustainedByPID: [:],
                            knownPathsByPID: nextPaths,
                            startAbstimeByPID: startAbstimeByPID,
                            startTimeByPID: startTimeByPID,
                            cachedIdentityByPID: cachedIdentityByPID,
                            updatedIdentityCache: &nextIdentityCache
                        )
                    }
                    startIdx = endIdx
                }
            }

            var built: [ProcessEntry] = []
            built.reserveCapacity(compactRows.count)
            for idx in compactRows.indices {
                let row = compactRows[idx]
                let startAbstime = startAbstimeByPID[row.pid] ?? 0
                let st = startTimeByPID[row.pid] ?? (0, 0)
                let knownPath = nextPaths[row.pid]
                let resolved: CachedIdentity
                if let fromDelta = nextIdentityCache[row.pid] {
                    resolved = fromDelta
                } else if let hit = cachedIdentityByPID[row.pid],
                          Self.isSameProcessInstance(
                              hit,
                              uid: row.uid,
                              startAbstime: startAbstime,
                              startTimeSec: st.sec,
                              startTimeUsec: st.usec,
                              knownPath: knownPath
                          ) {
                    if hit.startTimeSec == 0 && st.sec != 0 {
                        let upgraded = CachedIdentity(
                            uid: hit.uid,
                            startAbstime: hit.startAbstime != 0 ? hit.startAbstime : startAbstime,
                            startTimeSec: st.sec,
                            startTimeUsec: st.usec,
                            hasFullArgs: hit.hasFullArgs,
                            commandLine: hit.commandLine,
                            name: hit.name,
                            executablePath: hit.executablePath,
                            appGroupName: hit.appGroupName,
                            contextDetail: hit.contextDetail
                        )
                        nextIdentityCache[row.pid] = upgraded
                        resolved = upgraded
                    } else {
                        nextIdentityCache[row.pid] = hit
                        resolved = hit
                    }
                } else {
                    let fallbackPath = knownPath ?? ""
                    let parsed = Self.extractIdentity(fromCommandLine: fallbackPath, knownExecutablePath: fallbackPath)
                    let fallback = CachedIdentity(
                        uid: row.uid,
                        startAbstime: startAbstime,
                        startTimeSec: st.sec,
                        startTimeUsec: st.usec,
                        hasFullArgs: false,
                        commandLine: fallbackPath,
                        name: parsed.name,
                        executablePath: parsed.executablePath,
                        appGroupName: parsed.appGroupName,
                        contextDetail: parsed.contextDetail
                    )
                    nextIdentityCache[row.pid] = fallback
                    resolved = fallback
                }

                built.append(
                    ProcessEntry(
                        pid: row.pid,
                        ppid: row.ppid,
                        uid: row.uid,
                        cpuPercent: row.cpuPercent,
                        rssBytes: row.rssBytes,
                        elapsedText: row.elapsedText,
                        name: resolved.name,
                        executablePath: resolved.executablePath,
                        commandLine: resolved.commandLine,
                        appGroupName: resolved.appGroupName,
                        contextDetail: resolved.contextDetail,
                        isOwnedByCurrentUser: row.uid == currentUID,
                        sustainedHighCPUSeconds: 0
                    )
                )
            }
            rawPrelim = built
        }

        if Task.isCancelled {
            lastFullSampleBackend = .degradedLightweight
            return .degradedLightweight([])
        }

        guard !rawPrelim.isEmpty else {
            lastFullSampleBackend = .degradedLightweight
            return .degradedLightweight(sampleLightweightUserProcesses(now: now))
        }

        // Commit all actor state atomically only after every `await` (including chunked `ps -p` delta fetches) succeeded uncancelled.
        if nativeOverrides == nil {
            cachedPathsByPID = nextPaths
            previousRusage = nextRusage
        }
        if isInitialSeed {
            hasCompletedFullSeed = true
        }

        let prelim = rawPrelim.filter { !($0.ppid == ownPID && transientProbes.contains($0.name)) }
        cachedIdentityByPID = nextIdentityCache

        // Refresh non-user system process baseline metrics (CPU & RSS from setuid `/bin/ps`) keyed by `(uid, startTime)`.
        var nextSystemMetrics: [Int32: CachedSystemMetrics] = [:]
        nextSystemMetrics.reserveCapacity(prelim.count / 2)
        for entry in prelim where entry.uid != currentUID {
            let st = startTimeByPID[entry.pid] ?? (0, 0)
            nextSystemMetrics[entry.pid] = CachedSystemMetrics(
                uid: entry.uid,
                startTimeSec: st.sec,
                startTimeUsec: st.usec,
                cpuPercent: entry.cpuPercent,
                rssBytes: entry.rssBytes
            )
        }
        cachedSystemMetricsByPID = nextSystemMetrics
        lastSystemPSRefreshAt = now
        lastFullSampleBackend = psReason

        // Resolve each process's effective metrics FIRST so RunawayCPUTracker and UI rows consume the exact same CPU value.
        var trackerInputs: [RunawayCPUTracker.SampleInput] = []
        trackerInputs.reserveCapacity(prelim.count)
        var effectiveMetrics: [(cpu: Double, impact: Double, memory: UInt64)] = []
        effectiveMetrics.reserveCapacity(prelim.count)

        for entry in prelim {
            let cpu = rusageCPUByPID[entry.pid] ?? entry.cpuPercent
            let impact = rusageEnergyByPID[entry.pid] ?? cpu
            // Prefer true kernel `phys_footprint` (matches Activity Monitor's Memory column, excluding ~70MB shared dyld frameworks).
            let memoryBytes = rusageFootprintByPID[entry.pid] ?? entry.rssBytes
            effectiveMetrics.append((cpu: cpu, impact: impact, memory: memoryBytes))
            trackerInputs.append(RunawayCPUTracker.SampleInput(pid: entry.pid, name: entry.name, cpuPercent: cpu))
        }

        let sustainedMap = tracker.update(samples: trackerInputs, at: now)

        var finalized: [ProcessEntry] = []
        finalized.reserveCapacity(prelim.count)
        for idx in prelim.indices {
            let entry = prelim[idx]
            let m = effectiveMetrics[idx]
            finalized.append(
                ProcessEntry(
                    pid: entry.pid,
                    ppid: entry.ppid,
                    uid: entry.uid,
                    cpuPercent: m.cpu,
                    energyImpact: m.impact,
                    rssBytes: m.memory,
                    elapsedText: entry.elapsedText,
                    name: entry.name,
                    executablePath: entry.executablePath,
                    commandLine: entry.commandLine,
                    appGroupName: entry.appGroupName,
                    contextDetail: entry.contextDetail,
                    isOwnedByCurrentUser: entry.isOwnedByCurrentUser,
                    sustainedHighCPUSeconds: sustainedMap[entry.pid] ?? 0
                )
            )
        }
        return .complete(finalized)
    }

    /// Zero-fork native full snapshot using `KERN_PROC_ALL` + `proc_pid_rusage` + `KERN_PROCARGS2` (for cache misses only).
    /// Returns `nil` (without mutating caches or runaway state) to trigger `/bin/ps` fallback whenever any live
    /// current-user process fails `proc_pid_rusage`, any delta window is stale, or system baseline metrics are missing.
}

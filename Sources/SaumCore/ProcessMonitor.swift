import Darwin
import Foundation

struct ProcessPathProbeState: Sendable {
    var path = ""
    var probedAt: Date?
    func shouldProbe(now: Date, reused: Bool, cpuRegressed: Bool) -> Bool { reused || cpuRegressed || path.isEmpty || probedAt.map { now.timeIntervalSince($0) >= 60 } ?? true }
}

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

/// Actor-isolated process sampler supporting lightweight top-N menubar telemetry and full process-tree snapshots.
///
/// Pipeline & Companion Types:
/// - Hot path (`nativeHotPath`): Enumerates PIDs via `sysctl` (`KERN_PROC_ALL`), computes CPU/wakeups/footprint via
///   zero-fork `proc_pid_rusage`, and reuses `CachedIdentity` keyed by `(pid, startTimeSec, startTimeUsec)` to guard
///   against PID wrap-around reuse.
/// - Fallback / Seed (`ProcessPSParser`): Runs `/bin/ps` via `CommandRunner` on cold start, periodic root/system
///   refresh, or when new user processes need full command-line arguments (`ProcessIdentityResolver`).
/// - Downstream UI derivation (`ProcessTreeBuilder`, `ProcessDisplayDeriver`, `ProcessSnapshotCommitGuard`): Pure
///   value-type stages executed off the main actor before atomic commit to `AppState`.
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

    struct CompactPSRow {
        let pid: Int32
        let ppid: Int32
        let uid: UInt32
        let cpuPercent: Double
        let rssBytes: UInt64
        let elapsedText: String
    }

    var tracker: RunawayCPUTracker
    var previousRusage: [Int32: RusageSample] = [:]
    var cachedPathsByPID: [Int32: String] = [:]
    var pathProbeDatesByPID: [Int32: Date] = [:]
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

    struct FullNativeMetricsBuffer {
        var nextPaths: [Int32: String] = [:]
        var nextRusage: [Int32: RusageSample] = [:]
        var startAbstimeByPID: [Int32: UInt64] = [:]
        var startTimeByPID: [Int32: (sec: Int64, usec: Int32)] = [:]
        var rusageCPUByPID: [Int32: Double] = [:]
        var rusageEnergyByPID: [Int32: Double] = [:]
        var rusageFootprintByPID: [Int32: UInt64] = [:]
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

        let metrics = collectFullNativeMetrics(
            nativeOverrides: nativeOverrides,
            fetchedKInfo: fetchedKInfo,
            now: now,
            pathProvider: pathProvider,
            rusageProvider: rusageProvider
        )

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
        nextIdentityCache.reserveCapacity(max(64, metrics.nextPaths.count))
        let ownPID = getpid()

        let rawPrelim: [ProcessEntry]
        if isInitialSeed {
            rawPrelim = Self.parsePSOutput(
                result.stdout,
                currentUID: currentUID,
                sustainedByPID: [:],
                knownPathsByPID: metrics.nextPaths,
                startAbstimeByPID: metrics.startAbstimeByPID,
                startTimeByPID: metrics.startTimeByPID,
                cachedIdentityByPID: cachedIdentityByPID,
                updatedIdentityCache: &nextIdentityCache
            )
        } else {
            guard let resolved = await resolveCompactPSRows(
                stdout: result.stdout,
                ownPID: ownPID,
                metrics: metrics,
                psRunner: psRunner,
                nextIdentityCache: &nextIdentityCache
            ) else {
                lastFullSampleBackend = .degradedLightweight
                return .degradedLightweight([])
            }
            rawPrelim = resolved
        }

        if Task.isCancelled {
            lastFullSampleBackend = .degradedLightweight
            return .degradedLightweight([])
        }
        guard !rawPrelim.isEmpty else {
            lastFullSampleBackend = .degradedLightweight
            return .degradedLightweight(sampleLightweightUserProcesses(now: now))
        }

        // Commit all actor state atomically only after every `await` succeeded uncancelled.
        if nativeOverrides == nil {
            cachedPathsByPID = metrics.nextPaths
            pathProbeDatesByPID = pathProbeDatesByPID.filter { metrics.nextPaths[$0.key] != nil }
            previousRusage = metrics.nextRusage
        }
        if isInitialSeed { hasCompletedFullSeed = true }

        let transientProbes: Set<String> = ["ps", "lsof", "launchctl", "saum-smc"]
        let prelim = rawPrelim.filter { !($0.ppid == ownPID && transientProbes.contains($0.name)) }
        cachedIdentityByPID = nextIdentityCache
        updateSystemMetricsBaseline(from: prelim, startTimeByPID: metrics.startTimeByPID, now: now, backend: psReason)

        return .complete(finalizeFullProcessEntries(prelim: prelim, metrics: metrics, now: now))
    }

    private func resolveCompactPSRows(
        stdout: String,
        ownPID: Int32,
        metrics: FullNativeMetricsBuffer,
        psRunner: @escaping @Sendable ([String], TimeInterval) async -> CommandResult,
        nextIdentityCache: inout [Int32: CachedIdentity]
    ) async -> [ProcessEntry]? {
        var missingPIDs: [Int32] = []
        let compactRows = Self.parseCompactPSOutput(
            stdout,
            ownPID: ownPID,
            knownPathsByPID: metrics.nextPaths,
            startAbstimeByPID: metrics.startAbstimeByPID,
            startTimeByPID: metrics.startTimeByPID,
            cachedIdentityByPID: cachedIdentityByPID,
            missingPIDs: &missingPIDs
        )

        // Resolve full `args=` ONLY for newly spawned or reused PIDs not yet valid in cache.
        if !missingPIDs.isEmpty {
            let chunkSize = 80
            var startIdx = 0
            while startIdx < missingPIDs.count {
                if Task.isCancelled { return nil }
                let endIdx = min(missingPIDs.count, startIdx + chunkSize)
                let pidArg = missingPIDs[startIdx..<endIdx].map(String.init).joined(separator: ",")
                let deltaRes = await psRunner(["-o", "pid=,ppid=,uid=,%cpu=,rss=,etime=,args=", "-p", pidArg], 2.5)
                if deltaRes.cancelled || Task.isCancelled { return nil }
                if deltaRes.exitCode == 0 && !deltaRes.timedOut && !deltaRes.truncated && !deltaRes.stdout.isEmpty {
                    _ = Self.parsePSOutput(
                        deltaRes.stdout,
                        currentUID: currentUID,
                        sustainedByPID: [:],
                        knownPathsByPID: metrics.nextPaths,
                        startAbstimeByPID: metrics.startAbstimeByPID,
                        startTimeByPID: metrics.startTimeByPID,
                        cachedIdentityByPID: cachedIdentityByPID,
                        updatedIdentityCache: &nextIdentityCache
                    )
                }
                startIdx = endIdx
            }
        }

        var built: [ProcessEntry] = []
        built.reserveCapacity(compactRows.count)
        for row in compactRows {
            let startAbstime = metrics.startAbstimeByPID[row.pid] ?? 0
            let st = metrics.startTimeByPID[row.pid] ?? (0, 0)
            let knownPath = metrics.nextPaths[row.pid]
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
                    let upgraded = ProcessIdentityResolver.enriched(
                        hit,
                        startAbstime: startAbstime,
                        startTimeSec: st.sec,
                        startTimeUsec: st.usec
                    )
                    nextIdentityCache[row.pid] = upgraded
                    resolved = upgraded
                } else {
                    nextIdentityCache[row.pid] = hit
                    resolved = hit
                }
            } else {
                let fallbackPath = knownPath ?? ""
                let fallback = ProcessIdentityResolver.makeCachedIdentity(
                    uid: row.uid,
                    startAbstime: startAbstime,
                    startTimeSec: st.sec,
                    startTimeUsec: st.usec,
                    hasFullArgs: false,
                    commandLine: fallbackPath,
                    knownExecutablePath: fallbackPath
                )
                nextIdentityCache[row.pid] = fallback
                resolved = fallback
            }

            built.append(
                ProcessEntryBuilder.make(
                    pid: row.pid,
                    ppid: row.ppid,
                    uid: row.uid,
                    identity: resolved,
                    cpuPercent: row.cpuPercent,
                    rssBytes: row.rssBytes,
                    elapsedText: row.elapsedText,
                    isOwnedByCurrentUser: row.uid == currentUID,
                    sustainedHighCPUSeconds: 0
                )
            )
        }
        return built
    }

    private func updateSystemMetricsBaseline(
        from prelim: [ProcessEntry],
        startTimeByPID: [Int32: (sec: Int64, usec: Int32)],
        now: Date,
        backend: FullProcessSampleBackend
    ) {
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
        lastFullSampleBackend = backend
    }

    private func finalizeFullProcessEntries(
        prelim: [ProcessEntry],
        metrics: FullNativeMetricsBuffer,
        now: Date
    ) -> [ProcessEntry] {
        // Resolve each process's effective metrics FIRST so RunawayCPUTracker and UI rows consume the exact same CPU value.
        var trackerInputs: [RunawayCPUTracker.SampleInput] = []
        trackerInputs.reserveCapacity(prelim.count)
        var effectiveMetrics: [(cpu: Double, impact: Double, memory: UInt64)] = []
        effectiveMetrics.reserveCapacity(prelim.count)

        for entry in prelim {
            let cpu = metrics.rusageCPUByPID[entry.pid] ?? entry.cpuPercent
            let impact = metrics.rusageEnergyByPID[entry.pid] ?? cpu
            // Prefer true kernel `phys_footprint` (matches Activity Monitor's Memory column, excluding ~70MB shared dyld frameworks).
            let memoryBytes = metrics.rusageFootprintByPID[entry.pid] ?? entry.rssBytes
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
                ProcessEntryBuilder.make(
                    entry: entry,
                    cpuPercent: m.cpu,
                    energyImpact: m.impact,
                    rssBytes: m.memory,
                    sustainedHighCPUSeconds: sustainedMap[entry.pid] ?? 0
                )
            )
        }
        return finalized
    }

    /// Zero-fork native full snapshot using `KERN_PROC_ALL` + `proc_pid_rusage` + `KERN_PROCARGS2` (for cache misses only).
    /// Returns `nil` (without mutating caches or runaway state) to trigger `/bin/ps` fallback whenever any live
    /// current-user process fails `proc_pid_rusage`, any delta window is stale, or system baseline metrics are missing.
}

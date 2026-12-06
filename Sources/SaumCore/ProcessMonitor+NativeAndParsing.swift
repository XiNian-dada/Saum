import Darwin
import Foundation

/// Tracks consecutive high-CPU durations per `(pid, name)` pair to flag runaway processes.
extension ProcessMonitor {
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
        let readRusage: (Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6) = rusageProvider ?? { targetPID in
            var ri = rusage_info_v6()
            errno = 0
            let ok = withUnsafeMutablePointer(to: &ri) { ptr in
                proc_pid_rusage(
                    targetPID,
                    RUSAGE_INFO_V6,
                    UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self)
                )
            }
            return (ok, errno, ri)
        }

        var nextRusage: [Int32: RusageSample] = [:]
        nextRusage.reserveCapacity(kinfoList.count)
        var nextPaths: [Int32: String] = [:]
        nextPaths.reserveCapacity(kinfoList.count)
        var nextIdentityCache: [Int32: CachedIdentity] = [:]
        nextIdentityCache.reserveCapacity(kinfoList.count)
        var nextSystemMetrics: [Int32: CachedSystemMetrics] = [:]
        nextSystemMetrics.reserveCapacity(kinfoList.count / 2)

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
                   (sysCached.startTimeSec == 0 || (sysCached.startTimeSec == kp.startTimeSec && sysCached.startTimeUsec == kp.startTimeUsec)) {
                    cpuPercent = sysCached.cpuPercent
                    energyImpact = sysCached.cpuPercent
                    memoryBytes = sysCached.rssBytes
                    nextSystemMetrics[pid] = CachedSystemMetrics(
                        uid: kp.uid,
                        startTimeSec: kp.startTimeSec,
                        startTimeUsec: kp.startTimeUsec,
                        cpuPercent: sysCached.cpuPercent,
                        rssBytes: sysCached.rssBytes
                    )
                }
            }

            // Probe the live image for every PID; only re-read command-line arguments when instance or image identity changes.
            let identity: CachedIdentity
            let observedPath = resolvePath(pid)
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
                    identity = CachedIdentity(
                        uid: hit.uid,
                        startAbstime: hit.startAbstime != 0 ? hit.startAbstime : startAbstime,
                        startTimeSec: hit.startTimeSec != 0 ? hit.startTimeSec : kp.startTimeSec,
                        startTimeUsec: hit.startTimeSec != 0 ? hit.startTimeUsec : kp.startTimeUsec,
                        hasFullArgs: hit.hasFullArgs,
                        commandLine: hit.commandLine,
                        name: hit.name,
                        executablePath: hit.executablePath,
                        appGroupName: hit.appGroupName,
                        contextDetail: hit.contextDetail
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

                let parsed = Self.extractIdentity(
                    fromCommandLine: commandLine,
                    knownExecutablePath: path.isEmpty ? nil : path
                )
                let resolvedName = parsed.name.isEmpty ? kp.comm : parsed.name
                identity = CachedIdentity(
                    uid: kp.uid,
                    startAbstime: startAbstime,
                    startTimeSec: kp.startTimeSec,
                    startTimeUsec: kp.startTimeUsec,
                    hasFullArgs: hasFullArgs,
                    commandLine: commandLine,
                    name: resolvedName,
                    executablePath: parsed.executablePath.isEmpty ? path : parsed.executablePath,
                    appGroupName: parsed.appGroupName,
                    contextDetail: parsed.contextDetail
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
        cachedIdentityByPID = nextIdentityCache
        cachedSystemMetricsByPID = nextSystemMetrics

        let sustainedMap = tracker.update(samples: trackerInputs, at: now)

        var finalized: [ProcessEntry] = []
        finalized.reserveCapacity(pending.count)
        for item in pending {
            finalized.append(
                ProcessEntry(
                    pid: item.pid,
                    ppid: item.ppid,
                    uid: item.uid,
                    cpuPercent: item.cpuPercent,
                    energyImpact: item.energyImpact,
                    rssBytes: item.rssBytes,
                    elapsedText: item.elapsedText,
                    name: item.identity.name,
                    executablePath: item.identity.executablePath,
                    commandLine: item.identity.commandLine,
                    appGroupName: item.identity.appGroupName,
                    contextDetail: item.identity.contextDetail,
                    isOwnedByCurrentUser: item.isOwnedByCurrentUser,
                    sustainedHighCPUSeconds: sustainedMap[item.pid] ?? 0
                )
            )
        }
        return finalized
    }

    @inline(__always)
    static func isSameProcessInstance(
        _ cached: CachedIdentity,
        uid: UInt32,
        startAbstime: UInt64,
        startTimeSec: Int64,
        startTimeUsec: Int32,
        knownPath: String?
    ) -> Bool {
        guard cached.uid == uid else { return false }
        if cached.startAbstime != 0 && startAbstime != 0 && cached.startAbstime != startAbstime {
            return false
        }
        if cached.startTimeSec != 0 && startTimeSec != 0
            && (cached.startTimeSec != startTimeSec || cached.startTimeUsec != startTimeUsec) {
            return false
        }
        if let knownPath, !knownPath.isEmpty, !cached.executablePath.isEmpty, cached.executablePath != knownPath {
            return false
        }
        return true
    }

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

    struct CompactPSRow {
        let pid: Int32
        let ppid: Int32
        let uid: UInt32
        let cpuPercent: Double
        let rssBytes: UInt64
        let elapsedText: String
    }

    static func parseCompactPSOutput(
        _ output: String,
        ownPID: Int32,
        knownPathsByPID: [Int32: String],
        startAbstimeByPID: [Int32: UInt64],
        startTimeByPID: [Int32: (sec: Int64, usec: Int32)],
        cachedIdentityByPID: [Int32: CachedIdentity],
        missingPIDs: inout [Int32]
    ) -> [CompactPSRow] {
        var rows: [CompactPSRow] = []
        rows.reserveCapacity(512)

        let utf8 = output.utf8
        var lineStart = utf8.startIndex
        let end = utf8.endIndex

        while lineStart < end {
            var lineEnd = lineStart
            while lineEnd < end && utf8[lineEnd] != 10 && utf8[lineEnd] != 13 {
                lineEnd = utf8.index(after: lineEnd)
            }

            var idx = lineStart
            func nextToken() -> Substring.UTF8View? {
                while idx < lineEnd && isASCIIWhitespace(utf8[idx]) {
                    idx = utf8.index(after: idx)
                }
                guard idx < lineEnd else { return nil }
                let tokStart = idx
                while idx < lineEnd && !isASCIIWhitespace(utf8[idx]) {
                    idx = utf8.index(after: idx)
                }
                return utf8[tokStart..<idx]
            }

            if let pidSlice = nextToken(),
               let ppidSlice = nextToken(),
               let uidSlice = nextToken(),
               let cpuSlice = nextToken(),
               let rssSlice = nextToken(),
               let etimeSlice = nextToken(),
               let pid = Int32(Substring(pidSlice)),
               let ppid = Int32(Substring(ppidSlice)),
               let uid = UInt32(Substring(uidSlice)),
               let cpu = Double(Substring(cpuSlice)),
               let rssKB = UInt64(Substring(rssSlice))
            {
                // Skip our own already-exited transient `/bin/ps` probe so it neither pollutes the tree
                // nor triggers a pointless delta `ps -p` lookup for a dead PID.
                if ppid == ownPID && (knownPathsByPID[pid] ?? "").isEmpty && cachedIdentityByPID[pid] == nil {
                    lineStart = lineEnd
                    while lineStart < end && (utf8[lineStart] == 10 || utf8[lineStart] == 13) {
                        lineStart = utf8.index(after: lineStart)
                    }
                    continue
                }

                let elapsed = String(Substring(etimeSlice))
                rows.append(
                    CompactPSRow(
                        pid: pid,
                        ppid: ppid,
                        uid: uid,
                        cpuPercent: cpu,
                        rssBytes: rssKB * 1024,
                        elapsedText: elapsed
                    )
                )

                let startAbstime = startAbstimeByPID[pid] ?? 0
                let st = startTimeByPID[pid] ?? (0, 0)
                if let hit = cachedIdentityByPID[pid],
                   hit.hasFullArgs,
                   isSameProcessInstance(
                       hit,
                       uid: uid,
                       startAbstime: startAbstime,
                       startTimeSec: st.sec,
                       startTimeUsec: st.usec,
                       knownPath: knownPathsByPID[pid]
                   ) {
                    // Valid full-args cache hit for the exact same process instance.
                } else {
                    missingPIDs.append(pid)
                }
            }

            lineStart = lineEnd
            while lineStart < end && (utf8[lineStart] == 10 || utf8[lineStart] == 13) {
                lineStart = utf8.index(after: lineStart)
            }
        }

        return rows
    }

    /// Pure parser for `/bin/ps -axo pid=,ppid=,uid=,%cpu=,rss=,etime=,args=`.
    public static func parsePSOutput(
        _ output: String,
        currentUID: UInt32,
        sustainedByPID: [Int32: TimeInterval],
        knownPathsByPID: [Int32: String] = [:]
    ) -> [ProcessEntry] {
        var unusedCache: [Int32: CachedIdentity] = [:]
        return parsePSOutput(
            output,
            currentUID: currentUID,
            sustainedByPID: sustainedByPID,
            knownPathsByPID: knownPathsByPID,
            startAbstimeByPID: [:],
            startTimeByPID: [:],
            cachedIdentityByPID: [:],
            updatedIdentityCache: &unusedCache
        )
    }

    static func parsePSOutput(
        _ output: String,
        currentUID: UInt32,
        sustainedByPID: [Int32: TimeInterval],
        knownPathsByPID: [Int32: String],
        startAbstimeByPID: [Int32: UInt64],
        startTimeByPID: [Int32: (sec: Int64, usec: Int32)],
        cachedIdentityByPID: [Int32: CachedIdentity],
        updatedIdentityCache: inout [Int32: CachedIdentity]
    ) -> [ProcessEntry] {
        var entries: [ProcessEntry] = []
        entries.reserveCapacity(512)

        let utf8 = output.utf8
        var lineStart = utf8.startIndex
        let end = utf8.endIndex

        while lineStart < end {
            var lineEnd = lineStart
            while lineEnd < end && utf8[lineEnd] != 10 && utf8[lineEnd] != 13 {
                lineEnd = utf8.index(after: lineEnd)
            }

            if let entry = parsePSUTF8Line(
                utf8,
                start: lineStart,
                end: lineEnd,
                currentUID: currentUID,
                sustainedByPID: sustainedByPID,
                knownPathsByPID: knownPathsByPID,
                startAbstimeByPID: startAbstimeByPID,
                startTimeByPID: startTimeByPID,
                cachedIdentityByPID: cachedIdentityByPID,
                updatedIdentityCache: &updatedIdentityCache
            ) {
                entries.append(entry)
            }

            lineStart = lineEnd
            while lineStart < end && (utf8[lineStart] == 10 || utf8[lineStart] == 13) {
                lineStart = utf8.index(after: lineStart)
            }
        }

        return entries
    }

    @inline(__always)
    static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 9
    }

    static func parsePSUTF8Line(
        _ utf8: String.UTF8View,
        start: String.UTF8View.Index,
        end: String.UTF8View.Index,
        currentUID: UInt32,
        sustainedByPID: [Int32: TimeInterval],
        knownPathsByPID: [Int32: String],
        startAbstimeByPID: [Int32: UInt64],
        startTimeByPID: [Int32: (sec: Int64, usec: Int32)],
        cachedIdentityByPID: [Int32: CachedIdentity],
        updatedIdentityCache: inout [Int32: CachedIdentity]
    ) -> ProcessEntry? {
        var idx = start
        var trimEnd = end
        while trimEnd > idx && isASCIIWhitespace(utf8[utf8.index(before: trimEnd)]) {
            trimEnd = utf8.index(before: trimEnd)
        }

        func nextToken() -> Substring.UTF8View? {
            while idx < trimEnd && isASCIIWhitespace(utf8[idx]) {
                idx = utf8.index(after: idx)
            }
            guard idx < trimEnd else { return nil }
            let tokStart = idx
            while idx < trimEnd && !isASCIIWhitespace(utf8[idx]) {
                idx = utf8.index(after: idx)
            }
            return utf8[tokStart..<idx]
        }

        guard let pidSlice = nextToken(),
              let ppidSlice = nextToken(),
              let uidSlice = nextToken(),
              let cpuSlice = nextToken(),
              let rssSlice = nextToken(),
              let etimeSlice = nextToken() else {
            return nil
        }

        while idx < trimEnd && isASCIIWhitespace(utf8[idx]) {
            idx = utf8.index(after: idx)
        }
        guard idx < trimEnd else { return nil }

        guard let pid = Int32(Substring(pidSlice)),
              let ppid = Int32(Substring(ppidSlice)),
              let uid = UInt32(Substring(uidSlice)),
              let cpu = Double(Substring(cpuSlice)),
              let rssKB = UInt64(Substring(rssSlice)) else {
            return nil
        }

        let elapsed = String(Substring(etimeSlice))
        let fullArgs = String(Substring(utf8[idx..<trimEnd]))
        let startAbstime = startAbstimeByPID[pid] ?? 0
        let st = startTimeByPID[pid] ?? (0, 0)

        let resolved: CachedIdentity
        if let hit = cachedIdentityByPID[pid],
           hit.hasFullArgs,
           hit.commandLine == fullArgs,
           isSameProcessInstance(
               hit,
               uid: uid,
               startAbstime: startAbstime,
               startTimeSec: st.sec,
               startTimeUsec: st.usec,
               knownPath: knownPathsByPID[pid]
           ) {
            if (hit.startAbstime == 0 && startAbstime != 0) || (hit.startTimeSec == 0 && st.sec != 0) {
                resolved = CachedIdentity(
                    uid: hit.uid,
                    startAbstime: hit.startAbstime != 0 ? hit.startAbstime : startAbstime,
                    startTimeSec: hit.startTimeSec != 0 ? hit.startTimeSec : st.sec,
                    startTimeUsec: hit.startTimeSec != 0 ? hit.startTimeUsec : st.usec,
                    hasFullArgs: true,
                    commandLine: hit.commandLine,
                    name: hit.name,
                    executablePath: hit.executablePath,
                    appGroupName: hit.appGroupName,
                    contextDetail: hit.contextDetail
                )
            } else {
                resolved = hit
            }
        } else {
            let parsed = extractIdentity(
                fromCommandLine: fullArgs,
                knownExecutablePath: knownPathsByPID[pid]
            )
            resolved = CachedIdentity(
                uid: uid,
                startAbstime: startAbstime,
                startTimeSec: st.sec,
                startTimeUsec: st.usec,
                hasFullArgs: true,
                commandLine: fullArgs,
                name: parsed.name,
                executablePath: parsed.executablePath,
                appGroupName: parsed.appGroupName,
                contextDetail: parsed.contextDetail
            )
        }
        updatedIdentityCache[pid] = resolved

        return ProcessEntry(
            pid: pid,
            ppid: ppid,
            uid: uid,
            cpuPercent: cpu,
            rssBytes: rssKB * 1024,
            elapsedText: elapsed,
            name: resolved.name,
            executablePath: resolved.executablePath,
            commandLine: fullArgs,
            appGroupName: resolved.appGroupName,
            contextDetail: resolved.contextDetail,
            isOwnedByCurrentUser: uid == currentUID,
            sustainedHighCPUSeconds: sustainedByPID[pid] ?? 0
        )
    }

    /// Extracts display name, executable path, enclosing `.app` bundle group, and runtime/helper context from full `args=`.
    public static func extractIdentity(
        fromCommandLine commandLine: String,
        knownExecutablePath: String? = nil
    ) -> (name: String, executablePath: String, appGroupName: String?, contextDetail: String?) {
        let trimmed = commandLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ("unknown", "", nil, nil)
        }

        let (execPath, argsString) = splitExecutableAndArgs(commandLine: trimmed, knownExecutablePath: knownExecutablePath)
        let name: String
        if execPath.hasPrefix("/") {
            let trimmedSlashes = execPath.drop { _ in false }
            if let slashIdx = trimmedSlashes.lastIndex(of: "/") {
                let after = trimmedSlashes[trimmedSlashes.index(after: slashIdx)...]
                name = after.isEmpty ? execPath : String(after)
            } else {
                name = execPath
            }
        } else {
            name = execPath
        }

        let appGroupName = extractAppGroupName(from: execPath)
        let contextDetail = extractContextDetail(
            name: name,
            execPath: execPath,
            argsString: argsString
        )

        return (name, execPath, appGroupName, contextDetail)
    }

    static func splitExecutableAndArgs(
        commandLine: String,
        knownExecutablePath: String?
    ) -> (executablePath: String, argsString: String) {
        if let known = knownExecutablePath, !known.isEmpty, commandLine.hasPrefix(known) {
            let nextIdx = commandLine.index(commandLine.startIndex, offsetBy: known.count)
            if nextIdx == commandLine.endIndex || commandLine[nextIdx].isWhitespace {
                let rest = String(commandLine[nextIdx...]).trimmingCharacters(in: .whitespaces)
                return (known, rest)
            }
        }

        guard commandLine.hasPrefix("/") else {
            if let wsIdx = commandLine.firstIndex(where: \.isWhitespace) {
                let exec = String(commandLine[..<wsIdx])
                let rest = String(commandLine[wsIdx...]).trimmingCharacters(in: .whitespaces)
                return (exec, rest)
            }
            return (commandLine, "")
        }

        // Check for `.app/` or `.framework/` or `.appex/` paths that commonly contain spaces.
        let bundleMarkers = [".app/Contents/MacOS/", ".app/Contents/Helpers/", ".app/Contents/SharedSupport/", ".app/Contents/PlugIns/", ".app/Contents/Resources/", ".appex/Contents/MacOS/", ".bundle/Contents/MacOS/"]
        var anchorEnd: String.Index?
        for marker in bundleMarkers {
            if let range = commandLine.range(of: marker, options: .backwards) {
                if anchorEnd == nil || range.upperBound > anchorEnd! {
                    anchorEnd = range.upperBound
                }
            }
        }

        if let afterAnchor = anchorEnd {
            let boundaryTokens = [" --", " -", " /", " Run "]
            var splitIdx = commandLine.endIndex
            for token in bundleMarkers.isEmpty ? [] : boundaryTokens {
                if let range = commandLine.range(of: token, range: afterAnchor..<commandLine.endIndex),
                   range.lowerBound < splitIdx {
                    splitIdx = range.lowerBound
                }
            }
            let exec = String(commandLine[..<splitIdx]).trimmingCharacters(in: .whitespaces)
            let rest = splitIdx < commandLine.endIndex
                ? String(commandLine[splitIdx...]).trimmingCharacters(in: .whitespaces)
                : ""
            return (exec, rest)
        }

        // Fallback: check `" -"` or `" /"` when path has `Application Support`, else split on first whitespace.
        if commandLine.contains("Application Support/") {
            var splitIdx = commandLine.endIndex
            for token in [" --", " -", " /"] {
                if let range = commandLine.range(of: token), range.lowerBound < splitIdx {
                    splitIdx = range.lowerBound
                }
            }
            let exec = String(commandLine[..<splitIdx]).trimmingCharacters(in: .whitespaces)
            let rest = splitIdx < commandLine.endIndex
                ? String(commandLine[splitIdx...]).trimmingCharacters(in: .whitespaces)
                : ""
            return (exec, rest)
        }

        if let wsIdx = commandLine.firstIndex(where: \.isWhitespace) {
            let exec = String(commandLine[..<wsIdx])
            let rest = String(commandLine[wsIdx...]).trimmingCharacters(in: .whitespaces)
            return (exec, rest)
        }
        return (commandLine, "")
    }

    static func extractAppGroupName(from path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        for component in path.split(separator: "/") where component.hasSuffix(".app") {
            let raw = String(component.dropLast(4))
            if !raw.isEmpty {
                return raw
            }
        }
        return nil
    }

    static func extractContextDetail(
        name: String,
        execPath: String,
        argsString: String
    ) -> String? {
        // 1. Electron / Chromium / CEF helper roles
        if argsString.contains("--type=renderer") {
            return argsString.contains("--extension-process") ? "Extension Renderer" : "Renderer"
        }
        if argsString.contains("--type=gpu-process") {
            return "GPU Process"
        }
        if let range = argsString.range(of: "--utility-sub-type=") {
            let tail = argsString[range.upperBound...].prefix(while: { !$0.isWhitespace })
            let short = tail.split(separator: ".").last.map(String.init) ?? String(tail)
            if !short.isEmpty {
                return short
            }
        }
        if argsString.contains("ptype=crashpad-handler") {
            return "Crashpad"
        }

        // 2. App extension (.appex)
        for component in execPath.split(separator: "/") where component.hasSuffix(".appex") {
            return String(component.dropLast(6))
        }

        // 3. Generic interpreters & shells
        let lowerName = name.lowercased()
        let isInterpreter = lowerName == "node"
            || lowerName.hasPrefix("python")
            || lowerName == "ruby"
            || lowerName == "perl"
            || lowerName == "java"
            || lowerName == "zsh"
            || lowerName == "bash"
            || lowerName == "sh"

        if isInterpreter && !argsString.isEmpty {
            let tokens = argsString.split(whereSeparator: \.isWhitespace).map(String.init)
            var idx = 0
            let flagsWithValues = Set(["--config", "--host", "--port", "--upstream", "-d", "-f", "--style", "--predicate", "--level", "-r", "--require", "--import"])
            while idx < tokens.count {
                let tok = tokens[idx]
                if tok == "-c", idx + 1 < tokens.count {
                    let snippet = tokens[(idx + 1)...].joined(separator: " ")
                    return String(snippet.prefix(54))
                }
                if tok == "-m", idx + 1 < tokens.count {
                    return "-m \(tokens[idx + 1])"
                }
                if flagsWithValues.contains(tok) {
                    idx += 2
                    continue
                }
                if tok.hasPrefix("-") {
                    idx += 1
                    continue
                }
                return compactTargetToken(tok)
            }
        }

        // 4. Special known tools (gunicorn / uvicorn / llama-server)
        if lowerName == "gunicorn" && !argsString.isEmpty {
            if let lastToken = argsString.split(whereSeparator: \.isWhitespace).last {
                return String(lastToken)
            }
        }

        return nil
    }

    static func compactTargetToken(_ token: String) -> String {
        for marker in ["/Code/", "/scratch/"] {
            if let range = token.range(of: marker) {
                let rel = String(token[range.upperBound...])
                if !rel.isEmpty {
                    return rel
                }
            }
        }
        if token.contains("/") {
            let parts = token.split(separator: "/").map(String.init)
            if parts.count >= 2 {
                return parts.suffix(2).joined(separator: "/")
            }
            return URL(fileURLWithPath: token).lastPathComponent
        }
        return token
    }

}

import Darwin
import Foundation

/// Tracks consecutive high-CPU durations per `(pid, name)` pair to flag runaway processes.
extension ProcessMonitor {
    static func listAllPIDs() -> [pid_t] {
        collectAllPIDs()
    }

    static func collectAllPIDs(
        using fetcher: (UnsafeMutablePointer<pid_t>?, Int32) -> Int32 = { proc_listallpids($0, $1) }
    ) -> [pid_t] {
        let estimatedCount = Int(fetcher(nil, 0))
        guard estimatedCount > 0 else { return [] }

        var capacity = max(64, estimatedCount + 64)
        for attempt in 0..<4 {
            var pids = [pid_t](repeating: 0, count: capacity)
            let byteSize = Int32(clamping: capacity * MemoryLayout<pid_t>.stride)
            let countReturned = Int(pids.withUnsafeMutableBufferPointer { buf in
                fetcher(buf.baseAddress, byteSize)
            })
            guard countReturned > 0 else { return [] }
            if countReturned < capacity || attempt == 3 {
                let actualCount = min(capacity, countReturned)
                return Array(pids.prefix(actualCount))
            }
            capacity = max(capacity * 2, countReturned + 128)
        }
        return []
    }

    static func collectUserPIDs(uid: UInt32) -> [pid_t] {
        let entryStride = MemoryLayout<pid_t>.stride
        let estimatedBytes = Int(proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0))
        guard estimatedBytes > 0 else { return collectAllPIDs() }

        var capacity = max(64, estimatedBytes / entryStride + 64)
        for attempt in 0..<4 {
            var pids = [pid_t](repeating: 0, count: capacity)
            let byteSize = Int32(clamping: capacity * entryStride)
            let bytesReturned = Int(pids.withUnsafeMutableBufferPointer { buffer in
                proc_listpids(
                    UInt32(PROC_UID_ONLY),
                    uid,
                    buffer.baseAddress,
                    byteSize
                )
            })
            guard bytesReturned > 0 else { return collectAllPIDs() }
            let countReturned = bytesReturned / entryStride
            if bytesReturned < Int(byteSize) || attempt == 3 {
                return Array(pids.prefix(min(capacity, countReturned)))
            }
            capacity = max(capacity * 2, countReturned + 128)
        }
        return []
    }

    static func listAllKInfoProcs() -> [NativeKInfoProc]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var byteSize: Int = 0
        guard sysctl(&mib, 3, nil, &byteSize, nil, 0) == 0, byteSize > 0 else {
            return nil
        }

        let entryStride = MemoryLayout<kinfo_proc>.stride
        let estimated = byteSize / entryStride
        var capacity = max(64, estimated + max(64, estimated / 4))

        for _ in 0..<4 {
            var buffer = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
            var actualBytes = capacity * entryStride
            let rc = buffer.withUnsafeMutableBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return -1 }
                return sysctl(&mib, 3, base, &actualBytes, nil, 0)
            }
            if rc == 0 {
                let count = min(capacity, actualBytes / entryStride)
                if count < capacity {
                    var result: [NativeKInfoProc] = []
                    result.reserveCapacity(count)
                    for idx in 0..<count {
                        let kp = buffer[idx]
                        let pid = kp.kp_proc.p_pid
                        guard pid > 0 else { continue }
                        let comm = withUnsafeBytes(of: kp.kp_proc.p_comm) { raw -> String in
                            let prefix = raw.prefix { $0 != 0 }
                            return String(decoding: prefix, as: UTF8.self)
                        }
                        result.append(
                            NativeKInfoProc(
                                pid: pid,
                                ppid: kp.kp_eproc.e_ppid,
                                uid: kp.kp_eproc.e_ucred.cr_uid,
                                startTimeSec: Int64(kp.kp_proc.p_starttime.tv_sec),
                                startTimeUsec: Int32(kp.kp_proc.p_starttime.tv_usec),
                                comm: comm
                            )
                        )
                    }
                    return result
                }
                capacity = max(capacity * 2, count + 128)
            } else if errno == ENOMEM {
                capacity = max(capacity * 2, capacity + 256)
            } else {
                return nil
            }
        }
        return nil
    }

    package static func commandLines(matchingProcessNames names: Set<String>) -> [String] {
        guard !names.isEmpty else { return [] }
        // For short names one KERN_PROC_ALL snapshot can rule out most PIDs. Confirm each
        // candidate with proc_name before reading argv, including processes with a missing comm.
        let pids: [pid_t]
        if names.allSatisfy({ $0.utf8.count < Int(MAXCOMLEN) }), let snapshot = listAllKInfoProcs(), !snapshot.isEmpty {
            pids = snapshot.compactMap { $0.comm.isEmpty || names.contains($0.comm) ? $0.pid : nil }
        } else {
            pids = collectAllPIDs()
        }
        guard !pids.isEmpty else { return [] }
        var nameBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
        var scratch: [UInt8] = []
        var result: [String] = []
        let utf8Targets: [[UInt8]] = names.map { Array($0.utf8) }
        for pid in pids where pid > 0 {
            nameBuf[0] = 0
            let rawLen = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
            guard rawLen > 0 else { continue }
            let matched = nameBuf.withUnsafeBufferPointer { buf -> Bool in
                guard let base = buf.baseAddress else { return false }
                let byteCount = strnlen(base, min(Int(rawLen), buf.count))
                return base.withMemoryRebound(to: UInt8.self, capacity: byteCount) { u8Base in
                    utf8Targets.contains { target in
                        target.count == byteCount && memcmp(u8Base, target, byteCount) == 0
                    }
                }
            }
            guard matched else { continue }
            if let cmd = readProcessCommandLine(pid: pid, scratchBuffer: &scratch) {
                result.append(cmd)
            }
        }
        return result
    }

    enum ProcArgs2ParseResult: Equatable {
        case complete(String)
        case truncated
        case invalid
    }

    static func readProcessCommandLine(
        pid: pid_t,
        scratchBuffer: inout [UInt8],
        maxBufferSize: Int = cappedArgMax,
        fetcher: ((pid_t, inout [UInt8]) -> (rc: Int32, err: Int32, size: Int))? = nil
    ) -> String? {
        let ceiling = max(64, maxBufferSize)
        if scratchBuffer.isEmpty {
            scratchBuffer = [UInt8](repeating: 0, count: min(16_384, ceiling))
        }

        let runFetch: (pid_t, inout [UInt8]) -> (rc: Int32, err: Int32, size: Int) = fetcher ?? { targetPID, buf in
            var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, targetPID]
            var size = buf.count
            errno = 0
            let rc = buf.withUnsafeMutableBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return -1 }
                return sysctl(&mib, 3, base, &size, nil, 0)
            }
            return (rc, errno, size)
        }

        for _ in 0..<6 {
            let cap = scratchBuffer.count
            let res = runFetch(pid, &scratchBuffer)
            if res.rc == 0 && res.size >= MemoryLayout<Int32>.size {
                // Darwin XNU `sysctl_procargsx` copies from the high end of the user stack (`usrstack - buflen`)
                // and returns `rc == 0` with `size == cap` on short buffers. Even if the truncated suffix happens to
                // contain `>= argc + 1` NUL bytes, its prefix is chopped/corrupted — never parse a filled buffer.
                if res.size >= cap {
                    if cap < ceiling {
                        let nextCap = min(ceiling, max(cap * 4, cap + 16_384))
                        scratchBuffer = [UInt8](repeating: 0, count: nextCap)
                        continue
                    }
                    return nil
                }

                let validLen = min(res.size, scratchBuffer.count)
                let parsed = scratchBuffer.withUnsafeBufferPointer { buf in
                    let slice = UnsafeBufferPointer(rebasing: buf[..<validLen])
                    return parseProcArgs2BufferDetailed(slice)
                }
                switch parsed {
                case .complete(let cmd):
                    return cmd
                case .truncated, .invalid:
                    return nil
                }
            }
            if res.rc != 0 && res.err == ENOMEM && cap < ceiling {
                let nextCap = min(ceiling, max(cap * 4, cap + 16_384))
                scratchBuffer = [UInt8](repeating: 0, count: nextCap)
                continue
            }
            return nil
        }
        return nil
    }

    /// Pure parser for Darwin `KERN_PROCARGS2` layout:
    /// `[Int32 argc][exec_path\0][\0 padding...][argv[0]\0]...[argv[argc-1]\0][envp...]`
    /// Stops strictly after `argc` arguments so environment variables are never read and returns `nil` if truncated.
    static func parseProcArgs2Buffer(_ bytes: UnsafeBufferPointer<UInt8>) -> String? {
        if case .complete(let cmd) = parseProcArgs2BufferDetailed(bytes) {
            return cmd
        }
        return nil
    }

    static func parseProcArgs2BufferDetailed(_ bytes: UnsafeBufferPointer<UInt8>) -> ProcArgs2ParseResult {
        let count = bytes.count
        guard count >= 4 else { return .invalid }

        let rawArgc = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        let argc = Int(Int32(bitPattern: rawArgc))
        guard argc >= 0, argc <= 65_536 else { return .invalid }

        var cursor = 4
        let execStart = cursor
        while cursor < count && bytes[cursor] != 0 {
            cursor += 1
        }
        // `exec_path` must be NUL-terminated within the buffer. Hitting `count` means the buffer truncated mid-path.
        guard cursor < count else { return .truncated }
        let execPath = cursor > execStart
            ? String(decoding: bytes[execStart..<cursor], as: UTF8.self)
            : ""

        if argc == 0 {
            let trimmedExec = execPath.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedExec.isEmpty ? .invalid : .complete(trimmedExec)
        }

        // Skip alignment NUL bytes between exec_path and argv[0].
        while cursor < count && bytes[cursor] == 0 {
            cursor += 1
        }
        guard cursor < count else { return .truncated }

        var args: [String] = []
        args.reserveCapacity(min(argc, 64))
        for _ in 0..<argc {
            guard cursor < count else { return .truncated }
            let argStart = cursor
            while cursor < count && bytes[cursor] != 0 {
                cursor += 1
            }
            // Every argument `argv[0..<argc]` must have its NUL terminator inside the buffer or it was cut off.
            guard cursor < count else { return .truncated }
            if cursor > argStart {
                let rawArg = String(decoding: bytes[argStart..<cursor], as: UTF8.self)
                // Normalize embedded newlines so multi-line script flags stay single-line in UI & diagnostic reports.
                if rawArg.contains("\n") || rawArg.contains("\r") {
                    let sanitized = rawArg
                        .replacingOccurrences(of: "\r\n", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                        .replacingOccurrences(of: "\r", with: " ")
                    args.append(sanitized)
                } else {
                    args.append(rawArg)
                }
            }
            // Advance past the single NUL terminator separating argv entries.
            cursor += 1
        }

        let joined = args.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty {
            return .complete(joined)
        }
        let trimmedExec = execPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedExec.isEmpty ? .invalid : .complete(trimmedExec)
    }

    /// Formats process uptime identically to `/bin/ps -o etime=` (`MM:SS`, `HH:MM:SS`, or `D-HH:MM:SS`).
    static func formatElapsedTime(startTimeSec: Int64, nowSec: Int64) -> String {
        guard startTimeSec > 0 else { return "00:00" }
        let elapsed = max(0, nowSec - startTimeSec)
        let days = elapsed / 86_400
        let remAfterDays = elapsed % 86_400
        let hours = remAfterDays / 3_600
        let minutes = (remAfterDays % 3_600) / 60
        let seconds = remAfterDays % 60

        @inline(__always)
        func twoDigit(_ v: Int64) -> String {
            v < 10 ? "0\(v)" : "\(v)"
        }

        if days > 0 {
            return "\(days)-\(twoDigit(hours)):\(twoDigit(minutes)):\(twoDigit(seconds))"
        }
        if hours > 0 {
            return "\(twoDigit(hours)):\(twoDigit(minutes)):\(twoDigit(seconds))"
        }
        return "\(twoDigit(minutes)):\(twoDigit(seconds))"
    }

    /// Resolves the canonical human-readable display name (preferring `.app` bundle name, otherwise executable name)
    /// for a live PID using the exact same zero-fork Darwin `proc_pidpath` + identity parser as the Processes tab.
    public static func resolveDisplayName(forPID pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        let path = readProcessPath(pid: pid)
        guard !path.isEmpty else { return nil }
        let identity = extractIdentity(fromCommandLine: path, knownExecutablePath: path)
        let candidate = (identity.appGroupName?.isEmpty == false ? identity.appGroupName : nil) ?? identity.name
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "unknown" else { return nil }
        return trimmed
    }

    static func readProcessPath(pid: pid_t) -> String {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4096) { buf in
            guard let base = buf.baseAddress else { return "" }
            let len = proc_pidpath(pid, base, UInt32(buf.count))
            guard len > 0 else { return "" }
            let raw = UnsafeRawBufferPointer(start: base, count: Int(len))
            return String(decoding: raw, as: UTF8.self)
        }
    }
}

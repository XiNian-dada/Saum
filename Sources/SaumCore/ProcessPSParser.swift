import Foundation

/// Architecture: scans ps output as UTF-8 and shares prefix parsing between compact and full process snapshots.
/// Invariants: six fixed columns precede the preserved command tail, and cached identities require instance checks.
/// Troubleshooting: verify ps column order and line endings when rows disappear or identities refresh repeatedly.
/// Shares UTF-8 line scanning and six-column ps-prefix parsing for compact and full snapshots.
enum ProcessPSParser {
    private struct Prefix {
        let pid: Int32
        let ppid: Int32
        let uid: UInt32
        let cpuPercent: Double
        let rssBytes: UInt64
        let elapsedText: String
        let argumentsStart: String.UTF8View.Index
        let lineEnd: String.UTF8View.Index
    }

    static func parseCompact(
        _ output: String,
        ownPID: Int32,
        knownPathsByPID: [Int32: String],
        startAbstimeByPID: [Int32: UInt64],
        startTimeByPID: [Int32: (sec: Int64, usec: Int32)],
        cachedIdentityByPID: [Int32: ProcessMonitor.CachedIdentity],
        missingPIDs: inout [Int32]
    ) -> [ProcessMonitor.CompactPSRow] {
        var rows: [ProcessMonitor.CompactPSRow] = []
        rows.reserveCapacity(512)

        forEachLine(in: output) { utf8, start, end in
            guard let prefix = parsePrefix(utf8, start: start, end: end) else { return }
            if prefix.ppid == ownPID && (knownPathsByPID[prefix.pid] ?? "").isEmpty
                && cachedIdentityByPID[prefix.pid] == nil {
                return
            }

            rows.append(ProcessMonitor.CompactPSRow(
                pid: prefix.pid,
                ppid: prefix.ppid,
                uid: prefix.uid,
                cpuPercent: prefix.cpuPercent,
                rssBytes: prefix.rssBytes,
                elapsedText: prefix.elapsedText
            ))

            let startAbstime = startAbstimeByPID[prefix.pid] ?? 0
            let startTime = startTimeByPID[prefix.pid] ?? (0, 0)
            if let cached = cachedIdentityByPID[prefix.pid],
               cached.hasFullArgs,
               ProcessIdentityResolver.isSameProcessInstance(
                   cached,
                   uid: prefix.uid,
                   startAbstime: startAbstime,
                   startTimeSec: startTime.sec,
                   startTimeUsec: startTime.usec,
                   knownPath: knownPathsByPID[prefix.pid]
               ) {
                return
            }
            missingPIDs.append(prefix.pid)
        }
        return rows
    }

    static func parseFull(
        _ output: String,
        currentUID: UInt32,
        sustainedByPID: [Int32: TimeInterval],
        knownPathsByPID: [Int32: String],
        startAbstimeByPID: [Int32: UInt64],
        startTimeByPID: [Int32: (sec: Int64, usec: Int32)],
        cachedIdentityByPID: [Int32: ProcessMonitor.CachedIdentity],
        updatedIdentityCache: inout [Int32: ProcessMonitor.CachedIdentity]
    ) -> [ProcessEntry] {
        var entries: [ProcessEntry] = []
        entries.reserveCapacity(512)
        forEachLine(in: output) { utf8, start, end in
            if let entry = parseFullLine(
                utf8,
                start: start,
                end: end,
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
        }
        return entries
    }

    private static func parseFullLine(
        _ utf8: String.UTF8View,
        start: String.UTF8View.Index,
        end: String.UTF8View.Index,
        currentUID: UInt32,
        sustainedByPID: [Int32: TimeInterval],
        knownPathsByPID: [Int32: String],
        startAbstimeByPID: [Int32: UInt64],
        startTimeByPID: [Int32: (sec: Int64, usec: Int32)],
        cachedIdentityByPID: [Int32: ProcessMonitor.CachedIdentity],
        updatedIdentityCache: inout [Int32: ProcessMonitor.CachedIdentity]
    ) -> ProcessEntry? {
        guard let prefix = parsePrefix(utf8, start: start, end: end),
              prefix.argumentsStart < prefix.lineEnd else {
            return nil
        }

        let commandLine = String(Substring(utf8[prefix.argumentsStart..<prefix.lineEnd]))
        let startAbstime = startAbstimeByPID[prefix.pid] ?? 0
        let startTime = startTimeByPID[prefix.pid] ?? (0, 0)
        let identity: ProcessMonitor.CachedIdentity
        if let cached = cachedIdentityByPID[prefix.pid],
           cached.hasFullArgs,
           cached.commandLine == commandLine,
           ProcessIdentityResolver.isSameProcessInstance(
               cached,
               uid: prefix.uid,
               startAbstime: startAbstime,
               startTimeSec: startTime.sec,
               startTimeUsec: startTime.usec,
               knownPath: knownPathsByPID[prefix.pid]
           ) {
            identity = ProcessIdentityResolver.enriched(
                cached,
                startAbstime: startAbstime,
                startTimeSec: startTime.sec,
                startTimeUsec: startTime.usec
            )
        } else {
            identity = ProcessIdentityResolver.makeCachedIdentity(
                uid: prefix.uid,
                startAbstime: startAbstime,
                startTimeSec: startTime.sec,
                startTimeUsec: startTime.usec,
                hasFullArgs: true,
                commandLine: commandLine,
                knownExecutablePath: knownPathsByPID[prefix.pid]
            )
        }
        updatedIdentityCache[prefix.pid] = identity
        return ProcessEntryBuilder.make(
            pid: prefix.pid,
            ppid: prefix.ppid,
            uid: prefix.uid,
            identity: identity,
            cpuPercent: prefix.cpuPercent,
            rssBytes: prefix.rssBytes,
            elapsedText: prefix.elapsedText,
            isOwnedByCurrentUser: prefix.uid == currentUID,
            sustainedHighCPUSeconds: sustainedByPID[prefix.pid] ?? 0
        )
    }

    private static func parsePrefix(
        _ utf8: String.UTF8View,
        start: String.UTF8View.Index,
        end: String.UTF8View.Index
    ) -> Prefix? {
        var trimmedEnd = end
        while trimmedEnd > start && isASCIIWhitespace(utf8[utf8.index(before: trimmedEnd)]) {
            trimmedEnd = utf8.index(before: trimmedEnd)
        }
        var cursor = start
        guard let pidToken = nextToken(in: utf8, cursor: &cursor, end: trimmedEnd),
              let ppidToken = nextToken(in: utf8, cursor: &cursor, end: trimmedEnd),
              let uidToken = nextToken(in: utf8, cursor: &cursor, end: trimmedEnd),
              let cpuToken = nextToken(in: utf8, cursor: &cursor, end: trimmedEnd),
              let rssToken = nextToken(in: utf8, cursor: &cursor, end: trimmedEnd),
              let elapsedToken = nextToken(in: utf8, cursor: &cursor, end: trimmedEnd),
              let pid = Int32(Substring(pidToken)),
              let ppid = Int32(Substring(ppidToken)),
              let uid = UInt32(Substring(uidToken)),
              let cpu = Double(Substring(cpuToken)),
              let rssKilobytes = UInt64(Substring(rssToken)) else {
            return nil
        }
        guard cpu.isFinite, cpu >= 0 else { return nil }
        let (rssBytes, rssOverflow) = rssKilobytes.multipliedReportingOverflow(by: 1024)
        guard !rssOverflow else { return nil }
        while cursor < trimmedEnd && isASCIIWhitespace(utf8[cursor]) {
            cursor = utf8.index(after: cursor)
        }
        return Prefix(
            pid: pid,
            ppid: ppid,
            uid: uid,
            cpuPercent: cpu,
            rssBytes: rssBytes,
            elapsedText: String(Substring(elapsedToken)),
            argumentsStart: cursor,
            lineEnd: trimmedEnd
        )
    }

    private static func nextToken(
        in utf8: String.UTF8View,
        cursor: inout String.UTF8View.Index,
        end: String.UTF8View.Index
    ) -> Substring.UTF8View? {
        while cursor < end && isASCIIWhitespace(utf8[cursor]) {
            cursor = utf8.index(after: cursor)
        }
        guard cursor < end else { return nil }
        let tokenStart = cursor
        while cursor < end && !isASCIIWhitespace(utf8[cursor]) {
            cursor = utf8.index(after: cursor)
        }
        return utf8[tokenStart..<cursor]
    }

    private static func forEachLine(
        in output: String,
        _ body: (String.UTF8View, String.UTF8View.Index, String.UTF8View.Index) -> Void
    ) {
        let utf8 = output.utf8
        var lineStart = utf8.startIndex
        let end = utf8.endIndex
        while lineStart < end {
            var lineEnd = lineStart
            while lineEnd < end && utf8[lineEnd] != 10 && utf8[lineEnd] != 13 {
                lineEnd = utf8.index(after: lineEnd)
            }
            body(utf8, lineStart, lineEnd)
            lineStart = lineEnd
            while lineStart < end && (utf8[lineStart] == 10 || utf8[lineStart] == 13) {
                lineStart = utf8.index(after: lineStart)
            }
        }
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 9
    }
}

extension ProcessMonitor {
    static func parseCompactPSOutput(
        _ output: String,
        ownPID: Int32,
        knownPathsByPID: [Int32: String],
        startAbstimeByPID: [Int32: UInt64],
        startTimeByPID: [Int32: (sec: Int64, usec: Int32)],
        cachedIdentityByPID: [Int32: CachedIdentity],
        missingPIDs: inout [Int32]
    ) -> [CompactPSRow] {
        ProcessPSParser.parseCompact(
            output,
            ownPID: ownPID,
            knownPathsByPID: knownPathsByPID,
            startAbstimeByPID: startAbstimeByPID,
            startTimeByPID: startTimeByPID,
            cachedIdentityByPID: cachedIdentityByPID,
            missingPIDs: &missingPIDs
        )
    }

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
        ProcessPSParser.parseFull(
            output,
            currentUID: currentUID,
            sustainedByPID: sustainedByPID,
            knownPathsByPID: knownPathsByPID,
            startAbstimeByPID: startAbstimeByPID,
            startTimeByPID: startTimeByPID,
            cachedIdentityByPID: cachedIdentityByPID,
            updatedIdentityCache: &updatedIdentityCache
        )
    }
}


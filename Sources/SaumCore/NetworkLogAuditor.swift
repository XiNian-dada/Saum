import Darwin
import Foundation
import Security

/// Audits TCP listeners and bounded-depth log trees. Expected Apple services require path and signature verification.
/// Troubleshooting: incomplete lsof output stays marked incomplete, and unreadable directories never imply a clean scan.
public enum NetworkLogAuditor {
    private static let expectedSystemExecutables: Set<String> = [
        "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter",
        "/usr/libexec/rapportd",
        "/usr/libexec/AirPlayXPCHelper",
        "/usr/sbin/mDNSResponder"
    ]

    public static func auditListeningPorts() async -> [ListeningPort] {
        await auditListeningPortsSnapshot().entries
    }

    public static func auditListeningPortsSnapshot() async -> AuditSnapshot<ListeningPort> {
        var auditStarted = timeval()
        let haveAuditStart = gettimeofday(&auditStarted, nil) == 0
        let result = await CommandRunner.run(
            executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-iTCP", "-sTCP:LISTEN"],
            timeout: 4.0
        )
        // lsof returns 1 without diagnostics when a valid selection matches nothing.
        let noMatches = result.exitCode == 1 && result.stdout.isEmpty && result.stderr.isEmpty
        let complete = !result.timedOut && !result.cancelled && !result.truncated
            && (result.exitCode == 0 || noMatches)
        let entries = parseLsofListening(
            result.stdout,
            resolvePIDName: ProcessMonitor.resolveDisplayName(forPID:),
            isExpectedSystemPID: { pid in
                haveAuditStart && verifyExpectedSystemProcess(pid, auditStarted: auditStarted)
            }
        )
        return AuditSnapshot(entries: entries, isComplete: complete)
    }

    static func isExpectedSystemExecutable(runningPath: String, verifiedApplePath: String?) -> Bool {
        expectedSystemExecutables.contains(runningPath) && runningPath == verifiedApplePath
    }

    private static func verifyExpectedSystemProcess(_ pid: Int32, auditStarted: timeval) -> Bool {
        guard let started = processStartTime(pid),
              started.tv_sec < auditStarted.tv_sec
                || (started.tv_sec == auditStarted.tv_sec && started.tv_usec <= auditStarted.tv_usec) else {
            return false
        }
        let path = ProcessMonitor.readProcessPath(pid: pid)
        guard expectedSystemExecutables.contains(path) else { return false }

        var runningCode: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &runningCode) == errSecSuccess,
              let runningCode else { return false }

        var requirement: SecRequirement?
        var staticCode: SecStaticCode?
        var signingInfo: CFDictionary?
        guard SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecCodeCheckValidity(runningCode, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(runningCode, [], &staticCode) == errSecSuccess,
              let staticCode,
              SecCodeCopySigningInformation(staticCode, [], &signingInfo) == errSecSuccess,
              let executable = (signingInfo as? [String: Any])?[kSecCodeInfoMainExecutable as String] as? URL,
              isExpectedSystemExecutable(runningPath: path, verifiedApplePath: executable.path),
              let currentStart = processStartTime(pid) else { return false }
        return currentStart.tv_sec == started.tv_sec
            && currentStart.tv_usec == started.tv_usec
            && ProcessMonitor.readProcessPath(pid: pid) == path
    }

    private static func processStartTime(_ pid: Int32) -> timeval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_start_tvsec > 0 else { return nil }
        return timeval(tv_sec: time_t(info.pbi_start_tvsec), tv_usec: suseconds_t(info.pbi_start_tvusec))
    }

    public static func scanUserLargeLogs(minSizeBytes: UInt64 = 50 * 1024 * 1024) -> [LargeLogEntry] {
        scanUserLargeLogsSnapshot(minSizeBytes: minSizeBytes).entries
    }

    public static func scanUserLargeLogsSnapshot(minSizeBytes: UInt64 = 50 * 1024 * 1024) -> AuditSnapshot<LargeLogEntry> {
        let logsURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        return scanLargeLogsSnapshot(in: logsURL, minSizeBytes: minSizeBytes)
    }

    /// Scans regular files in `directory` (up to depth 2) with size `>= minSizeBytes`.
    public static func scanLargeLogs(
        in directory: URL,
        minSizeBytes: UInt64 = 50 * 1024 * 1024
    ) -> [LargeLogEntry] {
        scanLargeLogsSnapshot(in: directory, minSizeBytes: minSizeBytes).entries
    }

    public static func scanLargeLogsSnapshot(
        in directory: URL,
        minSizeBytes: UInt64 = 50 * 1024 * 1024
    ) -> AuditSnapshot<LargeLogEntry> {
        let fm = FileManager.default
        var complete = true
        var results: [LargeLogEntry] = []
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]

        func scanDir(_ dirURL: URL, depth: Int) {
            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(
                    at: dirURL, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
                )
            } catch let error as NSError {
                if error.domain != NSCocoaErrorDomain || error.code != NSFileReadNoSuchFileError {
                    complete = false
                }
                return
            }

            for child in children {
                guard let vals = try? child.resourceValues(forKeys: keys) else {
                    complete = false
                    continue
                }
                if vals.isSymbolicLink == true { continue }

                if vals.isRegularFile == true {
                    let size = UInt64(max(0, vals.fileSize ?? 0))
                    if size >= minSizeBytes {
                        results.append(
                            LargeLogEntry(
                                path: child.path,
                                name: child.lastPathComponent,
                                sizeBytes: size,
                                modifiedAt: vals.contentModificationDate
                            )
                        )
                    }
                } else if vals.isDirectory == true && depth < 2 {
                    scanDir(child, depth: depth + 1)
                }
            }
        }

        scanDir(directory, depth: 1)
        return AuditSnapshot(entries: results.sorted { $0.sizeBytes > $1.sizeBytes }, isComplete: complete)
    }

    /// On-demand scan of common macOS developer cache directories (`>= minSizeBytes`) with cancellation, progress reporting,
    /// batched autorelease draining, and hardlink inode deduplication.
    public static func scanDevCaches(
        minSizeBytes: UInt64 = 50 * 1024 * 1024,
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) -> [CacheEntry] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [(name: String, url: URL)] = [
            ("Microsoft Edge Cache", home.appendingPathComponent("Library/Caches/Microsoft Edge")),
            ("Google Cache", home.appendingPathComponent("Library/Caches/Google")),
            ("Playwright Browsers", home.appendingPathComponent("Library/Caches/ms-playwright")),
            ("Colima", home.appendingPathComponent("Library/Caches/colima")),
            ("Homebrew", home.appendingPathComponent("Library/Caches/Homebrew")),
            ("pnpm", home.appendingPathComponent("Library/Caches/pnpm")),
            ("Go Build", home.appendingPathComponent("Library/Caches/go-build")),
            ("pip", home.appendingPathComponent("Library/Caches/pip")),
            ("Adobe Cache", home.appendingPathComponent("Library/Caches/Adobe")),
            ("Xcode DerivedData", home.appendingPathComponent("Library/Developer/Xcode/DerivedData")),
            ("User ~/.cache", home.appendingPathComponent(".cache"))
        ]
        return scanCacheCandidates(
            candidates,
            minSizeBytes: minSizeBytes,
            isCancelled: isCancelled,
            onProgress: onProgress
        )
    }

    public static func scanCacheCandidates(
        _ candidates: [(name: String, url: URL)],
        minSizeBytes: UInt64 = 50 * 1024 * 1024,
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) -> [CacheEntry] {
        var entries: [CacheEntry] = []
        let fm = FileManager.default
        let total = candidates.count
        for (idx, item) in candidates.enumerated() {
            if isCancelled() { break }
            onProgress?(idx + 1, total, item.name)
            guard fm.fileExists(atPath: item.url.path) else { continue }
            guard let size = directorySize(at: item.url, isCancelled: isCancelled) else {
                break
            }
            if size >= minSizeBytes {
                entries.append(CacheEntry(name: item.name, path: item.url.path, sizeBytes: size))
            }
        }
        return entries.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private static func directorySize(at url: URL, isCancelled: @Sendable () -> Bool) -> UInt64? {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileSizeKey,
            .fileResourceIdentifierKey,
            .linkCountKey
        ]
        let keySet = Set(keys)
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants]
        ) else {
            return 0
        }

        var total: UInt64 = 0
        var seenInodes: Set<AnyHashable> = []
        var finished = false
        var aborted = false

        // Drain ObjC NSDirectoryEnumerator & NSURL temporaries in 256-item autorelease batches
        // to prevent multi-tens-of-MB dirty memory spikes on pnpm / DerivedData / go-build trees.
        while !finished && !aborted {
            autoreleasepool {
                for _ in 0..<256 {
                    if isCancelled() {
                        aborted = true
                        return
                    }
                    guard let obj = enumerator.nextObject() else {
                        finished = true
                        return
                    }
                    guard let fileURL = obj as? URL,
                          let vals = try? fileURL.resourceValues(forKeys: keySet),
                          vals.isSymbolicLink != true,
                          vals.isRegularFile == true else {
                        continue
                    }
                    if (vals.linkCount ?? 1) > 1,
                       let resourceID = vals.fileResourceIdentifier as? AnyHashable,
                       !seenInodes.insert(resourceID).inserted {
                        continue
                    }
                    let bytes = vals.totalFileAllocatedSize ?? vals.fileSize ?? 0
                    total &+= UInt64(max(0, bytes))
                }
            }
        }
        return aborted ? nil : total
    }

    /// Decodes `lsof` `\xNN` byte escapes into strict UTF-8. Returns `nil` when `lsof` truncated mid-character
    /// or left replacement/control characters so callers never display garbled mojibake.
    public static func decodeLsofCommand(_ raw: String) -> String? {
        guard !raw.isEmpty, !raw.contains("\u{FFFD}") else { return nil }
        let src = Array(raw.utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(src.count)

        func hexValue(_ b: UInt8) -> UInt8? {
            switch b {
            case 0x30...0x39: return b - 0x30       // '0'...'9'
            case 0x41...0x46: return b - 0x41 + 10  // 'A'...'F'
            case 0x61...0x66: return b - 0x61 + 10  // 'a'...'f'
            default: return nil
            }
        }

        var i = 0
        while i < src.count {
            if src[i] == 0x5C, // '\'
               i + 3 < src.count,
               (src[i + 1] == 0x78 || src[i + 1] == 0x58), // 'x' / 'X'
               let hi = hexValue(src[i + 2]),
               let lo = hexValue(src[i + 3]) {
                bytes.append((hi << 4) | lo)
                i += 4
            } else {
                bytes.append(src[i])
                i += 1
            }
        }

        // Strict UTF-8 validation: rejects truncated multi-byte sequences (e.g. half of a CJK character).
        guard let decoded = String(bytes: bytes, encoding: .utf8) else {
            return nil
        }
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\u{FFFD}") else {
            return nil
        }
        // Reject lingering control characters or raw invalid escape fragments.
        if trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return nil
        }
        return trimmed
    }

    /// Pure parser for `/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN` output, with optional PID display-name resolution.
    public static func parseLsofListening(
        _ output: String,
        resolvePIDName: ((Int32) -> String?)? = nil
    ) -> [ListeningPort] {
        parseLsofListening(output, resolvePIDName: resolvePIDName, isExpectedSystemPID: { _ in false })
    }

    static func parseLsofListening(
        _ output: String,
        resolvePIDName: ((Int32) -> String?)? = nil,
        isExpectedSystemPID: (Int32) -> Bool
    ) -> [ListeningPort] {
        var ports: [ListeningPort] = []
        var seenIDs = Set<String>()
        var pidNameCache: [Int32: String?] = [:]
        var systemPIDCache: [Int32: Bool] = [:]

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("COMMAND ") else { continue }

            let tokens = line.split(omittingEmptySubsequences: true, whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 9,
                  let listenIdx = tokens.lastIndex(of: "(LISTEN)"),
                  listenIdx >= 8 else {
                continue
            }

            let rawCommand = tokens[0]
            guard let pid = Int32(tokens[1]), pid > 0 else { continue }
            let user = tokens[2]
            let protoToken = tokens.first(where: { $0 == "IPv4" || $0 == "IPv6" }) ?? "IPv4"
            let addrPort = tokens[listenIdx - 1]

            guard let colonIdx = addrPort.lastIndex(of: ":") else { continue }
            let address = String(addrPort[..<colonIdx])
            let portString = String(addrPort[addrPort.index(after: colonIdx)...])
            guard let port = Int(portString), (1...65535).contains(port) else { continue }

            let resolvedFromPID: String?
            if let resolver = resolvePIDName {
                if let cached = pidNameCache[pid] {
                    resolvedFromPID = cached
                } else {
                    let lookedUp = resolver(pid)
                    pidNameCache.updateValue(lookedUp, forKey: pid)
                    resolvedFromPID = lookedUp
                }
            } else {
                resolvedFromPID = nil
            }

            let decodedLsof = decodeLsofCommand(rawCommand)
            let resolvedCommand: String
            let hasReliableName: Bool
            if let pidName = resolvedFromPID, !pidName.isEmpty {
                resolvedCommand = pidName
                hasReliableName = true
            } else if let lsofName = decodedLsof, !lsofName.isEmpty {
                resolvedCommand = lsofName
                hasReliableName = true
            } else {
                resolvedCommand = ""
                hasReliableName = false
            }

            let id = "\(pid)-\(protoToken)-\(address)-\(port)"

            guard seenIDs.insert(id).inserted else { continue }
            let isExpectedSystem = systemPIDCache[pid] ?? isExpectedSystemPID(pid)
            systemPIDCache[pid] = isExpectedSystem

            ports.append(
                ListeningPort(
                    id: id,
                    command: resolvedCommand,
                    rawCommand: rawCommand,
                    hasReliableName: hasReliableName,
                    pid: pid,
                    user: user,
                    protocolVersion: protoToken,
                    address: address,
                    port: port,
                    isExpectedSystemService: isExpectedSystem
                )
            )
        }

        return ports.sorted { lhs, rhs in
            if lhs.isExposedToNetwork != rhs.isExposedToNetwork {
                return lhs.isExposedToNetwork
            }
            if lhs.port != rhs.port {
                return lhs.port < rhs.port
            }
            return lhs.pid < rhs.pid
        }
    }

    /// Classifies numeric IPv4/IPv6 literals only. Hostnames and malformed zone IDs remain unknown.
    static func bindingScope(for address: String) -> TCPListenerBindingScope {
        if address == "*" { return .wildcard }

        var host = address[...]
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = host.dropFirst().dropLast()
        }
        let hostAndZone = host.split(separator: "%", omittingEmptySubsequences: false)
        guard hostAndZone.count == 1 || (hostAndZone.count == 2 && !hostAndZone[1].isEmpty) else {
            return .unknown
        }
        let numericHost = String(hostAndZone[0])
        guard !numericHost.utf8.contains(0) else { return .unknown }

        var ipv4 = in_addr()
        if hostAndZone.count == 1, inet_pton(AF_INET, numericHost, &ipv4) == 1 {
            let value = UInt32(bigEndian: ipv4.s_addr)
            if value == 0 { return .wildcard }
            if value >> 24 == 127 { return .loopback }
            return .interface
        }

        var ipv6 = in6_addr()
        guard inet_pton(AF_INET6, numericHost, &ipv6) == 1 else { return .unknown }
        return withUnsafeBytes(of: ipv6) { bytes in
            if bytes.prefix(15).allSatisfy({ $0 == 0 }) {
                if bytes[15] == 0 { return .wildcard }
                if bytes[15] == 1 { return .loopback }
            }
            let isMappedIPv4 = bytes.prefix(10).allSatisfy { $0 == 0 }
                && bytes[10] == 0xff && bytes[11] == 0xff
            if isMappedIPv4 {
                if bytes[12...15].allSatisfy({ $0 == 0 }) { return .wildcard }
                if bytes[12] == 127 { return .loopback }
            }
            return .interface
        }
    }
}

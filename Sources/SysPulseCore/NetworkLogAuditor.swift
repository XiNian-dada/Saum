import Foundation

/// Audits active TCP listening sockets and oversized log files.
public enum NetworkLogAuditor {
    private static let expectedSystemCommands: Set<String> = [
        "ControlCe",
        "ControlCenter",
        "rapportd",
        "AirPlayXPCHelper",
        "AirPlayXP",
        "mDNSResponder",
        "mDNSRespo"
    ]

    public static func auditListeningPorts() async -> [ListeningPort] {
        let result = await CommandRunner.run(
            executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-iTCP", "-sTCP:LISTEN"],
            timeout: 4.0
        )
        guard result.exitCode == 0 || !result.stdout.isEmpty else {
            return []
        }
        return parseLsofListening(result.stdout)
    }

    public static func scanUserLargeLogs(minSizeBytes: UInt64 = 50 * 1024 * 1024) -> [LargeLogEntry] {
        let logsURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        return scanLargeLogs(in: logsURL, minSizeBytes: minSizeBytes)
    }

    /// Scans regular files in `directory` (up to depth 2) with size `>= minSizeBytes`.
    public static func scanLargeLogs(
        in directory: URL,
        minSizeBytes: UInt64 = 50 * 1024 * 1024
    ) -> [LargeLogEntry] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }

        var results: [LargeLogEntry] = []
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]

        func scanDir(_ dirURL: URL, depth: Int) {
            guard depth <= 2,
                  let children = try? fm.contentsOfDirectory(
                    at: dirURL,
                    includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles]
                  ) else {
                return
            }

            for child in children {
                guard let vals = try? child.resourceValues(forKeys: keys) else { continue }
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
        return results.sorted { $0.sizeBytes > $1.sizeBytes }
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
            .fileResourceIdentifierKey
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
                    if let resourceID = vals.fileResourceIdentifier as? AnyHashable {
                        if !seenInodes.insert(resourceID).inserted {
                            continue
                        }
                    }
                    let bytes = vals.totalFileAllocatedSize ?? vals.fileSize ?? 0
                    total &+= UInt64(max(0, bytes))
                }
            }
        }
        return aborted ? nil : total
    }

    /// Pure parser for `/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN` output.
    public static func parseLsofListening(_ output: String) -> [ListeningPort] {
        var ports: [ListeningPort] = []
        var seenIDs = Set<String>()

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
            let command = rawCommand.replacingOccurrences(of: "\\x20", with: " ")
            guard let pid = Int32(tokens[1]) else { continue }
            let user = tokens[2]
            let protoToken = tokens.first(where: { $0 == "IPv4" || $0 == "IPv6" }) ?? "IPv4"
            let addrPort = tokens[listenIdx - 1]

            guard let colonIdx = addrPort.lastIndex(of: ":") else { continue }
            let address = String(addrPort[..<colonIdx])
            let portString = String(addrPort[addrPort.index(after: colonIdx)...])
            guard let port = Int(portString) else { continue }

            let isExposed = address == "*" || address == "0.0.0.0" || address == "[::]" || address == "::"
            let isExpectedSystem = expectedSystemCommands.contains(command)
            let id = "\(pid)-\(protoToken)-\(address)-\(port)"

            guard !seenIDs.contains(id) else { continue }
            seenIDs.insert(id)

            ports.append(
                ListeningPort(
                    id: id,
                    command: command,
                    pid: pid,
                    user: user,
                    protocolVersion: protoToken,
                    address: address,
                    port: port,
                    isExposedToNetwork: isExposed,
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
}

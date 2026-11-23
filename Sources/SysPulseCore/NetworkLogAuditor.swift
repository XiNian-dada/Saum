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

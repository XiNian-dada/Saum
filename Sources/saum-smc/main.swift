import Darwin
import Foundation
import SaumSMC

@_silgen_name("launch_activate_socket")
private func launch_activate_socket(
    _ name: UnsafePointer<CChar>,
    _ fds: UnsafeMutablePointer<UnsafeMutablePointer<Int32>?>,
    _ cnt: UnsafeMutablePointer<Int>
) -> Int32

/// CLI entry point validates arguments before privileged SMC writes and preserves line-based helper replies.
/// Troubleshooting: client errors go to stderr. Daemon commands pass peer identity checks before parsing.
private func printUsage() {
    let usage = """
    Usage:
      saum-smc status [--json]
      saum-smc auto [fanIndex|all]
      saum-smc set <fanIndex|all> <rpm>
      saum-smc batch <fanIndex:rpm>...
      saum-smc charge <allow|pause>
      saum-smc discharge <on|off>
      saum-smc daemon --allowed-uid <uid> --publisher-sha256 <sha256>
      saum-smc daemon --allowed-uid <uid> --app-cdhash <cdhash>
    """
    print(usage)
}

private func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private struct JSONFanPayload: Codable {
    let index: Int
    let name: String
    let actualRPM: Double
    let minRPM: Double
    let maxRPM: Double
    let targetRPM: Double
    let mode: String
    let rpmDataType: String
}

private func formatFans(_ fans: [FanInfo], json: Bool) -> String {
    if json {
        let payload = fans.map {
            JSONFanPayload(
                index: $0.index,
                name: $0.name,
                actualRPM: $0.actualRPM,
                minRPM: $0.minRPM,
                maxRPM: $0.maxRPM,
                targetRPM: $0.targetRPM,
                mode: $0.mode.rawLabel,
                rpmDataType: $0.rpmDataType
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(payload), let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "[]"
    }

    if fans.isEmpty {
        return "No controllable SMC fans detected."
    }

    return fans.map { fan in
        String(
            format: "Fan %d (%@): actual=%.0f RPM target=%.0f RPM range=%.0f..%.0f mode=%@ type=%@",
            fan.index, fan.name, fan.actualRPM, fan.targetRPM, fan.minRPM, fan.maxRPM, fan.mode.rawLabel, fan.rpmDataType
        )
    }.joined(separator: "\n")
}

private func parseFanTarget(_ raw: String) -> Int?? {
    if raw.lowercased() == "all" {
        return .some(nil)
    }
    if let idx = Int(raw), idx >= 0 {
        return .some(idx)
    }
    return nil
}

private func requireRoot(_ command: String) {
    guard geteuid() == 0 else {
        printError("Error: 'saum-smc \(command)' requires root privileges (use sudo or administrator prompt).")
        exit(1)
    }
}

private func requireFanTarget(_ raw: String) -> Int? {
    guard let target = parseFanTarget(raw) else {
        printError("Error: invalid fan target '\(raw)'. Expected integer index or 'all'.")
        exit(1)
    }
    return target
}

private func reportFanMutation(_ message: String, client: SMCClient) {
    print(message)
    if let updated = try? client.readFans() {
        print(formatFans(updated, json: false))
    }
}

private func writeReply(_ fd: Int32, _ message: String) {
    let bytes = Array((message + "\n").utf8)
    _ = bytes.withUnsafeBytes { buf in
        guard let base = buf.baseAddress else { return -1 }
        return write(fd, base, buf.count)
    }
}

private func applyPrivilegedCommand(_ command: SMCHelperProtocol.Command, client: SMCClient) throws {
    switch command {
    case .ping:
        return
    case .auto(let fanIndex):
        try client.setFanAuto(fanIndex: fanIndex)
    case .set(let fanIndex, let rpm):
        _ = try client.setFanTargetRPM(fanIndex: fanIndex, rpm: Double(rpm), readBack: false)
    case .batch(let targets):
        _ = try client.setFanTargetsBatch(targets.map { ($0.fanIndex, Double($0.rpm)) }, readBack: false)
    case .charge(let allowed):
        try client.setChargingAllowed(allowed)
    case .discharge(let enabled):
        try client.setDischargeMode(enabled)
    }
}

/// Launchd daemon validates each authorized socket request and holds the install lock during hardware writes.
/// Troubleshooting: timeout, malformed command, authorization, and lock failures retain distinct wire errors.
private func runDaemon(identity: SMCHelperIdentity, client: SMCClient) -> Int32 {
    guard geteuid() == 0 else {
        printError("Error: 'saum-smc daemon' must be run as root by launchd.")
        return 1
    }

    var rawFDs: UnsafeMutablePointer<Int32>?
    var fdCount: Int = 0
    let err = launch_activate_socket("Listeners", &rawFDs, &fdCount)
    guard err == 0, let fds = rawFDs, fdCount == 1 else {
        printError("Error: launch_activate_socket failed (err=\(err)).")
        return 1
    }
    let listenFD = fds[0]
    free(fds)
    defer { close(listenFD) }

    // Exit automatically after 10 seconds idle so memory & CPU return to 0.
    let idleTimeoutMs: Int32 = 10_000
    var consecutiveUnauthorized = 0

    while true {
        var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pfd, 1, idleTimeoutMs)
        if ready == 0 {
            return 0
        }
        if ready < 0 {
            if errno == EINTR { continue }
            return 1
        }

        let clientFD = accept(listenFD, nil, nil)
        if clientFD < 0 {
            if errno == EINTR { continue }
            continue
        }

        var noSigPipe: Int32 = 1
        _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var ioTimeout = timeval(tv_sec: 1, tv_usec: 500_000)
        withUnsafePointer(to: &ioTimeout) { ptr in
            _ = setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }

        guard identity.allowsConnection(clientFD) else {
            writeReply(clientFD, "ERR unauthorized")
            close(clientFD)
            consecutiveUnauthorized = min(consecutiveUnauthorized + 1, 32)
            if consecutiveUnauthorized >= 4 {
                usleep(20_000)
            }
            continue
        }
        consecutiveUnauthorized = 0
        defer { close(clientFD) }

        let (lineData, readTimedOut) = SMCSocketIO.readLineWithDeadline(
            fd: clientFD,
            maxBytes: 512,
            timeoutSeconds: 1.5
        )
        if readTimedOut {
            writeReply(clientFD, "ERR timeout")
            continue
        }

        let line = String(decoding: lineData, as: UTF8.self)
        guard let cmd = SMCHelperProtocol.parse(line) else {
            writeReply(clientFD, "ERR invalid command")
            continue
        }

        // An authorized install or removal takes the same lock exclusively.
        // Let any running hardware transaction finish before launchd stops us.
        let lockFD = open(SMCHelperProtocol.helperLockPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard lockFD >= 0 else {
            writeReply(clientFD, "ERR service busy")
            continue
        }
        defer { close(lockFD) }
        guard flock(lockFD, LOCK_SH | LOCK_NB) == 0 else {
            writeReply(clientFD, "ERR service busy")
            continue
        }

        do {
            if case .ping = cmd {
                writeReply(clientFD, "OK \(SMCHelperProtocol.currentProtocolVersion)")
            } else {
                try applyPrivilegedCommand(cmd, client: client)
                writeReply(clientFD, "OK")
            }
        } catch {
            writeReply(clientFD, "ERR \(error.localizedDescription)")
        }

    }
}

let args = Array(CommandLine.arguments.dropFirst())
guard let subcommand = args.first else {
    printUsage()
    exit(1)
}

let client = SMCClient()

do {
    switch subcommand {
    case "status":
        let json = args.contains("--json")
        let fans = try client.readFans()
        print(formatFans(fans, json: json))
        exit(0)

    case "auto":
        requireRoot("auto")
        let targetArg = args.count >= 2 ? args[1] : "all"
        let target = requireFanTarget(targetArg)
        try applyPrivilegedCommand(.auto(fanIndex: target), client: client)
        reportFanMutation("Restored automatic thermal control.", client: client)
        exit(0)

    case "set":
        requireRoot("set")
        guard args.count == 3 else {
            printUsage()
            exit(1)
        }
        let target = requireFanTarget(args[1])
        guard let rpm = Double(args[2]), rpm.isFinite else {
            printError("Error: invalid RPM '\(args[2])'.")
            exit(1)
        }
        _ = try client.setFanTargetRPM(fanIndex: target, rpm: rpm, readBack: false)
        reportFanMutation("Applied manual fan target.", client: client)
        exit(0)

    case "batch":
        guard geteuid() == 0,
              case .batch(let pairs) = SMCHelperProtocol.parse("BATCH " + args.dropFirst().joined(separator: " ")) else {
            printError("Usage (requires root): saum-smc batch <fanIndex:rpm>...")
            exit(1)
        }
        try applyPrivilegedCommand(.batch(pairs), client: client)
        print("Applied manual fan targets.")
        exit(0)

    case "charge":
        requireRoot("charge")
        guard args.count == 2, args[1] == "allow" || args[1] == "pause" else {
            printUsage()
            exit(1)
        }
        let allowed = (args[1] == "allow")
        try applyPrivilegedCommand(.charge(allowed: allowed), client: client)
        print(allowed ? "Charging allowed." : "Charging paused.")
        exit(0)

    case "discharge":
        requireRoot("discharge")
        guard args.count == 2, args[1] == "on" || args[1] == "off" else {
            printUsage()
            exit(1)
        }
        let enabled = (args[1] == "on")
        try applyPrivilegedCommand(.discharge(enabled: enabled), client: client)
        print(enabled ? "Discharge mode enabled." : "Discharge mode disabled.")
        exit(0)

    case "daemon":
        guard args.count == 5, args[1] == "--allowed-uid", let uid = UInt32(args[2]) else {
            printError("Usage: saum-smc daemon --allowed-uid <uid> --publisher-sha256 <sha256>")
            exit(1)
        }
        let identity: SMCHelperIdentity?
        switch args[3] {
        case "--publisher-sha256":
            identity = SMCHelperIdentity(allowedUID: uid, publisherDigest: args[4])
        case "--app-cdhash":
            identity = SMCHelperIdentity(allowedUID: uid, codeHash: args[4])
        default:
            identity = nil
        }
        guard let identity else {
            printError("Usage: saum-smc daemon --allowed-uid <uid> --publisher-sha256 <sha256>")
            exit(1)
        }
        exit(runDaemon(identity: identity, client: client))

    case "-h", "--help", "help":
        printUsage()
        exit(0)

    default:
        printError("Unknown subcommand: \(subcommand)")
        printUsage()
        exit(1)
    }
} catch {
    printError("SMC error: \(error.localizedDescription)")
    exit(1)
}

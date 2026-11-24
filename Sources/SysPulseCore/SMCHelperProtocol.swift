import Darwin
import Foundation

/// Wire protocol, LaunchDaemon generator, and Unix domain socket client for the on-demand SMC helper.
public enum SMCHelperProtocol {
    public static let helperLabel = "com.bernard.syspulse.smc-helper"
    public static let helperBinaryPath = "/Library/PrivilegedHelperTools/com.bernard.syspulse.smc-helper"
    public static let helperPlistPath = "/Library/LaunchDaemons/com.bernard.syspulse.smc-helper.plist"
    public static let helperSocketPath = "/var/run/com.bernard.syspulse.smc.sock"

    public enum Command: Sendable, Equatable {
        case ping
        case auto(fanIndex: Int?)
        case set(fanIndex: Int?, rpm: Int)
        case batch([(fanIndex: Int, rpm: Int)])
        case charge(allowed: Bool)
        case discharge(enabled: Bool)

        public static func == (lhs: Command, rhs: Command) -> Bool {
            switch (lhs, rhs) {
            case (.ping, .ping):
                return true
            case (.auto(let lIdx), .auto(let rIdx)):
                return lIdx == rIdx
            case (.set(let lIdx, let lRPM), .set(let rIdx, let rRPM)):
                return lIdx == rIdx && lRPM == rRPM
            case (.batch(let lItems), .batch(let rItems)):
                guard lItems.count == rItems.count else { return false }
                return zip(lItems, rItems).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            case (.charge(let lAllowed), .charge(let rAllowed)):
                return lAllowed == rAllowed
            case (.discharge(let lEnabled), .discharge(let rEnabled)):
                return lEnabled == rEnabled
            default:
                return false
            }
        }
    }

    public static func serialize(_ command: Command) -> String {
        switch command {
        case .ping:
            return "PING"
        case .auto(let fanIndex):
            return "AUTO " + (fanIndex.map(String.init) ?? "all")
        case .set(let fanIndex, let rpm):
            let clampedInt = max(1, rpm)
            return "SET " + (fanIndex.map(String.init) ?? "all") + " \(clampedInt)"
        case .batch(let targets):
            let pairs = targets.map { "\($0.fanIndex):\(max(1, $0.rpm))" }
            return "BATCH " + pairs.joined(separator: " ")
        case .charge(let allowed):
            return allowed ? "CHARGE ALLOW" : "CHARGE PAUSE"
        case .discharge(let enabled):
            return enabled ? "DISCHARGE ON" : "DISCHARGE OFF"
        }
    }

    public static func parse(_ rawLine: String) -> Command? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256 else { return nil }
        let forbidden = CharacterSet(charactersIn: ";|&$`><\\\"'\0\n\r")
        guard trimmed.rangeOfCharacter(from: forbidden) == nil else { return nil }

        let parts = trimmed.split(omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let verb = parts.first else { return nil }

        switch verb {
        case "PING":
            return parts.count == 1 ? .ping : nil

        case "AUTO":
            if parts.count == 1 { return .auto(fanIndex: nil) }
            guard parts.count == 2, let target = parseFanTarget(parts[1]) else { return nil }
            return .auto(fanIndex: target)

        case "SET":
            guard parts.count == 3,
                  let target = parseFanTarget(parts[1]),
                  let rpm = Int(parts[2]),
                  rpm >= 1, rpm <= 30_000 else {
                return nil
            }
            return .set(fanIndex: target, rpm: rpm)

        case "BATCH":
            guard parts.count >= 2 else { return nil }
            var targets: [(fanIndex: Int, rpm: Int)] = []
            for pair in parts.dropFirst() {
                let pieces = pair.split(separator: ":", omittingEmptySubsequences: false)
                guard pieces.count == 2,
                      let idx = Int(pieces[0]), idx >= 0, idx <= 16,
                      let rpm = Int(pieces[1]), rpm >= 1, rpm <= 30_000 else {
                    return nil
                }
                targets.append((fanIndex: idx, rpm: rpm))
            }
            return .batch(targets)

        case "CHARGE":
            guard parts.count == 2 else { return nil }
            if parts[1] == "ALLOW" { return .charge(allowed: true) }
            if parts[1] == "PAUSE" { return .charge(allowed: false) }
            return nil

        case "DISCHARGE":
            guard parts.count == 2 else { return nil }
            if parts[1] == "ON" { return .discharge(enabled: true) }
            if parts[1] == "OFF" { return .discharge(enabled: false) }
            return nil

        default:
            return nil
        }
    }

    private static func parseFanTarget(_ token: String) -> Int?? {
        if token == "all" { return .some(nil) }
        if let idx = Int(token), idx >= 0, idx <= 16 { return .some(idx) }
        return nil
    }

    /// Generates an on-demand socket-activated LaunchDaemon plist (`SockPathMode = 438` / `0666`; UID verified via `getpeereid`).
    public static func generateLaunchDaemonPlist(allowedUID: UInt32) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(helperLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(helperBinaryPath)</string>
                <string>daemon</string>
                <string>--allowed-uid</string>
                <string>\(allowedUID)</string>
            </array>
            <key>Sockets</key>
            <dict>
                <key>Listeners</key>
                <dict>
                    <key>SockPathName</key>
                    <string>\(helperSocketPath)</string>
                    <key>SockPathMode</key>
                    <integer>438</integer>
                    <key>SockType</key>
                    <string>stream</string>
                </dict>
            </dict>
        </dict>
        </plist>
        """
    }
}

/// POSIX Unix domain socket client speaking `SMCHelperProtocol`.
public enum SMCHelperClient {
    private static let ipcQueue = DispatchQueue(label: "com.bernard.syspulse.smc-ipc", qos: .userInitiated)

    /// Reads up to `maxBytes` or the first newline (`\n`) from a socket within a strict end-to-end monotonic deadline.
    public static func readLineWithDeadline(
        fd: Int32,
        maxBytes: Int = 1024,
        timeoutSeconds: Double
    ) -> (data: Data, timedOut: Bool) {
        let deadline = CFAbsoluteTimeGetCurrent() + max(0.05, timeoutSeconds)
        var readBuf = [UInt8](repeating: 0, count: min(512, max(64, maxBytes)))
        var accumulated = Data()
        accumulated.reserveCapacity(min(256, maxBytes))

        while accumulated.count < maxBytes {
            let remaining = deadline - CFAbsoluteTimeGetCurrent()
            if remaining <= 0 {
                return (accumulated, true)
            }
            let waitMs = max(1, Int32(min(remaining * 1000.0, Double(Int32.max))))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, waitMs)
            if ready == 0 {
                return (accumulated, true)
            }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }

            let want = min(readBuf.count, maxBytes - accumulated.count)
            let n = read(fd, &readBuf, want)
            if n > 0 {
                accumulated.append(contentsOf: readBuf.prefix(n))
                if readBuf.prefix(n).contains(0x0A) { break }
            } else if n == 0 {
                break
            } else {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { continue }
                break
            }
        }
        return (accumulated, false)
    }

    public static func sendAsync(
        _ command: SMCHelperProtocol.Command,
        socketPath: String = SMCHelperProtocol.helperSocketPath,
        timeoutSeconds: Double = 3.0
    ) async -> Result<String, ActionError> {
        await withCheckedContinuation { continuation in
            ipcQueue.async {
                let res = send(command, socketPath: socketPath, timeoutSeconds: timeoutSeconds)
                continuation.resume(returning: res)
            }
        }
    }

    public static func send(
        _ command: SMCHelperProtocol.Command,
        socketPath: String = SMCHelperProtocol.helperSocketPath,
        timeoutSeconds: Double = 3.0
    ) -> Result<String, ActionError> {
        let deadline = CFAbsoluteTimeGetCurrent() + max(0.1, timeoutSeconds)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", String(cString: strerror(errno)))))
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let secs = Int(timeoutSeconds)
        let usecs = Int32((timeoutSeconds - Double(secs)) * 1_000_000)
        var tv = timeval(tv_sec: secs, tv_usec: usecs)
        withUnsafePointer(to: &tv) { ptr in
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", "socket path too long")))
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            for (idx, byte) in pathBytes.enumerated() {
                dest[idx] = UInt8(bitPattern: byte)
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, addrLen)
            }
        }
        guard connectRes == 0 else {
            return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", String(cString: strerror(errno)))))
        }

        let payload = Array((SMCHelperProtocol.serialize(command) + "\n").utf8)
        let sent = payload.withUnsafeBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return write(fd, base, buf.count)
        }
        guard sent == payload.count else {
            return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", String(cString: strerror(errno)))))
        }

        let remaining = max(0.05, deadline - CFAbsoluteTimeGetCurrent())
        let (accumulated, timedOut) = readLineWithDeadline(fd: fd, maxBytes: 1024, timeoutSeconds: remaining)
        if timedOut {
            return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", "timed out")))
        }

        let reply = String(decoding: accumulated, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if reply.hasPrefix("OK") {
            let rest = String(reply.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return .success(rest)
        }
        if reply.hasPrefix("ERR ") {
            return .failure(.executionFailed(String(reply.dropFirst(4))))
        }
        return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", reply.isEmpty ? "empty reply" : reply)))
    }
}

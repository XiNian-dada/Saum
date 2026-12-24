import Darwin
import Foundation

/// Wire protocol and LaunchDaemon generator for the on-demand privileged SMC helper.
public enum SMCHelperProtocol {
    public static let helperLabel = "com.leeinx.saum.smc-helper"
    public static let helperBinaryPath = "/Library/PrivilegedHelperTools/com.leeinx.saum.smc-helper"
    public static let helperPlistPath = "/Library/LaunchDaemons/com.leeinx.saum.smc-helper.plist"
    public static let helperLockPath = "/Library/PrivilegedHelperTools/com.leeinx.saum.smc-lock"
    public static let legacySocketPath = "/var/run/com.leeinx.saum.smc.sock"
    public static let helperSocketPath = "/Library/PrivilegedHelperTools/com.leeinx.saum.smc.sock"
    /// Expected reply to an authenticated `PING`.
    public static let currentProtocolVersion = "PONG v5"

    public static func needsUpgrade(installedVersion: String?) -> Bool {
        installedVersion != currentProtocolVersion
    }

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

    /// Generates the fixed service definition pinned to the enrolled leaf signing certificate.
    public static func generateLaunchDaemonPlist(allowedUID: UInt32, publisherDigest: String) -> String? {
        guard allowedUID != 0, SMCHelperIdentity.isPublisherDigest(publisherDigest) else { return nil }
        return generateLaunchDaemonPlist(allowedUID: allowedUID, identityFlag: "--publisher-sha256", identityValue: publisherDigest)
    }

    /// Generates a strict single-build service definition pinned to one app cdhash.
    public static func generateLaunchDaemonPlist(allowedUID: UInt32, codeHash: String) -> String? {
        guard allowedUID != 0, SMCHelperIdentity.isCodeHash(codeHash) else { return nil }
        return generateLaunchDaemonPlist(allowedUID: allowedUID, identityFlag: "--app-cdhash", identityValue: codeHash)
    }

    private static func generateLaunchDaemonPlist(
        allowedUID: UInt32,
        identityFlag: String,
        identityValue: String
    ) -> String {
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
                <string>\(identityFlag)</string>
                <string>\(identityValue)</string>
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

/// Low-level POSIX socket I/O shared by the privileged daemon and user-space IPC client.
public enum SMCSocketIO {
    /// A peer can disconnect before accept returns, when setting SO_NOSIGPIPE can already fail.
    /// Suppress SIGPIPE on each send and stop on disconnect without replaying the command.
    /// Returns an errno value on failure, nil when the entire line has been sent.
    public static func sendLine(_ line: String, fd: Int32, deadline: MonotonicDeadline) -> Int32? {
        // Darwin can block on a large AF_UNIX send despite MSG_DONTWAIT. Both endpoints
        // own their socket exclusively, so make the descriptor nonblocking for this write.
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0 else { return errno }
        let wasBlocking = flags & O_NONBLOCK == 0
        if wasBlocking && fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0 { return errno }
        defer { if wasBlocking { _ = fcntl(fd, F_SETFL, flags) } }
        let bytes = Array((line + "\n").utf8)
        return bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return EINVAL }
            var offset = 0
            while offset < buffer.count {
                guard !deadline.isExpired() else { return ETIMEDOUT }
                let sent = Darwin.send(fd, base.advanced(by: offset), buffer.count - offset, MSG_NOSIGNAL)
                if sent > 0 {
                    offset += sent
                } else if sent == 0 {
                    return EPIPE
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    let wait = (deadline.remainingNanoseconds() + 999_999) / 1_000_000
                    var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let ready = poll(&descriptor, 1, Int32(clamping: wait))
                    if ready == 0 { return ETIMEDOUT }
                    if ready < 0 && errno != EINTR { return errno }
                } else if errno != EINTR {
                    return errno
                }
            }
            return nil
        }
    }

    /// Reads up to `maxBytes` or the first newline (`\n`) from a socket within a strict monotonic deadline.
    public static func readLineWithDeadline(
        fd: Int32,
        maxBytes: Int = 1024,
        timeoutSeconds: Double
    ) -> (data: Data, timedOut: Bool) {
        readLineWithDeadline(
            fd: fd,
            maxBytes: maxBytes,
            deadline: .after(seconds: timeoutSeconds)
        )
    }

    /// Reads up to `maxBytes` or the first newline (`\n`) from a socket against a shared monotonic deadline.
    public static func readLineWithDeadline(
        fd: Int32,
        maxBytes: Int = 1024,
        deadline: MonotonicDeadline
    ) -> (data: Data, timedOut: Bool) {
        var readBuf = [UInt8](repeating: 0, count: min(512, max(64, maxBytes)))
        var accumulated = Data()
        accumulated.reserveCapacity(min(256, maxBytes))

        while accumulated.count < maxBytes {
            let remainingNs = deadline.remainingNanoseconds()
            if remainingNs == 0 {
                return (accumulated, true)
            }
            let waitMs64 = max(UInt64(1), (remainingNs + 999_999) / 1_000_000)
            let waitMs = Int32(min(waitMs64, UInt64(Int32.max)))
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
                let chunk = readBuf.prefix(n)
                if let newlineIndex = chunk.firstIndex(of: 0x0A) {
                    accumulated.append(contentsOf: chunk[...newlineIndex])
                    break
                }
                accumulated.append(contentsOf: chunk)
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
}

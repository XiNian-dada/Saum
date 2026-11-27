import Darwin
import Foundation
import SysPulseSMC

/// POSIX Unix domain socket client speaking `SMCHelperProtocol` for user-space app actions.
public enum SMCHelperClient {
    private static let ipcQueue = DispatchQueue(label: "com.bernard.syspulse.smc-ipc", qos: .userInitiated)

    /// Reads up to `maxBytes` or the first newline (`\n`) from a socket within a strict end-to-end monotonic deadline.
    public static func readLineWithDeadline(
        fd: Int32,
        maxBytes: Int = 1024,
        timeoutSeconds: Double
    ) -> (data: Data, timedOut: Bool) {
        SMCSocketIO.readLineWithDeadline(fd: fd, maxBytes: maxBytes, timeoutSeconds: timeoutSeconds)
    }

    /// Reads up to `maxBytes` or the first newline (`\n`) from a socket against a shared monotonic deadline.
    public static func readLineWithDeadline(
        fd: Int32,
        maxBytes: Int = 1024,
        deadline: MonotonicDeadline
    ) -> (data: Data, timedOut: Bool) {
        SMCSocketIO.readLineWithDeadline(fd: fd, maxBytes: maxBytes, deadline: deadline)
    }

    public static func sendAsync(
        _ command: SMCHelperProtocol.Command,
        socketPath: String = SMCHelperProtocol.helperSocketPath,
        timeoutSeconds: Double = 3.0
    ) async -> Result<String, ActionError> {
        // Stamp monotonic deadline at submission time so queue waiting, connect, write, and read share one budget.
        let deadline = MonotonicDeadline.after(seconds: timeoutSeconds)
        return await withCheckedContinuation { continuation in
            ipcQueue.async {
                let res = send(command, socketPath: socketPath, deadline: deadline)
                continuation.resume(returning: res)
            }
        }
    }

    public static func send(
        _ command: SMCHelperProtocol.Command,
        socketPath: String = SMCHelperProtocol.helperSocketPath,
        timeoutSeconds: Double = 3.0
    ) -> Result<String, ActionError> {
        send(command, socketPath: socketPath, deadline: .after(seconds: timeoutSeconds))
    }

    public static func send(
        _ command: SMCHelperProtocol.Command,
        socketPath: String = SMCHelperProtocol.helperSocketPath,
        deadline: MonotonicDeadline
    ) -> Result<String, ActionError> {
        guard !deadline.isExpired() else {
            return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", "timed out")))
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", String(cString: strerror(errno)))))
        }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        guard applyRemainingSocketTimeouts(fd: fd, deadline: deadline) else {
            return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", "timed out")))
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

        if socketPath == SMCHelperProtocol.helperSocketPath {
            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(fd, &uid, &gid) == 0, uid == 0 else {
                return .failure(.permissionDenied(L10n.string("error.helper.untrusted_service")))
            }
        }

        guard applyRemainingSocketTimeouts(fd: fd, deadline: deadline) else {
            return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", "timed out")))
        }

        let payload = Array((SMCHelperProtocol.serialize(command) + "\n").utf8)
        var totalSent = 0
        while totalSent < payload.count {
            guard !deadline.isExpired() else {
                return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", "timed out")))
            }
            let sent = payload.withUnsafeBytes { buf -> Int in
                guard let base = buf.baseAddress else { return -1 }
                return write(fd, base.advanced(by: totalSent), buf.count - totalSent)
            }
            if sent > 0 {
                totalSent += sent
            } else if sent < 0 && errno == EINTR {
                continue
            } else {
                let errMsg = (errno == EAGAIN || errno == EWOULDBLOCK) ? "timed out" : String(cString: strerror(errno))
                return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", errMsg)))
            }
        }

        guard !deadline.isExpired() else {
            return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", "timed out")))
        }

        let (accumulated, timedOut) = SMCSocketIO.readLineWithDeadline(fd: fd, maxBytes: 1024, deadline: deadline)
        if timedOut {
            return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", "timed out")))
        }

        let reply = String(decoding: accumulated, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if reply == "OK" || reply.hasPrefix("OK ") {
            let rest = String(reply.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return .success(rest)
        }
        if reply.hasPrefix("ERR ") {
            return .failure(.executionFailed(String(reply.dropFirst(4))))
        }
        return .failure(.executionFailed(L10n.format("error.helper.socket_failed_fmt", reply.isEmpty ? "empty reply" : reply)))
    }

    /// Updates `SO_RCVTIMEO` and `SO_SNDTIMEO` from remaining monotonic budget, ensuring `timeval` is never `(0, 0)` (infinite in POSIX).
    private static func applyRemainingSocketTimeouts(fd: Int32, deadline: MonotonicDeadline) -> Bool {
        let remNs = deadline.remainingNanoseconds()
        guard remNs > 0 else { return false }
        let totalUsecs = max(UInt64(1), (remNs + 999) / 1_000)
        var tv = timeval(
            tv_sec: Int(totalUsecs / 1_000_000),
            tv_usec: __darwin_suseconds_t(totalUsecs % 1_000_000)
        )
        withUnsafePointer(to: &tv) { ptr in
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }
        return true
    }
}

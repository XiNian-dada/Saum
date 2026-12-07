import Darwin
import Foundation

/// Live identity snapshot of a POSIX process captured at watch registration time.
public struct ProcessIdentity: Equatable, Sendable {
    public let pid: Int32
    public let uid: UInt32
    public let startedAt: Date
    public let startedAtSeconds: Int
    public let startedAtMicroseconds: Int32

    public init(
        pid: Int32,
        uid: UInt32,
        startedAt: Date,
        startedAtSeconds: Int,
        startedAtMicroseconds: Int32
    ) {
        self.pid = pid
        self.uid = uid
        self.startedAt = startedAt
        self.startedAtSeconds = startedAtSeconds
        self.startedAtMicroseconds = startedAtMicroseconds
    }
}

/// Result of registering a zero-polling exit watch on a PID.
public enum WatchRegistrationResult: Sendable, Equatable {
    case watching(token: UUID, identity: ProcessIdentity)
    case alreadyExited
    case permissionDenied
    case failed(errno: Int32)
}

/// Active watched process metadata retained while awaiting exit.
public struct WatchedProcessInfo: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let pid: Int32
    public let name: String
    public let appBundlePID: Int32?
    public let appDisplayName: String?
    public let startedWatchingAt: Date
    public let processStartedAt: Date?

    public init(
        id: UUID,
        pid: Int32,
        name: String,
        appBundlePID: Int32? = nil,
        appDisplayName: String? = nil,
        startedWatchingAt: Date = Date(),
        processStartedAt: Date? = nil
    ) {
        self.id = id
        self.pid = pid
        self.name = name
        self.appBundlePID = appBundlePID
        self.appDisplayName = appDisplayName
        self.startedWatchingAt = startedWatchingAt
        self.processStartedAt = processStartedAt
    }

    /// Computes total runtime up to exit using process start time when available.
    public func effectiveDuration(at exitedAt: Date) -> TimeInterval {
        max(0, exitedAt.timeIntervalSince(processStartedAt ?? startedWatchingAt))
    }
}

/// Notification payload emitted when a watched process terminates.
public struct ProcessExitNotice: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let pid: Int32
    public let name: String
    public let elapsedSeconds: TimeInterval
    public let appToActivatePID: Int32?
    public let appDisplayName: String?

    public init(
        id: UUID = UUID(),
        pid: Int32,
        name: String,
        elapsedSeconds: TimeInterval,
        appToActivatePID: Int32? = nil,
        appDisplayName: String? = nil
    ) {
        self.id = id
        self.pid = pid
        self.name = name
        self.elapsedSeconds = max(0, elapsedSeconds)
        self.appToActivatePID = appToActivatePID
        self.appDisplayName = appDisplayName
    }
}

/// Zero-polling kernel `kqueue` (`EVFILT_PROC` + `NOTE_EXIT`) watcher supporting shared multi-consumer tokens per PID.
/// Creates the `kqueue` fd lazily on the first watch and closes it completely as soon as no watches remain.
public final class ProcessExitWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.leeinx.saum.process-exit-watcher")
    private var kqFD: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var callbacksByPID: [Int32: [UUID: @Sendable (Date) -> Void]] = [:]
    private var pidByToken: [UUID: Int32] = [:]

    public init() {}

    deinit {
        readSource?.cancel()
        readSource = nil
    }

    public var activeWatchedPIDCount: Int {
        queue.sync { callbacksByPID.count }
    }

    /// Reads the live PID, UID, and start timestamp via `sysctl`, returning `nil` for missing or zombie processes.
    public static func readProcessIdentity(pid: Int32) -> ProcessIdentity? {
        guard pid > 1 else { return nil }
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var process = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, UInt32(mib.count), &process, &size, nil, 0) == 0,
              size == MemoryLayout<kinfo_proc>.size,
              process.kp_proc.p_pid == pid,
              process.kp_proc.p_stat != Int8(SZOMB),
              process.kp_proc.p_starttime.tv_sec > 0 else {
            return nil
        }
        let sec = process.kp_proc.p_starttime.tv_sec
        let usec = process.kp_proc.p_starttime.tv_usec
        let startedAt = Date(timeIntervalSince1970: Double(sec) + Double(usec) / 1_000_000.0)
        return ProcessIdentity(
            pid: pid,
            uid: process.kp_eproc.e_ucred.cr_uid,
            startedAt: startedAt,
            startedAtSeconds: sec,
            startedAtMicroseconds: usec
        )
    }

    /// Registers an exit callback for `pid`. Multiple consumers may attach to the same PID using independent tokens.
    public func watch(
        pid: Int32,
        token: UUID = UUID(),
        onExit: @escaping @Sendable (Date) -> Void
    ) -> WatchRegistrationResult {
        guard pid > 1, pid != getpid() else {
            return .permissionDenied
        }
        guard let identity = Self.readProcessIdentity(pid: pid) else {
            return .alreadyExited
        }

        return queue.sync { () -> WatchRegistrationResult in
            if !ensureKQueueLocked() {
                return .failed(errno: errno)
            }

            let isFirstWatcherForPID = (callbacksByPID[pid] == nil)
            if isFirstWatcherForPID {
                var kev = Darwin.kevent(
                    ident: UInt(pid),
                    filter: Int16(EVFILT_PROC),
                    flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT),
                    fflags: UInt32(NOTE_EXIT),
                    data: 0,
                    udata: nil
                )
                var zero = timespec(tv_sec: 0, tv_nsec: 0)
                let res = withUnsafePointer(to: &kev) { ptr in
                    withUnsafePointer(to: &zero) { timePtr in
                        kevent(kqFD, ptr, 1, nil, 0, timePtr)
                    }
                }
                if res < 0 {
                    let err = errno
                    if callbacksByPID.isEmpty {
                        teardownKQueueLocked()
                    }
                    switch err {
                    case ESRCH:
                        return .alreadyExited
                    case EPERM, EACCES:
                        return .permissionDenied
                    default:
                        return .failed(errno: err)
                    }
                }
            }

            guard Self.readProcessIdentity(pid: pid) == identity else {
                if isFirstWatcherForPID && kqFD >= 0 {
                    var del = Darwin.kevent(
                        ident: UInt(pid),
                        filter: Int16(EVFILT_PROC),
                        flags: UInt16(EV_DELETE),
                        fflags: 0,
                        data: 0,
                        udata: nil
                    )
                    var zero = timespec(tv_sec: 0, tv_nsec: 0)
                    _ = withUnsafePointer(to: &del) { ptr in
                        withUnsafePointer(to: &zero) { timePtr in
                            kevent(kqFD, ptr, 1, nil, 0, timePtr)
                        }
                    }
                }
                if callbacksByPID.isEmpty {
                    teardownKQueueLocked()
                }
                return .alreadyExited
            }

            var map = callbacksByPID[pid] ?? [:]
            map[token] = onExit
            callbacksByPID[pid] = map
            pidByToken[token] = pid
            return .watching(token: token, identity: identity)
        }
    }

    /// Cancels a specific watch token and tears down kernel resources if no tokens remain.
    public func cancel(token: UUID) {
        queue.sync {
            guard let pid = pidByToken.removeValue(forKey: token) else { return }
            guard var map = callbacksByPID[pid] else { return }
            map.removeValue(forKey: token)
            if map.isEmpty {
                callbacksByPID.removeValue(forKey: pid)
                if kqFD >= 0 {
                    var kev = Darwin.kevent(
                        ident: UInt(pid),
                        filter: Int16(EVFILT_PROC),
                        flags: UInt16(EV_DELETE),
                        fflags: 0,
                        data: 0,
                        udata: nil
                    )
                    var zero = timespec(tv_sec: 0, tv_nsec: 0)
                    _ = withUnsafePointer(to: &kev) { ptr in
                        withUnsafePointer(to: &zero) { timePtr in
                            kevent(kqFD, ptr, 1, nil, 0, timePtr)
                        }
                    }
                }
            } else {
                callbacksByPID[pid] = map
            }
            if callbacksByPID.isEmpty {
                teardownKQueueLocked()
            }
        }
    }

    /// Cancels all active watches and closes the underlying `kqueue` file descriptor.
    public func cancelAll() {
        queue.sync {
            callbacksByPID.removeAll(keepingCapacity: false)
            pidByToken.removeAll(keepingCapacity: false)
            teardownKQueueLocked()
        }
    }

    private func ensureKQueueLocked() -> Bool {
        if kqFD >= 0, readSource != nil {
            return true
        }
        let fd = Darwin.kqueue()
        guard fd >= 0 else { return false }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.drainEventsLocked()
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        kqFD = fd
        readSource = source
        source.resume()
        return true
    }

    private func drainEventsLocked() {
        guard kqFD >= 0 else { return }
        var events = [Darwin.kevent](repeating: Darwin.kevent(), count: 16)
        var zero = timespec(tv_sec: 0, tv_nsec: 0)

        while kqFD >= 0 {
            let n = events.withUnsafeMutableBufferPointer { buf in
                withUnsafePointer(to: &zero) { timePtr in
                    kevent(kqFD, nil, 0, buf.baseAddress, Int32(buf.count), timePtr)
                }
            }
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 {
                break
            }

            let exitedAt = Date()
            for idx in 0..<Int(n) {
                let ev = events[idx]
                guard ev.filter == Int16(EVFILT_PROC) else { continue }
                let pid = Int32(ev.ident)
                guard let callbacks = callbacksByPID.removeValue(forKey: pid) else { continue }
                for (token, callback) in callbacks {
                    pidByToken.removeValue(forKey: token)
                    DispatchQueue.global(qos: .userInitiated).async {
                        callback(exitedAt)
                    }
                }
            }

            if callbacksByPID.isEmpty {
                teardownKQueueLocked()
                break
            }
        }
    }

    private func teardownKQueueLocked() {
        readSource?.cancel()
        readSource = nil
        kqFD = -1
    }
}

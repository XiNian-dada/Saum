import Darwin
import Foundation
import os

/// Output captured from a child command invocation.
public struct CommandResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
    public let truncated: Bool
    public let cancelled: Bool

    public init(
        exitCode: Int32,
        stdout: String,
        stderr: String,
        timedOut: Bool,
        truncated: Bool = false,
        cancelled: Bool = false
    ) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.truncated = truncated
        self.cancelled = cancelled
    }
}

/// Runs external system tools with non-blocking pipe draining, output caps, task cancellation propagation,
/// and a strict end-to-end deadline covering both process lifetime and pipe drainage.
public enum CommandRunner {
    public static func hardDiscardByteLimit(for maxOutputBytes: Int) -> Int {
        let clampedInput = max(0, maxOutputBytes)
        let (scaled, overflow) = clampedInput.multipliedReportingOverflow(by: 4)
        return overflow ? Int.max : max(scaled, 16 * 1024 * 1024)
    }

    public static func run(
        executable: String,
        arguments: [String] = [],
        timeout: TimeInterval = 5.0,
        captureStderr: Bool = true,
        maxOutputBytes: Int = 4 * 1024 * 1024,
        qos: DispatchQoS.QoSClass = .utility
    ) async -> CommandResult {
        if Task.isCancelled {
            return CommandResult(exitCode: -1, stdout: "", stderr: "", timedOut: false, truncated: false, cancelled: true)
        }

        let deadline: MonotonicDeadline? = timeout > 0 ? .after(seconds: timeout) : nil
        let execution = ProcessExecution(
            executable: executable,
            arguments: arguments,
            deadline: deadline,
            captureStderr: captureStderr,
            maxOutputBytes: max(1024, maxOutputBytes),
            qos: qos
        )

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                execution.start(continuation: continuation)
            }
        } onCancel: {
            execution.cancelFromTask()
        }
    }
}

private final class ProcessExecution: @unchecked Sendable {
    private struct State {
        var continuation: CheckedContinuation<CommandResult, Never>?
        var started = false
        var launching = false
        var finished = false
        var processExited = false
        var stdoutDone = false
        var stderrDone = false
        var timedOut = false
        var cancelled = false
        var truncated = false
        var stdoutData = Data()
        var stderrData = Data()
        var stdoutDiscardedBytes = 0
        var stderrDiscardedBytes = 0
        var processID: pid_t?
        var terminationStatus: Int32 = -1
        var terminationPending = false
        var terminationGraceElapsed = false
        var stdoutPipe: Pipe?
        var stderrPipe: Pipe?
        var stdoutSource: DispatchSourceRead?
        var stderrSource: DispatchSourceRead?
        var deadlineTimer: DispatchSourceTimer?
        var drainGraceTimer: DispatchSourceTimer?
    }

    private static let sharedUtilityQueue = DispatchQueue(label: "com.leeinx.saum.cmd.utility", qos: .utility)
    private static let sharedUserInitiatedQueue = DispatchQueue(label: "com.leeinx.saum.cmd.userInitiated", qos: .userInitiated)
    private static let sharedDefaultQueue = DispatchQueue(label: "com.leeinx.saum.cmd.default", qos: .default)
    private static let sharedBackgroundQueue = DispatchQueue(label: "com.leeinx.saum.cmd.background", qos: .background)

    private static func sharedQueue(for qos: DispatchQoS.QoSClass) -> DispatchQueue {
        switch qos {
        case .userInitiated, .userInteractive:
            return sharedUserInitiatedQueue
        case .default:
            return sharedDefaultQueue
        case .background:
            return sharedBackgroundQueue
        case .utility, .unspecified:
            return sharedUtilityQueue
        @unknown default:
            return sharedUtilityQueue
        }
    }

    private let executable: String
    private let arguments: [String]
    private let deadline: MonotonicDeadline?
    private let captureStderr: Bool
    private let maxOutputBytes: Int
    private let qos: DispatchQoS.QoSClass
    private let ioQueue: DispatchQueue
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        executable: String,
        arguments: [String],
        deadline: MonotonicDeadline?,
        captureStderr: Bool,
        maxOutputBytes: Int,
        qos: DispatchQoS.QoSClass
    ) {
        self.executable = executable
        self.arguments = arguments
        self.deadline = deadline
        self.captureStderr = captureStderr
        self.maxOutputBytes = maxOutputBytes
        self.qos = qos
        self.ioQueue = Self.sharedQueue(for: qos)
    }

    func start(continuation: CheckedContinuation<CommandResult, Never>) {
        // Arm a shared monotonic deadline timer at submission time (queue wait, spawn, runtime, and drain)
        // on a concurrent global queue so a busy `ioQueue` cannot delay expiration.
        let timer: DispatchSourceTimer? = deadline.map { dl in
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: qos))
            t.schedule(deadline: dl.dispatchTime)
            t.setEventHandler { [weak self] in
                self?.handleDeadlineExpired()
            }
            return t
        }

        enum ImmediateOutcome {
            case run
            case cancelled
            case timedOut
        }

        let immediate = state.withLock { st -> ImmediateOutcome in
            st.continuation = continuation
            st.started = true
            if st.cancelled {
                st.finished = true
                return .cancelled
            }
            if let deadline, deadline.isExpired() {
                st.timedOut = true
                st.finished = true
                return .timedOut
            }
            st.deadlineTimer = timer
            return .run
        }

        switch immediate {
        case .cancelled:
            timer?.cancel()
            timer?.resume()
            continuation.resume(
                returning: CommandResult(exitCode: -1, stdout: "", stderr: "", timedOut: false, truncated: false, cancelled: true)
            )
            return
        case .timedOut:
            timer?.cancel()
            timer?.resume()
            continuation.resume(
                returning: CommandResult(exitCode: -1, stdout: "", stderr: "", timedOut: true, truncated: false, cancelled: false)
            )
            return
        case .run:
            timer?.resume()
        }

        ioQueue.async { [self] in
            launchOnIOQueue()
        }
    }

    func cancelFromTask() {
        let immediateCont = state.withLock { st -> CheckedContinuation<CommandResult, Never>? in
            if st.finished { return nil }
            st.cancelled = true
            if !st.started {
                return nil
            }
            if st.processID == nil && !st.launching {
                // Not launched yet on ioQueue; complete immediately and cancel shared deadline timer.
                st.finished = true
                st.deadlineTimer?.cancel()
                st.deadlineTimer = nil
                let c = st.continuation
                st.continuation = nil
                return c
            }
            return nil
        }

        if let immediateCont {
            immediateCont.resume(
                returning: CommandResult(exitCode: -1, stdout: "", stderr: "", timedOut: false, truncated: false, cancelled: true)
            )
            return
        }

        ioQueue.async { [self] in
            abortExecution(timedOut: false, cancelled: true)
        }
    }

    private func handleDeadlineExpired() {
        let outcome = state.withLock { st -> (pid: pid_t?, immediateCont: CheckedContinuation<CommandResult, Never>?) in
            guard !st.finished else { return (nil, nil) }
            st.timedOut = true
            if st.processID == nil && !st.launching {
                // Still queued on ioQueue or before spawn: complete caller immediately.
                st.finished = true
                st.deadlineTimer?.cancel()
                st.deadlineTimer = nil
                let c = st.continuation
                st.continuation = nil
                return (nil, c)
            }
            return (st.processID, nil)
        }

        if let immediateCont = outcome.immediateCont {
            immediateCont.resume(
                returning: CommandResult(exitCode: -1, stdout: "", stderr: "", timedOut: true, truncated: false, cancelled: false)
            )
            return
        }

        if let pid = outcome.pid {
            terminateProcess(pid)
        }
        ioQueue.async { [self] in
            finishIfReady(force: true)
        }
    }

    private func launchOnIOQueue() {
        let alreadyDone = state.withLock { $0.finished || $0.cancelled || $0.timedOut }
        if alreadyDone {
            finishIfReady(force: true)
            return
        }
        if let deadline, deadline.isExpired() {
            abortExecution(timedOut: true, cancelled: false)
            return
        }

        let stdoutPipe = Pipe()
        let stderrPipe: Pipe? = captureStderr ? Pipe() : nil
        let shouldLaunch = state.withLock { st -> Bool in
            guard !st.finished && !st.cancelled && !st.timedOut else { return false }
            st.launching = true
            return true
        }
        guard shouldLaunch else {
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe?.fileHandleForReading.close()
            try? stderrPipe?.fileHandleForWriting.close()
            finishIfReady(force: true)
            return
        }
        guard let childPID = spawnChildProcess(stdoutPipe: stdoutPipe, stderrPipe: stderrPipe) else {
            return
        }

        // Parent must close all child-side descriptors so EOF is observable.
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe?.fileHandleForWriting.close()
        let outSource = makeReadSource(pipe: stdoutPipe, isStdout: true)
        let errSource = stderrPipe.map { makeReadSource(pipe: $0, isStdout: false) }

        let abortedDuringLaunch = state.withLock { st -> Bool in
            st.launching = false
            st.processID = childPID
            guard !st.finished && !st.cancelled && !st.timedOut else { return true }
            st.stdoutPipe = stdoutPipe
            st.stderrPipe = stderrPipe
            st.stdoutSource = outSource
            st.stderrSource = errSource
            st.stderrDone = errSource == nil
            return false
        }

        // Always reap the direct child via non-blocking kqueue exit monitoring.
        installExitReaper(childPID: childPID)

        if abortedDuringLaunch {
            outSource.cancel()
            outSource.resume()
            errSource?.cancel()
            errSource?.resume()
            terminateProcess(childPID)
            finishIfReady(force: true)
            return
        }
        outSource.resume()
        errSource?.resume()
    }

    private func spawnChildProcess(stdoutPipe: Pipe, stderrPipe: Pipe?) -> pid_t? {
        let nullFD = open("/dev/null", O_RDWR)
        guard nullFD >= 0 else {
            completeSpawnFailure("Unable to open /dev/null: \(String(cString: strerror(errno)))")
            return nil
        }
        defer { close(nullFD) }

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        var spawnError = posix_spawn_file_actions_init(&actions)
        guard spawnError == 0 else {
            completeSpawnFailure("posix_spawn_file_actions_init: \(String(cString: strerror(spawnError)))")
            return nil
        }
        defer { posix_spawn_file_actions_destroy(&actions) }

        spawnError = posix_spawnattr_init(&attributes)
        guard spawnError == 0 else {
            completeSpawnFailure("posix_spawnattr_init: \(String(cString: strerror(spawnError)))")
            return nil
        }
        defer { posix_spawnattr_destroy(&attributes) }

        spawnError = configureSpawn(
            actions: &actions,
            attributes: &attributes,
            nullFD: nullFD,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe
        )
        guard spawnError == 0 else {
            completeSpawnFailure("Unable to configure child process: \(String(cString: strerror(spawnError)))")
            return nil
        }

        guard var argv = makeNullTerminatedCStringArray([executable] + arguments) else {
            completeSpawnFailure("Unable to allocate child arguments")
            return nil
        }
        defer { freeCStringArray(argv) }

        let envStrings = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        guard var envp = makeNullTerminatedCStringArray(envStrings) else {
            completeSpawnFailure("Unable to allocate child environment")
            return nil
        }
        defer { freeCStringArray(envp) }

        var pid: pid_t = 0
        let executablePath = URL(fileURLWithPath: executable).path
        let launchResult = executablePath.withCString { pathPtr in
            argv.withUnsafeMutableBufferPointer { argvBuf in
                envp.withUnsafeMutableBufferPointer { envpBuf in
                    posix_spawn(&pid, pathPtr, &actions, &attributes, argvBuf.baseAddress, envpBuf.baseAddress)
                }
            }
        }
        guard launchResult == 0 else {
            completeSpawnFailure(String(cString: strerror(launchResult)))
            return nil
        }
        return pid
    }

    private func configureSpawn(
        actions: inout posix_spawn_file_actions_t?,
        attributes: inout posix_spawnattr_t?,
        nullFD: Int32,
        stdoutPipe: Pipe,
        stderrPipe: Pipe?
    ) -> Int32 {
        let outRead = stdoutPipe.fileHandleForReading.fileDescriptor
        let outWrite = stdoutPipe.fileHandleForWriting.fileDescriptor
        let errRead = stderrPipe?.fileHandleForReading.fileDescriptor
        let errWrite = stderrPipe?.fileHandleForWriting.fileDescriptor

        var spawnError: Int32 = 0
        func record(_ result: Int32) {
            if spawnError == 0 && result != 0 {
                spawnError = result
            }
        }

        record(posix_spawn_file_actions_adddup2(&actions, nullFD, STDIN_FILENO))
        record(posix_spawn_file_actions_adddup2(&actions, outWrite, STDOUT_FILENO))
        record(posix_spawn_file_actions_adddup2(&actions, errWrite ?? nullFD, STDERR_FILENO))
        if nullFD > STDERR_FILENO {
            record(posix_spawn_file_actions_addclose(&actions, nullFD))
        }
        for fd in [outRead, outWrite, errRead, errWrite].compactMap({ $0 }) {
            if fd != STDIN_FILENO && fd != STDOUT_FILENO && fd != STDERR_FILENO {
                record(posix_spawn_file_actions_addclose(&actions, fd))
            }
        }
        record(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)))
        record(posix_spawnattr_setpgroup(&attributes, 0))
        return spawnError
    }

    private func makeNullTerminatedCStringArray(_ values: [String]) -> [UnsafeMutablePointer<CChar>?]? {
        var array: [UnsafeMutablePointer<CChar>?] = values.map { strdup($0) }
        guard array.allSatisfy({ $0 != nil }) else {
            freeCStringArray(array)
            return nil
        }
        array.append(nil)
        return array
    }

    private func freeCStringArray(_ array: [UnsafeMutablePointer<CChar>?]) {
        for ptr in array {
            if let ptr {
                free(ptr)
            }
        }
    }

    private func installExitReaper(childPID: pid_t) {
        let reapedFlag = OSAllocatedUnfairLock(initialState: false)
        let source = DispatchSource.makeProcessSource(identifier: childPID, eventMask: .exit, queue: ioQueue)
        let tryReap: @Sendable () -> Int32? = {
            let resultStatus = reapedFlag.withLock { reaped -> Int32? in
                guard !reaped else { return nil }
                var status: Int32 = 0
                var res: pid_t = 0
                repeat {
                    res = waitpid(childPID, &status, WNOHANG)
                } while res < 0 && errno == EINTR
                if res == childPID {
                    reaped = true
                    return status
                }
                if res < 0 && errno == ECHILD {
                    reaped = true
                    return -1
                }
                return nil
            }
            guard let resultStatus else { return nil }
            source.setEventHandler(handler: nil)
            source.cancel()
            return resultStatus
        }

        source.setEventHandler { [weak self] in
            guard let waitStatus = tryReap() else { return }
            self?.handleProcessExit(waitStatus: waitStatus)
        }
        source.resume()
        if let waitStatus = tryReap() {
            handleProcessExit(waitStatus: waitStatus)
        }
    }

    private func completeSpawnFailure(_ message: String) {
        let completion = state.withLock { st -> (CheckedContinuation<CommandResult, Never>?, Bool, Bool) in
            st.launching = false
            guard !st.finished else { return (nil, st.timedOut, st.cancelled) }
            st.finished = true
            st.deadlineTimer?.cancel()
            st.deadlineTimer = nil
            let continuation = st.continuation
            st.continuation = nil
            return (continuation, st.timedOut, st.cancelled)
        }
        completion.0?.resume(returning: CommandResult(
            exitCode: -1,
            stdout: "",
            stderr: message,
            timedOut: completion.1,
            truncated: false,
            cancelled: completion.2
        ))
    }

    private func makeReadSource(pipe: Pipe, isStdout: Bool) -> DispatchSourceRead {
        let fd = pipe.fileHandleForReading.fileDescriptor
        let currentFlags = fcntl(fd, F_GETFL, 0)
        if currentFlags >= 0 {
            _ = fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.drainNonBlocking(fd: fd, isStdout: isStdout, source: source)
        }
        return source
    }

    private func drainNonBlocking(fd: Int32, isStdout: Bool, source: DispatchSourceRead) {
        var reachedEOF = false
        var exceededHardLimit = false
        let hardDiscardLimit = CommandRunner.hardDiscardByteLimit(for: maxOutputBytes)

        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 16_384) { buffer in
            guard let baseAddress = buffer.baseAddress else {
                reachedEOF = true
                return
            }
            nonisolated(unsafe) let readPtr = baseAddress

            while true {
                let n = Darwin.read(fd, readPtr, buffer.count)
                if n > 0 {
                    let shouldAbort = state.withLock { st -> Bool in
                        guard !st.finished else { return false }
                        if isStdout {
                            let remaining = max(0, maxOutputBytes - st.stdoutData.count)
                            if remaining > 0 {
                                let take = min(n, remaining)
                                st.stdoutData.append(readPtr, count: take)
                                if take < n {
                                    st.truncated = true
                                    st.stdoutDiscardedBytes += (n - take)
                                }
                            } else {
                                st.truncated = true
                                st.stdoutDiscardedBytes += n
                            }
                            return st.stdoutDiscardedBytes >= hardDiscardLimit
                        } else {
                            let remaining = max(0, maxOutputBytes - st.stderrData.count)
                            if remaining > 0 {
                                let take = min(n, remaining)
                                st.stderrData.append(readPtr, count: take)
                                if take < n {
                                    st.truncated = true
                                    st.stderrDiscardedBytes += (n - take)
                                }
                            } else {
                                st.truncated = true
                                st.stderrDiscardedBytes += n
                            }
                            return st.stderrDiscardedBytes >= hardDiscardLimit
                        }
                    }
                    if shouldAbort {
                        exceededHardLimit = true
                        break
                    }
                } else if n == 0 {
                    reachedEOF = true
                    break
                } else {
                    let err = errno
                    if err == EAGAIN || err == EWOULDBLOCK {
                        break
                    }
                    if err == EINTR {
                        continue
                    }
                    reachedEOF = true
                    break
                }
            }
        }

        if exceededHardLimit {
            // Child is flooding far beyond cap: terminate process and complete cleanly with truncated output.
            source.cancel()
            let pid = state.withLock { st -> pid_t? in
                if isStdout {
                    st.stdoutDone = true
                    st.stdoutSource = nil
                } else {
                    st.stderrDone = true
                    st.stderrSource = nil
                }
                return st.processID
            }
            if let pid {
                terminateProcess(pid)
            }
            finishIfReady(force: true)
            return
        }

        if reachedEOF {
            source.cancel()
            state.withLock { st in
                if isStdout {
                    st.stdoutDone = true
                    st.stdoutSource = nil
                } else {
                    st.stderrDone = true
                    st.stderrSource = nil
                }
            }
            finishIfReady(force: false)
        }
    }

    private func handleProcessExit(waitStatus: Int32) {
        let needsGraceTimer = state.withLock { st -> Bool in
            st.processExited = true
            if waitStatus >= 0 {
                st.terminationStatus = (waitStatus & 0x7f) == 0
                    ? ((waitStatus >> 8) & 0xff)
                    : (waitStatus & 0x7f)
            }
            return !st.finished && !(st.stdoutDone && st.stderrDone)
        }

        let terminationPending = state.withLock { $0.terminationPending }
        if terminationPending {
            finishIfReady(force: true)
            return
        }
        if !needsGraceTimer {
            finishIfReady(force: false)
            return
        }

        // Guard against grandchild processes inheriting stdout/stderr FDs and keeping pipes open after child exit.
        let grace = DispatchSource.makeTimerSource(queue: ioQueue)
        grace.schedule(deadline: .now() + .milliseconds(250))
        grace.setEventHandler { [weak self] in
            self?.finishIfReady(force: true)
        }
        let armed = state.withLock { st -> Bool in
            guard !st.finished else { return false }
            st.drainGraceTimer?.cancel()
            st.drainGraceTimer = grace
            return true
        }
        if armed {
            grace.resume()
        } else {
            grace.cancel()
        }
    }

    private func abortExecution(timedOut: Bool, cancelled: Bool) {
        let pidToKill = state.withLock { st -> pid_t? in
            if st.finished { return nil }
            if timedOut { st.timedOut = true }
            if cancelled { st.cancelled = true }
            return st.processID
        }

        if let pidToKill {
            terminateProcess(pidToKill)
        }
        finishIfReady(force: true)
    }

    private func terminateProcess(_ pid: pid_t) {
        guard pid > 0 else { return }
        let shouldStartTermination = state.withLock { st -> Bool in
            guard !st.finished, !st.processExited, st.processID == pid, !st.terminationPending else {
                return false
            }
            st.terminationPending = true
            st.terminationGraceElapsed = false
            return true
        }
        guard shouldStartTermination else { return }
        _ = kill(-pid, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            let stillPending = self.state.withLock { st -> Bool in
                !st.finished && st.terminationPending && st.processID == pid
            }
            if stillPending {
                _ = kill(-pid, SIGKILL)
            }
            self.ioQueue.async {
                self.state.withLock { $0.terminationGraceElapsed = true }
                self.finishIfReady(force: true)
            }
        }
    }

    private func finishIfReady(force: Bool) {
        let completion: (CheckedContinuation<CommandResult, Never>, CommandResult)? = state.withLock { st in
            guard !st.finished else { return nil }
            if !force && !(st.processExited && st.stdoutDone && st.stderrDone) {
                return nil
            }
            if st.terminationPending && (!st.processExited || !st.terminationGraceElapsed) {
                return nil
            }
            st.finished = true
            st.deadlineTimer?.cancel()
            st.deadlineTimer = nil
            st.drainGraceTimer?.cancel()
            st.drainGraceTimer = nil
            st.stdoutSource?.cancel()
            st.stdoutSource = nil
            st.stderrSource?.cancel()
            st.stderrSource = nil

            let exitCode = st.processExited ? st.terminationStatus : -1

            let result = CommandResult(
                exitCode: exitCode,
                stdout: String(decoding: st.stdoutData, as: UTF8.self),
                stderr: String(decoding: st.stderrData, as: UTF8.self),
                timedOut: st.timedOut,
                truncated: st.truncated,
                cancelled: st.cancelled
            )

            st.stdoutPipe = nil
            st.stderrPipe = nil
            st.processID = nil

            guard let cont = st.continuation else { return nil }
            st.continuation = nil
            return (cont, result)
        }

        if let (cont, result) = completion {
            cont.resume(returning: result)
        }
    }
}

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

/// Runs external system tools with a minimal environment, non-blocking pipe draining, output caps,
/// task cancellation propagation, and an end-to-end deadline covering process lifetime and pipe drainage.
public enum CommandRunner {
    private static let inheritedEnvironmentKeys: Set<String> = ["PATH", "LC_ALL", "LANG", "HOME", "TMPDIR", "USER"]

    static func sanitizedEnvironment(
        from inherited: [String: String],
        adding additions: [String: String] = [:]
    ) -> [String: String] {
        var environment = inherited.filter { inheritedEnvironmentKeys.contains($0.key) }
        if environment["PATH"] == nil {
            environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        }
        environment.merge(additions) { _, addition in addition }
        return environment
    }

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
        environment: [String: String] = [:],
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
            environment: sanitizedEnvironment(from: ProcessInfo.processInfo.environment, adding: environment),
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

private struct BoundedOutputBuffer {
    var data = Data()
    var discardedBytes = 0
    var done = false

    mutating func append(bytes: UnsafePointer<UInt8>, count: Int, maxBytes: Int, hardDiscardLimit: Int) -> Bool {
        let taken = min(count, max(0, maxBytes - data.count))
        if taken > 0 {
            data.append(bytes, count: taken)
        }
        discardedBytes += count - taken
        return discardedBytes >= hardDiscardLimit
    }

    mutating func markEOF() {
        done = true
    }
}

/// Safety: OSAllocatedUnfairLock<State> protects all mutable execution state, including global deadline callbacks.
/// Pipe reads, DispatchSource delivery, spawn and reaper callbacks share the serial ioQueue. Temporary read pointers
/// never escape their allocation or the synchronous withLockUnchecked closure, so draining needs no pointer boxing.
private final class ProcessExecution: @unchecked Sendable {
    private typealias Completion = (continuation: CheckedContinuation<CommandResult, Never>, result: CommandResult)

    private struct State {
        var continuation: CheckedContinuation<CommandResult, Never>?
        var started = false
        var launching = false
        var finished = false
        var processExited = false
        var stdout = BoundedOutputBuffer()
        var stderr = BoundedOutputBuffer()
        var timedOut = false
        var cancelled = false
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

        mutating func markEOF(isStdout: Bool) {
            if isStdout {
                stdout.markEOF()
                stdoutSource = nil
            } else {
                stderr.markEOF()
                stderrSource = nil
            }
        }

        mutating func finish(errorMessage: String? = nil) -> Completion? {
            guard !finished, let continuation else { return nil }
            finished = true
            self.continuation = nil
            deadlineTimer?.cancel()
            deadlineTimer = nil
            drainGraceTimer?.cancel()
            drainGraceTimer = nil
            stdoutSource?.cancel()
            stdoutSource = nil
            stderrSource?.cancel()
            stderrSource = nil
            let result = CommandResult(
                exitCode: processExited ? terminationStatus : -1,
                stdout: String(decoding: stdout.data, as: UTF8.self),
                stderr: errorMessage ?? String(decoding: stderr.data, as: UTF8.self),
                timedOut: timedOut,
                truncated: stdout.discardedBytes > 0 || stderr.discardedBytes > 0,
                cancelled: cancelled
            )
            stdoutPipe = nil
            stderrPipe = nil
            processID = nil
            return (continuation, result)
        }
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
    private let environment: [String: String]
    private let qos: DispatchQoS.QoSClass
    private let ioQueue: DispatchQueue
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        executable: String,
        arguments: [String],
        deadline: MonotonicDeadline?,
        captureStderr: Bool,
        maxOutputBytes: Int,
        environment: [String: String],
        qos: DispatchQoS.QoSClass
    ) {
        self.executable = executable
        self.arguments = arguments
        self.deadline = deadline
        self.captureStderr = captureStderr
        self.maxOutputBytes = maxOutputBytes
        self.environment = environment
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

        let immediate = state.withLock { st -> Completion? in
            st.continuation = continuation
            st.started = true
            if st.cancelled {
                return st.finish()
            }
            if let deadline, deadline.isExpired() {
                st.timedOut = true
                return st.finish()
            }
            st.deadlineTimer = timer
            return nil
        }

        if let immediate {
            timer?.cancel()
            timer?.resume()
            immediate.continuation.resume(returning: immediate.result)
            return
        }
        timer?.resume()

        ioQueue.async { [self] in
            launchOnIOQueue()
        }
    }

    func cancelFromTask() {
        enum CancelDisposition {
            case noop
            case complete(Completion)
            case abortOnIOQueue
        }

        let disposition = state.withLock { st -> CancelDisposition in
            if st.finished { return .noop }
            st.cancelled = true
            if !st.started {
                // `start(continuation:)` has not entered the lock yet; it will observe `st.cancelled` and finish immediately.
                return .noop
            }
            if st.processID == nil && !st.launching, let completion = st.finish() {
                // Not launched yet on ioQueue; complete immediately and cancel shared deadline timer.
                return .complete(completion)
            }
            return .abortOnIOQueue
        }

        switch disposition {
        case .noop:
            return
        case .complete(let immediate):
            immediate.continuation.resume(returning: immediate.result)
        case .abortOnIOQueue:
            ioQueue.async { [self] in
                abortExecution(timedOut: false, cancelled: true)
            }
        }
    }

    private func handleDeadlineExpired() {
        let outcome = state.withLock { st -> (pid: pid_t?, immediate: Completion?) in
            guard !st.finished else { return (nil, nil) }
            st.timedOut = true
            if st.processID == nil && !st.launching {
                // Still queued on ioQueue or before spawn: complete caller immediately.
                return (nil, st.finish())
            }
            return (st.processID, nil)
        }

        if let immediate = outcome.immediate {
            immediate.continuation.resume(returning: immediate.result)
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
            if errSource == nil { st.stderr.markEOF() }
            return false
        }

        let exitSource = DispatchSource.makeProcessSource(identifier: childPID, eventMask: .exit, queue: ioQueue)
        ChildExitReaper.watch(childPID, on: ioQueue, exitSource: exitSource) { [weak self] status in
            self?.handleProcessExit(waitStatus: status)
        }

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

        let envStrings = environment.map { "\($0.key)=\($0.value)" }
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

    private func completeSpawnFailure(_ message: String) {
        let completion = state.withLock { st in
            st.launching = false
            return st.finish(errorMessage: message)
        }
        if let completion {
            completion.continuation.resume(returning: completion.result)
        }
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
            while true {
                let n = Darwin.read(fd, baseAddress, buffer.count)
                if n > 0 {
                    let shouldAbort = state.withLockUnchecked { st -> Bool in
                        guard !st.finished else { return false }
                        if isStdout {
                            return st.stdout.append(bytes: baseAddress, count: n, maxBytes: maxOutputBytes, hardDiscardLimit: hardDiscardLimit)
                        } else {
                            return st.stderr.append(bytes: baseAddress, count: n, maxBytes: maxOutputBytes, hardDiscardLimit: hardDiscardLimit)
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

        if reachedEOF || exceededHardLimit {
            source.cancel()
            let pid = state.withLock { st in
                st.markEOF(isStdout: isStdout)
                return st.processID
            }
            if exceededHardLimit, let pid { terminateProcess(pid) }
            finishIfReady(force: exceededHardLimit)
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
            return !st.finished && !(st.stdout.done && st.stderr.done)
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
                let exited = self.state.withLock { st in
                    st.terminationGraceElapsed = true
                    return st.processExited
                }
                if exited {
                    self.finishIfReady(force: true)
                } else {
                    // Bound the caller's wait even if the kernel delays exit after SIGKILL.
                    // The independent reaper retains ownership of waitpid until the child exits.
                    self.ioQueue.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
                        self?.finishIfReady(force: true, reapWaitExpired: true)
                    }
                }
            }
        }
    }

    private func finishIfReady(force: Bool, reapWaitExpired: Bool = false) {
        let completion = state.withLock { st -> Completion? in
            guard !st.finished else { return nil }
            if !force && !(st.processExited && st.stdout.done && st.stderr.done) {
                return nil
            }
            if st.terminationPending && !reapWaitExpired && (!st.processExited || !st.terminationGraceElapsed) {
                return nil
            }
            return st.finish()
        }

        if let (cont, result) = completion {
            cont.resume(returning: result)
        }
    }
}

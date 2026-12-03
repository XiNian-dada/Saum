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
        var process: Process?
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
        // Arm a single shared monotonic deadline timer immediately at submission time (covering queue wait, spawn, runtime, and drain)
        // on a concurrent global queue so a blocked `process.run()` or busy `ioQueue` cannot delay expiration.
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
            if st.process == nil {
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
        let outcome = state.withLock { st -> (proc: Process?, immediateCont: CheckedContinuation<CommandResult, Never>?) in
            guard !st.finished else { return (nil, nil) }
            st.timedOut = true
            if st.process == nil {
                // Still queued on ioQueue or blocked inside `process.run()`: complete caller immediately.
                st.finished = true
                st.deadlineTimer?.cancel()
                st.deadlineTimer = nil
                let c = st.continuation
                st.continuation = nil
                return (nil, c)
            }
            return (st.process, nil)
        }

        if let immediateCont = outcome.immediateCont {
            immediateCont.resume(
                returning: CommandResult(exitCode: -1, stdout: "", stderr: "", timedOut: true, truncated: false, cancelled: false)
            )
            return
        }

        if let proc = outcome.proc {
            terminateProcess(proc)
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

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe: Pipe? = captureStderr ? Pipe() : nil
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe ?? FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.ioQueue.async {
                self.handleProcessExit()
            }
        }

        do {
            try process.run()
        } catch {
            let cont = state.withLock { st -> CheckedContinuation<CommandResult, Never>? in
                guard !st.finished else { return nil }
                st.finished = true
                st.deadlineTimer?.cancel()
                st.deadlineTimer = nil
                let c = st.continuation
                st.continuation = nil
                return c
            }
            cont?.resume(
                returning: CommandResult(
                    exitCode: -1,
                    stdout: "",
                    stderr: error.localizedDescription,
                    timedOut: false,
                    truncated: false,
                    cancelled: false
                )
            )
            return
        }

        // Parent closes write ends so EOF arrives promptly once child (and any inheriting descendants) exit.
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe?.fileHandleForWriting.close()

        let outSource = makeReadSource(pipe: stdoutPipe, isStdout: true)
        let errSource = stderrPipe.map { makeReadSource(pipe: $0, isStdout: false) }

        let abortedDuringLaunch = state.withLock { st -> Bool in
            if st.finished || st.cancelled || st.timedOut {
                st.process = process
                return true
            }
            st.process = process
            st.stdoutPipe = stdoutPipe
            st.stderrPipe = stderrPipe
            st.stdoutSource = outSource
            st.stderrSource = errSource
            st.stderrDone = (errSource == nil)
            return false
        }

        if abortedDuringLaunch {
            outSource.cancel()
            outSource.resume()
            errSource?.cancel()
            errSource?.resume()
            terminateProcess(process)
            finishIfReady(force: true)
            return
        }

        outSource.resume()
        errSource?.resume()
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
        let hardDiscardLimit = max(maxOutputBytes * 4, 16 * 1024 * 1024)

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
            let proc = state.withLock { st -> Process? in
                if isStdout { st.stdoutDone = true; st.stdoutSource = nil } else { st.stderrDone = true; st.stderrSource = nil }
                return st.process
            }
            if let proc {
                terminateProcess(proc)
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

    private func handleProcessExit() {
        let needsGraceTimer = state.withLock { st -> Bool in
            st.processExited = true
            return !st.finished && !(st.stdoutDone && st.stderrDone)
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
        let procToKill = state.withLock { st -> Process? in
            if st.finished { return nil }
            if timedOut { st.timedOut = true }
            if cancelled { st.cancelled = true }
            return st.process
        }

        if let procToKill {
            terminateProcess(procToKill)
        }
        finishIfReady(force: true)
    }

    private func terminateProcess(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        if pid > 0 {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) {
                if process.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
    }

    private func finishIfReady(force: Bool) {
        let completion: (CheckedContinuation<CommandResult, Never>, CommandResult)? = state.withLock { st in
            guard !st.finished else { return nil }
            if !force && !(st.processExited && st.stdoutDone && st.stderrDone) {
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

            let exitCode: Int32
            if let proc = st.process, !proc.isRunning {
                exitCode = proc.terminationStatus
            } else {
                exitCode = -1
            }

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
            st.process = nil

            guard let cont = st.continuation else { return nil }
            st.continuation = nil
            return (cont, result)
        }

        if let (cont, result) = completion {
            cont.resume(returning: result)
        }
    }
}

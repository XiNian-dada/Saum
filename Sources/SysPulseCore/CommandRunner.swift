import Darwin
import Foundation

/// Output captured from a child command invocation.
public struct CommandResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool

    public init(exitCode: Int32, stdout: String, stderr: String, timedOut: Bool) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

private struct UncheckedSendableBox<T>: @unchecked Sendable {
    let value: T
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func set(_ data: Data) {
        lock.lock()
        storage = data
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func setTrue() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}

/// Runs external system tools safely with concurrent pipe draining and bounded timeouts.
public enum CommandRunner {
    public static func run(
        executable: String,
        arguments: [String] = [],
        timeout: TimeInterval = 5.0,
        captureStderr: Bool = true
    ) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = runSynchronously(
                    executable: executable,
                    arguments: arguments,
                    timeout: timeout,
                    captureStderr: captureStderr
                )
                continuation.resume(returning: result)
            }
        }
    }

    private static func runSynchronously(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        captureStderr: Bool
    ) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe: Pipe? = captureStderr ? Pipe() : nil
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe ?? FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return CommandResult(
                exitCode: -1,
                stdout: "",
                stderr: error.localizedDescription,
                timedOut: false
            )
        }

        let stdoutBox = DataBox()
        let stderrBox = DataBox()
        let timedOutBox = FlagBox()
        let ioGroup = DispatchGroup()

        let outHandle = UncheckedSendableBox(value: stdoutPipe.fileHandleForReading)
        let processBox = UncheckedSendableBox(value: process)

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = (try? outHandle.value.readToEnd()) ?? Data()
            stdoutBox.set(data)
            ioGroup.leave()
        }

        if let stderrPipe {
            let errHandle = UncheckedSendableBox(value: stderrPipe.fileHandleForReading)
            ioGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let data = (try? errHandle.value.readToEnd()) ?? Data()
                stderrBox.set(data)
                ioGroup.leave()
            }
        }

        let timeoutWork = DispatchWorkItem {
            if processBox.value.isRunning {
                timedOutBox.setTrue()
                let pid = processBox.value.processIdentifier
                processBox.value.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
                    if processBox.value.isRunning && pid > 0 {
                        kill(pid, SIGKILL)
                    }
                }
            }
        }

        if timeout > 0 {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
        }

        process.waitUntilExit()
        timeoutWork.cancel()
        ioGroup.wait()

        let stdout = String(decoding: stdoutBox.get(), as: UTF8.self)
        let stderr = String(decoding: stderrBox.get(), as: UTF8.self)

        return CommandResult(
            exitCode: process.terminationStatus,
            stdout: stdout,
            stderr: stderr,
            timedOut: timedOutBox.get()
        )
    }
}

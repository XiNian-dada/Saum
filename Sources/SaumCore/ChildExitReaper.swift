import Darwin
import Dispatch

enum ChildExitReaper {
    /// Run on the same serial queue as both sources so only one callback can consume the status.
    static func watch(
        _ pid: pid_t,
        on queue: DispatchQueue,
        exitSource: DispatchSourceProcess?,
        completion: @escaping @Sendable (Int32) -> Void
    ) {
        dispatchPrecondition(condition: .onQueue(queue))
        // NOTE_EXIT can arrive before waitpid has a status, or be missed during registration.
        // Keep a fallback alive independently of the caller until the child is accounted for.
        let retry = DispatchSource.makeTimerSource(queue: queue)
        let reap: @Sendable () -> Void = {
            guard !retry.isCancelled else { return }
            var status: Int32 = 0
            var result: pid_t
            repeat {
                result = waitpid(pid, &status, WNOHANG)
            } while result < 0 && errno == EINTR
            guard result == pid || (result < 0 && errno == ECHILD) else { return }
            retry.cancel()
            exitSource?.cancel()
            completion(result == pid ? status : -1)
        }

        retry.schedule(deadline: .now() + .milliseconds(250), repeating: .seconds(1), leeway: .milliseconds(50))
        retry.setEventHandler(handler: reap)
        exitSource?.setEventHandler(handler: reap)
        retry.activate()
        exitSource?.activate()
        reap()
    }
}

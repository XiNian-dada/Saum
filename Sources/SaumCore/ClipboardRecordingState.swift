import Foundation

public struct ClipboardRecordingState: Sendable {
    public enum Pause: Equatable, Sendable {
        case until(Date)
        case untilUnlock
    }

    public enum Event: Sendable {
        case pause(Pause), resume, sleep, wake, lock, unlock
    }

    public private(set) var manualPause: Pause?
    private var sleeping = false
    private var locked = false

    public init() {}

    public var canRecord: Bool { !sleeping && !locked && manualPause == nil }

    public mutating func handle(_ event: Event, now: Date = .now) {
        switch event {
        case .pause(let pause): manualPause = pause
        case .resume: manualPause = nil
        case .sleep: sleeping = true
        case .wake: sleeping = false
        case .lock: locked = true
        case .unlock:
            locked = false
            if manualPause == .untilUnlock { manualPause = nil }
        }
        if case .until(let deadline) = manualPause, deadline <= now { manualPause = nil }
    }
}

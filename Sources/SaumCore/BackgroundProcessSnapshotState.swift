import Foundation

/// Explicit lifecycle for the background process sample used by anomaly analysis.
public enum BackgroundProcessSnapshotState: Sendable {
    case unsampled
    case sampled([ProcessEntry], Date)
    case failed(Date)
}

/// Selects the process list for telemetry without treating an empty successful sample as "not sampled".
public func selectTelemetryProcesses(
    snapshot: BackgroundProcessSnapshotState,
    topProcesses: [ProcessEntry]
) -> [ProcessEntry] {
    if case .sampled(let processes, _) = snapshot {
        return processes
    }
    return topProcesses
}

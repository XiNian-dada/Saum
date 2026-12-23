/// One circuit branch. A missing duration means its track remains visible without a moving pulse.
package struct PowerFlowPulse: Sendable, Equatable {
    package static let period = 38.0 // 14-point dash followed by a 24-point gap.
    package let duration: Double?

    package init(watts: Double?) {
        guard let watts, watts.isFinite, watts >= 0.5 else {
            duration = nil
            return
        }
        let raw = max(0.60, 1.35 - watts * 0.015)
        duration = (raw / 0.15).rounded() * 0.15
    }

    /// Keep replacement animations bounded even after many speed changes.
    package static func startingPhase(presentation: Double?) -> Double {
        guard let presentation, presentation.isFinite else { return period }
        let phase = presentation.truncatingRemainder(dividingBy: period)
        return phase > 0 ? phase : phase + period
    }
}

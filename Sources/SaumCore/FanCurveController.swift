import Foundation

/// Pure SoC temperature-to-fan-speed curve evaluator with cool-down hysteresis.
public enum FanCurveController {
    public static let coolDownHysteresisC: Double = 5.0

    public static func recoveryTempC(startTempC: Double) -> Double {
        startTempC - coolDownHysteresisC
    }

    public enum Decision: Sendable, Equatable {
        case keepCurrent
        case restoreAuto
        case setPercent(Double)
    }

    public static func shouldRestoreAfterTemperatureFailure(
        fanAutoCurveEnabled: Bool,
        isCurrentlyManual: Bool
    ) -> Bool {
        fanAutoCurveEnabled && isCurrentlyManual
    }

    public static func rpmForPercent(_ pct: Double, min: Double, max: Double) -> Double {
        let clampedPct = Swift.min(100, Swift.max(0, pct)) / 100.0
        return SMCClient.clampRPM(min + (max - min) * clampedPct, min: min, max: max)
    }

    public static func targets(for fans: [FanInfo], percent: Double) -> [(fanIndex: Int, rpm: Double)] {
        fans.map { fan in
            (fan.index, rpmForPercent(percent, min: fan.minRPM, max: fan.maxRPM))
        }
    }

    public static func evaluate(
        tempC: Double,
        startTempC: Double,
        highTempC: Double,
        highPercent: Double,
        isCurrentlyManual: Bool,
        lastAppliedPercent: Double?
    ) -> Decision {
        let clampedHigh = min(100.0, max(25.0, highPercent))
        let coolCutoff = recoveryTempC(startTempC: startTempC)

        if tempC < startTempC {
            if isCurrentlyManual && tempC <= coolCutoff {
                return .restoreAuto
            }
            return .keepCurrent
        }

        let effectiveHighTempC = max(startTempC + 5.0, highTempC)
        let t = min(1.0, max(0.0, (tempC - startTempC) / (effectiveHighTempC - startTempC)))

        let targetPercent = min(100.0, max(25.0, 25.0 + (clampedHigh - 25.0) * t))
        if !isCurrentlyManual {
            return .setPercent(targetPercent)
        }
        if let last = lastAppliedPercent, abs(targetPercent - last) < 5.0 {
            return .keepCurrent
        }
        return .setPercent(targetPercent)
    }
}

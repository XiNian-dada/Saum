import Foundation

/// Pure SoC temperature-to-fan-speed curve evaluator with cool-down hysteresis.
public enum FanCurveController {
    public static let coolDownHysteresisC: Double = 5.0

    public struct Parameters: Sendable, Equatable {
        public let startTempC: Double
        public let highTempC: Double
        public let highPercent: Double

        public init(startTempC: Double, highTempC: Double, highPercent: Double) {
            self.startTempC = startTempC
            self.highTempC = highTempC
            self.highPercent = highPercent
        }
    }

    public static func normalizedParameters(
        startTempC: Double,
        highTempC: Double,
        highPercent: Double
    ) -> Parameters {
        let start = startTempC.isFinite ? min(85, max(50, startTempC)) : 65
        let minimumHigh = max(60, start + 5)
        let rawHigh = highTempC.isFinite ? highTempC : 82
        let high = min(100, max(minimumHigh, rawHigh))
        let percent = highPercent.isFinite ? min(100, max(35, highPercent)) : 80
        return Parameters(startTempC: start, highTempC: high, highPercent: percent)
    }

    public static func recoveryTempC(startTempC: Double) -> Double {
        let parameters = normalizedParameters(startTempC: startTempC, highTempC: 82, highPercent: 80)
        return parameters.startTempC - coolDownHysteresisC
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
        let parameters = normalizedParameters(
            startTempC: startTempC,
            highTempC: highTempC,
            highPercent: highPercent
        )
        let coolCutoff = parameters.startTempC - coolDownHysteresisC

        if tempC < parameters.startTempC {
            if isCurrentlyManual && tempC <= coolCutoff {
                return .restoreAuto
            }
            return .keepCurrent
        }

        let t = min(1.0, max(0.0, (tempC - parameters.startTempC)
            / (parameters.highTempC - parameters.startTempC)))

        let targetPercent = 25.0 + (parameters.highPercent - 25.0) * t
        if !isCurrentlyManual {
            return .setPercent(targetPercent)
        }
        if let last = lastAppliedPercent, abs(targetPercent - last) < 5.0 {
            return .keepCurrent
        }
        return .setPercent(targetPercent)
    }
}

import Foundation

/// Unified SoC / CPU thermal severity tiers shared across the menu bar status item,
/// Overview CPU card, and Fans telemetry header so color states never diverge.
public enum ThermalSeverityTier: Int, CaseIterable, Comparable, Equatable, Hashable, Sendable {
    case normal = 0
    case warning = 1
    case critical = 2

    /// Threshold where the menu bar thermometer switches from `.low` to `.medium`.
    public static let mediumSymbolCelsius: Double = 60
    /// Unified warning (amber/orange) entry threshold across Menu Bar, Overview, and Fans.
    public static let warningCelsius: Double = 75
    /// Threshold where the menu bar thermometer switches from `.medium` to `.high`.
    public static let highSymbolCelsius: Double = 78
    /// Unified critical (red) entry threshold across Menu Bar, Overview, and Fans.
    public static let criticalCelsius: Double = 92
    /// Default downward cooling deadband used by the optional stateful hysteresis evaluator.
    public static let defaultHysteresisCelsius: Double = 2

    public static func < (lhs: ThermalSeverityTier, rhs: ThermalSeverityTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Evaluates the thermal severity tier for a Celsius reading. Non-finite readings degrade safely to `.normal`.
    public static func evaluate(celsius: Double) -> ThermalSeverityTier {
        guard celsius.isFinite else { return .normal }
        if celsius >= criticalCelsius {
            return .critical
        }
        if celsius >= warningCelsius {
            return .warning
        }
        return .normal
    }

    /// Evaluates thermal severity with immediate upward escalation and a downward cooling hysteresis deadband.
    public static func evaluate(
        celsius: Double,
        previous: ThermalSeverityTier?,
        hysteresis: Double = defaultHysteresisCelsius
    ) -> ThermalSeverityTier {
        guard celsius.isFinite else { return .normal }
        guard let previous else { return evaluate(celsius: celsius) }

        let band = hysteresis.isFinite ? max(0, hysteresis) : 0
        let criticalExit = max(warningCelsius, criticalCelsius - band)
        let warningExit = warningCelsius - band

        switch previous {
        case .normal:
            return evaluate(celsius: celsius)
        case .warning:
            if celsius >= criticalCelsius {
                return .critical
            }
            return celsius >= warningExit ? .warning : .normal
        case .critical:
            if celsius >= criticalExit {
                return .critical
            }
            return celsius >= warningExit ? .warning : .normal
        }
    }
}

import Foundation
import SaumCore

/// Architecture: Maps sampled metrics and preferences into the renderer's stable item model.
/// Performance: Formatting and status selection remain pure and do not launch helper processes.
/// Troubleshooting: Compare raw readings, selected icons, and sanitized values when output differs.
enum MenuBarReading {
    enum BatteryState { case onBattery, charging, plugged, paused, discharging }

    static func batterySymbol(percent: Int) -> String {
        switch percent {
        case ..<13: "battery.0percent"
        case 13..<38: "battery.25percent"
        case 38..<63: "battery.50percent"
        case 63..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }

    static func batteryState(
        for bat: BatteryTelemetry,
        isDischargeActive: Bool,
        chargeLimitEnabled: Bool
    ) -> BatteryState {
        if bat.isAdapterInhibitedSMC || isDischargeActive {
            return .discharging
        } else if bat.isCharging {
            return .charging
        } else if !bat.isExternalConnected {
            return .onBattery
        } else if bat.isChargingInhibitedSMC || (chargeLimitEnabled && bat.chargePercent < 99) {
            return .paused
        } else {
            return .plugged
        }
    }

    case gpu(Double)
    case cpu(Double)
    case memory(Double, MemoryPressureLevel)
    case battery(Int, BatteryState)
    case power(Double)
    case temperature(Double)
    case fan(rpm: Double, maximum: Double, manual: Bool)
    case network(rxBytesPerSec: Double, txBytesPerSec: Double)

    var metric: MenuBarMetric {
        switch self {
        case .gpu: .gpu
        case .cpu: .cpu
        case .memory: .memory
        case .battery: .battery
        case .power: .power
        case .temperature: .temp
        case .fan: .fan
        case .network: .network
        }
    }

    static func example(for metric: MenuBarMetric) -> Self {
        switch metric {
        case .gpu: .gpu(36)
        case .cpu: .cpu(42)
        case .memory: .memory(64, .normal)
        case .battery: .battery(78, .onBattery)
        case .power: .power(18)
        case .temp: .temperature(62)
        case .fan: .fan(rpm: 2450, maximum: 5300, manual: false)
        case .network: .network(rxBytesPerSec: 4_404_019, txBytesPerSec: 131_072)
        }
    }

    private static func nonNegative(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return 0 }
        return value
    }

    private static func sanitizedRounded(_ value: Double) -> Double {
        guard value.isFinite, abs(value) >= 0.5 else { return 0 }
        return value
    }

    func item(icon: MenuBarIcon) -> MenuBarRenderer.MetricItem {
        typealias Mark = MenuBarRenderer.MetricMark
        typealias Tone = MenuBarRenderer.StatusTone
        let mark: Mark
        let format: MenuBarRenderer.ValueFormat
        let text: String
        var tone: Tone = .monochrome
        var overlay: String?
        switch self {
        case let .gpu(value):
            let v = Self.nonNegative(value)
            mark = .artwork(icon, fraction: v / 100)
            format = .percent
            text = String(format: "%.0f%%", Self.sanitizedRounded(v))
        case let .cpu(value):
            let v = Self.nonNegative(value)
            mark = icon == .chip ? .meter(.processor, percent: v) : .artwork(icon, fraction: v / 100)
            format = .percent
            text = String(format: "%.0f%%", Self.sanitizedRounded(v))
        case let .memory(value, pressure):
            let v = Self.nonNegative(value)
            mark = icon == .module ? .meter(.memory, percent: v) : .artwork(icon, fraction: v / 100)
            tone = pressure == .critical ? .red : (pressure == .warning ? .orange : .monochrome)
            format = .percent
            text = String(format: "%.0f%%", Self.sanitizedRounded(v))
        case let .battery(percent, state):
            let pct = min(100, max(0, percent))
            var symbol = Self.batterySymbol(percent: pct)
            switch state {
            case .discharging, .onBattery:
                if state == .discharging {
                    overlay = "bolt.slash.circle.fill"
                }
                switch HealthLevel.battery(percent: pct, isCharging: false) {
                case .critical: tone = .red
                case .warning: tone = .orange
                case .healthy: tone = .monochrome
                }
            case .charging:
                tone = .monochrome
                if icon == .battery { symbol = "battery.100percent.bolt" } else { overlay = "bolt.fill" }
            case .paused:
                overlay = "pause.circle.fill"
                tone = .monochrome
            case .plugged: overlay = "powerplug.fill"
            }
            mark = icon == .battery ? .symbol(symbol) : .artwork(icon, fraction: Double(pct) / 100)
            format = .percent
            text = "\(pct)%"
        case let .power(watts):
            let w = Self.nonNegative(watts)
            let symbol = switch icon {
            case .horizontalBolt: "bolt.horizontal"
            case .circledBolt: "bolt.circle"
            default: "bolt"
            }
            mark = .symbol(w >= 20 ? symbol + ".fill" : symbol)
            tone = .monochrome
            format = .watts
            text = String(format: "%.0fW", Self.sanitizedRounded(w))
        case let .temperature(degrees):
            let deg = Self.sanitizedRounded(degrees)
            let tier = ThermalSeverityTier.evaluate(celsius: deg)
            switch icon {
            case .graduated: mark = .artwork(icon, fraction: (deg - 25) / 75)
            case .sun: mark = .symbol(tier >= .warning ? "thermometer.sun.fill" : "thermometer.sun")
            default:
                let high = ThermalSeverityTier.highSymbolCelsius
                let medium = ThermalSeverityTier.mediumSymbolCelsius
                mark = .symbol(deg >= high ? "thermometer.high" : (deg >= medium ? "thermometer.medium" : "thermometer.low"))
            }
            switch tier {
            case .critical: tone = .red
            case .warning: tone = .orange
            case .normal: tone = .monochrome
            }
            format = .degrees
            text = String(format: "%.0f°", deg)
        case let .fan(rpm, maximum, manual):
            let safeRPM = Self.nonNegative(rpm)
            let safeMax = Self.nonNegative(maximum)
            switch icon {
            case .speedRing where safeMax > 0:
                let level = safeRPM > 0 ? max(safeRPM / safeMax, 1 / Double(MenuBarMeterArtwork.steps)) : 0
                mark = .artwork(.speedRing, fraction: level)
            case .blades, .speedRing:
                mark = .artwork(.blades, fraction: safeRPM > 0 ? 1 : 0)
            default:
                mark = .symbol(safeRPM <= 0 ? "fan.slash" : ((manual || safeRPM >= 2600) ? "fan.fill" : "fan"))
            }
            tone = .monochrome
            format = .rpm
            text = String(format: "%.0f", Self.sanitizedRounded(safeRPM))
        case let .network(rx, tx):
            let safeRx = Self.nonNegative(rx)
            let safeTx = Self.nonNegative(tx)
            mark = .symbol(icon == .netSpeed ? "network" : "arrow.up.arrow.down")
            format = .networkRate
            text = "↑\(SaumFormat.compactMenuBarRate(safeTx))\n↓\(SaumFormat.compactMenuBarRate(safeRx))"
        }
        return .init(metric: metric, mark: mark, format: format, overlaySymbol: overlay, symbolTone: tone, text: text)
    }
}

func fanMenuBarItem(
    _ fan: FanInfo,
    manual: Bool,
    icon: MenuBarIcon
) -> MenuBarRenderer.MetricItem? {
    guard fan.actualRPM.isFinite, fan.maxRPM.isFinite else { return nil }
    return MenuBarReading.fan(rpm: fan.actualRPM, maximum: fan.maxRPM, manual: manual).item(icon: icon)
}

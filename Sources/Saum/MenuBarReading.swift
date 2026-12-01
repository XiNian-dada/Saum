import Foundation
import SaumCore

/// A sampled reading carries its operating state regardless of the icon the user picks.
enum MenuBarReading {
    enum BatteryState { case onBattery, charging, plugged, paused, discharging }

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
            mark = .artwork(icon, fraction: value / 100)
            format = .percent
            text = String(format: "%.0f%%", value)
        case let .cpu(value):
            mark = icon == .chip ? .meter(.processor, percent: value) : .artwork(icon, fraction: value / 100)
            format = .percent
            text = String(format: "%.0f%%", value)
        case let .memory(value, pressure):
            mark = icon == .module ? .meter(.memory, percent: value) : .artwork(icon, fraction: value / 100)
            tone = pressure == .critical ? .red : (pressure == .warning ? .orange : .monochrome)
            format = .percent
            text = String(format: "%.0f%%", value)
        case let .battery(percent, state):
            var symbol = switch percent {
            case ..<13: "battery.0percent"
            case 13..<38: "battery.25percent"
            case 38..<63: "battery.50percent"
            case 63..<88: "battery.75percent"
            default: "battery.100percent"
            }
            switch state {
            case .discharging:
                overlay = "bolt.slash.circle.fill"
                tone = .orange
            case .charging:
                tone = .monochrome
                if icon == .battery { symbol = "battery.100percent.bolt" } else { overlay = "bolt.fill" }
            case .paused:
                overlay = "pause.circle.fill"
                tone = .monochrome
            case .plugged: overlay = "powerplug.fill"
            case .onBattery:
                switch HealthLevel.battery(percent: percent, isCharging: false) {
                case .critical: tone = .red
                case .warning: tone = .orange
                case .healthy: tone = .monochrome
                }
            }
            mark = icon == .battery ? .symbol(symbol) : .artwork(icon, fraction: Double(percent) / 100)
            format = .percent
            text = "\(percent)%"
        case let .power(watts):
            let symbol = switch icon {
            case .horizontalBolt: "bolt.horizontal"
            case .circledBolt: "bolt.circle"
            default: "bolt"
            }
            mark = .symbol(watts >= 20 ? symbol + ".fill" : symbol)
            tone = watts >= 45 ? .orange : .monochrome
            format = .watts
            text = String(format: "%.0fW", watts)
        case let .temperature(degrees):
            switch icon {
            case .graduated: mark = .artwork(icon, fraction: (degrees - 25) / 75)
            case .sun: mark = .symbol(degrees >= 75 ? "thermometer.sun.fill" : "thermometer.sun")
            default: mark = .symbol(degrees >= 78 ? "thermometer.high" : (degrees >= 60 ? "thermometer.medium" : "thermometer.low"))
            }
            tone = degrees >= 88 ? .red : (degrees >= 75 ? .orange : .monochrome)
            format = .degrees
            text = String(format: "%.0f°", degrees)
        case let .fan(rpm, maximum, manual):
            switch icon {
            case .speedRing where maximum > 0:
                let level = rpm > 0 ? max(rpm / maximum, 1 / Double(MenuBarMeterArtwork.steps)) : 0
                mark = .artwork(.speedRing, fraction: level)
            case .blades, .speedRing:
                mark = .artwork(.blades, fraction: rpm > 0 ? 1 : 0)
            default:
                mark = .symbol(rpm <= 0 ? "fan.slash" : ((manual || rpm >= 2600) ? "fan.fill" : "fan"))
            }
            tone = manual ? .orange : .monochrome
            format = .rpm
            text = String(format: "%.0f", rpm)
        case let .network(rx, tx):
            mark = .symbol(icon == .netSpeed ? "network" : "arrow.up.arrow.down")
            format = .networkRate
            text = "↑\(SaumFormat.compactMenuBarRate(tx))\n↓\(SaumFormat.compactMenuBarRate(rx))"
        }
        return .init(metric: metric, mark: mark, format: format, overlaySymbol: overlay, symbolTone: tone, text: text)
    }
}

/// The readings that can occupy a slot in the macOS menu bar.
public enum MenuBarMetric: String, CaseIterable, Sendable {
    case cpu, memory, gpu, battery, power, temp, fan, network

    public var titleKey: String { "settings.menubar." + rawValue }

    /// The first icon is the original SysPulse appearance.
    public var icons: [MenuBarIcon] {
        switch self {
        case .cpu: [.chip, .cpuLabel, .cpuBadge, .dial, .cores]
        case .memory: [.module, .ramLabel, .ramBadge, .notchedDIMM, .sodimm, .layers, .pie, .banks]
        case .gpu: [.gpuLabel, .gpuBadge]
        case .battery: [.battery, .cells, .upright]
        case .power: [.bolt, .horizontalBolt, .circledBolt]
        case .temp: [.thermometer, .graduated, .sun]
        case .fan: [.fan, .blades, .speedRing]
        case .network: [.netArrows, .netSpeed]
        }
    }
}

public enum MenuBarIcon: String, Sendable {
    case chip, dial, cores, module, pie, banks, battery, cells, upright
    case bolt, horizontalBolt, circledBolt, thermometer, graduated, sun, fan, blades, speedRing
    case netArrows, netSpeed

    case cpuLabel, ramLabel, gpuLabel, cpuBadge, ramBadge, gpuBadge, notchedDIMM, sodimm, layers

    public var titleKey: String {
        switch self {
        case .cpuLabel, .ramLabel, .gpuLabel: "settings.icon.labelBar"
        case .cpuBadge, .ramBadge, .gpuBadge: "settings.icon.inverseBadge"
        default: "settings.icon." + rawValue
        }
    }
}

/// Only explicit overrides are stored. Unknown readings and styles from other versions
/// can be ignored independently, without losing unrelated preferences.
public struct MenuBarIconPreferences: Codable, Sendable, Equatable {
    private var overrides: [String: String] = [:]

    public init() {}

    public subscript(metric: MenuBarMetric) -> MenuBarIcon {
        get {
            if let raw = overrides[metric.rawValue], let icon = MenuBarIcon(rawValue: raw),
               metric.icons.contains(icon) { return icon }
            return metric.icons[0]
        }
        set {
            guard metric.icons.contains(newValue) else { return }
            overrides[metric.rawValue] = newValue == metric.icons[0] ? nil : newValue.rawValue
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.singleValueContainer().decode([String: String].self)
        for metric in MenuBarMetric.allCases {
            if let raw = values[metric.rawValue], let icon = MenuBarIcon(rawValue: raw) {
                self[metric] = icon
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(overrides)
    }
}

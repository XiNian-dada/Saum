import SwiftUI
import SysPulseCore

struct BatteryTabView: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(spacing: 10) {
            if let bat = state.battery {
                if state.isAlDenteRunning {
                    alDenteConflictBanner
                }

                if !state.isSMCHelperInstalled || state.helperNeedsUpgrade {
                    helperPromptCard
                }

                if bat.supportsChargeControl {
                    chargeLimitCard(bat)
                } else {
                    SurfaceCard {
                        Text(state.t("battery.unsupported"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                powerFlowCard(bat)
                healthAndDetailsCard(bat)
            } else {
                SurfaceCard {
                    VStack(spacing: 6) {
                        Image(systemName: "battery.0")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Text(state.t("battery.not_present"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }
            }
        }
    }

    private var alDenteConflictBanner: some View {
        SurfaceCard {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(state.t("battery.aldente_conflict"))
                    .font(.caption2)
            }
        }
    }

    private var helperPromptCard: some View {
        SurfaceCard {
            HStack(spacing: 8) {
                Image(systemName: "bolt.shield")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade") : state.t("fans.helper.missing_title"))
                        .font(.caption.weight(.semibold))
                    Text(state.t("battery.msg.limit_requires_helper"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if state.isManagingHelper {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade") : state.t("fans.helper.install")) {
                        state.installSMCHelper()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    private func chargeLimitCard(_ bat: BatteryTelemetry) -> some View {
        let statusText: String = {
            if state.isDischargeActive || bat.isAdapterInhibitedSMC {
                return state.t("battery.status.discharging")
            }
            if state.isTopUpActive {
                return state.t("battery.status.topup")
            }
            if bat.isCharging {
                return state.t("battery.status.charging")
            }
            if bat.isChargingInhibitedSMC {
                return state.t("battery.status.paused")
            }
            return state.t("battery.status.on_ac")
        }()

        return SurfaceCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    StatusBadge(
                        text: state.f("battery.limit.pill_fmt", state.prefs.chargeLimitPercent),
                        color: state.prefs.chargeLimitEnabled ? .blue : .secondary
                    )
                    StatusBadge(
                        text: statusText,
                        color: (state.isDischargeActive || bat.isAdapterInhibitedSMC) ? .orange : (bat.isCharging ? .green : .secondary)
                    )
                    Spacer()
                    Toggle(state.t("battery.limit.enable"), isOn: Binding(
                        get: { state.prefs.chargeLimitEnabled },
                        set: { state.setChargeLimitEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption2)
                }

                // Visual charge bar with target marker
                GeometryReader { geo in
                    let w = geo.size.width
                    let pctRatio = min(max(Double(bat.chargePercent) / 100.0, 0), 1)
                    let limitRatio = min(max(Double(state.prefs.chargeLimitPercent) / 100.0, 0.2), 1)

                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.1))
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(bat.isAdapterInhibitedSMC ? Color.orange : Color.accentColor)
                            .frame(width: max(4, w * pctRatio))
                        Rectangle()
                            .fill(Color.primary.opacity(0.75))
                            .frame(width: 2, height: 14)
                            .offset(x: max(0, min(w - 2, w * limitRatio - 1)))
                    }
                }
                .frame(height: 10)

                HStack(spacing: 6) {
                    Text("\(bat.chargePercent)%")
                        .font(.system(size: 16, weight: .semibold, design: .monospaced))

                    Spacer()

                    if bat.supportsDischargeControl {
                        Button(state.isDischargeActive ? state.t("battery.action.stop_discharge") : state.t("battery.action.discharge")) {
                            state.toggleDischargeMode()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(state.isApplyingBattery || !bat.isExternalConnected)
                    }

                    Button(state.isTopUpActive ? state.t("battery.action.stop_topup") : state.t("battery.action.topup")) {
                        state.toggleTopUp()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(state.isApplyingBattery || !bat.isExternalConnected)
                }

                HStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { Double(state.prefs.chargeLimitPercent) },
                            set: { state.prefs.chargeLimitPercent = Int($0.rounded()) }
                        ),
                        in: 50...95,
                        step: 5
                    )

                    ForEach([80, 85, 90], id: \.self) { preset in
                        Button("\(preset)%") {
                            state.prefs.chargeLimitPercent = preset
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }

                if state.prefs.chargeLimitEnabled {
                    let resumePct = max(20, state.prefs.chargeLimitPercent - state.prefs.chargeHysteresisPercent)
                    Text(state.f("battery.limit.hysteresis_fmt", resumePct, state.prefs.chargeHysteresisPercent))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let msg = state.batteryActionMessage {
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(state.batteryActionIsError ? .red : .green)
                }
            }
        }
    }

    private func powerFlowCard(_ bat: BatteryTelemetry) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 7) {
                Text(state.t("battery.power.title"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    powerMetricBox(
                        icon: "powerplug.fill",
                        label: state.t("battery.power.adapter"),
                        value: bat.adapterPowerW.map { String(format: "%.1f W", $0) } ?? (bat.isExternalConnected ? "AC" : "0 W")
                    )
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    powerMetricBox(
                        icon: "laptopcomputer",
                        label: state.t("battery.power.system"),
                        value: bat.systemPowerW.map { String(format: "%.1f W", $0) } ?? "—"
                    )
                    Image(systemName: "bolt.batteryblock")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    powerMetricBox(
                        icon: "battery.100",
                        label: state.t("battery.power.battery"),
                        value: bat.batteryPowerW.map { String(format: "%.1f W", $0) } ?? "0.0 W"
                    )
                }

                if let topNode = state.processTreeRoots.first {
                    let appName = topNode.entry.appGroupName ?? topNode.entry.name
                    Button {
                        state.inspectProcessTree(pid: topNode.entry.pid)
                    } label: {
                        HStack(spacing: 6) {
                            Text(state.t("battery.power.top_app"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Image(nsImage: ProcessIconCache.shared.icon(forExecutablePath: topNode.entry.executablePath))
                                .resizable()
                                .frame(width: 14, height: 14)
                            Text(appName)
                                .font(.caption2.weight(.medium))
                            Text(String(format: "%.1f%%", topNode.totalCPUPercent))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.top, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func powerMetricBox(icon: String, label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func healthAndDetailsCard(_ bat: BatteryTelemetry) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 6) {
                Text(state.t("battery.health.title"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack {
                    Text(state.t("battery.health.raw_max"))
                        .font(.caption)
                    Spacer()
                    Text(String(format: "%d mAh (%.0f%%)", bat.rawMaxCapacityMah, bat.rawHealthPercent))
                        .font(.caption.monospacedDigit())
                }
                HStack {
                    Text(state.t("battery.health.cycles"))
                        .font(.caption)
                    Spacer()
                    Text("\(bat.cycleCount)")
                        .font(.caption.monospacedDigit())
                }
                if let temp = bat.batteryTempC {
                    HStack {
                        Text(state.t("battery.health.temp"))
                            .font(.caption)
                        Spacer()
                        Text(String(format: "%.1f°C", temp))
                            .font(.caption.monospacedDigit())
                    }
                }

                DisclosureGroup(
                    state.t("battery.health.details_toggle"),
                    isExpanded: $state.prefs.batteryShowDetailedStats
                ) {
                    VStack(spacing: 4) {
                        Divider().padding(.vertical, 3)
                        detailRow(state.t("battery.health.design_cap"), "\(bat.designCapacityMah) mAh (100%)")
                        detailRow(state.t("battery.health.macos_nominal"), String(format: "%d mAh (%.0f%%)", bat.nominalMaxCapacityMah, bat.nominalHealthPercent))
                        if let mins = bat.timeRemainingMinutes {
                            detailRow(state.t("battery.health.time_remaining"), SysPulseFormat.duration(TimeInterval(mins * 60), language: state.language))
                        }
                        if let serial = bat.batterySerial {
                            detailRow(state.t("battery.health.serial"), serial)
                        }
                        Divider().padding(.vertical, 3)
                        detailRow(state.t("battery.elec.current"), String(format: "%.2f A", Double(bat.batteryAmperageMa) / 1000.0))
                        detailRow(state.t("battery.elec.voltage"), String(format: "%.2f V", Double(bat.batteryVoltageMv) / 1000.0))
                        detailRow(state.t("battery.elec.power"), bat.batteryPowerW.map { String(format: "%.2f W", $0) } ?? "0 W")
                        detailRow(state.t("battery.elec.system_load"), bat.systemPowerW.map { String(format: "%.2f W", $0) } ?? "—")
                        detailRow(state.t("battery.elec.low_power"), bat.isLowPowerModeEnabled ? state.t("battery.elec.low_power_on") : state.t("battery.elec.low_power_off"))

                        if bat.isExternalConnected {
                            Divider().padding(.vertical, 3)
                            if let watts = bat.adapterWatts {
                                detailRow(state.t("battery.adapter.watts"), "\(watts) W")
                            }
                            if let mv = bat.adapterVoltageMv {
                                detailRow(state.t("battery.adapter.voltage"), String(format: "%.2f V", Double(mv) / 1000.0))
                            }
                            if let ma = bat.adapterAmperageMa {
                                detailRow(state.t("battery.adapter.current"), String(format: "%.2f A", Double(ma) / 1000.0))
                            }
                            if let name = bat.adapterName {
                                detailRow(state.t("battery.adapter.name"), name)
                            }
                            if let mfg = bat.adapterManufacturer {
                                detailRow(state.t("battery.adapter.manufacturer"), mfg)
                            }
                            if let serial = bat.adapterSerial {
                                detailRow(state.t("battery.adapter.serial"), serial)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }
}

import SwiftUI
import SysPulseCore

struct BatteryTabView: View {
    @Bindable var state: AppState
    @State private var showLimitEditor = false

    var body: some View {
        VStack(spacing: 14) {
            if let bat = state.battery {
                if state.isAlDenteRunning {
                    alDenteConflictBanner
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if !state.isSMCHelperInstalled || state.helperNeedsUpgrade {
                    helperPromptCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if bat.supportsChargeControl {
                    chargeLimitCard(bat)
                } else {
                    SurfaceCard(padding: 14) {
                        Text(state.t("battery.unsupported"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                powerFlowCard(bat)
                healthAndDetailsCard(bat)
            } else {
                SurfaceCard(padding: 16) {
                    VStack(spacing: 8) {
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
        .animation(SysPulseMotion.smooth, value: state.isAlDenteRunning)
        .animation(SysPulseMotion.smooth, value: state.isSMCHelperInstalled)
    }

    private var alDenteConflictBanner: some View {
        SurfaceCard(padding: 14, tint: .orange) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(state.t("battery.aldente_conflict"))
                    .font(.caption2)
            }
        }
    }

    private var helperPromptCard: some View {
        SurfaceCard(padding: 14, tint: .orange) {
            HStack(spacing: 10) {
                Image(systemName: "bolt.shield")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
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
                    .sysPulseGlassButton(prominent: true)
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

        let statusColor: Color = (state.isDischargeActive || bat.isAdapterInhibitedSMC)
            ? .orange
            : (bat.isCharging ? .green : .secondary)

        let gaugeTint: Color = (state.isDischargeActive || bat.isAdapterInhibitedSMC)
            ? .orange
            : (bat.isCharging ? .green : .accentColor)

        let editorExpanded = state.prefs.chargeLimitEnabled || showLimitEditor

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    Text("\(bat.chargePercent)%")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .numericRoll(value: bat.chargePercent)

                    StatusBadge(text: statusText, color: statusColor)

                    Spacer()

                    Toggle(state.t("battery.limit.enable"), isOn: Binding(
                        get: { state.prefs.chargeLimitEnabled },
                        set: { enabled in
                            withAnimation(SysPulseMotion.smooth) {
                                state.setChargeLimitEnabled(enabled)
                            }
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
                }

                // Spacious capsule battery gauge with animated limit marker
                GeometryReader { geo in
                    let w = geo.size.width
                    let pctRatio = min(max(Double(bat.chargePercent) / 100.0, 0), 1)
                    let limitRatio = min(max(Double(state.prefs.chargeLimitPercent) / 100.0, 0.2), 1)

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.09))
                            .frame(height: 14)

                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [gaugeTint.opacity(0.82), gaugeTint],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: min(w, max(14, w * pctRatio)), height: 14)

                        Capsule()
                            .fill(Color.white.opacity(0.95))
                            .frame(width: 3, height: 18)
                            .shadow(color: Color.black.opacity(0.28), radius: 2, y: 1)
                            .offset(x: max(0, min(w - 3, w * limitRatio - 1.5)))
                    }
                    .frame(height: 18)
                }
                .frame(height: 18)
                .animation(SysPulseMotion.metric, value: bat.chargePercent)
                .animation(SysPulseMotion.snappy, value: state.prefs.chargeLimitPercent)

                LiquidGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            withAnimation(SysPulseMotion.snappy) {
                                showLimitEditor.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(state.f("battery.limit.pill_fmt", state.prefs.chargeLimitPercent))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .rotationEffect(.degrees(editorExpanded ? 180 : 0))
                            }
                            .font(.caption.weight(.medium))
                        }
                        .sysPulseGlassButton(prominent: state.prefs.chargeLimitEnabled)
                        .controlSize(.small)

                        Spacer()

                        if bat.supportsDischargeControl {
                            Button(state.isDischargeActive ? state.t("battery.action.stop_discharge") : state.t("battery.action.discharge")) {
                                state.toggleDischargeMode()
                            }
                            .sysPulseGlassButton(prominent: state.isDischargeActive)
                            .controlSize(.small)
                            .disabled(state.isApplyingBattery || !bat.isExternalConnected)
                        }

                        Button(state.isTopUpActive ? state.t("battery.action.stop_topup") : state.t("battery.action.topup")) {
                            state.toggleTopUp()
                        }
                        .sysPulseGlassButton(prominent: state.isTopUpActive)
                        .controlSize(.small)
                        .disabled(state.isApplyingBattery || !bat.isExternalConnected)
                    }
                }

                if editorExpanded {
                    VStack(alignment: .leading, spacing: 8) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 0.7)

                        HStack(spacing: 10) {
                            Slider(
                                value: Binding(
                                    get: { Double(state.prefs.chargeLimitPercent) },
                                    set: { state.prefs.chargeLimitPercent = Int($0.rounded()) }
                                ),
                                in: 50...95,
                                step: 5
                            )

                            LiquidGlassGroup(spacing: 6) {
                                HStack(spacing: 6) {
                                    ForEach([80, 85, 90], id: \.self) { preset in
                                        Button("\(preset)%") {
                                            withAnimation(SysPulseMotion.snappy) {
                                                state.prefs.chargeLimitPercent = preset
                                            }
                                        }
                                        .sysPulseGlassButton(prominent: state.prefs.chargeLimitPercent == preset)
                                        .controlSize(.mini)
                                    }
                                }
                            }
                        }

                        if state.prefs.chargeLimitEnabled {
                            let resumePct = max(20, state.prefs.chargeLimitPercent - state.prefs.chargeHysteresisPercent)
                            Text(state.f("battery.limit.hysteresis_fmt", resumePct, state.prefs.chargeHysteresisPercent))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if let msg = state.batteryActionMessage {
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(state.batteryActionIsError ? .red : .green)
                        .transition(.opacity)
                }
            }
        }
        .animation(SysPulseMotion.smooth, value: editorExpanded)
    }

    private func powerFlowCard(_ bat: BatteryTelemetry) -> some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("battery.power.title"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    powerMetricBox(
                        icon: "powerplug.fill",
                        label: state.t("battery.power.adapter"),
                        value: bat.adapterPowerW.map { String(format: "%.1f W", $0) } ?? (bat.isExternalConnected ? "AC" : "0 W"),
                        numericKey: bat.adapterPowerW ?? (bat.isExternalConnected ? 1 : 0)
                    )
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    powerMetricBox(
                        icon: "laptopcomputer",
                        label: state.t("battery.power.system"),
                        value: bat.systemPowerW.map { String(format: "%.1f W", $0) } ?? "—",
                        numericKey: bat.systemPowerW ?? -1
                    )
                    Image(systemName: "bolt.batteryblock")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    powerMetricBox(
                        icon: "battery.100",
                        label: state.t("battery.power.battery"),
                        value: bat.batteryPowerW.map { String(format: "%.1f W", $0) } ?? "0.0 W",
                        numericKey: bat.batteryPowerW ?? 0
                    )
                }

                if let topNode = state.processTreeRoots.first {
                    let appName = topNode.entry.appGroupName ?? topNode.entry.name
                    Button {
                        withAnimation(SysPulseMotion.snappy) {
                            state.inspectProcessTree(pid: topNode.entry.pid)
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Text(state.t("battery.power.top_app"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Image(nsImage: ProcessIconCache.shared.icon(forExecutablePath: topNode.entry.executablePath))
                                .resizable()
                                .frame(width: 16, height: 16)
                            Text(appName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(String(format: "%.1f%%", topNode.totalCPUPercent))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .numericRoll(value: topNode.totalCPUPercent)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .interactiveRow(cornerRadius: 10)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func powerMetricBox(icon: String, label: String, value: String, numericKey: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .numericRoll(value: numericKey)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    private func healthAndDetailsCard(_ bat: BatteryTelemetry) -> some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("battery.health.title"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    healthSummaryTile(
                        title: state.t("battery.health.short_health"),
                        value: String(format: "%.0f%%", bat.rawHealthPercent),
                        numericKey: Int(bat.rawHealthPercent.rounded())
                    )
                    healthSummaryTile(
                        title: state.t("battery.health.cycles"),
                        value: "\(bat.cycleCount)",
                        numericKey: bat.cycleCount
                    )
                    healthSummaryTile(
                        title: state.t("battery.health.temp"),
                        value: bat.batteryTempC.map { String(format: "%.1f°C", $0) } ?? "—",
                        numericKey: Int((bat.batteryTempC ?? 0) * 10)
                    )
                }

                Button {
                    withAnimation(SysPulseMotion.smooth) {
                        state.prefs.batteryShowDetailedStats.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(state.prefs.batteryShowDetailedStats ? 90 : 0))
                        Text(state.t("battery.health.details_toggle"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 6)
                    .interactiveRow(cornerRadius: 10)
                }
                .buttonStyle(.plain)

                if state.prefs.batteryShowDetailedStats {
                    VStack(spacing: 6) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 0.7)
                            .padding(.vertical, 2)

                        detailRow(state.t("battery.health.design_cap"), "\(bat.designCapacityMah) mAh (100%)")
                        detailRow(state.t("battery.health.raw_max"), String(format: "%d mAh (%.0f%%)", bat.rawMaxCapacityMah, bat.rawHealthPercent))
                        detailRow(state.t("battery.health.macos_nominal"), String(format: "%d mAh (%.0f%%)", bat.nominalMaxCapacityMah, bat.nominalHealthPercent))
                        if let mins = bat.timeRemainingMinutes {
                            detailRow(state.t("battery.health.time_remaining"), SysPulseFormat.duration(TimeInterval(mins * 60), language: state.language))
                        }
                        if let serial = bat.batterySerial {
                            detailRow(state.t("battery.health.serial"), serial)
                        }

                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 0.7)
                            .padding(.vertical, 2)

                        detailRow(state.t("battery.elec.current"), String(format: "%.2f A", Double(bat.batteryAmperageMa) / 1000.0))
                        detailRow(state.t("battery.elec.voltage"), String(format: "%.2f V", Double(bat.batteryVoltageMv) / 1000.0))
                        detailRow(state.t("battery.elec.power"), bat.batteryPowerW.map { String(format: "%.2f W", $0) } ?? "0 W")
                        detailRow(state.t("battery.elec.system_load"), bat.systemPowerW.map { String(format: "%.2f W", $0) } ?? "—")
                        detailRow(state.t("battery.elec.low_power"), bat.isLowPowerModeEnabled ? state.t("battery.elec.low_power_on") : state.t("battery.elec.low_power_off"))

                        if bat.isExternalConnected {
                            Rectangle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(height: 0.7)
                                .padding(.vertical, 2)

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
                    .padding(.top, 2)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(SysPulseMotion.smooth, value: state.prefs.batteryShowDetailedStats)
    }

    private func healthSummaryTile<V: Equatable>(title: String, value: String, numericKey: V) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .numericRoll(value: numericKey)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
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

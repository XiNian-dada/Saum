import SwiftUI
import SysPulseCore

struct BatteryTabView: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showLimitEditor = false
    @State private var pendingChange: BatteryChange?

    private enum BatteryChange {
        case limit(Bool)
        case topUp
        case discharge
    }

    var body: some View {
        VStack(spacing: 14) {
            if let bat = state.battery {
                if state.isAlDenteRunning {
                    alDenteConflictBanner
                        .transition(reduceMotion ? .opacity : .appleReveal)
                }

                if bat.supportsChargeControl {
                    chargeLimitCard(bat)
                } else {
                    SurfaceCard(padding: 14) {
                        Text(state.t("battery.unsupported"))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.readableSecondary)
                    }
                }

                if !state.isSMCHelperInstalled || state.helperNeedsUpgrade {
                    helperPromptCard
                        .transition(reduceMotion ? .opacity : .appleReveal)
                }

                powerFlowCard(bat)
                healthAndDetailsCard(bat)
            } else {
                SurfaceCard(padding: 16) {
                    VStack(spacing: 8) {
                        Image(systemName: "battery.0")
                            .font(.title3)
                            .foregroundStyle(Color.readableSecondary)
                        Text(state.t("battery.not_present"))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }
            }
        }
        .animation(reduceMotion ? nil : SysPulseMotion.smooth, value: state.isAlDenteRunning)
        .animation(reduceMotion ? nil : SysPulseMotion.smooth, value: state.isSMCHelperInstalled)
        .confirmationDialog(
            state.t("battery.confirm.title"),
            isPresented: Binding(get: { pendingChange != nil }, set: { if !$0 { pendingChange = nil } }),
            presenting: pendingChange
        ) { change in
            Button(state.t("common.confirm")) {
                switch change {
                case .limit(let enabled): state.setChargeLimitEnabled(enabled)
                case .topUp: state.toggleTopUp()
                case .discharge: state.toggleDischargeMode()
                }
            }
            Button(state.t("common.cancel"), role: .cancel) {}
        } message: { change in
            switch change {
            case .limit(let enabled):
                Text(state.t(enabled ? "battery.confirm.enable_limit" : "battery.confirm.disable_limit"))
            case .topUp:
                Text(state.t(state.isTopUpActive ? "battery.confirm.stop_topup" : "battery.confirm.topup"))
            case .discharge:
                Text(state.t("battery.confirm.discharge"))
            }
        }
    }

    private var alDenteConflictBanner: some View {
        SurfaceCard(padding: 14, tint: .orange) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(state.t("battery.aldente_conflict"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
            }
        }
    }

    private var helperPromptCard: some View {
        SurfaceCard(padding: 14) {
            HStack(spacing: 10) {
                Image(systemName: state.helperNeedsUpgrade ? "bolt.shield.fill" : "lock.shield")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade") : state.t("fans.helper.missing_title"))
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade_subtitle") : state.t("battery.msg.limit_requires_helper"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                if state.isManagingHelper {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    if state.helperNeedsUpgrade {
                        Button(state.t("fans.helper.uninstall")) { state.uninstallSMCHelper() }
                            .compactPillButton(.neutral)
                    }
                    Button(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade") : state.t("fans.helper.install")) {
                        state.installSMCHelper()
                    }
                    .compactPillButton(.prominent)
                }
            }
        }
    }

    private func chargeLimitCard(_ bat: BatteryTelemetry) -> some View {
        let isAtConfiguredLimit = state.prefs.chargeLimitEnabled
            && bat.chargePercent + state.prefs.chargeHysteresisPercent >= state.prefs.chargeLimitPercent
        let isInhibitedBelowLimit = bat.isChargingInhibitedSMC && !isAtConfiguredLimit

        let statusText: String = {
            if state.isDischargeActive || bat.isAdapterInhibitedSMC {
                return state.t("battery.status.discharging")
            }
            if !bat.isExternalConnected {
                return state.t("battery.status.on_battery")
            }
            if state.isTopUpActive {
                return state.t("battery.status.topup")
            }
            if bat.isCharging {
                return state.t("battery.status.charging")
            }
            if bat.isChargingInhibitedSMC {
                return state.t(isInhibitedBelowLimit ? "battery.status.inhibited_below_limit" : "battery.status.paused")
            }
            return state.t("battery.status.on_ac")
        }()

        let statusColor: Color = {
            if state.isDischargeActive || bat.isAdapterInhibitedSMC {
                return .orange
            }
            if !bat.isExternalConnected {
                return bat.chargePercent <= 20 ? .orange : .secondary
            }
            if bat.isCharging || state.isTopUpActive {
                return .green
            }
            if bat.isChargingInhibitedSMC {
                return isInhibitedBelowLimit ? .orange : .accentColor
            }
            return .secondary
        }()

        let gaugeTint: Color = {
            if state.isDischargeActive || bat.isAdapterInhibitedSMC {
                return .orange
            }
            if !bat.isExternalConnected && bat.chargePercent <= 20 {
                return .orange
            }
            return bat.isCharging ? .green : .accentColor
        }()

        let editorExpanded = showLimitEditor
        let isHighContrast = (colorSchemeContrast == .increased)

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    Text("\(bat.chargePercent)%")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .appleNumericRoll(value: Double(bat.chargePercent))
                        .fixedSize()

                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusText)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(statusColor == .secondary ? Color.readableSecondary : statusColor)
                            .lineLimit(1)

                        if state.prefs.chargeLimitEnabled {
                            HStack(spacing: 4) {
                                Image(systemName: "shield.lefthalf.filled")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(state.f("battery.limit.pill_fmt", state.prefs.chargeLimitPercent))
                                    .monospacedDigit()
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(1)
                            .fixedSize()
                        }
                    }

                    Spacer(minLength: 4)

                    Toggle(state.t("battery.limit.enable"), isOn: Binding(
                        get: { state.prefs.chargeLimitEnabled },
                        set: { pendingChange = .limit($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12))
                    .fixedSize()
                    .disabled(state.isApplyingBattery || state.isManagingHelper || ((state.isAlDenteRunning || !state.helperIsReady) && !state.prefs.chargeLimitEnabled))
                }

                // Capsule battery gauge with adaptive high-contrast charge limit marker
                GeometryReader { geo in
                    let w = geo.size.width
                    let pctRatio = min(max(Double(bat.chargePercent) / 100.0, 0), 1)
                    let limitRatio = min(max(Double(state.prefs.chargeLimitPercent) / 100.0, 0.2), 1)

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(isHighContrast ? 0.16 : 0.10))
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.primary.opacity(isHighContrast ? 0.36 : 0.10), lineWidth: isHighContrast ? 1.0 : 0.6)
                            )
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

                        if state.prefs.chargeLimitEnabled {
                            Capsule()
                                .fill(colorScheme == .dark ? Color.white : Color.primary)
                                .overlay(
                                    Capsule()
                                        .stroke(
                                            colorScheme == .dark ? Color.black.opacity(0.70) : Color.white.opacity(0.95),
                                            lineWidth: 0.9
                                        )
                                )
                                .frame(width: 3.5, height: 20)
                                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.18), radius: 1.5, y: 0.5)
                                .offset(x: max(0, min(w - 3.5, w * limitRatio - 1.75)))
                        }
                    }
                    .frame(height: 20)
                }
                .frame(height: 20)
                .animation(reduceMotion ? nil : SysPulseMotion.metric, value: bat.chargePercent)
                .animation(reduceMotion ? nil : SysPulseMotion.snappy, value: state.prefs.chargeLimitPercent)

                HStack(spacing: 8) {
                    Button {
                        withAnimation(reduceMotion ? nil : SysPulseMotion.snappy) {
                            showLimitEditor.toggle()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(state.t("battery.limit.adjust"))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .rotationEffect(.degrees(editorExpanded ? 180 : 0))
                        }
                    }
                    .compactPillButton(.neutral)
                    .accessibilityValue(state.t(editorExpanded ? "common.expanded" : "common.collapsed"))

                    Spacer()

                    if bat.supportsDischargeControl {
                        let discharging = state.isDischargeActive || bat.isAdapterInhibitedSMC
                        Button(state.t(discharging ? "battery.action.stop_discharge" : "battery.action.discharge")) {
                            if discharging {
                                state.toggleDischargeMode()
                            } else {
                                pendingChange = .discharge
                            }
                        }
                        .compactPillButton(discharging ? .prominent : .neutral)
                        .disabled(state.isApplyingBattery || state.isManagingHelper || state.isAlDenteRunning || (!discharging && !bat.isExternalConnected))
                    }

                    Button(state.isTopUpActive ? state.t("battery.action.stop_topup") : state.t("battery.action.topup")) {
                        pendingChange = .topUp
                    }
                    .compactPillButton(state.isTopUpActive ? .prominent : .neutral)
                    .disabled(state.isApplyingBattery || state.isManagingHelper || state.isAlDenteRunning || (!state.isTopUpActive && !bat.isExternalConnected))
                }

                if editorExpanded {
                    VStack(alignment: .leading, spacing: 10) {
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

                            HStack(spacing: 6) {
                                ForEach([80, 85, 90], id: \.self) { preset in
                                    Button("\(preset)%") {
                                        withAnimation(reduceMotion ? nil : SysPulseMotion.snappy) {
                                            state.prefs.chargeLimitPercent = preset
                                        }
                                    }
                                    .compactPillButton(state.prefs.chargeLimitPercent == preset ? .prominent : .neutral)
                                }
                            }
                        }

                        if state.prefs.chargeLimitEnabled {
                            let resumePct = max(20, state.prefs.chargeLimitPercent - state.prefs.chargeHysteresisPercent)
                            Text(state.f("battery.limit.hysteresis_fmt", state.prefs.chargeLimitPercent, resumePct))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.readableSecondary)
                        }
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }

                if let msg = state.batteryActionMessage {
                    Text(msg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(state.batteryActionIsError ? .red : .green)
                        .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SysPulseMotion.smooth, value: editorExpanded)
    }

    private func powerFlowCard(_ bat: BatteryTelemetry) -> some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("battery.power.title"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)

                PowerFlowView(
                    telemetry: bat,
                    isDischargeActive: state.isDischargeActive,
                    isPopoverOpen: state.isPopoverOpen && state.selectedTab == .battery,
                    adapterTitle: state.t("battery.power.adapter"),
                    adapterRatedFormat: state.t("battery.power.adapter_rated_fmt"),
                    batteryTitle: state.t("battery.power.battery"),
                    systemTitle: state.t("battery.power.system")
                )

                Rectangle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 0.7)

                highEnergyAppsSection
            }
        }
    }

    private var highEnergyAppsSection: some View {
        let items = state.highEnergyApps
        let thresholdValue = state.prefs.highEnergyThreshold.impactThreshold

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(state.t("battery.energy.title"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)

                if !items.isEmpty {
                    StatusBadge(text: "\(items.count)", color: .orange)
                }

                Spacer()

                Menu {
                    Section(state.t("battery.energy.threshold_section")) {
                        thresholdMenuToggle(.low, titleKey: "battery.energy.threshold.low")
                        thresholdMenuToggle(.medium, titleKey: "battery.energy.threshold.medium")
                        thresholdMenuToggle(.high, titleKey: "battery.energy.threshold.high")
                    }

                    Divider()

                    Toggle(state.t("battery.energy.include_system"), isOn: $state.prefs.includeSystemInHighEnergy)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.system(size: 11.5))
                        Text(thresholdShortLabel(state.prefs.highEnergyThreshold))
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Color.readableSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if items.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.green)
                    Text(state.f("battery.energy.empty_fmt", thresholdValue))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.readableSecondary)
                }
                .padding(.vertical, 4)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Button {
                            state.inspectProcessTree(pid: item.pid)
                        } label: {
                            HStack(spacing: 8) {
                                Image(nsImage: ProcessIconCache.shared.icon(forExecutablePath: item.executablePath))
                                    .resizable()
                                    .frame(width: 17, height: 17)

                                Text(item.displayName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                if item.isSystemService {
                                    StatusBadge(text: state.t("battery.energy.system_badge"), color: .secondary)
                                }

                                Spacer()

                                Text(state.f("battery.energy.impact_fmt", item.energyImpact))
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(item.energyImpact >= 80 ? .red : (item.energyImpact >= 40 ? .orange : .primary))

                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(Color.readableSecondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .interactiveRow(cornerRadius: 10)
                        }
                        .buttonStyle(.plain)

                        if index < items.count - 1 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(height: 0.7)
                                .padding(.leading, 32)
                        }
                    }
                }
            }
        }
    }

    private func thresholdMenuToggle(_ threshold: HighEnergyThreshold, titleKey: String) -> some View {
        Toggle(
            state.t(titleKey),
            isOn: Binding(
                get: { state.prefs.highEnergyThreshold == threshold },
                set: { selected in
                    if selected {
                        state.prefs.highEnergyThreshold = threshold
                    }
                }
            )
        )
    }

    private func thresholdShortLabel(_ threshold: HighEnergyThreshold) -> String {
        switch threshold {
        case .low: return state.t("battery.energy.threshold.short.low")
        case .medium: return state.t("battery.energy.threshold.short.medium")
        case .high: return state.t("battery.energy.threshold.short.high")
        }
    }

    private func healthAndDetailsCard(_ bat: BatteryTelemetry) -> some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("battery.health.title"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)

                HStack(spacing: 8) {
                    healthSummaryTile(
                        title: state.t("battery.health.short_health"),
                        value: String(format: "%.0f%%", bat.rawHealthPercent)
                    )
                    healthSummaryTile(
                        title: state.t("battery.health.cycles"),
                        value: "\(bat.cycleCount)"
                    )
                    healthSummaryTile(
                        title: state.t("battery.health.temp"),
                        value: bat.batteryTempC.map { String(format: "%.1f°C", $0) } ?? "—"
                    )
                }

                Button {
                    withAnimation(reduceMotion ? nil : SysPulseMotion.smooth) {
                        state.prefs.batteryShowDetailedStats.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.readableSecondary)
                            .rotationEffect(.degrees(state.prefs.batteryShowDetailedStats ? 90 : 0))
                        Text(state.t("battery.health.details_toggle"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                    .interactiveRow(cornerRadius: 10)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.t("battery.health.details_toggle"))
                .accessibilityValue(state.t(state.prefs.batteryShowDetailedStats ? "common.expanded" : "common.collapsed"))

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
                        detailRow(state.t("battery.elec.power"), bat.batteryPowerW.map { String(format: "%.2f W", $0) } ?? "—")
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
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SysPulseMotion.smooth, value: state.prefs.batteryShowDetailedStats)
    }

    private func healthSummaryTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.readableSecondary)
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(colorScheme == .dark ? 0.055 : 0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(colorScheme == .dark ? 0.10 : 0.40), lineWidth: 0.7)
        )
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.readableSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }
}

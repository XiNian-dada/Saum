import SwiftUI
import SaumCore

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
                            .font(.callout)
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
                    ContentUnavailableView(
                        state.t("battery.not_present"),
                        systemImage: "battery.0percent"
                    )
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.isAlDenteRunning)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.isSMCHelperInstalled)
        .confirmationDialog(
            state.t("battery.confirm.title"),
            isPresented: Binding(get: { pendingChange != nil }, set: { if !$0 { pendingChange = nil } }),
            presenting: pendingChange
        ) { change in
            Button(confirmActionTitle(for: change)) {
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
        SurfaceCard(padding: 14, tint: SaumPalette.warning) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(SaumPalette.warning)
                Text(state.t("battery.aldente_conflict"))
                    .font(.subheadline)
                    .foregroundStyle(.primary)
            }
        }
    }

    private var helperPromptCard: some View {
        SurfaceCard(padding: 14) {
            HStack(spacing: 10) {
                Image(systemName: state.helperNeedsUpgrade ? "bolt.shield.fill" : "lock.shield.fill")
                    .foregroundStyle(SaumPalette.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade") : state.t("fans.helper.missing_title"))
                        .font(.callout.weight(.semibold))
                    Text(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade_subtitle") : state.t("battery.msg.limit_requires_helper"))
                        .font(.subheadline)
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

        let batteryHealth = HealthLevel.battery(percent: bat.chargePercent, isCharging: bat.isCharging)
        let statusColor: Color = {
            if state.isDischargeActive || bat.isAdapterInhibitedSMC { return Color.readableSecondary }
            if !bat.isExternalConnected { return SaumPalette.color(for: batteryHealth) }
            if bat.isCharging || state.isTopUpActive {
                return SaumPalette.normal
            }
            if bat.isChargingInhibitedSMC {
                return isInhibitedBelowLimit ? SaumPalette.warning : .accentColor
            }
            return Color.readableSecondary
        }()

        let gaugeTint: Color = {
            if state.isDischargeActive || bat.isAdapterInhibitedSMC { return .accentColor }
            if !bat.isExternalConnected { return SaumPalette.color(for: batteryHealth) }
            return bat.isCharging ? SaumPalette.normal : .accentColor
        }()

        let editorExpanded = showLimitEditor
        let isHighContrast = (colorSchemeContrast == .increased)

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    Text("\(bat.chargePercent)%")
                        .font(.largeTitle.bold())
                        .monospacedDigit()
                        .appleNumericRoll(value: Double(bat.chargePercent))
                        .fixedSize()

                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusText)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(statusColor == .secondary ? Color.readableSecondary : statusColor)
                            .lineLimit(1)

                        if state.prefs.chargeLimitEnabled {
                            HStack(spacing: 4) {
                                Image(systemName: "shield.lefthalf.filled")
                                    .font(.caption2.weight(.semibold))
                                Text(state.f("battery.limit.pill_fmt", state.prefs.chargeLimitPercent))
                                    .monospacedDigit()
                            }
                            .font(.caption.weight(.medium))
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
                    .font(.callout)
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
                                gaugeTint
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
                                .offset(x: max(0, min(w - 3.5, w * limitRatio - 1.75)))
                        }
                    }
                    .frame(height: 20)
                }
                .frame(height: 20)
                .animation(reduceMotion ? nil : SaumMotion.metric, value: bat.chargePercent)
                .animation(reduceMotion ? nil : SaumMotion.snappy, value: state.prefs.chargeLimitPercent)

                HStack(spacing: 8) {
                    Button {
                        withAnimation(reduceMotion ? nil : SaumMotion.snappy) {
                            showLimitEditor.toggle()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(state.t("battery.limit.adjust"))
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .rotationEffect(.degrees(editorExpanded ? 180 : 0))
                        }
                    }
                    .compactPillButton(.neutral)
                    .accessibilityValue(state.t(editorExpanded ? "common.expanded" : "common.collapsed"))

                    Spacer()

                    if bat.supportsDischargeControl {
                        let discharging = state.isDischargeActive || bat.isAdapterInhibitedSMC
                        Toggle(isOn: Binding(
                            get: { discharging },
                            set: { enabled in
                                if enabled != discharging {
                                    if enabled { pendingChange = .discharge }
                                    else { state.toggleDischargeMode() }
                                }
                            }
                        )) {
                            Text(state.t(discharging ? "battery.action.stop_discharge" : "battery.action.discharge"))
                        }
                        .toggleStyle(.button)
                        .tint(discharging ? Color.accentColor : nil)
                        .disabled(state.isApplyingBattery || state.isManagingHelper || state.isAlDenteRunning || (!discharging && !bat.isExternalConnected))
                    }

                    Toggle(isOn: Binding(
                        get: { state.isTopUpActive },
                        set: { _ in pendingChange = .topUp }
                    )) {
                        Text(state.t(state.isTopUpActive ? "battery.action.stop_topup" : "battery.action.topup"))
                    }
                    .toggleStyle(.button)
                    .tint(state.isTopUpActive ? Color.accentColor : nil)
                    .disabled(state.isApplyingBattery || state.isManagingHelper || state.isAlDenteRunning || (!state.isTopUpActive && !bat.isExternalConnected))
                }

                if editorExpanded {
                    VStack(alignment: .leading, spacing: 10) {
                        SaumHairlineDivider()

                        HStack(spacing: 10) {
                            Slider(
                                value: Binding(
                                    get: { Double(state.prefs.chargeLimitPercent) },
                                    set: { value in
                                        let limit = Int(value.rounded())
                                        guard limit != state.prefs.chargeLimitPercent else { return }
                                        state.prefs.chargeLimitPercent = limit
                                        if [80, 85, 90].contains(limit) {
                                            performNotchHaptic(.alignment, enabled: !state.suppressPreferencesPersistence)
                                        }
                                    }
                                ),
                                in: 50...95,
                                step: 5
                            )
                            .accessibilityLabel(state.t("battery.limit.adjust"))
                            .labelsHidden()

                            HStack(spacing: 6) {
                                ForEach([80, 85, 90], id: \.self) { preset in
                                    Button("\(preset)%") {
                                        withAnimation(reduceMotion ? nil : SaumMotion.snappy) {
                                            state.prefs.chargeLimitPercent = preset
                                        }
                                    }
                                    .monospacedDigit()
                                    .compactPillButton(state.prefs.chargeLimitPercent == preset ? .prominent : .neutral)
                                }
                            }
                        }

                        if state.prefs.chargeLimitEnabled {
                            let resumePct = max(20, state.prefs.chargeLimitPercent - state.prefs.chargeHysteresisPercent)
                            Text(state.f("battery.limit.hysteresis_fmt", state.prefs.chargeLimitPercent, resumePct))
                                .font(.subheadline)
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                        }
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }

                if let msg = state.batteryActionMessage {
                    Text(msg)
                        .font(.subheadline)
                        .foregroundStyle(state.batteryActionIsError ? SaumPalette.critical : SaumPalette.normal)
                        .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: editorExpanded)
    }

    private func powerFlowCard(_ bat: BatteryTelemetry) -> some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("battery.power.title"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)

                PowerFlowView(
                    telemetry: bat,
                    isDischargeActive: state.isDischargeActive,
                    isPopoverOpen: state.isPopoverOpen && state.selectedTab == .battery,
                    adapterTitle: state.t("battery.power.adapter"),
                    adapterRatedFormat: state.t("battery.power.adapter_rated_fmt"),
                    batteryTitle: state.t("battery.power.battery"),
                    systemTitle: state.t("battery.power.system"),
                    language: state.language
                )

                SaumHairlineDivider()

                highEnergyAppsSection
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous))
    }

    private var highEnergyAppsSection: some View {
        let items = state.highEnergyApps
        let thresholdValue = state.prefs.highEnergyThreshold.impactThreshold

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(state.t("battery.energy.title"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)

                if !items.isEmpty {
                    StatusBadge(text: "\(items.count)", color: SaumPalette.warning)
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
                            .font(.subheadline)
                        Text(thresholdShortLabel(state.prefs.highEnergyThreshold))
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(Color.readableSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        ZStack {
                            Capsule().fill(Color.primary.opacity(0.06))
                            HoverHighlightBackdrop(isCapsule: true, hoverAlpha: 0.08)
                        }
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                    )
                }
                .menuStyle(.button)
                .fixedSize()
            }

            if items.isEmpty {
                if state.processTreeRoots.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(state.t("footer.sampling"))
                            .font(.callout)
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(SaumPalette.normal)
                        Text(state.f("battery.energy.empty_fmt", thresholdValue))
                            .font(.callout)
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 4)
                }
            } else {
                VStack(spacing: 2) {
                    ForEach(items) { item in
                        Button {
                            state.inspectProcessTree(pid: item.pid)
                        } label: {
                            HStack(spacing: 8) {
                                ProcessIconView(executablePath: item.executablePath, size: 17)

                                Text(item.displayName)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                if item.isSystemService {
                                    StatusBadge(text: state.t("battery.energy.system_badge"), color: .secondary)
                                }

                                Spacer()

                                Text(state.f("battery.energy.impact_fmt", item.energyImpact))
                                    .font(.callout.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(item.energyImpact >= 40 ? SaumPalette.warning : .primary)

                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.readableSecondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .interactiveRow(cornerRadius: SaumRadius.row)
                        }
                        .buttonStyle(.plain)

                        if item.id != items.last?.id {
                            SaumHairlineDivider(leadingInset: 32)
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
                    .font(.subheadline.weight(.semibold))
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
                        value: bat.batteryTempC.map { PopoverTemperatureFormatter.format($0) } ?? "—"
                    )
                }

                Button {
                    withAnimation(reduceMotion ? nil : SaumMotion.smooth) {
                        state.prefs.batteryShowDetailedStats.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.readableSecondary)
                            .rotationEffect(.degrees(state.prefs.batteryShowDetailedStats ? 90 : 0))
                        Text(state.t("battery.health.details_toggle"))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                    .interactiveRow(cornerRadius: SaumRadius.row)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.t("battery.health.details_toggle"))
                .accessibilityValue(state.t(state.prefs.batteryShowDetailedStats ? "common.expanded" : "common.collapsed"))

                if state.prefs.batteryShowDetailedStats {
                    VStack(spacing: 6) {
                        SaumHairlineDivider()
                            .padding(.vertical, 2)

                        detailRow(state.t("battery.health.design_cap"), state.f("unit.capacity_fmt", bat.designCapacityMah, "100%"))
                        detailRow(state.t("battery.health.raw_max"), state.f("unit.capacity_health_fmt", bat.rawMaxCapacityMah, bat.rawHealthPercent))
                        detailRow(state.t("battery.health.macos_nominal"), state.f("unit.capacity_health_fmt", bat.nominalMaxCapacityMah, bat.nominalHealthPercent))
                        if let mins = bat.timeRemainingMinutes {
                            detailRow(state.t("battery.health.time_remaining"), SaumFormat.duration(TimeInterval(mins * 60), language: state.language))
                        }
                        if let serial = bat.batterySerial {
                            detailRow(state.t("battery.health.serial"), serial)
                        }

                        SaumHairlineDivider()
                            .padding(.vertical, 2)

                        detailRow(state.t("battery.elec.current"), state.f("unit.current_fmt", Double(bat.batteryAmperageMa) / 1000.0))
                        detailRow(state.t("battery.elec.voltage"), state.f("unit.voltage_fmt", Double(bat.batteryVoltageMv) / 1000.0))
                        detailRow(state.t("battery.elec.power"), bat.batteryPowerW.map { state.f("unit.power_fmt", $0) } ?? "—")
                        detailRow(state.t("battery.elec.system_load"), bat.systemPowerW.map { state.f("unit.power_fmt", $0) } ?? "—")
                        detailRow(state.t("battery.elec.low_power"), bat.isLowPowerModeEnabled ? state.t("battery.elec.low_power_on") : state.t("battery.elec.low_power_off"))

                        if bat.isExternalConnected {
                            SaumHairlineDivider()
                                .padding(.vertical, 2)

                            if let watts = bat.adapterWatts {
                                detailRow(state.t("battery.adapter.watts"), state.f("unit.power_integer_fmt", watts))
                            }
                            if let mv = bat.adapterVoltageMv {
                                detailRow(state.t("battery.adapter.voltage"), state.f("unit.voltage_fmt", Double(mv) / 1000.0))
                            }
                            if let ma = bat.adapterAmperageMa {
                                detailRow(state.t("battery.adapter.current"), state.f("unit.current_fmt", Double(ma) / 1000.0))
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
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.batteryShowDetailedStats)
    }

    private func confirmActionTitle(for change: BatteryChange) -> String {
        switch change {
        case .limit(let enabled):
            return state.t(enabled ? "battery.limit.enable" : "battery.limit.disable")
        case .topUp:
            return state.t(state.isTopUpActive ? "battery.action.stop_topup" : "battery.action.topup")
        case .discharge:
            return state.t(state.isDischargeActive ? "battery.action.stop_discharge" : "battery.action.discharge")
        }
    }

    private func healthSummaryTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Color.readableSecondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.032))
        )
        .overlay(
            RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.075), lineWidth: 0.6)
        )
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Color.readableSecondary)
            Spacer()
            Text(value)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }
}

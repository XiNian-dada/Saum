import SwiftUI
import SaumCore

struct BatteryTabView: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showLimitEditor = false
    @State private var pendingChange: BatteryChange?
    @State private var hardwareBusy = false

    private enum BatteryChange {
        case limit(Bool)
        case topUp(Bool)
        case discharge(Bool)
    }

    var body: some View {
        VStack(spacing: SaumSpace.section) {
            if let bat = state.battery {
                if state.isAlDenteRunning {
                    alDenteConflictBanner
                        .transition(reduceMotion ? .opacity : .appleReveal)
                }

                if bat.supportsChargeControl {
                    chargeLimitCard(bat)
                    if !state.isSMCHelperInstalled || state.helperNeedsUpgrade {
                        HardwareHelperPrompt(state: state, missingHint: "battery.msg.limit_requires_helper")
                            .transition(reduceMotion ? .opacity : .appleReveal)
                    }
                } else {
                    SurfaceCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(state.t("battery.unsupported"))
                                .font(.callout)
                                .foregroundStyle(Color.readableSecondary)
                            dischargeToggle
                            if state.helperIsReady || state.isManagingHelper {
                                HardwareHelperReadyRow(state: state)
                            }
                            batteryActionFeedback
                        }
                    }
                }

                powerFlowCard(bat)
                healthAndDetailsCard(bat)
            } else {
                SurfaceCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        ContentUnavailableView(
                            state.t("battery.not_present"),
                            systemImage: "battery.0percent"
                        )
                        .frame(maxWidth: .infinity)
                        dischargeToggle
                        if state.isManagingHelper {
                            HardwareHelperReadyRow(state: state)
                        }
                        batteryActionFeedback
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.isAlDenteRunning)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.isSMCHelperInstalled)
        .onAppear { state.motionBindings?.batteryLimitEditor = $showLimitEditor }
        .onDisappear { state.motionBindings?.batteryLimitEditor = nil }
        .confirmationDialog(
            state.t("battery.confirm.title"),
            isPresented: Binding(get: { pendingChange != nil }, set: { if !$0 { pendingChange = nil } }),
            titleVisibility: .visible,
            presenting: pendingChange
        ) { change in
            Button(confirmActionTitle(for: change)) {
                pendingChange = nil
                guard !state.systemProfileBusy else {
                    hardwareBusy = true
                    return
                }
                switch change {
                case .limit(let enabled):
                    ManualHardwareChange.chargeLimit(enabled: enabled).performIfConfirmed(true) { _ in
                        state.setChargeLimitEnabled(enabled)
                    }
                case .topUp(let enabled):
                    guard enabled != state.isTopUpActive else { return }
                    state.toggleTopUp()
                case .discharge(let enabled):
                    confirmDischarge(enabled)
                }
            }
            .disabled(state.systemProfileBusy)
            Button(state.t("common.cancel"), role: .cancel) {}
        } message: { change in
            switch change {
            case .limit(let enabled):
                Text(state.t(ManualHardwareChange.chargeLimit(enabled: enabled).confirmationMessageKey))
            case .topUp(let enabled):
                Text(state.t(enabled ? "battery.confirm.topup" : "battery.confirm.stop_topup"))
            case .discharge(true):
                Text(state.t("battery.confirm.discharge"))
            case .discharge(false):
                EmptyView()
            }
        }
        .alert(state.t("battery.action_busy"), isPresented: $hardwareBusy) {}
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

    private func chargeLimitCard(_ bat: BatteryTelemetry) -> some View {
        let status = BatteryPowerStatus(bat, state: state)
        // Charge-limit and SMC-inhibited states describe a control mode.
        // Keep them neutral so the warning palette remains reserved for a battery condition.
        let tint = status == .inhibited ? Color.readableSecondary : status.tint(percent: bat.chargePercent)
        let editorExpanded = showLimitEditor
        let isHighContrast = (colorSchemeContrast == .increased)

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    Text("\(bat.chargePercent)%")
                        .font(.largeTitle.weight(.semibold))
                        .monospacedDigit()
                        .appleNumericRoll(value: Double(bat.chargePercent))
                        .fixedSize()

                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.t(status.labelKey(compact: false)))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(tint)
                            .lineLimit(1)

                        HStack(spacing: 4) {
                            if state.prefs.chargeLimitEnabled {
                                Image(systemName: "shield.lefthalf.filled")
                                    .font(.caption2.weight(.semibold))
                            }
                            let label = state.prefs.chargeLimitEnabled ? "battery.limit.pill_fmt" : "battery.limit.preset_fmt"
                            Text(state.f(label, state.prefs.chargeLimitPercent))
                                .monospacedDigit()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.readableSecondary)
                        .lineLimit(1)
                        .fixedSize()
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
                            .frame(height: 8)

                        Capsule()
                            .fill(tint)
                            .frame(width: min(w, max(8, w * pctRatio)), height: 8)

                        if state.prefs.chargeLimitEnabled {
                            Capsule()
                                .fill(Color.primary)
                                .overlay(
                                    Capsule()
                                        .stroke(
                                            Color(nsColor: .windowBackgroundColor),
                                            lineWidth: 0.9
                                        )
                                )
                                .frame(width: 2, height: 14)
                                .offset(x: max(0, min(w - 2, w * limitRatio - 1)))
                        }
                    }
                    .frame(height: 14)
                }
                .frame(height: 14)
                .animation(reduceMotion ? nil : SaumMotion.metric, value: bat.chargePercent)
                .animation(reduceMotion ? nil : SaumMotion.panel, value: state.prefs.chargeLimitPercent)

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

                    dischargeToggle

                    Toggle(isOn: Binding(
                        get: { state.isTopUpActive },
                        set: { pendingChange = .topUp($0) }
                    )) {
                        Text(state.t(state.isTopUpActive ? "battery.action.stop_topup" : "battery.action.topup"))
                    }
                    .toggleStyle(.button)
                    .tint(state.isTopUpActive ? Color.accentColor : nil)
                    .disabled(state.isApplyingBattery || state.isManagingHelper || state.isAlDenteRunning || (!state.isTopUpActive && !bat.isExternalConnected))
                }

                if editorExpanded {
                    VStack(alignment: .leading, spacing: 10) {
                        Divider()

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
                        if state.helperIsReady {
                            HardwareHelperReadyRow(state: state)
                        }
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }

                batteryActionFeedback
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: editorExpanded)
    }

    private func dischargeStartRestriction(_ bat: BatteryTelemetry) -> String? {
        guard bat.supportsChargeControl, bat.supportsDischargeControl else { return state.t("battery.unsupported") }
        guard !state.isAlDenteRunning else { return state.t("battery.aldente_conflict") }
        guard state.helperIsReady else { return state.t("error.helper.service_required") }
        let cutoff = max(15, state.prefs.chargeLimitPercent)
        guard bat.isExternalConnected, bat.chargePercent > cutoff else {
            return state.f("battery.msg.discharge_requires_level_fmt", cutoff)
        }
        return nil
    }

    private func confirmDischarge(_ enabled: Bool) {
        // Use the same snapshot as toggleDischargeMode so a late Stop can never start a new discharge.
        let bat = state.latestSampledBattery ?? state.battery
        guard enabled != (state.isDischargeActive || bat?.isAdapterInhibitedSMC == true) else { return }
        guard let bat else {
            guard !enabled else { return state.setBatteryError(state.t("battery.not_present")) }
            guard state.helperIsReady else { return state.setBatteryError(state.t("error.helper.service_required")) }
            guard !state.isAlDenteRunning else { return state.setBatteryError(state.t("battery.aldente_conflict")) }
            Task { await state.stopForcedDischargeForInvalidTelemetryIfNeeded() }
            return
        }
        if enabled, let reason = dischargeStartRestriction(bat) {
            state.setBatteryError(reason)
            return
        }
        state.toggleDischargeMode()
    }

    @ViewBuilder
    private var dischargeToggle: some View {
        let bat = state.battery
        let active = state.isDischargeActive || bat?.isAdapterInhibitedSMC == true
        if active || (bat?.supportsChargeControl == true && bat?.supportsDischargeControl == true) {
            let restriction = active ? nil : bat.flatMap(dischargeStartRestriction)
            let title = state.t(active ? "battery.action.stop_discharge" : "battery.action.discharge")
            Toggle(title, isOn: Binding(
                get: { active },
                set: { pendingChange = .discharge($0) }
            ))
            .toggleStyle(.button)
            .tint(active ? Color.accentColor : nil)
            .disabled(state.systemProfileBusy || restriction != nil)
            .help(restriction ?? title)
        }
    }

    @ViewBuilder
    private var batteryActionFeedback: some View {
        if let message = state.batteryActionMessage {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(state.batteryActionIsError ? SaumPalette.critical : SaumPalette.normal)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .transition(reduceMotion ? .opacity : .appleReveal)
        }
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

                Divider()

                BatteryHighEnergyAppsSection(state: state)
            }
        }
    }

    private func healthAndDetailsCard(_ bat: BatteryTelemetry) -> some View {
        let hasDesign = bat.designCapacityMah > 0
        let hasRawHealth = hasDesign && bat.rawMaxCapacityMah > 0
        let hasNominalHealth = hasDesign && bat.nominalMaxCapacityMah > 0
        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("battery.health.title"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)

                HStack(spacing: 8) {
                    healthSummaryTile(
                        title: state.t("battery.health.short_health"),
                        value: hasRawHealth ? String(format: "%.0f%%", bat.rawHealthPercent) : "—"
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
                        Divider()
                            .padding(.vertical, 2)

                        detailRow(state.t("battery.health.design_cap"), hasDesign ? state.f("unit.capacity_fmt", bat.designCapacityMah, "100%") : "—")
                        detailRow(state.t("battery.health.raw_max"), hasRawHealth ? state.f("unit.capacity_health_fmt", bat.rawMaxCapacityMah, bat.rawHealthPercent) : "—")
                        detailRow(state.t("battery.health.macos_nominal"), hasNominalHealth ? state.f("unit.capacity_health_fmt", bat.nominalMaxCapacityMah, bat.nominalHealthPercent) : "—")
                        if let mins = bat.timeRemainingMinutes {
                            detailRow(state.t("battery.health.time_remaining"), SaumFormat.duration(TimeInterval(mins * 60), language: state.language))
                        }
                        if let serial = bat.batterySerial {
                            detailRow(state.t("battery.health.serial"), serial)
                        }

                        Divider()
                            .padding(.vertical, 2)

                        detailRow(state.t("battery.elec.current"), state.f("unit.current_fmt", Double(bat.batteryAmperageMa) / 1000.0))
                        detailRow(state.t("battery.elec.voltage"), state.f("unit.voltage_fmt", Double(bat.batteryVoltageMv) / 1000.0))
                        detailRow(state.t("battery.elec.power"), bat.batteryPowerW.map { state.f("unit.power_fmt", $0) } ?? "—")
                        detailRow(state.t("battery.elec.system_load"), bat.systemPowerW.map { state.f("unit.power_fmt", $0) } ?? "—")
                        detailRow(state.t("battery.elec.low_power"), bat.isLowPowerModeEnabled ? state.t("battery.elec.low_power_on") : state.t("battery.elec.low_power_off"))

                        if bat.isExternalConnected {
                            Divider()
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
        case .topUp(let enabled):
            return state.t(enabled ? "battery.action.topup" : "battery.action.stop_topup")
        case .discharge(let enabled):
            return state.t(enabled ? "battery.action.discharge" : "battery.action.stop_discharge")
        }
    }

    private func healthSummaryTile(title: String, value: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
        return VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Color.readableSecondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(.quinary))
        .overlay(
            shape.strokeBorder(
                Color(nsColor: .separatorColor),
                lineWidth: colorSchemeContrast == .increased ? SaumStroke.increased : SaumStroke.hairline
            )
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

private struct BatteryHighEnergyAppsSection: View {
    @Bindable var state: AppState

    var body: some View {
        let items = state.highEnergyApps
        let thresholdValue = state.prefs.highEnergyThreshold.impactThreshold

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(state.t("battery.energy.title"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)

                if !items.isEmpty {
                    StatusBadge(text: "\(items.count)", color: Color.readableSecondary)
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
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.small)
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
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Button {
                            state.inspectProcessTree(pid: item.pid)
                        } label: {
                            HStack(spacing: 8) {
                                ProcessIconView(executablePath: item.executablePath, size: 18)

                                Text(item.displayName)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                if item.isSystemService {
                                    StatusBadge(text: state.t("battery.energy.system_badge"), color: .secondary)
                                }

                                Spacer()

                                HStack(spacing: 3) {
                                    if index == 0 && item.energyImpact >= 40 {
                                        Image(systemName: "bolt.fill")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(SaumPalette.warning)
                                            .accessibilityHidden(true)
                                    }
                                    Text(state.f("battery.energy.impact_fmt", item.energyImpact))
                                        .font(.callout.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(index == 0 ? Color.primary : Color.readableSecondary)
                                }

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
                            Divider().padding(.leading, 34)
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
}

@MainActor
extension BatteryPowerStatus {
    init(_ telemetry: BatteryTelemetry, state: AppState) {
        self.init(telemetry: telemetry, preferences: state.prefs, isTopUpActive: state.isTopUpActive, isDischargeActive: state.isDischargeActive)
    }

    func tint(percent: Int) -> Color {
        guard let level = indicatorLevel(percent: percent) else { return .readableSecondary }
        return SaumPalette.color(for: level)
    }

    func labelKey(compact: Bool) -> String {
        switch self {
        case .onBattery: compact ? "overview.battery_on_battery" : "battery.status.on_battery"
        case .discharging: compact ? "overview.battery_discharging" : "battery.status.discharging"
        case .charging: compact ? "overview.battery_charging" : "battery.status.charging"
        case .toppingUp: "battery.status.topup"
        case .atLimit: compact ? "overview.battery_paused" : "battery.status.paused"
        case .inhibited: compact ? "overview.battery_inhibited" : "battery.status.inhibited_below_limit"
        case .onAC: compact ? "overview.battery_ac" : "battery.status.on_ac"
        }
    }
}

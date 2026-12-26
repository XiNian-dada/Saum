import SwiftUI
import SaumCore

struct BatteryTabView: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showLimitEditor = false
    @State private var pendingChange: BatteryChange?
    @State private var draftChargeLimitPercent = 80
    @State private var hardwareBusy = false

    private enum BatteryChange {
        case limit(Bool)
        case limitPercent(from: Int, to: Int)
        case topUp(Bool)
        case discharge(Bool)
    }

    private var chargeLimitChangesHardware: Bool {
        state.prefs.chargeLimitEnabled && state.hardwareControlEnabled && state.helperIsReady && !state.isAlDenteRunning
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
                                .foregroundStyle(BatteryInk.caption)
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
        .onAppear {
            draftChargeLimitPercent = state.prefs.chargeLimitPercent
            state.motionBindings?.batteryLimitEditor = $showLimitEditor
        }
        .onDisappear {
            state.motionBindings?.batteryLimitEditor = nil
            pendingChange = nil
        }
        .onChange(of: state.prefs.chargeLimitPercent) { _, value in draftChargeLimitPercent = value }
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
                case .limitPercent(let previous, let value):
                    guard previous == state.prefs.chargeLimitPercent else { return }
                    state.prefs.chargeLimitPercent = value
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
            case .limitPercent(let previous, let next):
                Text("\(state.f("battery.limit.pill_fmt", previous)) → \(state.f("battery.limit.pill_fmt", next))")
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
                    .foregroundStyle(BatteryInk(tint: SaumPalette.warning))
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
        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    ChargeReadout(percent: bat.chargePercent).equatable()

                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.t(status.labelKey(compact: false)))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 4) {
                            if state.prefs.chargeLimitEnabled {
                                Image(systemName: "shield.lefthalf.filled")
                                    .font(.caption2.weight(.semibold))
                                    .accessibilityHidden(true)
                            }
                            let label = state.prefs.chargeLimitEnabled ? "battery.limit.pill_fmt" : "battery.limit.preset_fmt"
                            Text(state.f(label, state.prefs.chargeLimitPercent))
                                .monospacedDigit()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(BatteryInk.caption)
                        .lineLimit(1)
                        .fixedSize()
                    }
                    .accessibilityElement(children: .combine)

                    Spacer(minLength: 4)

                    Toggle(state.t("battery.limit.enable"), isOn: Binding(
                        get: { state.prefs.chargeLimitEnabled },
                        set: { pendingChange = .limit($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.callout.weight(.medium))
                    .fixedSize()
                    .disabled(state.isApplyingBattery || state.isManagingHelper || ((state.isAlDenteRunning || !state.helperIsReady) && !state.prefs.chargeLimitEnabled))
                }

                ChargeGauge(
                    percent: bat.chargePercent, tint: tint, limit: state.prefs.chargeLimitEnabled ? state.prefs.chargeLimitPercent : nil,
                    dark: colorScheme == .dark, contrast: colorSchemeContrast == .increased, reduceMotion: reduceMotion
                ).equatable()

                let adjust = Button {
                    withAnimation(reduceMotion ? nil : SaumMotion.snappy) { showLimitEditor.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Text(state.t("battery.limit.adjust"))
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(editorExpanded ? 180 : 0))
                    }
                }
                .compactPillButton(editorExpanded ? .prominent : .neutral)
                .accessibilityValue(state.t(editorExpanded ? "common.expanded" : "common.collapsed"))

                let modes = HStack(spacing: 10) {
                    dischargeToggle
                    Toggle(state.t(state.isTopUpActive ? "battery.action.stop_topup" : "battery.action.topup"), isOn: Binding(
                        get: { state.isTopUpActive }, set: { pendingChange = .topUp($0) }
                    ))
                    .toggleStyle(.button)
                    .tint(state.isTopUpActive ? Color.accentColor : nil)
                    .disabled(state.isApplyingBattery || state.isManagingHelper || state.isAlDenteRunning || (!state.isTopUpActive && !bat.isExternalConnected))
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        adjust
                        Spacer(minLength: 0)
                        modes
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        adjust
                        modes
                    }
                }
                .buttonBorderShape(.capsule)
                .font(.callout.weight(.medium))

                if editorExpanded {
                    VStack(alignment: .leading, spacing: 10) {
                        Divider()

                        HStack(spacing: 10) {
                            Slider(
                                value: Binding(
                                    get: { Double(draftChargeLimitPercent) },
                                    set: { value in
                                        let limit = Int(value.rounded())
                                        guard limit != draftChargeLimitPercent else { return }
                                        draftChargeLimitPercent = limit
                                        if !chargeLimitChangesHardware { state.prefs.chargeLimitPercent = limit }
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

                            HStack(spacing: 10) {
                                ForEach([80, 85, 90], id: \.self) { preset in
                                    Button("\(preset)%") {
                                        withAnimation(reduceMotion ? nil : SaumMotion.snappy) {
                                            draftChargeLimitPercent = preset
                                            if !chargeLimitChangesHardware { state.prefs.chargeLimitPercent = preset }
                                        }
                                    }
                                    .monospacedDigit()
                                    .compactPillButton(draftChargeLimitPercent == preset ? .prominent : .neutral)
                                }
                            }
                        }
                        if chargeLimitChangesHardware, draftChargeLimitPercent != state.prefs.chargeLimitPercent {
                            Button(state.t("common.confirm"), action: confirmChargeLimit)
                                .compactPillButton(.prominent)
                                .disabled(state.systemProfileBusy)
                        }

                        if state.prefs.chargeLimitEnabled {
                            let resumePct = max(20, draftChargeLimitPercent - state.prefs.chargeHysteresisPercent)
                            Text(state.f("battery.limit.hysteresis_fmt", draftChargeLimitPercent, resumePct))
                                .font(.subheadline)
                                .foregroundStyle(BatteryInk.caption)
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
                .foregroundStyle(BatteryInk(tint: state.batteryActionIsError ? SaumPalette.critical : SaumPalette.normal))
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
                    .foregroundStyle(BatteryInk.caption)
                    .accessibilityAddTraits(.isHeader)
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
        let lowHealth = bat.rawHealthPercent < 80
        let healthFormat = lowHealth && bat.rawHealthPercent.rounded() == 80 ? "<%.0f%%" : "%.0f%%"
        let healthTint = lowHealth ? SaumPalette.warning : SaumPalette.normal
        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("battery.health.title"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BatteryInk.caption)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    healthSummaryTile(
                        title: state.t("battery.health.short_health"), value: hasRawHealth ? String(format: healthFormat, bat.rawHealthPercent.rounded()) : "—",
                        symbol: hasRawHealth && lowHealth ? "exclamationmark.triangle.fill" : "heart.fill", tint: hasRawHealth ? healthTint : BatteryInk.caption
                    )
                    healthSummaryTile(title: state.t("battery.health.cycles"), value: "\(bat.cycleCount)", symbol: "arrow.triangle.2.circlepath")
                    healthSummaryTile(title: state.t("battery.health.temp"), value: bat.batteryTempC.map { PopoverTemperatureFormatter.format($0) } ?? "—", symbol: "thermometer.medium")
                }
                Button {
                    withAnimation(reduceMotion ? nil : SaumMotion.smooth) {
                        state.prefs.batteryShowDetailedStats.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(BatteryInk.caption)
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
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                        detailSeparator
                        detailRow(state.t("battery.health.design_cap"), hasDesign ? state.f("unit.capacity_fmt", bat.designCapacityMah, "100%") : "—")
                        detailRow(state.t("battery.health.raw_max"), hasRawHealth ? state.f("unit.capacity_health_fmt", bat.rawMaxCapacityMah, bat.rawHealthPercent) : "—")
                        detailRow(state.t("battery.health.macos_nominal"), hasNominalHealth ? state.f("unit.capacity_health_fmt", bat.nominalMaxCapacityMah, bat.nominalHealthPercent) : "—")
                        if let mins = bat.timeRemainingMinutes {
                            detailRow(state.t("battery.health.time_remaining"), SaumFormat.duration(TimeInterval(mins * 60), language: state.language))
                        }
                        if let serial = bat.batterySerial {
                            detailRow(state.t("battery.health.serial"), serial)
                        }
                        detailSeparator
                        detailRow(state.t("battery.elec.current"), state.f("unit.current_fmt", Double(bat.batteryAmperageMa) / 1000.0))
                        detailRow(state.t("battery.elec.voltage"), state.f("unit.voltage_fmt", Double(bat.batteryVoltageMv) / 1000.0))
                        detailRow(state.t("battery.elec.power"), bat.batteryPowerW.map { state.f("unit.power_fmt", $0) } ?? "—")
                        detailRow(state.t("battery.elec.system_load"), bat.systemPowerW.map { state.f("unit.power_fmt", $0) } ?? "—")
                        detailRow(state.t("battery.elec.low_power"), bat.isLowPowerModeEnabled ? state.t("battery.elec.low_power_on") : state.t("battery.elec.low_power_off"))
                        if bat.isExternalConnected {
                            detailSeparator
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
                    .padding(.horizontal, 6)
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
        case .limitPercent(_, _): return state.t("common.confirm")
        case .topUp(let enabled):
            return state.t(enabled ? "battery.action.topup" : "battery.action.stop_topup")
        case .discharge(let enabled):
            return state.t(enabled ? "battery.action.discharge" : "battery.action.stop_discharge")
        }
    }

    private func confirmChargeLimit() {
        guard chargeLimitChangesHardware else { return }
        pendingChange = .limitPercent(from: state.prefs.chargeLimitPercent, to: draftChargeLimitPercent)
    }

    private func healthSummaryTile(title: String, value: String, symbol: String, tint: Color = BatteryInk.caption) -> some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
        let wash = LinearGradient(colors: [tint.opacity(0.10), tint.opacity(0.03)], startPoint: .top, endPoint: .bottom)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(BatteryInk.caption)
            HStack(spacing: 4) {
                Text(value)
                    .font(.title2.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: symbol)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(BatteryInk(tint: tint))
                    .frame(width: 14)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(wash))
        .overlay(
            shape.strokeBorder(
                colorSchemeContrast == .increased ? Color.primary.opacity(0.76) : Color(nsColor: .separatorColor),
                lineWidth: colorSchemeContrast == .increased ? SaumStroke.increased : SaumStroke.hairline
            )
        )
        .accessibilityElement(children: .combine)
    }

    private var detailSeparator: some View {
        Divider().padding(.vertical, 2).gridCellUnsizedAxes(.horizontal)
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(BatteryInk.caption)
                .fixedSize()
            Text(value)
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .textSelection(.enabled)
        }
    }
}

private struct ChargeReadout: View, Equatable {
    let percent: Int
    var body: some View {
        Text("\(percent)%")
            .font(.largeTitle.weight(.semibold))
            .fontDesign(.rounded)
            .monospacedDigit()
            .appleNumericRoll(value: Double(percent))
            .fixedSize()
    }
}

private struct ChargeGauge: View, Equatable {
    let percent: Int
    let tint: Color
    let limit: Int?
    let dark: Bool
    let contrast: Bool
    let reduceMotion: Bool

    var body: some View {
        let tickWidth: CGFloat = contrast ? 6 : 4
        let fraction = CGFloat(min(100, max(0, percent))) / 100
        let glint = LinearGradient(colors: [.white.opacity(0.48), .clear, .black.opacity(0.12)], startPoint: .top, endPoint: .bottom)
        return GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(contrast ? 0.18 : 0.09))
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(LinearGradient(colors: [tint.opacity(0.78), tint], startPoint: .leading, endPoint: .trailing))
                            .overlay(Capsule().strokeBorder(glint, lineWidth: SaumStroke.regular))
                            .frame(width: width * fraction)
                    }
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(contrast ? 0.42 : 0.10), lineWidth: contrast ? SaumStroke.increased : SaumStroke.hairline))
                    .frame(height: 10)
                if let limit {
                    let center = (width * CGFloat(limit) / 100).rounded()
                    Capsule()
                        .fill(dark ? Color.white : Color.black)
                        .overlay(Capsule().strokeBorder(dark ? Color.black : Color.white, lineWidth: SaumStroke.regular))
                        .frame(width: tickWidth, height: 16)
                        .offset(x: max(0, min(width - tickWidth, center - tickWidth / 2)))
                }
            }
            .frame(height: 16)
        }
        .frame(height: 16)
        .animation(reduceMotion ? nil : SaumMotion.metric, value: percent)
        .animation(reduceMotion ? nil : SaumMotion.panel, value: limit)
        .accessibilityHidden(true)
    }
}

private struct BatteryHighEnergyAppsSection: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let intensityLevels = Array(HighEnergyThreshold.allCases.enumerated())

    var body: some View {
        let items = state.highEnergyApps
        let thresholdValue = state.prefs.highEnergyThreshold.impactThreshold
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(state.t("battery.energy.title"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BatteryInk.caption)
                    .accessibilityAddTraits(.isHeader)
                if !items.isEmpty {
                    StatusBadge(text: "\(items.count)", color: BatteryInk.caption)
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
                HStack(spacing: 6) {
                    if state.processTreeRoots.isEmpty {
                        if reduceMotion {
                            Image(systemName: "hourglass").accessibilityHidden(true)
                        } else {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                        }
                        Text(state.t("footer.sampling"))
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(BatteryInk(tint: SaumPalette.normal))
                            .accessibilityHidden(true)
                        Text(state.f("battery.energy.empty_fmt", thresholdValue)).monospacedDigit()
                    }
                }
                .font(.callout)
                .foregroundStyle(BatteryInk.caption)
                .padding(.vertical, 4)
            } else {
                VStack(spacing: 6) {
                    ForEach(items, id: \.id) { item in
                        Button {
                            state.inspectProcessTree(pid: item.pid)
                        } label: {
                            HStack(spacing: 8) {
                                ProcessIconView(executablePath: item.executablePath, size: 20)
                                    .clipShape(RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous))
                                    .accessibilityHidden(true)
                                Text(item.displayName)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if item.isSystemService {
                                    StatusBadge(text: state.t("battery.energy.system_badge"), color: BatteryInk.caption)
                                }
                                Spacer(minLength: 0)
                                HStack(spacing: 6) {
                                    energyIndicator(item.energyImpact)
                                    Text(state.f("battery.energy.impact_fmt", item.energyImpact))
                                        .font(.callout.weight(.semibold))
                                        .fontDesign(.rounded)
                                        .monospacedDigit()
                                        .foregroundStyle(.primary)
                                        .frame(minWidth: 46, alignment: .trailing)
                                }
                                .fixedSize()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(BatteryInk.caption)
                                    .frame(width: 10, height: 20)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .interactiveRow(cornerRadius: SaumRadius.row)
                        }
                        .buttonStyle(.plain)
                        if item.id != items.last?.id {
                            Divider().padding(.leading, 36)
                        }
                    }
                }
            }
        }
    }

    private func energyIndicator(_ score: Double) -> some View {
        let tint = score >= HighEnergyThreshold.high.impactThreshold ? SaumPalette.warning : BatteryInk.caption
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(Self.intensityLevels, id: \.element.id) { index, level in
                Capsule()
                    .fill(BatteryInk(tint: tint))
                    .opacity(score >= level.impactThreshold ? 1 : 0.20)
                    .frame(width: 3, height: CGFloat(4 + 3 * index))
            }
        }
        .accessibilityHidden(true)
    }

    private func thresholdMenuToggle(_ threshold: HighEnergyThreshold, titleKey: String) -> some View {
        Toggle(state.t(titleKey), isOn: Binding(
            get: { state.prefs.highEnergyThreshold == threshold },
            set: { if $0 { state.prefs.highEnergyThreshold = threshold } }
        ))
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

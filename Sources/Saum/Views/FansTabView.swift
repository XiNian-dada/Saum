import AppKit
import SwiftUI
import SaumCore

struct FansTabView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var syncAllFans = true
    @State private var sharedTargetRPM: Double = 2400.0
    @State private var draftRPMByIndex: [Int: Double] = [:]
    @State private var isEditingManual = false
    @State private var pendingChange: FanChange?
    @State private var draftCurvePreferences = UserPreferences()

    private enum FanChange {
        case request(FanControlRequest)
        case targets([(fanIndex: Int, rpm: Double)])
        case curve(Bool)
        case curvePreferences(before: UserPreferences, after: UserPreferences)
    }

    private var hasManualOverride: Bool { state.hasManualFans && !state.isFanCurveDrivingFans }
    private var showingManualEditor: Bool { hasManualOverride || isEditingManual }
    private var controlsBusy: Bool { state.isApplyingFan || state.isManagingHelper || state.isRefreshingSystemProfile || state.systemProfileBusy }

    private var syncedRPMRange: ClosedRange<Double>? {
        guard validRanges, let minimum = state.fans.map(\.minRPM).max(), let maximum = state.fans.map(\.maxRPM).min(),
              maximum > max(1, minimum) else { return nil }
        return max(1, minimum)...maximum
    }

    private var sharedRange: ClosedRange<Double>? {
        syncAllFans || state.fans.count == 1 ? syncedRPMRange : nil
    }

    private var validRanges: Bool {
        !state.fans.isEmpty && state.fans.allSatisfy {
            FanRPM.hasRange($0) && ($0.mode != .manual || FanRPM.isReading($0.targetRPM))
        }
    }

    private var fansHaveDifferentRanges: Bool {
        guard let first = state.fans.first else { return false }
        return state.fans.dropFirst().contains { $0.minRPM != first.minRPM || $0.maxRPM != first.maxRPM }
    }

    var body: some View {
        VStack(spacing: SaumSpace.section) {
            if state.fans.isEmpty {
                SurfaceCard(padding: 16) {
                    ContentUnavailableView(state.t("fans.not_present"), systemImage: "fan.slash")
                        .frame(maxWidth: .infinity)
                }
            } else {
                unifiedFansTelemetryCard
                if validRanges {
                    controlCard
                } else {
                    SurfaceCard {
                        Text(state.t("error.helper.fan_targets")).font(.callout)
                    }
                }
                if !state.isSMCHelperInstalled || state.helperNeedsUpgrade {
                    HardwareHelperPrompt(state: state, missingHint: "fans.helper.missing_subtitle")
                        .transition(reduceMotion ? .opacity : .appleReveal)
                }
                autoCurveCard
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.hasManualFans)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: isEditingManual)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.isSMCHelperInstalled)
        .onAppear {
            draftCurvePreferences = state.prefs
            if !isEditingManual { syncDraftsFromHardware() }
            state.motionBindings?.fanDraft = MotionFanDraft(
                custom: enterCustomEditing, preset: stagePresetPercent, cancel: cancelDraftEditing,
                synced: syncBinding, shared: sharedRPMBinding, individual: $draftRPMByIndex, editing: $isEditingManual
            )
        }
        .onDisappear {
            state.motionBindings?.fanDraft = nil
            pendingChange = nil
        }
        .onChange(of: state.fans) { previous, current in
            let sameRanges = previous.elementsEqual(current) {
                $0.index == $1.index && $0.minRPM == $1.minRPM && $0.maxRPM == $1.maxRPM
            }
            if !sameRanges {
                pendingChange = nil
                cancelDraftEditing()
            } else if !state.hasManualFans && previous.contains(where: { $0.mode == .manual }) && !state.prefs.fanAutoCurveEnabled {
                pendingChange = nil
                cancelDraftEditing()
            } else if state.hasManualFans && !previous.elementsEqual(current, by: { $0.mode == $1.mode && $0.targetRPM == $1.targetRPM }) {
                // Live curve changes must not overwrite a manual draft.
                if !isEditingManual || (hasManualOverride && !hasPendingManualChanges) {
                    cancelDraftEditing()
                }
            }
        }
        .onChange(of: state.prefs.fanAutoCurveEnabled) { _, _ in
            pendingChange = nil
            draftCurvePreferences = state.prefs
            cancelDraftEditing()
        }
        .onChange(of: curveValues(state.prefs)) { _, _ in draftCurvePreferences = state.prefs }
        .onChange(of: state.isPopoverOpen && state.selectedTab == .fans) { _, active in
            if !active { pendingChange = nil }
        }
        .confirmationDialog(
            state.t("fans.confirm.title"),
            isPresented: Binding(get: { pendingChange != nil }, set: { if !$0 { pendingChange = nil } }),
            titleVisibility: .visible,
            presenting: pendingChange
        ) { change in
            Button(confirmationAction(change)) {
                guard canConfirm(change) else { return }
                switch change {
                case .request(let request): state.applyFanRequest(request)
                case .targets(let targets): state.applyFanTargets(targets)
                case .curve(let enabled): state.setFanCurveEnabled(enabled)
                case .curvePreferences(_, let after): saveCurvePreferences(after)
                }
            }
            .disabled(!canConfirm(change))
            Button(state.t("common.cancel"), role: .cancel) { pendingChange = nil }
        } message: { change in
            Text(confirmationMessage(change)).monospacedDigit()
        }
    }

    private func canConfirm(_ change: FanChange) -> Bool {
        guard state.isPopoverOpen, state.selectedTab == .fans, !controlsBusy, state.hardwareControlEnabled, !state.fans.isEmpty else { return false }
        switch change {
        case .request(.restoreAuto): return state.hasManualFans
        case .curve(let enabled): return enabled != state.prefs.fanAutoCurveEnabled && (!enabled || (state.helperIsReady && validRanges))
        case .request(.setTargetRPM(_, let rpm)):
            return !state.helperNeedsUpgrade && hasPendingManualChanges && state.fans.allSatisfy { draftRPM(for: $0) == rpm }
        case .targets(let targets):
            return !state.helperNeedsUpgrade && hasPendingManualChanges && state.fans.elementsEqual(targets) {
                $0.index == $1.fanIndex && draftRPM(for: $0) == $1.rpm
            }
        case .curvePreferences(let before, let after):
            return state.helperIsReady && validRanges && state.prefs.fanAutoCurveEnabled && hasPendingCurvePreferenceChanges
                && curveValues(before) == curveValues(state.prefs) && curveValues(after) == curveValues(draftCurvePreferences)
        }
    }

    private func confirmationAction(_ change: FanChange) -> String {
        switch change {
        case .request(.restoreAuto), .curve(false): state.t("fans.restore_auto")
        case .curve(true): state.t("common.confirm")
        case .request(.setTargetRPM), .targets, .curvePreferences(_, _): state.t("fans.control.apply")
        }
    }

    private func confirmationMessage(_ change: FanChange) -> String {
        switch change {
        case .request(.restoreAuto), .curve(false): return state.t("fans.confirm.restore")
        case .curve(true): return state.t("fans.confirm.curve")
        case .request(.setTargetRPM(_, let rpm)):
            return state.t("fans.confirm.manual") + "\n" + state.f("fans.control.pending_rpm_fmt", rpm)
        case .targets(let targets):
            let speeds = targets.compactMap { target -> String? in
                guard let fan = state.fans.first(where: { $0.index == target.fanIndex }) else { return nil }
                return fan.localizedName(totalFans: state.fans.count, language: state.language) + " · " + state.f("unit.rpm_fmt", target.rpm)
            }
            return ([state.t("fans.confirm.manual")] + speeds).joined(separator: "\n")
        case .curvePreferences(let before, let after): return curveSummary(before) + "\n→\n" + curveSummary(after)
        }
    }

    private var hasPendingManualChanges: Bool {
        guard isEditingManual, validRanges, draftRPMByIndex.values.allSatisfy(FanRPM.isReading) else { return false }
        if !hasManualOverride || state.prefs.fanAutoCurveEnabled { return true }
        return state.fans.contains { fan in
            fan.mode != .manual || fan.targetRPM.rounded() != draftRPM(for: fan)
        }
    }

    private func draftRPM(for fan: FanInfo) -> Double {
        if let range = sharedRange {
            return SMCClient.clampRPM(sharedTargetRPM, min: range.lowerBound, max: range.upperBound).rounded()
        }
        let draft = draftRPMByIndex[fan.index] ?? fan.targetRPM
        return SMCClient.clampRPM(FanRPM.isReading(draft) ? draft : fan.minRPM, min: fan.minRPM, max: fan.maxRPM).rounded()
    }

    private var unifiedFansTelemetryCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: SaumSpace.md) {
                    Text(state.t(state.isFanCurveDrivingFans ? "fans.mode_status.saum_curve" :
                                 (state.hasManualFans ? "fans.mode_status.manual" : "fans.mode_status.auto")))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: SaumSpace.xs)
                    if let temp = state.vitals?.socPeakTempC, temp.isFinite {
                        let tier = ThermalSeverityTier.evaluate(celsius: temp)
                        let color = tier == .critical ? SaumPalette.critical : (tier == .warning ? SaumPalette.warning : Color.readableSecondary)
                        HStack(spacing: SaumSpace.xs) {
                            if tier == .critical || tier == .warning {
                                Image(systemName: "thermometer.high").foregroundStyle(color)
                            }
                            Text(state.f("fans.soc_temp_fmt", PopoverTemperatureFormatter.format(temp)))
                                .foregroundStyle(contrast == .increased ? Color.primary : Color.readableSecondary)
                                .fontDesign(.rounded).monospacedDigit()
                        }
                        .font(.subheadline.weight(.medium))
                        .fixedSize()
                    }
                }
                if state.fans.count == 2 {
                    HStack(alignment: .top, spacing: SaumSpace.md) {
                        FanReadout(state: state, fan: state.fans[0])
                        Divider()
                        FanReadout(state: state, fan: state.fans[1])
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 10) {
                        ForEach(state.fans) { fan in
                            FanReadout(state: state, fan: fan)
                            if fan.id != state.fans.last?.id { Divider() }
                        }
                    }
                }
                if hasManualOverride {
                    Divider()
                    HStack(spacing: SaumSpace.md) {
                        Text(state.t("fans.manual_banner.subtitle"))
                            .readableSecondaryText()
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button(state.t("fans.restore_auto")) {
                            pendingChange = .request(.restoreAuto(fanIndex: nil))
                        }
                        .compactPillButton(.prominent)
                        .fixedSize()
                        .disabled(controlsBusy)
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
    }

    private var controlCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: SaumSpace.section) {
                HStack {
                    Text(state.t("fans.control.title"))
                        .font(.callout.weight(.semibold))
                    Spacer()
                    if !showingManualEditor {
                        Text(state.t(state.isFanCurveDrivingFans ? "fans.mode_status.saum_curve" : "fans.control.auto_badge"))
                            .font(.subheadline.weight(.medium)).foregroundStyle(Color.readableSecondary)
                            .transition(reduceMotion ? .opacity : .appleControlSwap)
                    } else if state.fans.count > 1 && syncedRPMRange != nil {
                        Toggle(state.t("fans.control.sync_all"), isOn: syncBinding)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.callout)
                            .disabled(controlsBusy)
                            .transition(reduceMotion ? .opacity : .appleControlSwap)
                    }
                }
                if !showingManualEditor && !state.isFanCurveDrivingFans {
                    Text(state.t("fans.control.auto_hint"))
                        .readableSecondaryText()
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(reduceMotion ? .opacity : .appleControlSwap)
                }
                VStack(spacing: SaumSpace.sm) {
                    presetButtonsGrid
                    if !showingManualEditor {
                        Button(action: enterCustomEditing) {
                            Text(state.t("fans.control.custom"))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(controlsBusy)
                        .transition(reduceMotion ? .opacity : .appleControlSwap)
                    }
                }
                if showingManualEditor {
                    Divider()
                    if let range = sharedRange {
                        let rpm = SMCClient.clampRPM(sharedTargetRPM, min: range.lowerBound, max: range.upperBound).rounded()
                        let span = max(1.0, range.upperBound - range.lowerBound)
                        let pct = min(100, max(0, ((rpm - range.lowerBound) / span * 100.0).rounded()))
                        let isAtMin = rpm <= range.lowerBound + 1
                        VStack(alignment: .leading, spacing: SaumSpace.xs) {
                            HStack(alignment: .firstTextBaseline, spacing: SaumSpace.xs) {
                                Text(isAtMin ? state.t("fans.control.min_manual") : (pct / 100).formatted(.percent))
                                    .font(.callout.weight(.medium)).fontDesign(.rounded).monospacedDigit()
                                Spacer(minLength: SaumSpace.xs)
                                sliderTarget(rpm, pending: hasPendingManualChanges)
                            }
                            Slider(value: sharedRPMBinding, in: range, step: min(25, range.upperBound - range.lowerBound))
                                .labelsHidden()
                                .accessibilityLabel(state.t("fans.control.all_target"))
                                .accessibilityValue(state.f("unit.rpm_fmt", rpm))
                                .disabled(controlsBusy)
                            Text(syncedScaleNote(range: range))
                                .readableSecondaryNumericText(font: .caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .transition(reduceMotion ? .opacity : .appleControlSwap)
                    } else {
                        VStack(spacing: SaumSpace.md) {
                            ForEach(state.fans) { fan in individualSlider(fan) }
                        }
                        .transition(reduceMotion ? .opacity : .appleControlSwap)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: SaumSpace.md) {
                            Spacer(minLength: 8)
                            if !hasManualOverride {
                                Button(state.t("fans.control.cancel")) { cancelDraftEditing() }
                                    .compactPillButton(.neutral)
                                    .disabled(controlsBusy)
                            }
                            Button { applySliders() } label: {
                                HStack(spacing: 5) {
                                    if state.isApplyingFan {
                                        ProgressView().controlSize(.mini).accessibilityHidden(true)
                                    }
                                    Text(state.t("fans.control.apply"))
                                }
                            }
                            .compactPillButton(hasPendingManualChanges ? .prominent : .neutral)
                            .disabled(controlsBusy || state.helperNeedsUpgrade || !hasPendingManualChanges)
                        }
                        if !state.isSMCHelperInstalled {
                            Text(state.t("fans.helper.note_prompt"))
                                .readableSecondaryText(font: .caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .transition(reduceMotion ? .opacity : .appleControlSwap)
                }
                if state.helperIsReady {
                    Divider()
                    HardwareHelperReadyRow(state: state)
                }
                if let msg = state.fanActionMessage {
                    HStack(alignment: .firstTextBaseline, spacing: SaumSpace.sm) {
                        if state.fanActionIsError {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(SaumPalette.critical)
                                .accessibilityHidden(true)
                        }
                        Text(msg)
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(state.fanActionIsError ? Color.primary : Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.snappy, value: syncAllFans)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: showingManualEditor)
    }

    private func sliderTarget(_ rpm: Double, pending: Bool) -> some View {
        Text(state.f(pending ? "fans.control.pending_rpm_fmt" : "fans.control.active_rpm_fmt", rpm))
            .font(.callout.weight(.semibold)).fontDesign(.rounded)
            .appleNumericRoll(value: rpm)
            .fixedSize()
    }

    private func individualSlider(_ fan: FanInfo) -> some View {
        let name = fan.localizedName(totalFans: state.fans.count, language: state.language)
        let rpm = draftRPM(for: fan)
        let minimum = max(1, fan.minRPM)
        let atMinimum = rpm <= minimum + 1
        let pending = isEditingManual && (fan.mode != .manual || fan.targetRPM.rounded() != rpm || state.prefs.fanAutoCurveEnabled)
        return VStack(alignment: .leading, spacing: SaumSpace.xs) {
            HStack(alignment: .firstTextBaseline, spacing: SaumSpace.xs) {
                Text(name).font(.callout.weight(.medium)).monospacedDigit()
                Spacer(minLength: SaumSpace.xs)
                sliderTarget(rpm, pending: pending)
            }
            Slider(value: Binding(
                get: { draftRPM(for: fan) },
                set: { value in
                    draftRPMByIndex[fan.index] = value
                    isEditingManual = true
                }
            ), in: minimum...fan.maxRPM, step: min(50, fan.maxRPM - minimum))
            .labelsHidden()
            .accessibilityLabel(name)
            .accessibilityValue(state.f("unit.rpm_fmt", rpm))
            .disabled(controlsBusy)
            if atMinimum {
                Text(state.t("fans.control.min_manual"))
                    .readableSecondaryText(font: .caption)
            }
        }
    }

    private var presetButtonsGrid: some View {
        let presets = [35, 60, 85, 100]
        let range = sharedRange
        let selected = showingManualEditor ? presets.first { pct in
            state.fans.allSatisfy { fan in
                guard isEditingManual || fan.mode == .manual else { return false }
                let target = isEditingManual ? draftRPM(for: fan) : fan.targetRPM.rounded()
                let expected = FanCurveController.rpmForPercent(Double(pct), min: range?.lowerBound ?? fan.minRPM, max: range?.upperBound ?? fan.maxRPM)
                return target == expected.rounded()
            }
        } : nil
        return HStack(spacing: SaumSpace.sm) {
            ForEach(presets, id: \.self) { pct in
                let label = pct == 100 ? state.t("fans.control.max") : (Double(pct) / 100).formatted(.percent)
                FanPresetButton(label: label, selected: selected == pct) {
                    stagePresetPercent(Double(pct))
                }
                .disabled(controlsBusy)
            }
        }
    }

    private func syncedScaleNote(range: ClosedRange<Double>) -> String {
        let key = state.fans.count <= 1 ? "fans.control.single_scale_note_fmt"
            : fansHaveDifferentRanges ? "fans.control.synced_diff_max_note_fmt" : "fans.control.synced_scale_note_fmt"
        return state.f(key, range.lowerBound, range.upperBound)
    }

    private var autoCurveCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(state.t("fans.curve.title"))
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Toggle(
                        state.t("fans.curve.enable"),
                        isOn: Binding(
                            get: { state.prefs.fanAutoCurveEnabled },
                            set: { enabled in
                                if enabled != state.prefs.fanAutoCurveEnabled { pendingChange = .curve(enabled) }
                            }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.callout)
                    .disabled(controlsBusy || ((!state.helperIsReady || !validRanges) && !state.prefs.fanAutoCurveEnabled))
                }
                if !state.helperIsReady {
                    Text(state.t("fans.curve.requires_helper")).readableSecondaryText()
                } else if validRanges {
                    VStack(alignment: .leading, spacing: 10) {
                        Divider()
                        let curve = FanCurveController.normalizedParameters(
                            startTempC: draftCurvePreferences.fanCurveStartTempC, highTempC: draftCurvePreferences.fanCurveHighTempC,
                            highPercent: draftCurvePreferences.fanCurveHighPercent)
                        thermalCurve(start: curve.startTempC, high: curve.highTempC, percent: curve.highPercent)
                        let startLabel = state.f("fans.curve.start_temp_fmt", PopoverTemperatureFormatter.format(curve.startTempC))
                        curveSlider(startLabel, parameter: curveParameterName(startLabel), spokenValue: PopoverTemperatureFormatter.format(curve.startTempC),
                                    value: curveBinding(\.fanCurveStartTempC, range: 50...85, adjustsStart: true), range: 50...85)
                        let highLabel = state.f("fans.curve.high_temp_fmt", PopoverTemperatureFormatter.format(curve.highTempC))
                        curveSlider(highLabel, parameter: curveParameterName(highLabel), spokenValue: PopoverTemperatureFormatter.format(curve.highTempC),
                                    value: curveBinding(\.fanCurveHighTempC, range: max(60, curve.startTempC + 5)...100), range: max(60, curve.startTempC + 5)...100)
                        let percentLabel = state.f("fans.curve.high_pct_fmt", curve.highPercent)
                        curveSlider(percentLabel, parameter: curveParameterName(percentLabel), spokenValue: (curve.highPercent / 100).formatted(.percent),
                                    value: curveBinding(\.fanCurveHighPercent, range: 35...100), range: 35...100, step: 5)
                        if state.prefs.fanAutoCurveEnabled, hasPendingCurvePreferenceChanges {
                            Button(state.t("fans.control.apply"), action: { pendingChange = .curvePreferences(before: state.prefs, after: draftCurvePreferences) })
                                .compactPillButton(.prominent)
                                .disabled(controlsBusy)
                        }
                        Text(state.f("fans.curve.hysteresis_note_fmt", PopoverTemperatureFormatter.format(FanCurveController.recoveryTempC(startTempC: curve.startTempC))))
                            .readableSecondaryNumericText()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .disabled(controlsBusy)
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.fanAutoCurveEnabled)
    }

    private func thermalCurve(start: Double, high: Double, percent: Double) -> some View {
        let temperature = (state.vitals?.socPeakTempC).flatMap { $0.isFinite ? $0 : nil }
        let ticks = [25.0, 50, 75, 100].map { pct -> (Double, String) in
            let speeds = FanCurveController.targets(for: state.fans, percent: pct).map { $0.rpm.rounded() }
            guard let low = speeds.min(), let top = speeds.max() else { return (pct, "") }
            let prefix = low < top ? String(format: "%.0f–", low) : ""
            return (pct, prefix + state.f("unit.rpm_fmt", top))
        }
        let target = temperature.flatMap { temp -> Double? in
            switch FanCurveController.evaluate(
                tempC: temp, startTempC: start, highTempC: high, highPercent: percent,
                isCurrentlyManual: state.hasManualFans, lastAppliedPercent: state.lastCurveAppliedPercent
            ) {
            case .setPercent(let value): return value
            case .keepCurrent: return state.isFanCurveDrivingFans ? state.lastCurveAppliedPercent : nil
            case .restoreAuto: return nil
            }
        }.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil }
        return VStack(spacing: SaumSpace.xs) {
            if let temperature {
                HStack(alignment: .firstTextBaseline) {
                    Text(state.f("fans.soc_temp_fmt", PopoverTemperatureFormatter.format(temperature)))
                    Spacer(minLength: SaumSpace.xs)
                    if let target {
                        Text(state.t("fans.target_label"))
                        Text(target / 100, format: .percent.precision(.fractionLength(0)))
                            .appleNumericRoll(value: target.rounded())
                    } else {
                        Text(state.t(hasManualOverride ? "fans.mode.manual" : "fans.control.auto_badge"))
                    }
                }
                .font(.subheadline.weight(.medium)).fontDesign(.rounded).monospacedDigit()
                .accessibilityElement(children: .combine)
            }
            FanCurvePlot(start: start, high: high, percent: percent, temperature: temperature, target: target, ticks: ticks)
                .frame(height: 112)
                .accessibilityLabel(state.t("fans.curve.title"))
                .accessibilityValue(ticks.map { ($0.0 / 100).formatted(.percent) + " · " + $0.1 }.joined(separator: ", "))
        }
    }
    private var hasPendingCurvePreferenceChanges: Bool { curveValues(draftCurvePreferences) != curveValues(state.prefs) }
    private func curveValues(_ prefs: UserPreferences) -> [Double] {
        [prefs.fanCurveStartTempC, prefs.fanCurveHighTempC, prefs.fanCurveHighPercent]
    }
    private func saveCurvePreferences(_ draft: UserPreferences) {
        var next = state.prefs
        next.fanCurveStartTempC = draft.fanCurveStartTempC
        next.fanCurveHighTempC = draft.fanCurveHighTempC
        next.fanCurveHighPercent = draft.fanCurveHighPercent
        state.prefs = next
    }
    private func curveBinding(_ keyPath: WritableKeyPath<UserPreferences, Double>, range: ClosedRange<Double>, adjustsStart: Bool = false) -> Binding<Double> {
        Binding(get: { min(range.upperBound, max(range.lowerBound, draftCurvePreferences[keyPath: keyPath])) }, set: { value in
            var next = draftCurvePreferences
            next[keyPath: keyPath] = value
            if adjustsStart { next.fanCurveHighTempC = min(100, max(next.fanCurveHighTempC, max(60, value + 5))) }
            draftCurvePreferences = next
            if !state.prefs.fanAutoCurveEnabled || !state.hardwareControlEnabled || !state.helperIsReady {
                saveCurvePreferences(next)
            }
        })
    }
    private func curveSummary(_ prefs: UserPreferences) -> String {
        [state.f("fans.curve.start_temp_fmt", PopoverTemperatureFormatter.format(prefs.fanCurveStartTempC)),
         state.f("fans.curve.high_temp_fmt", PopoverTemperatureFormatter.format(prefs.fanCurveHighTempC)),
         state.f("fans.curve.high_pct_fmt", prefs.fanCurveHighPercent)].joined(separator: "\n")
    }
    private func curveParameterName(_ label: String) -> String { String(label.prefix(while: { $0 != ":" && $0 != "：" })) }
    private func curveSlider(_ label: String, parameter: String, spokenValue: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double = 1) -> some View {
        VStack(alignment: .leading, spacing: SaumSpace.xs) {
            Text(label).font(.callout).fontDesign(.rounded).monospacedDigit().accessibilityHidden(true)
            Slider(value: value, in: range, step: step)
                .labelsHidden()
                .accessibilityLabel(parameter)
                .accessibilityValue(spokenValue)
        }
    }
    private var sharedRPMBinding: Binding<Double> {
        Binding(get: {
            guard let range = syncedRPMRange else { return sharedTargetRPM }
            return SMCClient.clampRPM(sharedTargetRPM, min: range.lowerBound, max: range.upperBound)
        }, set: { rpm in
            stageSharedRPM(rpm)
        })
    }
    private var syncBinding: Binding<Bool> {
        Binding(get: { syncAllFans }, set: { enabled in
            guard enabled != syncAllFans, let range = syncedRPMRange, let first = state.fans.first else { return }
            if enabled {
                sharedTargetRPM = SMCClient.clampRPM(draftRPM(for: first), min: range.lowerBound, max: range.upperBound)
            }
            syncAllFans = enabled
            isEditingManual = true
        })
    }

    private func syncDraftsFromHardware() {
        draftRPMByIndex.removeAll(keepingCapacity: true)
        guard let first = state.fans.first, validRanges else { return }
        for fan in state.fans {
            let rpm = FanRPM.isReading(fan.targetRPM) ? fan.targetRPM : fan.minRPM
            draftRPMByIndex[fan.index] = SMCClient.clampRPM(rpm, min: fan.minRPM, max: fan.maxRPM)
        }
        guard let range = syncedRPMRange else {
            syncAllFans = false
            return
        }
        let referenceRPM = state.hasManualFans ? first.targetRPM : first.actualRPM
        let seed = FanRPM.isReading(referenceRPM) ? referenceRPM : range.lowerBound
        sharedTargetRPM = SMCClient.clampRPM(seed, min: range.lowerBound, max: range.upperBound)
        syncAllFans = !state.hasManualFans || state.fans.allSatisfy {
            $0.mode == .manual && $0.targetRPM.rounded() == sharedTargetRPM.rounded()
        }
    }

    private func stageSharedRPM(_ rpm: Double) {
        guard FanRPM.isReading(rpm) else { return }
        isEditingManual = true
        sharedTargetRPM = rpm
        for fan in state.fans { draftRPMByIndex[fan.index] = rpm }
    }

    private func stagePresetPercent(_ pct: Double) {
        if let range = sharedRange {
            stageSharedRPM(FanCurveController.rpmForPercent(pct, min: range.lowerBound, max: range.upperBound))
        } else {
            isEditingManual = true
            for fan in state.fans {
                draftRPMByIndex[fan.index] = FanCurveController.rpmForPercent(pct, min: fan.minRPM, max: fan.maxRPM)
            }
        }
    }

    private func enterCustomEditing() {
        if let range = sharedRange {
            let actual = state.fans.first(where: { FanRPM.isReading($0.actualRPM) && $0.actualRPM >= 100 })?.actualRPM
            let seed = actual ?? FanCurveController.rpmForPercent(35, min: range.lowerBound, max: range.upperBound)
            stageSharedRPM(SMCClient.clampRPM(seed, min: range.lowerBound, max: range.upperBound))
        } else {
            isEditingManual = true
            for fan in state.fans {
                let seed = FanRPM.isReading(fan.actualRPM) && fan.actualRPM >= 100 ? fan.actualRPM : FanCurveController.rpmForPercent(35, min: fan.minRPM, max: fan.maxRPM)
                draftRPMByIndex[fan.index] = SMCClient.clampRPM(seed, min: fan.minRPM, max: fan.maxRPM)
            }
        }
    }

    private func cancelDraftEditing() {
        isEditingManual = false
        syncDraftsFromHardware()
    }

    private func applySliders() {
        guard hasPendingManualChanges, !controlsBusy, !state.helperNeedsUpgrade, let first = state.fans.first else { return }
        let target = draftRPM(for: first)
        if state.fans.allSatisfy({ draftRPM(for: $0) == target }) {
            pendingChange = .request(.setTargetRPM(fanIndex: nil, rpm: target))
        } else {
            pendingChange = .targets(state.fans.map { (fanIndex: $0.index, rpm: draftRPM(for: $0)) })
        }
    }
}

/// Percent represents each fan's own adjustable RPM span. The two maxima can differ.
private struct FanCurvePlot: View {
    let start, high, percent: Double
    let temperature, target: Double?
    let ticks: [(Double, String)]
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let increased = contrast == .increased
        let ink = increased ? Color.primary : Color.readableSecondary
        let floorC = min(30, temperature ?? 30)
        let ceilingC = max(110, temperature ?? 110)
        Canvas { context, size in
            guard size.width >= 48, size.height >= 56 else { return }
            func label(_ value: String) -> (text: GraphicsContext.ResolvedText, size: CGSize) {
                var text = context.resolve(Text(verbatim: value).font(.caption.monospacedDigit()))
                text.shading = .color(ink)
                return (text, text.measure(in: CGSize(width: CGFloat.infinity, height: CGFloat.infinity)))
            }
            let rows = ticks.map { (pct: $0.0, percent: label(($0.0 / 100).formatted(.percent)), rpm: label($0.1)) }
            let percentWidth = ceil(rows.map { $0.percent.size.width }.max() ?? 0) + 14
            let rpmWidth = ceil(rows.map { $0.rpm.size.width }.max() ?? 0) + 14
            let showPercent = size.width >= percentWidth + 96
            let showRPM = showPercent && size.width >= max(360, percentWidth + rpmWidth + 200)
            let left = showPercent ? percentWidth : 10
            let right = showRPM ? rpmWidth : min(26, size.width / 4)
            // Leave the full 7.5 pt beacon inside the plot margins, clear of both label columns.
            let plot = CGRect(x: left, y: 11, width: size.width - left - right, height: size.height - 40)
            func x(_ celsius: Double) -> CGFloat { plot.minX + plot.width * CGFloat((celsius - floorC) / (ceilingC - floorC)) }
            func y(_ pct: Double) -> CGFloat { plot.maxY - plot.height * CGFloat(pct / 100) }
            var grid = Path()
            for row in rows {
                let level = y(row.pct)
                grid.move(to: CGPoint(x: plot.minX, y: level))
                grid.addLine(to: CGPoint(x: plot.maxX, y: level))
                let rowHeight = min(18, plot.height / 4 - 1)
                if showPercent, row.percent.size.height <= rowHeight {
                    context.draw(row.percent.text, at: CGPoint(x: plot.minX - 12, y: level), anchor: .trailing)
                }
                if showRPM, row.rpm.size.height <= rowHeight {
                    context.draw(row.rpm.text, at: CGPoint(x: size.width - 2, y: level), anchor: .trailing)
                }
            }
            var nextLabelX: CGFloat = 2
            for temp in [30.0, 50, 70, 90, 110] {
                grid.move(to: CGPoint(x: x(temp), y: plot.minY))
                grid.addLine(to: CGPoint(x: x(temp), y: plot.maxY))
                let tick = label(PopoverTemperatureFormatter.format(temp))
                let leading = min(size.width - tick.size.width - 2, max(2, x(temp) - tick.size.width / 2))
                guard leading >= nextLabelX, tick.size.height <= 17 else { continue }
                context.draw(tick.text, at: CGPoint(x: leading, y: size.height - 2), anchor: .bottomLeading)
                nextLabelX = leading + tick.size.width + 6
            }
            context.stroke(grid, with: .color(.primary.opacity(increased ? 0.28 : 0.12)), lineWidth: increased ? 1 : SaumStroke.hairline)
            // Preserve the controller's linear ramp and exact knee, even at the shortest 5° interval.
            let origin = CGPoint(x: x(start), y: plot.maxY)
            let onset = CGPoint(x: origin.x, y: y(25))
            let peak = CGPoint(x: x(high), y: y(percent))
            var ramp = Path()
            ramp.move(to: onset)
            ramp.addLine(to: peak)
            ramp.addLine(to: CGPoint(x: plot.maxX, y: peak.y))
            var area = ramp
            area.addLine(to: CGPoint(x: plot.maxX, y: origin.y))
            area.addLine(to: origin)
            area.closeSubpath()
            let fill = Gradient(colors: [.mint.opacity(scheme == .dark ? 0.28 : 0.19), .teal.opacity(0.12), .blue.opacity(0.02)])
            context.fill(area, with: .linearGradient(fill, startPoint: peak, endPoint: CGPoint(x: peak.x, y: origin.y)))
            let gradient = GraphicsContext.Shading.linearGradient(FanSpeedSpectrum.gradient, startPoint: origin, endPoint: CGPoint(x: origin.x, y: plot.minY))
            if increased || scheme == .light {
                let edge = StrokeStyle(lineWidth: increased ? 5 : 3.5, lineCap: .round, lineJoin: .round)
                context.stroke(ramp, with: .color(.primary.opacity(increased ? 1 : 0.22)), style: edge)
            }
            context.stroke(ramp, with: gradient, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            for anchor in [onset, peak] {
                let stop = Path(ellipseIn: CGRect(x: anchor.x - 2.5, y: anchor.y - 2.5, width: 5, height: 5))
                context.fill(stop, with: gradient)
                context.stroke(stop, with: .color(.primary.opacity(increased ? 1 : 0.45)), lineWidth: 1)
            }
            guard let temperature else { return }
            let point = CGPoint(x: x(temperature), y: target.map(y) ?? plot.maxY)
            var guide = Path()
            guide.move(to: CGPoint(x: point.x, y: plot.minY))
            guide.addLine(to: CGPoint(x: point.x, y: plot.maxY))
            context.stroke(guide, with: .color(ink.opacity(increased ? 0.9 : 0.6)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            let dot = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
            let ring = Path(ellipseIn: dot.insetBy(dx: -3, dy: -3))
            context.stroke(ring, with: .color(.primary.opacity(increased ? 0.85 : 0.32)), lineWidth: 1)
            context.fill(Path(ellipseIn: dot), with: .color(target == nil ? Color(nsColor: .controlBackgroundColor) : .accentColor))
            context.stroke(Path(ellipseIn: dot), with: .color(.primary), lineWidth: increased ? 2 : 1)
        }
    }
}

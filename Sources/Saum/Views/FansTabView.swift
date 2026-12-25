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

    private enum FanChange {
        case request(FanControlRequest)
        case targets([(fanIndex: Int, rpm: Double)])
        case curve(Bool)
    }

    private var hasManualOverride: Bool { state.hasManualFans && !state.isFanCurveDrivingFans }
    private var showingManualEditor: Bool { hasManualOverride || isEditingManual }
    private var controlsBusy: Bool { state.isApplyingFan || state.isManagingHelper || state.isRefreshingSystemProfile }

    private var syncedRPMRange: ClosedRange<Double>? {
        guard let minimum = state.fans.map(\.minRPM).max(), let maximum = state.fans.map(\.maxRPM).min(),
              maximum > max(1, minimum) else { return nil }
        return max(1, minimum)...maximum
    }

    private var sharedRange: ClosedRange<Double>? {
        syncAllFans || state.fans.count == 1 ? syncedRPMRange : nil
    }

    private var validRanges: Bool {
        !state.fans.isEmpty && state.fans.allSatisfy {
            $0.minRPM.isFinite && $0.maxRPM.isFinite && $0.maxRPM > max(1, $0.minRPM)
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
            cancelDraftEditing()
        }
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
        }
    }

    private func confirmationAction(_ change: FanChange) -> String {
        switch change {
        case .request(.restoreAuto), .curve(false): state.t("fans.restore_auto")
        case .curve(true): state.t("common.confirm")
        case .request(.setTargetRPM), .targets: state.t("fans.control.apply")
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
        }
    }

    private var hasPendingManualChanges: Bool {
        guard isEditingManual, validRanges else { return false }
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
        return SMCClient.clampRPM(draft, min: fan.minRPM, max: fan.maxRPM).rounded()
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
                    if let temp = state.vitals?.socPeakTempC {
                        let tier = ThermalSeverityTier.evaluate(celsius: temp)
                        let color = tier == .critical ? SaumPalette.critical : (tier == .warning ? SaumPalette.warning : Color.readableSecondary)
                        HStack(spacing: SaumSpace.xs) {
                            if tier == .critical || tier == .warning {
                                Image(systemName: "thermometer.high").foregroundStyle(color)
                            }
                            Text(state.f("fans.soc_temp_fmt", PopoverTemperatureFormatter.format(temp)))
                                .foregroundStyle(contrast == .increased ? Color.primary : Color.readableSecondary)
                                .monospacedDigit()
                        }
                        .font(.subheadline.weight(.medium))
                        .fixedSize()
                    }
                }

                if state.fans.count == 2 {
                    HStack(alignment: .top, spacing: SaumSpace.md) {
                        fanColumn(state.fans[0])
                        Divider()
                        fanColumn(state.fans[1])
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 10) {
                        ForEach(state.fans) { fan in
                            fanColumn(fan)
                            if fan.id != state.fans.last?.id {
                                Divider()
                            }
                        }
                    }
                }

                if hasManualOverride {
                    Divider()
                    HStack(spacing: SaumSpace.md) {
                        Text(state.t("fans.manual_banner.subtitle"))
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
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

    private func fanColumn(_ fan: FanInfo) -> some View {
        let span = max(1.0, fan.maxRPM - fan.minRPM)
        let progress = max(0.0, min(1.0, (fan.actualRPM - fan.minRPM) / span))
        let tint: Color = fan.mode == .manual ? Color.primary : .accentColor

        let name = fan.localizedName(totalFans: state.fans.count, language: state.language)
        let manual = fan.mode == .manual
        return VStack(alignment: .leading, spacing: SaumSpace.sm) {
            HStack(spacing: 5) {
                FanRotorGlyph(
                    rpm: fan.actualRPM,
                    tint: fan.actualRPM >= 100 ? NSColor.controlAccentColor : NSColor.secondaryLabelColor,
                    isAnimating: state.isPopoverOpen && state.selectedTab == .fans && !reduceMotion && fan.actualRPM >= 100
                )
                .frame(width: 13, height: 13)
                .accessibilityHidden(true)
                Text(name)
                    .readableSecondaryNumericText(font: .callout.weight(.medium))
                if !manual && state.fans.count != 2 {
                    Spacer(minLength: SaumSpace.xs)
                    actualSpeed(fan)
                }
            }
            if manual {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: SaumSpace.xs) {
                        speedReading(state.t("fans.actual_label"), rpm: fan.actualRPM, target: false)
                        Spacer(minLength: SaumSpace.xs)
                        speedReading(state.t("fans.target_label"), rpm: fan.targetRPM, target: true)
                    }
                    VStack(spacing: SaumSpace.xs) {
                        speedLine(state.t("fans.actual_label"), rpm: fan.actualRPM, target: false)
                        speedLine(state.t("fans.target_label"), rpm: fan.targetRPM, target: true)
                    }
                }
            } else if state.fans.count == 2 {
                actualSpeed(fan)
            }

            AnimatedGaugeBar(progress: progress, tint: tint, height: 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                if !manual {
                    if fan.actualRPM.rounded() == 0 {
                        Text(state.t("fans.stopped"))
                    } else if fan.actualRPM >= 100 && fan.targetRPM > 0 {
                        Text(state.f("fans.target_fmt", fan.targetRPM.rounded()))
                    }
                }
                Text(state.f("fans.range_fmt", fan.minRPM, fan.maxRPM))
            }
            .readableSecondaryNumericText(font: .caption)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func actualSpeed(_ fan: FanInfo) -> some View {
        Text(state.f("unit.rpm_fmt", fan.actualRPM.rounded()))
            .font(.title3.weight(.semibold))
            .appleNumericRoll(value: fan.actualRPM.rounded())
            .fixedSize()
    }

    private func speedReading(_ label: String, rpm: Double, target: Bool) -> some View {
        VStack(alignment: target ? .trailing : .leading, spacing: 1) {
            Text(label).readableSecondaryText(font: .caption)
            speedValue(rpm, target: target)
        }
        .fixedSize()
    }

    private func speedLine(_ label: String, rpm: Double, target: Bool) -> some View {
        HStack(spacing: SaumSpace.xs) {
            Text(label).readableSecondaryText(font: .caption)
            Spacer(minLength: 0)
            speedValue(rpm, target: target)
        }
    }

    private func speedValue(_ rpm: Double, target: Bool) -> some View {
        Text(state.f("unit.rpm_fmt", rpm.rounded()))
            .font(.callout.weight(.semibold))
            .foregroundStyle(target ? Color.readableSecondary : Color.primary)
            .appleNumericRoll(value: rpm.rounded())
            .fixedSize()
    }

    private var controlCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: SaumSpace.section) {
                HStack {
                    Text(state.t("fans.control.title"))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Color.readableSecondary)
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

                if !showingManualEditor {
                    if !state.isFanCurveDrivingFans {
                        Text(state.t("fans.control.auto_hint"))
                            .readableSecondaryText()
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(reduceMotion ? .opacity : .appleControlSwap)
                    }

                    VStack(spacing: 6) {
                        presetButtonsGrid
                        Button {
                            enterCustomEditing()
                        } label: {
                            Text(state.t("fans.control.custom"))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(controlsBusy)
                    }
                    .transition(reduceMotion ? .opacity : .appleControlSwap)
                } else {
                    presetButtonsGrid
                        .transition(reduceMotion ? .opacity : .appleControlSwap)

                    if let range = sharedRange {
                        let rpm = SMCClient.clampRPM(sharedTargetRPM, min: range.lowerBound, max: range.upperBound).rounded()
                        let span = max(1.0, range.upperBound - range.lowerBound)
                        let pct = min(100, max(0, ((rpm - range.lowerBound) / span * 100.0).rounded()))
                        let isAtMin = rpm <= range.lowerBound + 1
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(
                                    hasPendingManualChanges
                                        ? state.f("fans.control.pending_rpm_fmt", rpm)
                                        : state.f("fans.control.active_rpm_fmt", rpm)
                                )
                                .font(.callout.weight(.semibold)).foregroundStyle(Color.primary).monospacedDigit()
                                Spacer()
                                Text(isAtMin ? state.t("fans.control.min_manual") : String(format: "%.0f%%", pct))
                                    .font(.caption)
                                    .foregroundStyle(Color.readableSecondary)
                                    .monospacedDigit()
                            }
                            Slider(value: sharedRPMBinding, in: range, step: min(25, range.upperBound - range.lowerBound))
                                .labelsHidden()
                                .accessibilityLabel(state.t("fans.control.all_target"))
                                .accessibilityValue(state.f("unit.rpm_fmt", rpm))
                                .disabled(controlsBusy)
                            Text(syncedScaleNote(range: range))
                                .font(.caption)
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .transition(reduceMotion ? .opacity : .appleControlSwap)
                    } else {
                        VStack(spacing: SaumSpace.md) {
                            ForEach(state.fans) { fan in
                                individualSlider(fan)
                            }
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
                                .font(.caption)
                                .foregroundStyle(Color.readableSecondary)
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

    private func individualSlider(_ fan: FanInfo) -> some View {
        let name = fan.localizedName(totalFans: state.fans.count, language: state.language)
        let rpm = draftRPM(for: fan)
        let minimum = max(1, fan.minRPM)
        let atMinimum = rpm <= minimum + 1
        let pending = isEditingManual && (fan.mode != .manual || fan.targetRPM.rounded() != rpm || state.prefs.fanAutoCurveEnabled)
        let target = state.f(pending ? "fans.control.pending_rpm_fmt" : "fans.control.active_rpm_fmt", rpm)
        return VStack(alignment: .leading, spacing: SaumSpace.xs) {
            HStack(alignment: .firstTextBaseline, spacing: SaumSpace.xs) {
                Text(name).font(.callout).monospacedDigit()
                Spacer(minLength: SaumSpace.xs)
                Text(target)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .fixedSize()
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
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach([35, 60, 85, 100], id: \.self) { pct in
                Button {
                    stagePresetPercent(Double(pct))
                } label: {
                    Text(pct == 100 ? state.t("fans.control.max") : "\(pct)%")
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(controlsBusy)
            }
        }
    }

    private func syncedScaleNote(range: ClosedRange<Double>) -> String {
        if state.fans.count <= 1 {
            return state.f("fans.control.single_scale_note_fmt", range.lowerBound, range.upperBound)
        }
        if fansHaveDifferentRanges {
            return state.f("fans.control.synced_diff_max_note_fmt", range.lowerBound, range.upperBound)
        }
        return state.f("fans.control.synced_scale_note_fmt", range.lowerBound, range.upperBound)
    }

    private var autoCurveCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(state.t("fans.curve.title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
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
                    Text(state.t("fans.curve.requires_helper"))
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                } else if state.prefs.fanAutoCurveEnabled && validRanges {
                    VStack(alignment: .leading, spacing: 10) {
                        Divider()

                        let start = min(85, max(50, state.prefs.fanCurveStartTempC))
                        let minimumHigh = max(60, start + 5)
                        let high = min(100, max(minimumHigh, state.prefs.fanCurveHighTempC))
                        let percent = min(100, max(35, state.prefs.fanCurveHighPercent))
                        curveSlider(state.f("fans.curve.start_temp_fmt", PopoverTemperatureFormatter.format(start)), value: Binding(
                            get: { min(85, max(50, state.prefs.fanCurveStartTempC)) },
                            set: { value in
                                var next = state.prefs
                                next.fanCurveStartTempC = value
                                next.fanCurveHighTempC = min(100, max(next.fanCurveHighTempC, max(60, value + 5)))
                                state.prefs = next
                            }
                        ), range: 50...85)
                        curveSlider(state.f("fans.curve.high_temp_fmt", PopoverTemperatureFormatter.format(high)), value: Binding(
                            get: { min(100, max(minimumHigh, state.prefs.fanCurveHighTempC)) },
                            set: { state.prefs.fanCurveHighTempC = max(minimumHigh, $0) }
                        ), range: minimumHigh...100)
                        curveSlider(state.f("fans.curve.high_pct_fmt", percent), value: Binding(
                            get: { min(100, max(35, state.prefs.fanCurveHighPercent)) },
                            set: { state.prefs.fanCurveHighPercent = $0 }
                        ), range: 35...100, step: 5)
                        Text(state.t("fans.curve.hysteresis_note"))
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

    private func curveSlider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double = 1) -> some View {
        VStack(alignment: .leading, spacing: SaumSpace.xs) {
            Text(label).font(.callout).monospacedDigit().accessibilityHidden(true)
            Slider(value: value, in: range, step: step)
                .labelsHidden()
                .accessibilityLabel(state.t("fans.curve.title"))
                .accessibilityValue(label)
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
            draftRPMByIndex[fan.index] = SMCClient.clampRPM(fan.targetRPM, min: fan.minRPM, max: fan.maxRPM)
        }
        guard let range = syncedRPMRange else {
            syncAllFans = false
            return
        }
        let referenceRPM = state.hasManualFans ? first.targetRPM : first.actualRPM
        sharedTargetRPM = SMCClient.clampRPM(referenceRPM, min: range.lowerBound, max: range.upperBound)
        syncAllFans = !state.hasManualFans || state.fans.allSatisfy {
            $0.mode == .manual && $0.targetRPM.rounded() == sharedTargetRPM.rounded()
        }
    }

    private func stageSharedRPM(_ rpm: Double) {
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
            let actual = state.fans.first(where: { $0.actualRPM >= 100 })?.actualRPM
            let seed = actual ?? FanCurveController.rpmForPercent(35, min: range.lowerBound, max: range.upperBound)
            stageSharedRPM(SMCClient.clampRPM(seed, min: range.lowerBound, max: range.upperBound))
        } else {
            isEditingManual = true
            for fan in state.fans {
                let seed = fan.actualRPM >= 100 ? fan.actualRPM : FanCurveController.rpmForPercent(35, min: fan.minRPM, max: fan.maxRPM)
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

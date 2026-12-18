import AppKit
import QuartzCore
import SwiftUI
import SaumCore

struct FansTabView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var syncAllFans = true
    @State private var sharedTargetRPM: Double = 2400.0
    @State private var draftRPMByIndex: [Int: Double] = [:]
    @State private var initializedDrafts = false
    @State private var isEditingManual = false
    @State private var userEditedDraft = false
    @State private var pendingChange: FanChange?

    private enum FanChange {
        case request(FanControlRequest)
        case targets([(fanIndex: Int, rpm: Double)])
        case curve(Bool)
    }

    private var showingManualEditor: Bool {
        state.hasManualFans || isEditingManual
    }

    private var syncedRPMRange: ClosedRange<Double> {
        guard let first = state.fans.first else { return 1200...5000 }
        let commonMin = state.fans.map(\.minRPM).max() ?? first.minRPM
        let commonMax = state.fans.map(\.maxRPM).min() ?? first.maxRPM
        if commonMax > commonMin {
            return commonMin...commonMax
        }
        return first.minRPM...max(first.minRPM + 1, first.maxRPM)
    }

    private var fansHaveDifferentRanges: Bool {
        guard state.fans.count > 1 else { return false }
        let mins = Set(state.fans.map { Int($0.minRPM.rounded()) })
        let maxs = Set(state.fans.map { Int($0.maxRPM.rounded()) })
        return mins.count > 1 || maxs.count > 1
    }

    var body: some View {
        VStack(spacing: 14) {
            if state.fans.isEmpty {
                SurfaceCard(padding: 16) {
                    ContentUnavailableView(state.t("fans.not_present"), systemImage: "fan.slash")
                        .frame(maxWidth: .infinity)
                }
            } else {
                unifiedFansTelemetryCard

                if state.hasManualFans && !state.isFanCurveDrivingFans {
                    manualWarningBanner
                        .transition(reduceMotion ? .opacity : .appleReveal)
                }

                controlCard

                if !state.isSMCHelperInstalled || state.helperNeedsUpgrade {
                    helperStatusCard
                        .transition(reduceMotion ? .opacity : .appleReveal)
                }

                autoCurveCard
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.hasManualFans)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: isEditingManual)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.isSMCHelperInstalled)
        .onAppear {
            syncDraftsFromHardware(force: !initializedDrafts)
            state.motionBindings?.fanDraft = MotionFanDraft(
                custom: enterCustomEditing, preset: stagePresetPercent, cancel: cancelDraftEditing,
                synced: $syncAllFans, shared: $sharedTargetRPM, individual: $draftRPMByIndex, editing: $isEditingManual
            )
        }
        .onDisappear { state.motionBindings?.fanDraft = nil }
        .onChange(of: state.fans.count) { _, _ in syncDraftsFromHardware(force: true) }
        .onChange(of: state.hasManualFans) { _, isManual in
            if isManual {
                syncDraftsFromHardware(force: true)
                userEditedDraft = false
            } else {
                isEditingManual = false
                userEditedDraft = false
            }
        }
        .confirmationDialog(
            state.t("fans.confirm.title"),
            isPresented: Binding(get: { pendingChange != nil }, set: { if !$0 { pendingChange = nil } }),
            presenting: pendingChange
        ) { change in
            Button(state.t("common.confirm")) {
                switch change {
                case .request(let request): state.applyFanRequest(request)
                case .targets(let targets): state.applyFanTargets(targets)
                case .curve(let enabled): state.setFanCurveEnabled(enabled)
                }
            }
            Button(state.t("common.cancel"), role: .cancel) {}
        } message: { change in
            switch change {
            case .request(.restoreAuto), .curve(false): Text(state.t("fans.confirm.restore"))
            case .curve(true): Text(state.t("fans.confirm.curve"))
            case .request(.setTargetRPM), .targets: Text(state.t("fans.confirm.manual"))
            }
        }
    }

    private var hasPendingManualChanges: Bool {
        guard !state.fans.isEmpty else { return false }
        guard state.hasManualFans else { return isEditingManual }
        if syncAllFans || state.fans.count == 1 {
            let range = syncedRPMRange
            let pendingRPM = SMCClient.clampRPM(sharedTargetRPM, min: range.lowerBound, max: range.upperBound)
            return state.fans.contains { abs($0.targetRPM - pendingRPM) >= 25 }
        }
        return state.fans.contains { fan in
            let draft = draftRPMByIndex[fan.index] ?? fan.targetRPM
            return abs(fan.targetRPM - draft) >= 25
        }
    }

    private var helperStatusCard: some View {
        SurfaceCard(padding: 14) {
            HStack(spacing: 10) {
                Image(systemName: state.helperNeedsUpgrade ? "bolt.shield.fill" : "lock.shield.fill")
                    .foregroundStyle(SaumPalette.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade") : state.t("fans.helper.missing_title"))
                        .font(.callout.weight(.semibold))
                    Text(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade_subtitle") : state.t("fans.helper.missing_subtitle"))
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

    private var manualWarningBanner: some View {
        SurfaceCard(padding: 14, tint: SaumPalette.warning) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(SaumPalette.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.t("fans.manual_banner.title"))
                        .font(.callout.weight(.semibold))
                    Text(state.t("fans.manual_banner.subtitle"))
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                Button(state.t("fans.restore_auto")) {
                    pendingChange = .request(.restoreAuto(fanIndex: nil))
                }
                .compactPillButton(.prominent)
                .disabled(state.isApplyingFan)
            }
        }
    }

    private var unifiedFansTelemetryCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(state.t(state.isFanCurveDrivingFans ? "fans.mode_status.saum_curve" :
                                 (state.hasManualFans ? "fans.mode_status.manual" : "fans.mode_status.auto")))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.primary)

                    Spacer()
                    if let temp = state.vitals?.socPeakTempC {
                        let tier = ThermalSeverityTier.evaluate(celsius: temp)
                        Text(state.f("fans.soc_temp_fmt", PopoverTemperatureFormatter.format(temp)))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(tier == .critical ? SaumPalette.critical : (tier == .warning ? SaumPalette.warning : Color.readableSecondary))
                            .monospacedDigit()
                    }
                }

                if state.fans.count == 2 {
                    HStack(alignment: .top, spacing: 12) {
                        fanColumn(state.fans[0])
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 0.75, height: 82)
                        fanColumn(state.fans[1])
                    }
                } else {
                    VStack(spacing: 10) {
                        ForEach(state.fans) { fan in
                            fanColumn(fan)
                            if fan.id != state.fans.last?.id {
                                SaumHairlineDivider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func fanColumn(_ fan: FanInfo) -> some View {
        let span = max(1.0, fan.maxRPM - fan.minRPM)
        let progress = max(0.0, min(1.0, (fan.actualRPM - fan.minRPM) / span))
        let tint: Color = fan.mode == .manual ? Color.primary : .accentColor

        return VStack(alignment: .leading, spacing: 6) {
            if fan.mode == .manual {
                HStack(spacing: 5) {
                    FanRotorGlyph(
                        rpm: fan.actualRPM,
                        tint: NSColor.systemOrange,
                        isAnimating: state.isPopoverOpen && state.selectedTab == .fans && !reduceMotion && fan.actualRPM >= 100
                    )
                    .frame(width: 13, height: 13)
                    Text(fan.localizedName(totalFans: state.fans.count, language: state.language))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color.readableSecondary)
                }

                // Manual active state: place Actual RPM and Target RPM side-by-side unambiguously.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.t("fans.actual_label"))
                            .font(.caption)
                            .foregroundStyle(Color.readableSecondary)
                        Text(state.f("unit.rpm_fmt", fan.actualRPM))
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                            .appleNumericRoll(value: fan.actualRPM.rounded())
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(state.t("fans.target_label"))
                            .font(.caption)
                            .foregroundStyle(Color.readableSecondary)
                        Text(state.f("unit.rpm_fmt", fan.targetRPM))
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.readableSecondary)
                            .appleNumericRoll(value: fan.targetRPM.rounded())
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }

                AnimatedGaugeBar(progress: progress, tint: tint, height: 6)

                Text(state.f("fans.range_fmt", fan.minRPM, fan.maxRPM))
                    .font(.caption)
                    .foregroundStyle(Color.readableSecondary)
                    .monospacedDigit()
                    .lineLimit(1)
            } else {
                HStack(alignment: .center, spacing: 5) {
                    FanRotorGlyph(
                        rpm: fan.actualRPM,
                        tint: fan.actualRPM >= 100 ? NSColor.controlAccentColor : NSColor.secondaryLabelColor,
                        isAnimating: state.isPopoverOpen && state.selectedTab == .fans && !reduceMotion && fan.actualRPM >= 100
                    )
                    .frame(width: 13, height: 13)
                    Text(fan.localizedName(totalFans: state.fans.count, language: state.language))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Text(state.f("unit.rpm_fmt", fan.actualRPM))
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .appleNumericRoll(value: fan.actualRPM.rounded())
                        .lineLimit(1)
                }

                AnimatedGaugeBar(progress: progress, tint: tint, height: 6)

                // In System Auto, show Range always, and show System Target only when actually spinning
                // so idle 0 RPM fans do not show a contradictory 1499 RPM target floor.
                VStack(alignment: .leading, spacing: 2) {
                    if fan.actualRPM >= 100 && fan.targetRPM > 0 {
                        Text(state.f("fans.target_fmt", fan.targetRPM))
                            .lineLimit(1)
                    }
                    Text(state.f("fans.range_fmt", fan.minRPM, fan.maxRPM))
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(Color.readableSecondary)
                .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controlCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(state.t("fans.control.title"))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                    Spacer()
                    if !showingManualEditor {
                        Text(state.t("fans.control.auto_badge"))
                            .font(.subheadline.weight(.medium)).foregroundStyle(Color.readableSecondary)
                            .transition(reduceMotion ? .opacity : .appleControlSwap)
                    } else if state.fans.count > 1 {
                        Toggle(state.t("fans.control.sync_all"), isOn: $syncAllFans)
                        .toggleStyle(.switch).controlSize(.small)
                        .font(.callout)
                        .transition(reduceMotion ? .opacity : .appleControlSwap)
                    }
                }

                if !showingManualEditor {
                    // State 1: System Auto — show calm entry points without any unapplied pending target or Apply CTA.
                    Text(state.t("fans.control.auto_hint"))
                        .font(.subheadline).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(reduceMotion ? .opacity : .appleControlSwap)

                    HStack(spacing: 6) {
                        ForEach([35, 60, 85, 100], id: \.self) { pct in
                            Button(pct == 100 ? state.t("fans.control.max") : "\(pct)%") {
                                stagePresetPercent(Double(pct))
                            }
                            .monospacedDigit()
                            .compactPillButton(.neutral, fullWidth: true)
                            .disabled(state.isApplyingFan)
                        }
                        Button(state.t("fans.control.custom")) { enterCustomEditing() }
                            .compactPillButton(.neutral, fullWidth: true)
                            .disabled(state.isApplyingFan)
                    }
                    .transition(reduceMotion ? .opacity : .appleControlSwap)
                } else {
                    // State 2 (Editing Draft) & State 3 (Manual Active)
                    HStack(spacing: 6) {
                        ForEach([35, 60, 85, 100], id: \.self) { pct in
                            Button(pct == 100 ? state.t("fans.control.max") : "\(pct)%") {
                                stagePresetPercent(Double(pct))
                            }
                            .monospacedDigit()
                            .compactPillButton(.neutral, fullWidth: true)
                            .disabled(state.isApplyingFan)
                        }
                    }
                    .transition(reduceMotion ? .opacity : .appleControlSwap)

                    if syncAllFans || state.fans.count == 1 {
                        let range = syncedRPMRange
                        let rpm = SMCClient.clampRPM(sharedTargetRPM, min: range.lowerBound, max: range.upperBound)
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
                            Slider(
                                value: Binding(
                                    get: { SMCClient.clampRPM(sharedTargetRPM, min: range.lowerBound, max: range.upperBound) },
                                    set: {
                                        sharedTargetRPM = $0
                                        userEditedDraft = true
                                    }
                                ),
                                in: range.lowerBound...max(range.lowerBound + 1, range.upperBound),
                                step: 25
                            ).accessibilityLabel(state.t("fans.control.all_target")).labelsHidden()
                            Text(syncedScaleNote(range: range))
                                .font(.caption)
                                .foregroundStyle(Color.readableSecondary)
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .transition(reduceMotion ? .opacity : .appleControlSwap)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(state.fans) { fan in
                                let currentDraft = draftRPMByIndex[fan.index] ?? fan.targetRPM
                                let isAtMin = currentDraft <= fan.minRPM + 1
                                let fanPending = !state.hasManualFans || abs(fan.targetRPM - currentDraft) >= 25
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(fan.localizedName(totalFans: state.fans.count, language: state.language))
                                            .font(.callout)
                                        Spacer()
                                        HStack(spacing: 5) {
                                            Text(
                                                fanPending
                                                    ? state.f("fans.control.pending_rpm_fmt", currentDraft)
                                                    : state.f("fans.control.active_rpm_fmt", currentDraft)
                                            )
                                            .font(.callout.weight(.semibold)).foregroundStyle(Color.primary).monospacedDigit()
                                            if isAtMin {
                                                Text("(\(state.t("fans.control.min_manual")))")
                                                    .font(.caption)
                                                    .foregroundStyle(Color.readableSecondary)
                                            }
                                        }
                                    }
                                    Slider(
                                        value: Binding(
                                            get: { draftRPMByIndex[fan.index] ?? fan.targetRPM },
                                            set: {
                                                draftRPMByIndex[fan.index] = $0
                                                userEditedDraft = true
                                            }
                                        ),
                                        in: fan.minRPM...max(fan.minRPM + 1, fan.maxRPM),
                                        step: 50
                                    ).accessibilityLabel(fan.localizedName(totalFans: state.fans.count, language: state.language)).labelsHidden()
                                }
                            }
                        }
                        .transition(reduceMotion ? .opacity : .appleControlSwap)
                    }

                    HStack(spacing: 8) {
                        Button { applySliders() } label: {
                            HStack(spacing: 5) {
                                if state.isApplyingFan {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(state.t("fans.control.apply"))
                            }
                        }
                        .compactPillButton(hasPendingManualChanges ? .prominent : .neutral)
                        .disabled(state.isApplyingFan || !hasPendingManualChanges)

                        if !state.hasManualFans {
                            Button(state.t("fans.control.cancel")) { cancelDraftEditing() }
                                .compactPillButton(.neutral)
                                .disabled(state.isApplyingFan)
                        }

                        Spacer()

                        if !state.isSMCHelperInstalled {
                            Text(state.t("fans.helper.note_prompt"))
                                .font(.caption).foregroundStyle(Color.readableSecondary)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    .transition(reduceMotion ? .opacity : .appleControlSwap)
                }

                if state.helperIsReady {
                    SaumHairlineDivider()

                    HStack(spacing: 6) {
                        Image(systemName: "bolt.shield.fill")
                            .font(.caption)
                            .foregroundStyle(SaumPalette.normal)
                        Text(state.t("fans.helper.installed_title"))
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                        Spacer()
                        if state.isManagingHelper {
                            ProgressView().controlSize(.mini)
                        } else {
                            Button(state.t("fans.helper.uninstall")) { state.uninstallSMCHelper() }
                                .compactPillButton(.neutral)
                        }
                    }
                }

                if let msg = state.fanActionMessage {
                    Text(msg)
                        .font(.subheadline)
                        .foregroundStyle(state.fanActionIsError ? SaumPalette.critical : SaumPalette.normal)
                        .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous))
        .animation(reduceMotion ? nil : SaumMotion.snappy, value: syncAllFans)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: showingManualEditor)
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
        SurfaceCard(padding: 14) {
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
                            set: { pendingChange = .curve($0) }
                        )
                    )
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.callout)
                        .disabled(state.isApplyingFan || state.isManagingHelper || (!state.helperIsReady && !state.prefs.fanAutoCurveEnabled))
                }

                if !state.helperIsReady {
                    Text(state.t("fans.curve.requires_helper"))
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                } else if state.prefs.fanAutoCurveEnabled {
                    VStack(alignment: .leading, spacing: 10) {
                        SaumHairlineDivider()

                        VStack(alignment: .leading, spacing: 3) {
                            Text(state.f("fans.curve.start_temp_fmt", PopoverTemperatureFormatter.format(state.prefs.fanCurveStartTempC))).font(.callout).monospacedDigit()
                            Slider(value: Binding(get: { state.prefs.fanCurveStartTempC }, set: {
                                state.prefs.fanCurveStartTempC = $0
                                state.prefs.fanCurveHighTempC = max(state.prefs.fanCurveHighTempC, $0 + 5)
                            }), in: 50...85, step: 1)
                                .accessibilityLabel(state.f("fans.curve.start_temp_fmt", PopoverTemperatureFormatter.format(state.prefs.fanCurveStartTempC))).labelsHidden()
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            let highTemp = max(state.prefs.fanCurveStartTempC + 5, state.prefs.fanCurveHighTempC)
                            Text(state.f("fans.curve.high_temp_fmt", PopoverTemperatureFormatter.format(highTemp))).font(.callout).monospacedDigit()
                            Slider(value: Binding(get: { highTemp }, set: {
                                state.prefs.fanCurveHighTempC = max(state.prefs.fanCurveStartTempC + 5, $0)
                            }), in: 60...100, step: 1)
                                .accessibilityLabel(state.f("fans.curve.high_temp_fmt", PopoverTemperatureFormatter.format(highTemp))).labelsHidden()
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(state.f("fans.curve.high_pct_fmt", state.prefs.fanCurveHighPercent)).font(.callout).monospacedDigit()
                            Slider(value: $state.prefs.fanCurveHighPercent, in: 35...100, step: 5)
                                .accessibilityLabel(state.f("fans.curve.high_pct_fmt", state.prefs.fanCurveHighPercent)).labelsHidden()
                        }
                        Text(state.t("fans.curve.hysteresis_note"))
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.fanAutoCurveEnabled)
    }

    private func syncDraftsFromHardware(force: Bool) {
        guard force, let first = state.fans.first else { return }
        initializedDrafts = true
        for fan in state.fans {
            draftRPMByIndex[fan.index] = SMCClient.clampRPM(fan.targetRPM, min: fan.minRPM, max: fan.maxRPM)
        }
        let range = syncedRPMRange
        let referenceRPM = state.hasManualFans ? first.targetRPM : max(first.actualRPM, range.lowerBound)
        sharedTargetRPM = SMCClient.clampRPM(referenceRPM, min: range.lowerBound, max: range.upperBound)
    }

    private func stagePresetPercent(_ pct: Double) {
        isEditingManual = true
        userEditedDraft = true
        let range = syncedRPMRange
        let syncedRPM = FanCurveController.rpmForPercent(pct, min: range.lowerBound, max: range.upperBound)
        sharedTargetRPM = syncedRPM
        for fan in state.fans {
            draftRPMByIndex[fan.index] = syncAllFans
                ? SMCClient.clampRPM(syncedRPM, min: fan.minRPM, max: fan.maxRPM)
                : FanCurveController.rpmForPercent(pct, min: fan.minRPM, max: fan.maxRPM)
        }
    }

    private func enterCustomEditing() {
        isEditingManual = true
        userEditedDraft = true
        let range = syncedRPMRange
        let anySpinning = state.fans.contains { $0.actualRPM >= 100 }
        let seedRPM: Double
        if anySpinning, let ref = state.fans.first {
            seedRPM = SMCClient.clampRPM(ref.actualRPM, min: range.lowerBound, max: range.upperBound)
        } else {
            seedRPM = FanCurveController.rpmForPercent(35.0, min: range.lowerBound, max: range.upperBound)
        }
        sharedTargetRPM = seedRPM
        for fan in state.fans {
            draftRPMByIndex[fan.index] = SMCClient.clampRPM(seedRPM, min: fan.minRPM, max: fan.maxRPM)
        }
    }

    private func cancelDraftEditing() {
        isEditingManual = false
        userEditedDraft = false
        syncDraftsFromHardware(force: true)
    }

    private func applySliders() {
        userEditedDraft = false
        if syncAllFans || state.fans.count == 1 {
            let range = syncedRPMRange
            let target = SMCClient.clampRPM(sharedTargetRPM, min: range.lowerBound, max: range.upperBound)
            pendingChange = .request(.setTargetRPM(fanIndex: nil, rpm: target))
        } else {
            applyPerFan()
        }
    }

    private func applyPerFan() {
        let targets = state.fans.map { fan in
            (fanIndex: fan.index, rpm: draftRPMByIndex[fan.index] ?? fan.targetRPM)
        }
        guard !targets.isEmpty else { return }
        if Set(targets.map { Int($0.rpm.rounded()) }).count == 1 {
            pendingChange = .request(.setTargetRPM(fanIndex: nil, rpm: targets[0].rpm))
        } else {
            pendingChange = .targets(targets)
        }
    }
}

/// Pure GPU CoreAnimation fan rotor (`CABasicAnimation` on `transform.rotation.z`).
/// Spins strictly proportional to live RPM ONLY while attached to an open popover window.
/// detaching or disabling immediately strips the animation for 0% background CPU.
private struct FanRotorGlyph: NSViewRepresentable {
    let rpm: Double
    let tint: NSColor
    let isAnimating: Bool

    func makeNSView(context: Context) -> FanRotorNSView {
        let view = FanRotorNSView()
        view.configure(rpm: rpm, tint: tint, isAnimating: isAnimating)
        return view
    }

    func updateNSView(_ nsView: FanRotorNSView, context: Context) {
        nsView.configure(rpm: rpm, tint: tint, isAnimating: isAnimating)
    }
}

@MainActor
private final class FanRotorNSView: NSView {
    private static var glyphCache: [UInt64: CGImage] = [:]
    private let rotorLayer = CALayer()
    private var lastQuantizedDuration: CFTimeInterval = 0
    private var currentTint: NSColor = .secondaryLabelColor
    private var lastGlyphKey: UInt64 = 0
    private var shouldAnimate = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        rotorLayer.contentsGravity = .resizeAspect
        rotorLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer?.addSublayer(rotorLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rotorLayer.bounds = bounds
        rotorLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderFanImage()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            rotorLayer.removeAnimation(forKey: "fanSpin")
            lastQuantizedDuration = 0
        } else {
            renderFanImage()
            syncAnimation()
        }
    }

    func configure(rpm: Double, tint: NSColor, isAnimating: Bool) {
        let tintChanged = (currentTint != tint)
        currentTint = tint
        shouldAnimate = isAnimating && rpm >= 100
        if tintChanged || rotorLayer.contents == nil { renderFanImage() }

        // Quantize rev duration to 0.25s buckets so tiny ±40 RPM sensor noise never restarts the GPU spin.
        let rawDuration = shouldAnimate ? min(2.6, max(0.45, 3200.0 / max(rpm, 100.0))) : 0
        let quantized = shouldAnimate ? (rawDuration * 4.0).rounded() / 4.0 : 0
        if quantized != lastQuantizedDuration {
            lastQuantizedDuration = quantized
            syncAnimation()
        }
    }

    private func renderFanImage() {
        let scale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        var key = UInt64((scale * 1000).rounded()) << 34
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let isHC = effectiveAppearance.name == .accessibilityHighContrastDarkAqua || effectiveAppearance.name == .accessibilityHighContrastAqua
            key |= (isDark ? 1 : 0) << 32 | (isHC ? 1 : 0) << 33
            if let c = currentTint.usingColorSpace(.sRGB) {
                key |= (UInt64((c.redComponent * 255).rounded()) << 24) | (UInt64((c.greenComponent * 255).rounded()) << 16)
                    | (UInt64((c.blueComponent * 255).rounded()) << 8) | UInt64((c.alphaComponent * 255).rounded())
            }
        }
        guard key != lastGlyphKey || rotorLayer.contents == nil else { return }
        lastGlyphKey = key
        let cgImage = Self.glyphCache[key] ?? {
            var rendered: CGImage?
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
                    .applying(NSImage.SymbolConfiguration(hierarchicalColor: currentTint))
                if let symbol = NSImage(systemSymbolName: "fan.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                    let ctm = NSAffineTransform()
                    ctm.scale(by: scale)
                    var rect = NSRect(origin: .zero, size: NSSize(width: 13, height: 13))
                    rendered = symbol.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: ctm])
                }
            }
            if let rendered {
                if Self.glyphCache.count >= 8 { Self.glyphCache.removeAll(keepingCapacity: true) }
                Self.glyphCache[key] = rendered
            }
            return rendered
        }()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rotorLayer.contentsScale = scale
        rotorLayer.contents = cgImage
        CATransaction.commit()
    }

    private func syncAnimation() {
        guard window != nil, shouldAnimate, lastQuantizedDuration > 0 else { return rotorLayer.removeAnimation(forKey: "fanSpin") }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0.0
        spin.toValue = -Double.pi * 2.0
        spin.duration = lastQuantizedDuration
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        rotorLayer.add(spin, forKey: "fanSpin")
    }
}

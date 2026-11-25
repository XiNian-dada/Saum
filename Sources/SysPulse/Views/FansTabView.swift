import SwiftUI
import SysPulseCore

struct FansTabView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var syncAllFans = true
    @State private var sharedPercent: Double = 50.0
    @State private var draftRPMByIndex: [Int: Double] = [:]
    @State private var initializedDrafts = false
    @State private var userEditedDraft = false

    var body: some View {
        VStack(spacing: 14) {
            if state.fans.isEmpty {
                SurfaceCard(padding: 16) {
                    VStack(spacing: 8) {
                        Image(systemName: "fan.slash")
                            .font(.title3)
                            .foregroundStyle(Color.readableSecondary)
                        Text(state.t("fans.not_present"))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }
            } else {
                unifiedFansTelemetryCard

                if state.hasManualFans {
                    manualWarningBanner
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                controlCard

                if !state.isSMCHelperInstalled || state.helperNeedsUpgrade {
                    helperStatusCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                autoCurveCard
            }
        }
        .animation(reduceMotion ? nil : SysPulseMotion.smooth, value: state.hasManualFans)
        .animation(reduceMotion ? nil : SysPulseMotion.smooth, value: state.isSMCHelperInstalled)
        .onAppear {
            syncDraftsFromHardware(force: !initializedDrafts)
        }
        .onChange(of: state.fans.count) { _, _ in
            syncDraftsFromHardware(force: true)
        }
    }

    private var hasPendingManualChanges: Bool {
        guard !state.fans.isEmpty else { return false }
        if !state.hasManualFans {
            return userEditedDraft
        }
        if syncAllFans, let ref = state.fans.first {
            let pendingRPM = rpmForPercent(sharedPercent, min: ref.minRPM, max: ref.maxRPM)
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
                Image(systemName: state.helperNeedsUpgrade ? "bolt.shield.fill" : "lock.shield")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade") : state.t("fans.helper.missing_title"))
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade_subtitle") : state.t("fans.helper.missing_subtitle"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                if state.isManagingHelper {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade") : state.t("fans.helper.install")) {
                        state.installSMCHelper()
                    }
                    .compactPillButton(.prominent)
                }
            }
        }
    }

    private var manualWarningBanner: some View {
        SurfaceCard(padding: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.t("fans.manual_banner.title"))
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(state.t("fans.manual_banner.subtitle"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                Button(state.t("fans.restore_auto")) {
                    state.applyFanRequest(.restoreAuto(fanIndex: nil))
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
                    Text(state.hasManualFans ? state.t("fans.mode_status.manual") : state.t("fans.mode_status.auto"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(state.hasManualFans ? .orange : .primary)

                    Spacer()

                    if let temp = state.vitals?.socPeakTempC {
                        Text(state.f("fans.soc_temp_fmt", temp))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(temp >= 85 ? .red : (temp >= 70 ? .orange : Color.readableSecondary))
                            .monospacedDigit()
                    }
                }

                if state.fans.count == 2 {
                    HStack(alignment: .top, spacing: 12) {
                        fanColumn(state.fans[0])
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 1, height: 82)
                        fanColumn(state.fans[1])
                    }
                } else {
                    VStack(spacing: 10) {
                        ForEach(Array(state.fans.enumerated()), id: \.element.id) { idx, fan in
                            fanColumn(fan)
                            if idx < state.fans.count - 1 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.06))
                                    .frame(height: 0.7)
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
        let tint: Color = fan.mode == .manual ? .orange : .accentColor

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(fan.localizedName(totalFans: state.fans.count, language: state.language))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.readableSecondary)
                Spacer()
                Text(String(format: "%.0f RPM", fan.actualRPM))
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .appleNumericRoll(value: fan.actualRPM.rounded())
                    .lineLimit(1)
            }

            AnimatedGaugeBar(progress: progress, tint: tint, height: 6)

            // Stack Target and full Range on separate lines so 4-digit RPMs never truncate in narrow side-by-side columns.
            VStack(alignment: .leading, spacing: 2) {
                Text(state.f("fans.target_fmt", fan.targetRPM))
                    .lineLimit(1)
                Text(state.f("fans.range_fmt", fan.minRPM, fan.maxRPM))
                    .lineLimit(1)
            }
            .font(.system(size: 11))
            .foregroundStyle(Color.readableSecondary)
            .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controlCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(state.t("fans.control.title"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Toggle(
                        state.t("fans.control.sync_all"),
                        isOn: reduceMotion ? $syncAllFans : $syncAllFans.animation(SysPulseMotion.smooth)
                    )
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12))
                }

                HStack(spacing: 6) {
                    Button(state.t("fans.control.auto")) {
                        state.applyFanRequest(.restoreAuto(fanIndex: nil))
                    }
                    .compactPillButton(!state.hasManualFans ? .prominent : .neutral, fullWidth: true)
                    .disabled(state.isApplyingFan)

                    ForEach([35, 60, 85, 100], id: \.self) { pct in
                        Button(pct == 100 ? state.t("fans.control.max") : "\(pct)%") {
                            applyPresetPercent(Double(pct))
                        }
                        .compactPillButton(.neutral, fullWidth: true)
                        .disabled(state.isApplyingFan)
                    }
                }

                if syncAllFans, let refFan = state.fans.first {
                    let rpm = rpmForPercent(sharedPercent, min: refFan.minRPM, max: refFan.maxRPM)
                    let isAtMin = sharedPercent <= 0.5
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(state.t("fans.control.pending_target"))
                                .font(.system(size: 12.5))
                            Spacer()
                            HStack(spacing: 5) {
                                Text(String(format: "%.0f RPM", rpm))
                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                Text(isAtMin ? "(\(state.t("fans.control.min_manual")))" : String(format: "(%.0f%%)", sharedPercent))
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.readableSecondary)
                                    .monospacedDigit()
                            }
                        }
                        Slider(
                            value: Binding(
                                get: { sharedPercent },
                                set: {
                                    sharedPercent = $0
                                    userEditedDraft = true
                                }
                            ),
                            in: 0...100,
                            step: 1
                        )
                        Text(state.f("fans.control.scale_note_fmt", refFan.minRPM, refFan.maxRPM))
                            .font(.system(size: 11))
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                    }
                    .transition(.opacity)
                } else {
                    VStack(spacing: 8) {
                        ForEach(state.fans) { fan in
                            let currentDraft = draftRPMByIndex[fan.index] ?? fan.targetRPM
                            let isAtMin = currentDraft <= fan.minRPM + 1
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(fan.localizedName(totalFans: state.fans.count, language: state.language))
                                        .font(.system(size: 12.5))
                                    Spacer()
                                    HStack(spacing: 5) {
                                        Text(String(format: "%.0f RPM", currentDraft))
                                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                        if isAtMin {
                                            Text("(\(state.t("fans.control.min_manual")))")
                                                .font(.system(size: 11))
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
                                )
                            }
                        }
                    }
                    .transition(.opacity)
                }

                HStack(spacing: 8) {
                    Button {
                        applySliders()
                    } label: {
                        HStack(spacing: 5) {
                            if state.isApplyingFan {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(state.t("fans.control.apply"))
                        }
                    }
                    .compactPillButton(hasPendingManualChanges ? .prominent : .neutral)
                    .disabled(state.isApplyingFan)

                    Spacer()

                    if !state.isSMCHelperInstalled {
                        Text(state.t("fans.helper.note_prompt"))
                            .font(.system(size: 11))
                            .foregroundStyle(Color.readableSecondary)
                            .multilineTextAlignment(.trailing)
                    }
                }

                if state.isSMCHelperInstalled && !state.helperNeedsUpgrade {
                    Rectangle()
                        .fill(Color.primary.opacity(0.06))
                        .frame(height: 0.7)

                    HStack(spacing: 6) {
                        Image(systemName: "bolt.shield.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                        Text(state.t("fans.helper.installed_title"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                        Spacer()
                        if state.isManagingHelper {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Button(state.t("fans.helper.uninstall")) {
                                state.uninstallSMCHelper()
                            }
                            .compactPillButton(.neutral)
                        }
                    }
                }

                if let msg = state.fanActionMessage {
                    Text(msg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(state.fanActionIsError ? .red : .green)
                        .transition(.opacity)
                }
            }
        }
        .animation(reduceMotion ? nil : SysPulseMotion.smooth, value: syncAllFans)
    }

    private var autoCurveCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(state.t("fans.curve.title"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Toggle(
                        state.t("fans.curve.enable"),
                        isOn: reduceMotion
                            ? $state.prefs.fanAutoCurveEnabled
                            : $state.prefs.fanAutoCurveEnabled.animation(SysPulseMotion.smooth)
                    )
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12))
                        .disabled(!state.isSMCHelperInstalled)
                }

                if !state.isSMCHelperInstalled {
                    Text(state.t("fans.curve.requires_helper"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                } else if state.prefs.fanAutoCurveEnabled {
                    VStack(alignment: .leading, spacing: 10) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 0.7)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(state.f("fans.curve.start_temp_fmt", state.prefs.fanCurveStartTempC))
                                .font(.system(size: 12))
                                .monospacedDigit()
                            Slider(value: $state.prefs.fanCurveStartTempC, in: 50...85, step: 1)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(state.f("fans.curve.high_temp_fmt", max(state.prefs.fanCurveStartTempC + 5, state.prefs.fanCurveHighTempC)))
                                .font(.system(size: 12))
                                .monospacedDigit()
                            Slider(
                                value: Binding(
                                    get: { max(state.prefs.fanCurveStartTempC + 5, state.prefs.fanCurveHighTempC) },
                                    set: { state.prefs.fanCurveHighTempC = max(state.prefs.fanCurveStartTempC + 5, $0) }
                                ),
                                in: 60...100,
                                step: 1
                            )
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(state.f("fans.curve.high_pct_fmt", state.prefs.fanCurveHighPercent))
                                .font(.system(size: 12))
                                .monospacedDigit()
                            Slider(value: $state.prefs.fanCurveHighPercent, in: 35...100, step: 5)
                        }

                        Text(state.t("fans.curve.hysteresis_note"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(reduceMotion ? nil : SysPulseMotion.smooth, value: state.prefs.fanAutoCurveEnabled)
    }

    private func syncDraftsFromHardware(force: Bool) {
        guard force, !state.fans.isEmpty else { return }
        initializedDrafts = true
        for fan in state.fans {
            draftRPMByIndex[fan.index] = SMCClient.clampRPM(fan.targetRPM, min: fan.minRPM, max: fan.maxRPM)
        }
        if let first = state.fans.first, first.maxRPM > first.minRPM {
            let pct = (first.targetRPM - first.minRPM) / (first.maxRPM - first.minRPM) * 100.0
            sharedPercent = min(100, max(0, pct.rounded()))
        }
    }

    private func applyPresetPercent(_ pct: Double) {
        if syncAllFans {
            sharedPercent = pct
            guard let ref = state.fans.first else { return }
            let target = rpmForPercent(pct, min: ref.minRPM, max: ref.maxRPM)
            state.applyFanRequest(.setTargetRPM(fanIndex: nil, rpm: target))
        } else {
            for fan in state.fans {
                draftRPMByIndex[fan.index] = rpmForPercent(pct, min: fan.minRPM, max: fan.maxRPM)
            }
            applyPerFan()
        }
    }

    private func applySliders() {
        userEditedDraft = false
        if syncAllFans {
            guard let ref = state.fans.first else { return }
            let target = rpmForPercent(sharedPercent, min: ref.minRPM, max: ref.maxRPM)
            state.applyFanRequest(.setTargetRPM(fanIndex: nil, rpm: target))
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
            state.applyFanRequest(.setTargetRPM(fanIndex: nil, rpm: targets[0].rpm))
        } else {
            state.applyFanTargets(targets)
        }
    }

    private func rpmForPercent(_ pct: Double, min: Double, max: Double) -> Double {
        let clampedPct = Swift.min(100, Swift.max(0, pct)) / 100.0
        return SMCClient.clampRPM(min + (max - min) * clampedPct, min: min, max: max)
    }
}

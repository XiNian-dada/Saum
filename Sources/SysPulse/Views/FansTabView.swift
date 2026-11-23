import SwiftUI
import SysPulseCore

struct FansTabView: View {
    @Bindable var state: AppState

    @State private var syncAllFans = true
    @State private var sharedPercent: Double = 50.0
    @State private var draftRPMByIndex: [Int: Double] = [:]
    @State private var initializedDrafts = false

    var body: some View {
        VStack(spacing: 14) {
            if state.fans.isEmpty {
                SurfaceCard(padding: 16) {
                    VStack(spacing: 8) {
                        Image(systemName: "fan.slash")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Text(state.t("fans.not_present"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }
            } else {
                if !state.isSMCHelperInstalled || state.helperNeedsUpgrade {
                    helperStatusCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if state.hasManualFans {
                    manualWarningBanner
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                unifiedFansTelemetryCard
                controlCard
                autoCurveCard
            }
        }
        .animation(SysPulseMotion.smooth, value: state.hasManualFans)
        .animation(SysPulseMotion.smooth, value: state.isSMCHelperInstalled)
        .onAppear {
            syncDraftsFromHardware(force: !initializedDrafts)
        }
        .onChange(of: state.fans.count) { _, _ in
            syncDraftsFromHardware(force: true)
        }
    }

    private var helperStatusCard: some View {
        SurfaceCard(padding: 14, tint: .orange) {
            HStack(spacing: 10) {
                Image(systemName: state.helperNeedsUpgrade ? "bolt.shield.fill" : "lock.shield")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.helperNeedsUpgrade ? state.t("fans.helper.upgrade") : state.t("fans.helper.missing_title"))
                        .font(.caption.weight(.semibold))
                    Text(state.t("fans.helper.missing_subtitle"))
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

    private var manualWarningBanner: some View {
        SurfaceCard(padding: 14, tint: .orange) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.t("fans.manual_banner.title"))
                        .font(.caption.weight(.semibold))
                    Text(state.t("fans.manual_banner.subtitle"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(state.t("fans.restore_auto")) {
                    state.applyFanRequest(.restoreAuto(fanIndex: nil))
                }
                .sysPulseGlassButton(prominent: true)
                .controlSize(.small)
                .disabled(state.isApplyingFan)
            }
        }
    }

    private var unifiedFansTelemetryCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(state.t("tab.fans"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    if let temp = state.vitals?.socPeakTempC {
                        StatusBadge(
                            text: state.f("fans.soc_temp_fmt", temp),
                            color: temp >= 85 ? .red : (temp >= 70 ? .orange : .secondary)
                        )
                        .numericRoll(value: Int(temp.rounded()))
                    }

                    Spacer()

                    StatusBadge(
                        text: (state.hasManualFans ? FanMode.manual : FanMode.auto).localizedLabel(language: state.language),
                        color: state.hasManualFans ? .orange : .green
                    )
                }

                if state.fans.count == 2 {
                    HStack(alignment: .top, spacing: 12) {
                        fanColumn(state.fans[0])
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 1, height: 64)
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
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.0f RPM", fan.actualRPM))
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .numericRoll(value: Int(fan.actualRPM.rounded()))
            }

            AnimatedGaugeBar(progress: progress, tint: tint, height: 6)

            HStack {
                Text(state.f("fans.target_fmt", fan.targetRPM))
                Spacer()
                Text(state.f("fans.range_fmt", fan.minRPM, fan.maxRPM))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controlCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(state.t("fans.control.title"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle(state.t("fans.control.sync_all"), isOn: $syncAllFans.animation(SysPulseMotion.smooth))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption2)
                }

                LiquidGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        Button(state.t("fans.control.auto")) {
                            state.applyFanRequest(.restoreAuto(fanIndex: nil))
                        }
                        .sysPulseGlassButton()
                        .controlSize(.small)
                        .disabled(state.isApplyingFan)

                        ForEach([35, 60, 85, 100], id: \.self) { pct in
                            Button(pct == 100 ? state.t("fans.control.max") : "\(pct)%") {
                                applyPresetPercent(Double(pct))
                            }
                            .sysPulseGlassButton()
                            .controlSize(.small)
                            .disabled(state.isApplyingFan)
                        }
                    }
                }

                if syncAllFans, let refFan = state.fans.first {
                    let rpm = rpmForPercent(sharedPercent, min: refFan.minRPM, max: refFan.maxRPM)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(state.t("fans.control.all_target"))
                                .font(.caption)
                            Spacer()
                            Text(String(format: "%.0f%% (~%.0f RPM)", sharedPercent, rpm))
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                        }
                        Slider(value: $sharedPercent, in: 0...100, step: 1)
                    }
                    .transition(.opacity)
                } else {
                    VStack(spacing: 8) {
                        ForEach(state.fans) { fan in
                            let currentDraft = draftRPMByIndex[fan.index] ?? fan.targetRPM
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(fan.localizedName(totalFans: state.fans.count, language: state.language))
                                        .font(.caption)
                                    Spacer()
                                    Text(String(format: "%.0f RPM", currentDraft))
                                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                        .monospacedDigit()
                                }
                                Slider(
                                    value: Binding(
                                        get: { draftRPMByIndex[fan.index] ?? fan.targetRPM },
                                        set: { draftRPMByIndex[fan.index] = $0 }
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
                    .sysPulseGlassButton(prominent: true)
                    .controlSize(.small)
                    .disabled(state.isApplyingFan)

                    Spacer()

                    if !state.isSMCHelperInstalled {
                        Text(state.t("fans.helper.note_prompt"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }

                if state.isSMCHelperInstalled && !state.helperNeedsUpgrade {
                    Rectangle()
                        .fill(Color.primary.opacity(0.06))
                        .frame(height: 0.7)

                    HStack(spacing: 6) {
                        Image(systemName: "bolt.shield.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                        Text(state.t("fans.helper.installed_title"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if state.isManagingHelper {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Button(state.t("fans.helper.uninstall")) {
                                state.uninstallSMCHelper()
                            }
                            .sysPulseGlassButton()
                            .controlSize(.mini)
                        }
                    }
                }

                if let msg = state.fanActionMessage {
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(state.fanActionIsError ? .red : .green)
                        .transition(.opacity)
                }
            }
        }
        .animation(SysPulseMotion.smooth, value: syncAllFans)
    }

    private var autoCurveCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(state.t("fans.curve.title"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle(state.t("fans.curve.enable"), isOn: $state.prefs.fanAutoCurveEnabled.animation(SysPulseMotion.smooth))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption2)
                        .disabled(!state.isSMCHelperInstalled)
                }

                if !state.isSMCHelperInstalled {
                    Text(state.t("fans.curve.requires_helper"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if state.prefs.fanAutoCurveEnabled {
                    VStack(alignment: .leading, spacing: 10) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 0.7)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(state.f("fans.curve.start_temp_fmt", state.prefs.fanCurveStartTempC))
                                .font(.caption2)
                                .monospacedDigit()
                            Slider(value: $state.prefs.fanCurveStartTempC, in: 50...85, step: 1)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(state.f("fans.curve.high_temp_fmt", max(state.prefs.fanCurveStartTempC + 5, state.prefs.fanCurveHighTempC)))
                                .font(.caption2)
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
                                .font(.caption2)
                                .monospacedDigit()
                            Slider(value: $state.prefs.fanCurveHighPercent, in: 35...100, step: 5)
                        }

                        Text(state.t("fans.curve.hysteresis_note"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(SysPulseMotion.smooth, value: state.prefs.fanAutoCurveEnabled)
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

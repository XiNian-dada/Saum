import SwiftUI
import SysPulseCore

struct FansTabView: View {
    @Bindable var state: AppState

    @State private var syncAllFans = true
    @State private var sharedPercent: Double = 50.0
    @State private var draftRPMByIndex: [Int: Double] = [:]
    @State private var initializedDrafts = false

    var body: some View {
        VStack(spacing: 10) {
            if state.fans.isEmpty {
                SurfaceCard {
                    VStack(spacing: 6) {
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
                helperStatusCard

                if state.hasManualFans {
                    manualWarningBanner
                }

                ForEach(state.fans) { fan in
                    fanTelemetryCard(fan)
                }

                controlCard
                autoCurveCard
            }
        }
        .onAppear {
            syncDraftsFromHardware(force: !initializedDrafts)
        }
        .onChange(of: state.fans.count) { _, _ in
            syncDraftsFromHardware(force: true)
        }
    }

    private var helperStatusCard: some View {
        SurfaceCard {
            HStack(spacing: 8) {
                Image(systemName: state.isSMCHelperInstalled ? "bolt.shield.fill" : "lock.shield")
                    .foregroundStyle(state.isSMCHelperInstalled ? (state.helperNeedsUpgrade ? .orange : .green) : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.isSMCHelperInstalled ? state.t("fans.helper.installed_title") : state.t("fans.helper.missing_title"))
                        .font(.caption.weight(.semibold))
                    Text(state.isSMCHelperInstalled ? state.t("fans.helper.installed_subtitle") : state.t("fans.helper.missing_subtitle"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if state.isManagingHelper {
                    ProgressView()
                        .controlSize(.small)
                } else if state.helperNeedsUpgrade {
                    Button(state.t("fans.helper.upgrade")) {
                        state.installSMCHelper()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else if state.isSMCHelperInstalled {
                    Button(state.t("fans.helper.uninstall")) {
                        state.uninstallSMCHelper()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button(state.t("fans.helper.install")) {
                        state.installSMCHelper()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    private var manualWarningBanner: some View {
        SurfaceCard {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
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
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(state.isApplyingFan)
            }
        }
    }

    private func fanTelemetryCard(_ fan: FanInfo) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(fan.localizedName(totalFans: state.fans.count, language: state.language))
                        .font(.caption.weight(.semibold))
                    StatusBadge(
                        text: fan.mode.localizedLabel(language: state.language),
                        color: fan.mode == .manual ? .orange : .green
                    )
                    if let temp = state.vitals?.socPeakTempC, fan.index == 0 {
                        StatusBadge(
                            text: state.f("fans.soc_temp_fmt", temp),
                            color: temp >= 85 ? .red : (temp >= 70 ? .orange : .secondary)
                        )
                    }
                    Spacer()
                    Text(String(format: "%.0f RPM", fan.actualRPM))
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                }

                ProgressView(
                    value: max(0, min(fan.maxRPM - fan.minRPM, fan.actualRPM - fan.minRPM)),
                    total: max(1, fan.maxRPM - fan.minRPM)
                )
                .tint(fan.mode == .manual ? .orange : .accentColor)

                HStack {
                    Text(state.f("fans.target_fmt", fan.targetRPM))
                    Spacer()
                    Text(state.f("fans.range_fmt", fan.minRPM, fan.maxRPM))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
    }

    private var controlCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.t("fans.control.title"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle(state.t("fans.control.sync_all"), isOn: $syncAllFans)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption2)
                }

                HStack(spacing: 6) {
                    Button(state.t("fans.control.auto")) {
                        state.applyFanRequest(.restoreAuto(fanIndex: nil))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(state.isApplyingFan)

                    ForEach([35, 60, 85, 100], id: \.self) { pct in
                        Button(pct == 100 ? state.t("fans.control.max") : "\(pct)%") {
                            applyPresetPercent(Double(pct))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(state.isApplyingFan)
                    }
                }

                if syncAllFans, let refFan = state.fans.first {
                    let rpm = rpmForPercent(sharedPercent, min: refFan.minRPM, max: refFan.maxRPM)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(state.t("fans.control.all_target"))
                                .font(.caption)
                            Spacer()
                            Text(String(format: "%.0f%% (~%.0f RPM)", sharedPercent, rpm))
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                        }
                        Slider(value: $sharedPercent, in: 0...100, step: 1)
                    }
                } else {
                    ForEach(state.fans) { fan in
                        let currentDraft = draftRPMByIndex[fan.index] ?? fan.targetRPM
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(fan.localizedName(totalFans: state.fans.count, language: state.language))
                                    .font(.caption)
                                Spacer()
                                Text(String(format: "%.0f RPM", currentDraft))
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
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
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(state.isApplyingFan)

                    Spacer()

                    Text(state.isSMCHelperInstalled ? state.t("fans.helper.note_installed") : state.t("fans.helper.note_prompt"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }

                if let msg = state.fanActionMessage {
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(state.fanActionIsError ? .red : .green)
                }
            }
        }
    }

    private var autoCurveCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(state.t("fans.curve.title"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle(state.t("fans.curve.enable"), isOn: $state.prefs.fanAutoCurveEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption2)
                        .disabled(!state.isSMCHelperInstalled)
                }

                if !state.isSMCHelperInstalled {
                    Text(state.t("fans.curve.requires_helper"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(state.f("fans.curve.start_temp_fmt", state.prefs.fanCurveStartTempC))
                                .font(.caption2)
                                .monospacedDigit()
                            Spacer()
                            Text(state.f("fans.curve.high_temp_fmt", state.prefs.fanCurveHighTempC))
                                .font(.caption2)
                                .monospacedDigit()
                        }
                        HStack(spacing: 10) {
                            Slider(value: $state.prefs.fanCurveStartTempC, in: 50...85, step: 1)
                            Slider(
                                value: Binding(
                                    get: { max(state.prefs.fanCurveStartTempC + 5, state.prefs.fanCurveHighTempC) },
                                    set: { state.prefs.fanCurveHighTempC = max(state.prefs.fanCurveStartTempC + 5, $0) }
                                ),
                                in: 60...100,
                                step: 1
                            )
                        }
                        HStack {
                            Text(state.f("fans.curve.high_pct_fmt", state.prefs.fanCurveHighPercent))
                                .font(.caption2)
                                .monospacedDigit()
                            Slider(value: $state.prefs.fanCurveHighPercent, in: 35...100, step: 5)
                        }
                        Text(state.t("fans.curve.hysteresis_note"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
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

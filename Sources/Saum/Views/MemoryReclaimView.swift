import SwiftUI
import SaumCore

struct MemoryReclaimView: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingQuit: [PreparedMemoryQuitTarget] = []

    private var isBusy: Bool {
        state.memoryReclaim.isPurgingFileCache || state.memoryReclaim.isQuittingBatch
    }

    private var pressure: MemoryPressureLevel { state.vitals?.memoryPressure ?? .unknown }

    private var pressureColor: Color {
        switch pressure {
        case .normal: SaumPalette.normal.opacity(0.8)
        case .warning: SaumPalette.warning
        case .critical: SaumPalette.critical
        case .unknown: Color.readableSecondary
        }
    }

    var body: some View {
        let candidates = state.memoryReclaimCandidates()
        VStack(spacing: 0) {
            header
            SaumHairlineDivider(prominent: true)
            ScrollView {
                VStack(spacing: 12) {
                    if state.memoryReclaim.lastOutcome != nil || state.memoryReclaim.lastErrorMessage != nil {
                        outcomeBanner.transition(.opacity)
                    }
                    if let vitals = state.vitals {
                        let breakdown = MemoryBreakdown(vitals: vitals)
                        breakdownCard(breakdown)
                        purgeCard(breakdown)
                    } else {
                        SurfaceCard(padding: 14) {
                            Text(state.t("memory.reclaim.loading"))
                                .font(.callout)
                                .foregroundStyle(Color.readableSecondary)
                        }
                    }
                    candidatesCard(candidates)
                }
                .padding(16)
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.disclosure, value: state.memoryReclaim.lastOutcome != nil)
        .onExitCommand { state.closeMemoryReclaim() }
        .confirmationDialog(
            confirmationTitle(pendingQuit),
            isPresented: Binding(
                get: { !pendingQuit.isEmpty },
                set: { if !$0 { pendingQuit = [] } }
            ),
            titleVisibility: .visible,
            presenting: pendingQuit.isEmpty ? nil : pendingQuit
        ) { targetsToQuit in
            Button(state.t("memory.reclaim.confirm.action"), role: .destructive) {
                state.gracefullyQuitPreparedMemoryTargets(targetsToQuit)
                pendingQuit = []
            }
            Button(state.t("common.cancel"), role: .cancel) { pendingQuit = [] }
        } message: { targetsToQuit in
            Text(confirmationMessage(targetsToQuit))
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(state.t("memory.reclaim.title"))
                .font(.title3.weight(.semibold))
            StatusBadge(text: pressure.localizedLabel(language: state.language), color: pressureColor)
            Spacer(minLength: 4)
            Button(state.t("memory.reclaim.all_processes")) {
                state.closeMemoryReclaim()
                state.inspectMemoryConsumers()
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            Button(state.t("settings.done")) { state.closeMemoryReclaim() }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var outcomeBanner: some View {
        SurfaceCard(padding: 12, tint: state.memoryReclaim.lastErrorMessage == nil ? SaumPalette.info : SaumPalette.warning) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: state.memoryReclaim.lastErrorMessage == nil ? "chart.bar.xaxis" : "exclamationmark.triangle.fill")
                    .foregroundStyle(state.memoryReclaim.lastErrorMessage == nil ? SaumPalette.info : SaumPalette.warning)
                VStack(alignment: .leading, spacing: 5) {
                    if let error = state.memoryReclaim.lastErrorMessage {
                        Text(error).font(.callout)
                    }
                    if let outcome = state.memoryReclaim.lastOutcome {
                        Text(outcomeTitle(outcome)).font(.callout.weight(.semibold)).monospacedDigit()
                        Text(outcomeMetrics(outcome))
                            .font(.callout)
                            .monospacedDigit()
                        Text(outcomeNote(outcome))
                            .font(.caption)
                            .foregroundStyle(Color.readableSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    withAnimation(reduceMotion ? nil : SaumMotion.disclosure) {
                        state.memoryReclaim.lastOutcome = nil
                        state.memoryReclaim.lastErrorMessage = nil
                    }
                } label: {
                    Image(systemName: "xmark").font(.caption.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.readableSecondary)
                .help(state.t("memory.reclaim.outcome.dismiss"))
                .accessibilityLabel(state.t("memory.reclaim.outcome.dismiss"))
            }
        }
    }

    private func breakdownCard(_ breakdown: MemoryBreakdown) -> some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(state.t("memory.reclaim.breakdown.title"))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Spacer(minLength: 4)
                    Text(state.f("memory.reclaim.free_fmt", SaumFormat.bytes(breakdown.freeBytes)))
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(Color.readableSecondary)
                }
                Text(state.f("memory.reclaim.used_total_fmt", SaumFormat.bytes(breakdown.usedBytes), SaumFormat.bytes(breakdown.totalBytes)))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                memoryBar(breakdown)
                Grid(horizontalSpacing: 24, verticalSpacing: 8) {
                    GridRow {
                        legendItem("memory.reclaim.legend.app", bytes: breakdown.appBytes, color: .blue)
                        legendItem("memory.reclaim.legend.wired", bytes: breakdown.wiredBytes, color: .indigo)
                    }
                    GridRow {
                        legendItem("memory.reclaim.legend.compressed", bytes: breakdown.compressedBytes, color: .orange)
                        legendItem("memory.reclaim.legend.cached", bytes: breakdown.cachedBytes, color: .teal)
                    }
                }
                if breakdown.swapUsedBytes > 0 {
                    let hasPressure = breakdown.pressure == .warning || breakdown.pressure == .critical
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(state.t("memory.reclaim.swap_title"))
                                .font(.callout.weight(.medium))
                            Spacer(minLength: 4)
                            Text("\(SaumFormat.bytes(breakdown.swapUsedBytes)) / \(SaumFormat.bytes(breakdown.swapTotalBytes))")
                                .font(.callout.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(hasPressure ? pressureColor : Color.readableSecondary)
                        }
                        AnimatedGaugeBar(progress: breakdown.swapFraction, tint: hasPressure ? pressureColor : SaumPalette.neutral)
                        Text(state.t("memory.reclaim.swap_note"))
                            .font(.caption)
                            .foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous).fill(.quinary))
                } else {
                    Text(state.t("memory.reclaim.swap_empty"))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Color.readableSecondary)
                }
            }
        }
    }

    private func memoryBar(_ breakdown: MemoryBreakdown) -> some View {
        let segments: [(fraction: Double, color: Color)] = [
            (breakdown.appFraction, .blue), (breakdown.wiredFraction, .indigo),
            (breakdown.compressedFraction, .orange), (breakdown.cachedFraction, .teal),
            (breakdown.freeFraction, Color.primary.opacity(0.08))
        ].filter { $0.fraction > 0 }
        return GeometryReader { geometry in
            let availableWidth = max(0, geometry.size.width - CGFloat(max(0, segments.count - 1)))
            HStack(spacing: 1) {
                ForEach(segments.indices, id: \.self) { index in
                    Rectangle()
                        .fill(segments[index].color)
                        .frame(width: availableWidth * CGFloat(segments[index].fraction))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.08))
            .clipShape(Capsule())
        }
        .frame(height: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.t("memory.reclaim.breakdown.title"))
        .accessibilityValue(state.f("memory.reclaim.free_fmt", SaumFormat.bytes(breakdown.freeBytes)))
        .help(state.f("memory.reclaim.free_fmt", SaumFormat.bytes(breakdown.freeBytes)))
    }

    private func legendItem(_ key: String, bytes: UInt64, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(state.t(key)).foregroundStyle(Color.readableSecondary)
            Spacer(minLength: 4)
            Text(SaumFormat.bytes(bytes)).monospacedDigit()
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity)
    }

    private func purgeCard(_ breakdown: MemoryBreakdown) -> some View {
        SurfaceCard(padding: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(state.t("memory.reclaim.purge.title")).font(.headline)
                        StatusBadge(text: SaumFormat.bytes(breakdown.cachedBytes), color: .secondary)
                    }
                    Text(state.t("memory.reclaim.purge.subtitle"))
                        .font(.callout)
                        .foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { state.runFileCachePurge() } label: {
                    HStack(spacing: 5) {
                        if state.memoryReclaim.isPurgingFileCache {
                            ProgressView().controlSize(.small)
                        }
                        Text(state.t("memory.reclaim.purge.action"))
                    }
                }
                .compactPillButton(breakdown.hasMeaningfulCache ? .prominent : .neutral)
                .disabled(isBusy)
                .fixedSize()
            }
        }
    }

    private func candidatesCard(_ candidates: [MemoryReclaimCandidate]) -> some View {
        let selected = candidates.filter { state.memoryReclaim.selectedPIDs.contains($0.pid) && !state.terminatingPIDs.contains($0.pid) }
        return SurfaceCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(state.t("memory.reclaim.candidates.title")).font(.headline)
                    Spacer(minLength: 4)
                    if !selected.isEmpty {
                        Button(state.f("memory.reclaim.quit_selected_fmt", selected.count), role: .destructive) {
                            pendingQuit = state.prepareMemoryQuitTargets(for: selected)
                        }
                            .compactPillButton(.destructive)
                            .disabled(isBusy)
                    } else if state.memoryReclaim.isQuittingBatch {
                        Text(state.t("processes.quitting"))
                            .font(.callout)
                            .foregroundStyle(Color.readableSecondary)
                    }
                }
                Text(state.t("memory.reclaim.candidates.subtitle"))
                    .font(.subheadline)
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if candidates.isEmpty {
                    Text(state.t(state.isSamplingProcesses ? "memory.reclaim.loading" : "memory.reclaim.candidates.empty"))
                        .font(.callout)
                        .foregroundStyle(Color.readableSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                } else {
                    VStack(spacing: 2) {
                        ForEach(candidates) { candidate in
                            candidateRow(candidate)
                            if candidate.id != candidates.last?.id { SaumHairlineDivider(leadingInset: 34) }
                        }
                    }
                }
            }
        }
    }

    private func candidateRow(_ candidate: MemoryReclaimCandidate) -> some View {
        let isSelected = state.memoryReclaim.selectedPIDs.contains(candidate.pid)
        let isQuitting = state.terminatingPIDs.contains(candidate.pid)
        return HStack(spacing: 8) {
            Button { state.toggleMemoryReclaimSelection(pid: candidate.pid) } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.readableSecondary)
                    .frame(width: 22, height: 28)
            }
            .buttonStyle(.plain)
            .disabled(isBusy || isQuitting)
            .accessibilityLabel(state.f("memory.reclaim.select_fmt", candidate.displayName))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            ProcessIconView(executablePath: candidate.executablePath, size: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(candidate.displayName).font(.callout.weight(.medium)).lineLimit(1)
                    if candidate.processCount > 1 {
                        StatusBadge(text: state.f("memory.reclaim.process_count_fmt", candidate.processCount), color: .secondary)
                    }
                    if !candidate.isGUIApp {
                        StatusBadge(text: state.t("memory.reclaim.background"), color: .secondary)
                    }
                }
                if let detail = candidate.contextDetail, !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(SaumFormat.bytes(candidate.totalMemoryBytes))
                .font(.callout.weight(.medium))
                .monospacedDigit()
            if isQuitting {
                Text(state.t("processes.quitting")).font(.subheadline).foregroundStyle(Color.readableSecondary)
            } else {
                Button(state.t("memory.reclaim.quit")) {
                    pendingQuit = state.prepareMemoryQuitTargets(for: [candidate])
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 2)
        .interactiveRow(cornerRadius: SaumRadius.row)
    }

    private func outcomeTitle(_ outcome: MemoryReclaimOutcome) -> String {
        switch outcome.kind {
        case .fileCachePurge: state.t("memory.reclaim.purge.completed")
        case .gracefulQuit(let requestedCount, let exitedCount):
            state.f("memory.reclaim.outcome.quit_count_fmt", exitedCount, requestedCount)
        }
    }

    private func outcomeMetrics(_ outcome: MemoryReclaimOutcome) -> String {
        switch outcome.kind {
        case .fileCachePurge:
            outcome.cachedReleasedBytes > 0
                ? state.f("memory.reclaim.outcome.cache_fmt", SaumFormat.bytes(outcome.cachedReleasedBytes))
                : state.t("memory.reclaim.outcome.cache_unchanged")
        case .gracefulQuit:
            state.f("memory.reclaim.outcome.memory_fmt", SaumFormat.bytes(outcome.usedReducedBytes), SaumFormat.bytes(outcome.swapReducedBytes))
        }
    }

    private func outcomeNote(_ outcome: MemoryReclaimOutcome) -> String {
        switch outcome.kind {
        case .fileCachePurge: state.t("memory.reclaim.outcome.cache_note")
        case .gracefulQuit:
            state.t(outcome.swapReducedBytes == 0 ? "memory.reclaim.outcome.swap_pending" : "memory.reclaim.outcome.observed_note")
        }
    }

    private func confirmationTitle(_ targets: [PreparedMemoryQuitTarget]) -> String {
        if targets.count == 1, let candidate = targets.first?.candidate {
            return state.f("memory.reclaim.confirm.single_title_fmt", candidate.displayName)
        }
        return state.f("memory.reclaim.confirm.batch_title_fmt", targets.count)
    }

    private func confirmationMessage(_ targets: [PreparedMemoryQuitTarget]) -> String {
        let candidates = targets.map(\.candidate)
        let bytes = candidates.reduce(UInt64(0)) { $0 + $1.totalMemoryBytes }
        if candidates.count == 1, let candidate = candidates.first {
            let key = candidate.isGUIApp ? "memory.reclaim.confirm.app_message_fmt" : "memory.reclaim.confirm.background_message_fmt"
            return state.f(key, candidate.displayName, SaumFormat.bytes(bytes))
        }
        let names = candidates.prefix(4).map(\.displayName).joined(separator: ", ")
        let summary = candidates.count > 4 ? state.f("memory.reclaim.confirm.more_names_fmt", names) : names
        return state.f("memory.reclaim.confirm.batch_message_fmt", summary, SaumFormat.bytes(bytes))
    }
}

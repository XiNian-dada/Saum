import SwiftUI
import SaumCore

struct MemoryReclaimView: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var firstProcessReadFailed = false
    @State private var pendingQuit: [PreparedMemoryQuitTarget] = []

    private enum ScrollTarget: Hashable { case outcome }

    private var isBusy: Bool {
        state.memoryReclaim.isPurgingFileCache || state.memoryReclaim.isQuittingBatch
    }

    private var pressure: MemoryPressureLevel { state.vitals?.memoryPressure ?? .unknown }

    private var pressureColor: Color {
        switch pressure {
        case .normal: SaumPalette.normal
        case .warning: SaumPalette.warning
        case .critical: SaumPalette.critical
        case .unknown: Color.readableSecondary
        }
    }

    var body: some View {
        let candidates = state.memoryReclaimCandidates()
        VStack(spacing: 0) {
            header
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    content(candidates)
                        .padding(16)
                }
                .onChange(of: state.memoryReclaim.lastOutcome) { _, outcome in
                    if outcome != nil { proxy.scrollTo(ScrollTarget.outcome, anchor: .top) }
                }
                .onChange(of: state.memoryReclaim.lastErrorMessage) { _, error in
                    if error != nil { proxy.scrollTo(ScrollTarget.outcome, anchor: .top) }
                }
            }
        }
        .onChange(of: candidates.map(\.pid)) { _, pids in
            if !state.memoryReclaim.selectedPIDs.isSubset(of: pids) {
                state.memoryReclaim.selectedPIDs.formIntersection(pids)
            }
        }
        .onExitCommand {
            if pendingQuit.isEmpty {
                state.closeMemoryReclaim()
            } else {
                pendingQuit = []
            }
        }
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
                defer { pendingQuit = [] }
                guard state.memoryReclaim.isPresented, !isBusy else { return }
                state.gracefullyQuitPreparedMemoryTargets(targetsToQuit)
            }
            .disabled(isBusy)
            Button(state.t("common.cancel"), role: .cancel) { pendingQuit = [] }
        } message: { targetsToQuit in
            Text(confirmationMessage(targetsToQuit))
        }
    }

    private func content(_ candidates: [MemoryReclaimCandidate]) -> some View {
        VStack(spacing: SaumSpace.section) {
            if state.memoryReclaim.lastOutcome != nil || state.memoryReclaim.lastErrorMessage != nil {
                outcomeBanner
                    .id(ScrollTarget.outcome)
                    .transition(.opacity)
            }
            if let vitals = state.vitals, vitals.memoryTotalBytes > 0, vitals.memoryUsedBytes > 0 {
                let breakdown = MemoryBreakdown(vitals: vitals)
                breakdownCard(breakdown)
                purgeCard(breakdown)
            } else {
                SurfaceCard {
                    Text(state.t(state.vitals == nil ? "memory.reclaim.loading" : "memory.reclaim.vitals_unavailable"))
                        .readableSecondaryText(font: .callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            candidatesCard(candidates)
        }
        .animation(reduceMotion ? nil : SaumMotion.disclosure, value: state.memoryReclaim.lastOutcome != nil || state.memoryReclaim.lastErrorMessage != nil)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SaumSpace.md) {
                headerTitle
                Spacer(minLength: SaumSpace.xs)
                headerActions
            }
            VStack(alignment: .leading, spacing: SaumSpace.md) {
                headerTitle
                headerActions.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, SaumSpace.section)
    }

    private var headerTitle: some View {
        HStack(spacing: SaumSpace.md) {
            Text(state.t("memory.reclaim.title"))
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            StatusBadge(text: pressure.localizedLabel(language: state.language), color: contrast == .increased ? .primary : pressureColor)
        }
    }

    private var headerActions: some View {
        HStack(spacing: SaumSpace.md) {
            Button(state.t("memory.reclaim.all_processes")) {
                state.closeMemoryReclaim()
                state.processSearchQuery = ""
                state.inspectMemoryConsumers()
            }
            .buttonStyle(.bordered)
            Button(state.t("settings.done")) { state.closeMemoryReclaim() }
                .buttonStyle(.borderedProminent)
        }
        .controlSize(.regular)
        .fixedSize()
    }

    private var outcomeBanner: some View {
        SurfaceCard(padding: 12, tint: state.memoryReclaim.lastErrorMessage == nil ? SaumPalette.info : SaumPalette.warning) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: state.memoryReclaim.lastErrorMessage == nil ? "chart.bar.xaxis" : "exclamationmark.triangle.fill")
                    .foregroundStyle(state.memoryReclaim.lastErrorMessage == nil ? SaumPalette.info : SaumPalette.warning)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    if let error = state.memoryReclaim.lastErrorMessage {
                        Text(error).font(.callout).monospacedDigit()
                    }
                    if let outcome = state.memoryReclaim.lastOutcome {
                        Text(outcomeTitle(outcome)).font(.callout.weight(.semibold)).monospacedDigit()
                        if outcome.before.usedBytes > 0 && outcome.after.usedBytes > 0 {
                            Text(outcomeMetrics(outcome))
                                .font(.callout)
                                .monospacedDigit()
                            Text(outcomeNote(outcome))
                                .readableSecondaryText(font: .caption)
                        } else {
                            Text(state.t("memory.reclaim.outcome.unavailable"))
                                .readableSecondaryText(font: .callout)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                Button {
                    withAnimation(reduceMotion ? nil : SaumMotion.disclosure) {
                        state.memoryReclaim.lastOutcome = nil
                        state.memoryReclaim.lastErrorMessage = nil
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.readableSecondary)
                .help(state.t("memory.reclaim.outcome.dismiss"))
                .accessibilityLabel(state.t("memory.reclaim.outcome.dismiss"))
            }
        }
    }

    private func breakdownCard(_ breakdown: MemoryBreakdown) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: SaumSpace.section) {
                HStack {
                    Text(state.t("memory.reclaim.breakdown.title"))
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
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
                ViewThatFits(in: .horizontal) {
                    Grid(horizontalSpacing: SaumSpace.content, verticalSpacing: SaumSpace.md) {
                        GridRow {
                            legendItem("memory.reclaim.legend.app", bytes: breakdown.appBytes, color: .blue)
                            legendItem("memory.reclaim.legend.wired", bytes: breakdown.wiredBytes, color: .indigo)
                        }
                        GridRow {
                            legendItem("memory.reclaim.legend.compressed", bytes: breakdown.compressedBytes, color: .orange)
                            legendItem("memory.reclaim.legend.cached", bytes: breakdown.cachedBytes, color: .teal)
                        }
                    }
                    VStack(spacing: SaumSpace.sm) {
                        legendItem("memory.reclaim.legend.app", bytes: breakdown.appBytes, color: .blue)
                        legendItem("memory.reclaim.legend.wired", bytes: breakdown.wiredBytes, color: .indigo)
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
                                .foregroundStyle(hasPressure && contrast != .increased ? pressureColor : Color.readableSecondary)
                                .fixedSize()
                        }
                        AnimatedGaugeBar(progress: breakdown.swapFraction, tint: hasPressure ? pressureColor : SaumPalette.neutral)
                        Text(state.t("memory.reclaim.swap_note"))
                            .font(.caption)
                            .foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .background {
                        let shape = RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
                        shape.fill(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : Color.primary.opacity(0.05))
                            .overlay(shape.strokeBorder(contrast == .increased ? Color(nsColor: .separatorColor) : .clear, lineWidth: SaumStroke.increased))
                    }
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
            (breakdown.freeFraction, Color.clear)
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
            .background(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : Color.primary.opacity(contrast == .increased ? 0.16 : 0.08))
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(contrast == .increased ? 0.50 : 0.12), lineWidth: SaumStroke.regular))
        }
        .frame(height: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.t("memory.reclaim.breakdown.title"))
        .accessibilityValue(state.f("memory.reclaim.used_total_fmt", SaumFormat.bytes(breakdown.usedBytes), SaumFormat.bytes(breakdown.totalBytes)))
        .help(state.f("memory.reclaim.free_fmt", SaumFormat.bytes(breakdown.freeBytes)))
    }

    private func legendItem(_ key: String, bytes: UInt64, color: Color) -> some View {
        HStack(spacing: SaumSpace.xs) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(state.t(key)).foregroundStyle(Color.readableSecondary)
            Spacer(minLength: 4)
            Text(SaumFormat.bytes(bytes)).monospacedDigit().fixedSize()
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func purgeCard(_ breakdown: MemoryBreakdown) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: SaumSpace.md) {
                HStack(spacing: SaumSpace.md) {
                    Text(state.t("memory.reclaim.purge.title"))
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    StatusBadge(text: SaumFormat.bytes(breakdown.cachedBytes), color: Color.readableSecondary)
                    Spacer(minLength: 0)
                    Button { state.runFileCachePurge() } label: {
                        HStack(spacing: 5) {
                            if state.memoryReclaim.isPurgingFileCache {
                                ProgressView().controlSize(.small).accessibilityHidden(true)
                            }
                            Text(state.t("memory.reclaim.purge.action"))
                        }
                    }
                    .compactPillButton(breakdown.hasMeaningfulCache ? .prominent : .neutral)
                    .disabled(isBusy || breakdown.cachedBytes == 0)
                    .fixedSize()
                }
                Text(state.t("memory.reclaim.purge.subtitle"))
                    .readableSecondaryText(font: .callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func candidatesCard(_ candidates: [MemoryReclaimCandidate]) -> some View {
        let selected = candidates.filter { state.memoryReclaim.selectedPIDs.contains($0.pid) && !state.terminatingPIDs.contains($0.pid) }
        return SurfaceCard(padding: SaumSpace.list) {
            VStack(alignment: .leading, spacing: SaumSpace.md) {
                HStack(spacing: SaumSpace.xs) {
                    Text(state.t("memory.reclaim.candidates.title"))
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if state.memoryReclaim.isQuittingBatch {
                        Text(state.t("processes.quitting"))
                            .readableSecondaryText(font: .callout)
                            .fixedSize()
                    } else if !selected.isEmpty {
                        Button(state.f("memory.reclaim.quit_selected_fmt", selected.count), role: .destructive) {
                            pendingQuit = state.prepareMemoryQuitTargets(for: selected)
                        }
                        .monospacedDigit()
                        .compactPillButton(.destructive)
                        .disabled(isBusy)
                        .fixedSize()
                    }
                }
                .padding(.top, SaumSpace.xs)
                .padding(.horizontal, SaumSpace.sm)
                Text(state.t("memory.reclaim.candidates.subtitle"))
                    .font(.subheadline)
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, SaumSpace.sm)
                if candidates.isEmpty {
                    emptyCandidates
                        .readableSecondaryText(font: .callout)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, SaumSpace.sm)
                        .padding(.vertical, 16)
                } else {
                    VStack(spacing: SaumSpace.xxs) {
                        ForEach(candidates) { candidate in
                            candidateRow(candidate)
                            if candidate.id != candidates.last?.id {
                                Divider().padding(.leading, 36).padding(.trailing, SaumSpace.sm)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var emptyCandidates: some View {
        if !state.processTreeRoots.isEmpty || state.lastFullProcessSampleAt != nil {
            Text(state.t("memory.reclaim.candidates.empty"))
        } else if firstProcessReadFailed {
            VStack(spacing: SaumSpace.md) {
                Text(state.t("audit.incomplete"))
                Button(state.t("header.refresh.help")) {
                    state.scheduleFullProcessRefreshIfStale(delayMs: 0)
                    firstProcessReadFailed = false
                }
                .buttonStyle(.bordered)
            }
        } else {
            Text(state.t("memory.reclaim.loading"))
                .task {
                    // Join the refresh started by openMemoryReclaim without starting a second sample.
                    await state.pendingTabRefreshTask?.value
                    guard !Task.isCancelled, state.lastFullProcessSampleAt == nil else { return }
                    firstProcessReadFailed = true
                }
        }
    }

    private func candidateRow(_ candidate: MemoryReclaimCandidate) -> some View {
        let isSelected = state.memoryReclaim.selectedPIDs.contains(candidate.pid)
        let isQuitting = state.terminatingPIDs.contains(candidate.pid)
        let processLabel = state.f("processes.pid_label_fmt", SaumFormat.pid(candidate.pid))
        let identity = candidate.displayName + " · " + processLabel
        return HStack(spacing: SaumSpace.sm) {
            Button { state.toggleMemoryReclaimSelection(pid: candidate.pid) } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.readableSecondary)
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy || isQuitting)
            .accessibilityLabel(state.f("memory.reclaim.select_fmt", candidate.displayName))
            .accessibilityValue(processLabel)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .help(state.f("memory.reclaim.select_fmt", identity))
            ProcessIconView(executablePath: candidate.executablePath, size: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                HStack(spacing: 5) {
                    Text(candidate.displayName)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if candidate.processCount > 1 {
                        Text(verbatim: "· " + state.f("memory.reclaim.process_count_fmt", candidate.processCount))
                            .readableSecondaryNumericText(font: .caption)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                if !candidate.isGUIApp || candidate.contextDetail?.isEmpty == false {
                    HStack(spacing: SaumSpace.xs) {
                        if !candidate.isGUIApp {
                            StatusBadge(text: state.t("memory.reclaim.background"), color: Color.readableSecondary)
                        }
                        if let detail = candidate.contextDetail, !detail.isEmpty {
                            Text(detail)
                                .readableSecondaryNumericText()
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .help(candidate.contextDetail.map { identity + "\n" + $0 } ?? identity)
            Text(SaumFormat.bytes(candidate.totalMemoryBytes))
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .fixedSize()
            if isQuitting {
                Text(state.t("processes.quitting")).readableSecondaryText().fixedSize()
            } else {
                Button(state.t("memory.reclaim.quit")) {
                    pendingQuit = state.prepareMemoryQuitTargets(for: [candidate])
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
                .fixedSize()
                .accessibilityValue(identity)
                .help(state.f("memory.reclaim.confirm.single_title_fmt", identity))
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, SaumSpace.sm)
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
        let bytes = targets.reduce(UInt64(0)) { total, item in
            let sum = total.addingReportingOverflow(item.candidate.totalMemoryBytes)
            return sum.overflow ? UInt64.max : sum.partialValue
        }
        if targets.count == 1, let item = targets.first {
            let key = item.terminationTarget.isGUIApplication ? "memory.reclaim.confirm.app_message_fmt" : "memory.reclaim.confirm.background_message_fmt"
            let pid = state.f("processes.pid_label_fmt", SaumFormat.pid(item.candidate.pid))
            return state.f(key, "\(item.candidate.displayName) (\(pid))", SaumFormat.bytes(bytes))
        }
        let names = targets.map { item in
            let pid = state.f("processes.pid_label_fmt", SaumFormat.pid(item.candidate.pid))
            return "\(item.candidate.displayName) (\(pid))"
        }
        let locale = Locale(identifier: L10n.resolvedLanguageCode(for: state.language))
        let summary = names.formatted(.list(type: .and).locale(locale))
        return state.f("memory.reclaim.confirm.batch_message_fmt", summary, SaumFormat.bytes(bytes))
    }
}

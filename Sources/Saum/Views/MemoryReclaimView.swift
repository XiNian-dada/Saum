import SwiftUI
import SaumCore

/// A single clipped track keeps the memory segments and the disk fill on the same baseline.
struct CapacityTrack: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let increased = contrast == .increased
        let track = reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(increased ? 0.16 : 0.08)
        content
            .frame(height: 12)
            .background(track)
            .clipShape(Capsule())
            .overlay {
                if !increased && !reduceTransparency {
                    Capsule().inset(by: SaumStroke.hairline)
                        .strokeBorder(SaumSurface.lightCatchlight, lineWidth: SaumStroke.regular)
                        .allowsHitTesting(false)
                }
                Capsule().strokeBorder(Color.primary.opacity(increased ? 0.55 : 0.14), lineWidth: increased ? SaumStroke.increased : SaumStroke.hairline)
                    .allowsHitTesting(false)
            }
    }
}

struct MemoryReclaimView: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale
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
        .onChange(of: candidates.map(\.pid), initial: true) { _, pids in
            guard !state.memoryReclaim.selectedPIDs.isEmpty || !pendingQuit.isEmpty else { return }
            let eligible = Set(pids)
            if !state.memoryReclaim.selectedPIDs.isSubset(of: eligible) {
                state.memoryReclaim.selectedPIDs.formIntersection(eligible)
            }
            if pendingQuit.contains(where: { !eligible.contains($0.candidate.pid) }) {
                pendingQuit = []
            }
        }
        .onChange(of: state.memoryReclaim.isPresented) { _, visible in
            if !visible { pendingQuit = [] }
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
                guard state.memoryReclaim.isPresented, !isBusy,
                      !targetsToQuit.contains(where: { state.terminatingPIDs.contains($0.candidate.pid) }) else { return }
                state.gracefullyQuitPreparedMemoryTargets(targetsToQuit)
            }
            .disabled(isBusy || targetsToQuit.contains { state.terminatingPIDs.contains($0.candidate.pid) })
            Button(state.t("common.cancel"), role: .cancel) { pendingQuit = [] }
        } message: { targetsToQuit in
            Text(confirmationMessage(targetsToQuit))
        }
    }

    private func content(_ candidates: [MemoryReclaimCandidate]) -> some View {
        let hasOutcome = state.memoryReclaim.lastOutcome != nil || state.memoryReclaim.lastErrorMessage != nil
        let outcomeAnimation = SaumMotion.adaptive(SaumMotion.disclosure, reduceMotion: reduceMotion)
        return VStack(spacing: SaumSpace.section) {
            if hasOutcome {
                outcomeBanner
                    .id(ScrollTarget.outcome)
                    .transition(.opacity.animation(outcomeAnimation))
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
        .animation(reduceMotion ? nil : outcomeAnimation, value: hasOutcome)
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
            .modifier(InstrumentControlFocus())
            Button(state.t("settings.done")) { state.closeMemoryReclaim() }
                .buttonStyle(.borderedProminent)
                .modifier(InstrumentControlFocus())
        }
        .controlSize(.regular)
        .fixedSize()
    }

    private var outcomeBanner: some View {
        let hasError = state.memoryReclaim.lastErrorMessage != nil
        let tint = hasError ? SaumPalette.warning : SaumPalette.info
        return SurfaceCard(padding: 12, tint: tint) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: hasError ? "exclamationmark.triangle.fill" : "chart.bar.xaxis")
                    .foregroundStyle(tint)
                    .contentTransition(.opacity)
                    .animation(SaumMotion.adaptive(SaumMotion.quickFade, reduceMotion: reduceMotion), value: hasError)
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
                    state.memoryReclaim.lastOutcome = nil
                    state.memoryReclaim.lastErrorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(InstrumentControlFocus())
                .foregroundStyle(Color.readableSecondary)
                .help(state.t("memory.reclaim.outcome.dismiss"))
                .accessibilityLabel(state.t("memory.reclaim.outcome.dismiss"))
            }
        }
    }

    private func breakdownCard(_ breakdown: MemoryBreakdown) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: SaumSpace.section) {
                VStack(alignment: .leading, spacing: SaumSpace.xs) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(state.t("memory.reclaim.breakdown.title"))
                            .font(.callout.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: SaumSpace.xs)
                        Text(state.f("memory.reclaim.free_fmt", SaumFormat.bytes(breakdown.freeBytes)))
                            .readableSecondaryNumericText(font: .callout.weight(.medium))
                    }
                    Text(state.f("memory.reclaim.used_total_fmt", SaumFormat.bytes(breakdown.usedBytes), SaumFormat.bytes(breakdown.totalBytes)))
                        .font(.title.weight(.semibold))
                        .fontDesign(.rounded)
                        .appleNumericRoll(value: SaumFormat.bytesDisplayValue(breakdown.usedBytes))
                        .fixedSize(horizontal: false, vertical: true)
                }
                memoryBar(breakdown)
                ViewThatFits(in: .horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: SaumSpace.md) {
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
                    swapCard(breakdown)
                } else {
                    Divider()
                    Label(state.t("memory.reclaim.swap_empty"), systemImage: "arrow.left.arrow.right")
                        .readableSecondaryNumericText()
                }
            }
        }
    }

    private func swapCard(_ breakdown: MemoryBreakdown) -> some View {
        let hasPressure = breakdown.pressure == .warning || breakdown.pressure == .critical
        let tint = contrast == .increased ? Color.primary : (hasPressure ? pressureColor : SaumPalette.neutral)
        let used = SaumFormat.bytes(breakdown.swapUsedBytes)
        let reading = breakdown.swapTotalBytes > 0 ? used + " / " + SaumFormat.bytes(breakdown.swapTotalBytes) : used
        return VStack(alignment: .leading, spacing: SaumSpace.md) {
            HStack(alignment: .firstTextBaseline) {
                Label(state.t("memory.reclaim.swap_title"), systemImage: "arrow.left.arrow.right")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: SaumSpace.xs)
                Text(verbatim: reading)
                    .font(.callout.weight(.semibold))
                    .fontDesign(.rounded)
                    .appleNumericRoll(value: SaumFormat.bytesDisplayValue(breakdown.swapUsedBytes))
                    .foregroundStyle(Color.primary)
                    .fixedSize()
            }
            if breakdown.swapTotalBytes > 0 {
                AnimatedGaugeBar(progress: breakdown.swapFraction, tint: tint)
                    .accessibilityHidden(true)
            }
            Text(state.t("memory.reclaim.swap_note"))
                .font(.subheadline)
                .foregroundStyle(contrast == .increased ? Color.primary : Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(InstrumentWell(radius: SaumRadius.tile))
    }

    private func memoryBar(_ breakdown: MemoryBreakdown) -> some View {
        let components: [(fraction: Double, color: Color)] = [
            (breakdown.appFraction, .blue), (breakdown.wiredFraction, .indigo),
            (breakdown.compressedFraction, .orange), (breakdown.cachedFraction, .teal),
            (breakdown.freeFraction, Color.clear)
        ]
        let scale = max(1, displayScale)
        let fractions = components.map { $0.fraction }
        return GeometryReader { geometry in
            let widths = Self.segmentWidths(fractions, width: geometry.size.width, scale: scale)
            let last = widths.lastIndex { $0 > 0 }
            let gap: CGFloat = contrast == .increased ? 2 : 1
            HStack(spacing: 0) {
                ForEach(components.indices, id: \.self) { index in
                    let span = widths[index]
                    let inset = index == last ? 0 : min(gap, max(0, span - 1 / scale))
                    RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous)
                        .fill(components[index].color)
                        .frame(width: span - inset)
                        .frame(width: span, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(CapacityTrack())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.t("memory.reclaim.breakdown.title"))
        .accessibilityValue(state.f("memory.reclaim.used_total_fmt", SaumFormat.bytes(breakdown.usedBytes), SaumFormat.bytes(breakdown.totalBytes)))
        .help(state.f("memory.reclaim.free_fmt", SaumFormat.bytes(breakdown.freeBytes)))
    }

    // Snap cumulative boundaries so a subpixel component never introduces a full separator.
    private static func segmentWidths(_ fractions: [Double], width: CGFloat, scale: CGFloat) -> [CGFloat] {
        var fraction = 0.0
        var edge: CGFloat = 0
        return fractions.map { part in
            fraction = min(1, fraction + max(0, part))
            let snapped = (width * CGFloat(fraction) * scale).rounded() / scale
            let next = fraction >= 1 ? width : min(width, snapped)
            let span = max(0, next - edge)
            edge = next
            return span
        }
    }

    private func legendItem(_ key: String, bytes: UInt64, color: Color) -> some View {
        HStack(spacing: SaumSpace.sm) {
            Circle().fill(color)
                .frame(width: 8, height: 8)
                .overlay {
                    if contrast == .increased { Circle().strokeBorder(Color.primary, lineWidth: SaumStroke.regular) }
                }
                .accessibilityHidden(true)
            Text(state.t(key)).foregroundStyle(contrast == .increased ? Color.primary : Color.readableSecondary)
            Spacer(minLength: SaumSpace.xs)
            Text(SaumFormat.bytes(bytes)).fontWeight(.semibold).monospacedDigit().fixedSize()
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
                            if state.memoryReclaim.isPurgingFileCache && state.memoryReclaim.isPresented && !reduceMotion {
                                ProgressView().controlSize(.small).accessibilityHidden(true)
                            }
                            Text(state.t("memory.reclaim.purge.action"))
                        }
                    }
                    .compactPillButton(breakdown.hasMeaningfulCache ? .prominent : .neutral)
                    .insetCapsuleFocus()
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
                        .insetCapsuleFocus()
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
                                Divider().padding(.leading, 60).padding(.trailing, SaumSpace.sm)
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
                .modifier(InstrumentControlFocus())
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
        let footprint = SaumFormat.bytes(candidate.totalMemoryBytes)
        let subtitle = candidateSubtitle(candidate)
        return HStack(spacing: SaumSpace.md) {
            Button { state.toggleMemoryReclaimSelection(pid: candidate.pid) } label: {
                HStack(spacing: SaumSpace.sm) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.readableSecondary)
                        .frame(width: 24, height: 28)
                    ProcessIconView(executablePath: candidate.executablePath, size: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                        Text(candidate.displayName)
                            .font(.callout.weight(.semibold))
                        if !subtitle.isEmpty {
                            Text(verbatim: subtitle)
                                .readableSecondaryNumericText(font: .caption)
                        }
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(footprint)
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .fixedSize()
                }
                .padding(.vertical, SaumSpace.xs)
                .padding(.trailing, SaumSpace.sm)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(InstrumentControlFocus())
            .disabled(isBusy || isQuitting)
            .accessibilityLabel(state.f("memory.reclaim.select_fmt", candidate.displayName))
            .accessibilityValue([processLabel, footprint, subtitle].filter { !$0.isEmpty }.joined(separator: " · "))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .help(state.f("memory.reclaim.select_fmt", identity) + (subtitle.isEmpty ? "" : "\n" + subtitle))
            if isQuitting {
                Text(state.t("processes.quitting")).readableSecondaryText().fixedSize()
            } else {
                Button(state.t("memory.reclaim.quit")) {
                    pendingQuit = state.prepareMemoryQuitTargets(for: [candidate])
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .modifier(InstrumentControlFocus())
                .disabled(isBusy)
                .fixedSize()
                .accessibilityValue(identity)
                .help(state.f("memory.reclaim.confirm.single_title_fmt", identity))
            }
        }
        .padding(.vertical, SaumSpace.xxs)
        .padding(.horizontal, SaumSpace.sm)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .fill(Color.accentColor.opacity(contrast == .increased ? 0.16 : 0.09))
            }
        }
        .interactiveRow(cornerRadius: SaumRadius.row)
    }

    private func candidateSubtitle(_ candidate: MemoryReclaimCandidate) -> String {
        let parts: [String?] = [
            candidate.isGUIApp ? nil : state.t("memory.reclaim.background"),
            candidate.processCount > 1 ? state.f("memory.reclaim.process_count_fmt", candidate.processCount) : nil,
            candidate.contextDetail
        ]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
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

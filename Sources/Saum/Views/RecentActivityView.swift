import SwiftUI
import SaumCore

extension Color {
    /// Keep compact telemetry readable over both the card and its hover highlight.
    static func overviewSecondary(_ contrast: ColorSchemeContrast) -> Color {
        contrast == .increased ? .primary : .primary.opacity(0.76)
    }
}

/// Keep small status symbols distinct from their pastel tiles in light appearances.
struct OverviewGlyphInk: ShapeStyle {
    let tint: Color

    func resolve(in environment: EnvironmentValues) -> Color {
        if environment.colorSchemeContrast == .increased { return .primary }
        guard environment.colorScheme == .light else { return tint }
        if #available(macOS 15.0, *) { return tint.mix(with: .black, by: 0.32) }
        return .primary
    }
}

struct OverviewSymbolTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 22
    var radius: CGFloat = SaumRadius.insetRow
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let increased = contrast == .increased
        Image(systemName: symbol)
            .foregroundStyle(OverviewGlyphInk(tint: tint))
            .frame(width: size, height: size)
            .background {
                shape.fill(LinearGradient(
                    colors: [tint.opacity(0.16), tint.opacity(0.07)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                shape.strokeBorder(
                    increased ? Color.primary.opacity(0.36) : tint.opacity(0.16),
                    lineWidth: increased ? SaumStroke.increased : SaumStroke.hairline
                )
            }
            .accessibilityHidden(true)
    }
}

struct RecentActivityView: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast

    private var secondary: Color { .overviewSecondary(contrast) }

    var body: some View {
        SurfaceCard(padding: SaumSpace.list) {
            DisclosureGroup(isExpanded: Bindable(state).activityExpanded) {
                if state.activityExpanded {
                    // Refresh on the existing visible chart cadence. The buffer itself is observation-ignored.
                    let _ = state.cpuHistory.last
                    let now = Date()
                    let episodes = state.recentActivity.episodes(at: now)
                    VStack(alignment: .leading, spacing: SaumSpace.md) {
                        if episodes.isEmpty {
                            Text(state.t("activity.empty"))
                                .foregroundStyle(secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(episodes) { episode in
                            Divider()
                            VStack(alignment: .leading, spacing: SaumSpace.sm) {
                                summary(episode, at: now)
                            }
                        }
                        Text(state.t("activity.storage"))
                            .font(.caption)
                            .foregroundStyle(secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: SaumSpace.sm) {
                            Spacer(minLength: 0)
                            Button(action: copyRedactedSummary) {
                                Label(state.t("activity.copy_redacted"), systemImage: "doc.on.doc")
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .saumGlassButton(prominent: true)
                            .insetCapsuleFocus()
                            .frame(maxWidth: 220)
                            .help(state.t("activity.copy_redacted"))
                        }
                    }
                    .font(.callout)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, SaumSpace.sm)
                }
            } label: {
                HStack(spacing: SaumSpace.md) {
                    OverviewSymbolTile(symbol: "clock.arrow.circlepath", tint: .accentColor)
                        .font(.callout.weight(.medium))
                    Text(state.t("activity.title"))
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, SaumSpace.xs)
        }
        .animation(reduced ? nil : SaumMotion.smooth, value: state.activityExpanded)
    }

    @ViewBuilder
    private func summary(_ episode: RecentActivity.Episode, at now: Date) -> some View {
        let timing = HStack(alignment: .firstTextBaseline, spacing: SaumSpace.sm) {
            Text(episode.start, format: .dateTime.hour().minute().second())
                .font(.callout.weight(.semibold))
                .fontDesign(.rounded)
            Text(SaumFormat.duration(episode.end.timeIntervalSince(episode.start), language: state.language))
                .font(.subheadline)
                .foregroundStyle(secondary)
        }
        let status = episodeStatus(episode, at: now)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                timing.fixedSize()
                Spacer(minLength: SaumSpace.md)
                status.fixedSize()
            }
            VStack(alignment: .leading, spacing: SaumSpace.xs) {
                timing
                status
            }
        }
        .accessibilityElement(children: .combine)

        SettingsPreviewFlowLayout(horizontalSpacing: SaumSpace.md, verticalSpacing: SaumSpace.xs) {
            Text(state.f("activity.peak", episode.peak.cpu))
                .fontWeight(.medium)
            if let w = episode.maxPower, w.isFinite { Text(state.f("activity.watts", w)).foregroundStyle(secondary) }
            if let t = episode.maxTemp, t.isFinite {
                Text(PopoverTemperatureFormatter.format(t)).foregroundStyle(secondary)
            }
            if episode.memoryPressure {
                HStack(spacing: SaumSpace.xs) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(OverviewGlyphInk(tint: SaumPalette.warning))
                    Text(state.t("overview.memory"))
                }
            }
            if episode.diskBurst {
                HStack(spacing: SaumSpace.xs) {
                    Image(systemName: "internaldrive.fill")
                        .foregroundStyle(OverviewGlyphInk(tint: SaumPalette.warning))
                    Text(state.f(
                        "activity.disk_burst_fmt",
                        SaumFormat.rate(episode.maxDiskReadBytesPerSec ?? 0),
                        SaumFormat.rate(episode.maxDiskWriteBytesPerSec ?? 0)
                    ))
                }
            }
            if episode.networkBurst {
                HStack(spacing: SaumSpace.xs) {
                    Image(systemName: "network")
                        .foregroundStyle(OverviewGlyphInk(tint: SaumPalette.warning))
                    Text(state.f(
                        "activity.network_burst_fmt",
                        SaumFormat.rate(episode.maxNetRxBytesPerSec ?? 0),
                        SaumFormat.rate(episode.maxNetTxBytesPerSec ?? 0)
                    ))
                }
            }
        }
        .accessibilityElement(children: .combine)
        if let at = episode.peak.processDate, !episode.peak.leaders.isEmpty {
            VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: SaumSpace.sm) {
                    Text(state.t("activity.ranking"))
                    Spacer(minLength: 0)
                    Text(at, format: .dateTime.hour().minute().second())
                        .fixedSize()
                }
                .font(.caption)
                .foregroundStyle(secondary)
                .accessibilityElement(children: .combine)
                ForEach(episode.peak.leaders) { item in
                    processRow(item)
                }
            }
            .padding(.top, SaumSpace.xxs)
        }
    }

    private func episodeStatus(_ episode: RecentActivity.Episode, at now: Date) -> some View {
        let status: (key: String, symbol: String, tint: Color)
        if episode.recovered {
            status = ("activity.recovered", "checkmark.circle.fill", SaumPalette.normal)
        } else if now.timeIntervalSince(episode.end) > 15 {
            status = ("activity.gap", "pause.circle", secondary)
        } else {
            status = ("activity.active", "waveform.path.ecg", SaumPalette.warning)
        }
        return HStack(spacing: SaumSpace.xs) {
            Image(systemName: status.symbol)
                .foregroundStyle(OverviewGlyphInk(tint: status.tint))
                .accessibilityHidden(true)
            Text(state.t(status.key))
        }
        .font(.subheadline.weight(.medium))
    }

    @ViewBuilder
    private func processRow(_ item: RecentActivity.Leader) -> some View {
        let live = state.topProcesses.contains(where: item.matches)
        let name = item.name.isEmpty ? state.f("processes.pid_label_fmt", SaumFormat.pid(item.id)) : item.name
        let row = HStack(spacing: SaumSpace.sm) {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Text(item.cpu / 100, format: .percent.precision(.fractionLength(1)))
                .font(.callout.weight(.medium))
                .fontDesign(.rounded)
                .monospacedDigit()
                .fixedSize()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(secondary)
                .opacity(live ? 1 : 0)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 24)
        .padding(.horizontal, SaumSpace.sm)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)

        if live {
            Button {
                guard state.topProcesses.contains(where: item.matches) else { return }
                state.inspectProcessTree(pid: item.id)
            } label: {
                row
            }
            .buttonStyle(.plain)
            .modifier(OverviewButtonFocus(radius: SaumRadius.insetRow))
            .help(state.f("processes.a11y.inspect_detail_fmt", name))
        } else {
            row.foregroundStyle(secondary)
                .accessibilityHint(Text(state.t("overview.process_unavailable")))
                .help(state.t("overview.process_unavailable"))
        }
    }

    private func copyRedactedSummary() {
        let copied = InstrumentClipboard.write(state.redactedDiagnosticSnapshot())
        state.setActionFeedback(
            state.t(copied ? "activity.copy_success" : "activity.copy_failed"),
            isError: !copied
        )
    }
}

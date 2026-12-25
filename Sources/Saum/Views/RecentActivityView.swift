import SwiftUI
import SaumCore

struct RecentActivityView: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast

    private var secondary: Color { contrast == .increased ? .primary : .readableSecondary }

    var body: some View {
        SurfaceCard(padding: SaumSpace.list) {
            DisclosureGroup(isExpanded: Bindable(state).activityExpanded) {
                if state.activityExpanded {
                    // Refresh on the existing visible chart cadence. The buffer itself is observation-ignored.
                    let _ = state.cpuHistory.last
                    let now = Date()
                    let episodes = state.recentActivity.episodes(at: now)
                    VStack(alignment: .leading, spacing: 8) {
                        if episodes.isEmpty {
                            Text(state.t("activity.empty"))
                                .foregroundStyle(secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(episodes) { episode in
                            Divider()
                            summary(episode, at: now)
                        }
                        Text(state.t("activity.storage"))
                            .font(.caption)
                            .foregroundStyle(secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                }
            } label: {
                Label(state.t("activity.title"), systemImage: "clock.arrow.circlepath")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
            }
            .padding(.horizontal, SaumSpace.xs)
        }
        .animation(reduced ? nil : SaumMotion.smooth, value: state.activityExpanded)
    }

    @ViewBuilder
    private func summary(_ episode: RecentActivity.Episode, at now: Date) -> some View {
        let timing = HStack(spacing: 6) {
            Text(episode.start, format: .dateTime.hour().minute().second()).fontWeight(.medium)
            Text(SaumFormat.duration(episode.end.timeIntervalSince(episode.start), language: state.language))
                .foregroundStyle(secondary)
        }
        let status = episodeStatus(episode, at: now)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                timing.fixedSize()
                Spacer(minLength: 8)
                status.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                timing
                status
            }
        }
        .accessibilityElement(children: .combine)

        SettingsPreviewFlowLayout(horizontalSpacing: 10, verticalSpacing: 4) {
            Text(state.f("activity.peak", episode.peak.cpu))
            if let w = episode.maxPower, w.isFinite { Text(state.f("activity.watts", w)) }
            if let t = episode.maxTemp, t.isFinite { Text(state.f("activity.temp", t)) }
            if episode.memoryPressure {
                Label {
                    Text(state.t("overview.memory"))
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(contrast == .increased ? Color.primary : SaumPalette.warning)
                }
            }
        }
        .accessibilityElement(children: .combine)
        if let at = episode.peak.processDate, !episode.peak.leaders.isEmpty {
            HStack {
                Text(state.t("activity.ranking"))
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
    }

    @ViewBuilder
    private func episodeStatus(_ episode: RecentActivity.Episode, at now: Date) -> some View {
        if episode.recovered {
            Label {
                Text(state.t("activity.recovered"))
            } icon: {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(contrast == .increased ? Color.primary : SaumPalette.normal)
            }
        } else {
            Text(state.t(now.timeIntervalSince(episode.end) > 15 ? "activity.gap" : "activity.active"))
                .foregroundStyle(secondary)
        }
    }

    @ViewBuilder
    private func processRow(_ item: RecentActivity.Leader) -> some View {
        let live = state.topProcesses.contains(where: item.matches)
        let name = item.name.isEmpty ? state.f("processes.pid_label_fmt", SaumFormat.pid(item.id)) : item.name
        let row = HStack(spacing: 8) {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Text(item.cpu / 100, format: .percent.precision(.fractionLength(1)))
                .monospacedDigit()
                .fixedSize()
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(secondary)
                .opacity(live ? 1 : 0)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 20)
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
            .help(state.f("processes.a11y.inspect_detail_fmt", name))
        } else {
            row.foregroundStyle(secondary)
                .accessibilityHint(Text(state.t("overview.process_unavailable")))
                .help(state.t("overview.process_unavailable"))
        }
    }
}

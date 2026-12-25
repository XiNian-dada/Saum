import SwiftUI
import SaumCore

struct RecentActivityView: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        SurfaceCard(padding: SaumSpace.list) {
            DisclosureGroup(isExpanded: Bindable(state).activityExpanded) {
                if state.activityExpanded {
                    // Refresh on the existing visible chart cadence. The buffer itself is observation-ignored.
                    let _ = state.cpuHistory.last
                    let episodes = state.recentActivity.episodes(at: .now)
                    VStack(alignment: .leading, spacing: 8) {
                        if episodes.isEmpty {
                            Text(state.t("activity.empty")).foregroundStyle(.secondary)
                        }
                        ForEach(episodes) { episode in
                            Divider()
                            summary(episode)
                        }
                        Text(state.t("activity.storage"))
                            .foregroundStyle(.secondary).font(.caption)
                    }
                    .font(.callout)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                }
            } label: {
                Label(state.t("activity.title"), systemImage: "clock.arrow.circlepath")
                    .font(.callout.weight(.medium))
            }
            .padding(.horizontal, SaumSpace.xs)
        }
        .animation(reduced ? nil : SaumMotion.smooth, value: state.activityExpanded)
    }

    @ViewBuilder
    private func summary(_ episode: RecentActivity.Episode) -> some View {
        HStack {
            Text(episode.start, format: .dateTime.hour().minute().second()).fontWeight(.medium)
            Text(SaumFormat.duration(episode.end.timeIntervalSince(episode.start), language: state.language))
                .foregroundStyle(.secondary)
            Spacer()
            if episode.recovered {
                Label(state.t("activity.recovered"), systemImage: "checkmark.circle").foregroundStyle(SaumPalette.normal)
            } else {
                Text(state.t(Date().timeIntervalSince(episode.end) > 15 ? "activity.gap" : "activity.active"))
                    .foregroundStyle(.secondary)
            }
        }
        HStack(spacing: 10) {
            Text(state.f("activity.peak", episode.peak.cpu))
            if let w = episode.maxPower { Text(state.f("activity.watts", w)) }
            if let t = episode.maxTemp { Text(state.f("activity.temp", t)) }
            if episode.memoryPressure {
                Label(state.t("overview.memory"), systemImage: "exclamationmark.triangle").foregroundStyle(SaumPalette.warning)
            }
        }
        if let at = episode.peak.processDate, !episode.peak.leaders.isEmpty {
            HStack {
                Text(state.t("activity.ranking"))
                Text(at, format: .dateTime.hour().minute().second())
            }.font(.caption).foregroundStyle(.secondary)
            ForEach(episode.peak.leaders) { item in
                let live = state.topProcesses.contains(where: item.matches)
                Button {
                    guard state.topProcesses.contains(where: item.matches) else { return }
                    state.inspectProcessTree(pid: item.id)
                } label: {
                    HStack {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(item.cpu, format: .number.precision(.fractionLength(1))) + Text(verbatim: "%")
                        Image(systemName: "chevron.right").font(.caption2).opacity(live ? 1 : 0)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!live)
            }
        }
    }
}

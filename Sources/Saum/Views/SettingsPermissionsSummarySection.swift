import SwiftUI
import SaumCore

/// Aggregated, read-only privacy & permissions overview in General settings.
/// Prompts are triggered only when the user explicitly clicks an authorize button.
struct SettingsPermissionsSummarySection: View {
    @Bindable var state: AppState
    @Binding var isExpanded: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private struct Item: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let reason: String
        let granted: Bool
        let needed: Bool
        let denied: Bool
        let actionTitle: String
        let action: () -> Void
    }

    private var items: [Item] {
        let notchOn = state.prefs.notchIslandEnabled
        let axNeeded = state.prefs.menuBarShelfMode != .off
            || (notchOn && state.prefs.notchNotificationMode == .accessibilityBanner)
        let screenNeeded = state.prefs.menuBarShelfMode == .bartenderBar
        let calendarNeeded = notchOn && state.prefs.notchShowCalendar
        let locationNeeded = notchOn && state.prefs.notchShowWeatherGreeting && state.prefs.weatherLocationMode == .automatic
        let fdaNeeded = notchOn && state.prefs.notchNotificationMode == .notificationDatabase

        let calendarGranted = state.calendarAccessStatus == .authorized
        let calendarDenied = state.calendarAccessStatus == .denied
        let locationGranted = state.weatherLocationAccessStatus == .authorized
        let locationDenied = state.weatherLocationAccessStatus == .denied
        let fdaGranted = state.hasDetailedFocusAccess || state.hasNotchNotificationDBAccess

        return [
            Item(
                id: "accessibility",
                symbol: "accessibility",
                title: state.t("settings.permissions.accessibility.title"),
                reason: state.t("settings.permissions.accessibility.reason"),
                granted: state.hasAccessibilityPermission,
                needed: axNeeded,
                denied: false,
                actionTitle: state.t("settings.shelf.perm.authorize"),
                action: { state.onRequestAccessibilityPermission?() }
            ),
            Item(
                id: "screen",
                symbol: "rectangle.dashed.badge.record",
                title: state.t("settings.permissions.screen_recording.title"),
                reason: state.t("settings.permissions.screen_recording.reason"),
                granted: state.hasScreenRecordingPermission,
                needed: screenNeeded,
                denied: false,
                actionTitle: state.t("settings.shelf.perm.authorize"),
                action: { state.onRequestScreenRecordingPermission?() }
            ),
            Item(
                id: "calendar",
                symbol: "calendar",
                title: state.t("settings.notch.perm.calendar"),
                reason: state.t("settings.permissions.calendar.reason"),
                granted: calendarGranted,
                needed: calendarNeeded,
                denied: calendarDenied,
                actionTitle: state.t(calendarDenied ? "settings.shelf.perm.authorize" : "onboarding.permissions.calendar.connect"),
                action: { state.onRequestCalendarAccess?() }
            ),
            Item(
                id: "location",
                symbol: "location.fill",
                title: state.t("settings.notch.weather.perm.title"),
                reason: state.t("settings.permissions.location.reason"),
                granted: locationGranted,
                needed: locationNeeded,
                denied: locationDenied,
                actionTitle: state.t(locationDenied ? "settings.shelf.perm.authorize" : "onboarding.permissions.location.use"),
                action: { state.onRequestWeatherLocationAccess?() }
            ),
            Item(
                id: "fda",
                symbol: "externaldrive.badge.checkmark",
                title: state.t("settings.permissions.fda.title"),
                reason: state.t("settings.permissions.fda.reason"),
                granted: fdaGranted,
                needed: fdaNeeded,
                denied: false,
                actionTitle: state.t("settings.shelf.perm.authorize"),
                action: { SystemActions.openFullDiskAccessSettings() }
            )
        ]
    }

    var body: some View {
        let rows = items
        let grantedCount = rows.filter(\.granted).count
        let neededCount = rows.filter { $0.needed && !$0.granted }.count

        Section {
            DisclosureGroup(
                isExpanded: reduceMotion ? $isExpanded : $isExpanded.animation(SaumMotion.smooth)
            ) {
                ForEach(rows) { item in
                    permissionRow(item)
                }
            } label: {
                HStack(spacing: SaumSpace.sm) {
                    Image(systemName: neededCount > 0 ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(OverviewGlyphInk(tint: neededCount > 0 ? SaumPalette.warning : SaumPalette.normal))
                        .accessibilityHidden(true)

                    Text(
                        neededCount > 0
                            ? state.f("settings.permissions.summary_needed_fmt", neededCount)
                            : state.t("settings.permissions.summary_ready")
                    )
                        .foregroundStyle(.primary)

                    Spacer(minLength: SaumSpace.xs)

                    Text(state.f("settings.permissions.summary_granted_fmt", grantedCount, rows.count))
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(neededCount > 0 ? (contrast == .increased ? Color.primary : SaumPalette.warning) : Color.secondary)
                }
                .contentShape(Rectangle())
            }
            .settingsAnchor("settings.section.permissions")
        } header: {
            HStack {
                Text(state.t("settings.section.permissions"))
                Spacer()
                Button(state.t("settings.notch.refresh_status")) {
                    state.onRefreshOverflowPermissions?()
                    state.onRefreshNotchStatus?()
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .textCase(nil)
                .help(state.t("settings.notch.refresh_status.help"))
            }
        } footer: {
            Text(state.t("settings.permissions.footer"))
        }
    }

    private func permissionRow(_ item: Item) -> some View {
        LabeledContent {
            if item.granted {
                Label {
                    Text(state.t("settings.shelf.perm.granted"))
                        .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(SaumPalette.normal)
                }
                .font(.subheadline.weight(.medium))
                .fixedSize()
            } else {
                Button(item.actionTitle, action: item.action)
                    .controlSize(.small)
                    .disabled(state.suppressPreferencesPersistence)
                    .fixedSize()
            }
        } label: {
            HStack(alignment: .top, spacing: SaumSpace.md) {
                Image(systemName: item.symbol)
                    .font(.callout)
                    .foregroundStyle(item.granted ? SaumPalette.normal : (item.needed || item.denied ? SaumPalette.warning : Color.secondary))
                    .frame(width: 18, alignment: .center)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: SaumSpace.sm) {
                        Text(item.title)
                        if !item.granted {
                            Text(statusBadge(for: item))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(
                                    (item.needed || item.denied)
                                        ? (contrast == .increased ? Color.primary : SaumPalette.warning)
                                        : Color.secondary
                                )
                        }
                    }
                    Text(item.reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func statusBadge(for item: Item) -> String {
        if item.denied { return state.t("settings.permissions.status.denied") }
        if item.needed { return state.t("settings.permissions.status.needed") }
        return state.t("settings.permissions.status.optional")
    }
}

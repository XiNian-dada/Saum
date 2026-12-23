import AppKit
import SwiftUI
import SaumCore

/// Architecture: Formats a calendar event into a compact schedule peek anchored to the island surface.
/// Geometry invariant: Hardware-notch wings reserve earRadius plus the notch width before event details render.
/// Lifecycle invariant: Dismiss and join actions route through NotchIslandActions without retaining event work.
/// Troubleshooting: Compare countdown mode, displayLocation, and available wing width before changing badges.

extension NotchIslandSurfaceView {
    func subNotchSchedulePeek(_ event: CalendarEventSummary) -> some View {
        let now = model.clockTick
        let color = Color(red: event.colorRed, green: event.colorGreen, blue: event.colorBlue)
        let secondsUntilStart = event.startDate.timeIntervalSince(now)
        let remainingSeconds = max(0, Int(ceil(secondsUntilStart)))
        let isFinalCountdown = !event.isAllDay && secondsUntilStart > 0 && secondsUntilStart <= NotchSchedulePlanner.defaultContinuousCountdownSeconds
        let mins = max(0, event.minutesUntilStart(at: now))
        let displayLoc = event.displayLocation
        let startStr = Self.cachedTimeFormatter.string(from: event.startDate)
        let timeRange = "\(startStr)–\(Self.cachedTimeFormatter.string(from: event.endDate))"

        let compactSubtitle: String = {
            if event.isAllDay {
                return "\(appState.t("notch.calendar.all_day")) · \(appState.t("notch.calendar.alarm_badge"))"
            }
            if let loc = displayLoc {
                return "\(startStr) · \(loc)"
            }
            if event.isInProgress(at: now) {
                return "\(timeRange) · \(appState.t("notch.calendar.in_progress"))"
            }
            if isFinalCountdown || mins <= 1 {
                return "\(timeRange) · \(appState.t("notch.calendar.starting_now"))"
            }
            let lead = SaumFormat.remainingMinutes(secondsUntilStart, language: appState.language)
            return "\(timeRange) · \(appState.f("notch.calendar.starts_in_duration_fmt", lead))"
        }()

        let topBarHeight: CGFloat = model.hasHardwareNotch ? max(model.notchHeight, 32) : 0
        return VStack(spacing: 0) {
            if model.hasHardwareNotch {
                // Utilize the flanking hardware-notch ears quietly: status glyph on left, polite dismiss on right.
                HStack(spacing: 0) {
                    NotchBellGlyph(
                        symbolName: isFinalCountdown ? "timer" : "bell.badge.fill",
                        color: color.opacity(0.92),
                        triggerID: event.id,
                        shouldSwing: !isFinalCountdown
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, earRadius + 15)

                    Spacer()
                        .frame(width: model.notchWidth)

                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        NotchCircleIconButton(
                            systemName: "xmark",
                            fontSize: 10,
                            fontWeight: .semibold,
                            helpText: appState.t("notch.action.collapse"),
                            action: actions.handler(.dismissSchedulePeek)
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, earRadius + 15)
                }
                .frame(height: topBarHeight)
            }

            HStack(spacing: 9) {
                NotchScheduleAccentBar(color: color)

                if !model.hasHardwareNotch {
                    NotchCircleIconButton(
                        systemName: "xmark",
                        fontSize: 10,
                        fontWeight: .semibold,
                        helpText: appState.t("notch.action.collapse"),
                        action: actions.handler(.dismissSchedulePeek)
                    )
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title)
                        .font(NotchType.calloutTitle(for: appState.language))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    HStack(spacing: 4) {
                        if displayLoc != nil && !event.isAllDay {
                            Image(systemName: "mappin")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.62))
                        }
                        Text(compactSubtitle)
                            .font(NotchType.caption)
                            .foregroundStyle(.white.opacity(0.62))
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    if isFinalCountdown {
                        Text(String(format: "%d:%02d", remainingSeconds / 60, remainingSeconds % 60))
                            .font(NotchType.headline.monospacedDigit())
                            .foregroundStyle(remainingSeconds <= 60 ? SaumPalette.warning : NotchInk.secondary)
                            .contentTransition(.numericText(value: Double(remainingSeconds)))
                            .lineLimit(1)
                    }

                    if let url = event.meetingURL {
                        Button(appState.t("notch.calendar.join")) {
                            SystemActions.openURLString(url)
                            actions.send(.dismissSchedulePeek)
                        }
                        .font(NotchType.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            ZStack {
                                Capsule().fill(Color.accentColor.opacity(0.92))
                                HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16)
                            }
                        )
                        .clipShape(Capsule())
                        .buttonStyle(NotchTactileButtonStyle())
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                SystemActions.openCalendarApp()
                actions.send(.dismissSchedulePeek)
            }
            .padding(.top, model.hasHardwareNotch ? 2 : 10)
            .padding(.horizontal, earRadius + 15)
            .padding(.bottom, 11)
        }
    }

}

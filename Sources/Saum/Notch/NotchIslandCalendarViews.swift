import AppKit
import SwiftUI
import SaumCore

/// Lift only dark calendar colors. Mixing in linear sRGB makes the luminance floor exact.
struct NotchCalendarAccent {
    let tint: Color
    let joinFill: Color
    let usesDarkInk: Bool

    init(_ event: CalendarEventSummary) {
        func linearChannel(_ value: Double) -> Double {
            let component = value.isFinite ? min(1, max(0, value)) : 0
            return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let red = linearChannel(event.colorRed)
        let green = linearChannel(event.colorGreen)
        let blue = linearChannel(event.colorBlue)
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue

        func lifted(to floor: Double) -> Color {
            let lift = luminance < floor ? (floor - luminance) / (1 - luminance) : 0
            return Color(
                .sRGBLinear,
                red: red + (1 - red) * lift,
                green: green + (1 - green) * lift,
                blue: blue + (1 - blue) * lift
            )
        }

        tint = lifted(to: 0.28)
        // The opaque Join fill can stay darker. Black and white ink cross over near 0.179.
        let fillFloor = 0.135
        joinFill = lifted(to: fillFloor)
        usesDarkInk = max(fillFloor, luminance) >= 0.179
    }
}

/// Architecture: Formats a calendar event into a compact schedule peek anchored to the island surface.
/// Geometry invariant: Hardware-notch wings reserve earRadius plus the notch width before event details render.
/// Lifecycle invariant: Dismiss and join actions route through NotchIslandActions without retaining event work.
/// Troubleshooting: Compare countdown mode, displayLocation, and available wing width before changing badges.

extension NotchIslandSurfaceView {
    func calendarJoinButton(url: String, accent: NotchCalendarAccent, dismiss: NotchSurfaceAction) -> some View {
        Button {
            SystemActions.openURLString(url)
            actions.send(dismiss)
        } label: {
            Text(appState.t("notch.calendar.join"))
                .font(NotchType.captionSemibold)
                .foregroundStyle(accent.usesDarkInk ? Color.black : Color.white)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: accent.usesDarkInk ? .white : .black, hoverAlpha: 0.08))
                .notchGlassInset(in: Capsule(), fill: accent.joinFill)
                .clipShape(Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(NotchTactileButtonStyle())
        .notchInsetFocus(in: Capsule())
    }

    func subNotchSchedulePeek(_ event: CalendarEventSummary) -> some View {
        let now = model.clockTick
        let accent = NotchCalendarAccent(event)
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
                        color: accent.tint,
                        triggerID: event.id,
                        shouldSwing: !reduceMotion && !isFinalCountdown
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
                        .notchInsetFocus(in: Circle())
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, earRadius + 15)
                }
                .frame(height: topBarHeight)
            }

            HStack(spacing: 9) {
                NotchScheduleAccentBar(color: accent.tint)

                if !model.hasHardwareNotch {
                    NotchCircleIconButton(
                        systemName: "xmark",
                        fontSize: 10,
                        fontWeight: .semibold,
                        helpText: appState.t("notch.action.collapse"),
                        action: actions.handler(.dismissSchedulePeek)
                    )
                    .notchInsetFocus(in: Circle())
                }

                Button {
                    SystemActions.openCalendarApp()
                    actions.send(.dismissSchedulePeek)
                } label: {
                    HStack(spacing: 9) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.title)
                                .font(NotchType.calloutTitle(for: appState.language))
                                .foregroundStyle(NotchInk.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            HStack(spacing: 4) {
                                if displayLoc != nil && !event.isAllDay {
                                    Image(systemName: "mappin")
                                        .font(NotchType.micro)
                                        .foregroundStyle(NotchInk.tertiary)
                                }
                                Text(compactSubtitle)
                                    .font(NotchType.caption)
                                    .foregroundStyle(NotchInk.tertiary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }

                        Spacer(minLength: 4)

                        if isFinalCountdown {
                            Text(String(format: "%d:%02d", remainingSeconds / 60, remainingSeconds % 60))
                                .font(NotchType.headline.monospacedDigit())
                                .foregroundStyle(remainingSeconds <= 60 ? SaumPalette.warning : NotchInk.secondary)
                                .contentTransition(reduceMotion ? .identity : .numericText(value: Double(remainingSeconds)))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.98))
                .notchInsetFocus(in: RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))

                if let url = event.meetingURL {
                    calendarJoinButton(url: url, accent: accent, dismiss: .dismissSchedulePeek)
                }
            }
            .padding(.top, model.hasHardwareNotch ? 2 : 10)
            .padding(.horizontal, earRadius + 15)
            .padding(.bottom, 11)
        }
    }

}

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

        let badgeText: String = {
            if event.isAllDay {
                return appState.t("notch.calendar.alarm_badge")
            }
            if isFinalCountdown {
                let m = remainingSeconds / 60
                let s = remainingSeconds % 60
                return String(format: "%d:%02d", m, s)
            }
            if event.isInProgress(at: now) || mins <= 1 {
                return appState.t("notch.calendar.now_short")
            }
            return SaumFormat.compactCountdown(minutes: mins, language: appState.language)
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
                            Image(systemName: "mappin.and.ellipse")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(color.opacity(0.85))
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
                        scheduleBadgeLabel(badgeText, color: color, size: 12, weight: .bold)
                            .appleNumericRoll(value: Double(remainingSeconds))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(color.opacity(0.20))
                            .overlay(
                                Capsule()
                                    .strokeBorder(color.opacity(0.38), lineWidth: 0.5)
                            )
                            .clipShape(Capsule())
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
                    } else if !isFinalCountdown {
                        scheduleBadgeLabel(badgeText, color: color, size: 11, weight: .semibold)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(color.opacity(0.18))
                            .clipShape(Capsule())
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

    private func scheduleBadgeLabel(_ text: String, color: Color, size: CGFloat, weight: Font.Weight) -> some View {
        Text(verbatim: text)
            .font(.system(size: size, weight: weight, design: .rounded))
            .foregroundStyle(color)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
    }
}

import AppKit
import SwiftUI
import SaumCore

/// Expanded agenda preserves day-offset identity so the selected pill and event list transition without reflow jumps.
/// Troubleshooting: calendar authorization remains user-driven. Unavailable events resolve to the planner's empty-day range.
extension NotchIslandSurfaceView {
    @ViewBuilder
    var calendarCard: some View {
        let now = model.clockTick
        let agenda = model.currentDayAgenda
        let dayRange = NotchSchedulePlanner.defaultDayOffsetRange
        let cardShape = RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)

        VStack(alignment: .leading, spacing: 7) {
            if model.calendarAccess != .authorized {
                HStack(spacing: 8) {
                    Image(systemName: "calendar")
                        .font(NotchType.body)
                        .foregroundStyle(NotchInk.tertiary)
                    Text(appState.t(model.calendarAccess == .denied ? "notch.calendar.denied_hint" : "notch.calendar.connect_hint"))
                        .font(NotchType.callout)
                        .foregroundStyle(NotchInk.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        actions.send(.requestCalendarAccess)
                    } label: {
                        Text(appState.t(model.calendarAccess == .denied ? "notch.calendar.open_settings" : "notch.calendar.connect"))
                            .font(NotchType.captionSemibold)
                            .foregroundStyle(.black)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(height: 22)
                            .background(NotchInk.primary, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .notchInsetFocus(in: Capsule())
                }
                .frame(height: 26)
            } else {
                // Sleek 7-day Switcher Header (Arrows + Relative Day Label | 7 Interactive Day Pips with Event Dots)
                HStack(spacing: 6) {
                    HStack(spacing: 1) {
                        dayNavigationButton(direction: -1, dayRange: dayRange)

                        ZStack {
                            Text(dayHeaderTitle(for: agenda))
                                .font(NotchType.calloutTitle(for: appState.language))
                                .monospacedDigit()
                                .foregroundStyle(NotchInk.primary)
                                .lineLimit(1)
                                .fixedSize()
                                .id(agenda.dayOffset)
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .asymmetric(
                                            insertion: .opacity
                                                .combined(with: .offset(x: model.daySlideDirection >= 0 ? 8 : -8))
                                                .animation(SaumMotion.Notch.content.delay(0.03)),
                                            removal: .opacity
                                                .combined(with: .offset(x: model.daySlideDirection >= 0 ? -8 : 8))
                                                .animation(SaumMotion.Notch.exit)
                                        )
                                )
                        }
                        .frame(minWidth: 92, alignment: .center)

                        dayNavigationButton(direction: 1, dayRange: dayRange)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 2) {
                        ForEach(resolvedSevenDayAgendas) { item in
                            let isSelected = (item.dayOffset == model.selectedDayOffset)
                            let isToday = (item.dayOffset == 0)
                            let dayNum = Calendar.current.component(.day, from: item.date)
                            Button {
                                actions.send(.selectDayOffset(item.dayOffset))
                            } label: {
                                VStack(spacing: 2) {
                                    Text(verbatim: "\(dayNum)")
                                        .font(NotchType.micro)
                                        .monospacedDigit()
                                        .foregroundStyle(
                                            isSelected
                                                ? Color.black
                                                : (isToday ? SaumPalette.critical : (item.isEmpty ? NotchInk.tertiary : NotchInk.secondary))
                                        )
                                    Circle()
                                        .fill(
                                            item.isEmpty
                                                ? Color.clear
                                                : (isSelected ? Color.black.opacity(0.65) : (isToday ? SaumPalette.critical : NotchInk.tertiary))
                                        )
                                        .frame(width: 3, height: 3)
                                }
                                .frame(width: 24, height: 22)
                                .background {
                                    ZStack {
                                        if isToday && !isSelected {
                                            RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
                                                .fill(NotchSurface.tileFill)
                                        }
                                        if !isSelected {
                                            HoverHighlightBackdrop(cornerRadius: SaumRadius.menuItem, hoverColor: .white, hoverAlpha: 0.12)
                                        }
                                        if isSelected {
                                            if reduceMotion {
                                                RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
                                                    .fill(NotchInk.primary)
                                            } else {
                                                RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
                                                    .fill(NotchInk.primary)
                                                    .matchedGeometryEffect(id: "notchDayPill", in: dayPillNamespace)
                                            }
                                        }
                                    }
                                }
                                .frame(width: 25, height: 28)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(NotchTactileButtonStyle())
                            .notchInsetFocus(in: RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
                            .accessibilityLabel(dayHeaderTitle(for: item))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }
                .frame(height: 28)

                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(height: SaumStroke.hairline)

                // Vertically scrollable full-day event list with crisp directional glide transition
                let dir: CGFloat = model.daySlideDirection >= 0 ? 1 : -1
                let dayTransition: AnyTransition = reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .opacity
                            .combined(with: .offset(x: dir * 12))
                            .animation(SaumMotion.Notch.content.delay(0.05)),
                        removal: .opacity
                            .combined(with: .offset(x: -dir * 6))
                            .animation(SaumMotion.Notch.exit)
                    )

                Group {
                    if agenda.isEmpty {
                        Button {
                            SystemActions.openCalendarApp()
                            actions.send(.collapse)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "calendar")
                                    .font(NotchType.callout)
                                    .foregroundStyle(NotchInk.tertiary)
                                Text(appState.t(agenda.dayOffset == 0 ? "notch.calendar.empty" : "notch.calendar.day_empty"))
                                    .font(NotchType.caption)
                                    .foregroundStyle(NotchInk.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.row, hoverColor: .white, hoverAlpha: 0.08))
                            .clipShape(RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
                        }
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.98))
                        .notchInsetFocus(in: RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
                        .frame(height: model.expandedEventListHeight)
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(agenda.primaryEvents) { event in
                                    let isHero = (agenda.dayOffset == 0 && event.id == agenda.primaryEvents.first?.id)
                                    let isPastDay = (agenda.dayOffset < 0)
                                    agendaEventRow(event, now: now, isHero: isHero, isDimmed: isPastDay)
                                    if event.id != agenda.primaryEvents.last?.id {
                                        Rectangle()
                                            .fill(Color.white.opacity(0.08))
                                            .frame(height: SaumStroke.hairline)
                                            .padding(.leading, 16)
                                    }
                                }

                                if !agenda.completedEvents.isEmpty {
                                    HStack(spacing: 6) {
                                        Text(appState.t("notch.calendar.completed_divider"))
                                            .font(NotchType.micro)
                                            .foregroundStyle(NotchInk.tertiary)
                                        Rectangle()
                                            .fill(Color.white.opacity(0.08))
                                            .frame(height: SaumStroke.hairline)
                                    }
                                    .padding(.top, agenda.primaryEvents.isEmpty ? 0 : (agenda.primaryEvents.count == 3 ? 14 : 4))

                                    ForEach(agenda.completedEvents) { event in
                                        agendaEventRow(event, now: now, isHero: false, isDimmed: true)
                                        if event.id != agenda.completedEvents.last?.id {
                                            Rectangle()
                                                .fill(Color.white.opacity(0.06))
                                                .frame(height: SaumStroke.hairline)
                                                .padding(.leading, 16)
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 1)
                            .padding(.trailing, 3)
                        }
                        .frame(height: model.expandedEventListHeight)
                    }
                }
                .id(agenda.dayOffset)
                .transition(dayTransition)
                .clipped()
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(cardShape)
        .notchGlassInset(in: cardShape)
    }

    private func dayNavigationButton(direction: Int, dayRange: ClosedRange<Int>) -> some View {
        let isPrevious = direction < 0
        let isEnabled = isPrevious
            ? model.selectedDayOffset > dayRange.lowerBound
            : model.selectedDayOffset < dayRange.upperBound
        let label = appState.t(isPrevious ? "notch.calendar.prev_day" : "notch.calendar.next_day")
        return Button {
            actions.send(.selectDayOffset(model.selectedDayOffset + direction))
        } label: {
            Image(systemName: isPrevious ? "chevron.left" : "chevron.right")
                .font(NotchType.micro)
                .foregroundStyle(isEnabled ? NotchInk.secondary : NotchInk.quaternary)
                .frame(width: 20, height: 20)
                .background(
                    ZStack {
                        Circle().fill(Color.white.opacity(isEnabled ? 0.08 : 0.03))
                        if isEnabled {
                            HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                        }
                    }
                )
                .clipShape(Circle())
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchTactileButtonStyle())
        .notchInsetFocus(in: Circle())
        .disabled(!isEnabled)
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    func agendaEventRow(_ event: CalendarEventSummary, now: Date, isHero: Bool, isDimmed: Bool) -> some View {
        let accent = NotchCalendarAccent(event)
        let inProgress = !isDimmed && event.isInProgress(at: now)
        let minsUntil = event.minutesUntilStart(at: now)
        let isSoonToday = !isDimmed && !event.isAllDay && !inProgress && minsUntil > 0 && minsUntil <= 90
        let showJoin = !isDimmed && event.meetingURL != nil && event.endDate > now
        let hasTrailingCountdown = !showJoin && (inProgress || isSoonToday)

        HStack(spacing: 9) {
            Button {
                SystemActions.openCalendarApp()
                actions.send(.collapse)
            } label: {
                HStack(spacing: 9) {
                    RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous)
                        .fill(accent.tint.gradient)
                        .opacity(isDimmed ? 0.67 : 1)
                        .frame(width: isHero ? 3.5 : 3.0, height: isHero ? 32 : 26)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title)
                            .font(isHero ? NotchType.headline(for: appState.language) : NotchType.calloutMedium)
                            .foregroundStyle(isDimmed ? NotchInk.tertiary : NotchInk.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(primaryEventSubtitle(event, now: now, omitCountdown: hasTrailingCountdown || isDimmed))
                            .font(NotchType.caption)
                            .foregroundStyle(isDimmed ? NotchInk.tertiary : NotchInk.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.row, hoverColor: .white, hoverAlpha: 0.08))
                .clipShape(RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
            }
            .buttonStyle(NotchTactileButtonStyle(pressScale: 0.98))
            .notchInsetFocus(in: RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))

            if showJoin, let url = event.meetingURL {
                calendarJoinButton(url: url, accent: accent, dismiss: .collapse)
            } else if inProgress {
                let remaining = event.compactRemainingLabel(at: now, language: appState.language)
                ZStack {
                    ScheduleCountdownRing(
                        remainingFraction: event.remainingFraction(at: now),
                        color: accent.tint,
                        size: isHero ? 36 : 32,
                        lineWidth: isHero ? 2.5 : 2.2
                    )
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: remaining).fixedSize()
                        Text(verbatim: event.ringInsideRemainingLabel(at: now, language: appState.language)).fixedSize()
                        Image(systemName: "timer")
                    }
                    .font(NotchType.micro.monospacedDigit())
                    .foregroundStyle(NotchInk.primary)
                    .lineLimit(1)
                    .frame(width: isHero ? 28 : 24)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: remaining))
                .help(remaining)
            } else if isSoonToday {
                let mins = max(1, minsUntil)
                Text(verbatim: SaumFormat.compactCountdown(minutes: mins, language: appState.language))
                    .font(NotchType.captionSemibold)
                    .foregroundStyle(accent.tint)
                    .monospacedDigit()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .notchGlassInset(in: Capsule(), fill: accent.tint.opacity(0.12))
            }
        }
        .padding(.vertical, isHero ? 2 : 1)
    }

    var resolvedSevenDayAgendas: [NotchDayAgenda] {
        if !model.dayAgendas.isEmpty {
            return model.dayAgendas
        }
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: model.clockTick)
        return NotchSchedulePlanner.defaultDayOffsetRange.map { offset in
            let date = cal.date(byAdding: .day, value: offset, to: todayStart) ?? todayStart
            return NotchDayAgenda(dayOffset: offset, date: date, primaryEvents: [], completedEvents: [])
        }
    }

    // MARK: - Formatting Helpers

    static let cachedTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static func makeLocalizedFormatter(locale: String, template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    static let cachedZhShortDateFormatter = makeLocalizedFormatter(locale: "zh-Hans", template: "MMMd EEE")
    static let cachedEnShortDateFormatter = makeLocalizedFormatter(locale: "en", template: "MMMd EEE")
    static let cachedZhWeekdayFormatter = makeLocalizedFormatter(locale: "zh-Hans", template: "EEE")
    static let cachedEnWeekdayFormatter = makeLocalizedFormatter(locale: "en", template: "EEE")

    func dayHeaderTitle(for agenda: NotchDayAgenda) -> String {
        let isZh = AppLanguage.resolveCode(for: appState.language) == "zh-Hans"
        let weekday = (isZh ? Self.cachedZhWeekdayFormatter : Self.cachedEnWeekdayFormatter).string(from: agenda.date)
        switch agenda.dayOffset {
        case -1:
            return "\(appState.t("notch.calendar.day.yesterday")) · \(weekday)"
        case 0:
            return "\(appState.t("notch.calendar.day.today")) · \(weekday)"
        case 1:
            return "\(appState.t("notch.calendar.day.tomorrow")) · \(weekday)"
        default:
            let fmt = isZh ? Self.cachedZhShortDateFormatter : Self.cachedEnShortDateFormatter
            return fmt.string(from: agenda.date)
        }
    }

    var formattedShortDate: String {
        let code = AppLanguage.resolveCode(for: appState.language)
        let formatter = (code == "zh-Hans") ? Self.cachedZhShortDateFormatter : Self.cachedEnShortDateFormatter
        return formatter.string(from: model.clockTick)
    }

    var alertSummaryText: String {
        if appState.criticalAnomalyCount > 0 && appState.warningAnomalyCount > 0 {
            return "\(appState.f("health.critical_short_fmt", appState.criticalAnomalyCount)) · \(appState.f("health.warning_short_fmt", appState.warningAnomalyCount))"
        }
        if appState.criticalAnomalyCount > 0 {
            return appState.f("health.critical_count", appState.criticalAnomalyCount)
        }
        return appState.f("health.warning_count", appState.warningAnomalyCount)
    }

    var shelfActionTitle: String {
        if appState.prefs.menuBarShelfMode == .bartenderBar {
            return appState.t("notch.action.overflow_bar")
        }
        return appState.t(appState.isYieldingMenuBarSpace ? "settings.shelf.restore_now" : "notch.action.yield_bar")
    }

    func primaryEventSubtitle(_ event: CalendarEventSummary, now: Date, omitCountdown: Bool = false) -> String {
        let locSuffix = event.displayLocation.map { " · \($0)" } ?? ""
        if event.isAllDay {
            return appState.t("notch.calendar.all_day") + locSuffix
        }
        let range = "\(Self.cachedTimeFormatter.string(from: event.startDate))–\(Self.cachedTimeFormatter.string(from: event.endDate))"
        if omitCountdown {
            return range + locSuffix
        }
        if event.isInProgress(at: now) {
            let remText = SaumFormat.remainingMinutes(event.remainingSeconds(at: now), language: appState.language)
            return "\(range)\(locSuffix) · \(appState.f("notch.calendar.ends_in_fmt", remText))"
        }
        let mins = event.minutesUntilStart(at: now)
        if mins > 0 && mins <= 90 {
            return "\(range)\(locSuffix) · \(appState.f("notch.calendar.in_minutes_fmt", max(1, mins)))"
        }
        return range + locSuffix
    }
}

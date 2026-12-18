import AppKit
import SwiftUI
import SaumCore

extension NotchIslandSurfaceView {
    @ViewBuilder
    var calendarCard: some View {
        let now = model.clockTick
        let agenda = model.currentDayAgenda
        let dayRange = NotchSchedulePlanner.defaultDayOffsetRange

        VStack(alignment: .leading, spacing: 7) {
            if model.calendarAccess != .authorized {
                HStack(spacing: 8) {
                    Image(systemName: "calendar")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.62))
                    Text(appState.t(model.calendarAccess == .denied ? "notch.calendar.denied_hint" : "notch.calendar.connect_hint"))
                        .font(NotchType.callout)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(appState.t(model.calendarAccess == .denied ? "notch.calendar.open_settings" : "notch.calendar.connect")) {
                        onRequestCalendarAccess()
                    }
                    .font(NotchType.caption.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.92))
                    .clipShape(Capsule())
                    .buttonStyle(NotchTactileButtonStyle())
                }
            } else {
                // Sleek 7-day Switcher Header (Arrows + Relative Day Label | 7 Interactive Day Pips with Event Dots)
                HStack(spacing: 6) {
                    HStack(spacing: 1) {
                        Button {
                            onSelectDayOffset(model.selectedDayOffset - 1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(model.selectedDayOffset > dayRange.lowerBound ? NotchInk.secondary : NotchInk.quaternary)
                                .frame(width: 20, height: 20)
                                .background(
                                    ZStack {
                                        Circle().fill(Color.white.opacity(model.selectedDayOffset > dayRange.lowerBound ? 0.08 : 0.03))
                                        if model.selectedDayOffset > dayRange.lowerBound {
                                            HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                                        }
                                    }
                                )
                                .clipShape(Circle())
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(NotchTactileButtonStyle())
                        .disabled(model.selectedDayOffset <= dayRange.lowerBound)
                        .help(appState.t("notch.calendar.prev_day"))
                        .accessibilityLabel(appState.t("notch.calendar.prev_day"))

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

                        Button {
                            onSelectDayOffset(model.selectedDayOffset + 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(model.selectedDayOffset < dayRange.upperBound ? NotchInk.secondary : NotchInk.quaternary)
                                .frame(width: 20, height: 20)
                                .background(
                                    ZStack {
                                        Circle().fill(Color.white.opacity(model.selectedDayOffset < dayRange.upperBound ? 0.08 : 0.03))
                                        if model.selectedDayOffset < dayRange.upperBound {
                                            HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                                        }
                                    }
                                )
                                .clipShape(Circle())
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(NotchTactileButtonStyle())
                        .disabled(model.selectedDayOffset >= dayRange.upperBound)
                        .help(appState.t("notch.calendar.next_day"))
                        .accessibilityLabel(appState.t("notch.calendar.next_day"))
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 2) {
                        ForEach(resolvedSevenDayAgendas) { item in
                            let isSelected = (item.dayOffset == model.selectedDayOffset)
                            let isToday = (item.dayOffset == 0)
                            let dayNum = Calendar.current.component(.day, from: item.date)
                            Button {
                                onSelectDayOffset(item.dayOffset)
                            } label: {
                                VStack(spacing: 2) {
                                    Text(verbatim: "\(dayNum)")
                                        .font(.system(size: 10, weight: isSelected ? .bold : (isToday ? .semibold : .medium), design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(
                                            isSelected
                                                ? Color.black
                                                : (isToday ? SaumPalette.critical : Color.white.opacity(item.isEmpty ? 0.40 : 0.78))
                                        )
                                    Circle()
                                        .fill(
                                            item.isEmpty
                                                ? Color.clear
                                                : (isSelected ? Color.black.opacity(0.65) : (isToday ? SaumPalette.critical : Color.white.opacity(0.55)))
                                        )
                                        .frame(width: 3, height: 3)
                                }
                                .frame(width: 24, height: 22)
                                .background {
                                    ZStack {
                                        if isToday && !isSelected {
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(Color.white.opacity(0.10))
                                        }
                                        if !isSelected {
                                            HoverHighlightBackdrop(cornerRadius: 7, hoverColor: .white, hoverAlpha: 0.12)
                                        }
                                        if isSelected {
                                            if reduceMotion {
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .fill(Color.white.opacity(0.92))
                                            } else {
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .fill(Color.white.opacity(0.92))
                                                    .matchedGeometryEffect(id: "notchDayPill", in: dayPillNamespace)
                                            }
                                        }
                                    }
                                }
                                .frame(width: 25, height: 28)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(NotchTactileButtonStyle())
                            .accessibilityLabel(dayHeaderTitle(for: item))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }
                .frame(height: 28)

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.5)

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
                            onCollapse()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "calendar")
                                    .font(.system(size: 12))
                                    .foregroundStyle(NotchInk.tertiary)
                                Text(appState.t(agenda.dayOffset == 0 ? "notch.calendar.empty" : "notch.calendar.day_empty"))
                                    .font(NotchType.caption)
                                    .foregroundStyle(NotchInk.secondary.opacity(0.78))
                                Spacer()
                            }
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(HoverHighlightBackdrop(cornerRadius: 8, hoverColor: .white, hoverAlpha: 0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.98))
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(agenda.primaryEvents) { event in
                                    let isHero = (agenda.dayOffset == 0 && event.id == agenda.primaryEvents.first?.id)
                                    let isPastDay = (agenda.dayOffset < 0)
                                    agendaEventRow(event, now: now, isHero: isHero, isDimmed: isPastDay)
                                    if event.id != agenda.primaryEvents.last?.id {
                                        Rectangle()
                                            .fill(Color.white.opacity(0.06))
                                            .frame(height: 0.5)
                                            .padding(.leading, 12)
                                    }
                                }

                                if !agenda.completedEvents.isEmpty {
                                    HStack(spacing: 6) {
                                        Text(appState.t("notch.calendar.completed_divider"))
                                            .font(NotchType.micro)
                                            .foregroundStyle(NotchInk.tertiary)
                                        Rectangle()
                                            .fill(Color.white.opacity(0.08))
                                            .frame(height: 0.5)
                                    }
                                    .padding(.top, agenda.primaryEvents.isEmpty ? 0 : (agenda.primaryEvents.count == 3 ? 14 : 4))

                                    ForEach(agenda.completedEvents) { event in
                                        agendaEventRow(event, now: now, isHero: false, isDimmed: true)
                                        if event.id != agenda.completedEvents.last?.id {
                                            Rectangle()
                                                .fill(Color.white.opacity(0.05))
                                                .frame(height: 0.5)
                                                .padding(.leading, 12)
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
        .background(NotchSurface.cardFill)
        .overlay(
            NotchTopLitBorder(shape: RoundedRectangle(cornerRadius: 12, style: .continuous))
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    func agendaEventRow(_ event: CalendarEventSummary, now: Date, isHero: Bool, isDimmed: Bool) -> some View {
        let color = Color(red: event.colorRed, green: event.colorGreen, blue: event.colorBlue)
        let inProgress = !isDimmed && event.isInProgress(at: now)
        let minsUntil = event.minutesUntilStart(at: now)
        let isSoonToday = !isDimmed && !event.isAllDay && !inProgress && minsUntil > 0 && minsUntil <= 90
        let showJoin = !isDimmed && event.meetingURL != nil && event.endDate > now
        let hasTrailingCountdown = !showJoin && (inProgress || isSoonToday)

        HStack(spacing: 9) {
            Button {
                SystemActions.openCalendarApp()
                onCollapse()
            } label: {
                HStack(spacing: 9) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(color.opacity(isDimmed ? 0.50 : 1.0))
                        .frame(width: isHero ? 3.5 : 3.0, height: isHero ? 32 : 26)

                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(event.title)
                            .font(isHero ? NotchType.headline(for: appState.language) : NotchType.callout.weight(.medium))
                            .foregroundStyle(isDimmed ? NotchInk.tertiary : NotchInk.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(primaryEventSubtitle(event, now: now, omitCountdown: hasTrailingCountdown || isDimmed))
                            .font(NotchType.caption)
                            .foregroundStyle(isDimmed ? Color.white.opacity(0.34) : NotchInk.tertiary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(HoverHighlightBackdrop(cornerRadius: 8, hoverColor: .white, hoverAlpha: 0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .padding(.horizontal, -4)
            .buttonStyle(NotchTactileButtonStyle(pressScale: 0.98))

            if showJoin, let url = event.meetingURL {
                Button(appState.t("notch.calendar.join")) {
                    SystemActions.openURLString(url)
                    onCollapse()
                }
                .font(NotchType.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(
                    ZStack {
                        Capsule().fill(Color.accentColor.opacity(0.92))
                        HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16)
                    }
                )
                .clipShape(Capsule())
                .buttonStyle(NotchTactileButtonStyle())
            } else if inProgress {
                ZStack {
                    ScheduleCountdownRing(
                        remainingFraction: event.remainingFraction(at: now),
                        color: color,
                        size: isHero ? 36 : 32,
                        lineWidth: isHero ? 2.5 : 2.2
                    )
                    Text(verbatim: event.compactRemainingLabel(at: now, language: appState.language))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.94))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: isHero ? 28 : 24)
                }
            } else if isSoonToday {
                let mins = max(1, minsUntil)
                Text(verbatim: SaumFormat.compactCountdown(minutes: mins, language: appState.language))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(color)
                    .monospacedDigit()
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(color.opacity(0.18))
                    .clipShape(Capsule())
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

    static let cachedZhShortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh-Hans")
        f.setLocalizedDateFormatFromTemplate("MMMd EEE")
        return f
    }()

    static let cachedEnShortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en")
        f.setLocalizedDateFormatFromTemplate("MMMd EEE")
        return f
    }()

    static let cachedZhWeekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh-Hans")
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f
    }()

    static let cachedEnWeekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en")
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f
    }()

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

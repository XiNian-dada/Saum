import CoreGraphics
import XCTest
@testable import SaumCore

enum NotchTestFixtures {
    static func calendarEvent(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        calendarTitle: String,
        colorRed: Double = 0.25,
        colorGreen: Double = 0.56,
        colorBlue: Double = 0.96,
        location: String? = nil,
        meetingURL: String? = nil,
        alarmDates: [Date] = []
    ) -> CalendarEventSummary {
        CalendarEventSummary(
            id: id, title: title, startDate: startDate, endDate: endDate, isAllDay: isAllDay,
            calendarTitle: calendarTitle, colorRed: colorRed, colorGreen: colorGreen, colorBlue: colorBlue,
            location: location, meetingURL: meetingURL, alarmDates: alarmDates
        )
    }
}

final class NotchScheduleTests: XCTestCase {
    func testCalendarSnapshotReuseAndRolloverAcrossDaylightSavingTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1, minute: 59)))
        let window = NotchCalendarWindow(now: start, calendar: calendar)
        let clockWindow = NotchCalendarWindow(now: start.addingTimeInterval(60), calendar: calendar)
        let snapshot = NotchCalendarSnapshot(window: window, events: [])
        XCTAssertEqual(window.end.timeIntervalSince(window.start), 7 * 86_400 - 3_600)
        XCTAssertEqual(snapshot.cachedEvents(in: clockWindow, reload: false), [])
        XCTAssertNil(snapshot.cachedEvents(in: clockWindow, reload: true))

        let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
        XCTAssertNil(snapshot.cachedEvents(in: NotchCalendarWindow(now: nextDay, calendar: calendar), reload: false))
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        XCTAssertNil(snapshot.cachedEvents(in: NotchCalendarWindow(now: start, calendar: calendar), reload: false))
    }

    func testCalendarLinkCacheReparsesChangedAndEvictedEvents() {
        var calls = 0
        var cache = NotchMeetingLinkCache { eventURL, location, notes in
            calls += 1
            return NotchSchedulePlanner.extractMeetingURL(eventURL: eventURL, location: location, notes: notes)
        }
        for _ in 0..<2 {
            XCTAssertNil(cache.link(for: "event", eventURL: nil, location: nil, notes: "No room yet"))
        }
        XCTAssertEqual(calls, 1)

        let meeting = "https://zoom.us/j/123456"
        for _ in 0..<2 {
            XCTAssertEqual(cache.link(for: "event", eventURL: nil, location: nil, notes: meeting), meeting)
        }
        XCTAssertEqual(calls, 2)

        cache.retainEvents(withIDs: [])
        XCTAssertEqual(cache.link(for: "event", eventURL: nil, location: nil, notes: meeting), meeting)
        XCTAssertEqual(calls, 3)
    }

    func testFocusDatabaseParserExtractsActiveModeAndMetadata() {
        let assertionsJSON = """
        {
          "data": [
            {
              "storeAssertionRecords": [
                {
                  "assertionDetails": {
                    "assertionDetailsModeIdentifier": "com.apple.focus.work"
                  }
                }
              ]
            }
          ]
        }
        """
        let configsJSON = """
        {
          "data": [
            {
              "modeConfigurations": {
                "com.apple.focus.work": {
                  "mode": {
                    "modeIdentifier": "com.apple.focus.work",
                    "name": "Deep Work",
                    "symbolImageName": "laptopcomputer",
                    "tintColorName": "systemBlueColor"
                  }
                }
              }
            }
          ]
        }
        """

        let activeID = FocusDatabaseParser.parseActiveModeIdentifier(fromAssertionsData: Data(assertionsJSON.utf8))
        XCTAssertEqual(activeID, "com.apple.focus.work")

        let configs = FocusDatabaseParser.parseModeConfigurations(from: Data(configsJSON.utf8))
        let state = FocusDatabaseParser.resolveState(activeIdentifier: activeID, configurations: configs, language: .en)
        XCTAssertTrue(state.isActive)
        XCTAssertEqual(state.displayName, "Deep Work")
        XCTAssertEqual(state.symbolName, "laptopcomputer")
        XCTAssertEqual(state.tint, .blue)

        // Empty records -> inactive
        let emptyAssertions = #"{"data":[{"storeAssertionRecords":[]}]}"#
        let emptyID = FocusDatabaseParser.parseActiveModeIdentifier(fromAssertionsData: Data(emptyAssertions.utf8))
        XCTAssertNil(emptyID)
        XCTAssertEqual(FocusDatabaseParser.resolveState(activeIdentifier: emptyID, configurations: configs), .inactive)
    }

    func testFocusDatabaseParserLocalizesBuiltInEnglishNamesAndKeepsCustomNames() {
        let configs: [String: FocusDatabaseParser.ModeMetadata] = [
            "com.apple.donotdisturb.mode.default": .init(
                identifier: "com.apple.donotdisturb.mode.default",
                name: "Do Not Disturb",
                symbolName: "moon.fill",
                tint: .indigo
            ),
            "com.apple.focus.reduce-interruptions": .init(
                identifier: "com.apple.focus.reduce-interruptions",
                name: "Reduce Interruptions",
                symbolName: "sparkles",
                tint: .purple
            ),
            "com.apple.focus.work": .init(
                identifier: "com.apple.focus.work",
                name: "Deep Work",
                symbolName: "laptopcomputer",
                tint: .blue
            )
        ]

        XCTAssertEqual(
            FocusDatabaseParser.resolveState(activeIdentifier: "com.apple.donotdisturb.mode.default", configurations: configs, language: .zhHans).displayName,
            "勿扰模式"
        )
        XCTAssertEqual(
            FocusDatabaseParser.resolveState(activeIdentifier: "com.apple.focus.reduce-interruptions", configurations: configs, language: .zhHans).displayName,
            "减少干扰"
        )
        XCTAssertEqual(
            FocusDatabaseParser.resolveState(activeIdentifier: "com.apple.focus.reduce-interruptions", configurations: configs, language: .en).displayName,
            "Reduce Interruptions"
        )
        XCTAssertEqual(
            FocusDatabaseParser.resolveState(activeIdentifier: "com.apple.focus.work", configurations: configs, language: .zhHans).displayName,
            "Deep Work"
        )
        XCTAssertEqual(
            FocusDatabaseParser.resolveState(activeIdentifier: "com.apple.focus.reduce-interruptions", configurations: [:], language: .zhHans).displayName,
            "减少干扰"
        )
    }

    func testSchedulePlannerPrioritizesTimedEventsAndExtractsMeetingLinks() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        let zoomLink = NotchSchedulePlanner.extractMeetingURL(
            eventURL: nil,
            location: "Room B",
            notes: "Join at https://us02web.zoom.us/j/123456789 for sync"
        )
        XCTAssertEqual(zoomLink, "https://us02web.zoom.us/j/123456789")

        let nonMeetingLink = NotchSchedulePlanner.extractMeetingURL(
            eventURL: "https://example.com/agenda",
            location: nil,
            notes: nil
        )
        XCTAssertNil(nonMeetingLink)

        let expired = NotchTestFixtures.calendarEvent(
            id: "old",
            title: "Finished Standup",
            startDate: now.addingTimeInterval(-3600),
            endDate: now.addingTimeInterval(-120),
            isAllDay: false,
            calendarTitle: "Work"
        )
        let allDay = NotchTestFixtures.calendarEvent(
            id: "allday",
            title: "Release Day",
            startDate: now.addingTimeInterval(-7200),
            endDate: now.addingTimeInterval(40000),
            isAllDay: true,
            calendarTitle: "Work"
        )
        let soon = NotchTestFixtures.calendarEvent(
            id: "soon",
            title: "Architecture Review",
            startDate: now.addingTimeInterval(7 * 60),
            endDate: now.addingTimeInterval(37 * 60),
            isAllDay: false,
            calendarTitle: "Work",
            meetingURL: zoomLink
        )
        let later = NotchTestFixtures.calendarEvent(
            id: "later",
            title: "1:1 Sync",
            startDate: now.addingTimeInterval(90 * 60),
            endDate: now.addingTimeInterval(120 * 60),
            isAllDay: false,
            calendarTitle: "Work"
        )

        let digest = NotchSchedulePlanner.evaluate(
            events: [expired, allDay, later, soon],
            now: now,
            imminentLeadMinutes: 15,
            reminderLeadMinutes: 10,
            alreadyRemindedIDs: []
        )

        // Timed events come before all-day banners; expired event excluded.
        XCTAssertEqual(digest.displayEvents.map(\.id), ["soon", "later", "allday"])
        XCTAssertEqual(digest.urgentEvent?.id, "soon")
        XCTAssertEqual(digest.reminderEvent?.id, "soon")

        // Once reminded, `reminderEvent` is suppressed while `urgentEvent` stays visible in the collapsed wing.
        let afterReminder = NotchSchedulePlanner.evaluate(
            events: [expired, allDay, later, soon],
            now: now,
            imminentLeadMinutes: 15,
            reminderLeadMinutes: 10,
            alreadyRemindedIDs: ["soon"]
        )
        XCTAssertEqual(afterReminder.urgentEvent?.id, "soon")
        XCTAssertNil(afterReminder.reminderEvent)
    }

    func testInProgressEventCountdownProgressAndCompactLabels() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        // 100-minute class: 60 minutes elapsed, 40 minutes remaining
        let activeClass = NotchTestFixtures.calendarEvent(
            id: "cls-1",
            title: "Lab",
            startDate: now.addingTimeInterval(-60 * 60),
            endDate: now.addingTimeInterval(40 * 60),
            isAllDay: false,
            calendarTitle: "School"
        )
        XCTAssertTrue(activeClass.isInProgress(at: now))
        XCTAssertEqual(activeClass.elapsedFraction(at: now), 0.60, accuracy: 0.001)
        XCTAssertEqual(activeClass.remainingFraction(at: now), 0.40, accuracy: 0.001)
        XCTAssertEqual(activeClass.compactRemainingLabel(at: now), "40m")

        // 1h 12m left
        let longEvent = NotchTestFixtures.calendarEvent(
            id: "cls-2",
            title: "Workshop",
            startDate: now.addingTimeInterval(-20 * 60),
            endDate: now.addingTimeInterval(72 * 60),
            isAllDay: false,
            calendarTitle: "School"
        )
        XCTAssertEqual(longEvent.compactRemainingLabel(at: now), "1h12")

        // Under 1 minute left
        let endingSoon = NotchTestFixtures.calendarEvent(
            id: "cls-3",
            title: "Wrap up",
            startDate: now.addingTimeInterval(-10 * 60),
            endDate: now.addingTimeInterval(30),
            isAllDay: false,
            calendarTitle: "School"
        )
        XCTAssertEqual(endingSoon.compactRemainingLabel(at: now, language: .en), "<1m")
        XCTAssertEqual(endingSoon.compactRemainingLabel(at: now, language: .zhHans), "<1分")
        XCTAssertEqual(activeClass.compactRemainingLabel(at: now, language: .zhHans), "40分")
        XCTAssertEqual(longEvent.compactRemainingLabel(at: now, language: .zhHans), "1时12")
        XCTAssertEqual(activeClass.ringInsideRemainingLabel(at: now, language: .en), "40m")
        XCTAssertEqual(activeClass.ringInsideRemainingLabel(at: now, language: .zhHans), "40分")
        XCTAssertEqual(longEvent.ringInsideRemainingLabel(at: now, language: .en), "1h")
        XCTAssertEqual(longEvent.ringInsideRemainingLabel(at: now, language: .zhHans), "1时")
        XCTAssertEqual(endingSoon.ringInsideRemainingLabel(at: now, language: .en), "<1m")
        XCTAssertEqual(endingSoon.ringInsideRemainingLabel(at: now, language: .zhHans), "<1分")
        let twoHoursTwenty = NotchTestFixtures.calendarEvent(
            id: "cls-4",
            title: "Lab",
            startDate: now.addingTimeInterval(-20 * 60),
            endDate: now.addingTimeInterval(142 * 60),
            isAllDay: false,
            calendarTitle: "School"
        )
        XCTAssertEqual(twoHoursTwenty.ringInsideRemainingLabel(at: now, language: .en), "2h")
        XCTAssertEqual(twoHoursTwenty.ringInsideRemainingLabel(at: now, language: .zhHans), "2时")
        let upcomingSoon = NotchTestFixtures.calendarEvent(
            id: "cls-5",
            title: "Meeting",
            startDate: now.addingTimeInterval(8 * 60),
            endDate: now.addingTimeInterval(38 * 60),
            isAllDay: false,
            calendarTitle: "Work"
        )
        XCTAssertEqual(upcomingSoon.ringInsideUpcomingLabel(at: now, language: .en), "8m")
        XCTAssertEqual(upcomingSoon.ringInsideUpcomingLabel(at: now, language: .zhHans), "8分")
        let upcomingFifteen = NotchTestFixtures.calendarEvent(
            id: "cls-6",
            title: "Standup",
            startDate: now.addingTimeInterval(15 * 60),
            endDate: now.addingTimeInterval(45 * 60),
            isAllDay: false,
            calendarTitle: "Work"
        )
        XCTAssertEqual(upcomingFifteen.ringInsideUpcomingLabel(at: now, language: .en), "15m")
        XCTAssertEqual(upcomingFifteen.ringInsideUpcomingLabel(at: now, language: .zhHans), "15分")
        XCTAssertEqual(SaumFormat.remainingMinutes(41 * 60 + 58, language: .en), "42m")
        XCTAssertEqual(SaumFormat.remainingMinutes(41 * 60 + 58, language: .zhHans), "42分")
        XCTAssertEqual(SaumFormat.remainingMinutes(72 * 60, language: .en), "1h 12m")
        XCTAssertEqual(SaumFormat.remainingMinutes(72 * 60, language: .zhHans), "1小时12分")
        XCTAssertEqual(SaumFormat.remainingMinutes(120 * 60, language: .en), "2h")
    }

    func testSyncedICalendarAlarmsMultiTriggerAndLocationSanitization() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let classStart = now.addingTimeInterval(30 * 60) // starts in 30 minutes
        let alarm30m = now.addingTimeInterval(-10)        // 30m iCalendar alarm fired 10s ago (within 90s grace)
        let alarm5m = classStart.addingTimeInterval(-5 * 60) // 5m iCalendar alarm still in the future

        let course = NotchTestFixtures.calendarEvent(
            id: "course-1",
            title: "汇编语言与微机接口",
            startDate: classStart,
            endDate: classStart.addingTimeInterval(90 * 60),
            isAllDay: false,
            calendarTitle: "Courses",
            location: "东中院 3-204\n主教学楼",
            alarmDates: [alarm30m, alarm5m]
        )
        XCTAssertEqual(course.displayLocation, "东中院 3-204")

        // Raw hierarchical separators (`>>`, `->`, `>`, `|`) normalize to ` · ` and long paths preserve building + room
        let campusCourse = NotchTestFixtures.calendarEvent(
            id: "course-hier",
            title: "操作系统",
            startDate: classStart,
            endDate: classStart.addingTimeInterval(90 * 60),
            isAllDay: false,
            calendarTitle: "Courses",
            location: "闵行校区 >> 东中院 >> 3-204"
        )
        XCTAssertEqual(campusCourse.displayLocation, "闵行校区 · 东中院 · 3-204")

        let longCampusCourse = NotchTestFixtures.calendarEvent(
            id: "course-long-hier",
            title: "微机原理",
            startDate: classStart,
            endDate: classStart.addingTimeInterval(90 * 60),
            isAllDay: false,
            calendarTitle: "Courses",
            location: "上海交通大学闵行主校区 >> 电子信息与电气工程学院楼 >> 微机实验室 204"
        )
        XCTAssertEqual(longCampusCourse.displayLocation, "电子信息与电气工程学院楼 · 微机实验室 204")

        // URL-only locations are suppressed from displayLocation since Join button covers them
        let zoomEvt = NotchTestFixtures.calendarEvent(
            id: "zoom-1",
            title: "Sync",
            startDate: classStart,
            endDate: classStart.addingTimeInterval(30 * 60),
            isAllDay: false,
            calendarTitle: "Work",
            location: "https://zoom.us/j/12345"
        )
        XCTAssertNil(zoomEvt.displayLocation)

        // 1. At `now`, the 30-minute iCalendar alarm is due even though startDate is 30m away (> default 10m fallback)!
        let digest1 = NotchSchedulePlanner.evaluate(events: [course], now: now)
        XCTAssertEqual(digest1.dueReminder?.event.id, "course-1")
        XCTAssertEqual(digest1.dueReminder?.fromCalendarAlarm, true)
        // Next wake should be imminentStart (15m before start), before alarm5m (5m before start)
        XCTAssertEqual(digest1.nextWakeDate, classStart.addingTimeInterval(-15 * 60))

        // 2. Once the 30m alarm key is recorded, it does not re-fire at `now`
        let remindedKey1 = digest1.dueReminder!.triggerKey
        let digest2 = NotchSchedulePlanner.evaluate(events: [course], now: now, alreadyRemindedIDs: [remindedKey1])
        XCTAssertNil(digest2.dueReminder)

        // 3. When the 5-minute iCalendar alarm arrives, the SAME event fires its second synced alarm cleanly!
        let at5mAlarm = alarm5m.addingTimeInterval(2)
        let digest3 = NotchSchedulePlanner.evaluate(events: [course], now: at5mAlarm, alreadyRemindedIDs: [remindedKey1])
        XCTAssertEqual(digest3.dueReminder?.event.id, "course-1")
        XCTAssertEqual(digest3.dueReminder?.fromCalendarAlarm, true)
        XCTAssertNotEqual(digest3.dueReminder?.triggerKey, remindedKey1)

        // 4. Stale past alarms (>90s ago) do not burst on app launch (event 75m away, outside 60m milestone)
        let staleAlarm = NotchTestFixtures.calendarEvent(
            id: "stale-1",
            title: "Old Alarm",
            startDate: now.addingTimeInterval(75 * 60),
            endDate: now.addingTimeInterval(135 * 60),
            isAllDay: false,
            calendarTitle: "Work",
            alarmDates: [now.addingTimeInterval(-300)]
        )
        let staleDigest = NotchSchedulePlanner.evaluate(events: [staleAlarm], now: now)
        XCTAssertNil(staleDigest.dueReminder)

        // 5. All-day events WITH explicit iCalendar alarms (e.g. 09:00 AM alert) DO sync!
        let allDayAlarm = NotchTestFixtures.calendarEvent(
            id: "allday-1",
            title: "实验报告截止",
            startDate: now.addingTimeInterval(-9 * 3600),
            endDate: now.addingTimeInterval(15 * 3600),
            isAllDay: true,
            calendarTitle: "Reminders",
            alarmDates: [now.addingTimeInterval(-5)]
        )
        let allDayDigest = NotchSchedulePlanner.evaluate(events: [allDayAlarm], now: now)
        XCTAssertEqual(allDayDigest.dueReminder?.event.id, "allday-1")
        XCTAssertEqual(allDayDigest.dueReminder?.fromCalendarAlarm, true)
    }

    func testScheduleMilestoneCadenceAndContinuousThreeMinuteCountdown() {
        let start = Date(timeIntervalSince1970: 1_750_010_000)
        let event = NotchTestFixtures.calendarEvent(
            id: "lecture-1",
            title: "计算机组成原理",
            startDate: start,
            endDate: start.addingTimeInterval(90 * 60),
            isAllDay: false,
            calendarTitle: "Courses",
            location: "东中院 1-201"
        )

        var seenKeys: Set<String> = []

        // 65m before start: no reminder yet; next wake scheduled at exact 60m milestone.
        let t65 = NotchSchedulePlanner.evaluate(events: [event], now: start.addingTimeInterval(-65 * 60))
        XCTAssertNil(t65.dueReminder)
        XCTAssertNil(t65.continuousCountdownEvent)
        XCTAssertEqual(t65.nextWakeDate, start.addingTimeInterval(-60 * 60))

        // Each milestone (60m, 30m, 15m, 10m, 5m) fires exactly once at its scheduled time and points nextWake to the next boundary.
        let milestones: [(leadMin: Int, nextLeadSec: TimeInterval)] = [
            (60, 30 * 60),
            (30, 15 * 60),
            (15, 10 * 60),
            (10, 5 * 60),
            (5, 3 * 60)
        ]
        for step in milestones {
            let atFire = start.addingTimeInterval(-TimeInterval(step.leadMin * 60) + 1)
            let d = NotchSchedulePlanner.evaluate(events: [event], now: atFire, alreadyRemindedIDs: seenKeys)
            XCTAssertEqual(d.dueReminder?.triggerKey, "lecture-1@milestone-\(step.leadMin)m")
            XCTAssertNil(d.continuousCountdownEvent)
            XCTAssertEqual(d.nextWakeDate, start.addingTimeInterval(-step.nextLeadSec))
            seenKeys.insert(d.dueReminder!.triggerKey)

            // Same instant with recorded key does NOT re-fire.
            let dup = NotchSchedulePlanner.evaluate(events: [event], now: atFire, alreadyRemindedIDs: seenKeys)
            XCTAssertNil(dup.dueReminder)
        }

        // Entire final 3 minutes before start (3:00 down to 0:01): continuousCountdownEvent stays active and wakes at start.
        for remainingSec in [180.0, 120.0, 45.0, 1.0] {
            let d = NotchSchedulePlanner.evaluate(
                events: [event],
                now: start.addingTimeInterval(-remainingSec),
                alreadyRemindedIDs: seenKeys
            )
            XCTAssertEqual(d.continuousCountdownEvent?.id, "lecture-1")
            XCTAssertNil(d.dueReminder)
            XCTAssertEqual(d.nextWakeDate, start)
        }

        // Explicit user dismissal suppresses the continuous 3-minute countdown for this event.
        let dismissed = NotchSchedulePlanner.evaluate(
            events: [event],
            now: start.addingTimeInterval(-90),
            alreadyRemindedIDs: seenKeys,
            dismissedCountdownEventIDs: ["lecture-1"]
        )
        XCTAssertNil(dismissed.continuousCountdownEvent)

        // Exact event start (delta == 0): continuous countdown ends and urgentEvent transitions to in-progress ring!
        let atStart = NotchSchedulePlanner.evaluate(events: [event], now: start, alreadyRemindedIDs: seenKeys)
        XCTAssertNil(atStart.continuousCountdownEvent)
        XCTAssertEqual(atStart.urgentEvent?.id, "lecture-1")
        XCTAssertTrue(atStart.urgentEvent?.isInProgress(at: start) == true)
    }

    func testBuildDayAgendasGroupsSevenDayWindowAndSeparatesTodayCompletedEvents() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let todayStart = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 0, minute: 0))!
        let now = todayStart.addingTimeInterval(15 * 3600) // 15:00 today

        let yesterdayMeeting = NotchTestFixtures.calendarEvent(
            id: "yest-1",
            title: "Yesterday Retro",
            startDate: todayStart.addingTimeInterval(-10 * 3600), // yesterday 14:00
            endDate: todayStart.addingTimeInterval(-9 * 3600),
            isAllDay: false,
            calendarTitle: "Work"
        )
        let todayMorningDone = NotchTestFixtures.calendarEvent(
            id: "today-done",
            title: "Morning Standup",
            startDate: todayStart.addingTimeInterval(9 * 3600),
            endDate: todayStart.addingTimeInterval(9.5 * 3600),
            isAllDay: false,
            calendarTitle: "Work"
        )
        let todayActive = NotchTestFixtures.calendarEvent(
            id: "today-active",
            title: "Architecture Lab",
            startDate: todayStart.addingTimeInterval(14 * 3600),
            endDate: todayStart.addingTimeInterval(16 * 3600),
            isAllDay: false,
            calendarTitle: "Courses"
        )
        let todayEvening = NotchTestFixtures.calendarEvent(
            id: "today-evening",
            title: "Evening Seminar",
            startDate: todayStart.addingTimeInterval(19 * 3600),
            endDate: todayStart.addingTimeInterval(20 * 3600),
            isAllDay: false,
            calendarTitle: "Courses"
        )
        let todayAllDay = NotchTestFixtures.calendarEvent(
            id: "today-allday",
            title: "Lab Report Due",
            startDate: todayStart,
            endDate: todayStart.addingTimeInterval(86_399),
            isAllDay: true,
            calendarTitle: "Deadlines"
        )
        let tomorrowAllDay = NotchTestFixtures.calendarEvent(
            id: "tmrw-allday",
            title: "Hackathon Day",
            startDate: todayStart.addingTimeInterval(86_400),
            endDate: todayStart.addingTimeInterval(2 * 86_400 - 1),
            isAllDay: true,
            calendarTitle: "Events"
        )
        let tomorrowClass = NotchTestFixtures.calendarEvent(
            id: "tmrw-1",
            title: "OS Lecture",
            startDate: todayStart.addingTimeInterval(86_400 + 10 * 3600),
            endDate: todayStart.addingTimeInterval(86_400 + 12 * 3600),
            isAllDay: false,
            calendarTitle: "Courses"
        )
        let day5Event = NotchTestFixtures.calendarEvent(
            id: "d5-1",
            title: "Sprint Demo",
            startDate: todayStart.addingTimeInterval(5 * 86_400 + 11 * 3600),
            endDate: todayStart.addingTimeInterval(5 * 86_400 + 12 * 3600),
            isAllDay: false,
            calendarTitle: "Work"
        )

        let allEvents = [day5Event, tomorrowClass, tomorrowAllDay, todayEvening, todayAllDay, todayActive, todayMorningDone, yesterdayMeeting]
        let agendas = NotchSchedulePlanner.buildDayAgendas(from: allEvents, now: now, calendar: cal)

        XCTAssertEqual(agendas.map(\.dayOffset), [-1, 0, 1, 2, 3, 4, 5])

        // Yesterday (-1)
        let yest = agendas[0]
        XCTAssertEqual(yest.primaryEvents.map(\.id), ["yest-1"])
        XCTAssertTrue(yest.completedEvents.isEmpty)

        // Today (0): active + upcoming + all-day in primaryEvents; finished morning event in completedEvents
        let today = agendas[1]
        XCTAssertEqual(today.primaryEvents.map(\.id), ["today-active", "today-evening", "today-allday"])
        XCTAssertEqual(today.completedEvents.map(\.id), ["today-done"])
        XCTAssertEqual(today.totalCount, 4)

        // Tomorrow (+1): all-day first, then timed chronologically
        let tmrw = agendas[2]
        XCTAssertEqual(tmrw.primaryEvents.map(\.id), ["tmrw-allday", "tmrw-1"])
        XCTAssertTrue(tmrw.completedEvents.isEmpty)

        // Day +2..+4 empty, Day +5 populated
        XCTAssertTrue(agendas[3].isEmpty)
        XCTAssertEqual(agendas[6].primaryEvents.map(\.id), ["d5-1"])

        // Existing digest evaluator MUST ignore already-finished events for urgent/reminder alerts
        let digest = NotchSchedulePlanner.evaluate(events: allEvents, now: now)
        XCTAssertEqual(digest.urgentEvent?.id, "today-active")
    }
}

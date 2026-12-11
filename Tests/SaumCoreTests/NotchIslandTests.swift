import CoreGraphics
import XCTest
@testable import SaumCore

final class NotchIslandTests: XCTestCase {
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
    func testUSBWingsUseEqualSpaceOnBothSidesOfTheActiveNotch() {
        let bar = CGRect(x: 0, y: -1117, width: 1728, height: 32)
        let cutout = CGRect(x: 771, y: -1117, width: 185, height: 32)
        let right = CGRect(x: 1205, y: -1117, width: 286, height: 33)
        let otherScreen = CGRect(x: 956, y: 0, width: 40, height: 33)
        let barrier = CGRect(x: -8800, y: -1117, width: 10000, height: 33)
        let roomy = NotchUSBLayout(cutout: cutout, menuBar: bar, statusFrames: [right, otherScreen, barrier])
        XCTAssertEqual(roomy.wing, 86)
        XCTAssertTrue(roomy.usesWings)
        let left = CGRect(x: 675, y: -1117, width: 40, height: 33)
        XCTAssertEqual(NotchUSBLayout(cutout: cutout, menuBar: bar, statusFrames: [left, right]).wing, 52)
        let crowded = CGRect(x: 979, y: -1117, width: 286, height: 33)
        let narrow = NotchUSBLayout(cutout: cutout, menuBar: bar, statusFrames: [crowded])
        XCTAssertEqual(narrow.wing, 19)
        XCTAssertFalse(narrow.usesWings)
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

        let expired = CalendarEventSummary(
            id: "old",
            title: "Finished Standup",
            startDate: now.addingTimeInterval(-3600),
            endDate: now.addingTimeInterval(-120),
            isAllDay: false,
            calendarTitle: "Work"
        )
        let allDay = CalendarEventSummary(
            id: "allday",
            title: "Release Day",
            startDate: now.addingTimeInterval(-7200),
            endDate: now.addingTimeInterval(40000),
            isAllDay: true,
            calendarTitle: "Work"
        )
        let soon = CalendarEventSummary(
            id: "soon",
            title: "Architecture Review",
            startDate: now.addingTimeInterval(7 * 60),
            endDate: now.addingTimeInterval(37 * 60),
            isAllDay: false,
            calendarTitle: "Work",
            meetingURL: zoomLink
        )
        let later = CalendarEventSummary(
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

    func testNotchGeometryMatchesMacBookCutoutAndNonNotchFallback() {
        let mbp16 = NotchSchedulePlanner.notchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            auxiliaryTopLeft: CGRect(x: 0, y: 1085, width: 771, height: 32),
            auxiliaryTopRight: CGRect(x: 956, y: 1085, width: 772, height: 32)
        )
        XCTAssertTrue(mbp16.hasHardwareNotch)
        XCTAssertEqual(mbp16.notchWidth, 185, accuracy: 0.5)
        XCTAssertEqual(mbp16.notchHeight, 32, accuracy: 0.5)

        let externalMonitor = NotchSchedulePlanner.notchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            auxiliaryTopLeft: nil,
            auxiliaryTopRight: nil
        )
        XCTAssertFalse(externalMonitor.hasHardwareNotch)
        XCTAssertEqual(externalMonitor.notchWidth, 136, accuracy: 0.5)
        XCTAssertEqual(externalMonitor.notchHeight, 28, accuracy: 0.5)
    }

    func testUserPreferencesNotchIslandBackwardCompatibility() throws {
        let legacyJSON = #"{"menuBarDotOnly":false}"#
        let decodedLegacy = try JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decodedLegacy.notchIslandEnabled)
        XCTAssertFalse(decodedLegacy.notchHoverToExpand)
        XCTAssertTrue(decodedLegacy.notchShowFocusPrompts)
        XCTAssertTrue(decodedLegacy.notchShowCalendar)
        XCTAssertTrue(decodedLegacy.notchShowSystemPulse)
        XCTAssertTrue(decodedLegacy.notchShowUSBConnections)
        XCTAssertTrue(decodedLegacy.notchShowDisplayConnections)

        var prefs = UserPreferences()
        prefs.notchIslandEnabled = true
        prefs.notchHoverToExpand = true
        prefs.notchShowUSBConnections = false
        prefs.notchShowDisplayConnections = false
        prefs.notchShowCalendar = false

        let encoded = try JSONEncoder().encode(prefs)
        let roundTrip = try JSONDecoder().decode(UserPreferences.self, from: encoded)
        XCTAssertTrue(roundTrip.notchIslandEnabled)
        XCTAssertTrue(roundTrip.notchHoverToExpand)
        XCTAssertFalse(roundTrip.notchShowUSBConnections)
        XCTAssertFalse(roundTrip.notchShowDisplayConnections)
        XCTAssertFalse(roundTrip.notchShowCalendar)
    }

    func testInProgressEventCountdownProgressAndCompactLabels() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        // 100-minute class: 60 minutes elapsed, 40 minutes remaining
        let activeClass = CalendarEventSummary(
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
        let longEvent = CalendarEventSummary(
            id: "cls-2",
            title: "Workshop",
            startDate: now.addingTimeInterval(-20 * 60),
            endDate: now.addingTimeInterval(72 * 60),
            isAllDay: false,
            calendarTitle: "School"
        )
        XCTAssertEqual(longEvent.compactRemainingLabel(at: now), "1h12")

        // Under 1 minute left
        let endingSoon = CalendarEventSummary(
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
        let twoHoursTwenty = CalendarEventSummary(
            id: "cls-4",
            title: "Lab",
            startDate: now.addingTimeInterval(-20 * 60),
            endDate: now.addingTimeInterval(142 * 60),
            isAllDay: false,
            calendarTitle: "School"
        )
        XCTAssertEqual(twoHoursTwenty.ringInsideRemainingLabel(at: now, language: .en), "2h")
        XCTAssertEqual(twoHoursTwenty.ringInsideRemainingLabel(at: now, language: .zhHans), "2时")
        let upcomingSoon = CalendarEventSummary(
            id: "cls-5",
            title: "Meeting",
            startDate: now.addingTimeInterval(8 * 60),
            endDate: now.addingTimeInterval(38 * 60),
            isAllDay: false,
            calendarTitle: "Work"
        )
        XCTAssertEqual(upcomingSoon.ringInsideUpcomingLabel(at: now, language: .en), "8m")
        XCTAssertEqual(upcomingSoon.ringInsideUpcomingLabel(at: now, language: .zhHans), "8分")
        let upcomingFifteen = CalendarEventSummary(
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

    func testPointerHitTestingIncludesTopScreenBezelAndEnforcesHysteresis() {
        // 16" MacBook Pro geometry: 1728x1117, notch centered at x=864, topY=1117, collapsed 186x32
        let midX: CGFloat = 864
        let topY: CGFloat = 1117
        let w: CGFloat = 186
        let h: CGFloat = 32

        // Exact top screen edge (NSEvent.mouseLocation.y == screen.frame.maxY) MUST be inside!
        XCTAssertTrue(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: CGPoint(x: 864, y: 1117.0),
                panelMidX: midX, panelTopY: topY, islandWidth: w, islandHeight: h,
                currentlyInside: false, isCollapsed: true
            ),
            "Pointer pinned at exact top bezel (y == screen.maxY) must trigger hover"
        )

        // Subpixel top overshoot MUST also stay inside (prevents top-edge jitter)
        XCTAssertTrue(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: CGPoint(x: 864, y: 1117.5),
                panelMidX: midX, panelTopY: topY, islandWidth: w, islandHeight: h,
                currentlyInside: true, isCollapsed: false
            )
        )

        // Menu bar status items far to the right (Saum button at x=1050) MUST remain outside (Force Touch passthrough!)
        XCTAssertFalse(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: CGPoint(x: 1050, y: 1105),
                panelMidX: midX, panelTopY: topY, islandWidth: w, islandHeight: h,
                currentlyInside: false, isCollapsed: true
            )
        )

        // Strict enter vs stay hysteresis: a point 8pt below the collapsed notch does not enter,
        // but once inside it remains inside (prevents boundary oscillation / jitter).
        let borderPoint = CGPoint(x: 864, y: topY - h - 8)
        XCTAssertFalse(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: borderPoint,
                panelMidX: midX, panelTopY: topY, islandWidth: w, islandHeight: h,
                currentlyInside: false, isCollapsed: true
            )
        )
        XCTAssertTrue(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: borderPoint,
                panelMidX: midX, panelTopY: topY, islandWidth: w, islandHeight: h,
                currentlyInside: true, isCollapsed: false
            )
        )
    }

    func testRestingNotchIsSymmetricAroundActualCameraCenterForAllBadgeCombinations() {
        // 16-inch MacBook Pro with unequal safe areas. The 0.5 pt offset survives panel-origin rounding.
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let left = CGRect(x: 0, y: 1085, width: 771, height: 32)
        let right = CGRect(x: 956, y: 1085, width: 772, height: 32)
        let center = NotchSchedulePlanner.notchCenterX(screenFrame: screen, auxiliaryTopLeft: left, auxiliaryTopRight: right)
        let notchWidth = right.minX - left.maxX
        XCTAssertEqual(center, 863.5)
        XCTAssertNotEqual(center, screen.midX)

        let states = [(false, false, 0.0), (true, false, 40.0), (false, true, 30.0), (true, true, 40.0)]
        for (schedule, systemHint, baseWing) in states {
            for isHovering in [false, true] {
                let layout = NotchRestingLayout(
                    notchWidth: notchWidth, hasSchedule: schedule, hasSystemHint: systemHint,
                    isHovering: isHovering, sideClearance: 210
                )
                let expected = baseWing + (isHovering ? 6 : 0)
                XCTAssertFalse(layout.hidesEarBadges)
                XCTAssertEqual(layout.wingWidth, expected)
                XCTAssertEqual(layout.earRadius, isHovering ? 7 : 6)
                let leftWall = center - layout.bodyWidth / 2
                let rightWall = center + layout.bodyWidth / 2
                XCTAssertEqual(left.maxX - leftWall, expected, accuracy: 0.001)
                XCTAssertEqual(rightWall - right.minX, expected, accuracy: 0.001)
                XCTAssertEqual(layout.shapeWidth, notchWidth + 2 * (expected + layout.earRadius))
            }
        }
    }

    func testRestingNotchRespectsTheNarrowerMenuBarSide() {
        // Asymmetric display origin and placements, with a 43 pt right-side gap and more room on the left.
        let bar = CGRect(x: 2048, y: 0, width: 1728, height: 32)
        let cutout = CGRect(x: 2819, y: 0, width: 185, height: 32)
        let leftItem = CGRect(x: 2640, y: 0, width: 67, height: 32)
        let rightItem = CGRect(x: 3047, y: 0, width: 78, height: 32)
        let hideBarrier = CGRect(x: cutout.minX, y: 0, width: 10000, height: 32)
        let clearance = NotchRestingLayout.sideClearance(
            cutout: cutout, menuBar: bar, statusFrames: [leftItem, rightItem, hideBarrier]
        )
        XCTAssertEqual(clearance, 39)
        for isHovering in [false, true] {
            let layout = NotchRestingLayout(
                notchWidth: cutout.width, hasSchedule: true, hasSystemHint: true,
                isHovering: isHovering, sideClearance: clearance
            )
            XCTAssertFalse(layout.hidesEarBadges)
            XCTAssertEqual(layout.wingWidth, isHovering ? 32 : 33)
            XCTAssertEqual(cutout.midX + layout.shapeWidth / 2, rightItem.minX - 4)
        }
    }

    func testRestingNotchTucksEarBadgesWhenTheMenuBarIsCrowded() {
        for clearance: CGFloat in [0, 21, 36] {
            for isHovering in [false, true] {
                let layout = NotchRestingLayout(
                    notchWidth: 185, hasSchedule: true, hasSystemHint: true, isHovering: isHovering, sideClearance: clearance
                )
                XCTAssertTrue(layout.hidesEarBadges)
                if !isHovering {
                    XCTAssertEqual(layout.wingWidth, 0)
                    XCTAssertEqual(layout.bodyWidth, 185)
                }
                XCTAssertLessThanOrEqual((layout.shapeWidth - 185) / 2, clearance)
            }
        }
        let noBadges = NotchRestingLayout(notchWidth: 185, hasSchedule: false, hasSystemHint: false, isHovering: false, sideClearance: 0)
        XCTAssertFalse(noBadges.hidesEarBadges)
        XCTAssertEqual(noBadges.shapeWidth, 185)

        // Music album cover requires concentric >= 30pt wing clearance (tucks into notch if tighter).
        let crowdedMusic = NotchRestingLayout(
            notchWidth: 185, hasSchedule: true, hasSystemHint: true, isHovering: false, sideClearance: 32, compactLeftBadge: true
        )
        XCTAssertTrue(crowdedMusic.hidesEarBadges)
        XCTAssertEqual(crowdedMusic.wingWidth, 0)
        let compactMusic = NotchRestingLayout(
            notchWidth: 185, hasSchedule: true, hasSystemHint: true, isHovering: false, sideClearance: 38, compactLeftBadge: true
        )
        XCTAssertFalse(compactMusic.hidesEarBadges)
        XCTAssertEqual(compactMusic.wingWidth, 32)
        let spaciousMusic = NotchRestingLayout(
            notchWidth: 185, hasSchedule: true, hasSystemHint: true, isHovering: false, sideClearance: 60, compactLeftBadge: true, notchHeight: 32
        )
        XCTAssertFalse(spaciousMusic.hidesEarBadges)
        XCTAssertEqual(spaciousMusic.wingWidth, 38)
        let tallNotchMusic = NotchRestingLayout(
            notchWidth: 185, hasSchedule: true, hasSystemHint: true, isHovering: false, sideClearance: 60, compactLeftBadge: true, notchHeight: 37
        )
        XCTAssertFalse(tallNotchMusic.hidesEarBadges)
        XCTAssertEqual(tallNotchMusic.wingWidth, 42)
    }

    func testSyncedICalendarAlarmsMultiTriggerAndLocationSanitization() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let classStart = now.addingTimeInterval(30 * 60) // starts in 30 minutes
        let alarm30m = now.addingTimeInterval(-10)        // 30m iCalendar alarm fired 10s ago (within 90s grace)
        let alarm5m = classStart.addingTimeInterval(-5 * 60) // 5m iCalendar alarm still in the future

        let course = CalendarEventSummary(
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
        let campusCourse = CalendarEventSummary(
            id: "course-hier",
            title: "操作系统",
            startDate: classStart,
            endDate: classStart.addingTimeInterval(90 * 60),
            isAllDay: false,
            calendarTitle: "Courses",
            location: "闵行校区 >> 东中院 >> 3-204"
        )
        XCTAssertEqual(campusCourse.displayLocation, "闵行校区 · 东中院 · 3-204")

        let longCampusCourse = CalendarEventSummary(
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
        let zoomEvt = CalendarEventSummary(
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
        let staleAlarm = CalendarEventSummary(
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
        let allDayAlarm = CalendarEventSummary(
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

    func testMultiScreenNotchSelectionAndClamshellSuppression() {
        let externalPrimary = DisplayScreenDescriptor(
            id: "ext-4k",
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            auxiliaryTopLeft: nil,
            auxiliaryTopRight: nil,
            safeAreaTop: 0,
            isBuiltIn: false
        )
        let externalZeroRects = DisplayScreenDescriptor(
            id: "ext-zero",
            frame: CGRect(x: 2560, y: 0, width: 1920, height: 1080),
            auxiliaryTopLeft: .zero,
            auxiliaryTopRight: .zero,
            safeAreaTop: 0,
            isBuiltIn: false
        )
        let letterboxedBuiltIn = DisplayScreenDescriptor(
            id: "mbp-letterboxed",
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1080),
            auxiliaryTopLeft: CGRect(x: 0, y: 1048, width: 771, height: 32),
            auxiliaryTopRight: CGRect(x: 956, y: 1048, width: 772, height: 32),
            safeAreaTop: 0,
            isBuiltIn: true
        )
        let builtInNotchedSecondary = DisplayScreenDescriptor(
            id: "mbp-16",
            frame: CGRect(x: 2560, y: 0, width: 1728, height: 1117),
            auxiliaryTopLeft: CGRect(x: 2560, y: 1085, width: 771, height: 32),
            auxiliaryTopRight: CGRect(x: 3516, y: 1085, width: 772, height: 32),
            safeAreaTop: 32,
            isBuiltIn: true
        )

        // 1. Clamshell / external-only / letterboxed displays: MUST return nil (never show floating island on non-notched monitors).
        XCTAssertNil(NotchSchedulePlanner.selectNotchedScreen(from: [externalPrimary, externalZeroRects]))
        XCTAssertNil(NotchSchedulePlanner.selectNotchedScreen(from: [letterboxedBuiltIn]))
        XCTAssertNil(NotchSchedulePlanner.selectNotchedScreen(from: []))

        // 2. Multi-display where external 4K monitor is primary (index 0) and built-in notched MBP is secondary (index 1):
        // MUST pick ONLY the notched MBP and compute accurate secondary-display coordinates.
        let picked = NotchSchedulePlanner.selectNotchedScreen(from: [externalPrimary, builtInNotchedSecondary])
        XCTAssertEqual(picked?.id, "mbp-16")
        let secondaryCenterX = NotchSchedulePlanner.notchCenterX(
            screenFrame: builtInNotchedSecondary.frame,
            auxiliaryTopLeft: builtInNotchedSecondary.auxiliaryTopLeft,
            auxiliaryTopRight: builtInNotchedSecondary.auxiliaryTopRight
        )
        XCTAssertEqual(secondaryCenterX, 3423.5, accuracy: 0.001)

        // 3. Upper stacked external display directly above the notched MBP (`y in [1117..2557)`):
        // Cursor near the bottom of the upper monitor (y=1122, inside topOverhang=16) MUST NOT trigger MBP notch hover,
        // while cursor at the MBP top bezel (y=1116.5) STILL triggers cleanly.
        let upperExternalFrame = CGRect(x: 0, y: 1117, width: 2560, height: 1440)
        XCTAssertFalse(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: CGPoint(x: 863.5, y: 1122),
                panelMidX: 863.5, panelTopY: 1117, islandWidth: 197, islandHeight: 32,
                currentlyInside: false, isCollapsed: true,
                otherScreenFrames: [upperExternalFrame]
            )
        )
        XCTAssertTrue(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: CGPoint(x: 863.5, y: 1116.5),
                panelMidX: 863.5, panelTopY: 1117, islandWidth: 197, islandHeight: 32,
                currentlyInside: false, isCollapsed: true,
                otherScreenFrames: [upperExternalFrame]
            )
        )
    }

    func testScheduleMilestoneCadenceAndContinuousThreeMinuteCountdown() {
        let start = Date(timeIntervalSince1970: 1_750_010_000)
        let event = CalendarEventSummary(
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

        let yesterdayMeeting = CalendarEventSummary(
            id: "yest-1",
            title: "Yesterday Retro",
            startDate: todayStart.addingTimeInterval(-10 * 3600), // yesterday 14:00
            endDate: todayStart.addingTimeInterval(-9 * 3600),
            isAllDay: false,
            calendarTitle: "Work"
        )
        let todayMorningDone = CalendarEventSummary(
            id: "today-done",
            title: "Morning Standup",
            startDate: todayStart.addingTimeInterval(9 * 3600),
            endDate: todayStart.addingTimeInterval(9.5 * 3600),
            isAllDay: false,
            calendarTitle: "Work"
        )
        let todayActive = CalendarEventSummary(
            id: "today-active",
            title: "Architecture Lab",
            startDate: todayStart.addingTimeInterval(14 * 3600),
            endDate: todayStart.addingTimeInterval(16 * 3600),
            isAllDay: false,
            calendarTitle: "Courses"
        )
        let todayEvening = CalendarEventSummary(
            id: "today-evening",
            title: "Evening Seminar",
            startDate: todayStart.addingTimeInterval(19 * 3600),
            endDate: todayStart.addingTimeInterval(20 * 3600),
            isAllDay: false,
            calendarTitle: "Courses"
        )
        let todayAllDay = CalendarEventSummary(
            id: "today-allday",
            title: "Lab Report Due",
            startDate: todayStart,
            endDate: todayStart.addingTimeInterval(86_399),
            isAllDay: true,
            calendarTitle: "Deadlines"
        )
        let tomorrowAllDay = CalendarEventSummary(
            id: "tmrw-allday",
            title: "Hackathon Day",
            startDate: todayStart.addingTimeInterval(86_400),
            endDate: todayStart.addingTimeInterval(2 * 86_400 - 1),
            isAllDay: true,
            calendarTitle: "Events"
        )
        let tomorrowClass = CalendarEventSummary(
            id: "tmrw-1",
            title: "OS Lecture",
            startDate: todayStart.addingTimeInterval(86_400 + 10 * 3600),
            endDate: todayStart.addingTimeInterval(86_400 + 12 * 3600),
            isAllDay: false,
            calendarTitle: "Courses"
        )
        let day5Event = CalendarEventSummary(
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

    func testHideBarrierWindowTitleFilterMatchesCurrentAndLegacyBarrierNames() {
        XCTAssertTrue(MenuBarOverflowPlanner.isHideBarrierWindowTitle("Saum.Barrier"))
        XCTAssertTrue(MenuBarOverflowPlanner.isHideBarrierWindowTitle("Saum.HideBarrier"))
        XCTAssertTrue(MenuBarOverflowPlanner.isHideBarrierWindowTitle("SysPulse.Barrier"))
        XCTAssertTrue(MenuBarOverflowPlanner.isHideBarrierWindowTitle("SysPulse.HideBarrier"))
        XCTAssertFalse(MenuBarOverflowPlanner.isHideBarrierWindowTitle("Saum.Primary"))
        XCTAssertFalse(MenuBarOverflowPlanner.isHideBarrierWindowTitle("Clock"))
        XCTAssertFalse(MenuBarOverflowPlanner.isHideBarrierWindowTitle(""))
    }

    func testLegacySysPulsePreferencesDecodeAndMigrateIntoSaumDefaults() throws {
        let legacySuite = "com.leeinx.saum.test.legacy.\(UUID().uuidString)"
        let targetSuite = "com.leeinx.saum.test.target.\(UUID().uuidString)"
        guard let legacy = UserDefaults(suiteName: legacySuite),
              let target = UserDefaults(suiteName: targetSuite) else {
            XCTFail("Failed to allocate isolated UserDefaults suites")
            return
        }
        defer {
            legacy.removePersistentDomain(forName: legacySuite)
            target.removePersistentDomain(forName: targetSuite)
        }

        let legacyJSON = #"{"notchNotificationMode":"sysPulseOnly","notchShowWeatherGreeting":true,"chargeLimitPercent":85}"#
        legacy.set(Data(legacyJSON.utf8), forKey: "SysPulse.preferences")
        legacy.set("zh-Hans", forKey: "SysPulse.language")

        XCTAssertTrue(UserPreferences.migrateLegacyDefaultsIfNeeded(target: target, legacySuiteNames: [legacySuite]))
        let migrated = UserPreferences.load(from: target)
        XCTAssertEqual(migrated.notchNotificationMode, .saumOnly)
        XCTAssertTrue(migrated.notchShowWeatherGreeting)
        XCTAssertEqual(migrated.chargeLimitPercent, 85)
        XCTAssertEqual(target.string(forKey: "Saum.language"), "zh-Hans")

        // Second migration call is a no-op and never overwrites newer Saum preferences.
        var updated = migrated
        updated.chargeLimitPercent = 90
        updated.save(to: target)
        XCTAssertFalse(UserPreferences.migrateLegacyDefaultsIfNeeded(target: target, legacySuiteNames: [legacySuite]))
        XCTAssertEqual(UserPreferences.load(from: target).chargeLimitPercent, 90)
    }

    func testTransientOverlayGeometryUsesFullWingsOnMacBookDisplaysAndFallsBackOnNarrowCutouts() {
        // 16-inch MacBook Pro cutout with empty statusFrames (transient overlay floats on statusWindow + 3)
        let mbp16Bar = CGRect(x: 0, y: 0, width: 1728, height: 32)
        let mbp16Cutout = CGRect(x: 771, y: 0, width: 185, height: 32)
        let mbp16USB = NotchUSBLayout(cutout: mbp16Cutout, menuBar: mbp16Bar, statusFrames: [])
        XCTAssertTrue(mbp16USB.usesWings)
        XCTAssertEqual(mbp16USB.wing, 86)
        XCTAssertEqual(NotchRestingLayout.sideClearance(cutout: mbp16Cutout, menuBar: mbp16Bar, statusFrames: []), 767)

        // Physically constrained virtual display with only 36pt on the right of the cutout still falls back below notch
        let narrowBar = CGRect(x: 0, y: 0, width: 320, height: 32)
        let narrowCutout = CGRect(x: 99, y: 0, width: 185, height: 32)
        let narrowUSB = NotchUSBLayout(cutout: narrowCutout, menuBar: narrowBar, statusFrames: [])
        XCTAssertFalse(narrowUSB.usesWings)
        XCTAssertEqual(narrowUSB.wing, 32)

        // Solo right-ear Focus moon stays tucked beside the notch whenever >= 31pt of clearance exists,
        // and tucks into the flush notch silhouette when a visible status item crowds closer than 31pt.
        let focusWithRoom = NotchRestingLayout(
            notchWidth: 185, hasSchedule: false, hasSystemHint: true, isHovering: false, sideClearance: 96
        )
        XCTAssertFalse(focusWithRoom.hidesEarBadges)
        XCTAssertEqual(focusWithRoom.wingWidth, 30)

        let focusTight = NotchRestingLayout(
            notchWidth: 185, hasSchedule: false, hasSystemHint: true, isHovering: false, sideClearance: 24
        )
        XCTAssertTrue(focusTight.hidesEarBadges)
        XCTAssertEqual(focusTight.wingWidth, 0)
    }

    func testCardShrinkHoverKeepsCardOpenUntilPointerMovesIntoShrunkCardOrExits() {
        let oldExpandedFootprint = CGRect(x: 600, y: 800, width: 520, height: 300)
        let stationaryClickPoint = CGPoint(x: 860, y: 825) // below shrunk Now Playing card, inside old footer

        let held = NotchSchedulePlanner.resolveCardShrinkHover(
            pointer: stationaryClickPoint,
            isInsideCurrentIsland: false,
            shrinkAnchorRect: oldExpandedFootprint
        )
        XCTAssertTrue(held.effectiveInside)
        XCTAssertEqual(held.nextAnchorRect, oldExpandedFootprint)

        // Moving up into the shrunk card clears the anchor while staying hovered.
        let enteredShrunk = NotchSchedulePlanner.resolveCardShrinkHover(
            pointer: CGPoint(x: 860, y: 980),
            isInsideCurrentIsland: true,
            shrinkAnchorRect: held.nextAnchorRect
        )
        XCTAssertTrue(enteredShrunk.effectiveInside)
        XCTAssertNil(enteredShrunk.nextAnchorRect)

        // Moving completely outside the previous card closes immediately and clears the anchor.
        let exitedBoth = NotchSchedulePlanner.resolveCardShrinkHover(
            pointer: CGPoint(x: 300, y: 700),
            isInsideCurrentIsland: false,
            shrinkAnchorRect: held.nextAnchorRect
        )
        XCTAssertFalse(exitedBoth.effectiveInside)
        XCTAssertNil(exitedBoth.nextAnchorRect)
    }

    func testNotchWidthTiersAreMonotonicAndClampedToCanvas() {
        XCTAssertEqual(NotchWidthTier.compact.width(forNotchWidth: 180, maxWidth: 544), 372)
        XCTAssertEqual(NotchWidthTier.regular.width(forNotchWidth: 180, maxWidth: 544), 418)
        XCTAssertEqual(NotchWidthTier.wide.width(forNotchWidth: 180, maxWidth: 544), 492)

        XCTAssertEqual(NotchWidthTier.compact.width(forNotchWidth: 194, maxWidth: 544), 386)
        XCTAssertEqual(NotchWidthTier.regular.width(forNotchWidth: 194, maxWidth: 544), 422)
        XCTAssertEqual(NotchWidthTier.wide.width(forNotchWidth: 194, maxWidth: 544), 492)

        XCTAssertEqual(NotchWidthTier.compact.width(forNotchWidth: 0, maxWidth: 544), 368)
        XCTAssertEqual(NotchWidthTier.regular.width(forNotchWidth: 0, maxWidth: 544), 418)
        XCTAssertEqual(NotchWidthTier.wide.width(forNotchWidth: 0, maxWidth: 544), 492)

        XCTAssertEqual(NotchWidthTier.compact.width(forNotchWidth: 185, maxWidth: 360), 360)
        XCTAssertEqual(NotchWidthTier.regular.width(forNotchWidth: 185, maxWidth: 360), 360)
        XCTAssertEqual(NotchWidthTier.wide.width(forNotchWidth: 185, maxWidth: 360), 360)

        for notchWidth in [CGFloat(0), 160, 185, 200, 220] {
            let compact = NotchWidthTier.compact.width(forNotchWidth: notchWidth, maxWidth: 544)
            let regular = NotchWidthTier.regular.width(forNotchWidth: notchWidth, maxWidth: 544)
            let wide = NotchWidthTier.wide.width(forNotchWidth: notchWidth, maxWidth: 544)
            XCTAssertLessThan(compact, regular)
            XCTAssertLessThan(regular, wide)
        }
    }

    func testNotchElevationShadowProgressionIsStrictlyMonotonic() {
        let levels: [NotchElevation] = [.flush, .resting, .peek, .card, .sheet]
        XCTAssertEqual(NotchElevation.flush.shadowOpacity, 0)
        XCTAssertEqual(NotchElevation.flush.shadowRadius, 0)
        XCTAssertEqual(NotchElevation.flush.shadowY, 0)
        XCTAssertEqual(NotchElevation.flush.rimOpacity, 0)

        for i in 0..<(levels.count - 1) {
            XCTAssertLessThan(levels[i].shadowRadius, levels[i + 1].shadowRadius)
            XCTAssertLessThan(levels[i].shadowY, levels[i + 1].shadowY)
            XCTAssertLessThan(levels[i].rimOpacity, levels[i + 1].rimOpacity)
        }
        XCTAssertEqual(NotchElevation.sheet.rimOpacity, 0.14, accuracy: 0.0001)
    }

    func testRubberBandDamperIsMonotonicAsymptoticAndGuardsInvalidInput() {
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: 0), 0)
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: -25), 0)
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: .nan), 0)
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: .infinity), 0)
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: 40, maxStretch: 0), 0)
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: 40, resistance: -1), 0)

        let s10 = NotchRubberBand.stretch(forAccumulatedPull: 10)
        let s40 = NotchRubberBand.stretch(forAccumulatedPull: 40)
        let s120 = NotchRubberBand.stretch(forAccumulatedPull: 120)
        let s1000 = NotchRubberBand.stretch(forAccumulatedPull: 1000)

        XCTAssertGreaterThan(s10, 0)
        XCTAssertLessThan(s10, s40)
        XCTAssertLessThan(s40, s120)
        XCTAssertLessThan(s120, s1000)
        XCTAssertLessThanOrEqual(s1000, NotchRubberBand.defaultMaxStretch)
        XCTAssertGreaterThan(s1000, NotchRubberBand.defaultMaxStretch * 0.99)
    }
}

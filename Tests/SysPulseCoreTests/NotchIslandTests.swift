import CoreGraphics
import XCTest
@testable import SysPulseCore

final class NotchIslandTests: XCTestCase {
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

        var prefs = UserPreferences()
        prefs.notchIslandEnabled = true
        prefs.notchHoverToExpand = true
        prefs.notchShowCalendar = false

        let encoded = try JSONEncoder().encode(prefs)
        let roundTrip = try JSONDecoder().decode(UserPreferences.self, from: encoded)
        XCTAssertTrue(roundTrip.notchIslandEnabled)
        XCTAssertTrue(roundTrip.notchHoverToExpand)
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
        XCTAssertEqual(endingSoon.compactRemainingLabel(at: now), "<1m")
        XCTAssertEqual(SysPulseFormat.remainingMinutes(41 * 60 + 58, language: .en), "42m")
        XCTAssertEqual(SysPulseFormat.remainingMinutes(41 * 60 + 58, language: .zhHans), "42分")
        XCTAssertEqual(SysPulseFormat.remainingMinutes(72 * 60, language: .en), "1h 12m")
        XCTAssertEqual(SysPulseFormat.remainingMinutes(72 * 60, language: .zhHans), "1小时12分")
        XCTAssertEqual(SysPulseFormat.remainingMinutes(120 * 60, language: .en), "2h")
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

        // Menu bar status items far to the right (SysPulse button at x=1050) MUST remain outside (Force Touch passthrough!)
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

    func testMenuBarNotchFitTrimsTrailingItemsAndHandlesPackedMenuBarReflow() {
        // Candidate unpadded window widths for 0, 1 (CPU), 2 (CPU+RAM), 3 (CPU+RAM+BAT) items.
        let candidates: [CGFloat] = [54, 124, 190, 252]

        // 1. No overlap -> full strip kept untouched (zero padding).
        let clear = NotchSchedulePlanner.planMenuBarNotchFit(
            candidateWindowWidths: candidates,
            statusMinX: 1040,
            statusMaxX: 1292,
            notchCollapsedRightX: 1018,
            previousDecision: nil,
            previousStatusMaxX: nil
        )
        XCTAssertEqual(clear, MenuBarNotchFitDecision(keptItemCount: 3, leadingClearancePadding: 0, isAdjustedForNotch: false))

        // 2. Right ear overlaps left edge of full strip (minX=1008 < 1018+6=1024, maxX=1260):
        // Trims 1 trailing metric (Battery -> kept=2, width=190 fits cleanly in 1260-1024=236).
        let trimmed = NotchSchedulePlanner.planMenuBarNotchFit(
            candidateWindowWidths: candidates,
            statusMinX: 1008,
            statusMaxX: 1260,
            notchCollapsedRightX: 1018,
            previousDecision: nil,
            previousStatusMaxX: nil
        )
        XCTAssertEqual(trimmed, MenuBarNotchFitDecision(keptItemCount: 2, leadingClearancePadding: 0, isAdjustedForNotch: true))

        // 3A. Unpacked menu bar: macOS keeps maxX=1260 anchored -> minX shifts right to 1070 (>= 1024).
        // Holds steady at kept=2 with 0 padding (no oscillation!).
        let unpackedSteady = NotchSchedulePlanner.planMenuBarNotchFit(
            candidateWindowWidths: candidates,
            statusMinX: 1070,
            statusMaxX: 1260,
            notchCollapsedRightX: 1018,
            previousDecision: trimmed,
            previousStatusMaxX: 1260
        )
        XCTAssertEqual(unpackedSteady, MenuBarNotchFitDecision(keptItemCount: 2, leadingClearancePadding: 0, isAdjustedForNotch: true))

        // 3B. Packed 16-icon menu bar: macOS slides hidden icons in to the right of SysPulse, pulling
        // maxX left (1260 -> 1157) so minX is STILL under the ear at 967 (< 1024)!
        // Planner detects reflow, preserves kept=2 (CPU+RAM), and adds transparent leading clearance pad!
        let packedPadded = NotchSchedulePlanner.planMenuBarNotchFit(
            candidateWindowWidths: candidates,
            statusMinX: 967,
            statusMaxX: 1157,
            notchCollapsedRightX: 1018,
            previousDecision: trimmed,
            previousStatusMaxX: 1260
        )
        XCTAssertEqual(packedPadded.keptItemCount, 2)
        XCTAssertEqual(packedPadded.leadingClearancePadding, 59) // ceil((1018 + 6 + 2) - 967)
        XCTAssertTrue(packedPadded.isAdjustedForNotch)

        // 3C. Next tick after adding 59pt pad: macOS places 190+59=249pt at minX=978..maxX=1227 -> visibleMinX = 1037 (>= 1024).
        // Planner holds steady with ZERO flapping!
        let packedSteady = NotchSchedulePlanner.planMenuBarNotchFit(
            candidateWindowWidths: candidates,
            statusMinX: 978,
            statusMaxX: 1227,
            notchCollapsedRightX: 1018,
            previousDecision: packedPadded,
            previousStatusMaxX: 1157
        )
        XCTAssertEqual(packedSteady, packedPadded)

        // 4. Ear retreats (course ends -> rightX drops from 1018 to 957) -> restores full 3 items cleanly.
        let restored = NotchSchedulePlanner.planMenuBarNotchFit(
            candidateWindowWidths: candidates,
            statusMinX: 1070,
            statusMaxX: 1260,
            notchCollapsedRightX: 957,
            previousDecision: unpackedSteady,
            previousStatusMaxX: 1260
        )
        XCTAssertEqual(restored, MenuBarNotchFitDecision(keptItemCount: 3, leadingClearancePadding: 0, isAdjustedForNotch: false))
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

        // 4. Stale past alarms (>90s ago) do not burst on app launch
        let staleAlarm = CalendarEventSummary(
            id: "stale-1",
            title: "Old Alarm",
            startDate: now.addingTimeInterval(60 * 60),
            endDate: now.addingTimeInterval(120 * 60),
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
}

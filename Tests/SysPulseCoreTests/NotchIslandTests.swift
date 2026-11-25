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
        XCTAssertTrue(decodedLegacy.notchHoverToExpand)
        XCTAssertTrue(decodedLegacy.notchShowFocusPrompts)
        XCTAssertTrue(decodedLegacy.notchShowCalendar)
        XCTAssertTrue(decodedLegacy.notchShowSystemPulse)

        var prefs = UserPreferences()
        prefs.notchIslandEnabled = true
        prefs.notchHoverToExpand = false
        prefs.notchShowCalendar = false

        let encoded = try JSONEncoder().encode(prefs)
        let roundTrip = try JSONDecoder().decode(UserPreferences.self, from: encoded)
        XCTAssertTrue(roundTrip.notchIslandEnabled)
        XCTAssertFalse(roundTrip.notchHoverToExpand)
        XCTAssertFalse(roundTrip.notchShowCalendar)
    }
}

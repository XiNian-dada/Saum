import XCTest
@testable import SysPulseCore

final class NotchWeatherTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testGreetingSlotWindowsAndNextSlotRollover() {
        let cal = utcCalendar
        XCTAssertNil(WeatherGreetingSlot.activeSlot(for: date(2026, 11, 28, 5, 59), calendar: cal))
        XCTAssertEqual(WeatherGreetingSlot.activeSlot(for: date(2026, 11, 28, 6, 0), calendar: cal), .morning)
        XCTAssertEqual(WeatherGreetingSlot.activeSlot(for: date(2026, 11, 28, 11, 29), calendar: cal), .morning)
        XCTAssertEqual(WeatherGreetingSlot.activeSlot(for: date(2026, 11, 28, 11, 30), calendar: cal), .midday)
        XCTAssertEqual(WeatherGreetingSlot.activeSlot(for: date(2026, 11, 28, 14, 59), calendar: cal), .midday)
        XCTAssertEqual(WeatherGreetingSlot.activeSlot(for: date(2026, 11, 28, 15, 0), calendar: cal), .evening)
        XCTAssertEqual(WeatherGreetingSlot.activeSlot(for: date(2026, 11, 28, 16, 30), calendar: cal), .evening)
        XCTAssertEqual(WeatherGreetingSlot.activeSlot(for: date(2026, 11, 28, 22, 59), calendar: cal), .evening)
        XCTAssertNil(WeatherGreetingSlot.activeSlot(for: date(2026, 11, 28, 23, 0), calendar: cal))

        XCTAssertEqual(
            WeatherGreetingSlot.nextSlotStart(after: date(2026, 11, 28, 5, 10), calendar: cal),
            date(2026, 11, 28, 6, 0)
        )
        XCTAssertEqual(
            WeatherGreetingSlot.nextSlotStart(after: date(2026, 11, 28, 8, 30), calendar: cal),
            date(2026, 11, 28, 11, 30)
        )
        XCTAssertEqual(
            WeatherGreetingSlot.nextSlotStart(after: date(2026, 11, 28, 12, 0), calendar: cal),
            date(2026, 11, 28, 15, 0)
        )
        XCTAssertEqual(
            WeatherGreetingSlot.nextSlotStart(after: date(2026, 11, 28, 21, 0), calendar: cal),
            date(2026, 11, 29, 6, 0)
        )
    }

    func testWeatherPresenceContextBlocksLockedAsleepAndIdleUsers() {
        XCTAssertTrue(
            WeatherPresenceContext(
                isDisplayAsleep: false,
                isScreenLocked: false,
                isConsoleActive: true,
                userIdleSeconds: 12
            ).isUserVisiblyPresent
        )
        XCTAssertFalse(
            WeatherPresenceContext(
                isDisplayAsleep: true,
                isScreenLocked: false,
                isConsoleActive: true,
                userIdleSeconds: 0
            ).isUserVisiblyPresent
        )
        XCTAssertFalse(
            WeatherPresenceContext(
                isDisplayAsleep: false,
                isScreenLocked: true,
                isConsoleActive: true,
                userIdleSeconds: 0
            ).isUserVisiblyPresent
        )
        XCTAssertFalse(
            WeatherPresenceContext(
                isDisplayAsleep: false,
                isScreenLocked: false,
                isConsoleActive: false,
                userIdleSeconds: 0
            ).isUserVisiblyPresent
        )
        XCTAssertFalse(
            WeatherPresenceContext(
                isDisplayAsleep: false,
                isScreenLocked: false,
                isConsoleActive: true,
                userIdleSeconds: 600
            ).isUserVisiblyPresent
        )
    }

    func testGreetingTrackerDeduplicatesPerSlotPerDayAndPrunesHistory() {
        let cal = utcCalendar
        var tracker = WeatherGreetingTracker()
        let morning = date(2026, 11, 28, 8, 15)
        let midday = date(2026, 11, 28, 12, 30)
        let nextMorning = date(2026, 11, 29, 7, 45)

        XCTAssertEqual(tracker.shouldDeliver(for: morning, calendar: cal), .morning)
        tracker.markDelivered(slot: .morning, at: morning, calendar: cal)
        XCTAssertNil(tracker.shouldDeliver(for: date(2026, 11, 28, 9, 45), calendar: cal))
        XCTAssertEqual(tracker.shouldDeliver(for: midday, calendar: cal), .midday)
        tracker.markDelivered(slot: .midday, at: midday, calendar: cal)
        XCTAssertNil(tracker.shouldDeliver(for: midday, calendar: cal))
        XCTAssertEqual(tracker.shouldDeliver(for: nextMorning, calendar: cal), .morning)

        for dayOffset in 0..<30 {
            let d = cal.date(byAdding: .day, value: dayOffset, to: morning)!
            tracker.markDelivered(slot: .morning, at: d, calendar: cal)
        }
        XCTAssertLessThanOrEqual(tracker.deliveredKeys.count, 24)
    }

    func testOpenMeteoForecastAndGeocodingParsers() throws {
        let forecastJSON = """
        {
          "current": {
            "temperature_2m": 15.6,
            "apparent_temperature": 14.2,
            "weather_code": 1,
            "is_day": 1
          },
          "daily": {
            "temperature_2m_max": [19.4],
            "temperature_2m_min": [9.1],
            "precipitation_probability_max": [20],
            "weather_code": [2]
          }
        }
        """
        let snapshot = try XCTUnwrap(OpenMeteoParser.parseForecast(Data(forecastJSON.utf8), cityName: "Shanghai"))
        XCTAssertEqual(snapshot.roundedTemperatureC, 16)
        XCTAssertEqual(snapshot.roundedHighC, 19)
        XCTAssertEqual(snapshot.roundedLowC, 9)
        XCTAssertEqual(snapshot.precipitationProbability, 20)
        XCTAssertEqual(snapshot.condition, .partlyCloudy)
        XCTAssertTrue(snapshot.isDay)

        XCTAssertNil(OpenMeteoParser.parseForecast(Data("{}".utf8), cityName: "Bad"))
        XCTAssertNil(OpenMeteoParser.buildForecastURL(latitude: 120, longitude: 0))
        XCTAssertNotNil(OpenMeteoParser.buildForecastURL(latitude: 31.2304, longitude: 121.4737))

        let geoJSON = """
        {
          "results": [
            {"id": 1, "name": "Shanghai", "admin1": "Shanghai", "country": "China", "latitude": 31.2304, "longitude": 121.4737},
            {"id": 2, "name": "Shanghai Dup", "admin1": "Shanghai", "country": "China", "latitude": 31.2305, "longitude": 121.4736},
            {"id": 3, "name": "Beijing", "admin1": "Beijing", "country": "China", "latitude": 39.9042, "longitude": 116.4074}
          ]
        }
        """
        let cities = OpenMeteoParser.parseGeocodingResults(Data(geoJSON.utf8))
        XCTAssertEqual(cities.count, 2)
        XCTAssertEqual(cities[0].displayLabel, "Shanghai · China")
        XCTAssertEqual(cities[1].name, "Beijing")
    }

    func testWeatherGreetingComposerPrioritizesActionableAdvice() {
        let cal = utcCalendar
        let morningDate = date(2026, 11, 28, 8, 30)
        let afternoonDate = date(2026, 11, 28, 17, 15)
        let eveningDate = date(2026, 11, 28, 20, 0)

        let sunny = WeatherSnapshot(
            cityName: "上海", temperatureC: 20, apparentTemperatureC: 20,
            dailyHighC: 23, dailyLowC: 15, precipitationProbability: 10,
            condition: .clear, isDay: true
        )
        let sunnyNotice = WeatherGreetingComposer.compose(snapshot: sunny, slot: .morning, at: morningDate, calendar: cal, language: .zhHans)
        XCTAssertEqual(sunnyNotice.tone, .pleasant)
        XCTAssertTrue(sunnyNotice.greeting.contains("早上好"))
        XCTAssertTrue(sunnyNotice.advice.contains("不错"))

        let cold = WeatherSnapshot(
            cityName: "北京", temperatureC: 4, apparentTemperatureC: 2,
            dailyHighC: 8, dailyLowC: -1, precipitationProbability: 10,
            condition: .clear, isDay: true
        )
        let coldNotice = WeatherGreetingComposer.compose(snapshot: cold, slot: .morning, at: morningDate, calendar: cal, language: .zhHans)
        XCTAssertEqual(coldNotice.tone, .cold)
        XCTAssertTrue(coldNotice.advice.contains("穿厚点"))

        let rainy = WeatherSnapshot(
            cityName: "上海", temperatureC: 14, apparentTemperatureC: 13,
            dailyHighC: 16, dailyLowC: 10, precipitationProbability: 80,
            condition: .rain, isDay: true
        )
        let rainyAfternoon = WeatherGreetingComposer.compose(snapshot: rainy, slot: .evening, at: afternoonDate, calendar: cal, language: .zhHans)
        XCTAssertEqual(rainyAfternoon.tone, .rain)
        XCTAssertEqual(rainyAfternoon.greeting, "下午好")
        XCTAssertTrue(rainyAfternoon.advice.contains("带伞"))

        let calmEvening = WeatherGreetingComposer.compose(snapshot: sunny, slot: .evening, at: eveningDate, calendar: cal, language: .en)
        XCTAssertEqual(calmEvening.greeting, "Good evening")
        XCTAssertEqual(calmEvening.tone, .pleasant)
    }

    func testPreferencesDefaultWeatherGreetingOffAndManualMode() throws {
        let legacyJSON = Data("{\"notchIslandEnabled\":true}".utf8)
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        XCTAssertFalse(decoded.notchShowWeatherGreeting)
        XCTAssertEqual(decoded.weatherLocationMode, .manual)
        XCTAssertNil(decoded.weatherManualCity)
    }
}

import XCTest
@testable import SaumCore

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

    func testCityGridQuantizationRemovesPreciseCoordinatesAndIsIdempotent() {
        let coordinates = WeatherCoordinatePrivacy.quantizeToCityGrid(latitude: 37.7749295, longitude: -122.4194155)
        XCTAssertEqual(coordinates.latitude, 37.75)
        XCTAssertEqual(coordinates.longitude, -122.40)
        let repeated = WeatherCoordinatePrivacy.quantizeToCityGrid(latitude: coordinates.latitude, longitude: coordinates.longitude)
        XCTAssertEqual(repeated.latitude, coordinates.latitude)
        XCTAssertEqual(repeated.longitude, coordinates.longitude)
    }

    func testCityGridQuantizationClampsCoordinatesAndNormalizesSignedZero() {
        let upper = WeatherCoordinatePrivacy.quantizeToCityGrid(latitude: 95, longitude: -185)
        XCTAssertEqual(upper.latitude, 90)
        XCTAssertEqual(upper.longitude, -180)
        let lower = WeatherCoordinatePrivacy.quantizeToCityGrid(latitude: -95, longitude: 185)
        XCTAssertEqual(lower.latitude, -90)
        XCTAssertEqual(lower.longitude, 180)
        let zero = WeatherCoordinatePrivacy.quantizeToCityGrid(latitude: -0.001, longitude: -0.0)
        XCTAssertEqual(zero.latitude, 0)
        XCTAssertEqual(zero.longitude, 0)
        XCTAssertEqual(zero.latitude.sign, .plus)
        XCTAssertEqual(zero.longitude.sign, .plus)
    }

    func testForecastURLAlwaysUsesCityGridWithTwoDecimalPlaces() throws {
        for (latitude, longitude, expectedLatitude, expectedLongitude) in [
            (37.7749295, -122.4194155, "37.75", "-122.40"),
            (31.2304, 121.4737, "31.25", "121.45"),
            (90, -180, "90.00", "-180.00"),
            (-90, 180, "-90.00", "180.00"),
            (-0.001, -0.0, "0.00", "0.00")
        ] {
            let url = try XCTUnwrap(OpenMeteoParser.buildForecastURL(latitude: latitude, longitude: longitude))
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let items = try XCTUnwrap(components.queryItems)
            XCTAssertEqual(items.first { $0.name == "latitude" }?.value, expectedLatitude)
            XCTAssertEqual(items.first { $0.name == "longitude" }?.value, expectedLongitude)
        }
        XCTAssertNil(OpenMeteoParser.buildForecastURL(latitude: 95, longitude: -185))
        XCTAssertNil(OpenMeteoParser.buildForecastURL(latitude: .nan, longitude: 0))
        XCTAssertNil(OpenMeteoParser.buildForecastURL(latitude: 0, longitude: .infinity))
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
        XCTAssertEqual(decoded.weatherGreetingCadence, .threeTimesDaily)
        XCTAssertTrue(decoded.notchWeatherChangeAlerts)
        XCTAssertNil(decoded.weatherManualCity)

        var custom = decoded
        custom.weatherGreetingCadence = .hourly
        custom.notchWeatherChangeAlerts = false
        let encoded = try JSONEncoder().encode(custom)
        let roundTrip = try JSONDecoder().decode(UserPreferences.self, from: encoded)
        XCTAssertEqual(roundTrip.weatherGreetingCadence, .hourly)
        XCTAssertFalse(roundTrip.notchWeatherChangeAlerts)
    }

    func testHourlyCadenceAndChangeCheckBoundariesRespectQuietHours() {
        let cal = utcCalendar
        XCTAssertNil(WeatherGreetingSlot.hourlyDeliveryKey(for: date(2026, 11, 29, 5, 59), calendar: cal))
        XCTAssertEqual(WeatherGreetingSlot.hourlyDeliveryKey(for: date(2026, 11, 29, 6, 0), calendar: cal), "2026-11-29:h06")
        XCTAssertEqual(WeatherGreetingSlot.hourlyDeliveryKey(for: date(2026, 11, 29, 13, 42), calendar: cal), "2026-11-29:h13")
        XCTAssertNil(WeatherGreetingSlot.hourlyDeliveryKey(for: date(2026, 11, 29, 23, 0), calendar: cal))

        // Hourly cadence wakes on next whole hour inside 06:00..<23:00 and rolls to tomorrow 06:00 after 22:00
        XCTAssertEqual(
            WeatherGreetingSlot.nextCheckBoundary(after: date(2026, 11, 29, 12, 55), cadence: .hourly, changeAlertsEnabled: false, calendar: cal),
            date(2026, 11, 29, 13, 0)
        )
        XCTAssertEqual(
            WeatherGreetingSlot.nextCheckBoundary(after: date(2026, 11, 29, 22, 10), cadence: .hourly, changeAlertsEnabled: true, calendar: cal),
            date(2026, 11, 30, 6, 0)
        )
        // Three-times-daily without change alerts skips intermediate hours
        XCTAssertEqual(
            WeatherGreetingSlot.nextCheckBoundary(after: date(2026, 11, 29, 8, 10), cadence: .threeTimesDaily, changeAlertsEnabled: false, calendar: cal),
            date(2026, 11, 29, 11, 30)
        )
        // Three-times-daily WITH change alerts wakes at 09:00 for silent check, and still honors 11:30 midday slot
        XCTAssertEqual(
            WeatherGreetingSlot.nextCheckBoundary(after: date(2026, 11, 29, 8, 10), cadence: .threeTimesDaily, changeAlertsEnabled: true, calendar: cal),
            date(2026, 11, 29, 9, 0)
        )
        XCTAssertEqual(
            WeatherGreetingSlot.nextCheckBoundary(after: date(2026, 11, 29, 11, 5), cadence: .threeTimesDaily, changeAlertsEnabled: true, calendar: cal),
            date(2026, 11, 29, 11, 30)
        )

        // Hourly tracker deduplicates within the same hour and advances cleanly on the next hour
        var tracker = WeatherGreetingTracker()
        let first = tracker.pendingDelivery(for: date(2026, 11, 29, 13, 5), cadence: .hourly, calendar: cal)
        XCTAssertEqual(first?.slot, .midday)
        XCTAssertEqual(first?.key, "2026-11-29:h13")
        tracker.markDelivered(key: first!.key)
        XCTAssertNil(tracker.pendingDelivery(for: date(2026, 11, 29, 13, 55), cadence: .hourly, calendar: cal))
        let second = tracker.pendingDelivery(for: date(2026, 11, 29, 14, 1), cadence: .hourly, calendar: cal)
        XCTAssertEqual(second?.key, "2026-11-29:h14")
    }

    func testWeatherChangeDetectorAndCooldownAndHourlyForecastParsing() throws {
        let hourlyJSON = """
        {
          "current": {
            "time": "2026-11-29T13:15",
            "temperature_2m": 20.0,
            "apparent_temperature": 19.5,
            "weather_code": 2,
            "is_day": 1
          },
          "hourly": {
            "time": ["2026-11-29T12:00", "2026-11-29T13:00", "2026-11-29T14:00", "2026-11-29T15:00"],
            "precipitation_probability": [10, 15, 35, 75],
            "weather_code": [1, 2, 3, 61]
          },
          "daily": {
            "temperature_2m_max": [22.0],
            "temperature_2m_min": [13.0],
            "precipitation_probability_max": [75],
            "weather_code": [61]
          }
        }
        """
        let parsed = try XCTUnwrap(OpenMeteoParser.parseForecast(Data(hourlyJSON.utf8), cityName: "Shanghai"))
        XCTAssertEqual(parsed.upcomingPrecipitationProbability, 75)
        XCTAssertEqual(parsed.upcomingCondition, .rain)

        let baseline = WeatherSnapshot(
            cityName: "上海", temperatureC: 21, apparentTemperatureC: 21,
            dailyHighC: 23, dailyLowC: 14, precipitationProbability: 15,
            condition: .partlyCloudy, isDay: true,
            upcomingPrecipitationProbability: 15, upcomingCondition: .partlyCloudy
        )
        // Steady mild weather and normal warming never trigger an alert
        let steady = WeatherSnapshot(
            cityName: "上海", temperatureC: 23, apparentTemperatureC: 23,
            dailyHighC: 24, dailyLowC: 14, precipitationProbability: 20,
            condition: .cloudy, isDay: true,
            upcomingPrecipitationProbability: 25, upcomingCondition: .cloudy
        )
        XCTAssertNil(WeatherChangeDetector.detect(previous: nil, current: parsed))
        XCTAssertNil(WeatherChangeDetector.detect(previous: baseline, current: steady))

        // Approaching rain from hourly lookahead triggers rainApproaching
        XCTAssertEqual(WeatherChangeDetector.detect(previous: baseline, current: parsed), .rainApproaching)

        // Thunderstorm takes highest priority
        let storm = WeatherSnapshot(
            cityName: "上海", temperatureC: 19, apparentTemperatureC: 18,
            dailyHighC: 22, dailyLowC: 14, precipitationProbability: 90,
            condition: .cloudy, isDay: true,
            upcomingPrecipitationProbability: 90, upcomingCondition: .thunderstorm
        )
        XCTAssertEqual(WeatherChangeDetector.detect(previous: baseline, current: storm), .stormApproaching)

        // Sharp temperature drop (>= 5C) triggers sharpTempDrop
        let dropped = WeatherSnapshot(
            cityName: "上海", temperatureC: 15, apparentTemperatureC: 14,
            dailyHighC: 22, dailyLowC: 12, precipitationProbability: 10,
            condition: .cloudy, isDay: true,
            upcomingPrecipitationProbability: 10, upcomingCondition: .cloudy
        )
        XCTAssertEqual(WeatherChangeDetector.detect(previous: baseline, current: dropped), .sharpTempDrop(degrees: 6))

        // 3-hour cooldown blocks repeat alert in same bucket, allows distinct bucket, and resets after 3 hours
        var alertTracker = WeatherChangeAlertTracker()
        let t0 = date(2026, 11, 29, 13, 0)
        XCTAssertTrue(alertTracker.shouldAlert(.rainApproaching, at: t0))
        alertTracker.markAlerted(.rainApproaching, at: t0)
        XCTAssertFalse(alertTracker.shouldAlert(.rainApproaching, at: t0.addingTimeInterval(3600)))
        XCTAssertTrue(alertTracker.shouldAlert(.stormApproaching, at: t0.addingTimeInterval(3600)))
        XCTAssertTrue(alertTracker.shouldAlert(.rainApproaching, at: t0.addingTimeInterval(3 * 3600)))

        // Composed hourly & change alert cards stay concise and localized
        let hourlyCard = WeatherGreetingComposer.composeHourly(
            snapshot: steady, slot: .midday, at: date(2026, 11, 29, 14, 0), calendar: utcCalendar, language: .zhHans
        )
        XCTAssertEqual(hourlyCard.greeting, "14:00")

        let dropCard = WeatherGreetingComposer.composeChangeAlert(
            .sharpTempDrop(degrees: 6), snapshot: dropped, slot: .evening, language: .zhHans
        )
        XCTAssertEqual(dropCard.tone, .cold)
        XCTAssertTrue(dropCard.advice.contains("6°"))
    }
}

import Foundation

/// Standard meteorological buckets mapped from Open-Meteo WMO weather interpretation codes.
public enum WeatherCondition: String, Codable, Sendable, Equatable {
    case clear
    case partlyCloudy
    case cloudy
    case fog
    case drizzle
    case rain
    case snow
    case thunderstorm

    public static func fromWMOCode(_ code: Int) -> WeatherCondition {
        switch code {
        case 0: return .clear
        case 1, 2: return .partlyCloudy
        case 3: return .cloudy
        case 45, 48: return .fog
        case 51, 53, 55, 56, 57: return .drizzle
        case 61, 63, 65, 66, 67, 80, 81, 82: return .rain
        case 71, 73, 75, 77, 85, 86: return .snow
        case 95, 96, 99: return .thunderstorm
        default: return .cloudy
        }
    }

    public func symbolName(isDay: Bool) -> String {
        switch self {
        case .clear: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case .partlyCloudy: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case .cloudy: return "cloud.fill"
        case .fog: return "cloud.fog.fill"
        case .drizzle: return "cloud.drizzle.fill"
        case .rain: return "cloud.rain.fill"
        case .snow: return "cloud.snow.fill"
        case .thunderstorm: return "cloud.bolt.rain.fill"
        }
    }

    public var isWet: Bool {
        self == .drizzle || self == .rain || self == .thunderstorm
    }
}

/// City-level privacy shared by automatic location intake and every forecast request.
public enum WeatherCoordinatePrivacy {
    /// Clamps to geographic bounds, rounds to a fixed 0.05° grid (~5.5 km latitude), and normalizes signed zero.
    public static func quantizeToCityGrid(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
        func quantize(_ value: Double, limit: Double) -> Double {
            let clamped = min(max(value, -limit), limit)
            let rounded = (clamped * 20).rounded() / 20
            return rounded == 0 ? 0 : rounded
        }
        return (quantize(latitude, limit: 90), quantize(longitude, limit: 180))
    }
}

/// Pure URL builders and strict JSON parsers for Open-Meteo (zero API key, HTTPS-only).
public enum OpenMeteoParser {
    public static func buildForecastURL(latitude: Double, longitude: Double) -> URL? {
        guard latitude.isFinite, longitude.isFinite,
              (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else {
            return nil
        }
        let coordinates = WeatherCoordinatePrivacy.quantizeToCityGrid(latitude: latitude, longitude: longitude)
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.open-meteo.com"
        components.path = "/v1/forecast"
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), coordinates.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), coordinates.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day"),
            URLQueryItem(name: "hourly", value: "precipitation_probability,weather_code"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,precipitation_probability_max,weather_code"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "1")
        ]
        return components.url
    }

    public static func buildGeocodingURL(query: String, language: AppLanguage) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let langCode = AppLanguage.resolveCode(for: language) == "zh-Hans" ? "zh" : "en"
        var components = URLComponents()
        components.scheme = "https"
        components.host = "geocoding-api.open-meteo.com"
        components.path = "/v1/search"
        components.queryItems = [
            URLQueryItem(name: "name", value: String(trimmed.prefix(80))),
            URLQueryItem(name: "count", value: "6"),
            URLQueryItem(name: "language", value: langCode),
            URLQueryItem(name: "format", value: "json")
        ]
        return components.url
    }

    public static func parseForecast(_ data: Data, cityName: String, fetchedAt: Date = Date()) -> WeatherSnapshot? {
        struct Response: Decodable {
            struct Current: Decodable {
                let time: String?
                let temperature_2m: Double
                let apparent_temperature: Double?
                let weather_code: Int
                let is_day: Int?
            }
            struct Hourly: Decodable {
                let time: [String]?
                let precipitation_probability: [Int?]?
                let weather_code: [Int?]?
            }
            struct Daily: Decodable {
                let temperature_2m_max: [Double]?
                let temperature_2m_min: [Double]?
                let precipitation_probability_max: [Int?]?
                let weather_code: [Int]?
            }
            let current: Current
            let hourly: Hourly?
            let daily: Daily?
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            return nil
        }
        let temp = decoded.current.temperature_2m
        guard temp.isFinite, (-90.0...65.0).contains(temp) else { return nil }
        let apparent = decoded.current.apparent_temperature.flatMap { $0.isFinite ? $0 : nil } ?? temp
        let high = decoded.daily?.temperature_2m_max?.first.flatMap { $0.isFinite ? $0 : nil } ?? temp
        let low = decoded.daily?.temperature_2m_min?.first.flatMap { $0.isFinite ? $0 : nil } ?? temp
        let precip = decoded.daily?.precipitation_probability_max?.first.flatMap { $0 } ?? 0
        let currentCond = WeatherCondition.fromWMOCode(decoded.current.weather_code)
        let dailyCond = decoded.daily?.weather_code?.first.map(WeatherCondition.fromWMOCode) ?? currentCond
        let isDay = (decoded.current.is_day ?? 1) != 0

        let upcoming = upcomingForecast(
            currentTime: decoded.current.time,
            hourlyTimes: decoded.hourly?.time,
            probabilities: decoded.hourly?.precipitation_probability,
            weatherCodes: decoded.hourly?.weather_code
        )

        return WeatherSnapshot(
            cityName: cityName.trimmingCharacters(in: .whitespacesAndNewlines),
            temperatureC: temp,
            apparentTemperatureC: apparent,
            dailyHighC: high,
            dailyLowC: low,
            precipitationProbability: precip,
            condition: currentCond,
            dailyCondition: dailyCond,
            isDay: isDay,
            fetchedAt: fetchedAt,
            upcomingPrecipitationProbability: upcoming.precipitationProbability,
            upcomingCondition: upcoming.condition
        )
    }

    private static func upcomingForecast(
        currentTime: String?,
        hourlyTimes: [String]?,
        probabilities: [Int?]?,
        weatherCodes: [Int?]?
    ) -> (precipitationProbability: Int?, condition: WeatherCondition?) {
        guard let currentTime, currentTime.count >= 13, let hourlyTimes,
              let baseIndex = hourlyTimes.firstIndex(where: { $0.hasPrefix(String(currentTime.prefix(13))) }) else {
            return (nil, nil)
        }
        let firstForecastIndex = baseIndex + 1
        guard firstForecastIndex < hourlyTimes.count else { return (nil, nil) }
        let nextIndices = firstForecastIndex..<min(hourlyTimes.count, firstForecastIndex + 2)
        let precipitation = probabilities?.enumerated()
            .compactMap { nextIndices.contains($0.offset) ? $0.element : nil }
            .max()
        let condition = weatherCodes?.enumerated()
            .compactMap { index, code in
                guard nextIndices.contains(index), let code else { return nil }
                return WeatherCondition.fromWMOCode(code)
            }
            .reduce(nil as WeatherCondition?) { moreSevereCondition($0, $1) }
        return (precipitation, condition)
    }

    private static func moreSevereCondition(_ lhs: WeatherCondition?, _ rhs: WeatherCondition) -> WeatherCondition {
        guard let lhs else { return rhs }
        func rank(_ c: WeatherCondition) -> Int {
            switch c {
            case .thunderstorm: return 7
            case .snow: return 6
            case .rain: return 5
            case .drizzle: return 4
            case .fog: return 3
            case .cloudy: return 2
            case .partlyCloudy: return 1
            case .clear: return 0
            }
        }
        return rank(rhs) > rank(lhs) ? rhs : lhs
    }

    public static func parseGeocodingResults(_ data: Data) -> [SavedWeatherCity] {
        struct Response: Decodable {
            struct Entry: Decodable {
                let id: Int?
                let name: String
                let admin1: String?
                let country: String?
                let latitude: Double
                let longitude: Double
            }
            let results: [Entry]?
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let results = decoded.results else {
            return []
        }

        var seen: Set<String> = []
        var cities: [SavedWeatherCity] = []
        cities.reserveCapacity(results.count)
        for entry in results {
            let cleanName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty,
                  entry.latitude.isFinite, entry.longitude.isFinite,
                  (-90.0...90.0).contains(entry.latitude), (-180.0...180.0).contains(entry.longitude) else {
                continue
            }
            let coordKey = String(format: "%.2f,%.2f", entry.latitude, entry.longitude)
            guard seen.insert(coordKey).inserted else { continue }
            cities.append(
                SavedWeatherCity(
                    id: entry.id.map(String.init) ?? coordKey,
                    name: cleanName,
                    admin1: entry.admin1?.trimmingCharacters(in: .whitespacesAndNewlines),
                    country: entry.country?.trimmingCharacters(in: .whitespacesAndNewlines),
                    latitude: entry.latitude,
                    longitude: entry.longitude
                )
            )
        }
        return cities
    }
}

/// Guarantees at most one greeting per (day, slot/hour) and bounds persisted delivery history.
public struct WeatherGreetingTracker: Sendable, Equatable {
    private static let maxStoredKeys = 24
    public private(set) var deliveredKeys: [String]

    public init(deliveredKeys: [String] = []) {
        self.deliveredKeys = Array(deliveredKeys.suffix(Self.maxStoredKeys))
    }

    public func shouldDeliver(for date: Date, calendar: Calendar = .current) -> WeatherGreetingSlot? {
        pendingDelivery(for: date, cadence: .threeTimesDaily, calendar: calendar)?.slot
    }

    /// Returns the due `(slot, deduplicationKey)` for the active greeting cadence, or `nil` if already delivered or in quiet hours.
    public func pendingDelivery(
        for date: Date,
        cadence: WeatherGreetingCadence,
        calendar: Calendar = .current
    ) -> (slot: WeatherGreetingSlot, key: String)? {
        guard let slot = WeatherGreetingSlot.activeSlot(for: date, calendar: calendar) else {
            return nil
        }
        let key: String
        switch cadence {
        case .threeTimesDaily:
            key = WeatherGreetingSlot.deliveryKey(for: date, slot: slot, calendar: calendar)
        case .hourly:
            guard let hourlyKey = WeatherGreetingSlot.hourlyDeliveryKey(for: date, calendar: calendar) else {
                return nil
            }
            key = hourlyKey
        }
        return deliveredKeys.contains(key) ? nil : (slot, key)
    }

    @discardableResult
    public mutating func markDelivered(slot: WeatherGreetingSlot, at date: Date, calendar: Calendar = .current) -> String {
        let key = WeatherGreetingSlot.deliveryKey(for: date, slot: slot, calendar: calendar)
        markDelivered(key: key)
        return key
    }

    public mutating func markDelivered(key: String) {
        if !deliveredKeys.contains(key) {
            deliveredKeys.append(key)
            if deliveredKeys.count > Self.maxStoredKeys {
                deliveredKeys.removeFirst(deliveredKeys.count - Self.maxStoredKeys)
            }
        }
    }
}

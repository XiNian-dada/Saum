import AppKit
import CoreLocation
import Foundation
import OSLog
import SysPulseCore

/// Coarse location permission status exposed to Settings for optional automatic weather lookup.
public enum WeatherLocationAccessStatus: String, Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
}

/// Zero-polling daily weather greeting monitor.
/// Fires at most once per daily slot (morning / midday / afternoon-evening) on system wake,
/// screen unlock, app launch, or exact single-shot slot boundary transitions — ~3 lightweight
/// HTTPS requests per day max, with zero background timers when disabled or outside slots.
@MainActor
final class NotchWeatherMonitor {
    static let log = Logger(subsystem: "com.bernard.SysPulse", category: "NotchWeather")

    private static let deliveredSlotsKey = "SysPulse.weatherDeliveredSlots"
    private static let forecastCacheTTL: TimeInterval = 2 * 3600
    private static let manualRefreshCacheTTL: TimeInterval = 5 * 60
    private static let autoLocationCacheTTL: TimeInterval = 6 * 3600
    private static let maxResponseBytes = 64 * 1024

    var onGreetingReady: ((WeatherGreetingNotice) -> Void)?
    var onLocationAccessChanged: ((WeatherLocationAccessStatus) -> Void)?
    var onDetectedCityChanged: ((String?) -> Void)?

    private let urlSession: URLSession
    private var language: AppLanguage
    private var locationMode: WeatherLocationMode = .manual
    private var manualCity: SavedWeatherCity?
    private var isRunning = false

    private var tracker: WeatherGreetingTracker
    private var cachedForecast: (coordKey: String, snapshot: WeatherSnapshot)?
    private var cachedAutoCity: (city: SavedWeatherCity, resolvedAt: Date)?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var startupTask: Task<Void, Never>?
    private var wakeEvalTask: Task<Void, Never>?
    private var nextSlotTask: Task<Void, Never>?
    private var activeFetchTask: Task<Void, Never>?

    private var locationManager: CLLocationManager?
    private var locationDelegate: LocationDelegateBridge?
    private var locationContinuation: CheckedContinuation<CLLocation?, Never>?
    private var locationTimeoutTask: Task<Void, Never>?

    init(language: AppLanguage) {
        self.language = language
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 12
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.waitsForConnectivity = false
        self.urlSession = URLSession(configuration: config)
        let savedKeys = UserDefaults.standard.stringArray(forKey: Self.deliveredSlotsKey) ?? []
        self.tracker = WeatherGreetingTracker(deliveredKeys: savedKeys)
    }

    // MARK: - Configuration & Lifecycle

    func updateConfiguration(
        mode: WeatherLocationMode,
        manualCity: SavedWeatherCity?,
        language: AppLanguage
    ) {
        let modeChanged = self.locationMode != mode
        let cityChanged = self.manualCity != manualCity
        let languageChanged = self.language != language
        self.locationMode = mode
        self.manualCity = manualCity
        self.language = language

        if modeChanged || cityChanged {
            cachedForecast = nil
        }
        if languageChanged {
            cachedAutoCity = nil
        }
        if mode == .automatic {
            publishLocationStatus()
        }
        if isRunning && (modeChanged || (mode == .manual && cityChanged && manualCity != nil)) {
            evaluateSchedule(forceDeliver: false)
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let savedKeys = UserDefaults.standard.stringArray(forKey: Self.deliveredSlotsKey) ?? []
        tracker = WeatherGreetingTracker(deliveredKeys: savedKeys)
        publishLocationStatus()
        installWakeAndUnlockObservers()
        scheduleNextSlotBoundary()

        startupTask?.cancel()
        startupTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2600))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.evaluateSchedule(forceDeliver: false)
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        startupTask?.cancel()
        startupTask = nil
        wakeEvalTask?.cancel()
        wakeEvalTask = nil
        nextSlotTask?.cancel()
        nextSlotTask = nil
        activeFetchTask?.cancel()
        activeFetchTask = nil
        cancelInFlightLocationRequest()
        removeObservers()
    }

    func refreshLocationStatus() {
        publishLocationStatus()
    }

    func requestLocationAccess() {
        let manager = ensureLocationManager()
        let status = Self.mapAuthorizationStatus(manager.authorizationStatus)
        onLocationAccessChanged?(status)
        switch status {
        case .denied:
            SystemActions.openLocationPrivacySettings()
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorized:
            if isRunning {
                evaluateSchedule(forceDeliver: false)
            }
        }
    }

    /// Explicit user-triggered weather fetch ("Fetch Now" in Settings) that always shows the
    /// current weather greeting card regardless of daily slot deduplication.
    func refreshNow() {
        activeFetchTask?.cancel()
        activeFetchTask = Task { [weak self] in
            guard let self else { return }
            await self.performFetchAndDeliver(forceDeliver: true)
        }
    }

    /// Searches global cities via Open-Meteo Geocoding (HTTPS-only, zero API key, 64 KB cap).
    func searchCities(query: String, language: AppLanguage) async -> [SavedWeatherCity] {
        guard let url = OpenMeteoParser.buildGeocodingURL(query: query, language: language) else {
            return []
        }
        guard let data = await fetchBoundedData(from: url) else {
            return []
        }
        return OpenMeteoParser.parseGeocodingResults(data)
    }

    // MARK: - Event-Driven Scheduling (Zero Polling)

    private func installWakeAndUnlockObservers() {
        removeObservers()
        let wsNC = NSWorkspace.shared.notificationCenter
        let wakeNames: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification
        ]
        for name in wakeNames {
            let obs = wsNC.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSystemWakeOrUnlock(delayMs: 2200)
                }
            }
            workspaceObservers.append(obs)
        }

        let dnc = DistributedNotificationCenter.default()
        let unlockObs = dnc.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWakeOrUnlock(delayMs: 1400)
            }
        }
        distributedObservers.append(unlockObs)
    }

    private func removeObservers() {
        let wsNC = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsNC.removeObserver(obs)
        }
        workspaceObservers.removeAll(keepingCapacity: false)

        let dnc = DistributedNotificationCenter.default()
        for obs in distributedObservers {
            dnc.removeObserver(obs)
        }
        distributedObservers.removeAll(keepingCapacity: false)
    }

    private func handleSystemWakeOrUnlock(delayMs: Int) {
        guard isRunning else { return }
        scheduleNextSlotBoundary()
        wakeEvalTask?.cancel()
        wakeEvalTask = Task { [weak self] in
            // Wait briefly after wake/unlock so Wi-Fi/DNS settles and the desktop finishes waking.
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.evaluateSchedule(forceDeliver: false)
        }
    }

    private func scheduleNextSlotBoundary() {
        nextSlotTask?.cancel()
        nextSlotTask = nil
        guard isRunning else { return }
        let now = Date()
        let nextBoundary = WeatherGreetingSlot.nextSlotStart(after: now)
        let delaySeconds = max(5.0, nextBoundary.timeIntervalSince(now) + 2.0)
        // Sleep cleanly until the next daily slot start (re-armed on wake/unlock to stay accurate across sleep).
        nextSlotTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.scheduleNextSlotBoundary()
            self.evaluateSchedule(forceDeliver: false)
        }
    }

    private func evaluateSchedule(forceDeliver: Bool) {
        guard isRunning || forceDeliver else { return }
        let now = Date()
        if !forceDeliver {
            guard tracker.shouldDeliver(for: now) != nil else { return }
        }
        guard activeFetchTask == nil else { return }
        activeFetchTask = Task { [weak self] in
            guard let self else { return }
            await self.performFetchAndDeliver(forceDeliver: forceDeliver)
        }
    }

    private func performFetchAndDeliver(forceDeliver: Bool) async {
        defer { activeFetchTask = nil }
        let now = Date()
        let activeSlot = WeatherGreetingSlot.activeSlot(for: now)
        let targetSlot: WeatherGreetingSlot
        if let activeSlot {
            if !forceDeliver && tracker.shouldDeliver(for: now) == nil {
                return
            }
            targetSlot = activeSlot
        } else if forceDeliver {
            targetSlot = Self.fallbackSlotForManualFetch(at: now)
        } else {
            return
        }

        guard let targetCity = await resolveTargetCity() else { return }
        guard !Task.isCancelled else { return }

        let coordKey = String(format: "%.2f,%.2f", targetCity.latitude, targetCity.longitude)
        let maxAge = forceDeliver ? Self.manualRefreshCacheTTL : Self.forecastCacheTTL

        let snapshot: WeatherSnapshot
        if let cached = cachedForecast,
           cached.coordKey == coordKey,
           now.timeIntervalSince(cached.snapshot.fetchedAt) <= maxAge {
            snapshot = WeatherSnapshot(
                cityName: targetCity.name.isEmpty ? cached.snapshot.cityName : targetCity.name,
                temperatureC: cached.snapshot.temperatureC,
                apparentTemperatureC: cached.snapshot.apparentTemperatureC,
                dailyHighC: cached.snapshot.dailyHighC,
                dailyLowC: cached.snapshot.dailyLowC,
                precipitationProbability: cached.snapshot.precipitationProbability,
                condition: cached.snapshot.condition,
                dailyCondition: cached.snapshot.dailyCondition,
                isDay: cached.snapshot.isDay,
                fetchedAt: cached.snapshot.fetchedAt
            )
        } else {
            guard let fetched = await fetchForecast(for: targetCity) else { return }
            guard !Task.isCancelled else { return }
            cachedForecast = (coordKey, fetched)
            snapshot = fetched
        }

        if let activeSlot {
            tracker.markDelivered(slot: activeSlot, at: now)
            UserDefaults.standard.set(tracker.deliveredKeys, forKey: Self.deliveredSlotsKey)
        }

        let notice = WeatherGreetingComposer.compose(
            snapshot: snapshot,
            slot: targetSlot,
            at: now,
            language: language
        )
        Self.log.notice("Delivering weather greeting slot=\(targetSlot.rawValue, privacy: .public) tempC=\(snapshot.roundedTemperatureC)")
        onGreetingReady?(notice)
    }

    private static func fallbackSlotForManualFetch(at date: Date, calendar: Calendar = .current) -> WeatherGreetingSlot {
        let hour = calendar.component(.hour, from: date)
        if hour >= 5 && hour < 11 {
            return .morning
        }
        if hour >= 11 && hour < 16 {
            return .midday
        }
        return .evening
    }

    // MARK: - Location Resolution (Manual City or Opt-In Coarse CoreLocation)

    private func resolveTargetCity() async -> SavedWeatherCity? {
        switch locationMode {
        case .manual:
            return manualCity
        case .automatic:
            let manager = ensureLocationManager()
            let status = Self.mapAuthorizationStatus(manager.authorizationStatus)
            onLocationAccessChanged?(status)
            guard status == .authorized else { return nil }

            let now = Date()
            if let cached = cachedAutoCity, now.timeIntervalSince(cached.resolvedAt) <= Self.autoLocationCacheTTL {
                onDetectedCityChanged?(cached.city.name)
                return cached.city
            }

            guard let location = await requestSingleCoarseLocation(using: manager) else {
                return cachedAutoCity?.city
            }
            guard !Task.isCancelled else { return nil }

            let cityName = await reverseGeocodeCityName(for: location) ?? ""
            let resolved = SavedWeatherCity(
                name: cityName,
                latitude: location.coordinate.latitude,
                longitude: location.coordinate.longitude
            )
            cachedAutoCity = (resolved, Date())
            if !cityName.isEmpty {
                onDetectedCityChanged?(cityName)
            }
            return resolved
        }
    }

    private func ensureLocationManager() -> CLLocationManager {
        if let existing = locationManager {
            return existing
        }
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = 3000
        let delegate = LocationDelegateBridge(
            onAuthorizationChange: { [weak self] status in
                self?.handleAuthorizationChange(status)
            },
            onLocationResolved: { [weak self] location in
                self?.finishLocationRequest(with: location)
            }
        )
        manager.delegate = delegate
        self.locationDelegate = delegate
        self.locationManager = manager
        return manager
    }

    private func publishLocationStatus() {
        let status: WeatherLocationAccessStatus
        if let manager = locationManager {
            status = Self.mapAuthorizationStatus(manager.authorizationStatus)
        } else {
            let manager = ensureLocationManager()
            status = Self.mapAuthorizationStatus(manager.authorizationStatus)
        }
        onLocationAccessChanged?(status)
    }

    private static func mapAuthorizationStatus(_ status: CLAuthorizationStatus) -> WeatherLocationAccessStatus {
        switch status {
        case .authorizedAlways:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted:
            return .denied
        @unknown default:
            return .denied
        }
    }

    private func handleAuthorizationChange(_ rawStatus: CLAuthorizationStatus) {
        let mapped = Self.mapAuthorizationStatus(rawStatus)
        onLocationAccessChanged?(mapped)
        if mapped == .authorized && isRunning && locationMode == .automatic {
            evaluateSchedule(forceDeliver: false)
        } else if mapped == .denied {
            finishLocationRequest(with: nil)
        }
    }

    private func requestSingleCoarseLocation(using manager: CLLocationManager) async -> CLLocation? {
        cancelInFlightLocationRequest()
        return await withCheckedContinuation { continuation in
            locationContinuation = continuation
            locationTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled else { return }
                self?.finishLocationRequest(with: nil)
            }
            manager.requestLocation()
        }
    }

    private func finishLocationRequest(with location: CLLocation?) {
        locationTimeoutTask?.cancel()
        locationTimeoutTask = nil
        if let continuation = locationContinuation {
            locationContinuation = nil
            continuation.resume(returning: location)
        }
    }

    private func cancelInFlightLocationRequest() {
        locationManager?.stopUpdatingLocation()
        finishLocationRequest(with: nil)
    }

    private func reverseGeocodeCityName(for location: CLLocation) async -> String? {
        let locale = Locale(identifier: AppLanguage.resolveCode(for: language))
        let geocoder = CLGeocoder()
        return await withCheckedContinuation { continuation in
            geocoder.reverseGeocodeLocation(location, preferredLocale: locale) { placemarks, _ in
                let place = placemarks?.first
                let resolved = place?.locality
                    ?? place?.subAdministrativeArea
                    ?? place?.administrativeArea
                continuation.resume(returning: resolved?.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    // MARK: - Open-Meteo HTTPS Fetch

    private func fetchForecast(for city: SavedWeatherCity) async -> WeatherSnapshot? {
        guard let url = OpenMeteoParser.buildForecastURL(latitude: city.latitude, longitude: city.longitude) else {
            return nil
        }
        guard let data = await fetchBoundedData(from: url) else {
            return nil
        }
        return OpenMeteoParser.parseForecast(data, cityName: city.name, fetchedAt: Date())
    }

    private func fetchBoundedData(from url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("SysPulse/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  !data.isEmpty,
                  data.count <= Self.maxResponseBytes else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }
}

/// Thin `NSObject` CoreLocation delegate bridge isolating callbacks cleanly onto `@MainActor`.
private final class LocationDelegateBridge: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    private let onAuthorizationChange: @Sendable @MainActor (CLAuthorizationStatus) -> Void
    private let onLocationResolved: @Sendable @MainActor (CLLocation?) -> Void

    init(
        onAuthorizationChange: @escaping @Sendable @MainActor (CLAuthorizationStatus) -> Void,
        onLocationResolved: @escaping @Sendable @MainActor (CLLocation?) -> Void
    ) {
        self.onAuthorizationChange = onAuthorizationChange
        self.onLocationResolved = onLocationResolved
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let callback = onAuthorizationChange
        Task { @MainActor in
            callback(status)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let best = locations.last
        let callback = onLocationResolved
        Task { @MainActor in
            callback(best)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let callback = onLocationResolved
        Task { @MainActor in
            callback(nil)
        }
    }
}

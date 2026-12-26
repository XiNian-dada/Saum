import Foundation
import OSLog
import SaumCore

/// Zero-polling daily weather greeting monitor.
/// Fires at most once per daily slot (morning / midday / afternoon-evening) on system wake,
/// screen unlock, app launch, or exact single-shot slot boundary transitions — ~3 lightweight
/// HTTPS requests per day max, with zero background timers when disabled or outside slots.
@MainActor
final class NotchWeatherMonitor {
    static let log = Logger(subsystem: "com.leeinx.saum", category: "NotchWeather")

    private static let deliveredSlotsKey = "Saum.weatherDeliveredSlots"
    private static let forecastCacheTTL: TimeInterval = 2 * 3600
    private static let hourlyForecastCacheTTL: TimeInterval = 50 * 60
    private static let minChangeCheckInterval: TimeInterval = 50 * 60
    private static let manualRefreshCacheTTL: TimeInterval = 5 * 60
    private static let maxResponseBytes = 64 * 1024
    private static let wakeRetryDelaysSeconds: [TimeInterval] = [5, 12, 25]

    /// Returns `true` when the Notch Island accepted (shown or queued) the greeting.
    var onGreetingReady: ((WeatherGreetingNotice) -> Bool)?
    var onLocationAccessChanged: ((WeatherLocationAccessStatus) -> Void)? {
        get { locationProvider.onLocationAccessChanged }
        set { locationProvider.onLocationAccessChanged = newValue }
    }
    var onDetectedCityChanged: ((String?) -> Void)? {
        get { locationProvider.onDetectedCityChanged }
        set { locationProvider.onDetectedCityChanged = newValue }
    }

    private let urlSession: URLSession
    private var language: AppLanguage
    private var locationMode: WeatherLocationMode = .manual
    private var manualCity: SavedWeatherCity?
    private var cadence: WeatherGreetingCadence = .threeTimesDaily
    private var changeAlertsEnabled = true
    private var isRunning = false

    private var tracker: WeatherGreetingTracker
    private var changeAlertTracker = WeatherChangeAlertTracker()
    private var lastObservedSnapshot: WeatherSnapshot?
    private var lastChangeCheckAt: Date?
    private var cachedForecast: (coordKey: String, snapshot: WeatherSnapshot)?

    private var nextSlotTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    private var activeFetchTask: Task<Void, Never>?
    private var fetchGenerationState = WeatherFetchGenerationState()

    private let presenceMonitor = WeatherPresenceMonitor()
    private let locationProvider: WeatherLocationProvider

    init(language: AppLanguage) {
        self.language = language
        self.locationProvider = WeatherLocationProvider(language: language)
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
        presenceMonitor.onSleepOrLock = { [weak self] in self?.resetRetry() }
        presenceMonitor.onWakeOrUnlock = { [weak self] in
            self?.resetRetry()
            self?.scheduleNextSlotBoundary()
        }
        presenceMonitor.onEvaluationReady = { [weak self] in self?.evaluateSchedule(forceDeliver: false) }
        presenceMonitor.onUserReturn = { [weak self] in
            self?.retryAttempt = 0
            self?.evaluateSchedule(forceDeliver: false)
        }
        locationProvider.onAuthorizationGranted = { [weak self] in
            guard let self, isRunning, locationMode == .automatic else { return }
            evaluateSchedule(forceDeliver: false)
        }
    }

    // MARK: - Configuration & Lifecycle

    func updateConfiguration(mode: WeatherLocationMode, manualCity: SavedWeatherCity?, cadence: WeatherGreetingCadence, changeAlertsEnabled: Bool, language: AppLanguage) {
        let modeChanged = self.locationMode != mode
        let cityChanged = self.manualCity != manualCity
        let cadenceChanged = self.cadence != cadence
        let changeAlertsChanged = self.changeAlertsEnabled != changeAlertsEnabled
        self.locationMode = mode
        self.manualCity = manualCity
        self.cadence = cadence
        self.changeAlertsEnabled = changeAlertsEnabled
        self.language = language
        locationProvider.setLocationMode(mode)
        locationProvider.language = language

        if modeChanged || cityChanged {
            // Invalidate the old request before scheduling the new configuration. The
            // old task may still be unwinding, so its defer must not own the new handle.
            activeFetchTask?.cancel()
            activeFetchTask = nil
            fetchGenerationState.configurationChanged()
            resetRetry()
            cachedForecast = nil
            lastObservedSnapshot = nil
            lastChangeCheckAt = nil
        }
        if mode == .automatic {
            locationProvider.publishLocationStatus()
        }
        if isRunning && (cadenceChanged || changeAlertsChanged) {
            scheduleNextSlotBoundary()
        }
        if isRunning && (modeChanged || cityChanged || cadenceChanged) {
            evaluateSchedule(forceDeliver: false)
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let savedKeys = UserDefaults.standard.stringArray(forKey: Self.deliveredSlotsKey) ?? []
        tracker = WeatherGreetingTracker(deliveredKeys: savedKeys)
        locationProvider.publishLocationStatus()
        presenceMonitor.start()
        scheduleNextSlotBoundary()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        nextSlotTask?.cancel()
        nextSlotTask = nil
        resetRetry()
        activeFetchTask?.cancel()
        activeFetchTask = nil
        fetchGenerationState.stop()
        presenceMonitor.stop()
        locationProvider.stop()
    }

    func refreshLocationStatus() { locationProvider.publishLocationStatus() }

    func requestLocationAccess() {
        locationProvider.requestLocationAccess { [weak self] in
            guard let self, isRunning else { return }
            evaluateSchedule(forceDeliver: false)
        }
    }

    /// Explicit user-triggered weather fetch ("Fetch Now" in Settings) that always shows the
    /// current weather greeting card regardless of daily slot deduplication.
    func refreshNow() { replaceFetchTask(forceDeliver: true) }

    /// Searches global cities via Open-Meteo Geocoding (HTTPS-only, zero API key, 64 KB cap).
    func searchCities(query: String, language: AppLanguage) async -> [SavedWeatherCity] {
        guard let url = OpenMeteoParser.buildGeocodingURL(query: query, language: language),
              let data = await fetchBoundedData(from: url) else { return [] }
        return OpenMeteoParser.parseGeocodingResults(data)
    }

    // MARK: - Event-Driven Scheduling & User-Presence Gate (Zero Polling)

    private func resetRetry() {
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
    }

    private func scheduleNextSlotBoundary() {
        nextSlotTask?.cancel()
        nextSlotTask = nil
        guard isRunning else { return }
        let now = Date()
        let nextBoundary = WeatherGreetingSlot.nextCheckBoundary(after: now, cadence: cadence, changeAlertsEnabled: changeAlertsEnabled)
        let delaySeconds = max(5.0, nextBoundary.timeIntervalSince(now) + 2.0)
        // Sleep cleanly until the next scheduled boundary (re-armed on wake/unlock to stay accurate across sleep).
        nextSlotTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds), clock: .continuous)
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.scheduleNextSlotBoundary()
            self.evaluateSchedule(forceDeliver: false)
        }
    }

    private func scheduleTransientRetry(reason: String) {
        guard isRunning, retryAttempt < Self.wakeRetryDelaysSeconds.count else {
            Self.log.notice("Weather retry budget exhausted (\(reason, privacy: .public)); will try again on next wake/unlock")
            return
        }
        let delay = Self.wakeRetryDelaysSeconds[retryAttempt]
        retryAttempt += 1
        let attempt = retryAttempt
        Self.log.notice("Scheduling weather retry #\(attempt) in \(Int(delay))s (\(reason, privacy: .public))")
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay), clock: .continuous)
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.retryTask = nil
            self.evaluateSchedule(forceDeliver: false)
        }
    }

    private func isDueForChangeCheck(at now: Date) -> Bool {
        guard changeAlertsEnabled, WeatherGreetingSlot.activeSlot(for: now) != nil else { return false }
        guard let last = lastChangeCheckAt else { return true }
        return now.timeIntervalSince(last) >= Self.minChangeCheckInterval
    }

    private func evaluateSchedule(forceDeliver: Bool) {
        guard isRunning || forceDeliver else { return }
        if !forceDeliver {
            let now = Date()
            guard tracker.pendingDelivery(for: now, cadence: cadence) != nil || isDueForChangeCheck(at: now),
                  !presenceMonitor.deferDeliveryIfAbsent(forceDeliver: false, logDeferral: true) else { return }
            presenceMonitor.removeReturnActivityMonitor()
        }
        guard activeFetchTask == nil else { return }
        replaceFetchTask(forceDeliver: forceDeliver)
    }

    private func replaceFetchTask(forceDeliver: Bool) {
        activeFetchTask?.cancel()
        let handle = fetchGenerationState.beginFetch(coordinateKey: "")
        activeFetchTask = Task { [weak self] in
            guard !Task.isCancelled, let self,
                  fetchGenerationState.isCurrent(handle, coordinateKey: "") else { return }
            await performFetchAndDeliver(forceDeliver: forceDeliver, startingHandle: handle)
        }
    }

    private func performFetchAndDeliver(forceDeliver: Bool, startingHandle: WeatherFetchHandle) async {
        defer {
            if fetchGenerationState.finish(startingHandle) {
                activeFetchTask = nil
            }
        }
        let now = Date()
        let activeSlot = WeatherGreetingSlot.activeSlot(for: now)
        let dueScheduled = forceDeliver ? nil : tracker.pendingDelivery(for: now, cadence: cadence)
        let dueChangeCheck = !forceDeliver && dueScheduled == nil && isDueForChangeCheck(at: now)

        let targetSlot: WeatherGreetingSlot
        if let activeSlot {
            guard forceDeliver || dueScheduled != nil || dueChangeCheck else { return }
            targetSlot = activeSlot
        } else if forceDeliver {
            targetSlot = Self.fallbackSlotForManualFetch(at: now)
        } else {
            return
        }

        guard !presenceMonitor.deferDeliveryIfAbsent(forceDeliver: forceDeliver) else { return }

        let resolvedCity = await resolveTargetCity()
        guard !Task.isCancelled, fetchGenerationState.isCurrent(startingHandle, coordinateKey: "") else { return }
        guard let targetCity = resolvedCity else {
            if !forceDeliver && dueScheduled != nil {
                scheduleTransientRetry(reason: "location_unavailable")
            }
            return
        }
        let coordKey = String(format: "%.2f,%.2f", targetCity.latitude, targetCity.longitude)
        guard let fetchHandle = fetchGenerationState.bindCoordinateKey(coordKey, for: startingHandle),
              fetchGenerationState.isCurrent(fetchHandle, coordinateKey: coordKey) else { return }
        let maxAge: TimeInterval = forceDeliver
            ? Self.manualRefreshCacheTTL
            : ((cadence == .hourly || dueChangeCheck) ? Self.hourlyForecastCacheTTL : Self.forecastCacheTTL)

        let snapshot: WeatherSnapshot
        if let cached = cachedForecast,
           cached.coordKey == coordKey,
           now.timeIntervalSince(cached.snapshot.fetchedAt) <= maxAge {
            snapshot = WeatherSnapshot(
                cityName: targetCity.name.isEmpty ? cached.snapshot.cityName : targetCity.name,
                temperatureC: cached.snapshot.temperatureC, apparentTemperatureC: cached.snapshot.apparentTemperatureC,
                dailyHighC: cached.snapshot.dailyHighC, dailyLowC: cached.snapshot.dailyLowC,
                precipitationProbability: cached.snapshot.precipitationProbability,
                condition: cached.snapshot.condition, dailyCondition: cached.snapshot.dailyCondition,
                isDay: cached.snapshot.isDay, fetchedAt: cached.snapshot.fetchedAt,
                upcomingPrecipitationProbability: cached.snapshot.upcomingPrecipitationProbability,
                upcomingCondition: cached.snapshot.upcomingCondition
            )
        } else {
            let forecast = await fetchForecast(for: targetCity)
            guard !Task.isCancelled,
                  fetchGenerationState.isCurrent(fetchHandle, coordinateKey: coordKey) else { return }
            guard let fetched = forecast else {
                if !forceDeliver && dueScheduled != nil {
                    scheduleTransientRetry(reason: "network_unavailable")
                }
                return
            }
            cachedForecast = (coordKey, fetched)
            snapshot = fetched
        }

        guard !presenceMonitor.deferDeliveryIfAbsent(forceDeliver: forceDeliver) else { return }

        guard fetchGenerationState.isCurrent(fetchHandle, coordinateKey: coordKey) else { return }
        let detectedChange = changeAlertsEnabled
            ? WeatherChangeDetector.detect(previous: lastObservedSnapshot, current: snapshot)
            : nil
        let eligibleChange = detectedChange.flatMap { changeAlertTracker.shouldAlert($0, at: now) ? $0 : nil }
        lastObservedSnapshot = snapshot
        lastChangeCheckAt = now

        let notice: WeatherGreetingNotice
        var triggeredChangeAlert: WeatherChangeAlert?

        if forceDeliver || (dueScheduled != nil && cadence == .threeTimesDaily) {
            notice = WeatherGreetingComposer.compose(
                snapshot: snapshot, slot: dueScheduled?.slot ?? targetSlot, at: now, language: language
            )
        } else if let due = dueScheduled {
            notice = WeatherGreetingComposer.composeHourly(
                snapshot: snapshot, slot: due.slot, at: now, changeAlert: eligibleChange, language: language
            )
            triggeredChangeAlert = eligibleChange
        } else if dueChangeCheck, let change = eligibleChange {
            notice = WeatherGreetingComposer.composeChangeAlert(change, snapshot: snapshot, slot: targetSlot, language: language)
            triggeredChangeAlert = change
        } else {
            // Silent change check observed steady weather — stay completely out of the user's way.
            return
        }

        guard fetchGenerationState.isCurrent(fetchHandle, coordinateKey: coordKey) else { return }
        let accepted = onGreetingReady?(notice) ?? false
        guard accepted else {
            Self.log.notice("Notch surface not ready for weather greeting; deferring slot=\(targetSlot.rawValue, privacy: .public)")
            if !forceDeliver && dueScheduled != nil {
                scheduleTransientRetry(reason: "surface_inactive")
            }
            return
        }

        guard fetchGenerationState.isCurrent(fetchHandle, coordinateKey: coordKey) else { return }
        resetRetry()
        if let due = dueScheduled {
            tracker.markDelivered(key: due.key)
            UserDefaults.standard.set(tracker.deliveredKeys, forKey: Self.deliveredSlotsKey)
        }
        if let triggeredChangeAlert {
            changeAlertTracker.markAlerted(triggeredChangeAlert, at: now)
        }
        Self.log.notice(
            """
            Delivering weather card slot=\(targetSlot.rawValue, privacy: .public) \
            cadence=\(self.cadence.rawValue, privacy: .public) tempC=\(snapshot.roundedTemperatureC)
            """
        )
    }

    private static func fallbackSlotForManualFetch(at date: Date, calendar: Calendar = .current) -> WeatherGreetingSlot {
        switch calendar.component(.hour, from: date) {
        case 5..<11: return .morning
        case 11..<16: return .midday
        default: return .evening
        }
    }

    // MARK: - Location Resolution (Manual City or Opt-In Coarse CoreLocation)

    private func resolveTargetCity() async -> SavedWeatherCity? {
        switch locationMode {
        case .manual: return manualCity
        case .automatic: return await locationProvider.resolveCity()
        }
    }

    // MARK: - Open-Meteo HTTPS Fetch

    private func fetchForecast(for city: SavedWeatherCity) async -> WeatherSnapshot? {
        guard let url = OpenMeteoParser.buildForecastURL(latitude: city.latitude, longitude: city.longitude),
              let data = await fetchBoundedData(from: url) else { return nil }
        return OpenMeteoParser.parseForecast(data, cityName: city.name, fetchedAt: Date())
    }

    private func fetchBoundedData(from url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("Saum/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        do {
            let data = try await BoundedHTTPFetcher.fetch(
                request,
                in: urlSession,
                limit: Self.maxResponseBytes,
                acceptableStatusCodes: 200...299
            )
            guard !data.isEmpty else { return nil }
            return data
        } catch {
            let failureCode: String
            if let boundedError = error as? BoundedHTTPFetchError {
                switch boundedError {
                case .invalidResponse: failureCode = "invalid_response"
                case .unacceptableStatus: failureCode = "unacceptable_status"
                case .contentLengthExceedsLimit: failureCode = "content_length_limit"
                case .responseExceedsLimit: failureCode = "response_limit"
                case .disallowedRedirect: failureCode = "disallowed_redirect"
                }
            } else {
                failureCode = "transport_error"
            }
            Self.log.notice("Weather fetch failed (\(failureCode, privacy: .public))")
            return nil
        }
    }
}

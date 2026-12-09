import AppKit
import CoreLocation
import Foundation
import OSLog
import SaumCore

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
    static let log = Logger(subsystem: "com.leeinx.saum", category: "NotchWeather")

    private static let deliveredSlotsKey = "Saum.weatherDeliveredSlots"
    private static let forecastCacheTTL: TimeInterval = 2 * 3600
    private static let hourlyForecastCacheTTL: TimeInterval = 50 * 60
    private static let minChangeCheckInterval: TimeInterval = 50 * 60
    private static let manualRefreshCacheTTL: TimeInterval = 5 * 60
    private static let autoLocationCacheTTL: TimeInterval = 6 * 3600
    private static let maxResponseBytes = 64 * 1024
    private static let wakeRetryDelaysSeconds: [TimeInterval] = [5, 12, 25]

    /// Returns `true` when the Notch Island accepted (shown or queued) the greeting.
    var onGreetingReady: ((WeatherGreetingNotice) -> Bool)?
    var onLocationAccessChanged: ((WeatherLocationAccessStatus) -> Void)?
    var onDetectedCityChanged: ((String?) -> Void)?

    private let urlSession: URLSession
    private var language: AppLanguage
    private var locationMode: WeatherLocationMode = .manual
    private var manualCity: SavedWeatherCity?
    private var cadence: WeatherGreetingCadence = .threeTimesDaily
    private var changeAlertsEnabled = true
    private var isRunning = false
    private var isDisplayAsleep = false
    private var isScreenLocked = false

    private var tracker: WeatherGreetingTracker
    private var changeAlertTracker = WeatherChangeAlertTracker()
    private var lastObservedSnapshot: WeatherSnapshot?
    private var lastChangeCheckAt: Date?
    private var cachedForecast: (coordKey: String, snapshot: WeatherSnapshot)?
    private var cachedAutoCity: (city: SavedWeatherCity, resolvedAt: Date)?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var returnGlobalActivityMonitor: Any?
    private var returnLocalActivityMonitor: Any?
    private var startupTask: Task<Void, Never>?
    private var wakeEvalTask: Task<Void, Never>?
    private var nextSlotTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    private var activeFetchTask: Task<Void, Never>?
    private var fetchGenerationState = WeatherFetchGenerationState()

    private var locationManager: CLLocationManager?
    private var locationDelegate: LocationDelegateBridge?
    private var locationContinuation: CheckedContinuation<CLLocation?, Never>?
    private var locationTimeoutTask: Task<Void, Never>?
    private var locationPromptFallbackTask: Task<Void, Never>?
    private var hasAttemptedLocationPrompt = false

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
        cadence: WeatherGreetingCadence,
        changeAlertsEnabled: Bool,
        language: AppLanguage
    ) {
        let modeChanged = self.locationMode != mode
        let cityChanged = self.manualCity != manualCity
        let cadenceChanged = self.cadence != cadence
        let changeAlertsChanged = self.changeAlertsEnabled != changeAlertsEnabled
        let languageChanged = self.language != language
        self.locationMode = mode
        self.manualCity = manualCity
        self.cadence = cadence
        self.changeAlertsEnabled = changeAlertsEnabled
        self.language = language

        if modeChanged || cityChanged {
            // Invalidate the old request before scheduling the new configuration. The
            // old task may still be unwinding, so its defer must not own the new handle.
            activeFetchTask?.cancel()
            activeFetchTask = nil
            fetchGenerationState.configurationChanged()
            cachedForecast = nil
            lastObservedSnapshot = nil
            lastChangeCheckAt = nil
        }
        if languageChanged {
            cachedAutoCity = nil
        }
        if mode == .automatic {
            publishLocationStatus()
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
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
        activeFetchTask?.cancel()
        activeFetchTask = nil
        fetchGenerationState.stop()
        removeReturnActivityMonitor()
        locationPromptFallbackTask?.cancel()
        locationPromptFallbackTask = nil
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
            guard CLLocationManager.locationServicesEnabled() else {
                SystemActions.openLocationPrivacySettings()
                return
            }
            if hasAttemptedLocationPrompt {
                SystemActions.openLocationPrivacySettings()
                return
            }
            hasAttemptedLocationPrompt = true
            NSApp.activate(ignoringOtherApps: true)
            // On macOS, LSUIElement apps require an active location call alongside authorization
            // to trigger locationd's TCC prompt and register the bundle in Location Services.
            manager.requestAlwaysAuthorization()
            manager.startUpdatingLocation()

            locationPromptFallbackTask?.cancel()
            locationPromptFallbackTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled, let self else { return }
                self.locationManager?.stopUpdatingLocation()
                let current = Self.mapAuthorizationStatus(self.locationManager?.authorizationStatus ?? .notDetermined)
                self.onLocationAccessChanged?(current)
                // If macOS silently suppressed the modal prompt (no system agent stole focus and status
                // remains notDetermined), open Location Services settings so the user never hits a dead button.
                if current == .notDetermined && NSApp.isActive {
                    SystemActions.openLocationPrivacySettings()
                }
            }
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

    // MARK: - Event-Driven Scheduling & User-Presence Gate (Zero Polling)

    private func installWakeAndUnlockObservers() {
        removeObservers()
        let wsNC = NSWorkspace.shared.notificationCenter

        let sleepNames: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification
        ]
        for name in sleepNames {
            let obs = wsNC.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleDisplaySleepOrLock(displayAsleep: true, screenLocked: nil)
                }
            }
            workspaceObservers.append(obs)
        }

        let wakeNames: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification
        ]
        for name in wakeNames {
            let obs = wsNC.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isDisplayAsleep = false
                    self?.handleSystemWakeOrUnlock(delayMs: 2600)
                }
            }
            workspaceObservers.append(obs)
        }

        let sessionActiveObs = wsNC.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplayAsleep = false
                self?.isScreenLocked = false
                self?.handleSystemWakeOrUnlock(delayMs: 1400)
            }
        }
        workspaceObservers.append(sessionActiveObs)

        let dnc = DistributedNotificationCenter.default()
        let lockObs = dnc.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDisplaySleepOrLock(displayAsleep: nil, screenLocked: true)
            }
        }
        distributedObservers.append(lockObs)

        let unlockObs = dnc.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreenLocked = false
                self?.isDisplayAsleep = false
                self?.handleSystemWakeOrUnlock(delayMs: 1600)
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

    private func handleDisplaySleepOrLock(displayAsleep: Bool?, screenLocked: Bool?) {
        if let displayAsleep { isDisplayAsleep = displayAsleep }
        if let screenLocked { isScreenLocked = screenLocked }
        wakeEvalTask?.cancel()
        wakeEvalTask = nil
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
        removeReturnActivityMonitor()
    }

    private func currentPresenceContext() -> WeatherPresenceContext {
        let displayAsleep = isDisplayAsleep || (CGDisplayIsAsleep(CGMainDisplayID()) != 0)
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let lockedFromSession = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        let consoleActive = (session?["kCGSSessionOnConsoleKey"] as? Bool) ?? true
        let anyInput = CGEventType(rawValue: UInt32.max)!
        let idleSeconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        return WeatherPresenceContext(
            isDisplayAsleep: displayAsleep,
            isScreenLocked: isScreenLocked || lockedFromSession,
            isConsoleActive: consoleActive,
            userIdleSeconds: idleSeconds
        )
    }

    /// Installs a zero-polling, zero-permission one-shot pointer/scroll monitor when an undelivered
    /// weather slot arrives while the user is away from an unlocked desk. Fires once on return and cleans itself up.
    private func armReturnActivityMonitor() {
        guard isRunning, returnGlobalActivityMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel]
        returnGlobalActivityMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleUserReturnedToDesk()
            }
        }
        returnLocalActivityMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleUserReturnedToDesk()
            return event
        }
    }

    private func removeReturnActivityMonitor() {
        if let g = returnGlobalActivityMonitor {
            NSEvent.removeMonitor(g)
            returnGlobalActivityMonitor = nil
        }
        if let l = returnLocalActivityMonitor {
            NSEvent.removeMonitor(l)
            returnLocalActivityMonitor = nil
        }
    }

    private func handleUserReturnedToDesk() {
        removeReturnActivityMonitor()
        guard isRunning else { return }
        retryAttempt = 0
        evaluateSchedule(forceDeliver: false)
    }

    private func handleSystemWakeOrUnlock(delayMs: Int) {
        guard isRunning else { return }
        removeReturnActivityMonitor()
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
        scheduleNextSlotBoundary()
        wakeEvalTask?.cancel()
        wakeEvalTask = Task { [weak self] in
            // Wait briefly after wake/unlock so Wi-Fi/DNS settles and the desktop finishes waking.
            try? await Task.sleep(for: .milliseconds(delayMs), clock: .continuous)
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.evaluateSchedule(forceDeliver: false)
        }
    }

    private func scheduleNextSlotBoundary() {
        nextSlotTask?.cancel()
        nextSlotTask = nil
        guard isRunning else { return }
        let now = Date()
        let nextBoundary = WeatherGreetingSlot.nextCheckBoundary(
            after: now,
            cadence: cadence,
            changeAlertsEnabled: changeAlertsEnabled
        )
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
        let now = Date()
        if !forceDeliver {
            let dueScheduled = tracker.pendingDelivery(for: now, cadence: cadence)
            let dueChangeCheck = (dueScheduled == nil) && isDueForChangeCheck(at: now)
            guard dueScheduled != nil || dueChangeCheck else { return }
            let presence = currentPresenceContext()
            if !presence.isUserVisiblyPresent {
                Self.log.notice(
                    "Weather check deferred (asleep=\(presence.isDisplayAsleep), locked=\(presence.isScreenLocked), console=\(presence.isConsoleActive), idle=\(Int(presence.userIdleSeconds))s)"
                )
                if !presence.isDisplayAsleep && !presence.isScreenLocked && presence.isConsoleActive {
                    armReturnActivityMonitor()
                }
                return
            }
            removeReturnActivityMonitor()
        }
        guard activeFetchTask == nil else { return }
        activeFetchTask = Task { [weak self] in
            guard let self else { return }
            await self.performFetchAndDeliver(forceDeliver: forceDeliver)
        }
    }

    private func performFetchAndDeliver(forceDeliver: Bool) async {
        let startingHandle = fetchGenerationState.beginFetch(coordinateKey: "")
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

        if !forceDeliver {
            let presence = currentPresenceContext()
            if !presence.isUserVisiblyPresent {
                if !presence.isDisplayAsleep && !presence.isScreenLocked && presence.isConsoleActive {
                    armReturnActivityMonitor()
                }
                return
            }
        }

        guard let targetCity = await resolveTargetCity() else {
            if !forceDeliver && dueScheduled != nil {
                scheduleTransientRetry(reason: "location_unavailable")
            }
            return
        }
        guard !Task.isCancelled else { return }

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
                temperatureC: cached.snapshot.temperatureC,
                apparentTemperatureC: cached.snapshot.apparentTemperatureC,
                dailyHighC: cached.snapshot.dailyHighC,
                dailyLowC: cached.snapshot.dailyLowC,
                precipitationProbability: cached.snapshot.precipitationProbability,
                condition: cached.snapshot.condition,
                dailyCondition: cached.snapshot.dailyCondition,
                isDay: cached.snapshot.isDay,
                fetchedAt: cached.snapshot.fetchedAt,
                upcomingPrecipitationProbability: cached.snapshot.upcomingPrecipitationProbability,
                upcomingCondition: cached.snapshot.upcomingCondition
            )
        } else {
            guard let fetched = await fetchForecast(for: targetCity) else {
                if !forceDeliver && dueScheduled != nil {
                    scheduleTransientRetry(reason: "network_unavailable")
                }
                return
            }
            guard !Task.isCancelled,
                  fetchGenerationState.isCurrent(fetchHandle, coordinateKey: coordKey) else { return }
            cachedForecast = (coordKey, fetched)
            snapshot = fetched
        }

        if !forceDeliver {
            let presence = currentPresenceContext()
            if !presence.isUserVisiblyPresent {
                if !presence.isDisplayAsleep && !presence.isScreenLocked && presence.isConsoleActive {
                    armReturnActivityMonitor()
                }
                return
            }
        }

        guard fetchGenerationState.isCurrent(fetchHandle, coordinateKey: coordKey) else { return }
        let detectedChange = changeAlertsEnabled
            ? WeatherChangeDetector.detect(previous: lastObservedSnapshot, current: snapshot)
            : nil
        let eligibleChange = detectedChange.flatMap { changeAlertTracker.shouldAlert($0, at: now) ? $0 : nil }
        lastObservedSnapshot = snapshot
        lastChangeCheckAt = now

        let notice: WeatherGreetingNotice
        var triggeredChangeAlert: WeatherChangeAlert?

        if forceDeliver {
            notice = WeatherGreetingComposer.compose(
                snapshot: snapshot,
                slot: targetSlot,
                at: now,
                language: language
            )
        } else if let due = dueScheduled {
            switch cadence {
            case .threeTimesDaily:
                notice = WeatherGreetingComposer.compose(
                    snapshot: snapshot,
                    slot: due.slot,
                    at: now,
                    language: language
                )
            case .hourly:
                notice = WeatherGreetingComposer.composeHourly(
                    snapshot: snapshot,
                    slot: due.slot,
                    at: now,
                    changeAlert: eligibleChange,
                    language: language
                )
                triggeredChangeAlert = eligibleChange
            }
        } else if dueChangeCheck, let change = eligibleChange {
            notice = WeatherGreetingComposer.composeChangeAlert(
                change,
                snapshot: snapshot,
                slot: targetSlot,
                language: language
            )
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
        retryAttempt = 0
        retryTask?.cancel()
        retryTask = nil
        if let due = dueScheduled {
            tracker.markDelivered(key: due.key)
            UserDefaults.standard.set(tracker.deliveredKeys, forKey: Self.deliveredSlotsKey)
        }
        if let triggeredChangeAlert {
            changeAlertTracker.markAlerted(triggeredChangeAlert, at: now)
        }
        Self.log.notice("Delivering weather card slot=\(targetSlot.rawValue, privacy: .public) cadence=\(self.cadence.rawValue, privacy: .public) tempC=\(snapshot.roundedTemperatureC)")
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
        locationPromptFallbackTask?.cancel()
        locationPromptFallbackTask = nil
        locationManager?.stopUpdatingLocation()
        let mapped = Self.mapAuthorizationStatus(rawStatus)
        if mapped != .notDetermined {
            hasAttemptedLocationPrompt = false
        }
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
            Self.log.notice("Weather fetch failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

/// Thin `NSObject` CoreLocation delegate bridge isolating callbacks cleanly onto `@MainActor`.
private final class LocationDelegateBridge: NSObject, CLLocationManagerDelegate, Sendable {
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
        Task { @MainActor in callback(status) }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let best = locations.last.flatMap { location -> CLLocation? in
            guard CLLocationCoordinate2DIsValid(location.coordinate) else { return nil }
            let coordinates = WeatherCoordinatePrivacy.quantizeToCityGrid(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
            return CLLocation(latitude: coordinates.latitude, longitude: coordinates.longitude)
        }
        let callback = onLocationResolved
        Task { @MainActor in callback(best) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let callback = onLocationResolved
        Task { @MainActor in callback(nil) }
    }
}

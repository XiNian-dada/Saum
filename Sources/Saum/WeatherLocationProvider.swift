import AppKit
import CoreLocation
import Foundation
import SaumCore

/// Architecture: Owns optional coarse location permission, one-shot lookup, and city reverse geocoding.
/// Geometry invariant: Location data is quantized to a city grid before it leaves the delegate bridge.
/// Lifecycle invariant: Every request has one continuation and one timeout, both cleared by stop or completion.
/// Troubleshooting: Check authorization mapping, prompt fallback cancellation, and request timeout ownership.

/// Coarse location permission status exposed to Settings for optional automatic weather lookup.
public enum WeatherLocationAccessStatus: String, Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
}

@MainActor
final class WeatherLocationProvider {
    var onLocationAccessChanged: ((WeatherLocationAccessStatus) -> Void)?
    var onDetectedCityChanged: ((String?) -> Void)?
    var onAuthorizationGranted: (() -> Void)?
    var language: AppLanguage {
        didSet {
            guard oldValue != language else { return }
            cachedAutoCity = nil
            invalidatePendingResolution()
        }
    }
    private static let autoLocationCacheTTL: TimeInterval = 6 * 3600
    private var cachedAutoCity: (city: SavedWeatherCity, resolvedAt: Date)?
    private var requestGeneration: UInt64 = 0
    private var isAutomaticMode = false
    private var activeGeocoder: CLGeocoder?
    private var activeLocationManager: CLLocationManager?
    private var activeLocationDelegate: LocationDelegateBridge?
    private var activeLocationToken: UInt64?
    private var locationManager: CLLocationManager?
    private var locationDelegate: LocationDelegateBridge?
    private var locationContinuation: CheckedContinuation<CLLocation?, Never>?
    private var locationTimeoutTask: Task<Void, Never>?
    private var locationPromptFallbackTask: Task<Void, Never>?
    private var hasAttemptedLocationPrompt = false
    init(language: AppLanguage) { self.language = language }

    func setLocationMode(_ mode: WeatherLocationMode) {
        let automatic = mode == .automatic
        guard isAutomaticMode != automatic else { return }
        isAutomaticMode = automatic
        if !automatic { stop() }
    }

    func stop() {
        locationPromptFallbackTask?.cancel()
        locationPromptFallbackTask = nil
        locationManager?.stopUpdatingLocation()
        locationManager?.delegate = nil
        locationManager = nil
        locationDelegate = nil
        cachedAutoCity = nil
        invalidatePendingResolution()
    }

    func requestLocationAccess(onAuthorized: () -> Void) {
        let manager = ensureLocationManager()
        let status = Self.mapAuthorizationStatus(manager.authorizationStatus)
        onLocationAccessChanged?(status)
        switch status {
        case .denied:
            SystemActions.openLocationPrivacySettings()
        case .notDetermined:
            guard CLLocationManager.locationServicesEnabled(), !hasAttemptedLocationPrompt else {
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
            onAuthorized()
        }
    }

    func resolveCity() async -> SavedWeatherCity? {
        guard isAutomaticMode, !Task.isCancelled else { return nil }
        invalidatePendingResolution()
        let token = requestGeneration
        let manager = ensureLocationManager()
        let status = Self.mapAuthorizationStatus(manager.authorizationStatus)
        onLocationAccessChanged?(status)
        guard status == .authorized, isCurrentResolution(token) else { return nil }

        let now = Date()
        if let cached = cachedAutoCity, now.timeIntervalSince(cached.resolvedAt) <= Self.autoLocationCacheTTL {
            onDetectedCityChanged?(cached.city.name)
            return cached.city
        }

        guard let location = await requestSingleCoarseLocation(using: manager, token: token) else {
            guard isCurrentResolution(token) else { return nil }
            return cachedAutoCity?.city
        }
        guard isCurrentResolution(token) else { return nil }

        let cityName = await reverseGeocodeCityName(for: location, token: token) ?? ""
        guard isCurrentResolution(token) else { return nil }
        let resolved = SavedWeatherCity(name: cityName, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        cachedAutoCity = (resolved, Date())
        if !cityName.isEmpty {
            onDetectedCityChanged?(cityName)
        }
        return resolved
    }

    private func ensureLocationManager() -> CLLocationManager {
        if let existing = locationManager {
            return existing
        }
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = 3000
        // Updates from the authorization prompt must never resolve a later one-shot request.
        let managerID = ObjectIdentifier(manager)
        let delegate = LocationDelegateBridge(onAuthorizationChange: { [weak self] status in
            guard let self, let current = self.locationManager,
                  ObjectIdentifier(current) == managerID, current.authorizationStatus == status else { return }
            self.handleAuthorizationChange(status)
        })
        manager.delegate = delegate
        self.locationDelegate = delegate
        self.locationManager = manager
        return manager
    }

    func publishLocationStatus() {
        onLocationAccessChanged?(Self.mapAuthorizationStatus(ensureLocationManager().authorizationStatus))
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
        if mapped == .denied {
            cachedAutoCity = nil
            invalidatePendingResolution()
        }
        onLocationAccessChanged?(mapped)
        if mapped == .authorized {
            onAuthorizationGranted?()
        }
    }

    private func requestSingleCoarseLocation(using manager: CLLocationManager, token: UInt64) async -> CLLocation? {
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard isCurrentResolution(token) else {
                    continuation.resume(returning: nil)
                    return
                }
                let requestManager = CLLocationManager()
                requestManager.desiredAccuracy = manager.desiredAccuracy
                requestManager.distanceFilter = manager.distanceFilter
                let requestDelegate = LocationDelegateBridge(onLocationResolved: { [weak self] location in
                    self?.finishLocationRequest(with: location, token: token)
                })
                activeLocationManager = requestManager
                activeLocationDelegate = requestDelegate
                activeLocationToken = token
                locationContinuation = continuation
                requestManager.delegate = requestDelegate
                locationTimeoutTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(6))
                    guard !Task.isCancelled else { return }
                    self?.finishLocationRequest(with: nil, token: token)
                }
                requestManager.requestLocation()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishLocationRequest(with: nil, token: token) }
        }
    }

    private func finishLocationRequest(with location: CLLocation?, token: UInt64) {
        guard activeLocationToken == token else { return }
        locationTimeoutTask?.cancel()
        locationTimeoutTask = nil
        activeLocationManager?.stopUpdatingLocation()
        activeLocationManager?.delegate = nil
        activeLocationManager = nil
        activeLocationDelegate = nil
        activeLocationToken = nil
        let continuation = locationContinuation
        locationContinuation = nil
        continuation?.resume(returning: location)
    }

    private func reverseGeocodeCityName(for location: CLLocation, token: UInt64) async -> String? {
        guard isCurrentResolution(token) else { return nil }
        let locale = Locale(identifier: AppLanguage.resolveCode(for: language))
        let geocoder = CLGeocoder()
        activeGeocoder = geocoder
        defer {
            if activeGeocoder === geocoder {
                activeGeocoder = nil
            }
        }
        return await withTaskCancellationHandler {
            guard isCurrentResolution(token) else { return nil }
            return await withCheckedContinuation { continuation in
                geocoder.reverseGeocodeLocation(location, preferredLocale: locale) { placemarks, _ in
                    let place = placemarks?.first
                    let resolved = place?.locality
                        ?? place?.subAdministrativeArea
                        ?? place?.administrativeArea
                    continuation.resume(returning: resolved?.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.requestGeneration == token else { return }
                self.activeGeocoder?.cancelGeocode()
            }
        }
    }

    private func isCurrentResolution(_ token: UInt64) -> Bool {
        requestGeneration == token && isAutomaticMode && !Task.isCancelled
    }

    private func invalidatePendingResolution() {
        requestGeneration &+= 1
        activeGeocoder?.cancelGeocode()
        activeGeocoder = nil
        if let token = activeLocationToken {
            finishLocationRequest(with: nil, token: token)
        }
    }
}

/// Thin `NSObject` CoreLocation delegate bridge isolating callbacks cleanly onto `@MainActor`.
private final class LocationDelegateBridge: NSObject, CLLocationManagerDelegate, Sendable {
    private let onAuthorizationChange: (@Sendable @MainActor (CLAuthorizationStatus) -> Void)?
    private let onLocationResolved: (@Sendable @MainActor (CLLocation?) -> Void)?

    init(
        onAuthorizationChange: (@Sendable @MainActor (CLAuthorizationStatus) -> Void)? = nil,
        onLocationResolved: (@Sendable @MainActor (CLLocation?) -> Void)? = nil
    ) {
        self.onAuthorizationChange = onAuthorizationChange
        self.onLocationResolved = onLocationResolved
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard onAuthorizationChange != nil else { return }
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in self?.onAuthorizationChange?(status) }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let onLocationResolved else { return }
        let best = locations.last.flatMap { location -> CLLocation? in
            guard CLLocationCoordinate2DIsValid(location.coordinate) else { return nil }
            let coordinates = WeatherCoordinatePrivacy.quantizeToCityGrid(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
            return CLLocation(latitude: coordinates.latitude, longitude: coordinates.longitude)
        }
        Task { @MainActor [onLocationResolved] in onLocationResolved(best) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard let onLocationResolved else { return }
        Task { @MainActor [onLocationResolved] in onLocationResolved(nil) }
    }
}

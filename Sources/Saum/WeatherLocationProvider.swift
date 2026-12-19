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
        didSet { if oldValue != language { cachedAutoCity = nil } }
    }
    private static let autoLocationCacheTTL: TimeInterval = 6 * 3600
    private var cachedAutoCity: (city: SavedWeatherCity, resolvedAt: Date)?
    private var locationManager: CLLocationManager?
    private var locationDelegate: LocationDelegateBridge?
    private var locationContinuation: CheckedContinuation<CLLocation?, Never>?
    private var locationTimeoutTask: Task<Void, Never>?
    private var locationPromptFallbackTask: Task<Void, Never>?
    private var hasAttemptedLocationPrompt = false
    init(language: AppLanguage) { self.language = language }

    func stop() {
        locationPromptFallbackTask?.cancel()
        locationPromptFallbackTask = nil
        cancelInFlightLocationRequest()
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
        let delegate = LocationDelegateBridge(
            onAuthorizationChange: { [weak self] status in self?.handleAuthorizationChange(status) },
            onLocationResolved: { [weak self] location in self?.finishLocationRequest(with: location) }
        )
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
        onLocationAccessChanged?(mapped)
        if mapped == .authorized {
            onAuthorizationGranted?()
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
        let continuation = locationContinuation
        locationContinuation = nil
        continuation?.resume(returning: location)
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
        Task { @MainActor [onAuthorizationChange] in onAuthorizationChange(status) }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let best = locations.last.flatMap { location -> CLLocation? in
            guard CLLocationCoordinate2DIsValid(location.coordinate) else { return nil }
            let coordinates = WeatherCoordinatePrivacy.quantizeToCityGrid(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
            return CLLocation(latitude: coordinates.latitude, longitude: coordinates.longitude)
        }
        Task { @MainActor [onLocationResolved] in onLocationResolved(best) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor [onLocationResolved] in onLocationResolved(nil) }
    }
}

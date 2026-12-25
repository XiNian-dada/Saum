import AppKit
import AVFoundation
import Observation

/// Architecture: Serializes camera permission, capture-session generation, and sleep teardown on the main actor.
/// Geometry invariant: The controller exposes only session state. Preview sizing remains a view concern.
/// Lifecycle invariant: Generation changes invalidate stale permission and capture completions before teardown.
/// Troubleshooting: Inspect authorization status, generation, and session running state before changing retries.

enum NotchMirrorStatus: Equatable, Sendable {
    case idle
    case requestingPermission
    case starting
    case running
    case permissionDenied
    case noCamera
    case failed
}

@MainActor
@Observable
final class NotchMirrorSessionController {
    private(set) var status: NotchMirrorStatus = .idle
    private(set) var activeSession: AVCaptureSession?
    var isMirrored = true
    private var generation: UInt64 = 0
    private var sleepObservers: [NSObjectProtocol] = []

    var isCameraActiveForPrivacySuppression: Bool {
        status == .starting || status == .running || activeSession != nil
    }
    init() {}

    func start(isBenchMode: Bool) {
        guard !isBenchMode else {
            status = .noCamera
            return
        }
        guard status != .running, status != .starting, status != .requestingPermission else { return }

        generation &+= 1
        let currentGeneration = generation

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted:
            status = .permissionDenied
        case .notDetermined:
            status = .requestingPermission
            Task { [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard let self, self.generation == currentGeneration else { return }
                if granted {
                    self.beginCaptureSession(generation: currentGeneration)
                } else {
                    self.status = .permissionDenied
                }
            }
        case .authorized:
            beginCaptureSession(generation: currentGeneration)
        @unknown default:
            status = .failed
        }
    }

    func stop() {
        generation &+= 1
        let session = activeSession
        activeSession = nil
        if let session {
            Self.teardownSession(session)
        }
        status = .idle
        removeSleepObservers()
    }
    func toggleMirrored() {
        isMirrored.toggle()
    }

    func openCameraPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func beginCaptureSession(generation currentGeneration: UInt64) {
        guard generation == currentGeneration else { return }
        status = .starting

        Task { @MainActor [weak self] in
            let outcome = await Self.buildAndStartCaptureSession()
            guard let self else {
                if case .started(let leaked) = outcome {
                    Self.teardownSession(leaked)
                }
                return
            }
            guard self.generation == currentGeneration else {
                if case .started(let stale) = outcome {
                    Self.teardownSession(stale)
                }
                return
            }
            switch outcome {
            case .noCamera:
                self.status = .noCamera
            case .failed:
                self.status = .failed
            case .started(let session):
                self.activeSession = session
                self.installSleepObservers()
                self.status = .running
            }
        }
    }
    private enum CaptureStartOutcome {
        case noCamera
        case failed
        case started(AVCaptureSession)
    }

    private nonisolated static func buildAndStartCaptureSession() async -> sending CaptureStartOutcome {
        guard let device = preferredCamera() else { return .noCamera }

        let session = AVCaptureSession()
        do {
            let input = try AVCaptureDeviceInput(device: device)
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .medium
            guard session.canAddInput(input) else { return .failed }
            session.addInput(input)
        } catch {
            return .failed
        }

        // AVFoundation requires the configuration transaction to finish before startup.
        session.startRunning()
        guard session.isRunning else {
            teardownSession(session)
            return .failed
        }
        return .started(session)
    }

    private nonisolated static func teardownSession(_ session: AVCaptureSession) {
        session.stopRunning()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
    }

    private nonisolated static func preferredCamera() -> AVCaptureDevice? {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
            mediaType: .video,
            position: .front
        )
        return discovery.devices.first
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
    }

    private func installSleepObservers() {
        removeSleepObservers()
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers = [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.stop() }
            }
        }
    }

    private func removeSleepObservers() {
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers.forEach(center.removeObserver)
        sleepObservers.removeAll()
    }
}

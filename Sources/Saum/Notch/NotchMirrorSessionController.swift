import AppKit
import Dispatch
import os
@preconcurrency import AVFoundation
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
    @ObservationIgnored private weak var previewLayer: AVCaptureVideoPreviewLayer?
    @ObservationIgnored private let captureQueue = DispatchQueue(
        label: "Saum.NotchMirror.capture",
        qos: .userInitiated
    )
    private var generation: UInt64 = 0
    private var captureRun: MirrorCaptureRun?
    private var permissionTask: Task<Void, Never>?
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
        let run = MirrorCaptureRun()
        captureRun = run
        installSleepObservers(for: currentGeneration)

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted:
            status = .permissionDenied
        case .notDetermined:
            status = .requestingPermission
            permissionTask?.cancel()
            permissionTask = Task { [weak self, run] in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard !Task.isCancelled else { return }
                guard let self, self.generation == currentGeneration, self.captureRun === run else { return }
                if granted {
                    self.beginCaptureSession(generation: currentGeneration, run: run)
                } else {
                    self.status = .permissionDenied
                }
            }
        case .authorized:
            beginCaptureSession(generation: currentGeneration, run: run)
        @unknown default:
            status = .failed
        }
    }

    func bindPreviewLayer(_ layer: AVCaptureVideoPreviewLayer, to session: AVCaptureSession) {
        guard activeSession === session else { return }
        if previewLayer !== layer {
            if let previewLayer { unbindPreviewLayer(previewLayer) }
            previewLayer = layer
        }
        if layer.session !== session { layer.session = session }
    }

    func unbindPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        guard previewLayer === layer else { return }
        previewLayer = nil
        if layer.session != nil { layer.session = nil }
    }

    func stop() {
        generation &+= 1
        permissionTask?.cancel()
        permissionTask = nil
        let run = captureRun
        captureRun = nil
        if let previewLayer { unbindPreviewLayer(previewLayer) }
        run?.cancel()
        activeSession = nil
        status = .idle
        removeSleepObservers()
        if let run {
            captureQueue.async { [run] in
                Self.stopOnQueue(run: run)
            }
        }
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

    private func beginCaptureSession(generation currentGeneration: UInt64, run: MirrorCaptureRun) {
        guard generation == currentGeneration, captureRun === run, !run.isCancelled else { return }
        status = .starting

        captureQueue.async { [weak self, run] in
            guard !run.isCancelled else { return }
            guard let session = Self.buildCaptureSession() else {
                Task { @MainActor [weak self, run] in
                    guard let self, self.generation == currentGeneration, self.captureRun === run else { return }
                    self.status = .noCamera
                }
                return
            }
            guard !run.isCancelled else {
                Self.teardownSession(session)
                return
            }
            session.startRunning()
            guard !run.isCancelled else {
                Self.teardownSession(session)
                return
            }
            guard session.isRunning else {
                Self.teardownSession(session)
                Task { @MainActor [weak self, run] in
                    guard let self, self.generation == currentGeneration, self.captureRun === run, !run.isCancelled else { return }
                    self.status = .failed
                }
                return
            }
            guard run.publish(session) else {
                Self.teardownSession(session)
                return
            }
            Task { @MainActor [weak self, run] in
                guard let self, self.generation == currentGeneration, self.captureRun === run,
                      let session = run.session else {
                    return
                }
                self.activeSession = session
                self.status = .running
            }
        }
    }

    private nonisolated static func buildCaptureSession() -> AVCaptureSession? {
        guard let device = preferredCamera() else { return nil }

        let session = AVCaptureSession()
        do {
            let input = try AVCaptureDeviceInput(device: device)
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .medium
            guard session.canAddInput(input) else { return nil }
            session.addInput(input)
        } catch {
            return nil
        }
        return session
    }

    private nonisolated static func stopOnQueue(run: MirrorCaptureRun) {
        guard let session = run.takeSession() else { return }
        teardownSession(session)
    }

    private nonisolated static func teardownSession(_ session: AVCaptureSession) {
        if session.isRunning { session.stopRunning() }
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

    private func installSleepObservers(for observerGeneration: UInt64) {
        removeSleepObservers()
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers = [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == observerGeneration else { return }
                    self.stop()
                }
            }
        }
    }

    private func removeSleepObservers() {
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers.forEach(center.removeObserver)
        sleepObservers.removeAll()
    }
}

private final class MirrorCaptureRun: Sendable {
    private struct State: Sendable {
        var cancelled = false
        var session: AVCaptureSession?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var isCancelled: Bool {
        lock.withLock { $0.cancelled }
    }

    var session: AVCaptureSession? {
        lock.withLock { $0.session }
    }

    func cancel() {
        lock.withLock { $0.cancelled = true }
    }

    func publish(_ session: AVCaptureSession) -> Bool {
        lock.withLock {
            guard !$0.cancelled else { return false }
            $0.session = session
            return true
        }
    }

    func takeSession() -> AVCaptureSession? {
        lock.withLock { state in
            defer { state.session = nil }
            return state.session
        }
    }
}

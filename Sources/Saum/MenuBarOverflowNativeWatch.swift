import AppKit
import ApplicationServices
import CoreGraphics
import OSLog

struct OverflowNativeTarget: Equatable, Sendable {
    enum Interface: Equatable, Sendable {
        case menu(display: CGRect, baseline: Set<CGWindowID>)
        case window(CGWindowID)
        case axPanel(CGRect)
    }

    let ownerPIDs: Set<pid_t>
    let interface: Interface
}

struct OverflowNativeAXRegistration {
    let observer: AXObserver
    let notifications: [(AXUIElement, String)]
}

private let nativeWatchLog = Logger(subsystem: "com.leeinx.saum", category: "OverflowNativeWatch")

@MainActor
final class OverflowNativeWatch {
    enum Reason { case closed, openedNormalWindow, terminated, expired }

    private static var nextID: UInt = 0
    private static var axEvents: [UInt: AsyncStream<Void>.Continuation] = [:]
    private static let backoff: [Duration] = [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2)]
    private var id: UInt?
    private var workspaceObserver: NSObjectProtocol?
    private var timer: Timer?
    private var task: Task<Void, Never>?
    private var terminated: Set<pid_t> = []

    func start(
        target: OverflowNativeTarget, deadline: ContinuousClock.Instant, baselineNormalWindows: Set<CGWindowID>,
        onFinish: @escaping @MainActor (Reason) -> Void
    ) {
        stop()
        Self.nextID += 1
        let id = Self.nextID
        self.id = id
        let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        Self.axEvents[id] = signal
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            guard let pid, target.ownerPIDs.contains(pid) else { return }
            MainActor.assumeIsolated {
                guard let self, self.id == id else { return }
                self.terminated.insert(pid)
                signal.yield(())
            }
        }
        task = Task { [weak self] in
            let worker = OverflowAXWorker.shared
            let registrationDeadline = min(deadline, ContinuousClock.now + .milliseconds(350))
            let reliable = await worker.observeNativeInterface(target, id: id, deadline: registrationDeadline)
            signal.yield(())
            var retry = 0
            for await _ in events {
                guard !Task.isCancelled, let self, self.id == id else { break }
                let reason: Reason?
                if target.ownerPIDs.isSubset(of: self.terminated) {
                    reason = .terminated
                } else if ContinuousClock.now >= deadline {
                    reason = .expired
                } else {
                    let status = await worker.probeNativeInterface(target, baselineNormalWindows: baselineNormalWindows)
                    guard !Task.isCancelled, self.id == id else { break }
                    reason = status.openedNormal ? .openedNormalWindow : (status.isOpen == false ? .closed : nil)
                    if reason == nil {
                        if reliable, status.isOpen == true {
                            self.armTimer(until: deadline, signal: signal)
                        } else {
                            self.armTimer(until: min(deadline, ContinuousClock.now + Self.backoff[retry]), signal: signal)
                            retry = min(retry + 1, Self.backoff.count - 1)
                        }
                    }
                }
                if let reason {
                    self.stop()
                    onFinish(reason)
                    break
                }
            }
            await worker.removeNativeObservation(id)
        }
    }

    private func armTimer(until instant: ContinuousClock.Instant, signal: AsyncStream<Void>.Continuation) {
        timer?.invalidate()
        let delay = max(0, MenuBarOverflowController.remainingSeconds(until: instant))
        let timer = Timer(timeInterval: delay, repeats: false) { _ in signal.yield(()) }
        timer.tolerance = min(0.08, delay * 0.15)
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        self.timer = timer
    }

    func stop() {
        if let id { Self.axEvents.removeValue(forKey: id)?.finish() }
        id = nil
        timer?.invalidate()
        timer = nil
        task?.cancel()
        task = nil
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        workspaceObserver = nil
        terminated.removeAll()
    }

    isolated deinit { stop() }

    // Sources are attached to the main run loop. The refcon is a numeric ID, with no object lifetime to race.
    nonisolated static let axCallback: AXObserverCallback = { _, _, _, context in
        guard let context else { return }
        let id = UInt(bitPattern: context)
        MainActor.assumeIsolated { _ = axEvents[id]?.yield(()) }
    }
}

extension OverflowAXWorker {
    func observeNativeInterface(_ target: OverflowNativeTarget, id: UInt, deadline: ContinuousClock.Instant) -> Bool {
        guard AXIsProcessTrusted(), let context = UnsafeMutableRawPointer(bitPattern: id) else { return false }
        var registrations: [OverflowNativeAXRegistration] = []
        var reliable = !target.ownerPIDs.isEmpty
        for pid in target.ownerPIDs.sorted() {
            guard AX.axTimeout(until: deadline) != nil else {
                reliable = false
                break
            }
            var observer: AXObserver?
            let result = AXObserverCreate(pid, OverflowNativeWatch.axCallback, &observer)
            nativeWatchLog.debug("AX observer pid=\(pid, privacy: .public) status=\(result.rawValue, privacy: .public)")
            guard result == .success, let observer else {
                reliable = false
                continue
            }
            let root = AXUIElementCreateApplication(pid)
            var notifications: [(AXUIElement, String)] = []
            func register(_ element: AXUIElement, _ name: String) -> Bool {
                guard let timeout = AX.axTimeout(until: deadline) else { return false }
                AXElementHelpers.stampTimeout(element, timeout)
                let result = AXObserverAddNotification(observer, element, name as CFString, context)
                nativeWatchLog.debug("AX register pid=\(pid, privacy: .public) \(name, privacy: .public) status=\(result.rawValue, privacy: .public)")
                guard result == .success || result == .notificationAlreadyRegistered else { return false }
                notifications.append((element, name))
                return true
            }
            let created = register(root, kAXWindowCreatedNotification as String)
            let menuClosed = register(root, kAXMenuClosedNotification as String)
            _ = register(root, kAXUIElementDestroyedNotification as String)
            let panel: (AXUIElement, CGRect)?
            switch target.interface {
            case .menu: panel = nil
            case let .window(windowID):
                panel = findPanel(OverflowAXPanelRequest(pid: pid, windowID: windowID, deadline: deadline))
            case let .axPanel(frame):
                panel = findPanel(OverflowAXPanelRequest(pid: pid, expectedFrame: frame, deadline: deadline))
            }
            let closed: Bool
            if case .menu = target.interface {
                closed = menuClosed
            } else {
                _ = panel.map { register($0.0, kAXUIElementDestroyedNotification as String) }
                // Panels can hide without destroying their AX element.
                closed = false
            }
            reliable = reliable && created && closed
            if !notifications.isEmpty {
                let source = AXObserverGetRunLoopSource(observer)
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                CFRunLoopAddSource(CFRunLoopGetMain(), source, CFRunLoopMode(rawValue: RunLoop.Mode.eventTracking.rawValue as CFString))
                registrations.append(OverflowNativeAXRegistration(observer: observer, notifications: notifications))
            }
        }
        observations[id] = registrations
        return reliable
    }

    func removeNativeObservation(_ id: UInt) {
        guard let registrations = observations.removeValue(forKey: id) else { return }
        for registration in registrations {
            let source = AXObserverGetRunLoopSource(registration.observer)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, CFRunLoopMode(rawValue: RunLoop.Mode.eventTracking.rawValue as CFString))
            for (element, name) in registration.notifications {
                AXElementHelpers.stampTimeout(element, 0.02)
                _ = AXObserverRemoveNotification(registration.observer, element, name as CFString)
            }
        }
    }

    func probeNativeInterface(
        _ target: OverflowNativeTarget, baselineNormalWindows: Set<CGWindowID>? = nil
    ) -> (isOpen: Bool?, openedNormal: Bool) {
        if let baselineNormalWindows,
           target.ownerPIDs.contains(where: { !AX.normalAppWindowIDs(for: $0).isSubset(of: baselineNormalWindows) }) {
            return (false, true)
        }
        switch target.interface {
        case let .window(windowID):
            return (target.ownerPIDs.contains { AX.isWindowOnScreen(windowID, ownerPID: $0) }, false)
        case let .menu(display, baseline):
            return (AX.openedInterface(primaryPIDs: target.ownerPIDs, proxyPID: nil,
                                       baselineOnScreenIDs: baseline, menuOn: display) != nil, false)
        case let .axPanel(frame):
            guard let pid = target.ownerPIDs.first else { return (false, false) }
            let deadline = ContinuousClock.now + .milliseconds(160)
            let open = findPanel(OverflowAXPanelRequest(pid: pid, expectedFrame: frame, deadline: deadline)) != nil
            return (AX.axTimeout(until: deadline) == nil ? nil : open, false)
        }
    }
}

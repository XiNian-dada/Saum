import Darwin
import os
import XCTest
@testable import SaumCore

final class ProcessExitAndKeepAwakeTests: XCTestCase {
    func testProcessExitWatcherNotifiesAndTearsDownKQueueOnExit() throws {
        let watcher = ProcessExitWatcher()
        XCTAssertEqual(watcher.activeWatchedPIDCount, 0)

        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: "/bin/sleep")
        fixture.arguments = ["10"]
        try fixture.run()
        let pid = fixture.processIdentifier
        defer {
            if fixture.isRunning {
                kill(pid, SIGKILL)
                fixture.waitUntilExit()
            }
        }

        let fired = expectation(description: "kqueue exit notification fired")
        let result = watcher.watch(pid: pid) { _ in
            fired.fulfill()
        }
        guard case .watching(let token, let identity) = result else {
            return XCTFail("Expected .watching registration, got \(result)")
        }
        XCTAssertEqual(identity.pid, pid)
        XCTAssertEqual(identity.uid, getuid())
        XCTAssertEqual(watcher.activeWatchedPIDCount, 1)

        fixture.terminate()
        fixture.waitUntilExit()

        wait(for: [fired], timeout: 2.0)
        XCTAssertEqual(watcher.activeWatchedPIDCount, 0)

        // Cancelling an already-fired token is a safe no-op.
        watcher.cancel(token: token)
        XCTAssertEqual(watcher.activeWatchedPIDCount, 0)
    }

    func testProcessExitWatcherSharedTokensAllowIndependentCancellation() throws {
        let watcher = ProcessExitWatcher()

        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: "/bin/sleep")
        fixture.arguments = ["10"]
        try fixture.run()
        let pid = fixture.processIdentifier
        defer {
            if fixture.isRunning {
                kill(pid, SIGKILL)
                fixture.waitUntilExit()
            }
        }

        let firstCancelledHit = expectation(description: "cancelled consumer must not fire")
        firstCancelledHit.isInverted = true
        let secondConsumerFired = expectation(description: "remaining shared consumer must fire")

        guard case .watching(let token1, _) = watcher.watch(pid: pid, onExit: { _ in
            firstCancelledHit.fulfill()
        }) else {
            return XCTFail("Expected token1 to register")
        }

        guard case .watching(_, _) = watcher.watch(pid: pid, onExit: { _ in
            secondConsumerFired.fulfill()
        }) else {
            return XCTFail("Expected token2 to register")
        }

        XCTAssertEqual(watcher.activeWatchedPIDCount, 1)
        watcher.cancel(token: token1)
        XCTAssertEqual(watcher.activeWatchedPIDCount, 1)

        fixture.terminate()
        fixture.waitUntilExit()

        wait(for: [secondConsumerFired, firstCancelledHit], timeout: 2.0)
        XCTAssertEqual(watcher.activeWatchedPIDCount, 0)
    }

    func testProcessExitWatcherRejectsExitedPIDAndSelf() throws {
        let watcher = ProcessExitWatcher()
        XCTAssertEqual(watcher.watch(pid: getpid(), onExit: { _ in }), .permissionDenied)

        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try fixture.run()
        fixture.waitUntilExit()

        XCTAssertEqual(watcher.watch(pid: fixture.processIdentifier, onExit: { _ in }), .alreadyExited)
        XCTAssertEqual(watcher.activeWatchedPIDCount, 0)
    }
}


private final class MockPowerAssertionBacking: PowerAssertionBacking, Sendable {
    private struct State: Sendable {
        var nextID: UInt32 = 100
        var failOnCallIndex: Int?
        var callCount = 0
        var acquired: [(id: UInt32, type: PowerAssertionType, reason: String)] = []
        var released: [UInt32] = []
    }

    private let state: OSAllocatedUnfairLock<State> = OSAllocatedUnfairLock(initialState: State())

    var failOnCallIndex: Int? {
        get { state.withLock { $0.failOnCallIndex } }
        set { state.withLock { $0.failOnCallIndex = newValue } }
    }

    var acquired: [(id: UInt32, type: PowerAssertionType, reason: String)] {
        state.withLock { $0.acquired }
    }

    var released: [UInt32] {
        state.withLock { $0.released }
    }

    func acquire(type: PowerAssertionType, reason: String) -> UInt32? {
        state.withLock { state in
            let callIndex = state.callCount
            state.callCount += 1
            if state.failOnCallIndex == callIndex { return nil }
            let id = state.nextID
            state.nextID += 1
            state.acquired.append((id: id, type: type, reason: reason))
            return id
        }
    }

    func release(id: UInt32) {
        state.withLock { $0.released.append(id) }
    }
}

final class KeepAwakeTests: XCTestCase {
    private func makeBattery(chargePercent: Int, isExternalConnected: Bool, isPresent: Bool = true) -> BatteryTelemetry {
        BatteryTelemetry(
            isPresent: isPresent,
            chargePercent: chargePercent,
            isExternalConnected: isExternalConnected,
            isCharging: isExternalConnected,
            isFullyCharged: false,
            timeRemainingMinutes: nil,
            designCapacityMah: 5000,
            rawMaxCapacityMah: 4900,
            nominalMaxCapacityMah: 4900,
            rawCurrentCapacityMah: chargePercent * 49,
            cycleCount: 12,
            batteryTempC: 30.0,
            batteryAmperageMa: 0,
            batteryVoltageMv: 12000,
            batteryPowerW: nil,
            systemPowerW: nil,
            adapterPowerW: nil,
            adapterWatts: nil,
            adapterVoltageMv: nil,
            adapterAmperageMa: nil,
            adapterName: nil,
            adapterManufacturer: nil,
            adapterSerial: nil,
            batterySerial: nil,
            isLowPowerModeEnabled: false,
            isChargingInhibitedSMC: false,
            isAdapterInhibitedSMC: false,
            supportsChargeControl: true,
            supportsDischargeControl: true
        )
    }

    func testAssertionManagerLifecycleAndGaplessModeSwitch() {
        let backing = MockPowerAssertionBacking()
        let manager = KeepAwakeAssertionManager(backing: backing)

        // System-only mode acquires a single idle system sleep assertion.
        XCTAssertTrue(manager.activate(kind: .preventSystemSleepOnly, reason: "Timed"))
        XCTAssertEqual(manager.currentAssertionIDsForTesting, [100])
        XCTAssertEqual(backing.acquired.map(\.type), [.preventIdleSystemSleep])
        XCTAssertEqual(backing.released, [])

        // Activating the same assertion kind reuses the existing assertion cleanly.
        XCTAssertTrue(manager.activate(kind: .preventSystemSleepOnly, reason: "Timed 2"))
        XCTAssertEqual(backing.acquired.count, 1)
        XCTAssertEqual(backing.released, [])

        // Switching to display+system sleep acquires both system & display assertions (`caffeinate -di`) before releasing the old ID.
        XCTAssertTrue(manager.activate(kind: .preventDisplayAndSystemSleep, reason: "Display"))
        XCTAssertEqual(manager.currentAssertionIDsForTesting, [101, 102])
        XCTAssertEqual(backing.acquired.map(\.type), [.preventIdleSystemSleep, .preventIdleSystemSleep, .preventIdleDisplaySleep])
        XCTAssertEqual(backing.released, [100])

        // Idempotent deactivation releases both active assertions.
        manager.deactivate()
        XCTAssertEqual(manager.currentAssertionIDsForTesting, [])
        XCTAssertNil(manager.currentAssertionIDForTesting)
        XCTAssertEqual(backing.released, [100, 101, 102])
        manager.deactivate()
        XCTAssertEqual(backing.released, [100, 101, 102])
    }

    func testAssertionManagerDeinitReleasesActiveAssertion() {
        let backing = MockPowerAssertionBacking()
        do {
            let manager = KeepAwakeAssertionManager(backing: backing)
            XCTAssertTrue(manager.activate(kind: .preventDisplayAndSystemSleep, reason: "Scoped"))
            XCTAssertEqual(backing.released, [])
        }
        XCTAssertEqual(backing.released, [100, 101])
    }

    func testAssertionManagerPartialFailureRollsBackAndRetainsPrevious() {
        let backing = MockPowerAssertionBacking()
        let manager = KeepAwakeAssertionManager(backing: backing)
        XCTAssertTrue(manager.activate(kind: .preventSystemSleepOnly, reason: "Initial"))

        // Second call inside `preventDisplayAndSystemSleep` fails at call index 2 (after call 1 succeeded with ID 101).
        backing.failOnCallIndex = 2
        XCTAssertFalse(manager.activate(kind: .preventDisplayAndSystemSleep, reason: "Upgrade"))
        XCTAssertEqual(manager.currentAssertionIDsForTesting, [100])
        XCTAssertEqual(backing.released, [101])
    }

    func testLowBatteryPolicyThresholds() {
        XCTAssertFalse(KeepAwakePolicy.shouldAutoReleaseForLowBattery(telemetry: nil, isActive: true))
        XCTAssertFalse(KeepAwakePolicy.shouldAutoReleaseForLowBattery(
            telemetry: makeBattery(chargePercent: 21, isExternalConnected: false),
            isActive: true
        ))
        XCTAssertTrue(KeepAwakePolicy.shouldAutoReleaseForLowBattery(
            telemetry: makeBattery(chargePercent: 20, isExternalConnected: false),
            isActive: true
        ))
        XCTAssertTrue(KeepAwakePolicy.shouldAutoReleaseForLowBattery(
            telemetry: makeBattery(chargePercent: 14, isExternalConnected: false),
            isActive: true
        ))
        XCTAssertFalse(KeepAwakePolicy.shouldAutoReleaseForLowBattery(
            telemetry: makeBattery(chargePercent: 14, isExternalConnected: true),
            isActive: true
        ))
        XCTAssertFalse(KeepAwakePolicy.shouldAutoReleaseForLowBattery(
            telemetry: makeBattery(chargePercent: 10, isExternalConnected: false),
            isActive: false
        ))
    }

    func testKeepAwakeStateRemainingFractionExpirationAndLabels() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let timed = KeepAwakeState(mode: .timed(duration: 3600, startedAt: start, endDate: start.addingTimeInterval(3600)))
        XCTAssertFalse(timed.preventsDisplaySleep)
        XCTAssertEqual(timed.assertionKind, .preventSystemSleepOnly)
        XCTAssertEqual(timed.remainingSeconds(at: start.addingTimeInterval(900)) ?? -1, 2700, accuracy: 0.001)
        XCTAssertEqual(timed.remainingFraction(at: start.addingTimeInterval(900)) ?? -1, 0.75, accuracy: 0.001)
        XCTAssertFalse(timed.isExpired(at: start.addingTimeInterval(3599)))
        XCTAssertTrue(timed.isExpired(at: start.addingTimeInterval(3600)))
        XCTAssertEqual(timed.formattedCompactLabel(at: start, language: .en), "1h")
        XCTAssertEqual(timed.formattedCompactLabel(at: start.addingTimeInterval(1800), language: .en), "30m")

        let timedDisplay = KeepAwakeState(
            mode: .timed(duration: 3600, startedAt: start, endDate: start.addingTimeInterval(3600)),
            preventsDisplaySleep: true
        )
        XCTAssertEqual(timedDisplay.assertionKind, .preventDisplayAndSystemSleep)
        XCTAssertTrue(timedDisplay.formattedStatusSummary(at: start, language: .en).contains("display awake"))

        let indefinite = KeepAwakeState(mode: .indefinite(startedAt: start))
        XCTAssertEqual(indefinite.assertionKind, .preventSystemSleepOnly)
        XCTAssertNil(indefinite.remainingSeconds(at: start))
        XCTAssertFalse(indefinite.isExpired(at: start.addingTimeInterval(99_999)))
        XCTAssertEqual(indefinite.formattedCompactLabel(at: start, language: .en), "∞")
        XCTAssertTrue(indefinite.formattedStatusSummary(at: start, language: .en).contains("display can sleep"))

        let legacyJSON = #"{"menuBarDotOnly":false}"#
        let decodedLegacy = try JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decodedLegacy.keepAwakePreventDisplaySleep)

        let processBound = KeepAwakeState(mode: .untilProcessExits(
            pid: 4242,
            name: "xcodebuild",
            startedAt: start,
            processStartedAt: start,
            appBundlePID: nil,
            appDisplayName: nil
        ))
        XCTAssertEqual(processBound.assertionKind, .preventSystemSleepOnly)
        XCTAssertEqual(processBound.formattedCompactLabel(at: start, language: .zhHans), "xcodebuild")
        XCTAssertTrue(processBound.formattedStatusSummary(at: start, language: .en).contains("xcodebuild"))
    }
}

import Darwin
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


private final class MockPowerAssertionBacking: PowerAssertionBacking, @unchecked Sendable {
    private let lock = NSLock()
    var nextID: UInt32 = 100
    var shouldFail = false
    var acquired: [(id: UInt32, kind: KeepAwakeAssertionKind, reason: String)] = []
    var released: [UInt32] = []

    func acquire(kind: KeepAwakeAssertionKind, reason: String) -> UInt32? {
        lock.lock()
        defer { lock.unlock() }
        if shouldFail { return nil }
        let id = nextID
        nextID += 1
        acquired.append((id: id, kind: kind, reason: reason))
        return id
    }

    func release(id: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        released.append(id)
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

        XCTAssertTrue(manager.activate(kind: .preventDisplayAndSystemSleep, reason: "Timed"))
        XCTAssertEqual(manager.currentAssertionIDForTesting, 100)
        XCTAssertEqual(backing.acquired.count, 1)
        XCTAssertEqual(backing.released, [])

        // Activating the same assertion kind reuses the existing assertion cleanly.
        XCTAssertTrue(manager.activate(kind: .preventDisplayAndSystemSleep, reason: "Timed 2"))
        XCTAssertEqual(backing.acquired.count, 1)
        XCTAssertEqual(backing.released, [])

        // Switching to process-bound system-only sleep acquires the new ID before releasing the old ID.
        XCTAssertTrue(manager.activate(kind: .preventSystemSleepOnly, reason: "xcodebuild"))
        XCTAssertEqual(manager.currentAssertionIDForTesting, 101)
        XCTAssertEqual(backing.acquired.count, 2)
        XCTAssertEqual(backing.acquired[1].kind, .preventSystemSleepOnly)
        XCTAssertEqual(backing.released, [100])

        // Idempotent deactivation.
        manager.deactivate()
        XCTAssertNil(manager.currentAssertionIDForTesting)
        XCTAssertEqual(backing.released, [100, 101])
        manager.deactivate()
        XCTAssertEqual(backing.released, [100, 101])
    }

    func testAssertionManagerDeinitReleasesActiveAssertion() {
        let backing = MockPowerAssertionBacking()
        do {
            let manager = KeepAwakeAssertionManager(backing: backing)
            XCTAssertTrue(manager.activate(kind: .preventDisplayAndSystemSleep, reason: "Scoped"))
            XCTAssertEqual(backing.released, [])
        }
        XCTAssertEqual(backing.released, [100])
    }

    func testAssertionManagerRetainsPreviousOnFailure() {
        let backing = MockPowerAssertionBacking()
        let manager = KeepAwakeAssertionManager(backing: backing)
        XCTAssertTrue(manager.activate(kind: .preventDisplayAndSystemSleep, reason: "Initial"))

        backing.shouldFail = true
        XCTAssertFalse(manager.activate(kind: .preventSystemSleepOnly, reason: "Fallback"))
        XCTAssertEqual(manager.currentAssertionIDForTesting, 100)
        XCTAssertEqual(backing.released, [])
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

    func testKeepAwakeStateRemainingFractionExpirationAndLabels() {
        let start = Date(timeIntervalSince1970: 1_000)
        let timed = KeepAwakeState(mode: .timed(duration: 3600, startedAt: start, endDate: start.addingTimeInterval(3600)))
        XCTAssertEqual(timed.assertionKind, .preventDisplayAndSystemSleep)
        XCTAssertEqual(timed.remainingSeconds(at: start.addingTimeInterval(900)) ?? -1, 2700, accuracy: 0.001)
        XCTAssertEqual(timed.remainingFraction(at: start.addingTimeInterval(900)) ?? -1, 0.75, accuracy: 0.001)
        XCTAssertFalse(timed.isExpired(at: start.addingTimeInterval(3599)))
        XCTAssertTrue(timed.isExpired(at: start.addingTimeInterval(3600)))
        XCTAssertEqual(timed.formattedCompactLabel(at: start, language: .en), "1h")
        XCTAssertEqual(timed.formattedCompactLabel(at: start.addingTimeInterval(1800), language: .en), "30m")

        let indefinite = KeepAwakeState(mode: .indefinite(startedAt: start))
        XCTAssertEqual(indefinite.assertionKind, .preventDisplayAndSystemSleep)
        XCTAssertNil(indefinite.remainingSeconds(at: start))
        XCTAssertFalse(indefinite.isExpired(at: start.addingTimeInterval(99_999)))
        XCTAssertEqual(indefinite.formattedCompactLabel(at: start, language: .en), "∞")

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

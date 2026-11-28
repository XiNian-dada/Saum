import XCTest
@testable import SysPulseCore

final class NotchSystemEventTests: XCTestCase {
    private func sampleBattery(
        percent: Int,
        isExternal: Bool,
        isCharging: Bool,
        chargingInhibited: Bool = false
    ) -> BatteryTelemetry {
        BatteryTelemetry(
            isPresent: true,
            chargePercent: percent,
            isExternalConnected: isExternal,
            isCharging: isCharging,
            isFullyCharged: !isCharging && percent >= 100,
            timeRemainingMinutes: nil,
            designCapacityMah: 6000,
            rawMaxCapacityMah: 5880,
            nominalMaxCapacityMah: 5880,
            rawCurrentCapacityMah: 5880 * percent / 100,
            cycleCount: 100,
            batteryTempC: 30,
            batteryAmperageMa: isCharging ? 1500 : -800,
            batteryVoltageMv: 12000,
            batteryPowerW: nil,
            systemPowerW: nil,
            adapterPowerW: nil,
            adapterWatts: isExternal ? 67 : nil,
            adapterVoltageMv: nil,
            adapterAmperageMa: nil,
            adapterName: nil,
            adapterManufacturer: nil,
            adapterSerial: nil,
            batterySerial: nil,
            isLowPowerModeEnabled: false,
            isChargingInhibitedSMC: chargingInhibited,
            isAdapterInhibitedSMC: false,
            supportsChargeControl: true,
            supportsDischargeControl: true
        )
    }

    func testBatteryMilestoneTrackerAbsorbsBaselineAndAppliesHysteresis() {
        var tracker = BatteryMilestoneTracker()

        // Startup baseline at 18% on battery should NOT spam an alert immediately.
        XCTAssertNil(tracker.update(telemetry: sampleBattery(percent: 18, isExternal: false, isCharging: false), chargeLimitEnabled: false, chargeLimitPercent: 80))

        // Dropping to 10% fires critical10 once.
        let crit = tracker.update(telemetry: sampleBattery(percent: 10, isExternal: false, isCharging: false), chargeLimitEnabled: false, chargeLimitPercent: 80)
        XCTAssertEqual(crit?.kind, .critical10)
        XCTAssertNil(tracker.update(telemetry: sampleBattery(percent: 9, isExternal: false, isCharging: false), chargeLimitEnabled: false, chargeLimitPercent: 80))

        // Charging up to 79% then stopping at 80% with charge limit fires chargeLimitReached once.
        XCTAssertNil(tracker.update(telemetry: sampleBattery(percent: 78, isExternal: true, isCharging: true), chargeLimitEnabled: true, chargeLimitPercent: 80))
        let limit = tracker.update(telemetry: sampleBattery(percent: 80, isExternal: true, isCharging: false, chargingInhibited: true), chargeLimitEnabled: true, chargeLimitPercent: 80)
        XCTAssertEqual(limit?.kind, .chargeLimitReached(limitPercent: 80))
        XCTAssertNil(tracker.update(telemetry: sampleBattery(percent: 80, isExternal: true, isCharging: false, chargingInhibited: true), chargeLimitEnabled: true, chargeLimitPercent: 80))

        // Charging to 100% without limit fires fullyCharged once.
        XCTAssertNil(tracker.update(telemetry: sampleBattery(percent: 99, isExternal: true, isCharging: true), chargeLimitEnabled: false, chargeLimitPercent: 80))
        let full = tracker.update(telemetry: sampleBattery(percent: 100, isExternal: true, isCharging: false), chargeLimitEnabled: false, chargeLimitPercent: 80)
        XCTAssertEqual(full?.kind, .fullyCharged)
        XCTAssertNil(tracker.update(telemetry: sampleBattery(percent: 100, isExternal: true, isCharging: false), chargeLimitEnabled: false, chargeLimitPercent: 80))

        // Discharging down to 20% after recharging fires low20 cleanly.
        XCTAssertNil(tracker.update(telemetry: sampleBattery(percent: 25, isExternal: false, isCharging: false), chargeLimitEnabled: false, chargeLimitPercent: 80))
        let low = tracker.update(telemetry: sampleBattery(percent: 20, isExternal: false, isCharging: false), chargeLimitEnabled: false, chargeLimitPercent: 80)
        XCTAssertEqual(low?.kind, .low20)
    }

    func testVolumeStateSymbolAndMeaningfulChangeThreshold() {
        let muted = NotchVolumeState(level: 0.6, isMuted: true)
        XCTAssertEqual(muted.symbolName, "speaker.slash.fill")
        XCTAssertEqual(muted.percent, 0)

        let low = NotchVolumeState(level: 0.20, isMuted: false)
        XCTAssertEqual(low.symbolName, "speaker.wave.1.fill")
        XCTAssertEqual(low.percent, 20)

        let mid = NotchVolumeState(level: 0.50, isMuted: false)
        XCTAssertEqual(mid.symbolName, "speaker.wave.2.fill")

        let high = NotchVolumeState(level: 0.85, isMuted: false)
        XCTAssertEqual(high.symbolName, "speaker.wave.3.fill")

        XCTAssertFalse(high.hasMeaningfulChange(from: NotchVolumeState(level: 0.852, isMuted: false)))
        XCTAssertTrue(high.hasMeaningfulChange(from: NotchVolumeState(level: 0.90, isMuted: false)))
        XCTAssertTrue(muted.hasMeaningfulChange(from: NotchVolumeState(level: 0.6, isMuted: false)))
    }

    func testNetworkTransitionTrackerFiltersBaselineAndNoOpChurn() {
        var tracker = NetworkTransitionTracker()

        // Baseline Wi-Fi absorbed silently.
        XCTAssertNil(tracker.update(NetworkPathSnapshot(isSatisfied: true, isExpensive: false, interface: .wifi)))
        // Same Wi-Fi emits nothing.
        XCTAssertNil(tracker.update(NetworkPathSnapshot(isSatisfied: true, isExpensive: false, interface: .wifi)))

        // Switch to iPhone Personal Hotspot emits connectedHotspot.
        let hotspot = tracker.update(NetworkPathSnapshot(isSatisfied: true, isExpensive: true, interface: .wifi))
        XCTAssertEqual(hotspot?.kind, .connectedHotspot)

        // Drop offline emits wentOffline.
        let offline = tracker.update(NetworkPathSnapshot(isSatisfied: false, isExpensive: false, interface: .other))
        XCTAssertEqual(offline?.kind, .wentOffline)

        // Back online emits restoredOnline.
        let restored = tracker.update(NetworkPathSnapshot(isSatisfied: true, isExpensive: false, interface: .wiredEthernet))
        XCTAssertEqual(restored?.kind, .restoredOnline(interface: .wiredEthernet))
    }

    func testBluetoothPeripheralTrackerLifecycleAndLowBatteryHysteresis() {
        XCTAssertEqual(BluetoothPeripheralKind.classify(usagePage: 0x01, usage: 0x06, productName: "Magic Keyboard"), .keyboard)
        XCTAssertEqual(BluetoothPeripheralKind.classify(usagePage: 0x01, usage: 0x02, productName: "MX Master 3S"), .mouse)
        XCTAssertEqual(BluetoothPeripheralKind.classify(usagePage: 0x01, usage: 0x02, productName: "Magic Trackpad"), .trackpad)
        XCTAssertEqual(BluetoothPeripheralKind.classify(usagePage: 0x01, usage: 0x05, productName: "DualSense"), .gamepad)

        var tracker = BluetoothPeripheralTracker()
        let existingKB = BluetoothPeripheralDevice(id: "kb-1", name: "Magic Keyboard", kind: .keyboard, batteryPercent: 80)
        tracker.seedBaseline([existingKB])

        // Re-reporting baseline device is silent.
        XCTAssertNil(tracker.deviceConnected(existingKB))

        // New mouse connection emits connected.
        let mouse = BluetoothPeripheralDevice(id: "m-1", name: "Magic Mouse", kind: .mouse, batteryPercent: 45)
        let conn = tracker.deviceConnected(mouse)
        XCTAssertEqual(conn?.event, .connected)
        XCTAssertEqual(conn?.kind, .mouse)

        // Low battery fires once at <= 15%, resets only at >= 22%.
        let low = tracker.deviceBatteryUpdated(id: "m-1", batteryPercent: 12)
        XCTAssertEqual(low?.event, .lowBattery)
        XCTAssertNil(tracker.deviceBatteryUpdated(id: "m-1", batteryPercent: 10))
        XCTAssertNil(tracker.deviceBatteryUpdated(id: "m-1", batteryPercent: 25))
        XCTAssertEqual(tracker.deviceBatteryUpdated(id: "m-1", batteryPercent: 14)?.event, .lowBattery)

        // Disconnection emits disconnected.
        let disc = tracker.deviceDisconnected(id: "m-1")
        XCTAssertEqual(disc?.event, .disconnected)
    }

    func testNotchTimerStatePauseResumeAndFormatting() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let timer = NotchTimerState(totalDuration: 15 * 60, startedAt: start)
        XCTAssertEqual(timer.formattedClock(at: start), "15:00")
        XCTAssertEqual(timer.compactRingComponents(at: start, language: .zhHans).value, "15")
        XCTAssertEqual(timer.compactRingComponents(at: start, language: .zhHans).unit, "分")

        let afterTen = start.addingTimeInterval(10 * 60)
        let paused = timer.paused(at: afterTen)
        XCTAssertTrue(paused.isPaused)
        XCTAssertEqual(paused.remainingSeconds(at: afterTen.addingTimeInterval(120)), 300, accuracy: 0.1)

        let resumed = paused.resumed(at: afterTen.addingTimeInterval(120))
        XCTAssertFalse(resumed.isPaused)
        XCTAssertEqual(resumed.remainingSeconds(at: afterTen.addingTimeInterval(120)), 300, accuracy: 0.1)

        let final45s = start.addingTimeInterval(15 * 60 - 45)
        XCTAssertEqual(timer.compactRingComponents(at: final45s, language: .en).value, "45")
        XCTAssertEqual(timer.compactRingComponents(at: final45s, language: .en).unit, "s")
    }

    func testBrightnessStateFilterIgnoresALSDriftAndDetectsUserSteps() {
        let lowBright = NotchVolumeState(kind: .displayBrightness, level: 0.25, isMuted: true)
        XCTAssertFalse(lowBright.isMuted)
        XCTAssertEqual(lowBright.symbolName, "sun.min.fill")
        XCTAssertEqual(lowBright.percent, 25)

        let highBright = NotchVolumeState(kind: .displayBrightness, level: 0.80, isMuted: false)
        XCTAssertEqual(highBright.symbolName, "sun.max.fill")

        let kbLight = NotchVolumeState(kind: .keyboardBacklight, level: 0.70, isMuted: false)
        XCTAssertEqual(kbLight.symbolName, "light.max")

        var filter = BrightnessChangeFilter()
        // Baseline absorbed silently
        XCTAssertNil(filter.accept(0.50, at: 0.0))
        // Gradual ambient auto-brightness drift (0.004 every 2s) must NEVER flash the HUD even across 10 ticks
        for step in 1...10 {
            XCTAssertNil(filter.accept(0.50 + Double(step) * 0.004, at: Double(step) * 2.0))
        }
        // User brightness key step (+0.0625) fires immediately
        let stepped = filter.accept(0.54 + 0.0625, at: 22.0)
        XCTAssertNotNil(stepped)
        XCTAssertEqual(stepped ?? 0, 0.6025, accuracy: 0.001)

        // Smooth macOS brightness key ramp (10 frames at 60Hz, +0.006 per frame) must accumulate and fire cleanly
        var rampFilter = BrightnessChangeFilter()
        XCTAssertNil(rampFilter.accept(0.50, at: 0.0))
        var rampOutputs: [Double] = []
        for frame in 1...10 {
            if let v = rampFilter.accept(0.50 + Double(frame) * 0.006, at: 10.0 + Double(frame) * 0.016) {
                rampOutputs.append(v)
            }
        }
        XCTAssertFalse(rampOutputs.isEmpty)
        XCTAssertEqual(rampOutputs.last ?? 0, 0.56, accuracy: 0.001)
    }

    func testPrivacySensorTrackerAbsorbsBaselineAndDeduplicatesTransitions() {
        var tracker = PrivacySensorTracker()
        // Baseline already active at launch -> absorbed silently
        XCTAssertTrue(tracker.update(PrivacySensorSnapshot(cameraActive: false, microphoneActive: true, microphoneDeviceName: "MacBook Pro")).isEmpty)
        // Repeat identical snapshot -> no spam
        XCTAssertTrue(tracker.update(PrivacySensorSnapshot(cameraActive: false, microphoneActive: true, microphoneDeviceName: "MacBook Pro")).isEmpty)

        // Camera turns on
        let camOn = tracker.update(PrivacySensorSnapshot(cameraActive: true, cameraDeviceName: "FaceTime HD", microphoneActive: true, microphoneDeviceName: "MacBook Pro"))
        XCTAssertEqual(camOn.count, 1)
        XCTAssertEqual(camOn[0].kind, .camera)
        XCTAssertTrue(camOn[0].isActive)
        XCTAssertEqual(camOn[0].deviceName, "FaceTime HD")

        // Both turn off simultaneously -> remembers previous device names cleanly
        let bothOff = tracker.update(PrivacySensorSnapshot(cameraActive: false, microphoneActive: false))
        XCTAssertEqual(bothOff.count, 2)
        XCTAssertFalse(bothOff[0].isActive)
        XCTAssertFalse(bothOff[1].isActive)
    }

    func testNewNotchPreferencesDecodeBackwardCompatibly() throws {
        let legacyJSON = #"{"notchIslandEnabled":true}"#
        let prefs = try JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(prefs.notchShowBatteryMilestones)
        XCTAssertTrue(prefs.notchShowBluetoothPeripherals)
        XCTAssertTrue(prefs.notchShowAudioConnections)
        XCTAssertTrue(prefs.notchShowVolumeHUD)
        XCTAssertTrue(prefs.notchShowBrightnessHUD)
        XCTAssertTrue(prefs.notchShowPrivacyIndicators)
        XCTAssertTrue(prefs.notchShowNetworkStatus)

        let explicitOffJSON = #"{"notchShowVolumeHUD":false,"notchShowBrightnessHUD":false,"notchShowPrivacyIndicators":false}"#
        let offPrefs = try JSONDecoder().decode(UserPreferences.self, from: Data(explicitOffJSON.utf8))
        XCTAssertFalse(offPrefs.notchShowVolumeHUD)
        XCTAssertFalse(offPrefs.notchShowBrightnessHUD)
        XCTAssertFalse(offPrefs.notchShowPrivacyIndicators)
    }
}

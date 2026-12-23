import XCTest
@testable import SaumCore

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

    func testNetworkSleepCancelsPendingLossAndWakeCoalescesRoaming() {
        let start = ContinuousClock.now
        let wake = start + .seconds(60)
        let wifi = NetworkPathSnapshot(isSatisfied: true, isExpensive: false, interface: .wifi)
        let offline = NetworkPathSnapshot(isSatisfied: false, isExpensive: false, interface: .other)
        var paths = NetworkPathSettler()
        paths.receive(wifi, at: start)
        XCTAssertNil(paths.deadline)
        paths.receive(offline, at: start + .seconds(1))
        XCTAssertEqual(paths.deadline, start + .milliseconds(2400))
        paths.willSleep()
        XCTAssertNil(paths.deadline)
        XCTAssertNil(paths.settle(at: wake))
        paths.didWake(at: wake)
        XCTAssertNil(paths.settle(at: wake + .seconds(3)))
        paths.receive(wifi, at: wake + .seconds(4))
        XCTAssertEqual(paths.deadline, wake + .milliseconds(5400))
        XCTAssertNil(paths.settle(at: wake + .seconds(6)))
        XCTAssertNil(paths.deadline)
    }

    func testNetworkWakeDeliversStableLossRestorationAndHotspotOnce() {
        let start = ContinuousClock.now
        let wake = start + .seconds(60)
        let wifi = NetworkPathSnapshot(isSatisfied: true, isExpensive: false, interface: .wifi)
        var paths = NetworkPathSettler()
        paths.receive(wifi, at: start)
        paths.willSleep()
        paths.receive(NetworkPathSnapshot(isSatisfied: false, isExpensive: false, interface: .other), at: start + .seconds(1))
        XCTAssertNil(paths.deadline)
        paths.didWake(at: wake)
        XCTAssertEqual(paths.settle(at: wake + .seconds(5))?.kind, .wentOffline)
        XCTAssertNil(paths.settle(at: wake + .seconds(6)))
        paths.receive(wifi, at: wake + .seconds(7))
        XCTAssertEqual(paths.settle(at: wake + .seconds(9))?.kind, .restoredOnline(interface: .wifi))
        paths.willSleep()
        paths.didWake(at: wake + .seconds(20))
        XCTAssertNil(paths.deadline)
        paths.receive(NetworkPathSnapshot(isSatisfied: true, isExpensive: true, interface: .wifi), at: wake + .seconds(21))
        XCTAssertEqual(paths.settle(at: wake + .seconds(25))?.kind, .connectedHotspot)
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

    func testNotchTimerStateExtendBreakAndPresetSanitization() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let running = NotchTimerState(totalDuration: 15 * 60, startedAt: start, isBreak: true)
        let checkAt = start.addingTimeInterval(5 * 60) // 10:00 left

        // Extending a running timer preserves id & isBreak and adds delta to remaining and totalDuration.
        let extended = running.extended(by: 5 * 60, at: checkAt)
        XCTAssertEqual(extended.id, running.id)
        XCTAssertTrue(extended.isBreak)
        XCTAssertEqual(extended.remainingSeconds(at: checkAt), 15 * 60, accuracy: 0.1)
        XCTAssertEqual(extended.totalDuration, 20 * 60, accuracy: 0.1)
        XCTAssertEqual(extended.remainingFraction(at: checkAt), 0.75, accuracy: 0.01)

        // Extending a paused timer keeps it paused with updated pausedRemaining.
        let paused = running.paused(at: checkAt)
        let extendedPaused = paused.extended(by: 5 * 60, at: checkAt.addingTimeInterval(30))
        XCTAssertTrue(extendedPaused.isPaused)
        XCTAssertEqual(extendedPaused.id, paused.id)
        XCTAssertTrue(extendedPaused.isBreak)
        XCTAssertEqual(extendedPaused.remainingSeconds(at: checkAt.addingTimeInterval(120)), 15 * 60, accuracy: 0.1)

        // Extending caps at maxTotalDuration.
        let capped = running.extended(by: 10 * 3600, at: checkAt, maxTotalDuration: 3600)
        XCTAssertEqual(capped.remainingSeconds(at: checkAt), 3600, accuracy: 0.1)
        XCTAssertEqual(capped.totalDuration, 3600, accuracy: 0.1)

        // Decrement clamps at 60s and becomes a no-op once at <= 60s.
        let shortRunning = NotchTimerState(totalDuration: 90, startedAt: start)
        let clamped = shortRunning.extended(by: -60, at: start)
        XCTAssertEqual(clamped.remainingSeconds(at: start), 60, accuracy: 0.1)
        XCTAssertEqual(clamped.extended(by: -60, at: start), clamped)

        // UserPreferences focus timer preset sanitization & legacy decoding.
        XCTAssertEqual(UserPreferences.sanitizedFocusTimerPresets([]), [5, 15, 25])
        XCTAssertEqual(UserPreferences.sanitizedFocusTimerPresets([0, 300]), [1, 180, 25])
        XCTAssertEqual(UserPreferences.sanitizedFocusTimerPresets([10, 20, 45, 90]), [10, 20, 45])

        let legacy = try JSONDecoder().decode(UserPreferences.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.focusTimerPresetsMinutes, [5, 15, 25])
        XCTAssertEqual(legacy.primaryFocusTimerMinutes, 25)
    }

    func testVolumeBoundaryChangesSurviveNoiseFilterAndSuppressRouteJumps() {
        func volume(_ level: Double) -> NotchVolumeState {
            NotchVolumeState(level: level, isMuted: false)
        }

        for (near, edge) in [(0.993, 1.0), (0.994, 0.995), (0.007, 0.0), (0.006, 0.005)] {
            XCTAssertTrue(volume(edge).hasMeaningfulChange(from: volume(near)))
            XCTAssertTrue(volume(near).hasMeaningfulChange(from: volume(edge)))
            XCTAssertFalse(volume(edge).hasMeaningfulChange(from: volume(edge)))
        }
        XCTAssertEqual(volume(0.005).percent, 0)
        XCTAssertEqual(volume(0.995).percent, 100)
        XCTAssertEqual(volume(0.005).boundary, .minimum)
        XCTAssertEqual(volume(0.995).boundary, .maximum)
        XCTAssertEqual(NotchVolumeState(level: 1, isMuted: true).boundary, .minimum)

        let start = ContinuousClock.now
        var filter = VolumeChangeFilter()
        XCTAssertFalse(filter.accept(volume(0.993), at: start))
        XCTAssertTrue(filter.accept(volume(1), at: start))
        filter.reset(baseline: volume(0.4), routeChangedAt: start)
        XCTAssertFalse(filter.accept(volume(1), at: start.advanced(by: .milliseconds(449))))
        XCTAssertFalse(filter.accept(volume(1), at: start.advanced(by: .milliseconds(450))))
        XCTAssertTrue(filter.accept(volume(0.993), at: start.advanced(by: .milliseconds(450))))
        XCTAssertFalse(filter.accept(volume(0.99), at: start.advanced(by: .milliseconds(500))))
    }

    func testBrightnessBoundarySubstepsOnlyAnimateDuringAnActiveRamp() {
        var filter = BrightnessChangeFilter()
        filter.reset(baseline: 0.994, at: 0)
        XCTAssertNil(filter.accept(0.996, at: 2))
        XCTAssertEqual(filter.accept(0.90, at: 3), 0.90)
        XCTAssertEqual(filter.accept(0.994, at: 3.1), 0.994)
        XCTAssertEqual(filter.accept(0.996, at: 3.2), 0.996)
        XCTAssertEqual(filter.accept(0.994, at: 3.3), 0.994)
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

    func testHardwareCacheReusesListenerSnapshotsAndReconcilesMissedSignals() {
        let start = ContinuousClock.now
        var cache = PrivacyHardwareCache()
        XCTAssertTrue(cache.needsReconciliation(at: start))
        cache.record(.init(), listenersComplete: true, at: start)
        for tick in 1..<12 {
            XCTAssertFalse(cache.needsReconciliation(at: start.advanced(by: .milliseconds(2500 * tick))))
        }
        XCTAssertTrue(cache.needsReconciliation(at: start.advanced(by: .seconds(30))))
        let retry = start.advanced(by: .seconds(30))
        cache.record(.init(), listenersComplete: false, at: retry)
        XCTAssertFalse(cache.needsReconciliation(at: retry.advanced(by: .milliseconds(2499))))
        XCTAssertTrue(cache.needsReconciliation(at: retry.advanced(by: .milliseconds(2500))))
    }

    func testHardwareChangesInvalidateProbeAndGuardControlCenterFallback() {
        let start = ContinuousClock.now
        var cache = PrivacyHardwareCache()
        cache.record(.init(), listenersComplete: true, at: start)
        let probeRevision = cache.revision
        XCTAssertTrue(cache.allowsAudioVideoFallback(at: start))
        cache.deviceChanged()
        XCTAssertNotEqual(cache.revision, probeRevision)
        XCTAssertFalse(cache.allowsAudioVideoFallback(at: start))
        cache.record(.init(cameraActive: true), listenersComplete: true, at: start)
        XCTAssertFalse(cache.allowsAudioVideoFallback(at: start.advanced(by: .seconds(9))))
        cache.deviceChanged()
        cache.record(.init(microphoneActive: true), listenersComplete: true, at: start.advanced(by: .seconds(10)))
        XCTAssertFalse(cache.allowsAudioVideoFallback(at: start.advanced(by: .seconds(17))))
        cache.deviceChanged()
        cache.record(.init(), listenersComplete: true, at: start.advanced(by: .seconds(20)))
        XCTAssertFalse(cache.allowsAudioVideoFallback(at: start.advanced(by: .seconds(22))))
        XCTAssertTrue(cache.allowsAudioVideoFallback(at: start.advanced(by: .seconds(23))))
    }

    func testPrivacySensorTrackerAbsorbsBaselineAndDeduplicatesTransitions() {
        var tracker = PrivacySensorTracker()
        // Baseline already active at launch -> absorbed silently
        XCTAssertTrue(tracker.update(PrivacySensorSnapshot(
            cameraActive: false,
            microphoneActive: true,
            microphoneDeviceName: "MacBook Pro",
            screenRecordingActive: true
        )).isEmpty)
        // Repeat identical snapshot -> no spam
        XCTAssertTrue(tracker.update(PrivacySensorSnapshot(
            cameraActive: false,
            microphoneActive: true,
            microphoneDeviceName: "MacBook Pro",
            screenRecordingActive: true
        )).isEmpty)

        // Camera turns on and screen recording stops
        let mixed = tracker.update(PrivacySensorSnapshot(
            cameraActive: true,
            cameraDeviceName: "FaceTime HD",
            microphoneActive: true,
            microphoneDeviceName: "MacBook Pro",
            screenRecordingActive: false
        ))
        XCTAssertEqual(mixed.count, 2)
        XCTAssertEqual(mixed[0].kind, .screenRecording)
        XCTAssertFalse(mixed[0].isActive)
        XCTAssertEqual(mixed[1].kind, .camera)
        XCTAssertTrue(mixed[1].isActive)
        XCTAssertEqual(mixed[1].deviceName, "FaceTime HD")

        // Screen recording starts simultaneously while cam + mic turn off -> screenRecording leads, cam/mic remember names
        let switchToRecord = tracker.update(PrivacySensorSnapshot(
            cameraActive: false,
            microphoneActive: false,
            screenRecordingActive: true,
            screenRecordingSourceName: "OBS"
        ))
        XCTAssertEqual(switchToRecord.count, 3)
        XCTAssertEqual(switchToRecord[0].kind, .screenRecording)
        XCTAssertTrue(switchToRecord[0].isActive)
        XCTAssertEqual(switchToRecord[0].deviceName, "OBS")
        XCTAssertEqual(switchToRecord[1].kind, .camera)
        XCTAssertFalse(switchToRecord[1].isActive)
        XCTAssertEqual(switchToRecord[2].kind, .microphone)
        XCTAssertFalse(switchToRecord[2].isActive)
    }

    func testScreenRecordingDetectorZeroPermissionAndEnrichedPaths() {
        let topBarRect = CGRect(x: 1320, y: 0, width: 38, height: 33)

        // 1. CLI helper distinguishes `-v` / `-V` / `--video` from screenshot flags and paths containing 'v'.
        XCTAssertTrue(ScreenRecordingDetector.isVideoScreenCaptureCommand("/usr/sbin/screencapture -v /tmp/clip.mov"))
        XCTAssertTrue(ScreenRecordingDetector.isVideoScreenCaptureCommand("/usr/sbin/screencapture -x -V 10 /tmp/clip.mov"))
        XCTAssertTrue(ScreenRecordingDetector.isVideoScreenCaptureCommand("/usr/sbin/screencapture -iv /tmp/clip.mov"))
        XCTAssertFalse(ScreenRecordingDetector.isVideoScreenCaptureCommand("/usr/sbin/screencapture -x /tmp/video_shot.png"))
        XCTAssertFalse(ScreenRecordingDetector.isVideoScreenCaptureCommand("/usr/sbin/screencapture -R 0,0,100,100 -- /tmp/-v.png"))

        // 2. Native screencaptureui / SSMenuAgent windows trigger without any permissions.
        let nativeStop = ScreenRecordingDetector.detect(
            statusWindows: [ScreenRecordingWindowSample(ownerName: "screencaptureui", bundleID: "com.apple.screencaptureui", bounds: topBarRect, isOnscreen: true)],
            displayTopMinY: 0,
            displayMinX: 0,
            controlCenterAXExtras: [],
            screencaptureCommandLines: [],
            cameraActive: false,
            microphoneActive: false,
            allowAudioVideoModuleFallback: false
        )
        XCTAssertTrue(nativeStop.isActive)

        let screenSharing = ScreenRecordingDetector.detect(
            statusWindows: [ScreenRecordingWindowSample(ownerName: "SSMenuAgent", bundleID: "com.apple.screensharing.menuextra", bounds: topBarRect, isOnscreen: true)],
            displayTopMinY: 0,
            displayMinX: 0,
            controlCenterAXExtras: [],
            screencaptureCommandLines: [],
            cameraActive: false,
            microphoneActive: false,
            allowAudioVideoModuleFallback: false
        )
        XCTAssertTrue(screenSharing.isActive)

        // 3. Pinned ControlCenter ScreenMirroring must NEVER trigger a false positive.
        let mirroringOnly = ScreenRecordingDetector.detect(
            statusWindows: [ScreenRecordingWindowSample(ownerName: "控制中心", bundleID: "com.apple.controlcenter", windowTitle: "ScreenMirroring", bounds: topBarRect, isOnscreen: true)],
            displayTopMinY: 0,
            displayMinX: 0,
            controlCenterAXExtras: [ScreenRecordingAXExtraSample(identifier: "com.apple.menuextra.screenmirroring", description: "屏幕镜像", title: "")],
            screencaptureCommandLines: ["/usr/sbin/screencapture -x /tmp/video.png"],
            cameraActive: false,
            microphoneActive: false,
            allowAudioVideoModuleFallback: true
        )
        XCTAssertFalse(mirroringOnly.isActive)

        // 4. ControlCenter `AudioVideoModule` fallback only triggers when camera & mic are idle AND grace elapsed.
        let avWindow = [ScreenRecordingWindowSample(ownerName: "ControlCenter", bundleID: "com.apple.controlcenter", windowTitle: "AudioVideoModule", bounds: topBarRect, isOnscreen: true)]
        XCTAssertTrue(ScreenRecordingDetector.detect(
            statusWindows: avWindow,
            displayTopMinY: 0,
            displayMinX: 0,
            controlCenterAXExtras: [],
            screencaptureCommandLines: [],
            cameraActive: false,
            microphoneActive: false,
            allowAudioVideoModuleFallback: true
        ).isActive)
        XCTAssertFalse(ScreenRecordingDetector.detect(
            statusWindows: avWindow,
            displayTopMinY: 0,
            displayMinX: 0,
            controlCenterAXExtras: [],
            screencaptureCommandLines: [],
            cameraActive: false,
            microphoneActive: true,
            allowAudioVideoModuleFallback: true
        ).isActive)
        XCTAssertFalse(ScreenRecordingDetector.detect(
            statusWindows: avWindow,
            displayTopMinY: 0,
            displayMinX: 0,
            controlCenterAXExtras: [],
            screencaptureCommandLines: [],
            cameraActive: false,
            microphoneActive: false,
            allowAudioVideoModuleFallback: false
        ).isActive)

        // 5. Accessibility ControlCenter description catches screen recording even while camera + mic are active.
        let axEnriched = ScreenRecordingDetector.detect(
            statusWindows: avWindow,
            displayTopMinY: 0,
            displayMinX: 0,
            controlCenterAXExtras: [
                ScreenRecordingAXExtraSample(identifier: "com.apple.menuextra.audiovideo", description: "正在使用摄像头、麦克风并录制屏幕", title: "")
            ],
            screencaptureCommandLines: [],
            cameraActive: true,
            microphoneActive: true,
            allowAudioVideoModuleFallback: false
        )
        XCTAssertTrue(axEnriched.isActive)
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
        XCTAssertTrue(prefs.notchShowCountdownHints)

        let explicitOffJSON = #"{"notchShowVolumeHUD":false,"notchShowBrightnessHUD":false,"notchShowPrivacyIndicators":false,"notchShowCountdownHints":false}"#
        let offPrefs = try JSONDecoder().decode(UserPreferences.self, from: Data(explicitOffJSON.utf8))
        XCTAssertFalse(offPrefs.notchShowVolumeHUD)
        XCTAssertFalse(offPrefs.notchShowBrightnessHUD)
        XCTAssertFalse(offPrefs.notchShowPrivacyIndicators)
        XCTAssertFalse(offPrefs.notchShowCountdownHints)
    }

    func testCountdownHintPlannerMilestonesAndContinuousFinal15Seconds() {
        let sched = NotchCountdownHint.Source.schedule(
            eventID: "evt-1",
            title: "Design Review",
            colorRed: 0.24,
            colorGreen: 0.58,
            colorBlue: 0.98
        )
        let twoHours: TimeInterval = 7200

        // Starting right at 2:00:00 (elapsed < 3s) must NOT self-trigger a milestone immediately.
        let atStart = NotchCountdownHintPlanner.evaluate(
            source: sched,
            totalDuration: twoHours,
            remainingSeconds: twoHours,
            alreadyTriggeredKeys: []
        )
        XCTAssertNil(atStart.hint)
        XCTAssertEqual(atStart.nextMilestoneWakeDelay ?? 0, 900.05, accuracy: 0.2)

        // At 1h 45m remaining (quarter milestone): fires discrete hint, next wake at 1h 30m (900s later).
        let at1h45 = NotchCountdownHintPlanner.evaluate(
            source: sched,
            totalDuration: twoHours,
            remainingSeconds: 6300,
            alreadyTriggeredKeys: []
        )
        XCTAssertEqual(at1h45.hint?.remainingSeconds, 6300)
        XCTAssertEqual(at1h45.hint?.isContinuous, false)
        XCTAssertEqual(at1h45.hint?.formattedRemaining(language: .zhHans), "剩余 1 小时 45 分")
        XCTAssertEqual(at1h45.hint?.formattedRemaining(language: .en), "1h 45m left")

        // Already triggered key must deduplicate.
        let dedup = NotchCountdownHintPlanner.evaluate(
            source: sched,
            totalDuration: twoHours,
            remainingSeconds: 6299,
            alreadyTriggeredKeys: [at1h45.hint!.milestoneKey]
        )
        XCTAssertNil(dedup.hint)

        // Whole hour (3600s) and half-hour (1800s) and quarter (900s) milestones.
        let at1h = NotchCountdownHintPlanner.evaluate(
            source: sched,
            totalDuration: twoHours,
            remainingSeconds: 3600,
            alreadyTriggeredKeys: []
        )
        XCTAssertEqual(at1h.hint?.formattedRemaining(language: .zhHans), "剩余 1 小时")
        XCTAssertEqual(at1h.hint?.formattedRemaining(language: .en), "1h left")

        let at30m = NotchCountdownHintPlanner.evaluate(
            source: sched,
            totalDuration: twoHours,
            remainingSeconds: 1800,
            alreadyTriggeredKeys: []
        )
        XCTAssertEqual(at30m.hint?.formattedRemaining(language: .zhHans), "剩余 30 分钟")
        XCTAssertEqual(at30m.hint?.formattedRemaining(language: .en), "30 min left")

        let at15m = NotchCountdownHintPlanner.evaluate(
            source: sched,
            totalDuration: twoHours,
            remainingSeconds: 900,
            alreadyTriggeredKeys: []
        )
        XCTAssertEqual(at15m.hint?.formattedRemaining(language: .zhHans), "剩余 15 分钟")
        XCTAssertEqual(at15m.nextMilestoneWakeDelay ?? 0, 840.05, accuracy: 0.2)

        // Between milestones (32 min left): no hint, next milestone wake in 120s (at 30m), ring refresh in 60s.
        let midWindow = NotchCountdownHintPlanner.evaluate(
            source: sched,
            totalDuration: twoHours,
            remainingSeconds: 32 * 60,
            alreadyTriggeredKeys: []
        )
        XCTAssertNil(midWindow.hint)
        XCTAssertEqual(midWindow.nextMilestoneWakeDelay ?? 0, 120.05, accuracy: 0.2)
        let combined = NotchCountdownHintPlanner.nextCombinedWakeDelay(
            remainingSeconds: 32 * 60,
            hintsEnabled: true,
            nextMilestoneWakeDelay: midWindow.nextMilestoneWakeDelay
        )
        XCTAssertEqual(combined ?? 0, 60.08, accuracy: 0.2)

        // Final 1 minute milestone (60s): brief discrete hint, next wake at 15s (45s later).
        let at1m = NotchCountdownHintPlanner.evaluate(
            source: sched,
            totalDuration: twoHours,
            remainingSeconds: 60,
            alreadyTriggeredKeys: []
        )
        XCTAssertEqual(at1m.hint?.remainingSeconds, 60)
        XCTAssertEqual(at1m.hint?.isContinuous, false)
        XCTAssertEqual(at1m.hint?.formattedRemaining(language: .zhHans), "剩余 1 分钟")
        XCTAssertEqual(at1m.nextMilestoneWakeDelay ?? 0, 45.05, accuracy: 0.2)

        // Final 15 seconds (15s -> 1s): continuous hint every second.
        let at15s = NotchCountdownHintPlanner.evaluate(
            source: sched,
            totalDuration: twoHours,
            remainingSeconds: 15.0,
            alreadyTriggeredKeys: []
        )
        XCTAssertEqual(at15s.hint?.remainingSeconds, 15)
        XCTAssertEqual(at15s.hint?.isContinuous, true)
        XCTAssertEqual(at15s.hint?.formattedRemaining(language: .zhHans), "剩余 15 秒")
        XCTAssertEqual(at15s.hint?.formattedRemaining(language: .en), "15s left")
        XCTAssertLessThanOrEqual(at15s.nextMilestoneWakeDelay ?? 99, 1.0)

        let at3s = NotchCountdownHintPlanner.evaluate(
            source: sched,
            totalDuration: twoHours,
            remainingSeconds: 2.6,
            alreadyTriggeredKeys: [at15s.hint!.milestoneKey]
        )
        XCTAssertEqual(at3s.hint?.remainingSeconds, 3)
        XCTAssertEqual(at3s.hint?.isContinuous, true)
    }
}

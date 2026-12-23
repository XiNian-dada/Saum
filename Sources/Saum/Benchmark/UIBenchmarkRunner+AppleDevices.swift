import AppKit
import SwiftUI
import SaumCore

extension UIBenchmarkRunner {
    func verifyDeviceCards() async {
        let monitor = TrustedAppleDeviceMonitor()
        let first = TrustedAppleDeviceTelemetry(locationID: 1, productType: "iPhone17,1", name: "iPhone 16 Pro",
                                                operatingSystem: "26.2", chargePercent: 83, isCharging: true, rawMaximumCapacityMAh: 3305,
                                                designCapacityMAh: 3582, cycleCount: 125, temperatureC: 27.2,
                                                storageCapacityBytes: 256_000_000_000, storageAvailableBytes: 115_000_000_000)
        let second = TrustedAppleDeviceTelemetry(locationID: 2, productType: first.productType, name: first.name)
        monitor.applySnapshot([first, first, second])
        monitor.setExpanded(first.id, expanded: true)
        checkBenchmark(monitor.devices == [first, second] && !monitor.expandedDeviceIDs.contains(second.id), "Device rows share identity")
        let language = appState.language
        defer { appState.language = language }
        for (locale, suffix, appearance) in [(AppLanguage.en, "en", NSAppearance.Name.aqua), (.zhHans, "zh", .darkAqua)] {
            if locale == .zhHans {
                monitor.setExpanded(first.id, expanded: false)
                monitor.setExpanded(second.id, expanded: true)
            }
            guard captureDirectory != nil else { continue }
            appState.language = locale
            let cards = SurfaceCard(padding: 4) {
                VStack(spacing: 0) {
                    TrustedAppleDeviceCard(state: appState, monitor: monitor, device: first)
                    Divider()
                    TrustedAppleDeviceCard(state: appState, monitor: monitor, device: second)
                }
            }.padding(12)
            let filename = "fs_03_device_cards_\(suffix).png"
            await captureMountedSwiftUIPanel(cards, size: NSSize(width: 440, height: 362), appearance: NSAppearance(named: appearance),
                                            background: .windowBackgroundColor, filename: filename)
            assertCaptureContainsVisiblePixels(filename)
        }
        monitor.applySnapshot([first])
        checkBenchmark(monitor.expandedDeviceIDs.isEmpty, "Unplugged device kept its expansion state")
        monitor.clear()
        checkBenchmark(monitor.devices.isEmpty, "Device snapshot survived opt-out")
    }

    func verifyTrustedAppleDevices() async {
        await recordScenario("trusted_device_cards") { await verifyDeviceCards() }
        let original = appState.prefs.showTrustedAppleDevices
        defer { appState.prefs.showTrustedAppleDevices = original }
        appState.prefs.showTrustedAppleDevices = true
        appState.showSettings = false
        appState.selectedTab = .overview
        openAction()
        guard await Task.detached(priority: .utility, operation: { TrustedAppleDeviceProbe.hasMobileDevice() }).value else {
            scenarioResults.append(.init(name: "trusted_apple_devices", status: .skipped, reason: "no_usb_device"))
            return
        }
        let deadline = ContinuousClock.now + .seconds(6)
        while appState.trustedAppleDevices.devices.isEmpty && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(80))
        }

        guard let device = appState.trustedAppleDevices.devices.first else {
            scenarioResults.append(.init(name: "trusted_apple_devices", status: .skipped, reason: "no_paired_usb_device"))
            return
        }

        await recordScenario("trusted_apple_devices") {
            checkBenchmark(!device.name.isEmpty, "connected Apple device name was empty")
            checkBenchmark(device.productType.hasPrefix("iPad") || device.productType.hasPrefix("iPhone"), "unexpected USB device type")
            checkBenchmark(device.chargePercent.map { (0...100).contains($0) } ?? true, "device charge percentage out of range")
            if let raw = device.rawMaximumCapacityMAh, let design = device.designCapacityMAh {
                checkBenchmark(raw > 0 && design > 0 && device.healthEstimatePercent != nil, "device health estimate is invalid")
            }
            appState.trustedAppleDevices.setExpanded(device.id, expanded: true)
            try? await Task.sleep(for: .milliseconds(240))
            checkBenchmark(appState.trustedAppleDevices.expandedDeviceIDs.contains(device.id), "device details did not expand")
            if captureDirectory != nil {
                appState.applyAnomalySnapshot(AnomalyEngine.filter(anomalies: [], mutedKeys: [], snoozedUntil: [:]))
                if let root = popoverProvider()?.contentViewController?.view,
                   let host = tabDeck(in: root)?.hosts[.overview] {
                    _ = scrollActiveScrollViewToFraction(0.8, in: host)
                }
                try? await Task.sleep(for: .milliseconds(120))
                await capturePopoverSnapshot(filename: "trusted_apple_devices_expanded.png", settlingFor: 250, fallbackBackground: nil)
            }

            let cachedDevices = appState.trustedAppleDevices.devices
            closeAction()
            try? await Task.sleep(for: .milliseconds(120))
            checkBenchmark(appState.trustedAppleDevices.devices == cachedDevices, "device snapshot cleared when the popover closed")
            openAction()
            checkBenchmark(appState.trustedAppleDevices.devices == cachedDevices, "device snapshot was not immediately available after reopening")
        }
    }
}

import Foundation
import SaumCore

extension UIBenchmarkRunner {
    func verifyTrustedAppleDevices() async {
        appState.showSettings = false
        appState.selectedTab = .overview
        openAction()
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

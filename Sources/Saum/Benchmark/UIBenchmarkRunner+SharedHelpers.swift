import AppKit
import SaumCore
import SwiftUI

@MainActor
func benchmarkView<View: NSView>(
    _ type: View.Type,
    in root: NSView,
    matching predicate: (View) -> Bool = { _ in true }
) -> View? {
    if let match = root as? View, predicate(match) { return match }
    for subview in root.subviews {
        if let match = benchmarkView(type, in: subview, matching: predicate) {
            return match
        }
    }
    return nil
}

@MainActor
func benchmarkViews<View: NSView>(
    _ type: View.Type,
    in root: NSView,
    pruningHidden: Bool = false,
    descendIntoMatches: Bool = true
) -> [View] {
    guard !pruningHidden || !root.isHidden else { return [] }
    let matches = (root as? View).map { [$0] } ?? []
    if !matches.isEmpty && !descendIntoMatches { return matches }
    return matches + root.subviews.flatMap {
        benchmarkViews(type, in: $0, pruningHidden: pruningHidden, descendIntoMatches: descendIntoMatches)
    }
}

@MainActor
func benchmarkRestoration<Root: AnyObject, Value>(
    _ root: Root,
    _ keyPath: ReferenceWritableKeyPath<Root, Value>
) -> @MainActor () -> Void {
    let original = root[keyPath: keyPath]
    return { root[keyPath: keyPath] = original }
}


func benchmarkBattery(
    percent: Int,
    plugged: Bool,
    charging: Bool,
    power: Double,
    timeRemainingMinutes: Int? = nil,
    isChargingInhibitedSMC: Bool = false,
    supportsControl: Bool = false
) -> BatteryTelemetry {
    BatteryTelemetry(
        isPresent: true, chargePercent: percent, isExternalConnected: plugged, isCharging: charging,
        isFullyCharged: percent == 100, timeRemainingMinutes: timeRemainingMinutes ?? (charging ? 45 : nil),
        designCapacityMah: 5000, rawMaxCapacityMah: 4900, nominalMaxCapacityMah: 4900,
        rawCurrentCapacityMah: 49 * percent, cycleCount: 42, batteryTempC: 30,
        batteryAmperageMa: charging ? 1500 : (plugged ? 0 : -Int(power * 1000 / 12)), batteryVoltageMv: 12000,
        batteryPowerW: charging ? 18 : (plugged ? 0 : -power), systemPowerW: power,
        adapterPowerW: plugged ? power + (charging ? 18 : 0) : nil,
        adapterWatts: plugged ? 67 : nil, adapterVoltageMv: nil, adapterAmperageMa: nil,
        adapterName: nil, adapterManufacturer: nil, adapterSerial: nil, batterySerial: nil,
        isLowPowerModeEnabled: false, isChargingInhibitedSMC: isChargingInhibitedSMC,
        isAdapterInhibitedSMC: false, supportsChargeControl: supportsControl,
        supportsDischargeControl: supportsControl
    )
}

extension UIBenchmarkRunner {
    @discardableResult
    func checkBenchmark(_ condition: @autoclosure () -> Bool, _ failure: @autoclosure () -> String) -> Bool {
        if !condition() {
            recordAssertionFailure(failure())
            return false
        }
        return true
    }

    func recordScenario(_ name: String, work: () async -> Void) async {
        let failuresBefore = assertionFailureCount
        await work()
        scenarioResults.append(.init(name: name, status: assertionFailureCount == failuresBefore ? .passed : .failed))
    }

    func selectBenchmarkTab(_ tab: AppState.Tab, settlingFor milliseconds: Int) async {
        appState.selectedTab = tab
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    func setBenchmarkAppearance(_ appearance: NSAppearance?) {
        NSApp.appearance = appearance
        popoverProvider()?.appearance = appearance
        currentPopoverWindow?.appearance = appearance
    }

    func benchmarkOverflowShelf(
        items: [CapturedOverflowItem],
        recording: Bool = true,
        accessibility: Bool = true,
        feedback: String? = nil
    ) -> OverflowShelfPanelView {
        OverflowShelfPanelView(
            state: appState, items: items, isLoading: false,
            hasScreenRecording: recording, hasAccessibility: accessibility, forwardingFeedback: feedback,
            isSettingsPreview: false, onClickItem: { _, _, _, _ in }, onClose: {},
            onCloseButtonFrameChange: { _ in }, onYieldNativeBar: {}, onRefresh: {}, onOpenSettings: {},
            onRequestScreenRecording: {}, onRequestAccessibility: {}
        )
    }
}

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionCheck(
        _ delay: Int,
        _ label: String,
        _ condition: @autoclosure @escaping @MainActor () -> Bool,
        _ failure: @autoclosure @escaping @MainActor () -> String
    ) -> MotionStep {
        (delay, label, { _ = self.checkBenchmark(condition(), failure()) })
    }
}

import AppKit
import SaumCore
import SwiftUI

/// Shared benchmark fixture and restoration helpers. When a scenario fails,
/// inspect its log tag before changing these common setup paths.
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

@MainActor
func withBenchmarkBitmapContext(_ bitmap: NSBitmapImageRep, draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    draw()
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
    /// Dedicated benchmark processes only. A scheduled live sample can replace a fixture mid-capture.
    func stopBenchmarkSamplers() async -> Bool {
        appState.vitalsTask?.cancel()
        appState.processTask?.cancel()
        appState.auditTask?.cancel()
        appState.pendingTabRefreshTask?.cancel()
        appState.pendingVitalsRefreshTask?.cancel()
        let deadline = monotonicSeconds() + 5
        while appState.isSamplingVitals || appState.isSamplingProcesses || appState.isSamplingAudits || appState.inFlightFullProcessTask != nil {
            guard !Task.isCancelled, monotonicSeconds() < deadline else {
                recordAssertionFailure("Samplers did not settle before installing benchmark fixtures")
                return false
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return !Task.isCancelled
    }

    func currentPopoverSurface() -> (window: NSWindow, contentView: NSView)? {
        guard let popover = popoverProvider(),
              let contentView = popover.contentViewController?.view,
              let window = contentView.window else { return nil }
        return (window, contentView)
    }

    func clearBenchmarkSampleData(_ controller: NotchIslandController) {
        controller.injectBenchSampleData(focusActive: false, sampleEvents: [])
    }

    func motionFixturePanel(_ contentView: NSView, size: NSSize, background: NSColor) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: NSPoint(x: 240, y: 240), size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = true
        panel.backgroundColor = background
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.contentView = contentView
        return panel
    }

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
    func motionClipboardPanel(_ monitor: ClipboardMonitor) -> NSPanel {
        let view = ClipboardPanelView(
            monitor: monitor, appState: appState,
            onSelect: { _, _ in }, onCopyOnly: { _ in }, onSendToDropShelf: { _ in },
            onEnable: {}, onSettings: {}, onClose: {}
        )
        return motionPanel(view, width: ClipboardPanelMetrics.panelSize.width, height: ClipboardPanelMetrics.panelSize.height)
    }

    func motionCheck(
        _ delay: Int,
        _ label: String,
        _ condition: @autoclosure @escaping @MainActor () -> Bool,
        _ failure: @autoclosure @escaping @MainActor () -> String
    ) -> MotionStep {
        (delay, label, { _ = self.checkBenchmark(condition(), failure()) })
    }
}

extension NotchPreviewEffect {
    var expectedPreviewPhase: NotchIslandPhase {
        switch self {
        case .expand: .expanded
        case .hover: .hoverPeek
        case .collapse: .collapsed
        case .focusWork, .focusDND, .focusOff, .powerConnected, .powerDisconnected, .capsOn, .capsOff: .focusHUD
        case .notification, .notificationPair, .notificationBurst, .alert: .notificationStack
        case .schedule, .countdown: .schedulePeek
        case .usbDrive, .usbIPhone, .usbIPad, .usbDevice, .usbEject, .usbDisconnect, .usbUnsafeRemoval, .displayConnect, .displayDisconnect: .usbConnection
        case .headphonesConnect, .airPodsConnect, .airPodsGen4Connect, .airPodsMaxConnect, .beatsConnect: .audioConnection
        case .airPodsCaseOpen, .airPodsPro3CaseOpen, .airPodsPro1CaseOpen, .airPodsGen4CaseOpen, .airPodsGen3CaseOpen,
             .airPodsGen1_2CaseOpen, .airPodsMaxShowcase, .powerbeatsPro2CaseOpen, .beatsEarbudsCaseOpen,
             .beatsSoloBudsCaseOpen, .beatsStudioBudsPlusCaseOpen, .beatsHeadphonesShowcase, .beatsSolo4Showcase,
             .beatsFlexShowcase, .beatsPillShowcase: .airPodsShowcase
        case .volumeUp, .volumeMute, .brightnessDisplay: .volumeHUD
        case .weatherSunny, .weatherRainCold: .weatherGreeting
        case .privacyCamera, .privacyMic, .privacyScreenRecording, .networkHotspot, .networkOffline,
             .timerComplete, .processExited, .bluetoothKeyboard, .bluetoothMouse, .batteryLimitReached, .batteryLow, .keepAwakeLowBattery, .airPodsListeningMode: .systemEvent
        case .dropShelf: .dropShelf
        case .nowPlaying: .nowPlaying
        case .downloadProgress, .downloadComplete: .downloadProgress
        }
    }
}

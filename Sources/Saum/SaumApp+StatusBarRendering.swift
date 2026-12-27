import AppKit
import CoreText
import Darwin
import Foundation
import SaumCore

extension AppDelegate {
    func performIdleMemoryReclaimNow() async {
        guard !(popover?.isShown ?? false) else { return }
        autoreleasepool {
            if let pop = popover {
                (pop.contentViewController as? PopoverContentViewController)?.tearDown()
                // Recreating the window leaves another full-size RenderBox surface in the shared pool.
                pop.contentViewController = nil
            }
            appState?.releaseClosedUICaches()
            clipboardPanelController?.releaseIdlePanel()
            overflowController?.releaseIdleResources()
            notchIslandController?.releaseIdleCaches()
            MenuBarRenderer.releaseIdleCaches()
            CATransaction.flush()
        }
        // Let RunLoop & CoreAnimation release deferred window/IOSurface/AttributeGraph backing stores,
        // then return freed malloc pages to the kernel.
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled, popover?.isShown != true else { return }
        malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: - Direct AppKit Status Item Observation (Zero SwiftUI Hosting Overhead in Menu Bar)

    func startStatusBarObservation() {
        isTrackingStatusBar = true
        restartStatusBarObservation()
    }

    func restartStatusBarObservation() {
        statusBarObservationGeneration &+= 1
        observeStatusBarTick(generation: statusBarObservationGeneration)
    }

    func observeStatusBarTick(generation: UInt64) {
        guard isTrackingStatusBar, generation == statusBarObservationGeneration,
              statusItem?.button != nil, let state = appState else { return }
        withObservationTracking {
            renderStatusBar(from: state)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isTrackingStatusBar,
                      self.statusBarObservationGeneration == generation else { return }
                self.observeStatusBarTick(generation: generation)
            }
        }
    }

    func refreshStatusBarImageNow() {
        if isTrackingStatusBar { restartStatusBarObservation() } else if let state = appState { renderStatusBar(from: state) }
    }

    func renderStatusBar(from state: AppState) {
        guard let button = statusItem?.button else { return }

        if state.prefs.menuBarShelfMode != .bartenderBar, overflowController?.isShown == true {
            overflowController?.close()
        }
        let secondaryEnabled = state.prefs.menuBarShelfMode != .off
        if statusItemAXLanguage != state.language || statusItemAXEnabled != secondaryEnabled {
            statusItemAXLanguage = state.language
            statusItemAXEnabled = secondaryEnabled
            let showShelf = NSAccessibilityCustomAction(name: state.t("overflow.action.accessible")) { [weak self] in
                guard let self else { return false }
                self.handleSecondaryStatusBarClick(takingKeyboardFocus: true)
                return true
            }
            button.setAccessibilityCustomActions(secondaryEnabled ? [showShelf] : [])
        }
        forceTouchOverlay?.isSecondaryActionEnabled = secondaryEnabled
        let cleanMinimalActive = secondaryEnabled && (state.prefs.menuBarLayoutStyle == .cleanMinimal)
        let shouldUseBarrier = secondaryEnabled && (cleanMinimalActive || state.prefs.menuBarUseHideBarrier)
        if lastAppliedCleanMinimalActive != cleanMinimalActive {
            lastAppliedCleanMinimalActive = cleanMinimalActive
            let targetClean = cleanMinimalActive
            Task { @MainActor [weak self] in
                guard let self else { return }
                if targetClean {
                    self.applyCleanMinimalLayout(reopenPopoverIfWasOpen: true)
                } else {
                    self.restoreAppendLayout(reopenPopoverIfWasOpen: true)
                }
            }
        } else if !isAligningCleanMinimal {
            syncHideBarrier(enabled: shouldUseBarrier)
        }
        let featureKey = StatusBarFeatureSyncKey(prefs: state.prefs, language: state.language, isBenchMode: isBenchMode)
        if featureKey != lastStatusBarFeatureSyncKey {
            lastStatusBarFeatureSyncKey = featureKey
            hotkeyManager.sync(prefs: state.prefs, isBenchMode: isBenchMode)
            notchIslandController?.syncEnabledState()
            notchIslandController?.syncDynamicTelemetryHints()
        }

        if state.isYieldingMenuBarSpace || isAligningCleanMinimal {
            let yieldTone: MenuBarRenderer.StatusTone = switch state.healthLevel {
            case .critical: .red
            case .warning: .orange
            case .healthy: .monochrome
            }
            let rendered = MenuBarRenderer.render(
                statusSymbol: isAligningCleanMinimal ? "waveform.path.ecg" : "chevron.right.2",
                tone: yieldTone,
                alertSummary: nil,
                items: [],
                appearance: button.effectiveAppearance,
                scale: button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            )
            applyRenderedStatusImage(rendered, to: button)
            if let overlay = forceTouchOverlay, overlay.frame != button.bounds {
                overlay.frame = button.bounds
            }
            let tip = isAligningCleanMinimal ? state.t("app.title") : state.t("overflow.yield.tooltip")
            if button.toolTip != tip {
                button.toolTip = tip
                button.setAccessibilityHelp(tip)
            }
            return
        }

        var items: [MenuBarRenderer.MetricItem] = []
        var readouts: [String] = []
        func append(_ reading: MenuBarReading) {
            let metric = reading.metric
            let item = reading.item(icon: state.prefs.menuBarIcons[metric])
            items.append(item)
            let unit = metric == .fan ? " \(state.t("overview.fans_rpm_suffix"))" : ""
            readouts.append("\(state.t(metric.titleKey)) \(item.text)\(unit)")
        }
        let externalFeedback = state.prefs.notchExternalFeedback && state.prefs.notchIslandEnabled && !state.hasHardwareNotchScreen
        if externalFeedback && (!state.prefs.showMenuBarBattery || state.prefs.menuBarDotOnly),
           let battery = state.battery, battery.chargePercent <= 20, !battery.isExternalConnected {
            append(.battery(battery.chargePercent, MenuBarReading.batteryState(
                for: battery, isDischargeActive: state.isDischargeActive, chargeLimitEnabled: state.prefs.chargeLimitEnabled
            )))
        }
        if !state.prefs.menuBarDotOnly {
            let v = state.vitals
            if let v {
                if state.prefs.showMenuBarCPU { append(.cpu(v.cpuTotalPercent)) }
                if state.prefs.showMenuBarMemory { append(.memory(v.memoryUsedPercent, v.memoryPressure)) }
                if state.prefs.showMenuBarGPU, let gpu = v.gpuUtilizationPercent { append(.gpu(gpu)) }
            }
            if state.prefs.showMenuBarBattery, let bat = state.battery {
                let bState = MenuBarReading.batteryState(
                    for: bat, isDischargeActive: state.isDischargeActive, chargeLimitEnabled: state.prefs.chargeLimitEnabled
                )
                append(.battery(bat.chargePercent, bState))
            }
            if let v {
                if state.prefs.showMenuBarPowerWatts, let watts = v.systemPowerW { append(.power(watts)) }
                if state.prefs.showMenuBarTemp, let degrees = v.socPeakTempC { append(.temperature(degrees)) }
            }
            if state.prefs.showMenuBarFanRPM, let fan = state.fans.first,
               let fanItem = fanMenuBarItem(
                   fan, manual: state.hasManualFans, icon: state.prefs.menuBarIcons[.fan]
               ) {
                items.append(fanItem)
                readouts.append("\(state.t(MenuBarMetric.fan.titleKey)) \(fanItem.text) \(state.t("overview.fans_rpm_suffix"))")
            }
            if state.prefs.showMenuBarNetwork, let v {
                append(.network(rxBytesPerSec: v.netRxBytesPerSec, txBytesPerSec: v.netTxBytesPerSec))
            }
        }

        let alertSummary = MenuBarRenderer.AlertSummary(criticalCount: state.criticalAnomalyCount, warningCount: state.warningAnomalyCount)

        let symbolName: String = if state.hasManualFans {
            "fan.fill"
        } else if state.hasActiveBatteryOverride {
            "bolt.slash.fill"
        } else {
            Self.gaugeNeedleSymbol(vitals: state.vitals)
        }

        let tone: MenuBarRenderer.StatusTone = .monochrome

        let showLeadingStatus = state.prefs.menuBarDotOnly
            || items.isEmpty
            || state.hasManualFans
            || state.hasActiveBatteryOverride

        let rendered = MenuBarRenderer.render(
            statusSymbol: (alertSummary.isEmpty && showLeadingStatus) ? symbolName : nil,
            tone: tone,
            alertSummary: alertSummary.isEmpty ? nil : alertSummary,
            items: items,
            appearance: button.effectiveAppearance,
            scale: button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        )

        applyRenderedStatusImage(rendered, to: button)
        if let overlay = forceTouchOverlay, overlay.frame != button.bounds {
            overlay.frame = button.bounds
        }

        let nextToolTip = Self.buildMenuBarToolTip(from: state, readouts: readouts)
        if button.toolTip != nextToolTip {
            button.toolTip = nextToolTip
            button.setAccessibilityHelp(nextToolTip)
        }
    }

    private func applyRenderedStatusImage(_ image: NSImage, to button: NSStatusBarButton) {
        guard image !== lastRenderedImage else { return }
        let widthChanged = abs(image.size.width - lastRenderedImageWidth) >= 1.0
        lastRenderedImage = image
        lastRenderedImageWidth = image.size.width
        button.image = image
        onboardingController?.model.updateStatus(from: button)
        if widthChanged {
            notchIslandController?.scheduleRestingSideClearanceRefresh(delayMs: 140)
        }
    }

    static func buildMenuBarToolTip(from state: AppState, readouts: [String]) -> String {
        let appTitle = state.t("app.title")
        let anomalies = state.anomalies
        var parts: [String] = []
        if state.criticalAnomalyCount > 0 {
            parts.append(state.f("health.critical_count", state.criticalAnomalyCount))
        }
        if state.warningAnomalyCount > 0 {
            parts.append(state.f("health.warning_count", state.warningAnomalyCount))
        }
        if anomalies.isEmpty { parts.append(state.t("health.healthy")) }
        var lines = ["\(appTitle) · \(parts.joined(separator: " · "))"]
        if !readouts.isEmpty { lines.append(readouts.joined(separator: " · ")) }
        for anomaly in anomalies.prefix(5) {
            let sev = anomaly.severity.localizedLabel(language: state.language)
            lines.append("• [\(sev)] \(anomaly.title)")
        }
        if anomalies.count > 5 {
            lines.append(state.f("menubar.tooltip.more_fmt", anomalies.count - 5))
        }
        return lines.joined(separator: "\n")
    }

    static func gaugeNeedleSymbol(vitals: SystemVitals?) -> String {
        guard let v = vitals else { return "gauge.with.dots.needle.33percent" }
        let load = max(v.cpuTotalPercent, v.memoryUsedPercent * 0.75)
        switch load {
        case ..<20: return "gauge.with.dots.needle.0percent"
        case 20..<42: return "gauge.with.dots.needle.33percent"
        case 42..<65: return "gauge.with.dots.needle.50percent"
        case 65..<85: return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }
}

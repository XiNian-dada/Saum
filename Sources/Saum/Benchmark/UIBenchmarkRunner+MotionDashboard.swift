import AppKit
import SaumCore
import SwiftUI

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    /// Continue on the overview host left open by motionTabs().
    func motionDashboard() async {
        let state = appState
        guard state.suppressPreferencesPersistence, !state.hardwareControlEnabled,
              state.selectedTab == .overview, !state.memoryReclaim.isPresented, !state.showSettings,
              let root = popoverProvider()?.contentViewController?.view,
              let window = root.window, window.isVisible,
              let host = tabDeck(in: root)?.hosts[.overview],
              let scroll = findScrollView(in: host) else {
            recordAssertionFailure(
                "dashboard requires the live overview and isolated benchmark state after motionTabs"
            )
            return
        }

        // Let already scheduled foreground work finish before reserving the sampling gates.
        await state.pendingTabRefreshTask?.value
        await state.pendingVitalsRefreshTask?.value
        let deadline = monotonicSeconds() + 5
        while state.isSamplingVitals || state.isSamplingProcesses || state.isSamplingAudits
            || state.inFlightFullProcessTask != nil {
            guard !Task.isCancelled, monotonicSeconds() < deadline else {
                recordAssertionFailure("dashboard samplers did not settle")
                return
            }
            await motionPause(20)
        }
        guard !Task.isCancelled else { return }

        let prefs = state.prefs
        let vitals = state.vitals
        let battery = state.battery
        let cpuHistory = state.cpuHistory
        let memoryHistory = state.memoryHistory
        let anomalies = state.anomalies
        let suppressed = state.suppressedAnomalies
        let health = state.healthLevel
        let warningCount = state.warningAnomalyCount
        let criticalCount = state.criticalAnomalyCount
        let pendingVitals = state.pendingVitalsRefresh
        let origin = scroll.contentView.bounds.origin
        let behavior = window.collectionBehavior
        let level = window.level
        var currentHover: HoverBackdropNSView?

        // The recording follows the live popover. Keep it on screen across Space
        // changes just like the other motion panels, without changing daily windows.
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.level = .floating
        // These gates keep the existing loops alive while preventing fixture replacement.
        // Overview has no full-process consumer with top groups hidden. No sampling is invoked here.
        state.isSamplingVitals = true
        state.isSamplingProcesses = true
        state.motionBindings?.pausesAudits = true
        defer {
            window.level = level
            window.collectionBehavior = behavior
            if let event = makeMouseEvent(window: window, type: .mouseMoved, point: .zero) {
                currentHover?.mouseExited(with: event)
            }
            state.prefs = prefs
            state.vitals = vitals
            state.battery = battery
            state.cpuHistory = cpuHistory
            state.memoryHistory = memoryHistory
            state.anomalies = anomalies
            state.suppressedAnomalies = suppressed
            state.healthLevel = health
            state.warningAnomalyCount = warningCount
            state.criticalAnomalyCount = criticalCount
            state.pendingVitalsRefresh = pendingVitals
            state.motionBindings?.pausesAudits = false
            state.isSamplingProcesses = false
            state.isSamplingVitals = false
            host.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        var fixturePrefs = prefs
        // Don't resize the status-item anchor while injecting telemetry.
        fixturePrefs.menuBarDotOnly = true
        fixturePrefs.showOverviewCPU = true
        fixturePrefs.showOverviewMemory = true
        fixturePrefs.showOverviewBattery = true
        fixturePrefs.showOverviewDisk = false
        fixturePrefs.showOverviewNetFans = false
        fixturePrefs.showOverviewTopGroups = false
        fixturePrefs.showOverviewSparklines = false
        state.prefs = fixturePrefs
        state.anomalies = []
        state.suppressedAnomalies = []
        state.healthLevel = .healthy
        state.warningAnomalyCount = 0
        state.criticalAnomalyCount = 0
        state.vitals = dashboardVitals(cpu: 18, usedGB: 10, pressure: .normal)
        state.battery = dashboardBattery(percent: 68, plugged: false, charging: false, power: 12)
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        state.cpuHistory = [12.0, 19, 28, 18].enumerated().map {
            TrendSample(timestamp: epoch.addingTimeInterval(Double($0.offset) * 2.5), value: $0.element)
        }
        state.memoryHistory = [28.0, 34, 42, 31].enumerated().map {
            TrendSample(timestamp: epoch.addingTimeInterval(Double($0.offset) * 2.5), value: $0.element)
        }
        await motionPause(250)
        _ = scrollActiveScrollViewToFraction(0, in: host)
        await motionPause(150)

        func hoverMetric(_ index: Int?) {
            guard let event = makeMouseEvent(window: window, type: .mouseMoved, point: .zero) else {
                recordAssertionFailure("dashboard missing hover event")
                return
            }
            currentHover?.mouseExited(with: event)
            currentHover = nil
            guard let index else { return }
            let tiles = collectHoverViews(in: host).filter {
                !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 100 && $0.bounds.height >= 80
                    && !$0.visibleRect.isEmpty
            }.sorted {
                let lhs = $0.convert($0.bounds, to: nil)
                let rhs = $1.convert($1.bounds, to: nil)
                if abs(lhs.midY - rhs.midY) > 8 { return lhs.midY > rhs.midY }
                return lhs.midX < rhs.midX
            }
            guard tiles.indices.contains(index) else {
                recordAssertionFailure("dashboard missing visible metric hover target \(index)")
                return
            }
            let target = tiles[index]
            let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            guard let move = makeMouseEvent(window: window, type: .mouseMoved, point: point),
                  hitHoverView(atWindowPoint: point, in: tiles) === target else {
                recordAssertionFailure("dashboard metric hover missed hit test")
                return
            }
            window.sendEvent(move)
            target.mouseEntered(with: move)
            currentHover = target
        }

        let alert = Anomaly(
            id: "motion-dashboard-cpu", severity: .warning,
            title: state.f("anomaly.cpu.title_fmt", "SaumBench", 4242),
            detail: state.f("anomaly.cpu.detail_fmt", 92.0, "5m"),
            advice: state.t("anomaly.advice.cpu"), category: .cpu,
            target: .process(pid: 4242, name: "SaumBench", canTerminate: false)
        )
        func toggleAlert(expanded: Bool) {
            guard let selection = state.motionBindings?.expandedAnomaly else {
                recordAssertionFailure("Missing alert binding")
                return
            }
            if !expanded && selection.wrappedValue != alert.id { recordAssertionFailure("Alert did not expand") }
            withAnimation(SaumMotion.snappy) { selection.wrappedValue = expanded ? alert.id : nil }
        }
        await recordMotion("dashboard", window, [
            (400, "hover-cpu", { hoverMetric(0) }),
            (450, "hover-memory", { hoverMetric(1) }),
            (450, "hover-leave", { hoverMetric(nil) }),
            (400, "metrics-warning", {
                state.vitals = self.dashboardVitals(cpu: 92, usedGB: 24, pressure: .warning)
            }),
            (650, "alert-appear", {
                state.anomalies = [alert]
                state.healthLevel = .warning
                state.warningAnomalyCount = 1
            }),
            (500, "alert-expand", { toggleAlert(expanded: true) }),
            (750, "alert-collapse", { toggleAlert(expanded: false) }),
            (500, "alert-clear", {
                if state.motionBindings?.expandedAnomaly?.wrappedValue != nil {
                    self.recordAssertionFailure("dashboard alert did not collapse")
                }
                state.anomalies = []
                state.healthLevel = .healthy
                state.warningAnomalyCount = 0
                state.vitals = self.dashboardVitals(cpu: 24, usedGB: 12, pressure: .normal)
            }),
            (600, "battery-low", {
                state.battery = self.dashboardBattery(percent: 9, plugged: false, charging: false, power: 24)
            }),
            (650, "battery-charging", {
                state.battery = self.dashboardBattery(percent: 42, plugged: true, charging: true, power: 18)
            }),
            (650, "battery-full", {
                state.battery = self.dashboardBattery(percent: 100, plugged: true, charging: false, power: 8)
            }),
            (650, "battery-unplugged", {
                state.battery = self.dashboardBattery(percent: 76, plugged: false, charging: false, power: 15)
            }),
            (550, "sparklines-show", { state.prefs.showOverviewSparklines = true }),
            (600, "sparklines-update", {
                state.cpuHistory.append(TrendSample(timestamp: epoch.addingTimeInterval(10), value: 76))
                state.memoryHistory.append(TrendSample(timestamp: epoch.addingTimeInterval(10), value: 64))
                state.vitals = self.dashboardVitals(cpu: 76, usedGB: 20, pressure: .normal)
            }),
            (600, "gauges-return", { state.prefs.showOverviewSparklines = false })
        ])
    }

    private func dashboardVitals(cpu: Double, usedGB: UInt64, pressure: MemoryPressureLevel) -> SystemVitals {
        let gb: UInt64 = 1_073_741_824
        return SystemVitals(
            timestamp: Date(timeIntervalSince1970: 1_800_000_000),
            cpuTotalPercent: cpu, cpuUserPercent: cpu * 0.75, cpuSystemPercent: cpu * 0.25,
            load1: cpu / 10, load5: 2.4, load15: 1.8, logicalCores: 10,
            memoryTotalBytes: 32 * gb, memoryUsedBytes: usedGB * gb, memoryAppBytes: (usedGB - 4) * gb,
            memoryWiredBytes: 2 * gb, memoryCompressedBytes: 2 * gb, memoryCachedBytes: 4 * gb,
            swapUsedBytes: pressure == .warning ? 4 * gb : 0, swapTotalBytes: 8 * gb, memoryPressure: pressure,
            diskTotalBytes: 512 * gb, diskFreeBytes: 256 * gb, diskImportantFreeBytes: 256 * gb,
            diskMountPath: "/", netRxBytesPerSec: 0, netTxBytesPerSec: 0, uptimeSeconds: 7200,
            socPeakTempC: cpu > 85 ? 82 : 46
        )
    }

    private func dashboardBattery(percent: Int, plugged: Bool, charging: Bool, power: Double) -> BatteryTelemetry {
        BatteryTelemetry(
            isPresent: true, chargePercent: percent, isExternalConnected: plugged, isCharging: charging,
            isFullyCharged: percent == 100, timeRemainingMinutes: charging ? 45 : nil,
            designCapacityMah: 5000, rawMaxCapacityMah: 4900, nominalMaxCapacityMah: 4900,
            rawCurrentCapacityMah: 49 * percent, cycleCount: 42, batteryTempC: 30,
            batteryAmperageMa: charging ? 1500 : (plugged ? 0 : -Int(power * 1000 / 12)), batteryVoltageMv: 12000,
            batteryPowerW: charging ? 18 : (plugged ? 0 : -power), systemPowerW: power,
            adapterPowerW: plugged ? power + (charging ? 18 : 0) : nil,
            adapterWatts: plugged ? 67 : nil, adapterVoltageMv: nil, adapterAmperageMa: nil,
            adapterName: nil, adapterManufacturer: nil, adapterSerial: nil, batterySerial: nil,
            isLowPowerModeEnabled: false, isChargingInhibitedSMC: false, isAdapterInhibitedSMC: false,
            supportsChargeControl: false, supportsDischargeControl: false
        )
    }
}

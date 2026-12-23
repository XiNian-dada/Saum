import AppKit
import QuartzCore
import SaumCore

extension UIBenchmarkRunner {
    /// Dedicated run. Freeze sampler inputs for both motion settings and keep the same hosted battery tab.
    func runInteractionPolishScenarios() async {
        appState.selectedTab = .battery
        guard await stopBenchmarkSamplers() else { return }
        let originalBattery = appState.battery
        let originalDischarge = appState.isDischargeActive
        defer {
            appState.battery = originalBattery
            appState.isDischargeActive = originalDischarge
        }
        appState.isDischargeActive = false
        await measureFixedPowerFlow()
        appState.selectedTab = .processes
        try? await Task.sleep(for: .milliseconds(450))
        await measureRapidClear()
    }

    private func fixedBattery(charge: Double, system: Double) -> BatteryTelemetry {
        BatteryTelemetry(
            isPresent: true, chargePercent: 72, isExternalConnected: true, isCharging: true,
            isFullyCharged: false, timeRemainingMinutes: 40, designCapacityMah: 5000,
            rawMaxCapacityMah: 4900, nominalMaxCapacityMah: 4900, rawCurrentCapacityMah: 3528,
            cycleCount: 42, batteryTempC: 30, batteryAmperageMa: Int(charge * 1000 / 12), batteryVoltageMv: 12000,
            batteryPowerW: charge, systemPowerW: system, adapterPowerW: charge + system,
            adapterWatts: 67, adapterVoltageMv: nil, adapterAmperageMa: nil,
            adapterName: nil, adapterManufacturer: nil, adapterSerial: nil, batterySerial: nil,
            isLowPowerModeEnabled: false, isChargingInhibitedSMC: false, isAdapterInhibitedSMC: false,
            supportsChargeControl: true, supportsDischargeControl: true
        )
    }

    private func conduit(in root: NSView) -> PowerConduitNSView? {
        if let view = root as? PowerConduitNSView { return view }
        for child in root.subviews where !child.isHidden {
            if let view = conduit(in: child) { return view }
        }
        return nil
    }

    private func measureFixedPowerFlow() async {
        guard let root = popoverProvider()?.contentViewController?.view, let window = root.window else {
            recordAssertionFailure("battery benchmark needs a visible popover")
            return
        }
        let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for (charge, system) in [(0.0, 15.0), (12.0, 0.0), (12.0, 15.0)] {
            appState.battery = fixedBattery(charge: charge, system: system)
            try? await Task.sleep(for: .milliseconds(400))
            guard let flow = conduit(in: root), flow.movingBranches == (motion && charge > 0, motion && system > 0) else {
                recordAssertionFailure("wrong active power branches at charge=\(charge) system=\(system)")
                return
            }
        }
        guard let flow = conduit(in: root) else {
            recordAssertionFailure("lost battery conduit")
            return
        }
        defer { flow.suppressMotionForBenchmark = false }
        let fixture = appState.battery
        window.contentView?.layoutSubtreeIfNeeded()
        root.layoutSubtreeIfNeeded()
        let views = collectHoverViews(in: root)
        let waypoints = powerFlowHoverWaypoints(in: root, flow: flow, hoverViews: views)
        let width = root.bounds.width
        for paused in [false, true] {
            flow.suppressMotionForBenchmark = paused
            try? await Task.sleep(for: .milliseconds(250))
            let expected = motion && !paused
            for sweep in [false, true] {
                let phase = "battery_fixed_\(sweep ? "hover" : "idle")_\(paused ? "static" : "flow")"
                await measure(phase) {
                    var note = "charge=12W system=15W moving=\(expected)"
                    if sweep {
                        let ticks = 360
                        let result = await sweepHoverTrajectory(in: window, hoverViews: views, ticks: ticks) { i in
                            self.interpolatedHoverPoint(tick: i, ticks: ticks, width: width, waypoints: waypoints)
                        }
                        note += String(format: " transitions=%d eventHz=%.1f", result.transitions, result.actualHz)
                        if result.transitions == 0 { recordAssertionFailure("battery sweep missed every hover target") }
                    } else {
                        try? await Task.sleep(for: .seconds(4))
                    }
                    if appState.battery != fixture || flow.window !== window || flow.movingBranches != (expected, expected) {
                        recordAssertionFailure("battery benchmark fixture or pulse state changed")
                    }
                    return note
                }
            }
        }
    }

    private func powerFlowHoverWaypoints(in root: NSView, flow: PowerConduitNSView, hoverViews: [HoverBackdropNSView]) -> [NSPoint] {
        let rootRect = root.convert(root.bounds, to: nil)
        let targetCenters: [NSPoint] = hoverViews.compactMap { view in
            guard !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 2, view.bounds.height > 2 else { return nil }
            let rectInWindow = view.convert(view.bounds, to: nil)
            let visibleRect = rootRect.isEmpty ? rectInWindow : rectInWindow.intersection(rootRect)
            guard !visibleRect.isNull, !visibleRect.isEmpty, visibleRect.width > 2, visibleRect.height > 2 else { return nil }
            return NSPoint(x: visibleRect.midX, y: visibleRect.midY)
        }
        guard !targetCenters.isEmpty else { return [] }
        let sampled = targetCenters.count <= 9
            ? targetCenters
            : (0..<9).map { targetCenters[($0 * (targetCenters.count - 1)) / 8] }
        let flowRect = flow.convert(flow.bounds, to: nil)
        let fractions: [CGFloat] = [0.25, 0.5, 0.75]
        let flowAnchors = (flowRect.width > 8 && flowRect.height > 8)
            ? fractions.map { NSPoint(x: flowRect.minX + flowRect.width * $0, y: flowRect.midY) }
            : [NSPoint(x: rootRect.midX, y: rootRect.midY)]
        let safeRect = (rootRect.width > 32 && rootRect.height > 32) ? rootRect.insetBy(dx: 16, dy: 16) : rootRect
        var waypoints: [NSPoint] = [flowAnchors[0]]
        for (idx, center) in sampled.enumerated() {
            waypoints.append(center)
            let anchor = flowAnchors[(idx + 1) % flowAnchors.count]
            if idx.isMultiple(of: 2), !safeRect.isEmpty {
                let offsetY = (center.y - 28 >= safeRect.minY) ? (center.y - 28) : min(center.y + 28, safeRect.maxY)
                let adjacent = NSPoint(x: min(max(center.x, safeRect.minX), safeRect.maxX), y: offsetY)
                waypoints.append(hitHoverView(atWindowPoint: adjacent, in: hoverViews) == nil ? adjacent : anchor)
            } else {
                waypoints.append(anchor)
            }
        }
        return waypoints
    }

    private func interpolatedHoverPoint(tick: Int, ticks: Int, width: CGFloat, waypoints: [NSPoint]) -> NSPoint {
        guard waypoints.count >= 2 else {
            let t = Double(tick) / Double(max(1, ticks))
            let x = 30.0 + (width - 60.0) * (0.5 + 0.45 * sin(t * 16.0))
            let y = 120.0 + 360.0 * (0.5 + 0.45 * cos(t * 13.0))
            return NSPoint(x: x, y: y)
        }
        let segments = waypoints.count - 1
        let scaled = (Double(tick) / Double(max(1, ticks - 1))) * Double(segments)
        let index = min(segments - 1, max(0, Int(scaled)))
        let frac = CGFloat(min(1.0, max(0.0, scaled - Double(index))))
        let smooth = frac * frac * (3.0 - 2.0 * frac)
        let start = waypoints[index]
        let end = waypoints[index + 1]
        return NSPoint(x: start.x + (end.x - start.x) * smooth, y: start.y + (end.y - start.y) * smooth)
    }

    private func measureRapidClear() async {
        await measure("processes_rapid_clear") {
            var elapsed: [Double] = []
            for _ in 0..<10 {
                appState.processSearchQuery = "saum"
                let deadline = monotonicSeconds() + 0.5
                while appState.inFlightProcessDeriveTask == nil && monotonicSeconds() < deadline {
                    try? await Task.sleep(for: .milliseconds(1))
                }
                guard let wait = appState.inFlightProcessDeriveTask else {
                    recordAssertionFailure("search debounce never started")
                    break
                }
                try? await Task.sleep(for: .milliseconds(8))
                let start = monotonicSeconds()
                appState.processSearchQuery = ""
                let revision = appState.currentDisplayInputRevision
                while appState.committedDisplayInputRevision < revision && monotonicSeconds() < start + 0.5 {
                    try? await Task.sleep(for: .milliseconds(1))
                }
                guard wait.isCancelled, appState.committedDisplayInputRevision >= revision,
                      !appState.derivedProcessDisplay.rows.isEmpty,
                      appState.derivedProcessDisplay.matchedCount == appState.topProcesses.count else {
                    recordAssertionFailure("immediate clear failed to interrupt pending search or restore rows")
                    break
                }
                elapsed.append((monotonicSeconds() - start) * 1000)
            }
            guard !elapsed.isEmpty else { return "no_clear_samples" }
            let median = elapsed.sorted()[elapsed.count / 2]
            return String(format: "cancelled=%d model(p50=%.1f max=%.1fms)", elapsed.count, median, elapsed.max() ?? 0)
        }
    }
}

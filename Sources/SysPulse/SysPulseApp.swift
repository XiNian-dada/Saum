import AppKit
import Observation
import QuartzCore
import SwiftUI
import SysPulseCore

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var appState: AppState?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var lastRenderedImage: NSImage?
    private var appearanceObservation: NSKeyValueObservation?
    private var unmountPopoverTask: Task<Void, Never>?
    private var suppressToggleUntil: CFAbsoluteTime = 0
    private var isTrackingStatusBar = false

    private static let sharedDelegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = sharedDelegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let state = AppState()
        self.appState = state

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.imagePosition = .imageOnly
        }
        self.statusItem = item

        let pop = NSPopover()
        pop.contentSize = NSSize(width: 480, height: 610)
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        self.popover = pop

        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshStatusBarImageNow()
            }
        }

        startStatusBarObservation()
    }

    func applicationWillTerminate(_ notification: Notification) {
        unmountPopoverTask?.cancel()
        unmountPopoverTask = nil
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        isTrackingStatusBar = false
    }

    private func makePopoverHostingController(state: AppState) -> NSHostingController<AnyView> {
        let hostingController = NSHostingController(
            rootView: AnyView(
                PopoverRootView(state: state)
                    .frame(width: 480, height: 610)
            )
        )
        hostingController.sizingOptions = []
        return hostingController
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let pop = popover, let button = statusItem?.button, let state = appState else { return }

        let now = CFAbsoluteTimeGetCurrent()
        if !pop.isShown && now < suppressToggleUntil {
            suppressToggleUntil = 0
            return
        }

        if pop.isShown {
            pop.performClose(sender)
            return
        }

        unmountPopoverTask?.cancel()
        unmountPopoverTask = nil
        if pop.contentViewController == nil {
            pop.contentViewController = makePopoverHostingController(state: state)
        }

        NSApp.activate()
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)

        if let popWindow = pop.contentViewController?.view.window {
            popWindow.makeKey()
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                popWindow.alphaValue = 1.0
            } else {
                let targetOrigin = popWindow.frame.origin
                // Smooth GPU-composited drop-in & fade from menu bar (zero SwiftUI layout overhead).
                popWindow.alphaValue = 0.0
                popWindow.setFrameOrigin(NSPoint(x: targetOrigin.x, y: targetOrigin.y + 6))
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.22
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
                    popWindow.animator().alphaValue = 1.0
                    popWindow.animator().setFrameOrigin(targetOrigin)
                }
            }
        }
    }

    // MARK: - NSPopoverDelegate

    func popoverWillShow(_ notification: Notification) {
        unmountPopoverTask?.cancel()
        unmountPopoverTask = nil
        appState?.setPopoverOpen(true)
    }

    func popoverWillClose(_ notification: Notification) {
        // Prevent `.transient` auto-close on status bar click from immediately re-opening the popover.
        if let event = NSApp.currentEvent,
           event.type == .leftMouseDown || event.type == .rightMouseDown,
           let buttonWindow = statusItem?.button?.window,
           event.window === buttonWindow
        {
            suppressToggleUntil = CFAbsoluteTimeGetCurrent() + 0.30
        }
    }

    func popoverDidClose(_ notification: Notification) {
        appState?.setPopoverOpen(false)

        // Keep hosting controller warm for 20s for instant re-open, then detach to reclaim
        // CoreAnimation/Metal/Liquid Glass memory and stop background SwiftUI observations.
        unmountPopoverTask?.cancel()
        unmountPopoverTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, let pop = self.popover, !pop.isShown else { return }
            pop.contentViewController = nil
        }
    }

    // MARK: - Direct AppKit Status Item Observation (Zero SwiftUI Hosting Overhead in Menu Bar)

    private func startStatusBarObservation() {
        isTrackingStatusBar = true
        observeStatusBarTick()
    }

    private func observeStatusBarTick() {
        guard isTrackingStatusBar, let state = appState else { return }
        withObservationTracking {
            renderStatusBar(from: state)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeStatusBarTick()
            }
        }
    }

    private func refreshStatusBarImageNow() {
        guard let state = appState else { return }
        renderStatusBar(from: state)
    }

    private func renderStatusBar(from state: AppState) {
        guard let button = statusItem?.button else { return }

        var items: [MenuBarRenderer.MetricItem] = []
        if !state.prefs.menuBarDotOnly {
            if let v = state.vitals {
                if state.prefs.showMenuBarCPU {
                    items.append(.init(symbolName: "cpu", text: String(format: "%.0f%%", v.cpuTotalPercent)))
                }
                if state.prefs.showMenuBarMemory {
                    items.append(.init(symbolName: "memorychip", text: String(format: "%.0f%%", v.memoryUsedPercent)))
                }
                if state.prefs.showMenuBarBattery, let bat = state.battery {
                    items.append(.init(
                        symbolName: bat.isCharging ? "battery.100.bolt" : "battery.75",
                        text: "\(bat.chargePercent)%"
                    ))
                }
                if state.prefs.showMenuBarPowerWatts, let pwr = v.systemPowerW {
                    items.append(.init(symbolName: "bolt.fill", text: String(format: "%.0fW", pwr)))
                }
                if state.prefs.showMenuBarTemp, let temp = v.socPeakTempC {
                    items.append(.init(symbolName: "thermometer.medium", text: String(format: "%.0f°", temp)))
                }
            }
            if state.prefs.showMenuBarFanRPM, let fan = state.fans.first {
                items.append(.init(symbolName: "fan", text: String(format: "%.0f", fan.actualRPM)))
            }
        }

        let showLeadingStatus = state.prefs.menuBarDotOnly
            || items.isEmpty
            || state.healthLevel != .healthy
            || state.hasManualFans
            || state.hasActiveBatteryOverride

        let symbolName: String = switch state.healthLevel {
        case .healthy:
            if state.hasManualFans {
                "fan.fill"
            } else if state.hasActiveBatteryOverride {
                "battery.75"
            } else {
                "gauge.with.dots.needle.50percent"
            }
        case .warning:
            "exclamationmark.triangle.fill"
        case .critical:
            "exclamationmark.octagon.fill"
        }

        let tone: MenuBarRenderer.StatusTone = switch state.healthLevel {
        case .healthy:
            (state.hasManualFans || state.hasActiveBatteryOverride) ? .orange : .monochrome
        case .warning:
            .orange
        case .critical:
            .red
        }

        let rendered = MenuBarRenderer.render(
            statusSymbol: showLeadingStatus ? symbolName : nil,
            tone: tone,
            items: items,
            badgeCount: (state.prefs.menuBarDotOnly && !state.anomalies.isEmpty) ? state.anomalies.count : nil
        )

        if rendered !== lastRenderedImage {
            lastRenderedImage = rendered
            button.image = rendered
        }
    }
}

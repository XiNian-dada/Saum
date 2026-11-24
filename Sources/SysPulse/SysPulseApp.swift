import AppKit
import SwiftUI
import SysPulseCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

@main
struct SysPulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        MenuBarExtra {
            Group {
                if appState.isPopoverViewMounted {
                    PopoverRootView(state: appState)
                } else {
                    Color.clear
                }
            }
            .frame(width: 480, height: 610)
            .background(
                PopoverWindowVisibilityObserver { isVisible in
                    if isVisible {
                        NSApp.activate()
                    }
                    appState.setPopoverOpen(isVisible)
                }
            )
            .onAppear {
                NSApp.activate()
                appState.setPopoverOpen(true)
            }
            .onDisappear {
                appState.setPopoverOpen(false)
            }
        } label: {
            MenuBarLabel(state: appState)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Bridges AppKit `NSWindow.isVisible` KVO + window lifecycle notifications so `MenuBarExtra(.window)`
/// reliably detects `orderOut` dismissal on macOS 26 even when SwiftUI keeps the hosting view cached.
private struct PopoverWindowVisibilityObserver: NSViewRepresentable {
    let onVisibilityChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ObserverNSView {
        let view = ObserverNSView()
        view.onVisibilityChange = onVisibilityChange
        return view
    }

    func updateNSView(_ nsView: ObserverNSView, context: Context) {
        nsView.onVisibilityChange = onVisibilityChange
    }

    @MainActor
    final class ObserverNSView: NSView {
        var onVisibilityChange: (@MainActor (Bool) -> Void)?
        private nonisolated(unsafe) var observers: [NSObjectProtocol] = []
        private nonisolated(unsafe) var visibilityObservation: NSKeyValueObservation?
        private var lastReportedVisible: Bool?

        deinit {
            visibilityObservation?.invalidate()
            for token in observers {
                NotificationCenter.default.removeObserver(token)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            teardownObservers()

            guard let win = window else {
                report(false)
                return
            }

            // KVO on NSWindow.isVisible fires immediately on AppKit orderFront / orderOut.
            visibilityObservation = win.observe(\.isVisible, options: [.new]) { [weak self] window, _ in
                Task { @MainActor [weak self] in
                    self?.report(window.isVisible)
                }
            }

            let nc = NotificationCenter.default
            let becomeKeyToken = nc.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: win,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let w = self.window else { return }
                    self.report(w.isVisible)
                }
            }
            let resignKeyToken = nc.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: win,
                queue: .main
            ) { [weak self] _ in
                // Defer 1 runloop tick so confirmation sheets keep `w.isVisible == true`,
                // while clicking outside to dismiss the popover immediately reads `w.isVisible == false`.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.report(self.window?.isVisible ?? false)
                    }
                }
            }
            let occlusionToken = nc.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: win,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let w = self.window else { return }
                    self.report(w.isVisible && w.occlusionState.contains(.visible))
                }
            }
            let closeToken = nc.addObserver(
                forName: NSWindow.willCloseNotification,
                object: win,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.report(false)
                }
            }
            observers = [becomeKeyToken, resignKeyToken, occlusionToken, closeToken]

            if win.isVisible {
                report(true)
            }
        }

        private func teardownObservers() {
            visibilityObservation?.invalidate()
            visibilityObservation = nil
            let nc = NotificationCenter.default
            for token in observers {
                nc.removeObserver(token)
            }
            observers.removeAll()
        }

        private func report(_ visible: Bool) {
            guard lastReportedVisible != visible else { return }
            lastReportedVisible = visible
            onVisibilityChange?(visible)
        }
    }
}

private struct MenuBarLabel: View {
    let state: AppState

    var body: some View {
        let items = metricItems
        let showLeadingStatus = state.prefs.menuBarDotOnly
            || items.isEmpty
            || state.healthLevel != .healthy
            || state.hasManualFans
            || state.hasActiveBatteryOverride

        let rendered = MenuBarRenderer.render(
            statusSymbol: showLeadingStatus ? symbolName : nil,
            tone: statusTone,
            items: state.prefs.menuBarDotOnly ? [] : items,
            badgeCount: (state.prefs.menuBarDotOnly && !state.anomalies.isEmpty) ? state.anomalies.count : nil
        )
        Image(nsImage: rendered)
    }

    private var metricItems: [MenuBarRenderer.MetricItem] {
        var items: [MenuBarRenderer.MetricItem] = []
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
        return items
    }

    private var symbolName: String {
        switch state.healthLevel {
        case .healthy:
            if state.hasManualFans { return "fan.fill" }
            if state.hasActiveBatteryOverride { return "battery.75" }
            return "gauge.with.dots.needle.50percent"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .critical:
            return "exclamationmark.octagon.fill"
        }
    }

    private var statusTone: MenuBarRenderer.StatusTone {
        switch state.healthLevel {
        case .healthy:
            return (state.hasManualFans || state.hasActiveBatteryOverride) ? .orange : .monochrome
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }
}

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
            PopoverRootView(state: appState)
                .frame(width: 480, height: 610)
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

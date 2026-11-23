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
                .frame(width: 468, height: 600)
                .onAppear {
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
        HStack(spacing: 4) {
            Image(systemName: symbolName)
                .symbolRenderingMode(.palette)
                .foregroundStyle(statusColor, .primary)

            if state.prefs.menuBarDotOnly {
                if !state.anomalies.isEmpty {
                    Text("\(state.anomalies.count)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(statusColor)
                }
            } else if !segments.isEmpty {
                Text(segments.joined(separator: " · "))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
        }
    }

    private var segments: [String] {
        var parts: [String] = []
        if let v = state.vitals {
            if state.prefs.showMenuBarCPU {
                parts.append(String(format: "%.0f%%", v.cpuTotalPercent))
            }
            if state.prefs.showMenuBarMemory {
                parts.append(String(format: "%.0f%%", v.memoryUsedPercent))
            }
            if state.prefs.showMenuBarBattery, let bat = state.battery {
                parts.append("\(bat.chargePercent)%")
            }
            if state.prefs.showMenuBarPowerWatts, let pwr = v.systemPowerW {
                parts.append(String(format: "%.0fW", pwr))
            }
            if state.prefs.showMenuBarTemp, let temp = v.socPeakTempC {
                parts.append(String(format: "%.0f°", temp))
            }
        }
        if state.prefs.showMenuBarFanRPM, let fan = state.fans.first {
            parts.append(String(format: "%.0fr", fan.actualRPM))
        }
        return parts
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

    private var statusColor: Color {
        switch state.healthLevel {
        case .healthy:
            return (state.hasManualFans || state.hasActiveBatteryOverride) ? .orange : .green
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }
}

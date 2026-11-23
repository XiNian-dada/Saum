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
                .frame(width: 440, height: 560)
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

            if state.menuBarDisplayMode == .compactVitals, let vitals = state.vitals {
                Text(String(format: "%.0f%% · %.0f%%", vitals.cpuTotalPercent, vitals.memoryUsedPercent))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            } else if !state.anomalies.isEmpty {
                Text("\(state.anomalies.count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(statusColor)
            }
        }
    }

    private var symbolName: String {
        switch state.healthLevel {
        case .healthy:
            return state.hasManualFans ? "fan.fill" : "gauge.with.dots.needle.50percent"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .critical:
            return "exclamationmark.octagon.fill"
        }
    }

    private var statusColor: Color {
        switch state.healthLevel {
        case .healthy:
            return state.hasManualFans ? .orange : .green
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }
}

import AppKit
import SaumCore
import SwiftUI

/// Only editing actions and bindings for the local draft. Applying hardware changes is excluded.
@MainActor
struct MotionFanDraft {
    let custom: () -> Void
    let preset: (Double) -> Void
    let cancel: () -> Void
    let synced: Binding<Bool>
    let shared: Binding<Double>
    let individual: Binding<[Int: Double]>
    let editing: Binding<Bool>
}

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionControls() async {
        let state = appState
        guard state.suppressPreferencesPersistence, !state.hardwareControlEnabled,
              !state.isApplyingFan, !state.isManagingHelper else {
            recordAssertionFailure(
                "controls requires benchmark persistence isolation and disabled hardware control"
            )
            return
        }

        let deadline = monotonicSeconds() + 5
        while state.isSamplingVitals || state.isSamplingAudits {
            guard !Task.isCancelled, monotonicSeconds() < deadline else {
                recordAssertionFailure("controls samplers did not settle")
                return
            }
            await motionPause(25)
        }
        guard !Task.isCancelled else { return }

        let fans = state.fans
        let fanCurveEnabled = state.prefs.fanAutoCurveEnabled
        let fanMessage = state.fanActionMessage
        let startup = state.startupItems
        let startupDate = state.lastStartupAuditAt
        let startupIncomplete = state.startupAuditIncomplete
        let startupFocus = state.focusedStartupItemID
        let issuesOnly = state.showOnlyStartupIssues
        let pendingVitals = state.pendingVitalsRefresh

        // Reserve only the publishers that can replace these visual fixtures.
        // The existing benchmark instance retains its other read-only sampling.
        state.isSamplingVitals = true
        state.motionBindings?.pausesAudits = true
        state.prefs.fanAutoCurveEnabled = false
        state.fanActionMessage = nil
        state.fans = [
            FanInfo(index: 0, name: "Left Fan", actualRPM: 2100, minRPM: 1499, maxRPM: 4296,
                    targetRPM: 2100, mode: .auto, rpmDataType: "flt "),
            FanInfo(index: 1, name: "Right Fan", actualRPM: 2350, minRPM: 1499, maxRPM: 4744,
                    targetRPM: 2350, mode: .auto, rpmDataType: "flt ")
        ]

        let panel = motionPanel(Color.clear, width: 580, height: 700)
        panel.backgroundColor = .windowBackgroundColor
        panel.appearance = NSApp.appearance
        defer {
            // Detach first so fixture restoration cannot update the temporary controls.
            panel.contentView = nil
            panel.close()
            state.fans = fans
            state.prefs.fanAutoCurveEnabled = fanCurveEnabled
            state.fanActionMessage = fanMessage
            state.startupItems = startup
            state.lastStartupAuditAt = startupDate
            state.startupAuditIncomplete = startupIncomplete
            state.focusedStartupItemID = startupFocus
            state.showOnlyStartupIssues = issuesOnly
            state.pendingVitalsRefresh = pendingVitals
            state.motionBindings?.pausesAudits = false
            state.isSamplingVitals = false
        }

        func showFans() {
            panel.contentView = NSHostingView(rootView:
                ScrollView {
                    FansTabView(state: state).padding(16)
                }
            )
        }

        func checkSliders(_ count: Int) {
            guard let draft = state.motionBindings?.fanDraft else {
                recordAssertionFailure("controls fan draft is unavailable")
                return
            }
            let sliderCount = draft.synced.wrappedValue ? 1 : state.fans.count
            let actual = draft.editing.wrappedValue ? sliderCount : 0
            if actual != count {
                recordAssertionFailure("controls expected \(count) draft sliders, got \(actual)")
            }
        }

        func showStartup() {
            state.showOnlyStartupIssues = false
            state.focusedStartupItemID = nil
            state.lastStartupAuditAt = Date()
            state.startupAuditIncomplete = false
            state.startupItems = [StartupItem(
                id: "motion-controls-startup",
                label: "com.example.SaumBench.background-update-agent",
                scope: .userAgent,
                plistPath: "/SaumBench/LaunchAgents/com.example.SaumBench.background-update-agent.plist",
                executablePath: "/SaumBench/Applications/Background Update.app/Contents/MacOS/Updater",
                runtimeState: .loaded, pid: nil, enablement: .enabled,
                lastExitCode: 0, runs: 12, keepAlive: false, runAtLoad: true,
                issue: .none, isThirdParty: true
            )]
            panel.contentView = NSHostingView(rootView:
                ScrollView {
                    StartupTabView(state: state).padding(16)
                }
            )
        }

        func toggleStartup() {
            state.motionBindings?.startup?.toggle("motion-controls-startup")
        }

        func checkStartup(expanded: Bool) {
            let actual = state.motionBindings?.startup?.expanded.wrappedValue.contains("motion-controls-startup")
            if actual != expanded {
                recordAssertionFailure("controls startup disclosure state mismatch expanded=\(expanded)")
            }
        }

        showFans()
        await motionPause(300)
        guard let draft = state.motionBindings?.fanDraft else {
            recordAssertionFailure("controls fan draft did not appear")
            return
        }
        await recordMotion("controls", panel, [
            (400, "fans-custom-draft", { draft.custom() }),
            (450, "fans-shared-slider-check", { checkSliders(1) }),
            (300, "fans-shared-increment", { draft.shared.wrappedValue += 25 }),
            (400, "fans-independent-draft", { draft.synced.wrappedValue.toggle() }),
            (450, "fans-independent-sliders-check", { checkSliders(2) }),
            (300, "fans-independent-increment", { draft.individual.wrappedValue[0, default: 2100] += 25 }),
            (400, "fans-preset-85", { draft.preset(85) }),
            (450, "fans-sync-draft", { draft.synced.wrappedValue.toggle() }),
            (450, "fans-synced-slider-check", { checkSliders(1) }),
            (350, "fans-cancel-draft", { draft.cancel() }),
            (450, "fans-cancel-check", { checkSliders(0) }),
            (350, "fans-preset-35", { draft.preset(35) }),
            (100, "fans-cancel-interruption", { draft.cancel() }),
            (100, "fans-custom-reversal", { draft.custom() }),
            (500, "fans-final-cancel", { draft.cancel() }),
            (550, "startup-details", { showStartup() }),
            (550, "startup-expand", { toggleStartup() }),
            (550, "startup-expanded-check", { checkStartup(expanded: true) }),
            (350, "startup-collapse", { toggleStartup() }),
            (100, "startup-reverse-expand", { toggleStartup() }),
            (550, "startup-reversed-check", { checkStartup(expanded: true) }),
            (350, "startup-final-collapse", { toggleStartup() }),
            (450, "startup-collapsed-check", { checkStartup(expanded: false) })
        ])
    }
}

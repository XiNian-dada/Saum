import AppKit
import QuartzCore
import ServiceManagement
import SwiftUI
import SaumCore

/// Observable navigation driver shared between `OnboardingWindowController` and `OnboardingView`,
/// allowing both interactive user flow and automated UI benchmark walkthrough verification.
@MainActor
@Observable
final class OnboardingModel {
    var experience = WelcomeExperience.monitor
    var statusImage: NSImage?
    var statusIsDark = false
    @ObservationIgnored var openPanel: (() -> Void)?

    func updateStatus(from button: NSStatusBarButton?) {
        statusIsDark = button?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        statusImage = button?.image
    }

    var currentStep: OnboardingStep = .welcome
    var slideDirection: CGFloat = 1
    var permissions: Set<OnboardingPermission> = []
    var stepRevealStages: [Int: Int] = [OnboardingStep.welcome.rawValue: 3]
    var readyBadgePopped = false
    var steps: [OnboardingStep] { OnboardingStepPlanner.orderedSteps(pendingPermissions: permissions) }

    @discardableResult
    func select(_ step: OnboardingStep) -> Bool {
        let ordered = steps
        guard let destination = ordered.firstIndex(of: step) else { return false }
        if let source = ordered.firstIndex(of: currentStep), source != destination {
            slideDirection = destination > source ? 1 : -1
        }
        // Each page is fully revealed at insertion, including direct audit selections.
        stepRevealStages[step.rawValue] = 3
        readyBadgePopped = step == .ready
        currentStep = step
        return true
    }

    func refreshStatus(_ state: AppState) {
        let relevant = OnboardingPermission.relevant(to: state.prefs, hasHardwareNotch: state.hasHardwareNotchScreen)
        if relevant.contains(.calendar) || relevant.contains(.location) {
            state.onRefreshNotchStatus?()
        } else if !relevant.isEmpty {
            state.onRefreshOverflowPermissions?()
        }
        // Keep rows in place while permission dialogs return so their success feedback stays visible.
        if currentStep == .welcome {
            permissions = relevant
            if state.hasScreenRecordingPermission { permissions.remove(.screenRecording) }
            if state.hasAccessibilityPermission { permissions.remove(.accessibility) }
            if state.calendarAccessStatus == .authorized { permissions.remove(.calendar) }
            if state.weatherLocationAccessStatus == .authorized { permissions.remove(.location) }
        }
        if !state.suppressPreferencesPersistence {
            let status = SMAppService.mainApp.status
            state.launchAtLogin = status == .enabled
            if status == .requiresApproval {
                state.launchAtLoginMessage = state.t("settings.login_requires_approval")
            } else if state.launchAtLogin {
                state.launchAtLoginMessage = nil
            }
        }
    }
}

/// Manages the lazily-created first-run onboarding `NSWindow`.
/// Completely destroys the window and its hosting view hierarchy upon completion or dismissal
/// so zero memory, timers, or observers remain resident during normal daily use.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    let appState: AppState
    let model = OnboardingModel()
    var window: NSWindow?
    var activeObserver: NSObjectProtocol?
    var onFinished: ((Bool) -> Void)?

    var isWindowAlive: Bool { window != nil }
    var windowForBench: NSWindow? { window }

    init(appState: AppState) {
        self.appState = appState
        super.init()
    }

    func show(initialStep: OnboardingStep? = nil, activateApp: Bool = true) {
        if let existing = window {
            if initialStep == .welcome { model.select(.welcome) }
            model.refreshStatus(appState)
            if let initialStep, initialStep != .welcome { model.select(initialStep) }
            existing.makeKeyAndOrderFront(nil)
            if activateApp { NSApp.activate(ignoringOtherApps: true) }
            return
        }

        model.select(.welcome)
        model.refreshStatus(appState)
        if let initialStep { model.select(initialStep) }

        let contentSize = NSSize(width: 720, height: 648)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.isReleasedWhenClosed = false
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true
        win.standardWindowButton(.zoomButton)?.isHidden = true
        win.delegate = self
        win.setAccessibilityIdentifier("SaumOnboardingWindow")

        let backdrop = NSVisualEffectView(frame: NSRect(origin: .zero, size: contentSize))
        backdrop.material = .underWindowBackground
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.autoresizingMask = [.width, .height]

        let container = NSView(frame: NSRect(origin: .zero, size: contentSize))
        container.autoresizingMask = [.width, .height]
        container.addSubview(backdrop)

        let rootView = OnboardingView(
            state: appState,
            model: model,
            onSkip: { [weak self] in
                self?.dismiss(markCompleted: true, completedNormally: false)
            },
            onComplete: { [weak self] in
                self?.dismiss(markCompleted: true, completedNormally: true)
            },
            onBackdropOpacityChanged: { [weak self, weak win, weak backdrop] isOpaque in
                guard let self, let win, let backdrop else { return }
                self.applyBackdropAppearance(isOpaque, to: win, effect: backdrop)
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        win.contentView = container
        win.center()

        let initialOpaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        applyBackdropAppearance(initialOpaque, to: win, effect: backdrop)

        window = win
        installActivationObserver()

        win.makeKeyAndOrderFront(nil)
        if activateApp {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func applyBackdropAppearance(_ isOpaque: Bool, to window: NSWindow, effect: NSVisualEffectView) {
        effect.isHidden = isOpaque
        effect.state = isOpaque ? .inactive : .active
        window.isOpaque = isOpaque
        window.backgroundColor = isOpaque ? .windowBackgroundColor : .clear
    }

    func dismiss(markCompleted: Bool, completedNormally: Bool = false) {
        if markCompleted && !appState.prefs.hasCompletedOnboarding {
            appState.prefs.hasCompletedOnboarding = true
        }
        removeActivationObserver()
        if let win = window {
            win.delegate = nil
            win.orderOut(nil)
            win.contentView = nil
            window = nil
        }
        CATransaction.flush()
        onFinished?(completedNormally)
    }

    func windowWillClose(_ notification: Notification) {
        dismiss(markCompleted: true, completedNormally: false)
    }

    func installActivationObserver() {
        removeActivationObserver()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.window != nil else { return }
                self.model.refreshStatus(self.appState)
            }
        }
    }

    func removeActivationObserver() {
        if let obs = activeObserver {
            NotificationCenter.default.removeObserver(obs)
            activeObserver = nil
        }
    }
}

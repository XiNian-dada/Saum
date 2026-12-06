import AppKit
import SwiftUI
import SaumCore

/// Observable navigation driver shared between `OnboardingWindowController` and `OnboardingView`,
/// allowing both interactive user flow and automated UI benchmark walkthrough verification.
@MainActor
@Observable
final class OnboardingModel {
    var currentStep: OnboardingStep = .welcome
    var slideDirection: CGFloat = 1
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

    func show(initialStep: OnboardingStep = .welcome, activateApp: Bool = true) {
        let steps = OnboardingStepPlanner.orderedSteps(hasHardwareNotch: appState.hasHardwareNotchScreen)
        model.currentStep = steps.contains(initialStep) ? initialStep : .welcome
        model.slideDirection = 1

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            if activateApp { NSApp.activate(ignoringOtherApps: true) }
            return
        }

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

        let rootView = OnboardingView(
            state: appState,
            model: model,
            onSkip: { [weak self] in
                self?.dismiss(markCompleted: true, completedNormally: false)
            },
            onComplete: { [weak self] in
                self?.dismiss(markCompleted: true, completedNormally: true)
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = backdrop.bounds
        hosting.autoresizingMask = [.width, .height]
        backdrop.addSubview(hosting)
        win.contentView = backdrop
        win.center()

        window = win
        installActivationObserver()
        appState.onRefreshNotchStatus?()
        appState.onRefreshOverflowPermissions?()

        win.makeKeyAndOrderFront(nil)
        if activateApp {
            NSApp.activate(ignoringOtherApps: true)
        }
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
                self.appState.onRefreshNotchStatus?()
                self.appState.onRefreshOverflowPermissions?()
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

// MARK: - Isolated Subviews

/// Self-contained Step 1 MacBook Pro aluminum top-edge horizon with dead-center Notch Peninsula.
/// Unfolds once cleanly on appear (zero idle wakeup loop) and responds to click.
struct WelcomeEdgeHorizon: View {
    let reduceMotion: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var expanded = false

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(white: 0.14),
                            Color(white: 0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RadialGradient(
                        colors: [
                            Color.accentColor.opacity(expanded ? 0.22 : 0.12),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.5, y: 0.15),
                        startRadius: 10,
                        endRadius: 200
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                )
                .overlay(
                    VStack(spacing: 0) {
                        LinearGradient(
                            colors: [.white.opacity(0.06), .white.opacity(0.28), .white.opacity(0.06)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(height: 1)
                        Spacer()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.5)
                )

            // Miniature translucent macOS menu bar
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: "apple.logo")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.65))
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.26)).frame(width: 24, height: 3.5)
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.16)).frame(width: 18, height: 3.5)
                    Spacer()
                    HStack(spacing: 4) {
                        Circle().fill(SaumPalette.normal.opacity(0.85)).frame(width: 4.5, height: 4.5)
                        RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.32)).frame(width: 28, height: 3.5)
                    }
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.22)).frame(width: 16, height: 3.5)
                }
                .padding(.horizontal, 14)
                .frame(height: 22)
                .background(Color.black.opacity(0.32))
                Spacer()
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Authentic dead-center concave-ear Notch Peninsula expanding smoothly from the top edge
            let ear: CGFloat = 7
            let shape = NotchPeninsulaShape(topEarRadius: ear, bottomCornerRadius: 10)
            HStack(spacing: 0) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
                    .opacity(expanded ? 1 : 0.50)
                Spacer(minLength: 0)
                HStack(spacing: 1.8) {
                    ForEach(0..<4, id: \.self) { idx in
                        Capsule()
                            .fill(SaumPalette.warning)
                            .frame(width: 1.8, height: expanded ? CGFloat([5, 10, 7, 4][idx]) : CGFloat([3, 5, 4, 3][idx]))
                    }
                }
                .opacity(expanded ? 1 : 0.55)
            }
            .padding(.horizontal, ear + 10)
            .frame(width: expanded ? 174 : 126, height: expanded ? 27 : 22)
            .background(Color.black, in: shape)
            .overlay(shape.stroke(Color.white.opacity(0.10), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
        }
        .frame(width: 468, height: 66)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 14, y: 6)
        .contentShape(Rectangle())
        .onTapGesture {
            if reduceMotion {
                expanded.toggle()
            } else {
                withAnimation(SaumMotion.smooth) {
                    expanded.toggle()
                }
            }
        }
        .task(id: reduceMotion) {
            if reduceMotion {
                expanded = true
                return
            }
            expanded = false
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            withAnimation(SaumMotion.smooth) {
                expanded = true
            }
        }
    }
}

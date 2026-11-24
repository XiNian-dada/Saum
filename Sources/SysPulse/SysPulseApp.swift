import AppKit
import Darwin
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
    private var isBenchMode = false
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

        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshStatusBarImageNow()
            }
        }

        startStatusBarObservation()

        if let benchArg = CommandLine.arguments.first(where: { $0 == "--ui-bench" || $0.hasPrefix("--ui-bench=") }) {
            isBenchMode = true
            let filter: String? = benchArg.hasPrefix("--ui-bench=")
                ? String(benchArg.dropFirst("--ui-bench=".count))
                : nil
            Task { @MainActor [weak self] in
                guard let self, let state = self.appState else { return }
                let runner = UIBenchmarkRunner(
                    appState: state,
                    popoverProvider: { [weak self] in self?.popover },
                    openAction: { [weak self] in self?.openPopoverProgrammatically() },
                    closeAction: { [weak self] in
                        guard let pop = self?.popover else { return }
                        pop.animates = false
                        pop.close()
                        pop.animates = true
                    },
                    reclaimAction: { [weak self] in await self?.performIdleMemoryReclaimNow() }
                )
                await runner.run(filter: filter)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        unmountPopoverTask?.cancel()
        unmountPopoverTask = nil
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        isTrackingStatusBar = false
    }

    private func ensurePopover() -> NSPopover {
        if let existing = popover {
            return existing
        }
        let pop = NSPopover()
        pop.contentSize = NSSize(width: 480, height: 610)
        pop.behavior = isBenchMode ? .applicationDefined : .transient
        pop.animates = true
        pop.delegate = self
        self.popover = pop
        return pop
    }

    private func makePopoverContentController(state: AppState) -> PopoverContentViewController {
        PopoverContentViewController(state: state)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        let now = CFAbsoluteTimeGetCurrent()
        if !(popover?.isShown ?? false) && now < suppressToggleUntil {
            suppressToggleUntil = 0
            return
        }

        if let pop = popover, pop.isShown {
            pop.performClose(sender)
            return
        }

        openPopoverProgrammatically(activateApp: true)
    }

    private func openPopoverProgrammatically(activateApp: Bool = false) {
        guard let button = statusItem?.button, let state = appState else { return }
        let pop = ensurePopover()
        if pop.isShown { return }

        unmountPopoverTask?.cancel()
        unmountPopoverTask = nil
        if pop.contentViewController == nil {
            pop.contentViewController = makePopoverContentController(state: state)
        }

        if activateApp {
            NSApp.activate()
        }
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)

        if let popWindow = pop.contentViewController?.view.window {
            if activateApp {
                popWindow.makeKey()
            }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                popWindow.alphaValue = 1.0
            } else {
                // Pure GPU WindowServer opacity fade + CoreAnimation content glide (0 NSWindow frame/layout passes).
                popWindow.alphaValue = 0.0
                (pop.contentViewController as? PopoverContentViewController)?.playEntranceAnimation()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.20
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
                    popWindow.animator().alphaValue = 1.0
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

        // Keep popover warm for 12s for quick re-opens, then destroy `_NSPopoverWindow` (reclaiming ~5MB IOSurfaces),
        // release UI process/icon caches, and return freed malloc pages to macOS.
        unmountPopoverTask?.cancel()
        unmountPopoverTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, !(self.popover?.isShown ?? false) else { return }
            await self.performIdleMemoryReclaimNow()
        }
    }

    private func performIdleMemoryReclaimNow() async {
        guard !(popover?.isShown ?? false) else { return }
        autoreleasepool {
            if let pop = popover {
                (pop.contentViewController as? PopoverContentViewController)?.tearDown()
                pop.delegate = nil
                pop.contentViewController = nil
                self.popover = nil
            }
            appState?.releaseClosedUICaches()
            CATransaction.flush()
        }
        // Let RunLoop & CoreAnimation release deferred window/IOSurface/AttributeGraph backing stores,
        // then return freed malloc pages to the kernel.
        try? await Task.sleep(for: .milliseconds(180))
        malloc_zone_pressure_relief(nil, 0)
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

/// Thin AppKit container around `NSHostingController` so the pop-open entrance animation runs
/// 100% on a CoreAnimation GPU layer without touching `NSWindow.frame` or SwiftUI `AttributeGraph`.
@MainActor
private final class PopoverContentViewController: NSViewController {
    private let hostingController: NSHostingController<AnyView>
    private let animatedHostView = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 610))

    init(state: AppState) {
        let hc = NSHostingController(
            rootView: AnyView(
                PopoverRootView(state: state)
                    .frame(width: 480, height: 610)
            )
        )
        hc.sizingOptions = []
        self.hostingController = hc
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 610))
        root.wantsLayer = true

        animatedHostView.wantsLayer = true
        animatedHostView.frame = root.bounds
        animatedHostView.autoresizingMask = [.width, .height]
        root.addSubview(animatedHostView)

        addChild(hostingController)
        hostingController.view.frame = animatedHostView.bounds
        hostingController.view.autoresizingMask = [.width, .height]
        animatedHostView.addSubview(hostingController.view)

        self.view = root
    }

    func playEntranceAnimation() {
        guard let layer = animatedHostView.layer else { return }
        layer.removeAnimation(forKey: "popoverEntrance")

        let cx = layer.bounds.width * 0.5
        let topY = layer.bounds.height
        var from = CATransform3DIdentity
        from = CATransform3DTranslate(from, cx, topY, 0)
        from = CATransform3DScale(from, 0.985, 0.985, 1.0)
        from = CATransform3DTranslate(from, -cx, -topY + 6.0, 0)

        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = NSValue(caTransform3D: from)
        anim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        anim.duration = 0.20
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
        layer.add(anim, forKey: "popoverEntrance")
    }

    func tearDown() {
        Self.tearDownDecks(in: hostingController.view)
        hostingController.rootView = AnyView(EmptyView())
        hostingController.view.removeFromSuperview()
        hostingController.removeFromParent()
        animatedHostView.removeFromSuperview()
    }

    private static func tearDownDecks(in view: NSView) {
        if let deck = view as? AppKitTabDeckNSView {
            deck.tearDownAll()
        }
        for sub in view.subviews {
            tearDownDecks(in: sub)
        }
    }
}

import AppKit
import QuartzCore
import SwiftUI
import SaumCore

/// Shared by the first layout's selected button and its persistent Core Animation backdrop.
struct TabPillStyle {
    let isDark: Bool
    let highContrast: Bool

    var fillAlpha: CGFloat {
        isDark ? (highContrast ? 0.26 : 0.18) : (highContrast ? 0.18 : 0.12)
    }

    var borderAlpha: CGFloat { highContrast ? 0.48 : (isDark ? 0.14 : 0.12) }
    var borderWidth: CGFloat { highContrast ? SaumStroke.increased : SaumStroke.hairline }
}

struct TabSlidingPillBackdrop: NSViewRepresentable {
    let tabCount: Int
    let selectedIndex: Int
    let isDark: Bool
    let highContrast: Bool
    let reduceMotion: Bool
    var selectedSlotFrame: CGRect? = nil

    func makeNSView(context: Context) -> TabSlidingPillNSView {
        let view = TabSlidingPillNSView()
        view.update(
            tabCount: tabCount,
            selectedIndex: selectedIndex,
            isDark: isDark,
            highContrast: highContrast,
            animated: false,
            selectedSlotFrame: selectedSlotFrame
        )
        return view
    }

    func updateNSView(_ nsView: TabSlidingPillNSView, context: Context) {
        nsView.update(
            tabCount: tabCount,
            selectedIndex: selectedIndex,
            isDark: isDark,
            highContrast: highContrast,
            animated: !reduceMotion,
            selectedSlotFrame: selectedSlotFrame
        )
    }
}

@MainActor
final class TabSlidingPillNSView: NSView {
    let pillLayer = CALayer()
    var tabCount: Int = 1
    var selectedIndex: Int = 0
    var isDark: Bool = true
    var highContrast: Bool = false
    private var selectedSlotFrame: CGRect?
    var hasLaidOutOnce = false
    private var lastLayoutSize: CGSize = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        pillLayer.cornerCurve = .continuous
        layer?.addSublayer(pillLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let appearance = effectiveAppearance
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]).map { $0 == .darkAqua } ?? isDark
        let increased = highContrast || appearance.name == .accessibilityHighContrastAqua || appearance.name == .accessibilityHighContrastDarkAqua
        let style = TabPillStyle(isDark: dark, highContrast: increased)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        appearance.performAsCurrentDrawingAppearance { [self] in
            pillLayer.backgroundColor = NSColor.labelColor.withAlphaComponent(style.fillAlpha).cgColor
            pillLayer.borderColor = NSColor.labelColor.withAlphaComponent(style.borderAlpha).cgColor
            pillLayer.borderWidth = style.borderWidth
        }
        CATransaction.commit()
    }

    func update(
        tabCount: Int,
        selectedIndex: Int,
        isDark: Bool,
        highContrast: Bool,
        animated: Bool,
        selectedSlotFrame: CGRect? = nil
    ) {
        let count = max(1, tabCount)
        let index = min(max(0, selectedIndex), count - 1)
        let countChanged = self.tabCount != count
        let indexChanged = self.selectedIndex != index
        let styleChanged = (self.isDark != isDark) || (self.highContrast != highContrast)
        let measuredFrame = selectedSlotFrame.flatMap { frame in
            let fullyInsideBounds = frame.minX >= bounds.minX && frame.maxX <= bounds.maxX
                && frame.minY >= bounds.minY && frame.maxY <= bounds.maxY
            let finite = frame.origin.x.isFinite && frame.origin.y.isFinite
                && frame.width.isFinite && frame.height.isFinite
                && frame.maxX.isFinite && frame.maxY.isFinite
            return finite && frame.width > 1 && frame.height > 1 && fullyInsideBounds ? frame : nil
        }
        let frameChanged = self.selectedSlotFrame != measuredFrame
        let measurementChanged = (self.selectedSlotFrame == nil) != (measuredFrame == nil)
        self.tabCount = count
        self.selectedIndex = index
        self.isDark = isDark
        self.highContrast = highContrast
        self.selectedSlotFrame = measuredFrame

        if styleChanged || !hasLaidOutOnce { updateColors() }

        guard bounds.width > 1, bounds.height > 1 else {
            hasLaidOutOnce = false
            return
        }
        let sizeChanged = lastLayoutSize != bounds.size
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard indexChanged || countChanged || frameChanged || sizeChanged || !hasLaidOutOnce || (!shouldAnimate && isAnimating) else { return }

        // Keep the pill aligned during badge, language and track reflows.
        let selectionChanged = measuredFrame == nil ? indexChanged || countChanged : indexChanged && !countChanged
        applyGeometry(animated: shouldAnimate && selectionChanged && hasLaidOutOnce && !sizeChanged && !measurementChanged)
        hasLaidOutOnce = true
        lastLayoutSize = bounds.size
    }

    override func layout() {
        super.layout()
        guard bounds.width > 1, bounds.height > 1, !hasLaidOutOnce || lastLayoutSize != bounds.size else { return }
        applyGeometry(animated: false)
        hasLaidOutOnce = true
        lastLayoutSize = bounds.size
    }

    private var isAnimating: Bool {
        pillLayer.animation(forKey: "slidePill") != nil || pillLayer.animation(forKey: "slidePillStretch") != nil
    }

    private func applyGeometry(animated: Bool) {
        let itemWidth: CGFloat
        let itemHeight: CGFloat
        let targetX: CGFloat
        let targetY: CGFloat
        if let selectedSlotFrame {
            // The previous measurement can outlive a narrowing track by one layout pass.
            itemWidth = min(bounds.width, selectedSlotFrame.width)
            itemHeight = min(bounds.height, selectedSlotFrame.height)
            let halfWidth = itemWidth * 0.5
            let halfHeight = itemHeight * 0.5
            targetX = min(max(selectedSlotFrame.midX, halfWidth), bounds.width - halfWidth)
            let slotY = min(max(selectedSlotFrame.midY, halfHeight), bounds.height - halfHeight)
            targetY = layer?.isGeometryFlipped == true ? slotY : bounds.height - slotY
        } else {
            let spacing: CGFloat = 2.0
            let totalSpacing = spacing * CGFloat(max(0, tabCount - 1))
            itemWidth = max(10.0, (bounds.width - totalSpacing) / CGFloat(tabCount))
            itemHeight = bounds.height
            targetX = CGFloat(selectedIndex) * (itemWidth + spacing) + itemWidth * 0.5
            targetY = itemHeight * 0.5
        }
        let target = CGPoint(x: targetX, y: targetY)
        let size = CGSize(width: itemWidth, height: itemHeight)
        let curve: CALayerCornerCurve = selectedSlotFrame == nil ? .continuous : .circular
        let radius = min(itemWidth, itemHeight) * 0.5
        if pillLayer.position == target, pillLayer.bounds.size == size,
           pillLayer.cornerCurve == curve, pillLayer.cornerRadius == radius, animated || !isAnimating { return }

        // Retarget both springs from the same visible frame during rapid switches.
        let visible = animated ? pillLayer.presentation() ?? pillLayer : pillLayer
        let fromX = visible.position.x
        let fromWidth = visible.bounds.width

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.bounds = CGRect(origin: .zero, size: size)
        pillLayer.cornerCurve = curve
        pillLayer.cornerRadius = radius
        pillLayer.position = target
        if animated {
            addSpring("position.x", key: "slidePill", from: fromX, to: targetX)
        } else {
            pillLayer.removeAnimation(forKey: "slidePill")
        }
        if animated && selectedSlotFrame != nil {
            addSpring("bounds.size.width", key: "slidePillStretch", from: fromWidth, to: itemWidth)
        } else {
            pillLayer.removeAnimation(forKey: "slidePillStretch")
        }
        CATransaction.commit()
    }

    private func addSpring(_ keyPath: String, key: String, from: CGFloat, to: CGFloat) {
        let spring = CASpringAnimation(keyPath: keyPath)
        spring.fromValue = from
        spring.toValue = to
        spring.mass = 1
        spring.stiffness = 1600
        spring.damping = 72
        spring.duration = 0.22
        pillLayer.add(spring, forKey: key)
    }
}

/// AppKit-level 2-tab LRU deck caching at most 2 `NSHostingView`s (current + previous tab) so bouncing between
/// tab's `NSHostingView` to the window (`window == nil` for inactive/closed tabs -> 0 background SwiftUI ticks,
/// 0 `FocusBridge` bloat, <2ms warm tab switches, and GPU `CATransition(.fade)` crossfading).
struct AppKitTabDeckView: NSViewRepresentable {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> AppKitTabDeckNSView {
        let view = AppKitTabDeckNSView(state: state)
        view.sync(selectedTab: state.selectedTab, isPopoverOpen: state.isPopoverOpen, reduceMotion: reduceMotion)
        return view
    }

    func updateNSView(_ nsView: AppKitTabDeckNSView, context: Context) {
        nsView.sync(selectedTab: state.selectedTab, isPopoverOpen: state.isPopoverOpen, reduceMotion: reduceMotion)
    }
}

@MainActor
final class AppKitTabDeckNSView: NSView {
    static let maxCachedTabs = 2
    private static let glideAnimationKey = "saumTabGlide"

    let state: AppState
    var hosts: [AppState.Tab: NSHostingView<AnyView>] = [:]
    var lruOrder: [AppState.Tab] = []
    var mountedTab: AppState.Tab?

    init(state: AppState) {
        self.state = state
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        for host in hosts.values where host.frame != bounds {
            host.frame = bounds
        }
    }

    func tearDownAll() {
        for host in hosts.values {
            host.layer?.removeAllAnimations()
            host.removeFromSuperview()
        }
        hosts.removeAll(keepingCapacity: false)
        lruOrder.removeAll(keepingCapacity: false)
        mountedTab = nil
    }

    func sync(selectedTab: AppState.Tab, isPopoverOpen: Bool, reduceMotion: Bool) {
        guard mountedTab != selectedTab || hosts[selectedTab] == nil else {
            if let host = hosts[selectedTab] {
                if host.isHidden {
                    host.isHidden = false
                    host.layer?.opacity = 1
                }
                if (reduceMotion || !isPopoverOpen), let layer = host.layer, layer.animation(forKey: Self.glideAnimationKey) != nil {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    layer.removeAnimation(forKey: Self.glideAnimationKey)
                    layer.transform.m41 = 0
                    layer.opacity = 1
                    CATransaction.commit()
                }
            }
            return
        }

        let previousTab = mountedTab
        let hadPreviousMounted = (previousTab != nil) && isPopoverOpen
        let shouldAnimate = hadPreviousMounted && !reduceMotion

        let tabs = state.visibleTabs
        let oldIdx = previousTab.flatMap { tabs.firstIndex(of: $0) } ?? 0
        let newIdx = tabs.firstIndex(of: selectedTab) ?? 0
        let direction: CGFloat = newIdx >= oldIdx ? 1.0 : -1.0

        // Put only one text layer on screen even when rapid switches interrupt the glide.
        // The previous host stays in the LRU and stops receiving updates while detached.
        if let previousTab, let previous = hosts[previousTab] {
            previous.layer?.removeAnimation(forKey: Self.glideAnimationKey)
            previous.removeFromSuperview()
        }

        let activeHost: NSHostingView<AnyView>
        if let cached = hosts[selectedTab] {
            if cached.superview !== self {
                cached.autoresizingMask = [.width, .height]
                addSubview(cached)
                if cached.frame != bounds {
                    cached.frame = bounds
                }
            } else if cached.frame != bounds && bounds.width > 1 {
                cached.frame = bounds
            }
            cached.layer?.removeAllAnimations()
            cached.layer?.opacity = 1
            cached.isHidden = false
            activeHost = cached
        } else {
            let created = buildHost(for: selectedTab)
            created.autoresizingMask = [.width, .height]
            created.isHidden = false
            addSubview(created)
            created.frame = bounds
            hosts[selectedTab] = created
            activeHost = created
        }

        lruOrder.removeAll { $0 == selectedTab }
        lruOrder.append(selectedTab)
        while lruOrder.count > Self.maxCachedTabs {
            let evicted = lruOrder.removeFirst()
            if evicted != selectedTab, let oldHost = hosts.removeValue(forKey: evicted) {
                oldHost.layer?.removeAllAnimations()
                oldHost.removeFromSuperview()
            }
        }

        mountedTab = selectedTab

        if shouldAnimate {
            activeHost.wantsLayer = true
            if let hostLayer = activeHost.layer {
                hostLayer.removeAllAnimations()
                hostLayer.opacity = 1

                let glide = CABasicAnimation(keyPath: "transform.translation.x")
                glide.fromValue = direction * 12
                glide.toValue = 0.0
                glide.duration = 0.22
                glide.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.82, 0.24, 1)

                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = Float(0.78)
                fade.toValue = Float(1.0)
                fade.duration = 0.15
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

                let group = CAAnimationGroup()
                group.animations = [glide, fade]
                group.duration = glide.duration
                hostLayer.add(group, forKey: Self.glideAnimationKey)
            }
        }
    }

    func buildHost(for tab: AppState.Tab) -> NSHostingView<AnyView> {
        let state = self.state
        let wrapped: AnyView = switch tab {
        case .overview:
            AnyView(OverviewScrollView(state: state))
        case .processes:
            AnyView(ScrollViewReader { proxy in
                ScrollView {
                    ProcessesTabView(state: state, scrollProxy: proxy)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
                .modifier(PopoverScrollEdges())
            })
        case .battery:
            Self.scrollable(BatteryTabView(state: state))
        case .fans:
            Self.scrollable(FansTabView(state: state))
        case .startup:
            Self.scrollable(StartupTabView(state: state))
        case .ports:
            Self.scrollable(PortsLogsTabView(state: state))
        }
        let host = NSHostingView(rootView: wrapped)
        host.sizingOptions = []
        return host
    }

    private static func scrollable(_ content: some View) -> AnyView {
        AnyView(
            ScrollView {
                content
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            .modifier(PopoverScrollEdges())
        )
    }
}

// The popover chrome and each cached hosting view read the same policy in their own environment.
extension EnvironmentValues {
    var usesSoftPopoverEdges: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return !accessibilityReduceTransparency && colorSchemeContrast != .increased
        }
        #endif
        return false
    }
}

struct PopoverScrollEdges: ViewModifier {
    @Environment(\.usesSoftPopoverEdges) private var usesSoftPopoverEdges

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(usesSoftPopoverEdges ? .soft : nil, for: .bottom)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct OverviewScrollView: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                OverviewTabView(state: state)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .id(AppState.Tab.overview)
            }
            .modifier(PopoverScrollEdges())
            .task(id: state.alertScrollRequested) {
                guard state.alertScrollRequested, state.selectedTab == .overview else { return }
                state.alertScrollRequested = false
                withAnimation(reduceMotion ? nil : SaumMotion.snappy) {
                    proxy.scrollTo(AppState.Tab.overview, anchor: .top)
                }
            }
        }
    }
}

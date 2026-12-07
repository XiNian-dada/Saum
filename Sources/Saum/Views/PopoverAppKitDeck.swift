import AppKit
import QuartzCore
import SwiftUI
import SaumCore

struct TabSlidingPillBackdrop: NSViewRepresentable {
    let tabCount: Int
    let selectedIndex: Int
    let isDark: Bool
    let highContrast: Bool
    let reduceMotion: Bool

    func makeNSView(context: Context) -> TabSlidingPillNSView {
        let view = TabSlidingPillNSView()
        view.update(tabCount: tabCount, selectedIndex: selectedIndex, isDark: isDark, highContrast: highContrast, animated: false)
        return view
    }

    func updateNSView(_ nsView: TabSlidingPillNSView, context: Context) {
        nsView.update(tabCount: tabCount, selectedIndex: selectedIndex, isDark: isDark, highContrast: highContrast, animated: !reduceMotion)
    }
}

@MainActor
final class TabSlidingPillNSView: NSView {
    let pillLayer = CALayer()
    var tabCount: Int = 1
    var selectedIndex: Int = 0
    var isDark: Bool = true
    var highContrast: Bool = false
    var hasLaidOutOnce = false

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

    func update(tabCount: Int, selectedIndex: Int, isDark: Bool, highContrast: Bool, animated: Bool) {
        let indexChanged = (self.selectedIndex != selectedIndex) || (self.tabCount != tabCount)
        let styleChanged = (self.isDark != isDark) || (self.highContrast != highContrast)
        self.tabCount = max(1, tabCount)
        self.selectedIndex = min(max(0, selectedIndex), self.tabCount - 1)
        self.isDark = isDark
        self.highContrast = highContrast

        if styleChanged || !hasLaidOutOnce {
            var resolvedFill = NSColor.clear.cgColor
            var resolvedBorder = NSColor.clear.cgColor
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let fillAlpha: CGFloat = isDark
                    ? (highContrast ? 0.26 : 0.18)
                    : (highContrast ? 0.18 : 0.12)
                let borderAlpha: CGFloat = highContrast ? 0.48 : (isDark ? 0.14 : 0.12)
                resolvedFill = NSColor.labelColor.withAlphaComponent(fillAlpha).cgColor
                resolvedBorder = NSColor.labelColor.withAlphaComponent(borderAlpha).cgColor
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pillLayer.backgroundColor = resolvedFill
            pillLayer.borderColor = resolvedBorder
            pillLayer.borderWidth = highContrast ? 1.0 : 0.6
            CATransaction.commit()
        }

        if bounds.width > 1 && bounds.height > 1 {
            applyGeometry(animated: animated && indexChanged && hasLaidOutOnce)
            hasLaidOutOnce = true
        }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 1 && bounds.height > 1 else { return }
        applyGeometry(animated: false)
        hasLaidOutOnce = true
    }

    func applyGeometry(animated: Bool) {
        let spacing: CGFloat = 2.0
        let totalSpacing = spacing * CGFloat(max(0, tabCount - 1))
        let itemWidth = max(10.0, (bounds.width - totalSpacing) / CGFloat(tabCount))
        let targetX = CGFloat(selectedIndex) * (itemWidth + spacing) + itemWidth * 0.5
        let targetY = bounds.height * 0.5
        let radius = bounds.height * 0.5

        if animated {
            let fromPos = pillLayer.presentation()?.position ?? pillLayer.position
            let travelSteps = abs(targetX - fromPos.x) / max(itemWidth, 1)
            let stretchX = min(1.12, 1.0 + 0.035 * max(1.0, travelSteps))

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pillLayer.bounds = CGRect(x: 0, y: 0, width: itemWidth, height: bounds.height)
            pillLayer.cornerRadius = radius
            pillLayer.position = CGPoint(x: targetX, y: targetY)
            CATransaction.commit()

            let spring = CASpringAnimation(keyPath: "position.x")
            spring.fromValue = fromPos.x
            spring.toValue = targetX
            spring.mass = 1.0
            spring.stiffness = 420.0
            spring.damping = 27.0
            spring.initialVelocity = 0.0
            spring.duration = spring.settlingDuration
            pillLayer.add(spring, forKey: "slidePill")

            // Subtle Liquid Glass gelatin stretch along travel axis (pure GPU layer transform).
            let stretch = CAKeyframeAnimation(keyPath: "transform.scale.x")
            stretch.values = [1.0, stretchX, 0.988, 1.0]
            stretch.keyTimes = [0.0, 0.28, 0.72, 1.0]
            stretch.timingFunctions = [
                CAMediaTimingFunction(name: .easeOut),
                CAMediaTimingFunction(name: .easeInEaseOut),
                CAMediaTimingFunction(name: .easeOut)
            ]
            stretch.duration = 0.28
            pillLayer.add(stretch, forKey: "slidePillStretch")
        } else {
            pillLayer.removeAnimation(forKey: "slidePill")
            pillLayer.removeAnimation(forKey: "slidePillStretch")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pillLayer.bounds = CGRect(x: 0, y: 0, width: itemWidth, height: bounds.height)
            pillLayer.cornerRadius = radius
            pillLayer.position = CGPoint(x: targetX, y: targetY)
            CATransaction.commit()
        }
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

    let state: AppState
    var hosts: [AppState.Tab: NSHostingView<AnyView>] = [:]
    var lruOrder: [AppState.Tab] = []
    var mountedTab: AppState.Tab?
    var transitionGeneration: UInt64 = 0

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
        transitionGeneration &+= 1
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
            if let host = hosts[selectedTab], host.isHidden {
                host.isHidden = false
                host.layer?.opacity = 1
            }
            return
        }

        transitionGeneration &+= 1
        let gen = transitionGeneration
        let previousTab = mountedTab
        let hadPreviousMounted = (previousTab != nil) && isPopoverOpen
        let shouldAnimate = hadPreviousMounted && !reduceMotion

        let tabs = state.visibleTabs
        let oldIdx = previousTab.flatMap { tabs.firstIndex(of: $0) } ?? 0
        let newIdx = tabs.firstIndex(of: selectedTab) ?? 0
        let direction: CGFloat = newIdx >= oldIdx ? 1.0 : -1.0

        // Detach any stale third host immediately; keep only the directly outgoing tab alive for a brief GPU cross-slide.
        for (tab, host) in hosts where tab != selectedTab && tab != previousTab {
            host.layer?.removeAllAnimations()
            host.layer?.opacity = 1
            host.isHidden = false
            host.removeFromSuperview()
        }

        let outgoingHost: NSHostingView<AnyView>? = (previousTab != nil && previousTab != selectedTab) ? hosts[previousTab!] : nil
        if let prevHost = outgoingHost, !shouldAnimate {
            prevHost.layer?.removeAllAnimations()
            prevHost.layer?.opacity = 1
            prevHost.isHidden = false
            prevHost.removeFromSuperview()
        }

        let activeHost: NSHostingView<AnyView>
        if let cached = hosts[selectedTab] {
            if cached.superview !== self {
                cached.frame = bounds
                cached.autoresizingMask = [.width, .height]
                addSubview(cached)
            } else if cached.frame != bounds && bounds.width > 1 {
                cached.frame = bounds
            }
            cached.layer?.removeAllAnimations()
            cached.layer?.opacity = 1
            cached.isHidden = false
            activeHost = cached
        } else {
            let created = buildHost(for: selectedTab)
            created.frame = bounds
            created.autoresizingMask = [.width, .height]
            created.isHidden = false
            addSubview(created)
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
            // Coordinated directional exit on outgoing tab (zero SwiftUI frames, auto-hides on completion).
            if let prevHost = outgoingHost, prevHost.superview === self, prevHost !== activeHost {
                prevHost.wantsLayer = true
                if let prevLayer = prevHost.layer {
                    prevLayer.removeAllAnimations()
                    let exitSlide = CABasicAnimation(keyPath: "transform.translation.x")
                    exitSlide.fromValue = CGFloat(0)
                    exitSlide.toValue = -direction * 14.0
                    exitSlide.duration = 0.14
                    exitSlide.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.67, 1.0)

                    let exitFade = CABasicAnimation(keyPath: "opacity")
                    exitFade.fromValue = Float(1.0)
                    exitFade.toValue = Float(0.0)
                    exitFade.duration = 0.13
                    exitFade.timingFunction = CAMediaTimingFunction(name: .easeOut)

                    let exitGroup = CAAnimationGroup()
                    exitGroup.animations = [exitSlide, exitFade]
                    exitGroup.duration = 0.14

                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    CATransaction.setCompletionBlock { [weak self, weak prevHost] in
                        Task { @MainActor in
                            guard let self, let prevHost else { return }
                            // Detach inactive host so it stops processing SwiftUI invalidations while cached.
                            if self.hosts[self.mountedTab ?? selectedTab] !== prevHost {
                                prevHost.layer?.opacity = 1
                                prevHost.isHidden = false
                                prevHost.removeFromSuperview()
                            } else if self.transitionGeneration == gen {
                                prevHost.layer?.opacity = 1
                            }
                        }
                    }
                    prevLayer.opacity = 0
                    prevLayer.add(exitGroup, forKey: "saumTabExit")
                    CATransaction.commit()
                }
            }

            activeHost.wantsLayer = true
            if let hostLayer = activeHost.layer {
                hostLayer.removeAllAnimations()
                hostLayer.opacity = 1

                let glide = CASpringAnimation(keyPath: "transform.translation.x")
                glide.fromValue = direction * 20.0
                glide.toValue = 0.0
                glide.mass = 1.0
                glide.stiffness = 390.0
                glide.damping = 29.0
                glide.initialVelocity = 0.0
                glide.duration = glide.settlingDuration

                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = Float(0.0)
                fade.toValue = Float(1.0)
                fade.duration = 0.15
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

                let group = CAAnimationGroup()
                group.animations = [glide, fade]
                group.duration = max(glide.settlingDuration, fade.duration)
                hostLayer.add(group, forKey: "saumTabGlide")
            }
        }
    }

    func buildHost(for tab: AppState.Tab) -> NSHostingView<AnyView> {
        let state = self.state
        let content: AnyView = switch tab {
        case .overview:
            AnyView(OverviewTabView(state: state))
        case .processes:
            AnyView(ProcessesTabView(state: state))
        case .battery:
            AnyView(BatteryTabView(state: state))
        case .fans:
            AnyView(FansTabView(state: state))
        case .startup:
            AnyView(StartupTabView(state: state))
        case .ports:
            AnyView(PortsLogsTabView(state: state))
        }

        let wrapped = AnyView(
            ScrollView {
                content
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        )
        let host = NSHostingView(rootView: wrapped)
        host.sizingOptions = []
        return host
    }
}


import Foundation

package enum IslandTapTarget: Equatable {
    case overview, music, download

    package static func resolve(
        offset: CGPoint, notchWidth: CGFloat, bandHeight: CGFloat, layout: NotchRestingLayout,
        left: Self?, right: Self?, center: Self
    ) -> Self {
        let x = abs(offset.x)
        guard !layout.hidesEarBadges, offset.y <= bandHeight,
              x > notchWidth / 2, x <= layout.bodyWidth / 2 else { return center }
        return (offset.x < 0 ? left : right) ?? center
    }
}

/// A continuous gesture owns one axis until lift or cancellation. Wheel detents have no gesture lifetime.
package struct IslandScrollGesture {
    package enum Action: Equatable {
        case horizontal(Int)
        case vertical(CGFloat)
    }

    private var accumulatedX: CGFloat = 0
    private var accumulatedY: CGFloat = 0
    private var consumed = false

    package init() {}

    package mutating func update(
        dx: CGFloat, dy: CGFloat, horizontalEnabled: Bool, precise: Bool, continuous: Bool
    ) -> Action? {
        guard !consumed else { return nil }
        if abs(dy) > abs(dx) {
            accumulatedY += dy
            guard abs(accumulatedY) > 14 else { return nil }
            let delta = accumulatedY
            accumulatedY = 0
            accumulatedX = 0
            consumed = continuous
            return .vertical(delta)
        }
        guard horizontalEnabled, abs(dx) > abs(dy), abs(dx) > 0.5 else { return nil }
        accumulatedX += dx
        guard abs(accumulatedX) >= (precise ? 26 : 2.5) else { return nil }
        let step = accumulatedX < 0 ? 1 : -1
        accumulatedX = 0
        accumulatedY = 0
        consumed = continuous
        return .horizontal(step)
    }
}

package struct MusicScrubPosition {
    private var lastX: Double?
    package private(set) var fraction = 0.0

    package mutating func update(startX: Double, x: Double, width: Double, drop: Double, option: Bool) -> Double {
        guard width > 0 else { return fraction }
        let speed = option || drop >= 80 ? 0.1 : (drop >= 36 ? 0.35 : 1)
        let previous = lastX ?? startX
        if lastX == nil { fraction = min(1, max(0, startX / width)) }
        fraction = min(1, max(0, fraction + (x - previous) * speed / width))
        lastX = x
        return fraction
    }

    package init() {}

    package static func remaining(duration: Double, elapsed: Double) -> Double {
        max(0, floor(duration) - floor(max(0, elapsed)))
    }
}

package struct IslandPointerApproach {
    private var previous: (location: CGPoint, time: TimeInterval)?
    private var approachingAt: TimeInterval?

    package init() {}

    package mutating func record(_ point: CGPoint, toward bounds: CGRect, at time: TimeInterval) {
        guard bounds.insetBy(dx: -130, dy: -130).contains(point), !bounds.contains(point), point.y <= bounds.maxY else {
            self = Self()
            return
        }
        guard let previous, time - previous.time < 0.16 else {
            previous = (point, time)
            approachingAt = nil
            return
        }
        let travel = hypot(point.x - previous.location.x, point.y - previous.location.y)
        guard travel >= 3 else { return }
        self.previous = (point, time)
        func distance(_ location: CGPoint) -> CGFloat {
            let horizontal = max(bounds.minX - location.x, location.x - bounds.maxX, 0)
            return hypot(horizontal, max(0, bounds.minY - location.y))
        }
        let gap = distance(point)
        approachingAt = gap <= 90 && distance(previous.location) - gap >= travel * 0.6 ? time : nil
    }

    package func shouldWait(at time: TimeInterval) -> Bool {
        guard let approachingAt else { return false }
        return time >= approachingAt && time - approachingAt < 0.12
    }
}

/// Pure state machine governing scoped Carbon Escape registration and workspace observation.
package struct NotchEscapeHotkeyState: Equatable, Sendable {
    package private(set) var isActive = false
    package private(set) var isPointerInside = false
    package private(set) var isSuspended = false

    package init() {}

    package var shouldRegisterHotkey: Bool {
        isActive && isPointerInside && !isSuspended
    }

    package var shouldObserveWorkspace: Bool {
        isActive && isPointerInside
    }

    package mutating func sync(active: Bool, pointerInside: Bool) {
        isActive = active
        isPointerInside = pointerInside
        if !shouldObserveWorkspace {
            isSuspended = false
        }
    }

    package mutating func applicationDidActivate(isOwnApplication: Bool) {
        if isOwnApplication {
            isSuspended = false
        } else if shouldObserveWorkspace {
            isSuspended = true
        }
    }

    package mutating func resumeIfSuspended() {
        isSuspended = false
    }

    package mutating func reset() {
        self = Self()
    }
}

package enum NotchRightClickPhase: CaseIterable, Equatable, Sendable {
    case collapsed
    case hoverPeek
    case focusHUD
    case schedulePeek
    case usbConnection
    case audioConnection
    case airPodsShowcase
    case weatherGreeting
    case volumeHUD
    case systemEvent
    case notificationStack
    case dropShelf
    case nowPlaying
    case downloadProgress
    case mirror
    case expanded
}

package struct NotchRightClickDismissContext: Equatable, Sendable {
    package var isDownloadInteractionActive: Bool
    package var isAudioOutputMenuPresented: Bool
    package var isDropShelfPreviewing: Bool
    package var isMirrorRequestingPermission: Bool

    package init(
        isDownloadInteractionActive: Bool = false,
        isAudioOutputMenuPresented: Bool = false,
        isDropShelfPreviewing: Bool = false,
        isMirrorRequestingPermission: Bool = false
    ) {
        self.isDownloadInteractionActive = isDownloadInteractionActive
        self.isAudioOutputMenuPresented = isAudioOutputMenuPresented
        self.isDropShelfPreviewing = isDropShelfPreviewing
        self.isMirrorRequestingPermission = isMirrorRequestingPermission
    }
}

package enum NotchRightClickDismissAction: Equatable, Sendable {
    case ignore
    case collapse
    case dismissSchedulePeek
    case dismissAllNotifications
    case dismissAirPodsShowcase
    case dismissDropShelfPreview

    package static func resolve(
        phase: NotchRightClickPhase,
        context: NotchRightClickDismissContext = NotchRightClickDismissContext()
    ) -> Self {
        switch phase {
        case .collapsed:
            return .ignore
        case .hoverPeek, .focusHUD, .volumeHUD, .usbConnection, .audioConnection, .weatherGreeting, .systemEvent:
            return .collapse
        case .schedulePeek:
            return .dismissSchedulePeek
        case .notificationStack:
            return .dismissAllNotifications
        case .airPodsShowcase:
            return .dismissAirPodsShowcase
        case .downloadProgress:
            return context.isDownloadInteractionActive ? .ignore : .collapse
        case .expanded, .nowPlaying:
            return context.isAudioOutputMenuPresented ? .ignore : .collapse
        case .dropShelf:
            return context.isDropShelfPreviewing ? .dismissDropShelfPreview : .collapse
        case .mirror:
            return context.isMirrorRequestingPermission ? .ignore : .collapse
        }
    }
}

extension DownloadProgressItem {
    /// Localized status description shared by collapsed download wing tooltips and VoiceOver values.
    package func wingAccessibilityValue(language: AppLanguage) -> String {
        if phase == .completed {
            return L10n.string("notch.download.preview_complete", language: language)
        }
        if let percent = percentInt {
            let base = L10n.format("notch.download.percent_fmt", language: language, percent)
            if let speed = formattedSpeed {
                return "\(base) · \(speed)"
            }
            return base
        }
        let base = L10n.string("notch.download.downloading", language: language)
        if let speed = formattedSpeed {
            return "\(base) · \(speed)"
        }
        if bytesReceived > 0 {
            return "\(base) · \(formattedSizeSummary)"
        }
        return base
    }

    package func wingHelpText(language: AppLanguage) -> String {
        "\(displayName) · \(wingAccessibilityValue(language: language))"
    }
}

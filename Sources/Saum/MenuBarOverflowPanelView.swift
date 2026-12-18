import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import ScreenCaptureKit
import SwiftUI
import SaumCore

// MARK: - Liquid Glass Floating Overflow Bar UI

final class OverflowKeyboardPanel: NSPanel {
    var onActivity: (() -> Void)?
    override func mouseEntered(with event: NSEvent) { onActivity?() }
    override func mouseExited(with event: NSEvent) { onActivity?() }
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel: onActivity?()
        default: break
        }
        super.sendEvent(event)
    }
    var barTitle: String = ""
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override var canBecomeKey: Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .window }
    override func accessibilityTitle() -> String? { barTitle }
}

struct OverflowShelfPanelView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale
    @State private var refreshSpinCount = 0
    let state: AppState
    let items: [CapturedOverflowItem]
    let isLoading: Bool
    let hasScreenRecording: Bool
    let hasAccessibility: Bool
    let forwardingFeedback: String?
    let isSettingsPreview: Bool
    let onClickItem: (CapturedOverflowItem, Bool, NSView, CGFloat) -> Void
    let onClose: () -> Void
    let onCloseButtonFrameChange: (CGRect) -> Void
    let onYieldNativeBar: () -> Void
    let onRefresh: () -> Void
    let onOpenSettings: () -> Void
    let onRequestScreenRecording: () -> Void
    let onRequestAccessibility: () -> Void

    var body: some View {
        let isSlimCapsule = hasScreenRecording && hasAccessibility && forwardingFeedback == nil
        let hairline = 1.0 / max(1, displayScale)
        let hairlineColor = Color.primary.opacity(contrast == .increased ? 0.26 : 0.12)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if isLoading && items.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(state.t("overflow.loading"))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .padding(.leading, 2)
                    .frame(minHeight: 30)
                } else if items.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(SaumPalette.normal)
                        Text(state.t("overflow.empty"))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .padding(.leading, 2)
                    .frame(minHeight: 30)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 3) {
                            ForEach(items) { item in
                                OverflowIconTile(
                                    item: item,
                                    onClick: { isRightClick, view, localX in
                                        onClickItem(item, isRightClick, view, localX)
                                    }
                                )
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: min(590, items.reduce(CGFloat(1)) { $0 + min(max($1.snapshot.bounds.width, 28), 64) + 3 }),
                           height: 30)
                    .animation(reduceMotion ? nil : SaumMotion.snappy, value: items.map(\.id))
                }

                Rectangle()
                    .fill(hairlineColor)
                    .frame(width: hairline, height: 15)
                    .accessibilityHidden(true)

                HStack(spacing: 2) {
                    toolbarIconButton(
                        symbol: "arrow.left.to.line",
                        help: state.t("overflow.action.yield_native"),
                        action: onYieldNativeBar
                    )
                    Button {
                        if !reduceMotion {
                            withAnimation(.spring(duration: 0.28, bounce: 0.16)) {
                                refreshSpinCount += 1
                            }
                        }
                        onRefresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.readableSecondary)
                            .rotationEffect(.degrees(reduceMotion ? 0 : Double(refreshSpinCount) * 360))
                            .frame(width: 26, height: 26)
                            .interactiveRow(cornerRadius: 13)
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.90))
                    .help(state.t("overflow.action.refresh"))
                    .accessibilityLabel(state.t("overflow.action.refresh"))
                    toolbarIconButton(
                        symbol: isSettingsPreview ? "chevron.backward" : "gearshape",
                        help: state.t(isSettingsPreview ? "overflow.action.back_to_settings" : "overflow.action.settings"),
                        action: onOpenSettings
                    )
                }

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.primary)
                        .frame(width: 20, height: 20)
                        .background(.quaternary, in: Circle())
                        .frame(width: 28, height: 28)
                        .interactiveRow(cornerRadius: 14)
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                .help(state.t("overflow.action.close"))
                .accessibilityLabel(state.t("overflow.action.close"))
                .accessibilityIdentifier("SaumOverflowClose")
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("overflowShelf")) } action: { frame in
                    onCloseButtonFrameChange(frame)
                }
            }

            if let forwardingFeedback {
                Rectangle()
                    .fill(hairlineColor)
                    .frame(height: hairline)
                    .accessibilityHidden(true)

                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(SaumPalette.warning)
                        .accessibilityHidden(true)
                    Text(forwardingFeedback)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(state.t("overflow.action.yield_native"), action: onYieldNativeBar)
                        .compactPillButton(.neutral)
                        .fixedSize()
                }
                .font(.subheadline)
                .transition(reduceMotion ? .opacity : .appleReveal)
            }

            if !hasScreenRecording || !hasAccessibility {
                Rectangle()
                    .fill(hairlineColor)
                    .frame(height: hairline)
                    .accessibilityHidden(true)

                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .font(.subheadline)
                        .foregroundStyle(SaumPalette.warning)
                    Text(permissionHintText)
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if !hasScreenRecording {
                        Button(state.t("overflow.perm.grant_screen")) {
                            onRequestScreenRecording()
                        }
                        .compactPillButton(.neutral)
                    }
                    if !hasAccessibility {
                        Button(state.t("overflow.perm.grant_ax")) {
                            onRequestAccessibility()
                        }
                        .compactPillButton(.neutral)
                    }
                }
                .padding(.top, 1)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, isSlimCapsule ? 6 : 10)
        .padding(.vertical, isSlimCapsule ? 5 : 8)
        .background {
            let shape = RoundedRectangle(cornerRadius: isSlimCapsule ? 20 : 16, style: .continuous)
            if reduceTransparency {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                Color.clear.liquidGlassSurface(in: shape)
            }
            if contrast == .increased {
                shape.strokeBorder(.secondary, lineWidth: 1)
            }
        }
        .padding(MenuBarOverflowController.shelfSurfaceInset)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: forwardingFeedback != nil)
        .coordinateSpace(name: "overflowShelf")
    }

    var permissionHintText: String {
        if !hasScreenRecording && !hasAccessibility {
            return state.t("overflow.perm.hint_both")
        }
        if !hasScreenRecording {
            return state.t("overflow.perm.hint_screen")
        }
        return state.t("overflow.perm.hint_ax")
    }

    func toolbarIconButton(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.readableSecondary)
                .frame(width: 26, height: 26)
                .interactiveRow(cornerRadius: 13)
        }
        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.90))
        .help(help)
        .accessibilityLabel(help)
    }
}

struct OverflowIconTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressed = false
    let item: CapturedOverflowItem
    let onClick: (Bool, NSView, CGFloat) -> Void

    var body: some View {
        let tileWidth = min(max(item.snapshot.bounds.width, 28), 64)
        ZStack {
            if let img = item.image {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: tileWidth - 2, maxHeight: 22)
            } else if let appIcon = item.fallbackAppIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 19, height: 19)
                    .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            } else if let symbol = item.fallbackSymbolName {
                Image(systemName: symbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.86))
            } else {
                Image(systemName: "app.dashed")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.readableSecondary)
            }
        }
        .accessibilityHidden(true)
        .frame(width: tileWidth, height: 28)
        .interactiveRow(cornerRadius: 12)
        .scaleEffect(isPressed && !reduceMotion ? 0.92 : 1.0)
        .opacity(isPressed && !reduceMotion ? 0.82 : 1.0)
        .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: isPressed)
        .overlay(
            OverflowClickCatcher(
                title: item.displayTitle,
                onPressChanged: { pressed in
                    if isPressed != pressed { isPressed = pressed }
                },
                onClick: onClick
            )
        )
        .help(item.displayTitle)
    }
}

struct OverflowClickCatcher: NSViewRepresentable {
    let title: String
    let onPressChanged: (Bool) -> Void
    let onClick: (Bool, NSView, CGFloat) -> Void

    func makeNSView(context: Context) -> OverflowClickCatcherNSView {
        let view = OverflowClickCatcherNSView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: OverflowClickCatcherNSView, context: Context) {
        nsView.setAccessibilityLabel(title)
        nsView.onPressChanged = onPressChanged
        nsView.onClick = onClick
    }
}

@MainActor
final class OverflowClickCatcherNSView: NSView {
    var onPressChanged: ((Bool) -> Void)?
    var onClick: ((Bool, NSView, CGFloat) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49: onClick?(event.modifierFlags.contains(.control), self, bounds.midX)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            onClick(false, self, self.bounds.midX)
        }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        onPressChanged?(true)
    }

    override func rightMouseDown(with event: NSEvent) {
        onPressChanged?(true)
    }

    override func mouseUp(with event: NSEvent) {
        onPressChanged?(false)
        finishClick(event, isRightClick: event.modifierFlags.contains(.control))
    }

    override func rightMouseUp(with event: NSEvent) {
        onPressChanged?(false)
        finishClick(event, isRightClick: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            onPressChanged?(false)
        }
    }

    func finishClick(_ event: NSEvent, isRightClick: Bool) {
        // Start menu tracking or live reveal after the click has completed.
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        onClick?(isRightClick, self, point.x)
    }
}

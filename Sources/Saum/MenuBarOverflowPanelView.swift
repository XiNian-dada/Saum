import AppKit
import SwiftUI
import SaumCore

// MARK: - Liquid Glass Floating Overflow Bar UI

/// Architecture: Composes the overflow shelf panel and its AppKit click-catcher boundary.
/// Performance: Shelf tiles remain value-driven. Input capture stays in a non-hosting AppKit view.
/// Troubleshooting: Check panel bounds, hit testing, and activation callbacks when clicks miss a tile.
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
    var maximumPanelWidth: CGFloat = 760

    var body: some View {
        let isSlimCapsule = hasScreenRecording && hasAccessibility && forwardingFeedback == nil
        let hairline = 1.0 / max(1, displayScale)
        let hairlineColor = Color.primary.opacity(contrast == .increased ? 0.26 : 0.12)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if items.isEmpty {
                    HStack(spacing: isLoading ? 6 : 5) {
                        if isLoading && !reduceMotion {
                            ProgressView().controlSize(.small)
                                .accessibilityHidden(true)
                        } else {
                            Image(systemName: "menubar.rectangle")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        Text(state.t(isLoading ? "overflow.loading" : "overflow.empty"))
                            .readableSecondaryText(font: .callout)
                    }
                    .padding(.leading, 2)
                    .frame(minHeight: 30)
                } else {
                    // Reserve the toolbar and both insets even when a narrow display caps the window.
                    let stripLimit = max(0, maximumPanelWidth - 170)
                    let itemsWidth = items.reduce(CGFloat(1)) { $0 + min(max($1.snapshot.bounds.width, 28), 64) + 3 }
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
                    .frame(width: min(stripLimit, itemsWidth), height: 30)
                    .animation(reduceMotion ? nil : SaumMotion.snappy, value: items.map(\.id))
                }

                if !isSlimCapsule {
                    Spacer(minLength: 0)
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
                    toolbarIconButton(
                        symbol: "arrow.clockwise", help: state.t("overflow.action.refresh"),
                        rotation: reduceMotion ? 0 : Double(refreshSpinCount) * 360
                    ) {
                        if !reduceMotion {
                            withAnimation(SaumMotion.smooth) {
                                refreshSpinCount += 1
                            }
                        }
                        onRefresh()
                    }
                    toolbarIconButton(
                        symbol: isSettingsPreview ? "chevron.backward" : "gearshape",
                        help: state.t(isSettingsPreview ? "overflow.action.back_to_settings" : "overflow.action.settings"),
                        action: onOpenSettings
                    )
                }

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .readableSecondaryText(font: .subheadline.weight(.medium))
                        .frame(width: 26, height: 26)
                        .interactiveRow(cornerRadius: SaumRadius.subcard)
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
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
                        .accessibilityHidden(true)
                    Text(permissionHintText)
                        .readableSecondaryText()
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if maximumPanelWidth < 560 {
                        VStack(alignment: .trailing, spacing: 6) { permissionButtons }
                    } else {
                        HStack(spacing: 8) { permissionButtons }
                    }
                }
                .padding(.top, 1)
            }
        }
        .padding(.leading, isSlimCapsule ? 8 : 10)
        .padding(.trailing, 10)
        .padding(.vertical, isSlimCapsule ? 5 : 8)
        .background {
            let shape = RoundedRectangle(cornerRadius: SaumRadius.panel, style: .continuous)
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
        .frame(maxWidth: isSlimCapsule ? nil : maximumPanelWidth, alignment: .leading)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: forwardingFeedback != nil)
        .coordinateSpace(name: "overflowShelf")
    }

    @ViewBuilder
    private var permissionButtons: some View {
        if !hasScreenRecording {
            Button(state.t("overflow.perm.grant_screen"), action: onRequestScreenRecording)
                .compactPillButton(.neutral)
                .fixedSize()
        }
        if !hasAccessibility {
            Button(state.t("overflow.perm.grant_ax"), action: onRequestAccessibility)
                .compactPillButton(.neutral)
                .fixedSize()
        }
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
        toolbarIconButton(symbol: symbol, help: help, rotation: 0, action: action)
    }

    private func toolbarIconButton(symbol: String, help: String, rotation: Double, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .readableSecondaryText(font: .subheadline.weight(.medium))
                .rotationEffect(.degrees(rotation))
                .frame(width: 26, height: 26)
                .interactiveRow(cornerRadius: SaumRadius.subcard)
        }
        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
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
                    .clipShape(RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous))
            } else {
                Image(systemName: item.fallbackSymbolName ?? "app.dashed")
                    .font(.body.weight(.medium))
                    .foregroundStyle(item.fallbackSymbolName == nil ? Color.readableSecondary : Color.primary.opacity(0.86))
            }
        }
        .accessibilityHidden(true)
        .frame(width: tileWidth, height: 28)
        .interactiveRow(cornerRadius: SaumRadius.subcard)
        .scaleEffect(isPressed && !reduceMotion ? 0.94 : 1.0)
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
        view.focusRingType = .exterior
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

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: SaumRadius.subcard, yRadius: SaumRadius.subcard).fill()
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        _ = scrollToVisible(bounds)
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49, 76:
            guard !event.isARepeat else { return }
            onClick?(event.modifierFlags.contains(.control), self, bounds.midX)
        case 48 where event.modifierFlags.intersection([.control, .option, .command]).isEmpty:
            if event.modifierFlags.contains(.shift) {
                window?.selectPreviousKeyView(self)
            } else {
                window?.selectNextKeyView(self)
            }
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard onClick != nil, window?.isVisible == true else { return false }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible == true else { return }
            self.onClick?(false, self, self.bounds.midX)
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

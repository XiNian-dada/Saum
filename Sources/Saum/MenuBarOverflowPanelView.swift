import AppKit
import Observation
import SwiftUI
import SaumCore

// MARK: - Liquid Glass Floating Overflow Bar UI

/// Lives with the panel across snapshot updates, including NSMenu's nested tracking loop.
@MainActor
@Observable
final class OverflowShelfInteraction {
    var usesKeyboardFocus = false
    var activeItemID: UInt32?
}

private extension NSEvent {
    var isShelfTab: Bool {
        type == .keyDown && keyCode == 48 && modifierFlags.intersection([.control, .option, .command]).isEmpty
    }
}

/// Architecture: Composes the overflow shelf panel and its AppKit click-catcher boundary.
/// Performance: Shelf tiles remain value-driven. Input capture stays in a non-hosting AppKit view.
/// Troubleshooting: Check panel bounds, hit testing, and activation callbacks when clicks miss a tile.
final class OverflowKeyboardPanel: NSPanel {
    let interaction = OverflowShelfInteraction()
    private var needsInitialTileFocus = false
    private weak var menuPress: OverflowClickCatcherNSView?
    weak var pressedTile: OverflowClickCatcherNSView?
    var onActivity: (() -> Void)?

    func clearKeyboardFocus() {
        needsInitialTileFocus = false
        if interaction.usesKeyboardFocus { interaction.usesKeyboardFocus = false }
        (firstResponder as? OverflowClickCatcherNSView)?.setKeyboardFocused(false)
    }

    func resetInteraction() {
        clearKeyboardFocus()
        menuPress = nil
        pressedTile?.cancelPress()
        interaction.activeItemID = nil
    }

    override func orderOut(_ sender: Any?) {
        resetInteraction()
        super.orderOut(sender)
    }

    override func resignKey() {
        clearKeyboardFocus()
        menuPress = nil
        pressedTile?.cancelPress()
        super.resignKey()
    }

    func prepareForPresentation(takingKeyboardFocus: Bool) {
        resetInteraction()
        needsInitialTileFocus = takingKeyboardFocus
        interaction.usesKeyboardFocus = takingKeyboardFocus
        // A reversed dismissal can reuse the previous key view.
        makeFirstResponder(nil)
    }

    func registerLeadingTile(_ tile: OverflowClickCatcherNSView) {
        guard needsInitialTileFocus else { return }
        // A cold scan may attach its first tile after the shortcut has already made us key.
        DispatchQueue.main.async { [weak self, weak tile] in
            guard let self, self.needsInitialTileFocus, self.isKeyWindow, self.isVisible, !self.ignoresMouseEvents,
                  let tile, tile.window === self, tile.isLeadingTile else { return }
            if self.makeFirstResponder(tile), self.firstResponder === tile {
                self.needsInitialTileFocus = false
                tile.setKeyboardFocused(true)
            }
        }
    }

    // NSMenu can consume the press that ended tracking. Only arm the actual window-local
    // hit. A matching release inside that same visible tile is still required.
    func rememberMenuPress(_ event: NSEvent, excluding itemID: UInt32) {
        guard event.window === self, event.type == .leftMouseDown || event.type == .rightMouseDown,
              let contentView else { return }
        let point = contentView.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let tile = contentView.hitTest(point) as? OverflowClickCatcherNSView,
              tile.itemID != itemID, tile.window === self else { return }
        // The menu may also swallow the release. Don't latch a pressed appearance in that case.
        tile.beginPress(event, showFeedback: false)
        menuPress = tile
    }

    override func mouseEntered(with event: NSEvent) { onActivity?() }
    override func mouseExited(with event: NSEvent) { onActivity?() }
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            needsInitialTileFocus = false
            if event.isShelfTab { interaction.usesKeyboardFocus = true }
            menuPress = nil
            pressedTile?.cancelPress()
            onActivity?()
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp, .scrollWheel:
            clearKeyboardFocus()
            onActivity?()
            if event.type == .leftMouseUp || event.type == .rightMouseUp {
                if let tile = menuPress, tile === pressedTile {
                    menuPress = nil
                    tile.finishClick(event)
                    return
                }
            } else {
                menuPress = nil
                pressedTile?.cancelPress()
            }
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

private struct OverflowKeyboardHighlight: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
        let shape = outline.inset(by: 1)
        shape.strokeBorder(Color.accentColor, lineWidth: 1.5)
            .background(shape.fill(Color.accentColor.opacity(0.08)))
            .overlay {
                if contrast == .increased {
                    outline.strokeBorder(Color.primary.opacity(0.64), lineWidth: 1)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct OverflowShelfPanelView: View {
    private enum Tool: Hashable { case yieldSpace, refresh, settings, close }

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale
    @State private var refreshSpinCount = 0
    @FocusState private var focusedTool: Tool?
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
    var interaction = OverflowShelfInteraction()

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
                    OverflowIconStrip(items: items, stripLimit: max(0, maximumPanelWidth - 170),
                                      interaction: interaction, onClickItem: onClickItem)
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
                        .yieldSpace, symbol: "arrow.left.to.line",
                        help: state.t("overflow.action.yield_native"),
                        action: onYieldNativeBar
                    )
                    toolbarIconButton(
                        .refresh, symbol: "arrow.clockwise", help: state.t("overflow.action.refresh"),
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
                        .settings, symbol: isSettingsPreview ? "chevron.backward" : "gearshape",
                        help: state.t(isSettingsPreview ? "overflow.action.back_to_settings" : "overflow.action.settings"),
                        action: onOpenSettings
                    )
                }

                toolbarIconButton(.close, symbol: "xmark", help: state.t("overflow.action.close"), action: onClose)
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
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(colorScheme == .dark ? 0.24 : 0.42), .white.opacity(0.05), .clear],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: hairline
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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

    private func toolbarIconButton(_ tool: Tool, symbol: String, help: String, rotation: Double = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .readableSecondaryText(font: .subheadline.weight(.medium))
                .rotationEffect(.degrees(rotation))
                .frame(width: 26, height: 26)
                .interactiveRow(cornerRadius: SaumRadius.subcard)
        }
        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.96))
        .focused($focusedTool, equals: tool)
        .focusEffectDisabled()
        .overlay {
            if focusedTool == tool && interaction.usesKeyboardFocus {
                OverflowKeyboardHighlight()
            }
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

private extension CapturedOverflowItem {
    var shelfTileWidth: CGFloat { min(max(snapshot.bounds.width, 28), 64) }
}

private struct OverflowIconStrip: View {
    static let fadeWidth: CGFloat = 10
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clippedEdges: Edge.Set = []
    let items: [CapturedOverflowItem]
    let stripLimit: CGFloat
    let interaction: OverflowShelfInteraction
    let onClickItem: (CapturedOverflowItem, Bool, NSView, CGFloat) -> Void

    var body: some View {
        let itemsWidth = items.reduce(CGFloat(1)) { $0 + $1.shelfTileWidth + 3 }
        let width = min(stripLimit, itemsWidth)
        let overflows = itemsWidth > stripLimit
        let scroll = ScrollView(.horizontal) {
            HStack(spacing: 3) {
                ForEach(items) { item in
                    OverflowIconTile(item: item, isLeadingTile: item.id == items.first?.id, interaction: interaction) { isRightClick, view, localX in
                        onClickItem(item, isRightClick, view, localX)
                    }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .padding(.horizontal, 2)
            // Only publish changes at the ends of the strip, never the scrolling offset.
            .onGeometryChange(for: Edge.Set.self) { proxy in
                guard overflows else { return [] }
                let frame = proxy.frame(in: .named("overflowIconStrip"))
                var edges: Edge.Set = []
                if frame.minX < -1 { edges.insert(.leading) }
                if frame.maxX > width + 1 { edges.insert(.trailing) }
                return edges
            } action: { edges in
                if clippedEdges != edges { clippedEdges = edges }
            }
        }
        .scrollIndicators(.hidden)
        .frame(width: width, height: 30)
        .coordinateSpace(name: "overflowIconStrip")
        .animation(reduceMotion ? nil : SaumMotion.snappy, value: items.map(\.id))

        if overflows && !clippedEdges.isEmpty {
            let fade = min(0.25, Self.fadeWidth / max(1, width))
            scroll.mask {
                LinearGradient(stops: [
                    .init(color: clippedEdges.contains(.leading) ? .clear : .white, location: 0),
                    .init(color: .white, location: fade),
                    .init(color: .white, location: 1 - fade),
                    .init(color: clippedEdges.contains(.trailing) ? .clear : .white, location: 1)
                ], startPoint: .leading, endPoint: .trailing)
            }
        } else {
            scroll
        }
    }
}

struct OverflowIconTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isPressed = false
    @State private var isKeyboardFocused = false
    let item: CapturedOverflowItem
    let isLeadingTile: Bool
    let interaction: OverflowShelfInteraction
    let onClick: (Bool, NSView, CGFloat) -> Void

    var body: some View {
        let tileWidth = item.shelfTileWidth
        let isActive = interaction.activeItemID == item.id
        let showsFocus = isKeyboardFocused && interaction.usesKeyboardFocus && !isActive
        let shape = RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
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
        .contentShape(shape)
        .scaleEffect(isPressed && !reduceMotion ? 0.96 : 1.0)
        .opacity(isPressed && !reduceMotion ? 0.82 : 1.0)
        .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: isPressed)
        .background {
            HoverHighlightBackdrop(cornerRadius: SaumRadius.subcard)
                .opacity(isActive || showsFocus ? 0 : 1)
            if isActive {
                shape.fill(Color.primary.opacity(0.14))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            if showsFocus {
                OverflowKeyboardHighlight()
            } else if isActive && contrast == .increased {
                shape.strokeBorder(Color.primary.opacity(0.64), lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(
            OverflowClickCatcher(
                itemID: item.id,
                title: item.displayTitle,
                isLeadingTile: isLeadingTile,
                onKeyboardFocusChanged: { isKeyboardFocused = $0 },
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
    let itemID: UInt32
    let title: String
    let isLeadingTile: Bool
    let onKeyboardFocusChanged: (Bool) -> Void
    let onPressChanged: (Bool) -> Void
    let onClick: (Bool, NSView, CGFloat) -> Void

    func makeNSView(context: Context) -> OverflowClickCatcherNSView {
        let view = OverflowClickCatcherNSView()
        view.focusRingType = .none
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: OverflowClickCatcherNSView, context: Context) {
        nsView.itemID = itemID
        nsView.setAccessibilityLabel(title)
        nsView.onKeyboardFocusChanged = onKeyboardFocusChanged
        nsView.onPressChanged = onPressChanged
        nsView.onClick = onClick
        nsView.isLeadingTile = isLeadingTile
        if isLeadingTile { (nsView.window as? OverflowKeyboardPanel)?.registerLeadingTile(nsView) }
    }
}

@MainActor
final class OverflowClickCatcherNSView: NSView {
    var itemID: UInt32 = 0
    var isLeadingTile = false
    private var isKeyboardFocused = false
    private var press: (id: UInt32, button: Int, timestamp: TimeInterval)?
    var onKeyboardFocusChanged: ((Bool) -> Void)?
    var onPressChanged: ((Bool) -> Void)?
    var onClick: ((Bool, NSView, CGFloat) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setKeyboardFocused(_ focused: Bool) {
        guard isKeyboardFocused != focused else { return }
        isKeyboardFocused = focused
        if focused {
            (window as? OverflowKeyboardPanel)?.interaction.usesKeyboardFocus = true
            _ = scrollToVisible(bounds.insetBy(dx: -OverflowIconStrip.fadeWidth, dy: 0))
        }
        onKeyboardFocusChanged?(focused)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        let event = NSApp.currentEvent
        switch event?.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp, .scrollWheel:
            setKeyboardFocused(false)
        default:
            let tab = event?.isShelfTab == true
            let traversal = window.map { $0.keyViewSelectionDirection != .directSelection } ?? false
            let keyboard = (window as? OverflowKeyboardPanel)?.interaction.usesKeyboardFocus == true
            setKeyboardFocused(window?.isKeyWindow == true && window?.ignoresMouseEvents == false && (tab || traversal || keyboard))
        }
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        setKeyboardFocused(false)
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49, 76:
            guard !event.isARepeat else { return }
            setKeyboardFocused(true)
            onClick?(event.modifierFlags.contains(.control), self, bounds.midX)
        case 48 where event.isShelfTab:
            if event.modifierFlags.contains(.shift) {
                window?.selectPreviousKeyView(self)
            } else {
                window?.selectNextKeyView(self)
            }
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard onClick != nil, let window, window.isVisible, !window.ignoresMouseEvents else { return false }
        let requestedID = itemID
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window, window.isVisible,
                  !window.ignoresMouseEvents, self.itemID == requestedID else { return }
            self.onClick?(false, self, self.bounds.midX)
        }
        return true
    }

    override func mouseDown(with event: NSEvent) { beginPress(event) }
    override func rightMouseDown(with event: NSEvent) { beginPress(event) }
    override func mouseUp(with event: NSEvent) { finishClick(event) }
    override func rightMouseUp(with event: NSEvent) { finishClick(event) }

    func beginPress(_ event: NSEvent, showFeedback: Bool = true) {
        guard let window, window === event.window, !window.ignoresMouseEvents,
              visibleRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        let panel = window as? OverflowKeyboardPanel
        panel?.pressedTile?.cancelPress()
        panel?.pressedTile = self
        press = (itemID, event.buttonNumber, event.timestamp)
        setKeyboardFocused(false)
        if showFeedback { onPressChanged?(true) }
    }

    func cancelPress() {
        guard press != nil else { return }
        press = nil
        if let panel = window as? OverflowKeyboardPanel, panel.pressedTile === self { panel.pressedTile = nil }
        onPressChanged?(false)
    }

    func finishClick(_ event: NSEvent) {
        let down = press
        cancelPress()
        setKeyboardFocused(false)
        guard let down, down.id == itemID, down.button == event.buttonNumber, down.timestamp <= event.timestamp,
              let window, window === event.window, window.isVisible, !window.ignoresMouseEvents else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point) else { return }
        onClick?(event.type == .rightMouseUp || event.modifierFlags.contains(.control), self, point.x)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            setKeyboardFocused(false)
            cancelPress()
        } else if isLeadingTile {
            (window as? OverflowKeyboardPanel)?.registerLeadingTile(self)
        }
    }
}

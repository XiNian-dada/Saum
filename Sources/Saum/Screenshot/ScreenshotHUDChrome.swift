import AppKit
import SaumCore

/// Unified floating HUD surface backed by macOS 26 Liquid Glass with an AppKit material fallback.
/// Architecture: callers mount subviews into `contentContainer` so glass/material z-ordering stays valid.
/// Troubleshooting: never add subviews directly onto `NSGlassEffectView`, and keep `isCapsule` synced in `layout()`.
@MainActor
final class ScreenshotHUDSurfaceView: NSView {
    let contentContainer = NSView()
    private let isCapsule: Bool
    private var hasContrastBorder: Bool
    private let requestedCornerRadius: CGFloat
    private let blendingMode: NSVisualEffectView.BlendingMode
    private let borderOpacity: CGFloat
    private weak var glassBackingView: NSView?
    private weak var fallbackVisualEffectView: NSVisualEffectView?
    var surfaceBackingView: NSView? { glassBackingView?.isHidden == false ? glassBackingView : fallbackVisualEffectView }
    init(
        frame: NSRect = .zero,
        cornerRadius: CGFloat = SaumRadius.card,
        isCapsule: Bool = false,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        borderOpacity: CGFloat = 0.16
    ) {
        self.isCapsule = isCapsule
        self.requestedCornerRadius = cornerRadius
        self.blendingMode = blendingMode
        self.borderOpacity = borderOpacity
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        self.hasContrastBorder = increaseContrast
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        let initialRadius = currentCornerRadius
        let visualEffect = NSVisualEffectView(frame: bounds)
        visualEffect.translatesAutoresizingMaskIntoConstraints = false
        ScreenshotHUDChrome.styleHUDSurface(
            visualEffect,
            cornerRadius: initialRadius,
            blendingMode: blendingMode,
            borderOpacity: borderOpacity,
            masksToBounds: true
        )
        addSubview(visualEffect)
        ScreenshotHUDChrome.pinToEdges(visualEffect, of: self)
        fallbackVisualEffectView = visualEffect
        addSubview(contentContainer)
        ScreenshotHUDChrome.pinToEdges(contentContainer, of: self)
        refreshSurfaceForAccessibilityOptions()
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        preconditionFailure("init(coder:) has not been implemented")
    }
    isolated deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(
            self,
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NSWorkspace.shared.notificationCenter
        let name = NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        center.removeObserver(self, name: name, object: nil)
        if window != nil {
            center.addObserver(self, selector: #selector(displayOptionsChanged(_:)), name: name, object: nil)
        }
        refreshSurfaceForAccessibilityOptions()
    }
    @objc private func displayOptionsChanged(_ notification: Notification) {
        refreshSurfaceForAccessibilityOptions()
    }
    override func layout() {
        super.layout()
        guard isCapsule, bounds.height > 0 else { return }
        let radius = currentCornerRadius
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = glassBackingView as? NSGlassEffectView {
            if glass.cornerRadius != radius {
                glass.cornerRadius = radius
            }
        }
        #endif
        if let fallbackLayer = fallbackVisualEffectView?.layer, fallbackLayer.cornerRadius != radius {
            fallbackLayer.cornerRadius = radius
        }
        if hasContrastBorder, let layer, layer.cornerRadius != radius {
            layer.cornerRadius = radius
        }
    }
    private var currentCornerRadius: CGFloat { isCapsule && (frame.height > 0 || bounds.height > 0) ? max(frame.height, bounds.height) * 0.5 : requestedCornerRadius }
    private func refreshSurfaceForAccessibilityOptions() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        hasContrastBorder = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let radius = currentCornerRadius
        #if compiler(>=6.2)
        refreshGlassBackingView(reduceTransparency: reduceTransparency, cornerRadius: radius)
        #endif
        if let fallback = fallbackVisualEffectView {
            ScreenshotHUDChrome.styleHUDSurface(
                fallback,
                cornerRadius: radius,
                blendingMode: blendingMode,
                borderOpacity: borderOpacity,
                masksToBounds: true
            )
            #if compiler(>=6.2)
            fallback.isHidden = glassBackingView != nil && !reduceTransparency
            #endif
        }
        if hasContrastBorder {
            ScreenshotHUDChrome.styleLayer(
                self,
                cornerRadius: radius,
                borderColor: .white.withAlphaComponent(0.36),
                borderWidth: SaumStroke.increased
            )
        } else {
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }
    }
    #if compiler(>=6.2)
    private func refreshGlassBackingView(reduceTransparency: Bool, cornerRadius: CGFloat) {
        guard #available(macOS 26.0, *) else { return }
        if reduceTransparency {
            glassBackingView?.removeFromSuperview()
            glassBackingView = nil
            return
        }
        let glass: NSGlassEffectView
        if let existing = glassBackingView as? NSGlassEffectView {
            glass = existing
        } else {
            glass = NSGlassEffectView(frame: bounds)
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.style = .regular
            glass.tintColor = NSColor(calibratedWhite: 0.08, alpha: 0.72)
            glass.appearance = NSAppearance(named: .darkAqua)
            addSubview(glass, positioned: .below, relativeTo: contentContainer)
            ScreenshotHUDChrome.pinToEdges(glass, of: self)
            glassBackingView = glass
        }
        glass.cornerRadius = cornerRadius
        glass.isHidden = false
    }
    #endif
}

/// Architecture: centralizes shared AppKit chrome while callers retain ownership of content and lifecycle.
/// Troubleshooting: inspect configured window flags before changing stacking, focus, or click-through behavior.
@MainActor
enum ScreenshotHUDChrome {
    static func makeDarkHUDContainer(
        cornerRadius: CGFloat = SaumRadius.card,
        isCapsule: Bool = false,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        borderOpacity: CGFloat = 0.16
    ) -> ScreenshotHUDSurfaceView {
        ScreenshotHUDSurfaceView(
            cornerRadius: cornerRadius,
            isCapsule: isCapsule,
            blendingMode: blendingMode,
            borderOpacity: borderOpacity
        )
    }

    static func makeCapsuleHUDContainer(
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        borderOpacity: CGFloat = 0.16
    ) -> ScreenshotHUDSurfaceView {
        makeDarkHUDContainer(
            cornerRadius: SaumRadius.panel,
            isCapsule: true,
            blendingMode: blendingMode,
            borderOpacity: borderOpacity
        )
    }

    static func styleHUDSurface(
        _ view: NSVisualEffectView,
        cornerRadius: CGFloat,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        borderOpacity: CGFloat = 0.16,
        masksToBounds: Bool = false
    ) {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let borderAlpha: CGFloat = increaseContrast ? 0.36 : borderOpacity
        view.material = .hudWindow
        view.blendingMode = blendingMode
        view.state = reduceTransparency ? .inactive : .active
        view.appearance = NSAppearance(named: .darkAqua)
        styleLayer(
            view,
            cornerRadius: cornerRadius,
            backgroundColor: NSColor(calibratedWhite: 0.10, alpha: reduceTransparency ? 1 : 0.76),
            borderColor: .white.withAlphaComponent(borderAlpha),
            borderWidth: increaseContrast ? SaumStroke.increased : SaumStroke.hairline,
            masksToBounds: masksToBounds
        )
    }

    static func makeFloatingPanel(
        size: NSSize, anchorRect: NSRect, movableByWindowBackground: Bool = false
    ) -> NSPanel {
        let origin = makePanelOrigin(size: size, anchorRect: anchorRect)
        let panel = CaptureHUDPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        configureWindow(
            panel,
            level: .statusBar,
            collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .transient],
            hasShadow: true,
            movableByWindowBackground: movableByWindowBackground
        )
        panel.hidesOnDeactivate = false
        // Keep transient HUDs from taking the key window while callers that need focus opt in explicitly.
        return panel
    }

    static func configureWindow(
        _ window: NSWindow,
        level: NSWindow.Level,
        collectionBehavior: NSWindow.CollectionBehavior,
        hasShadow: Bool = true,
        ignoresMouseEvents: Bool = false,
        acceptsMouseMovedEvents: Bool = false,
        movableByWindowBackground: Bool = false
    ) {
        window.level = level
        window.collectionBehavior = collectionBehavior
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = hasShadow
        window.ignoresMouseEvents = ignoresMouseEvents
        window.acceptsMouseMovedEvents = acceptsMouseMovedEvents
        window.isMovableByWindowBackground = movableByWindowBackground
        window.isReleasedWhenClosed = false
    }

    static func makeLabel(
        _ text: String,
        font: NSFont,
        color: NSColor = .white,
        alignment: NSTextAlignment = .left
    ) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.alignment = alignment
        return label
    }

    static func makeSpinner() -> NSProgressIndicator {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        return spinner
    }

    static func styleLayer(
        _ view: NSView,
        cornerRadius: CGFloat,
        backgroundColor: NSColor? = nil,
        borderColor: NSColor? = nil,
        borderWidth: CGFloat = 0,
        masksToBounds: Bool = false
    ) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        styleLayer(
            layer,
            cornerRadius: cornerRadius,
            backgroundColor: backgroundColor,
            borderColor: borderColor,
            borderWidth: borderWidth,
            masksToBounds: masksToBounds
        )
    }

    static func styleLayer(
        _ layer: CALayer,
        cornerRadius: CGFloat,
        backgroundColor: NSColor? = nil,
        borderColor: NSColor? = nil,
        borderWidth: CGFloat = 0,
        masksToBounds: Bool = false
    ) {
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        if let backgroundColor { layer.backgroundColor = backgroundColor.cgColor }
        if let borderColor { layer.borderColor = borderColor.cgColor }
        if borderWidth > 0 { layer.borderWidth = borderWidth }
        layer.masksToBounds = masksToBounds
    }

    static func pinToEdges(
        _ view: NSView,
        of container: NSView,
        insets: NSEdgeInsets = NSEdgeInsets()
    ) {
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: insets.left),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -insets.right),
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: insets.top),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -insets.bottom)
        ])
    }

    static func constrainSize(_ view: NSView, width: CGFloat? = nil, height: CGFloat? = nil) {
        var constraints: [NSLayoutConstraint] = []
        if let width { constraints.append(view.widthAnchor.constraint(equalToConstant: width)) }
        if let height { constraints.append(view.heightAnchor.constraint(equalToConstant: height)) }
        NSLayoutConstraint.activate(constraints)
    }

    static func makeStack(
        orientation: NSUserInterfaceLayoutOrientation = .horizontal,
        alignment: NSLayoutConstraint.Attribute = .centerY,
        spacing: CGFloat = SaumSpace.md,
        edgeInsets: NSEdgeInsets = NSEdgeInsets(
            top: SaumSpace.xxs, left: SaumSpace.xxs, bottom: SaumSpace.xxs, right: SaumSpace.xxs
        )
    ) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = orientation
        stack.alignment = alignment
        stack.spacing = spacing
        stack.edgeInsets = edgeInsets
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    static func presentFloatingPanel(
        containing contentView: NSView,
        anchorRect: NSRect,
        movableByWindowBackground: Bool = false,
        onEscape: (() -> Void)? = nil
    ) -> NSPanel {
        contentView.layoutSubtreeIfNeeded()
        let panel = makeFloatingPanel(
            size: contentView.fittingSize,
            anchorRect: anchorRect,
            movableByWindowBackground: movableByWindowBackground
        )
        (panel as? CaptureHUDPanel)?.onEscape = onEscape
        panel.contentView = contentView
        panel.orderFrontRegardless()
        return panel
    }

    static func closePanel(_ panel: NSWindow?) {
        panel?.orderOut(nil)
        panel?.close()
    }

    static func makeToastPanel(
        message: String,
        font: NSFont,
        anchorRect: NSRect,
        movableByWindowBackground: Bool = false
    ) -> NSPanel {
        let container = makeDarkHUDContainer()
        let label = makeLabel(message, font: font)
        label.translatesAutoresizingMaskIntoConstraints = false
        container.contentContainer.addSubview(label)
        pinToEdges(label, of: container.contentContainer, insets: NSEdgeInsets(top: 9, left: 14, bottom: 9, right: 14))
        return presentFloatingPanel(
            containing: container,
            anchorRect: anchorRect,
            movableByWindowBackground: movableByWindowBackground
        )
    }

    static func presentToast(
        message: String,
        font: NSFont,
        anchorRect: NSRect,
        movableByWindowBackground: Bool = false,
        duration: Duration,
        onDismiss: @escaping @MainActor () -> Void
    ) -> (panel: NSPanel, dismissalTask: Task<Void, Never>) {
        let panel = makeToastPanel(
            message: message,
            font: font,
            anchorRect: anchorRect,
            movableByWindowBackground: movableByWindowBackground
        )
        return (panel, makeDismissTask(after: duration, onDismiss: onDismiss))
    }

    static func makeDismissTask(
        after duration: Duration,
        onDismiss: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            onDismiss()
        }
    }

    static func writeToPasteboard(_ data: Data, type: NSPasteboard.PasteboardType) {
        _ = writeDataToPasteboard(data, type: type)
    }

    @discardableResult
    static func writeDataToPasteboard(
        _ data: Data,
        type: NSPasteboard.PasteboardType,
        on pasteboard: NSPasteboard = .general
    ) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setData(data, forType: type)
    }

    static func writeToPasteboard(_ text: String) {
        _ = writeTextToPasteboard(text)
    }

    @discardableResult
    static func writeTextToPasteboard(_ text: String, on pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    @discardableResult
    static func writeToPasteboard(_ objects: [NSPasteboardWriting], on pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects(objects)
    }

    static func writeFileURLToPasteboard(_ url: URL) {
        _ = writeToPasteboard([url as NSURL])
    }

    /// Positions a transient panel in AppKit's bottom-left screen coordinate space.
    static func makePanelOrigin(size: NSSize, anchorRect: NSRect) -> CGPoint {
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorRect) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = min(max(visible.minX + 12, anchorRect.midX - size.width * 0.5), visible.maxX - size.width - 12)
        let belowY = anchorRect.minY - size.height - 14
        let aboveY = anchorRect.maxY + 14
        let y: CGFloat
        if belowY >= visible.minY + 12 {
            y = belowY
        } else if aboveY + size.height <= visible.maxY - 12 {
            y = aboveY
        } else {
            y = visible.minY + 24
        }
        return CGPoint(x: x, y: y)
    }

    static func makeIconButton(
        symbol: String, tooltip: String, target: AnyObject, action: Selector
    ) -> NSButton {
        makeStyledIconButton(
            symbol: symbol,
            tooltip: tooltip,
            target: target,
            action: action,
            size: NSSize(width: 26, height: 24),
            cornerRadius: SaumRadius.control,
            backgroundColor: NSColor.white.withAlphaComponent(0.10),
            pointSize: 12,
            weight: .semibold,
            tint: .white
        )
    }

    static func makeCircularIconButton(
        symbol: String,
        tooltip: String,
        diameter: CGFloat = 28,
        target: AnyObject,
        action: Selector
    ) -> NSButton {
        makeStyledIconButton(
            symbol: symbol,
            tooltip: tooltip,
            target: target,
            action: action,
            size: NSSize(width: diameter, height: diameter),
            cornerRadius: diameter * 0.5,
            backgroundColor: NSColor.white.withAlphaComponent(0.10),
            pointSize: diameter <= 24 ? 11 : 12,
            weight: .semibold,
            tint: .white
        )
    }

    @discardableResult
    static func addCircularIconButton(
        to stack: NSStackView,
        symbol: String,
        titleKey: String,
        language: AppLanguage,
        diameter: CGFloat = 28,
        target: AnyObject,
        action: Selector
    ) -> NSButton {
        let button = makeCircularIconButton(
            symbol: symbol,
            tooltip: L10n.string(titleKey, language: language),
            diameter: diameter,
            target: target,
            action: action
        )
        stack.addArrangedSubview(button)
        return button
    }

    @discardableResult
    static func addIconButton(
        to stack: NSStackView,
        symbol: String,
        tooltip: String,
        target: AnyObject,
        action: Selector
    ) -> NSButton {
        let button = makeIconButton(symbol: symbol, tooltip: tooltip, target: target, action: action)
        stack.addArrangedSubview(button)
        return button
    }

    @discardableResult
    static func addIconButton(
        to stack: NSStackView,
        symbol: String,
        titleKey: String,
        language: AppLanguage,
        target: AnyObject,
        action: Selector
    ) -> NSButton {
        addIconButton(
            to: stack,
            symbol: symbol,
            tooltip: L10n.string(titleKey, language: language),
            target: target,
            action: action
        )
    }

    static func makeToolbarIconButton(symbol: String, tooltip: String) -> NSButton {
        makeStyledIconButton(
            symbol: symbol,
            tooltip: tooltip,
            size: NSSize(width: 26, height: 26),
            cornerRadius: SaumRadius.control,
            pointSize: 13,
            weight: .medium,
            tint: .white.withAlphaComponent(0.84)
        )
    }

    private static func makeStyledIconButton(
        symbol: String,
        tooltip: String,
        target: AnyObject? = nil,
        action: Selector? = nil,
        size: NSSize,
        cornerRadius: CGFloat,
        backgroundColor: NSColor? = nil,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        tint: NSColor
    ) -> NSButton {
        let button = ScreenshotHUDButton(frame: .zero)
        button.isBordered = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.bezelStyle = .regularSquare
        button.setButtonType(.momentaryChange)
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        button.target = target
        button.action = action
        styleLayer(button, cornerRadius: cornerRadius, backgroundColor: backgroundColor)
        button.image = makeSymbolImage(symbol, description: tooltip, pointSize: pointSize, weight: weight)
        button.contentTintColor = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? .white : tint
        button.translatesAutoresizingMaskIntoConstraints = false
        constrainSize(button, width: size.width, height: size.height)
        return button
    }

    static func makePlainSymbolButton(
        symbol: String,
        title: String,
        target: AnyObject,
        action: Selector,
        size: CGFloat = 24
    ) -> (button: NSButton, image: NSImage?) {
        let image = makeSymbolImage(symbol, description: title)
        let button = NSButton(image: image ?? NSImage(), target: target, action: action)
        button.isBordered = false
        button.contentTintColor = .white
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.translatesAutoresizingMaskIntoConstraints = false
        constrainSize(button, width: size, height: size)
        return (button, image)
    }

    static func updateIconButton(
        _ button: NSButton?,
        symbol: String,
        tooltip: String,
        tint: NSColor? = nil
    ) {
        guard let button else { return }
        let image = makeSymbolImage(symbol, description: tooltip)
        button.image = image
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        if let tint { button.contentTintColor = tint }
    }

    static func makeStopButton(
        title: String,
        target: AnyObject,
        action: Selector,
        cornerRadius: CGFloat = SaumRadius.control,
        fixedHeight: CGFloat = 24,
        horizontalPadding: CGFloat = 10
    ) -> NSButton {
        makePillButton(
            title: title,
            symbolName: "stop.fill",
            symbolPointSize: 10,
            font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            foregroundColor: .black,
            backgroundColor: .white,
            cornerRadius: cornerRadius,
            horizontalPadding: horizontalPadding,
            fixedHeight: fixedHeight,
            target: target,
            action: action
        )
    }

    static func makeDoneButton(
        title: String,
        target: AnyObject,
        action: Selector,
        cornerRadius: CGFloat = SaumRadius.control,
        fixedHeight: CGFloat = 24,
        horizontalPadding: CGFloat = 10
    ) -> NSButton {
        makePillButton(
            title: title,
            symbolName: "checkmark",
            symbolPointSize: 11,
            symbolWeight: .bold,
            font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            backgroundColor: .controlAccentColor,
            cornerRadius: cornerRadius,
            horizontalPadding: horizontalPadding,
            fixedHeight: fixedHeight,
            target: target,
            action: action
        )
    }

    static func makeTextButton(
        title: String,
        action: Selector,
        representedURL: URL,
        target: AnyObject,
        cornerRadius: CGFloat = SaumRadius.control,
        fixedHeight: CGFloat = 24,
        horizontalPadding: CGFloat = 10
    ) -> NSButton {
        makePillButton(
            title: title,
            font: NSFont.systemFont(ofSize: 12, weight: .medium),
            backgroundColor: NSColor.white.withAlphaComponent(0.14),
            cornerRadius: cornerRadius,
            horizontalPadding: horizontalPadding,
            fixedHeight: fixedHeight,
            target: target,
            action: action,
            representedURL: representedURL
        )
    }

    static func makePillButton(
        title: String,
        symbolName: String? = nil,
        symbolPointSize: CGFloat = 12,
        symbolWeight: NSFont.Weight = .semibold,
        font: NSFont,
        foregroundColor: NSColor = .white,
        backgroundColor: NSColor,
        cornerRadius: CGFloat = SaumRadius.control,
        horizontalPadding: CGFloat = 10,
        fixedHeight: CGFloat = 24,
        target: AnyObject,
        action: Selector,
        representedURL: URL? = nil
    ) -> NSButton {
        let button = ScreenshotPillButton(
            title: title,
            symbolName: symbolName,
            symbolPointSize: symbolPointSize,
            symbolWeight: symbolWeight,
            font: font,
            foregroundColor: foregroundColor,
            backgroundColor: backgroundColor,
            cornerRadius: cornerRadius,
            horizontalPadding: horizontalPadding,
            fixedHeight: fixedHeight,
            iconTitleSpacing: 5
        )
        button.target = target
        button.action = action
        if let representedURL { button.cell?.representedObject = representedURL }
        return button
    }

    private static func makeSymbolImage(
        _ symbol: String, description: String, pointSize: CGFloat = 12, weight: NSFont.Weight = .semibold
    ) -> NSImage? {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight))
        image?.isTemplate = true
        return image
    }
}

/// Only a focused recording panel handles Escape. Never intercept keys in the recorded app.
private final class CaptureHUDPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { onEscape != nil }

    override func cancelOperation(_ sender: Any?) {
        guard let onEscape else { return super.cancelOperation(sender) }
        onEscape()
    }
}

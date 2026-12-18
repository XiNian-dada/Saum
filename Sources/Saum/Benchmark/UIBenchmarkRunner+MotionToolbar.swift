import AppKit
import SaumCore

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionToolbar() async {
        let size = NSSize(width: 1180, height: 440)
        let panel = NSPanel(
            contentRect: NSRect(origin: NSPoint(x: 240, y: 240), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = true
        panel.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1)
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        let fixture = MotionToolbarFixture(frame: NSRect(origin: .zero, size: size))
        fixture.onFailure = { [weak self] message in self?.recordAssertionFailure(message) }
        panel.contentView = fixture
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panel.orderFrontRegardless()
        await motionPause(300)

        var steps: [MotionStep] = []
        for (kind, button) in fixture.toolbar.toolButtons where kind != .select {
            steps.append((420, "tool-\(kind.rawValue)", { button.performClick(nil) }))
        }
        let more: [MotionStep] = [
            (420, "tool-select", { fixture.select(.select) }),
            (420, "tool-arrow-edit", { fixture.select(.arrow) }),
            (420, "color-blue", { fixture.selectColor(.blue) }),
            (420, "stroke-thick", { fixture.selectWidth(.thick) }),
            (420, "annotation-arrow", { fixture.addAnnotation(.arrow) }),
            (420, "tool-rectangle-edit", { fixture.select(.rectangle) }),
            (420, "color-green", { fixture.selectColor(.green) }),
            (420, "annotation-rectangle", { fixture.addAnnotation(.rectangle) }),
            (420, "undo-rectangle", { fixture.toolbar.undoButton.performClick(nil) }),
            (420, "undo-arrow", { fixture.toolbar.undoButton.performClick(nil) }),
            (420, "redo-arrow", { fixture.toolbar.redoButton.performClick(nil) }),
            (420, "redo-rectangle", { fixture.toolbar.redoButton.performClick(nil) }),
            (420, "text-size-controls", { fixture.select(.text) }),
            (420, "text-size-thin", { fixture.selectWidth(.thin) }),
            (420, "compact-layout", {
                fixture.availableWidth = 620
                fixture.refresh()
            }),
            (420, "wide-layout", {
                fixture.availableWidth = 1120
                fixture.refresh()
            }),
            (420, "compact-again", {
                fixture.availableWidth = 620
                fixture.refresh()
            }),
            (85, "reverse-wide", {
                fixture.availableWidth = 1120
                fixture.refresh()
            }),
            (420, "ocr-busy", { fixture.toolbar.ocrButton.performClick(nil) }),
            (750, "ocr-result", { fixture.finishOCR() }),
            (550, "ocr-retry", { fixture.toolbar.ocrButton.performClick(nil) }),
            (650, "ocr-empty", { fixture.finishOCR(empty: true) }),
            (100, "check", { fixture.checkFinalState() })
        ]
        steps.append(contentsOf: more)
        log("MOTION_FIXTURE toolbar synthetic=true component=ScreenshotToolbarView history=ScreenshotAnnotationHistory")
        await recordMotion("toolbar", panel, steps)
    }
}

/// Uses the production toolbar and annotation renderer with an entirely local sample.
@MainActor
private final class MotionToolbarFixture: NSView {
    let toolbar = ScreenshotToolbarView(language: .zhHans, isStowEnabled: true)
    private(set) var history = ScreenshotAnnotationHistory()
    var onFailure: ((String) -> Void)?
    var availableWidth: CGFloat = 1120
    private var tool: ScreenshotToolKind = .select
    private var color: ScreenshotColorPreset = .red
    private var stroke: ScreenshotStrokeWidth = .medium
    private let result = NSTextField(wrappingLabelWithString: "")
    private var mosaicCache = ScreenshotMosaicCache()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        addSubview(toolbar)
        result.frame = NSRect(x: 760, y: 60, width: 340, height: 160)
        result.font = .monospacedSystemFont(ofSize: 17, weight: .medium)
        result.textColor = .white
        result.isSelectable = false
        addSubview(result)
        toolbar.onSelectTool = { [weak self] value in
            self?.tool = value
            self?.refresh()
        }
        toolbar.onSelectColor = { [weak self] value in
            self?.color = value
            self?.refresh()
        }
        toolbar.onSelectStrokeWidth = { [weak self] value in
            self?.stroke = value
            self?.refresh()
        }
        toolbar.onUndo = { [weak self] in
            self?.history.undo()
            self?.refresh()
        }
        toolbar.onRedo = { [weak self] in
            self?.history.redo()
            self?.refresh()
        }
        toolbar.onOCR = { [weak self] in
            self?.toolbar.setOCRBusy(true)
            self?.result.stringValue = L10n.string("screenshot.ocr.recognizing", language: .zhHans)
        }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refresh() {
        let layoutChanged = toolbar.updateState(
            selectedTool: tool, selectedColor: color, selectedWidth: stroke,
            canUndo: history.canUndo, canRedo: history.canRedo, availableWidth: availableWidth
        )
        let size = toolbar.fittingSize
        toolbar.setLayoutFrame(NSRect(x: (bounds.width - size.width) / 2, y: 330, width: size.width, height: size.height), animated: layoutChanged)
        toolbar.layoutSubtreeIfNeeded()
        needsDisplay = true
    }

    func select(_ kind: ScreenshotToolKind) {
        toolbar.toolButtons.first(where: { $0.0 == kind })?.1.performClick(nil)
    }

    func selectColor(_ preset: ScreenshotColorPreset) {
        toolbar.colorButtons.first(where: { $0.0 == preset })?.1.performClick(nil)
    }

    func selectWidth(_ width: ScreenshotStrokeWidth) {
        let key = tool == .text ? "screenshot.text.size" : "screenshot.stroke.title"
        let tooltip = L10n.string(key, language: .zhHans)
        func findMenu(in view: NSView) -> NSPopUpButton? {
            if let menu = view as? NSPopUpButton, menu.toolTip == tooltip { return menu }
            return view.subviews.lazy.compactMap { findMenu(in: $0) }.first
        }
        guard let menu = findMenu(in: toolbar), let index = ScreenshotStrokeWidth.allCases.firstIndex(of: width) else { return }
        menu.selectItem(at: index)
        if let action = menu.action { menu.sendAction(action, to: menu.target) }
    }

    func addAnnotation(_ kind: ScreenshotToolKind) {
        let start = kind == .arrow ? CGPoint(x: 80, y: 180) : CGPoint(x: 350, y: 40)
        let end = kind == .arrow ? CGPoint(x: 310, y: 55) : CGPoint(x: 570, y: 220)
        history.push(ScreenshotAnnotation(kind: kind, color: color, lineWidth: stroke.rawValue, startPoint: start, endPoint: end))
        refresh()
    }

    func finishOCR(empty: Bool = false) {
        toolbar.setOCRBusy(false)
        result.stringValue = empty
            ? L10n.string("screenshot.ocr.empty", language: .zhHans)
            : L10n.string("screenshot.ocr.result", language: .zhHans) + "\nSaum\n42%\n16 GB"
    }

    func checkFinalState() {
        if history.items.count != 2 || !history.canUndo || history.canRedo || !toolbar.ocrButton.isEnabled {
            onFailure?("motion toolbar final history or OCR state mismatch")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.08, alpha: 1).setFill()
        bounds.fill()
        let sample = NSRect(x: 40, y: 40, width: 680, height: 250)
        NSColor(calibratedWhite: 0.15, alpha: 1).setFill()
        NSBezierPath(roundedRect: sample, xRadius: 12, yRadius: 12).fill()
        for (index, height) in [65, 105, 80, 140, 115, 160].enumerated() {
            NSColor.systemTeal.withAlphaComponent(0.65).setFill()
            NSBezierPath(roundedRect: NSRect(x: 100 + index * 90, y: 260 - height, width: 38, height: height),
                         xRadius: 5, yRadius: 5).fill()
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: sample.minX, y: sample.minY)
        context.clip(to: CGRect(origin: .zero, size: sample.size))
        ScreenshotAnnotationRenderer.draw(
            history.items, in: context, baseImage: nil,
            cropPixelRect: CGRect(origin: .zero, size: sample.size), selectionSize: sample.size,
            scale: 1, mosaicCache: &mosaicCache
        )
    }
}

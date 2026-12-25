import AppKit
import SaumCore
import SwiftUI

enum ClipboardPreviewAction {
    case activate(option: Bool, shift: Bool)
    case escape
    case quickLook
    case copyItem
    case deleteItem
    case undoDelete
    case togglePin
    case switchCategory(Int)
    case selectIndex(Int)
}

/// Architecture: bridges progressive UTF-8 text loading into AppKit without replacing the current scroll origin.
/// Lifecycle: detach bounds and accessibility observers and cancel pending chunks when dismantling the representable.
/// Troubleshooting: detach bounds observers when SwiftUI dismantles the representable.
struct ClipboardLazyTextView: View {
    let itemID: UUID
    let text: String
    let isMonospaced: Bool
    let language: AppLanguage
    var onNavigate: ((Int) -> Void)? = nil
    var onAction: ((ClipboardPreviewAction) -> Void)? = nil

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    @State private var loadedBytes = 0
    @State private var totalBytes = 0
    @State private var isComplete = true
    @State private var controller = ClipboardLazyTextController()

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ClipboardTextViewRepresentable(
                itemID: itemID,
                text: text,
                isMonospaced: isMonospaced,
                dynamicTypeSize: dynamicTypeSize,
                legibilityWeight: legibilityWeight,
                onNavigate: onNavigate,
                onAction: onAction,
                controller: controller,
                progress: { loaded, total, complete in
                    loadedBytes = loaded
                    totalBytes = total
                    isComplete = complete
                }
            )
            if !isComplete {
                loadingCapsule
                    .padding(8)
            }
        }
    }

    @ViewBuilder
    private var loadingCapsule: some View {
        let loadedText = ByteCountFormatter.string(fromByteCount: Int64(loadedBytes), countStyle: .file)
        let totalText = ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)
        let capsuleContent = HStack(spacing: 8) {
            Text(L10n.format("clipboard.preview.loaded_progress", language: language, loadedText, totalText))
                .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            Button(L10n.string("clipboard.preview.load_all", language: language)) { controller.loadAllAction?() }
                .buttonStyle(.borderless).font(.footnote.weight(.medium))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)

        if reduceTransparency {
            capsuleContent
                .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.7))
        } else {
            capsuleContent
                .liquidGlassCapsule()
        }
    }
}

@MainActor
private final class ClipboardLazyTextController {
    var loadAllAction: (() -> Void)?
}

private struct ClipboardTextViewRepresentable: NSViewRepresentable {
    let itemID: UUID
    let text: String
    let isMonospaced: Bool
    let dynamicTypeSize: DynamicTypeSize
    let legibilityWeight: LegibilityWeight?
    let onNavigate: ((Int) -> Void)?
    let onAction: ((ClipboardPreviewAction) -> Void)?
    let controller: ClipboardLazyTextController
    let progress: (Int, Int, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.contentView.postsBoundsChangedNotifications = true

        let textView = ClipboardPreviewTextView(usingTextLayoutManager: true)
        precondition(textView.textLayoutManager != nil)
        textView.onNavigate = onNavigate
        textView.onAction = onAction
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.allowsUndo = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.usesFindBar = false
        let initialFont = Self.resolvedFont(
            isMonospaced: isMonospaced,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight
        )
        textView.font = initialFont
        textView.textColor = .labelColor
        textView.typingAttributes = [.font: initialFont, .foregroundColor: NSColor.labelColor]
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.frame = NSRect(origin: .zero, size: scrollView.contentView.bounds.size)
        textView.autoresizingMask = [.width]
        scrollView.documentView = textView

        context.coordinator.attach(scrollView: scrollView, textView: textView, controller: controller)
        updateNSView(scrollView, context: context)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.controller = controller
        controller.loadAllAction = { [weak coordinator] in coordinator?.loadAll() }
        coordinator.progress = progress
        coordinator.isMonospaced = isMonospaced
        coordinator.dynamicTypeSize = dynamicTypeSize
        coordinator.legibilityWeight = legibilityWeight
        if let previewTextView = coordinator.textView as? ClipboardPreviewTextView {
            previewTextView.onNavigate = onNavigate
            previewTextView.onAction = onAction
        }
        let targetFont = Self.resolvedFont(
            isMonospaced: isMonospaced,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight
        )
        coordinator.applyFontIfNeeded(targetFont)
        coordinator.textView?.textColor = .labelColor
        if coordinator.itemID != itemID {
            coordinator.reset(itemID: itemID, text: text)
        } else if coordinator.buffer.fullText != text {
            coordinator.upgradeText(text)
        }
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    static func resolvedFont(
        isMonospaced: Bool,
        dynamicTypeSize: DynamicTypeSize,
        legibilityWeight: LegibilityWeight?
    ) -> NSFont {
        let preferred = NSFont.preferredFont(forTextStyle: .callout, options: [:])
        // Avoid double-scaling: AppKit's preferredFont already reflects the system Accessibility
        // text size slider, so only consult SwiftUI's DynamicTypeSize when preferredFont is at its
        // default 12pt size (for example, an explicit SwiftUI environment override).
        let baseSize: CGFloat = abs(preferred.pointSize - 12) >= 0.01
            ? preferred.pointSize
            : fallbackPointSize(for: dynamicTypeSize)
        let clampedSize = min(max(baseSize, 10), 28)
        let isBold = legibilityWeight == .bold
            || preferred.fontDescriptor.symbolicTraits.contains(.bold)
        let fallbackWeight: NSFont.Weight = isBold ? .bold : .regular
        if isMonospaced {
            let baseDescriptor = preferred.fontDescriptor.withDesign(.monospaced)
                ?? NSFont.monospacedSystemFont(ofSize: clampedSize, weight: fallbackWeight).fontDescriptor
            let descriptor = isBold
                ? baseDescriptor.withSymbolicTraits(baseDescriptor.symbolicTraits.union(.bold))
                : baseDescriptor
            return NSFont(descriptor: descriptor, size: clampedSize)
                ?? .monospacedSystemFont(ofSize: clampedSize, weight: fallbackWeight)
        }
        let descriptor = isBold
            ? preferred.fontDescriptor.withSymbolicTraits(preferred.fontDescriptor.symbolicTraits.union(.bold))
            : preferred.fontDescriptor
        return NSFont(descriptor: descriptor, size: clampedSize)
            ?? .systemFont(ofSize: clampedSize, weight: fallbackWeight)
    }

    private static func fallbackPointSize(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        switch dynamicTypeSize {
        case .xSmall: 10
        case .small: 10.5
        case .medium: 11
        case .large: 12
        case .xLarge: 13
        case .xxLarge: 14
        case .xxxLarge: 16
        case .accessibility1: 18
        case .accessibility2: 20
        case .accessibility3: 22
        case .accessibility4: 25
        case .accessibility5: 28
        @unknown default: 12
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var itemID: UUID?
        var buffer = ClipboardProgressiveTextBuffer(fullText: "")
        var didRequestLoadAll = false
        var isMonospaced = false
        var dynamicTypeSize: DynamicTypeSize = .large
        var legibilityWeight: LegibilityWeight?
        weak var scrollView: NSScrollView?
        weak var textView: NSTextView?
        weak var controller: ClipboardLazyTextController?
        var observer: NSObjectProtocol?
        var accessibilityObserver: NSObjectProtocol?
        var progress: (Int, Int, Bool) -> Void = { _, _, _ in }
        private var appliedFont: NSFont?
        private var lastPublishedProgress: (loaded: Int, total: Int, complete: Bool)?

        func attach(scrollView: NSScrollView, textView: NSTextView, controller: ClipboardLazyTextController) {
            self.scrollView = scrollView
            self.textView = textView
            self.controller = controller
            observer = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.loadWhenNearEnd() }
            }
            accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshAccessibilityFont() }
            }
            controller.loadAllAction = { [weak self] in self?.loadAll() }
        }

        func applyFontIfNeeded(_ newFont: NSFont) {
            if let appliedFont,
               appliedFont.fontName == newFont.fontName,
               abs(appliedFont.pointSize - newFont.pointSize) < 0.01 {
                return
            }
            appliedFont = newFont
            guard let textView else { return }
            let origin = scrollView?.contentView.bounds.origin ?? .zero
            textView.font = newFont
            textView.typingAttributes = [.font: newFont, .foregroundColor: NSColor.labelColor]
            textView.textContainer?.widthTracksTextView = true
            textView.isHorizontallyResizable = false
            if let textStorage = textView.textStorage, textStorage.length > 0 {
                textStorage.beginEditing()
                textStorage.addAttribute(.font, value: newFont, range: NSRange(location: 0, length: textStorage.length))
                textStorage.endEditing()
            }
            restoreScrollOrigin(origin)
        }

        func reset(itemID: UUID, text: String) {
            self.itemID = itemID
            didRequestLoadAll = false
            buffer = ClipboardProgressiveTextBuffer(fullText: text)
            let initial = buffer.loadInitial()
            replaceText(initial)
            restoreScrollOrigin(.zero)
            publishProgress()
        }

        func upgradeText(_ text: String) {
            let origin = scrollView?.contentView.bounds.origin ?? .zero
            let upgraded = buffer.upgrade(to: text, preserveFullLoad: didRequestLoadAll)
            replaceText(upgraded.initial)
            if let remaining = upgraded.remaining, !remaining.isEmpty {
                appendText(remaining)
            }
            restoreScrollOrigin(origin)
            publishProgress()
        }

        func detach() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            if let accessibilityObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
            }
            accessibilityObserver = nil
            controller?.loadAllAction = nil
            controller = nil
            textView = nil
            scrollView = nil
        }

        private func refreshAccessibilityFont() {
            let updated = ClipboardTextViewRepresentable.resolvedFont(
                isMonospaced: isMonospaced,
                dynamicTypeSize: dynamicTypeSize,
                legibilityWeight: legibilityWeight
            )
            applyFontIfNeeded(updated)
        }

        private func loadWhenNearEnd() {
            guard let scrollView, let documentView = scrollView.documentView,
                  !buffer.isComplete,
                  scrollView.contentView.bounds.maxY >= documentView.bounds.height * 0.7,
                  let chunk = buffer.loadNextChunk(), !chunk.isEmpty else { return }
            append(chunk)
        }

        func loadAll() {
            didRequestLoadAll = true
            guard let chunk = buffer.loadAllRemaining(), !chunk.isEmpty else {
                publishProgress()
                return
            }
            append(chunk)
        }

        private var activeFont: NSFont {
            appliedFont ?? textView?.font ?? NSFont.preferredFont(forTextStyle: .callout, options: [:])
        }

        private func replaceText(_ text: String) {
            guard let textView else { return }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: activeFont,
                .foregroundColor: NSColor.labelColor
            ]
            textView.typingAttributes = attributes
            if let textStorage = textView.textStorage {
                textStorage.beginEditing()
                textStorage.setAttributedString(NSAttributedString(string: text, attributes: attributes))
                textStorage.endEditing()
            } else {
                textView.string = text
            }
        }

        private func append(_ chunk: String) {
            let origin = scrollView?.contentView.bounds.origin ?? .zero
            appendText(chunk)
            restoreScrollOrigin(origin)
            publishProgress()
        }

        private func appendText(_ text: String) {
            guard let textView else { return }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: activeFont,
                .foregroundColor: NSColor.labelColor
            ]
            textView.textStorage?.append(NSAttributedString(string: text, attributes: attributes))
        }

        private func restoreScrollOrigin(_ origin: NSPoint) {
            guard let scrollView else { return }
            let clipView = scrollView.contentView
            var proposed = clipView.bounds
            proposed.origin = NSPoint(x: 0, y: max(0, origin.y))
            let constrained = clipView.constrainBoundsRect(proposed)
            clipView.scroll(to: constrained.origin)
            scrollView.reflectScrolledClipView(clipView)
        }

        private func publishProgress() {
            let loaded = buffer.loadedUTF8Bytes
            let total = buffer.totalUTF8Bytes
            let complete = buffer.isComplete
            if let last = lastPublishedProgress,
               last.loaded == loaded,
               last.total == total,
               last.complete == complete {
                return
            }
            lastPublishedProgress = (loaded, total, complete)
            Task { @MainActor [weak self] in
                self?.progress(loaded, total, complete)
            }
        }
    }
}

@MainActor
private final class ClipboardPreviewTextView: NSTextView {
    var onNavigate: ((Int) -> Void)?
    var onAction: ((ClipboardPreviewAction) -> Void)?

    override func keyDown(with event: NSEvent) {
        let cleanModifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        let selection = selectedRange()

        if (event.keyCode == 36 || event.keyCode == 76), cleanModifiers.subtracting([.option, .shift]).isEmpty {
            onAction?(.activate(option: cleanModifiers.contains(.option), shift: cleanModifiers.contains(.shift)))
            return
        }
        if cleanModifiers.isEmpty {
            switch event.keyCode {
            case 126:
                if selection.length > 0 { setSelectedRange(NSRange(location: selection.location, length: 0)) }
                else { onNavigate?(-1) }
                return
            case 125:
                if selection.length > 0 { setSelectedRange(NSRange(location: NSMaxRange(selection), length: 0)) }
                else { onNavigate?(1) }
                return
            case 123, 124:
                let edge = event.keyCode == 123 ? selection.location : NSMaxRange(selection)
                if selection.length > 0 { setSelectedRange(NSRange(location: edge, length: 0)) }
                return
            case 53:
                if selection.length > 0 { setSelectedRange(NSRange(location: 0, length: 0)) }
                else { onAction?(.escape) }
                return
            case 49:
                onAction?(.quickLook)
                return
            default:
                break
            }
        } else if cleanModifiers == .command, handleCommandKey(event, hasSelection: selection.length > 0) {
            return
        }
        super.keyDown(with: event)
    }

    private func handleCommandKey(_ event: NSEvent, hasSelection: Bool) -> Bool {
        guard let onAction else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if key == "c" {
            if hasSelection { copy(nil) } else { onAction(.copyItem) }
            return true
        }
        if key == "a" {
            selectAll(nil)
            return true
        }
        if let digit = key?.first?.wholeNumberValue, (1...9).contains(digit) {
            onAction(.selectIndex(digit - 1))
            return true
        }
        let mapped: ClipboardPreviewAction? = switch (key, event.keyCode) {
        case ("p"?, _): .togglePin
        case ("z"?, _): .undoDelete
        case (_, 51): .deleteItem
        case (_, 123): .switchCategory(-1)
        case (_, 124): .switchCategory(1)
        default: nil
        }
        guard let mapped else { return false }
        onAction(mapped)
        return true
    }
}

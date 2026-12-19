import AppKit
import SaumCore
import SwiftUI

enum ClipboardPreviewAction {
    case activate(option: Bool, shift: Bool)
    case escape
    case quickLook
    case copyItem
    case deleteItem
    case togglePin
    case switchCategory(Int)
    case selectIndex(Int)
}

/// Architecture: bridges progressive UTF-8 text loading into AppKit without replacing the current scroll origin.
/// Lifecycle: detach bounds observers and cancel pending chunks when dismantling the representable.
/// Troubleshooting: detach bounds observers when SwiftUI dismantles the representable.
struct ClipboardLazyTextView: View {
    let itemID: UUID
    let text: String
    let isMonospaced: Bool
    let language: AppLanguage
    var onNavigate: ((Int) -> Void)? = nil
    var onAction: ((ClipboardPreviewAction) -> Void)? = nil

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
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
                let loadedText = ByteCountFormatter.string(fromByteCount: Int64(loadedBytes), countStyle: .file)
                let totalText = ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)
                HStack(spacing: 8) {
                    Text(L10n.format("clipboard.preview.loaded_progress", language: language, loadedText, totalText))
                        .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    Button(L10n.string("clipboard.preview.load_all", language: language)) { controller.loadAllAction?() }
                        .buttonStyle(.borderless).font(.footnote.weight(.medium))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background {
                    if reduceTransparency { Capsule().fill(Color(nsColor: .controlBackgroundColor)) }
                    else { Capsule().fill(.regularMaterial) }
                }
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6))
                .padding(8)
            }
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
        textView.font = font
        textView.textColor = .labelColor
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
        if let previewTextView = coordinator.textView as? ClipboardPreviewTextView {
            previewTextView.onNavigate = onNavigate
            previewTextView.onAction = onAction
        }
        coordinator.textView?.font = font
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

    private var font: NSFont {
        isMonospaced ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12)
    }

    @MainActor
    final class Coordinator: NSObject {
        var itemID: UUID?
        var buffer = ClipboardProgressiveTextBuffer(fullText: "")
        var didRequestLoadAll = false
        weak var scrollView: NSScrollView?
        weak var textView: NSTextView?
        weak var controller: ClipboardLazyTextController?
        var observer: NSObjectProtocol?
        var progress: (Int, Int, Bool) -> Void = { _, _, _ in }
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
            controller.loadAllAction = { [weak self] in self?.loadAll() }
        }

        func reset(itemID: UUID, text: String) {
            self.itemID = itemID
            didRequestLoadAll = false
            buffer = ClipboardProgressiveTextBuffer(fullText: text)
            let initial = buffer.loadInitial()
            textView?.string = initial
            restoreScrollOrigin(.zero)
            publishProgress()
        }

        func upgradeText(_ text: String) {
            let origin = scrollView?.contentView.bounds.origin ?? .zero
            let upgraded = buffer.upgrade(to: text, preserveFullLoad: didRequestLoadAll)
            textView?.string = upgraded.initial
            if let remaining = upgraded.remaining, !remaining.isEmpty {
                appendText(remaining)
            }
            restoreScrollOrigin(origin)
            publishProgress()
        }

        func detach() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            controller?.loadAllAction = nil
            controller = nil
            textView = nil
            scrollView = nil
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

        private func append(_ chunk: String) {
            let origin = scrollView?.contentView.bounds.origin ?? .zero
            appendText(chunk)
            restoreScrollOrigin(origin)
            publishProgress()
        }

        private func appendText(_ text: String) {
            guard let textView else { return }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: textView.font ?? .systemFont(ofSize: 12),
                .foregroundColor: NSColor.labelColor
            ]
            textView.textStorage?.append(NSAttributedString(string: text, attributes: attributes))
        }

        private func restoreScrollOrigin(_ origin: NSPoint) {
            guard let scrollView else { return }
            scrollView.contentView.scroll(to: origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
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

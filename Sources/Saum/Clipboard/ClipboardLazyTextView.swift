import AppKit
import SaumCore
import SwiftUI

struct ClipboardLazyTextView: View {
    let itemID: UUID
    let text: String
    let isMonospaced: Bool
    let language: AppLanguage
    var onNavigate: ((Int) -> Void)? = nil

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
                controller: controller,
                progress: { loaded, total, complete in
                    loadedBytes = loaded
                    totalBytes = total
                    isComplete = complete
                }
            )
            if !isComplete {
                HStack(spacing: 8) {
                    Text(
                        L10n.format(
                            "clipboard.preview.loaded_progress",
                            language: language,
                            ByteCountFormatter.string(fromByteCount: Int64(loadedBytes), countStyle: .file),
                            ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)
                        )
                    )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Button(L10n.string("clipboard.preview.load_all", language: language)) {
                        controller.loadAllAction?()
                    }
                    .buttonStyle(.borderless)
                    .font(.footnote.weight(.medium))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background {
                    if reduceTransparency {
                        Capsule().fill(Color(nsColor: .controlBackgroundColor))
                    } else {
                        Capsule().fill(.regularMaterial)
                    }
                }
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6)
                )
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
        (coordinator.textView as? ClipboardPreviewTextView)?.onNavigate = onNavigate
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
            scrollView?.contentView.scroll(to: .zero)
            if let scrollView { scrollView.reflectScrolledClipView(scrollView.contentView) }
            publishProgress()
        }

        func upgradeText(_ text: String) {
            let origin = scrollView?.contentView.bounds.origin ?? .zero
            let upgraded = buffer.upgrade(to: text, preserveFullLoad: didRequestLoadAll)
            textView?.string = upgraded.initial
            if let remaining = upgraded.remaining, !remaining.isEmpty {
                textView?.textStorage?.append(NSAttributedString(string: remaining, attributes: [
                    .font: textView?.font ?? .systemFont(ofSize: 12),
                    .foregroundColor: NSColor.labelColor
                ]))
            }
            scrollView?.contentView.scroll(to: origin)
            if let scrollView { scrollView.reflectScrolledClipView(scrollView.contentView) }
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
            guard let textView else { return }
            let origin = scrollView?.contentView.bounds.origin ?? .zero
            let attributes: [NSAttributedString.Key: Any] = [
                .font: textView.font ?? .systemFont(ofSize: 12),
                .foregroundColor: NSColor.labelColor
            ]
            textView.textStorage?.append(NSAttributedString(string: chunk, attributes: attributes))
            scrollView?.contentView.scroll(to: origin)
            if let scrollView { scrollView.reflectScrolledClipView(scrollView.contentView) }
            publishProgress()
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

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.isEmpty || modifiers == .numericPad || modifiers == .function || modifiers == [.numericPad, .function] {
            if event.keyCode == 126 {
                onNavigate?(-1)
                return
            }
            if event.keyCode == 125 {
                onNavigate?(1)
                return
            }
            if event.keyCode == 53, selectedRange().length > 0 {
                setSelectedRange(NSRange(location: 0, length: 0))
                return
            }
        }
        super.keyDown(with: event)
    }
}

import AppKit
import CoreTransferable
import QuickLookUI
import SaumCore
import SwiftUI
import UniformTypeIdentifiers

/// Architecture: wraps Quick Look content while the parent owns the preview lifecycle.
@MainActor
struct ClipboardQuickLookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        guard let view = QLPreviewView(frame: .zero, style: .normal) else { return container }
        view.autoresizingMask = [.width, .height]
        view.autostarts = false
        view.previewItem = url as NSURL
        container.addSubview(view)
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view.subviews.first as? QLPreviewView)?.previewItem = url as NSURL
    }

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view.subviews.first as? QLPreviewView)?.close()
    }
}

private extension ClipboardItem {
    var previewPixelColor: PickedPixelColor? {
        guard kind == .color, let colorHex, let rgb = ClipboardColorParser.rgbComponents(fromHex: colorHex) else { return nil }
        return PickedPixelColor(r: rgb.r, g: rgb.g, b: rgb.b)
    }
}

/// Keep the native text view mounted when arrowing between colors and other text.
struct ClipboardColorPreview: ViewModifier {
    let item: ClipboardItem
    let monitor: ClipboardMonitor
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @ScaledMetric(relativeTo: .callout) private var valueHeight: CGFloat = 24

    func body(content: Content) -> some View {
        let color = item.previewPixelColor
        let valueLine = max(22, valueHeight)
        VStack(alignment: .leading, spacing: 0) {
            if let color {
                sample(color)
                    .accessibilityLabel(color.hexString)
                    .modifier(ClipboardDragModifier(item: item, monitor: monitor))
                    .padding(.bottom, SaumSpace.md)
            }
            content.frame(minHeight: color == nil ? 0 : valueLine, maxHeight: color == nil ? .infinity : valueLine)
            if let color {
                let isHex = item.previewText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#")
                Text(isHex ? color.rgbString : color.hexString)
                    .font(.footnote.monospaced())
                    .foregroundStyle(ClipboardPanelMetrics.detailText(highContrast: contrast == .increased))
            }
        }
    }

    private func sample(_ color: PickedPixelColor) -> some View {
        let frame = RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
        let chip = RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
        let highContrast = contrast == .increased
        let border = ClipboardPanelMetrics.swatchBorder(scheme: scheme, highContrast: highContrast)
        let fill = Color(.sRGB, red: Double(color.r) / 255, green: Double(color.g) / 255, blue: Double(color.b) / 255)
        return chip.fill(fill)
            .overlay {
                chip.strokeBorder(border, lineWidth: highContrast ? SaumStroke.increased : 1 / scale)
            }
            .padding(SaumSpace.xs)
            .background(Color.primary.opacity(0.08), in: frame)
            .overlay {
                frame.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.40), .black.opacity(0.16)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1 / scale
                )
            }
    }
}

/// Architecture: provides item-specific actions while detached work is guarded by the current item identity.
/// Lifecycle: invalidate asynchronous actions when the selected clipboard item changes.
/// Troubleshooting: report pasteboard failure separately from a successful action or transform.
@MainActor
private enum ClipboardPreviewFileProbe {
    nonisolated static func probe(_ paths: [String]) -> (anyExists: Bool, anyMissing: Bool) {
        var foundExisting = false
        var foundMissing = false
        let manager = FileManager.default
        for path in paths where !Task.isCancelled {
            if manager.fileExists(atPath: path) { foundExisting = true } else { foundMissing = true }
            if foundExisting && foundMissing { break }
        }
        return (foundExisting, foundMissing)
    }
}

struct ClipboardPreviewActionsView<PrimaryAction: View, LeadingActions: View, TrailingActions: View>: View {
    let item: ClipboardItem
    let monitor: ClipboardMonitor
    let language: AppLanguage
    @ViewBuilder let primaryAction: () -> PrimaryAction
    @ViewBuilder let leadingActions: () -> LeadingActions
    @ViewBuilder let trailingActions: () -> TrailingActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var feedbackKey: String?
    @State private var isRecognizing = false
    @State private var feedbackID = UUID()
    @State private var activeTransformTask: Task<Void, Never>?
    @State private var activeTransformID = UUID()
    @State private var isTransforming = false
    @State private var cachedTransformKey: String?
    @State private var cachedTextTransforms: [ClipboardTextTransform] = []
    @State private var hasExistingFile = true
    @State private var hasMissingFile = false
    @State private var verifiedFileItemID: UUID?

    private var transformInput: String { item.textContent ?? item.previewText }

    private var transformRequestID: String {
        "\(item.id.uuidString):\(transformInput.utf8.count):\(item.isPayloadDeferred)"
    }

    private var availableTextTransforms: [ClipboardTextTransform] {
        cachedTransformKey == transformRequestID ? cachedTextTransforms : []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if item.kind == .file, verifiedFileItemID == item.id, hasMissingFile {
                Text(L10n.string("clipboard.preview.file_missing", language: language))
                    .font(.footnote)
                    .foregroundStyle(ClipboardPanelMetrics.detailText(highContrast: contrast == .increased))
            }
            Divider()
            HStack(spacing: 8) {
                if isRecognizing || isTransforming {
                    ProgressView().controlSize(.small)
                } else if let feedbackKey {
                    Text(L10n.string(feedbackKey, language: language))
                        .font(.footnote)
                        .foregroundStyle(ClipboardPanelMetrics.detailText(highContrast: contrast == .increased))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                Spacer(minLength: 0)
                Menu {
                    leadingActions()
                    previewActions
                    trailingActions()
                } label: {
                    Label(L10n.string("footer.more", language: language), systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .saumGlassButton()
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .fixedSize()
                .clipboardFocus(in: Capsule())
                .help(L10n.string("footer.more", language: language))
                .accessibilityLabel(L10n.string("footer.more", language: language))
                primaryAction()
                    .saumGlassButton(prominent: true)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .fixedSize()
                    .clipboardFocus(in: Capsule(), prominent: true)
            }
            .frame(minHeight: 30)
            .animation(reduceMotion ? nil : SaumMotion.quickFade, value: feedbackKey)
        }
        .task(id: item.id) {
            let itemID = item.id
            guard item.kind == .file else {
                hasExistingFile = true
                hasMissingFile = false
                verifiedFileItemID = itemID
                return
            }
            let paths = item.filePaths
            let status = await Task.detached(priority: .userInitiated) { ClipboardPreviewFileProbe.probe(paths) }.value
            guard !Task.isCancelled, item.id == itemID else { return }
            hasExistingFile = status.anyExists
            hasMissingFile = status.anyMissing
            verifiedFileItemID = itemID
        }
        .task(id: transformRequestID) {
            let key = transformRequestID
            let input = transformInput
            let deferred = item.isPayloadDeferred
            let transforms: [ClipboardTextTransform]
            if input.utf8.count > 16_384 {
                transforms = await Task.detached(priority: .userInitiated) {
                    ClipboardTextTransformer.availableTransforms(for: input, isPayloadDeferred: deferred)
                }.value
            } else {
                transforms = ClipboardTextTransformer.availableTransforms(for: input, isPayloadDeferred: deferred)
            }
            guard !Task.isCancelled, key == transformRequestID else { return }
            cachedTextTransforms = transforms
            cachedTransformKey = key
        }
        .task(id: isRecognizing) {
            guard isRecognizing else { return }
            defer { isRecognizing = false }
            guard let filename = item.imageBlobFilename,
                  let data = await monitor.imageData(filename: filename),
                  !Task.isCancelled,
                  let image = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                if !Task.isCancelled { showFeedback("clipboard.preview.ocr_failed") }
                return
            }
            do {
                let text = try await ScreenshotOCRService.recognizeText(in: image)
                guard !Task.isCancelled else { return }
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    showFeedback("clipboard.preview.ocr_empty")
                } else {
                    copyText(text)
                }
            } catch {
                if !Task.isCancelled { showFeedback("clipboard.preview.ocr_failed") }
            }
        }
        .task(id: feedbackID) {
            guard feedbackKey != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { feedbackKey = nil }
        }
        .onChange(of: item.id) { _, _ in
            activeTransformTask?.cancel()
            activeTransformTask = nil
            activeTransformID = UUID()
            isTransforming = false
        }
        .onDisappear {
            activeTransformTask?.cancel()
            activeTransformTask = nil
        }
    }

    @ViewBuilder
    private var previewActions: some View {
        switch item.kind {
        case .link, .text:
            if item.kind == .link, let url = ClipboardItem.browserURL(from: transformInput) {
                action("clipboard.preview.open_browser", symbol: "arrow.up.right.square") {
                    if !NSWorkspace.shared.open(url) { showFeedback("clipboard.preview.open_failed") }
                }
            }
            if !availableTextTransforms.isEmpty {
                Menu {
                    ForEach(availableTextTransforms) { transform in
                        action(transform.labelKey, symbol: transform.symbolName) { applyTransform(transform) }
                    }
                } label: {
                    Label(L10n.string("clipboard.preview.transform", language: language), systemImage: "wand.and.stars")
                }
                .disabled(isTransforming)
            }
        case .file:
            action("clipboard.preview.reveal_finder", symbol: "folder") { revealExistingFilesInFinder() }
                .disabled(verifiedFileItemID == item.id ? !hasExistingFile : item.filePaths.isEmpty)
        case .image:
            action("clipboard.preview.ocr", symbol: "text.viewfinder") { isRecognizing = true }
                .disabled(isRecognizing)
        case .color:
            if let color = item.previewPixelColor {
                ForEach(PickedColorFormat.allCases) { format in
                    Button(L10n.string(format.labelKey, language: language)) { copyText(color.formatted(as: format)) }
                }
            }
        }
    }

    private func applyTransform(_ transform: ClipboardTextTransform) {
        activeTransformTask?.cancel()
        let transformID = UUID()
        activeTransformID = transformID
        let itemID = item.id
        isTransforming = true
        activeTransformTask = Task { @MainActor in
            defer { if activeTransformID == transformID { isTransforming = false } }
            let source = (item.isPayloadDeferred || item.textContent == nil)
                ? await monitor.loadFullText(for: item)
                : item.textContent
            guard !Task.isCancelled, item.id == itemID, activeTransformID == transformID, let source else {
                if !Task.isCancelled, item.id == itemID, activeTransformID == transformID {
                    showFeedback("clipboard.preview.transform_failed")
                }
                return
            }
            let output: String?
            if source.utf8.count > 16_384 {
                output = await Task.detached(priority: .userInitiated) {
                    ClipboardTextTransformer.apply(transform, to: source)
                }.value
            } else {
                output = ClipboardTextTransformer.apply(transform, to: source)
            }
            guard !Task.isCancelled, item.id == itemID, activeTransformID == transformID else { return }
            if let output { copyText(output) } else { showFeedback("clipboard.preview.transform_failed") }
        }
    }

    private func revealExistingFilesInFinder() {
        let paths = item.filePaths
        let itemID = item.id
        Task { @MainActor in
            let existingPaths = await Task.detached(priority: .userInitiated) {
                paths.filter { FileManager.default.fileExists(atPath: $0) }
            }.value
            if item.id == itemID {
                hasExistingFile = !existingPaths.isEmpty
                hasMissingFile = existingPaths.count != paths.count
                verifiedFileItemID = itemID
            }
            if !existingPaths.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(existingPaths.map { URL(fileURLWithPath: $0) })
            }
        }
    }

    private func action(_ key: String, symbol: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(L10n.string(key, language: language), systemImage: symbol)
        }
    }

    private func copyText(_ text: String) {
        if ScreenshotHUDChrome.writeTextToPasteboard(text) {
            showFeedback("clipboard.preview.copied")
        } else {
            showFeedback("clipboard.preview.copy_failed")
        }
    }

    private func showFeedback(_ key: String) {
        feedbackKey = key
        feedbackID = UUID()
    }
}

private struct ClipboardImageTransfer: Transferable {
    let filename: String
    let monitor: ClipboardMonitor

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .image) { value in
            guard let data = await value.monitor.imageData(filename: value.filename) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            return data
        }
        DataRepresentation(exportedContentType: .fileURL) { value in
            guard let data = await value.monitor.imageData(filename: value.filename) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let url = try await ClipboardTemporaryExport.shared.stage(data, extension: URL(fileURLWithPath: value.filename).pathExtension)
            return Data(url.absoluteString.utf8)
        }
    }
}

private struct ClipboardTextTransfer: Transferable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.text)
        DataRepresentation(exportedContentType: .fileURL) { value in
            let url = try await ClipboardTemporaryExport.shared.stage(Data(value.text.utf8), extension: "txt")
            return Data(url.absoluteString.utf8)
        }
    }
}

@MainActor
struct ClipboardDragModifier: ViewModifier {
    let item: ClipboardItem
    let monitor: ClipboardMonitor

    @ViewBuilder
    func body(content: Content) -> some View {
        if let text = item.textContent {
            content.draggable(ClipboardTextTransfer(text: text))
        } else if let path = item.filePaths.first {
            content.draggable(URL(fileURLWithPath: path))
        } else if let filename = item.imageBlobFilename {
            content.draggable(ClipboardImageTransfer(filename: filename, monitor: monitor))
        } else {
            content
        }
    }
}

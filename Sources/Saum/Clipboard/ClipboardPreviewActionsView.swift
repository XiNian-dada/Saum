import AppKit
import CoreTransferable
import QuickLookUI
import SaumCore
import SwiftUI
import UniformTypeIdentifiers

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

@MainActor
struct ClipboardPreviewActionsView: View {
    let item: ClipboardItem
    let monitor: ClipboardMonitor
    let language: AppLanguage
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
            switch item.kind {
            case .link:
                HStack(spacing: 6) {
                    if let url = ClipboardItem.browserURL(from: item.textContent ?? item.previewText) {
                        action("clipboard.preview.open_browser", symbol: "arrow.up.right.square") {
                            if !NSWorkspace.shared.open(url) { showFeedback("clipboard.preview.open_failed") }
                        }
                    }
                    transformMenu
                }
            case .file:
                let isVerified = verifiedFileItemID == item.id
                let canReveal = isVerified ? hasExistingFile : !item.filePaths.isEmpty
                action("clipboard.preview.reveal_finder", symbol: "folder") {
                    revealExistingFilesInFinder()
                }
                .disabled(!canReveal)
                if isVerified && hasMissingFile {
                    Text(L10n.string("clipboard.preview.file_missing", language: language))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            case .color:
                if let hex = item.colorHex, let rgb = ClipboardColorParser.rgbComponents(fromHex: hex) {
                    let color = PickedPixelColor(r: rgb.r, g: rgb.g, b: rgb.b)
                    RoundedRectangle(cornerRadius: SaumRadius.control, style: .continuous)
                        .fill(Color(.sRGB, red: Double(rgb.r) / 255, green: Double(rgb.g) / 255, blue: Double(rgb.b) / 255, opacity: 1))
                        .frame(height: 32)
                        .overlay(
                            RoundedRectangle(cornerRadius: SaumRadius.control, style: .continuous)
                                .strokeBorder(.primary.opacity(0.15), lineWidth: 0.75)
                        )
                        .accessibilityLabel(hex)
                    HStack(spacing: 4) {
                        ForEach(PickedColorFormat.allCases) { format in
                            Button(L10n.string(format.labelKey, language: language)) {
                                copyText(color.formatted(as: format))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            case .image:
                action("clipboard.preview.ocr", symbol: "text.viewfinder") {
                    isRecognizing = true
                }
                .disabled(isRecognizing)
                if isRecognizing { ProgressView().controlSize(.mini) }
            case .text:
                transformMenu
            }
            if let feedbackKey {
                Text(L10n.string(feedbackKey, language: language))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.updatesFrequently)
            }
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
            let status = await Task.detached(priority: .userInitiated) { Self.probeFiles(paths) }.value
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
    private var transformMenu: some View {
        if !availableTextTransforms.isEmpty {
            HStack(spacing: 6) {
                Menu {
                    ForEach(availableTextTransforms) { transform in
                        Button {
                            applyTransform(transform)
                        } label: {
                            Label(L10n.string(transform.labelKey, language: language), systemImage: transform.symbolName)
                        }
                    }
                } label: {
                    Label(L10n.string("clipboard.preview.transform", language: language), systemImage: "wand.and.stars")
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(isTransforming)
                if isTransforming { ProgressView().controlSize(.mini) }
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

    private nonisolated static func probeFiles(_ paths: [String]) -> (anyExists: Bool, anyMissing: Bool) {
        var foundExisting = false
        var foundMissing = false
        let manager = FileManager.default
        for path in paths where !Task.isCancelled {
            if manager.fileExists(atPath: path) { foundExisting = true } else { foundMissing = true }
            if foundExisting && foundMissing { break }
        }
        return (foundExisting, foundMissing)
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
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(text, forType: .string) {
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
            let url = try await ClipboardDragExport.shared.stage(data, extension: URL(fileURLWithPath: value.filename).pathExtension)
            return Data(url.absoluteString.utf8)
        }
    }
}

private struct ClipboardTextTransfer: Transferable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.text)
        DataRepresentation(exportedContentType: .fileURL) { value in
            let url = try await ClipboardDragExport.shared.stage(Data(value.text.utf8), extension: "txt")
            return Data(url.absoluteString.utf8)
        }
    }
}

private actor ClipboardDragExport {
    static let shared = ClipboardDragExport()

    func stage(_ data: Data, extension suffix: String) throws -> URL {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("SaumClipboardExport", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let files = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
            if let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               modified < Date().addingTimeInterval(-86_400) {
                try? manager.removeItem(at: file)
            }
        }
        let destination = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
        guard manager.createFile(atPath: destination.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return destination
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

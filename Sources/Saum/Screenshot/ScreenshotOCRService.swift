import AppKit
import CoreGraphics
import SaumCore
import Vision
import VisionKit

enum ScreenshotOCRService {
    static func recognizeText(in cgImage: CGImage) async throws -> String {
        try await recognizeTextAndBarcodes(in: cgImage).text
    }

    static func recognizeTextAndBarcodes(in cgImage: CGImage) async throws -> ScreenshotRecognitionResult {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            let barcodeRequest = VNDetectBarcodesRequest()
            try VNImageRequestHandler(cgImage: cgImage).perform([request, barcodeRequest])
            try Task.checkCancellation()
            let boxes = (request.results ?? []).compactMap { observation in
                observation.topCandidates(1).first.map {
                    RecognizedTextBox(text: $0.string, boundingBox: observation.boundingBox)
                }
            }
            return ScreenshotRecognitionResult(
                text: ScreenshotOCRFormatter.format(boxes),
                barcodes: (barcodeRequest.results ?? []).compactMap(\.payloadStringValue)
            )
        }.value
    }

    // VisionKit exposes code interactions but not their payloads. Only decode codes for the HUD.
    nonisolated static func barcodePayloads(in image: CGImage) async throws -> [String] {
        try Task.checkCancellation()
        let request = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    nonisolated static func analyze(_ image: CGImage) async throws -> sending ImageAnalysis {
        try Task.checkCancellation()
        return try await ImageAnalyzer().analyze(
            image, orientation: .up, configuration: .init([.text, .machineReadableCode])
        )
    }
}

/// Both hosts display the analyzed raster edge to edge, with no aspect-fit padding.
@MainActor
final class ScreenshotLiveTextView: NSView {
    private let overlay = ImageAnalysisOverlayView(frame: .zero)
    private var task: Task<Void, Never>?
    private var lastSize = CGSize.zero
    var selectedText: String { overlay.selectedText }
    var ownsCopyShortcut: Bool { task != nil || overlay.analysis != nil }

    func setMenuDelegate(_ delegate: any ImageAnalysisOverlayViewDelegate) {
        overlay.delegate = delegate
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        overlay.frame = bounds
        overlay.setContentsRectNeedsUpdate()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        overlay.setContentsRectNeedsUpdate()
    }

    init(imageView: NSImageView) {
        super.init(frame: imageView.bounds)
        autoresizingMask = [.width, .height]
        imageView.addSubview(self, positioned: .below, relativeTo: nil)
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        overlay.preferredInteractionTypes = [.textSelection, .dataDetectors]
        addSubview(overlay)
        overlay.trackingImageView = imageView
    }

    required init?(coder: NSCoder) { nil }

    func start(image: CGImage, onResult: ((ScreenshotRecognitionResult?) -> Void)? = nil) {
        guard ImageAnalyzer.isSupported else {
            onResult?(nil)
            return
        }
        task = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.task = nil } }
            do {
                let analysis = try await ScreenshotOCRService.analyze(image)
                guard !Task.isCancelled, self != nil else { return }
                let hasCode = analysis.hasResults(for: .machineReadableCode)
                if hasCode || analysis.hasResults(for: .text) { self?.overlay.analysis = analysis }
                guard let onResult else { return }
                let codes = hasCode
                    ? (try? await ScreenshotOCRService.barcodePayloads(in: image)) ?? []
                    : []
                guard !Task.isCancelled, self != nil else { return }
                onResult(ScreenshotRecognitionResult(text: analysis.transcript, barcodes: codes))
            } catch {
                if !Task.isCancelled, self != nil { onResult?(nil) }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        overlay.delegate = nil
        overlay.resetSelection()
        overlay.analysis = nil
        overlay.trackingImageView = nil
        overlay.removeFromSuperview()
        removeFromSuperview()
    }

    func selectAll() {
        let text = overlay.text
        if !text.isEmpty { overlay.selectedRanges = [text.startIndex..<text.endIndex] }
    }

    func clearSelection() { overlay.resetSelection() }

    // Never take a pin's background drag or blank-area context menu away from its image view.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, overlay.analysis != nil else { return nil }
        let local = overlay.convert(point, from: superview)
        guard overlay.bounds.contains(local),
              overlay.hasInteractiveItem(at: local) || overlay.analysisHasText(at: local)
                || overlay.hasDataDetector(at: local) || overlay.hasSupplementaryInterface(at: local) else { return nil }
        return overlay.hitTest(convert(point, from: superview)) ?? overlay
    }
}

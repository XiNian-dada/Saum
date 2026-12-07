import CoreGraphics
import SaumCore
import Vision

enum ScreenshotOCRService {
    static func recognizeText(in cgImage: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            try VNImageRequestHandler(cgImage: cgImage).perform([request])
            let boxes = (request.results ?? []).compactMap { observation in
                observation.topCandidates(1).first.map {
                    RecognizedTextBox(text: $0.string, boundingBox: observation.boundingBox)
                }
            }
            return ScreenshotOCRFormatter.format(boxes)
        }.value
    }
}

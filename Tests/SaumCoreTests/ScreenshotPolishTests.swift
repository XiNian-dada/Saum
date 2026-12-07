import XCTest
import CoreGraphics
@testable import SaumCore

final class ScreenshotPolishTests: XCTestCase {
    func testTranslationPreservesIdentityAndAppearance() {
        let original = ScreenshotAnnotation(
            kind: .arrow, color: .blue, lineWidth: 7,
            startPoint: CGPoint(x: 12, y: 18), endPoint: CGPoint(x: 40, y: 70),
            points: [CGPoint(x: 13, y: 19)], text: "label", fontSize: 22, stepNumber: 4
        )
        let moved = original.translated(by: CGSize(width: -8, height: 5))
        XCTAssertEqual(moved.id, original.id)
        XCTAssertEqual(moved.kind, original.kind)
        XCTAssertEqual(moved.color, original.color)
        XCTAssertEqual(moved.lineWidth, original.lineWidth)
        XCTAssertEqual(moved.text, original.text)
        XCTAssertEqual(moved.fontSize, original.fontSize)
        XCTAssertEqual(moved.stepNumber, original.stepNumber)
        XCTAssertEqual(moved.startPoint, CGPoint(x: 4, y: 23))
        XCTAssertEqual(moved.endPoint, CGPoint(x: 32, y: 75))
        XCTAssertEqual(moved.points, [CGPoint(x: 5, y: 24)])
        XCTAssertEqual(original.startPoint, CGPoint(x: 12, y: 18))
    }

    func testCropRebaseKeepsEveryToolOnUnderlyingScreenPixels() {
        let oldOrigin = CGPoint(x: 100, y: 120)
        let newOrigin = CGPoint(x: 76, y: 97)
        for kind in ScreenshotToolKind.allCases {
            let annotation = ScreenshotAnnotation(
                kind: kind, startPoint: CGPoint(x: 10, y: 15), endPoint: CGPoint(x: 40, y: 45),
                points: [CGPoint(x: 10, y: 15), CGPoint(x: 20, y: 25)]
            )
            var history = ScreenshotAnnotationHistory(items: [annotation])
            history.rebase(from: oldOrigin, to: newOrigin)
            let moved = history.items[0]
            XCTAssertEqual(moved.startPoint.x + newOrigin.x, annotation.startPoint.x + oldOrigin.x)
            XCTAssertEqual(moved.startPoint.y + newOrigin.y, annotation.startPoint.y + oldOrigin.y)
            XCTAssertEqual(moved.endPoint.x + newOrigin.x, annotation.endPoint.x + oldOrigin.x)
            XCTAssertEqual(moved.points[1].y + newOrigin.y, annotation.points[1].y + oldOrigin.y)
        }
    }

    func testBodyMoveAndReverseRebaseAreLossless() {
        let annotation = ScreenshotAnnotation(kind: .mosaic, startPoint: CGPoint(x: 3, y: 4), endPoint: CGPoint(x: 80, y: 90))
        var history = ScreenshotAnnotationHistory(items: [annotation])
        history.rebase(from: .zero, to: CGPoint(x: 30, y: 40))
        XCTAssertEqual(history.items[0].startPoint, CGPoint(x: -27, y: -36))
        history.rebase(from: CGPoint(x: 30, y: 40), to: .zero)
        XCTAssertEqual(history.items, [annotation])
        XCTAssertFalse(history.canUndo)
    }

    func testRebaseTransformsUndoAndRedoSnapshotsWithoutAddingUndoEntry() {
        let first = ScreenshotAnnotation(kind: .text, startPoint: CGPoint(x: 10, y: 20), text: "text")
        let second = ScreenshotAnnotation(kind: .step, startPoint: CGPoint(x: 50, y: 60), stepNumber: 2)
        var history = ScreenshotAnnotationHistory()
        history.push(first)
        history.push(second)
        XCTAssertTrue(history.undo())
        history.rebase(from: CGPoint(x: 20, y: 30), to: CGPoint(x: 25, y: 40))
        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.items[1].startPoint, CGPoint(x: 45, y: 50))
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.items[0].startPoint, CGPoint(x: 5, y: 10))
        XCTAssertTrue(history.undo())
        XCTAssertTrue(history.items.isEmpty)
    }

    func testStepNumberingIgnoresOtherToolsAndUsesMaximum() {
        XCTAssertTrue(ScreenshotToolKind.allCases.contains(.step))
        XCTAssertEqual(ScreenshotAnnotation.nextStepNumber(in: []), 1)
        XCTAssertEqual(ScreenshotAnnotation(kind: .step, stepNumber: -1).stepNumber, 1)
        let items = [
            ScreenshotAnnotation(kind: .step, stepNumber: 3),
            ScreenshotAnnotation(kind: .arrow, stepNumber: 99),
            ScreenshotAnnotation(kind: .step, stepNumber: 1)
        ]
        XCTAssertEqual(ScreenshotAnnotation.nextStepNumber(in: items), 4)
    }

    func testArrowHitTestingUsesSegmentRatherThanBoundingBox() {
        let arrow = ScreenshotAnnotation(kind: .arrow, startPoint: .zero, endPoint: CGPoint(x: 100, y: 100))
        XCTAssertTrue(arrow.hitTest(CGPoint(x: 50, y: 52)))
        XCTAssertFalse(arrow.hitTest(CGPoint(x: 10, y: 90)))
        XCTAssertFalse(arrow.hitTest(CGPoint(x: 130, y: 130)))
        let dot = ScreenshotAnnotation(kind: .arrow, startPoint: .zero, endPoint: .zero)
        XCTAssertTrue(dot.hitTest(CGPoint(x: 2, y: 2)))
    }

    func testHollowShapeHitTestingLeavesInteriorAvailable() {
        for kind in [ScreenshotToolKind.rectangle, .ellipse] {
            let shape = ScreenshotAnnotation(kind: kind, startPoint: .zero, endPoint: CGPoint(x: 100, y: 80))
            XCTAssertTrue(shape.hitTest(CGPoint(x: 100, y: 40)))
            XCTAssertFalse(shape.hitTest(CGPoint(x: 50, y: 40)))
            XCTAssertFalse(shape.hitTest(CGPoint(x: 130, y: 40)))
        }
    }

    func testBrushAndFilledMosaicHitTesting() {
        let points = [CGPoint(x: 10, y: 10), CGPoint(x: 100, y: 10), CGPoint(x: 100, y: 100)]
        for kind in [ScreenshotToolKind.pen, .mosaic] {
            let brush = ScreenshotAnnotation(kind: kind, points: points)
            XCTAssertTrue(brush.hitTest(CGPoint(x: 50, y: 12)))
            XCTAssertFalse(brush.hitTest(CGPoint(x: 50, y: 70)))
        }
        let mosaic = ScreenshotAnnotation(kind: .mosaic, startPoint: .zero, endPoint: CGPoint(x: 100, y: 100))
        XCTAssertTrue(mosaic.hitTest(CGPoint(x: 50, y: 50)))
        XCTAssertFalse(mosaic.hitTest(CGPoint(x: 150, y: 50)))
        XCTAssertFalse(ScreenshotAnnotation(kind: .pen).hitTest(.zero))
    }

    func testStepTextAndNonDrawingToolHitTesting() {
        XCTAssertTrue(ScreenshotAnnotation(kind: .step).hitTest(CGPoint(x: 12, y: 0)))
        XCTAssertFalse(ScreenshotAnnotation(kind: .step).hitTest(CGPoint(x: 30, y: 0)))
        XCTAssertTrue(ScreenshotAnnotation(kind: .text, text: "hello").hitTest(CGPoint(x: 10, y: 5)))
        XCTAssertFalse(ScreenshotAnnotation(kind: .text, text: "hello").hitTest(CGPoint(x: 200, y: 5)))
        XCTAssertFalse(ScreenshotAnnotation(kind: .select).hitTest(.zero))
        XCTAssertFalse(ScreenshotAnnotation(kind: .eyedropper).hitTest(.zero))
    }

    func testDeletingIndividualAnnotationRetainsLaterItemsAndCanUndo() {
        let items = [ScreenshotAnnotation(kind: .arrow), ScreenshotAnnotation(kind: .step), ScreenshotAnnotation(kind: .mosaic)]
        var history = ScreenshotAnnotationHistory(items: items)
        history.replace(items.filter { $0.id != items[1].id })
        XCTAssertEqual(history.items, [items[0], items[2]])
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.items, items)
    }

    func testRecognitionTrimsDeduplicatesAndPreservesBarcodeOrder() {
        let result = ScreenshotRecognitionResult(text: "  recognized\n", barcodes: [" qr ", "", "qr", "123", "recognized"])
        XCTAssertEqual(result.text, "recognized")
        XCTAssertEqual(result.barcodes, ["qr", "123", "recognized"])
        XCTAssertEqual(result.combinedText, "recognized\nqr\n123")
    }

    func testRecognitionExtractsWebURLFromTextOrQRCode() {
        XCTAssertEqual(ScreenshotRecognitionResult(text: "Visit https://example.com/docs", barcodes: []).firstURL?.host, "example.com")
        let qr = ScreenshotRecognitionResult(text: "", barcodes: ["https://example.org/path?q=1"])
        XCTAssertEqual(qr.firstURL?.absoluteString, "https://example.org/path?q=1")
        XCTAssertEqual(qr.combinedText, "https://example.org/path?q=1")
        XCTAssertEqual(ScreenshotRecognitionResult(text: "http://example.net", barcodes: []).firstURL?.scheme, "http")
    }

    func testRecognitionDoesNotOpenNonWebSchemesOrPlainBarcodes() {
        for payload in ["0123456789012", "javascript:alert(1)", "file:///etc/passwd", "mailto:user@example.com", ""] {
            XCTAssertNil(ScreenshotRecognitionResult(text: "", barcodes: [payload]).firstURL)
        }
        XCTAssertEqual(ScreenshotRecognitionResult(text: " \n", barcodes: [" "]).combinedText, "")
    }
}

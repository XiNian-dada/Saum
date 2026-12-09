import XCTest
import CoreGraphics
@testable import SaumCore

final class ScreenshotAnnotationTests: XCTestCase {
    func testAnnotationHistoryPushUndoRedoAndClear() {
        var history = ScreenshotAnnotationHistory()
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)
        XCTAssertFalse(history.undo())
        XCTAssertFalse(history.redo())

        let first = ScreenshotAnnotation(
            kind: .arrow,
            color: .red,
            startPoint: CGPoint(x: 10, y: 20),
            endPoint: CGPoint(x: 100, y: 80)
        )
        let second = ScreenshotAnnotation(
            kind: .rectangle,
            color: .blue,
            startPoint: CGPoint(x: 50, y: 60),
            endPoint: CGPoint(x: 20, y: 10)
        )

        XCTAssertEqual(second.normalizedRect, CGRect(x: 20, y: 10, width: 30, height: 50))

        history.push(first)
        XCTAssertEqual(history.items, [first])
        XCTAssertTrue(history.canUndo)
        XCTAssertFalse(history.canRedo)

        history.push(second)
        XCTAssertEqual(history.items, [first, second])

        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.items, [first])
        XCTAssertTrue(history.canUndo)
        XCTAssertTrue(history.canRedo)

        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.items, [first, second])
        XCTAssertFalse(history.canRedo)

        // Pushing after undo clears the redo stack
        XCTAssertTrue(history.undo())
        XCTAssertTrue(history.canRedo)
        let third = ScreenshotAnnotation(kind: .pen, points: [CGPoint(x: 1, y: 1), CGPoint(x: 5, y: 5)])
        history.push(third)
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.items, [first, third])

        history.clear()
        XCTAssertTrue(history.items.isEmpty)
        XCTAssertTrue(history.canUndo)
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.items, [first, third])
    }

    func testAnnotationHistoryCapsUndoDepthAndPreservesNewestSnapshots() {
        var history = ScreenshotAnnotationHistory()
        for index in 0 ..< ScreenshotAnnotationHistory.maxUndoDepth + 6 {
            history.push(ScreenshotAnnotation(kind: .step, stepNumber: index + 1))
        }

        var undoCount = 0
        while history.undo() { undoCount += 1 }
        XCTAssertEqual(undoCount, ScreenshotAnnotationHistory.maxUndoDepth)
        XCTAssertEqual(history.items.count, 6)

        var redoCount = 0
        while history.redo() { redoCount += 1 }
        XCTAssertEqual(redoCount, ScreenshotAnnotationHistory.maxUndoDepth)
        XCTAssertEqual(history.items.count, ScreenshotAnnotationHistory.maxUndoDepth + 6)
    }

    func testSelectionGeometryNormalizationAndHitTest() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let rect = ScreenshotSelectionGeometry.normalizedRect(
            from: CGPoint(x: 400, y: 300),
            to: CGPoint(x: 100, y: -20),
            clampedTo: bounds
        )
        XCTAssertEqual(rect, CGRect(x: 100, y: 0, width: 300, height: 300))

        XCTAssertEqual(ScreenshotSelectionGeometry.hitTestHandle(at: CGPoint(x: 102, y: 2), rect: rect), .topLeft)
        XCTAssertEqual(ScreenshotSelectionGeometry.hitTestHandle(at: CGPoint(x: 398, y: 2), rect: rect), .topRight)
        XCTAssertEqual(ScreenshotSelectionGeometry.hitTestHandle(at: CGPoint(x: 399, y: 299), rect: rect), .bottomRight)
        XCTAssertEqual(ScreenshotSelectionGeometry.hitTestHandle(at: CGPoint(x: 101, y: 299), rect: rect), .bottomLeft)
        XCTAssertEqual(ScreenshotSelectionGeometry.hitTestHandle(at: CGPoint(x: 250, y: 2), rect: rect), .top)
        XCTAssertEqual(ScreenshotSelectionGeometry.hitTestHandle(at: CGPoint(x: 250, y: 302), rect: rect), .bottom)
        XCTAssertEqual(ScreenshotSelectionGeometry.hitTestHandle(at: CGPoint(x: 100, y: 150), rect: rect), .left)
        XCTAssertEqual(ScreenshotSelectionGeometry.hitTestHandle(at: CGPoint(x: 400, y: 150), rect: rect), .right)
        XCTAssertEqual(ScreenshotSelectionGeometry.hitTestHandle(at: CGPoint(x: 250, y: 150), rect: rect), .body)
        XCTAssertNil(ScreenshotSelectionGeometry.hitTestHandle(at: CGPoint(x: 500, y: 500), rect: rect))
    }

    func testSelectionGeometryResizeAndClamping() {
        let bounds = CGRect(x: 0, y: 0, width: 500, height: 400)
        let original = CGRect(x: 100, y: 100, width: 200, height: 150)

        // Corner resize clamped to minSize
        let shrunk = ScreenshotSelectionGeometry.resizedRect(
            original,
            handle: .topLeft,
            delta: CGSize(width: 250, height: 200),
            minSize: 16,
            clampedTo: bounds
        )
        XCTAssertEqual(shrunk, CGRect(x: 284, y: 234, width: 16, height: 16))

        // Edge resize clamped to bounds
        let expanded = ScreenshotSelectionGeometry.resizedRect(
            original,
            handle: .right,
            delta: CGSize(width: 400, height: 0),
            minSize: 16,
            clampedTo: bounds
        )
        XCTAssertEqual(expanded, CGRect(x: 100, y: 100, width: 400, height: 150))

        // Body move clamped to bounds
        let moved = ScreenshotSelectionGeometry.resizedRect(
            original,
            handle: .body,
            delta: CGSize(width: 350, height: -200),
            minSize: 16,
            clampedTo: bounds
        )
        XCTAssertEqual(moved, CGRect(x: 300, y: 0, width: 200, height: 150))
    }

    func testTopMostWindowCandidateSelection() {
        let front = ScreenshotWindowCandidate(
            windowID: 10,
            ownerName: "Safari",
            title: "Docs",
            frame: CGRect(x: 100, y: 100, width: 400, height: 300)
        )
        let back = ScreenshotWindowCandidate(
            windowID: 20,
            ownerName: "Finder",
            title: "Desktop",
            frame: CGRect(x: 0, y: 0, width: 800, height: 600)
        )

        let pickedOverlap = ScreenshotWindowCandidate.topMostWindow(
            at: CGPoint(x: 200, y: 200),
            from: [front, back]
        )
        XCTAssertEqual(pickedOverlap, front)

        let pickedBackOnly = ScreenshotWindowCandidate.topMostWindow(
            at: CGPoint(x: 50, y: 50),
            from: [front, back]
        )
        XCTAssertEqual(pickedBackOnly, back)

        XCTAssertNil(ScreenshotWindowCandidate.topMostWindow(at: CGPoint(x: 900, y: 900), from: [front, back]))
    }

    func testCaptureScreenshotHotkeyAndBackwardCompatiblePreferences() throws {
        XCTAssertEqual(GlobalHotkeyAction.captureScreenshot.hotkeyID, 5)
        XCTAssertEqual(GlobalHotkeyAction.captureScreenshot.virtualKeyCode, 0)
        XCTAssertEqual(GlobalHotkeyAction.captureScreenshot.carbonModifiers, 256 | 2048)
        XCTAssertEqual(GlobalHotkeyAction.captureScreenshot.shortcutBadge, "⌥⌘A")
        XCTAssertEqual(GlobalHotkeyAction.captureScreenshot.titleKey, "settings.hotkeys.capture_screenshot")

        // Empty JSON object should decode with default hotkeyCaptureScreenshot == true
        let legacyJSON = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        XCTAssertTrue(decoded.hotkeyCaptureScreenshot)

        var custom = UserPreferences()
        custom.hotkeyCaptureScreenshot = false
        let roundTripped = try JSONDecoder().decode(UserPreferences.self, from: JSONEncoder().encode(custom))
        XCTAssertFalse(roundTripped.hotkeyCaptureScreenshot)
    }

    func testMultiMonitorOverlayCoordinateConversions() {
        let primaryMaxY: CGFloat = 1117

        // External display stacked above built-in display with negative X offset.
        let externalAbove = CGRect(x: -160, y: 1117, width: 2048, height: 1152)
        XCTAssertEqual(
            ScreenshotSelectionGeometry.screenLocalContentRect(for: externalAbove),
            CGRect(x: 0, y: 0, width: 2048, height: 1152)
        )

        // Window at top-left of externalAbove in Quartz coordinates (-160, -1152, 800, 600).
        let quartzTopWindow = CGRect(x: -160, y: -1152, width: 800, height: 600)
        let appKitTopWindow = ScreenshotSelectionGeometry.quartzToAppKitRect(
            quartzTopWindow,
            primaryScreenMaxY: primaryMaxY
        )
        XCTAssertEqual(appKitTopWindow, CGRect(x: -160, y: 1669, width: 800, height: 600))

        let flippedViewRect = ScreenshotSelectionGeometry.flippedViewRect(
            fromGlobalAppKitRect: appKitTopWindow,
            in: externalAbove
        )
        XCTAssertEqual(flippedViewRect, CGRect(x: 0, y: 0, width: 800, height: 600))

        // Round-trip selection from flipped overlay view back to global AppKit coordinates.
        let roundTrippedGlobal = ScreenshotSelectionGeometry.globalAppKitRect(
            fromFlippedViewRect: flippedViewRect,
            in: externalAbove
        )
        XCTAssertEqual(roundTrippedGlobal, appKitTopWindow)

        // External display arranged to the left and below primary display.
        let externalLeft = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(
            ScreenshotSelectionGeometry.screenLocalContentRect(for: externalLeft),
            CGRect(x: 0, y: 0, width: 1920, height: 1080)
        )
        let quartzLeftWindow = CGRect(x: -1920, y: 37, width: 500, height: 400)
        let appKitLeftWindow = ScreenshotSelectionGeometry.quartzToAppKitRect(
            quartzLeftWindow,
            primaryScreenMaxY: primaryMaxY
        )
        XCTAssertEqual(appKitLeftWindow, CGRect(x: -1920, y: 680, width: 500, height: 400))
        XCTAssertEqual(
            ScreenshotSelectionGeometry.flippedViewRect(fromGlobalAppKitRect: appKitLeftWindow, in: externalLeft),
            CGRect(x: 0, y: 0, width: 500, height: 400)
        )

        let externalBelow = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        let quartzBelowWindow = CGRect(x: 100, y: 1117, width: 500, height: 400)
        let appKitBelowWindow = ScreenshotSelectionGeometry.quartzToAppKitRect(
            quartzBelowWindow,
            primaryScreenMaxY: primaryMaxY
        )
        XCTAssertEqual(appKitBelowWindow, CGRect(x: 100, y: -400, width: 500, height: 400))
        XCTAssertEqual(
            ScreenshotSelectionGeometry.flippedViewRect(fromGlobalAppKitRect: appKitBelowWindow, in: externalBelow),
            CGRect(x: 100, y: 0, width: 500, height: 400)
        )
        XCTAssertEqual(
            ScreenshotSelectionGeometry.globalAppKitRect(
                fromFlippedViewRect: CGRect(x: 100, y: 0, width: 500, height: 400),
                in: externalBelow
            ),
            appKitBelowWindow
        )
    }
}

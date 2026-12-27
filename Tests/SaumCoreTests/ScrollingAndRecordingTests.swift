import CoreGraphics
import Foundation
import XCTest
@testable import SaumCore

final class ScrollingAndRecordingTests: XCTestCase {
    func testDiscardRequiresConfirmationForBothLiveAndPausedRecording() {
        XCTAssertFalse(ScreenRecordingStatus.idle.hasUnsavedRecording)
        XCTAssertTrue(ScreenRecordingStatus.recording.hasUnsavedRecording)
        XCTAssertTrue(ScreenRecordingStatus.paused.hasUnsavedRecording)
        XCTAssertFalse(ScreenRecordingStatus.finalizing.hasUnsavedRecording)
    }

    func testRecordingConfigurationControlsSystemAudioCapture() {
        XCTAssertTrue(ScreenRecordingConfiguration().capturesSystemAudio)
        XCTAssertTrue(ScreenRecordingConfiguration(capturesSystemAudio: true).capturesSystemAudio)
        XCTAssertFalse(ScreenRecordingConfiguration(capturesSystemAudio: false).capturesSystemAudio)
    }

    func testPixelAlignmentUsesBackingPixelBoundariesBeforeEvenEncodingSize() {
        let selection = CGRect(x: 0.25, y: 1.25, width: 100.25, height: 50.25)
        let cropped = ScreenRecordingConfiguration.pixelAlignedRect(selection, scaleX: 2, scaleY: 2)
        XCTAssertEqual(cropped, CGRect(x: 0, y: 2, width: 201, height: 101))
        let region = ScreenRecordingRegion(
            displayID: 1,
            displayLocalPointRect: selection,
            globalAppKitRect: .zero,
            backingScale: 2
        )
        XCTAssertEqual(region.pixelAlignedSourceRect, CGRect(x: 0, y: 1, width: 100.5, height: 50.5))
        XCTAssertEqual(region.pixelSize, cropped.size)
        XCTAssertEqual(region.evenPixelSize, CGSize(width: 202, height: 102))
    }

    func testRecordingFailureUsesTypedLocalizedReasons() {
        let failure: ScreenRecordingError = .writerNotRecording
        for language in [AppLanguage.en, .zhHans] {
            XCTAssertEqual(failure.localizedMessage(language: language), L10n.string("screenshot.recording.error.writer_not_recording", language: language))
            XCTAssertEqual(ScreenRecordingError.exportFailed("").localizedMessage(language: language),
                           L10n.string("screenshot.recording.save_failed", language: language))
        }
        XCTAssertNotEqual(failure, .writerStopped)
    }

    func testFrameSignatureUsesNarrowGrayscaleAndPrefixVariation() throws {
        let image = try makeImage(width: 5120, height: 32) { x, y in
            let value = UInt8((x < 5000 ? y * 5 : 240) % 256)
            return (value, value, value)
        }
        let signature = try XCTUnwrap(FrameSignature(image: image, ignoredRightPixels: 36))
        XCTAssertEqual(signature.columns, 256)
        XCTAssertEqual(signature.luma.count, 256 * 32)
        XCTAssertEqual(signature.rowVariationPrefix.count, 33)
        XCTAssertEqual(signature.rowProjections.count, 32)
        XCTAssertEqual(signature.luma[0], 0)
        XCTAssertEqual(signature.luma[31 * signature.columns], 155)

        var expectedDifference = 0
        for row in 4..<11 {
            for column in 0..<signature.columns {
                expectedDifference += abs(
                    Int(signature.luma[row * signature.columns + column]) -
                        Int(signature.luma[(row - 1) * signature.columns + column])
                )
            }
        }
        XCTAssertEqual(
            signature.rowVariationPrefix[10] - signature.rowVariationPrefix[3],
            expectedDifference
        )
    }

    func testRecordingSourceRectPreservesInteriorSelection() {
        let rect = CGRect(x: 12.5, y: 20, width: 300, height: 150)
        XCTAssertEqual(
            ScreenRecordingConfiguration.clampedSourceRect(rect, displaySize: CGSize(width: 1440, height: 900)),
            rect
        )
    }

    func testRecordingSourceRectIntersectsRoundedEdgeOverflow() {
        XCTAssertEqual(
            ScreenRecordingConfiguration.clampedSourceRect(
                CGRect(x: 100, y: 200, width: 1341, height: 701),
                displaySize: CGSize(width: 1440, height: 900)
            ),
            CGRect(x: 100, y: 200, width: 1340, height: 700)
        )
    }

    func testRecordingSourceRectClampsNegativeAndOutsideOrigins() {
        let displaySize = CGSize(width: 1440, height: 900)
        XCTAssertEqual(
            ScreenRecordingConfiguration.clampedSourceRect(CGRect(x: -10, y: -20, width: 100, height: 80), displaySize: displaySize),
            CGRect(x: 0, y: 0, width: 90, height: 60)
        )
        XCTAssertEqual(
            ScreenRecordingConfiguration.clampedSourceRect(CGRect(x: 1500, y: 950, width: 100, height: 80), displaySize: displaySize),
            CGRect(x: 1438, y: 898, width: 2, height: 2)
        )
    }

    func testRecordingSourceRectSanitizesNonFiniteInputsAndInvalidDisplaySize() {
        let displaySize = CGSize(width: 1440, height: 900)
        for invalid in [CGFloat.nan, .infinity, -.infinity] {
            let rect = CGRect(x: invalid, y: invalid, width: invalid, height: invalid)
            XCTAssertEqual(
                ScreenRecordingConfiguration.clampedSourceRect(rect, displaySize: displaySize),
                CGRect(x: 0, y: 0, width: 2, height: 2)
            )
            XCTAssertEqual(
                ScreenRecordingConfiguration.clampedSourceRect(rect, displaySize: CGSize(width: invalid, height: invalid)),
                CGRect(x: 0, y: 0, width: 2, height: 2)
            )
        }
        for invalidSize in [CGSize.zero, CGSize(width: -1, height: 900), CGSize(width: 1440, height: CGFloat.nan)] {
            XCTAssertEqual(
                ScreenRecordingConfiguration.clampedSourceRect(CGRect(x: 10, y: 20, width: 30, height: 40), displaySize: invalidSize),
                CGRect(x: 10, y: 20, width: 30, height: 40)
            )
        }
        XCTAssertEqual(
            ScreenRecordingConfiguration.clampedSourceRect(.null, displaySize: displaySize),
            CGRect(x: 0, y: 0, width: 2, height: 2)
        )
        XCTAssertEqual(ScreenRecordingConfiguration.clampedSourceRect(.infinite, displaySize: displaySize), CGRect(origin: .zero, size: displaySize))
    }

    func testRecordingSourceRectExpandsTinyAndEmptySelectionsWithinDisplay() {
        let displaySize = CGSize(width: 1440, height: 900)
        for rect in [.zero, CGRect(x: 1439, y: 899, width: 0.25, height: 0.5), CGRect(x: 1439, y: 899, width: -10, height: -20)] {
            let clamped = ScreenRecordingConfiguration.clampedSourceRect(rect, displaySize: displaySize)
            XCTAssertEqual(clamped.size, CGSize(width: 2, height: 2))
            XCTAssertTrue(CGRect(origin: .zero, size: displaySize).contains(clamped))
        }
        XCTAssertEqual(
            ScreenRecordingConfiguration.clampedSourceRect(.zero, displaySize: CGSize(width: 1, height: 0.5)),
            CGRect(x: 0, y: 0, width: 1, height: 0.5)
        )
    }

    func testRecordingValuesOutsideIntegerRangeUseSafeDefaults() {
        for value: Double in [.nan, .infinity, -.infinity, .greatestFiniteMagnitude, -.greatestFiniteMagnitude, Double(Int.max)] {
            XCTAssertEqual(ScreenRecordingConfiguration.evenPixelDimension(value), 2)
            XCTAssertEqual(ScreenRecordingConfiguration.formatElapsed(value), "00:00")
        }
        XCTAssertEqual(ScreenRecordingConfiguration.formatElapsed(65.99), "01:05")
        XCTAssertEqual(ScreenRecordingConfiguration.formatElapsed(3_600.0 * 3_000_000_000), "3000000000:00:00")
    }

    func testRecordingRegionSizingBitrateDurationAndFilenames() {
        let oddAtTwoX = ScreenRecordingRegion(
            displayID: 1,
            displayLocalPointRect: CGRect(x: 0, y: 0, width: 101, height: 51),
            globalAppKitRect: .zero,
            backingScale: 2
        )
        XCTAssertEqual(oddAtTwoX.evenPixelSize, CGSize(width: 202, height: 102))
        let oddAtOneX = ScreenRecordingRegion(
            displayID: 1,
            displayLocalPointRect: CGRect(x: 0, y: 0, width: 101, height: 51),
            globalAppKitRect: .zero,
            backingScale: 1
        )
        XCTAssertEqual(oddAtOneX.evenPixelSize, CGSize(width: 102, height: 52))
        XCTAssertEqual(ScreenRecordingConfiguration.evenPixelDimension(0), 2)
        XCTAssertEqual(ScreenRecordingConfiguration.evenPixelDimension(3.1), 4)

        XCTAssertEqual(ScreenRecordingConfiguration.recommendedVideoBitrate(pixelWidth: 1, pixelHeight: 1), 2_000_000)
        XCTAssertEqual(ScreenRecordingConfiguration.recommendedVideoBitrate(pixelWidth: 20_000, pixelHeight: 20_000), 20_000_000)
        XCTAssertTrue((2_000_000...20_000_000).contains(
            ScreenRecordingConfiguration.recommendedVideoBitrate(pixelWidth: 1920, pixelHeight: 1080)
        ))

        XCTAssertEqual(ScreenRecordingConfiguration.formatElapsed(0), "00:00")
        XCTAssertEqual(ScreenRecordingConfiguration.formatElapsed(65), "01:05")
        XCTAssertEqual(ScreenRecordingConfiguration.formatElapsed(3661), "1:01:01")

        let date = Date(timeIntervalSince1970: 0)
        let utc = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(
            ScreenRecordingConfiguration.defaultFilename(now: date, timeZone: utc),
            "Saum_Recording_19700101_000000.mp4"
        )
        XCTAssertEqual(
            ScreenRecordingConfiguration.defaultScrollingScreenshotFilename(now: date, timeZone: utc),
            "Saum_LongScreenshot_19700101_000000.png"
        )
        XCTAssertEqual(
            ScreenRecordingConfiguration.collisionFreeRecordingFilename(defaultFilename: "capture.mp4") {
                ["capture.mp4", "capture_2.mp4"].contains($0)
            },
            "capture_3.mp4"
        )
    }

    func testOverlappingFramesPreserveTopToBottomImageContinuity() throws {
        var stitcher = ScrollingScreenshotStitcher()
        XCTAssertEqual(stitcher.append(try patternFrame(startY: 0)), .initial(pixelWidth: 160, pixelHeight: 200))
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 60)),
            .appended(deltaPixels: 60, totalWidth: 160, totalHeight: 260, frameCount: 2)
        )
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 140)),
            .appended(deltaPixels: 80, totalWidth: 160, totalHeight: 340, frameCount: 3)
        )

        let stitched = try XCTUnwrap(stitcher.finalize())
        XCTAssertEqual(stitched.height, 340)
        for point in [(x: 40, y: 10), (x: 80, y: 170), (x: 120, y: 330)] {
            let actual = try rgb(stitched, x: point.x, y: point.y)
            let expected = try expectedRGB(x: point.x, y: point.y)
            XCTAssertEqual([actual.0, actual.1, actual.2], [expected.0, expected.1, expected.2])
        }
    }

    func testLargeStepScrollKeepsExpectedHeightAndPixels() throws {
        var stitcher = ScrollingScreenshotStitcher()
        _ = stitcher.append(try makeImage(height: 600) { x, y in hashedRGB(x: x, y: y) })
        XCTAssertEqual(
            stitcher.append(try makeImage(height: 600) { x, y in hashedRGB(x: x, y: y + 400) }),
            .appended(deltaPixels: 400, totalWidth: 160, totalHeight: 1_000, frameCount: 2)
        )
        let stitched = try XCTUnwrap(stitcher.finalize())
        XCTAssertEqual(stitched.height, 1_000)
        for y in [20, 500, 900] {
            let actual = try rgb(stitched, x: 40, y: y)
            let expected = hashedRGB(x: 40, y: y)
            XCTAssertEqual([actual.0, actual.1, actual.2], [expected.0, expected.1, expected.2])
        }
    }

    func testRepeatedRowsStillAppendAndStaticFramesDoNotGrow() throws {
        let repeatedFrame = try makeImage { x, y in repeatedContentRGB(x: x, y: y) }
        var stitcher = ScrollingScreenshotStitcher()
        _ = stitcher.append(repeatedFrame)
        XCTAssertEqual(
            stitcher.append(try makeImage { x, y in repeatedContentRGB(x: x, y: y + 60) }),
            .appended(deltaPixels: 60, totalWidth: 160, totalHeight: 260, frameCount: 2)
        )
        XCTAssertEqual(try XCTUnwrap(stitcher.finalize()).height, 260)

        var staticStitcher = ScrollingScreenshotStitcher()
        _ = staticStitcher.append(repeatedFrame)
        XCTAssertEqual(staticStitcher.append(repeatedFrame), .unchanged(consecutiveUnchanged: 1))
        XCTAssertEqual(staticStitcher.totalPixelHeight, 200)
    }

    func testUnchangedFramesReachBottomWithoutGrowing() throws {
        let frame = try patternFrame(startY: 0)
        var stitcher = ScrollingScreenshotStitcher()
        _ = stitcher.append(frame)
        for count in 1...3 {
            XCTAssertEqual(stitcher.append(frame), .unchanged(consecutiveUnchanged: count))
            XCTAssertEqual(stitcher.totalPixelHeight, 200)
        }
        XCTAssertTrue(stitcher.hasReachedBottom)
    }

    func testScrollbarChangesDoNotBreakOverlapMatching() throws {
        var stitcher = ScrollingScreenshotStitcher()
        _ = stitcher.append(try patternFrame(startY: 0))
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 60, scrollbarVariant: 1)),
            .appended(deltaPixels: 60, totalWidth: 160, totalHeight: 260, frameCount: 2)
        )
    }

    func testStickyTopHeaderDoesNotBreakOverlapMatching() throws {
        var stitcher = ScrollingScreenshotStitcher()
        _ = stitcher.append(try patternFrame(startY: 0, stickyHeader: true))
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 60, stickyHeader: true)),
            .appended(deltaPixels: 60, totalWidth: 160, totalHeight: 260, frameCount: 2)
        )
    }

    func testFloatingBottomButtonDoesNotRepeatInStitchedInterior() throws {
        var stitcher = ScrollingScreenshotStitcher()
        // Frames 0 and 1 have a bright red floating scroll-to-bottom pill centered near y = 166..182.
        // Final frame 2 reaches the bottom so the floating pill disappears.
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 0, floatingBottomButton: true)),
            .initial(pixelWidth: 160, pixelHeight: 200)
        )
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 60, floatingBottomButton: true)),
            .appended(deltaPixels: 60, totalWidth: 160, totalHeight: 260, frameCount: 2)
        )
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 120, floatingBottomButton: false)),
            .appended(deltaPixels: 60, totalWidth: 160, totalHeight: 320, frameCount: 3)
        )

        let stitched = try XCTUnwrap(stitcher.finalize())
        XCTAssertEqual(stitched.height, 320)
        // Sampling the center column where the floating button hovered in frames 0 (y=174) and 1 (y=234)
        // must reveal the underlying scrolling content, NOT the red (255, 0, 0) floating button.
        for sampleY in [174, 234, 294] {
            let actual = try rgb(stitched, x: 80, y: sampleY)
            let expected = try expectedRGB(x: 80, y: sampleY)
            XCTAssertEqual([actual.0, actual.1, actual.2], [expected.0, expected.1, expected.2])
        }
    }

    func testHeightLimitClampsAndStopsFurtherFrames() throws {
        var stitcher = ScrollingScreenshotStitcher(configuration: ScrollingStitchConfiguration(maxTotalHeightPixels: 280))
        _ = stitcher.append(try patternFrame(startY: 0))
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 60)),
            .appended(deltaPixels: 60, totalWidth: 160, totalHeight: 260, frameCount: 2)
        )
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 140)),
            .appended(deltaPixels: 20, totalWidth: 160, totalHeight: 280, frameCount: 3)
        )
        XCTAssertTrue(stitcher.hasReachedHeightLimit)
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 220)),
            .heightLimitReached(totalWidth: 160, totalHeight: 280)
        )
        let stitched = try XCTUnwrap(stitcher.finalize())
        XCTAssertEqual(stitched.height, 280)
    }

    func testLiveBufferBudgetStopsBeforeConfiguredHeightCap() throws {
        var stitcher = ScrollingScreenshotStitcher(configuration: ScrollingStitchConfiguration(
            maxTotalHeightPixels: 24_000,
            maxLiveBufferBytes: 512_000
        ))
        _ = stitcher.append(try patternFrame(startY: 0))
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 60)),
            .appended(deltaPixels: 60, totalWidth: 160, totalHeight: 260, frameCount: 2)
        )
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 140)),
            .appended(deltaPixels: 40, totalWidth: 160, totalHeight: 300, frameCount: 3)
        )
        XCTAssertTrue(stitcher.hasReachedHeightLimit)
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 220)),
            .memoryLimitReached(totalWidth: 160, totalHeight: 300)
        )
        XCTAssertEqual(try XCTUnwrap(stitcher.finalize()).height, 300)
    }

    func testLargeScrollUsesPreviousFrameBridgeAboveStickyHeader() throws {
        var stitcher = ScrollingScreenshotStitcher()
        _ = stitcher.append(try patternFrame(startY: 0, stickyHeader: true))
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 132, stickyHeader: true)),
            .appended(deltaPixels: 132, totalWidth: 160, totalHeight: 332, frameCount: 2)
        )
        let stitched = try XCTUnwrap(stitcher.finalize())
        XCTAssertEqual(stitched.height, 332)
        for sampleY in [151, 152, 159, 160, 168, 200, 331] {
            let actual = try rgb(stitched, x: 80, y: sampleY)
            let expected = rgbValues(x: 80, y: sampleY)
            XCTAssertEqual([actual.0, actual.1, actual.2], [expected.0, expected.1, expected.2])
        }
    }

    func testFrameLimitStopsAppending() throws {
        var stitcher = ScrollingScreenshotStitcher(configuration: ScrollingStitchConfiguration(maxFrames: 2))
        _ = stitcher.append(try patternFrame(startY: 0))
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 60)),
            .appended(deltaPixels: 60, totalWidth: 160, totalHeight: 260, frameCount: 2)
        )
        XCTAssertTrue(stitcher.hasReachedHeightLimit)
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 120)),
            .heightLimitReached(totalWidth: 160, totalHeight: 260)
        )
        XCTAssertEqual(stitcher.frameCount, 2)
        XCTAssertEqual(try XCTUnwrap(stitcher.finalize()).height, 260)
    }

    func testDimensionMismatchIsRejected() throws {
        var stitcher = ScrollingScreenshotStitcher()
        _ = stitcher.append(try patternFrame(startY: 0))
        let narrowerFrame = try makeImage(width: 120) { x, y in rgbValues(x: x, y: y + 60) }
        XCTAssertEqual(stitcher.append(narrowerFrame), .rejectedOverlap)
        let shorterFrame = try makeImage(height: 160) { x, y in rgbValues(x: x, y: y + 60) }
        XCTAssertEqual(stitcher.append(shorterFrame), .rejectedOverlap)
        XCTAssertEqual(stitcher.frameCount, 1)
        XCTAssertEqual(try XCTUnwrap(stitcher.finalize()).height, 200)
    }

    func testEmptyFinalizeReturnsNil() {
        let stitcher = ScrollingScreenshotStitcher()
        XCTAssertNil(stitcher.finalize())
    }

    func testResetAllowsCleanReuse() throws {
        var stitcher = ScrollingScreenshotStitcher(configuration: ScrollingStitchConfiguration(maxFrames: 2))
        _ = stitcher.append(try patternFrame(startY: 0))
        _ = stitcher.append(try patternFrame(startY: 60))
        XCTAssertTrue(stitcher.hasReachedHeightLimit)
        stitcher.reset()
        XCTAssertEqual(stitcher.frameCount, 0)
        XCTAssertEqual(stitcher.totalPixelWidth, 0)
        XCTAssertEqual(stitcher.totalPixelHeight, 0)
        XCTAssertEqual(stitcher.consecutiveUnchangedCount, 0)
        XCTAssertFalse(stitcher.hasReachedHeightLimit)
        XCTAssertFalse(stitcher.hasReachedBottom)
        XCTAssertNil(stitcher.finalize())
        XCTAssertEqual(
            stitcher.append(try patternFrame(startY: 300)),
            .initial(pixelWidth: 160, pixelHeight: 200)
        )
        XCTAssertEqual(try XCTUnwrap(stitcher.finalize()).height, 200)
    }

    func testRecordingFilenamePreservesUnusedDefaultAndChoosesFirstGap() {
        let filename = "Saum_Recording_19700101_000000.mp4"
        XCTAssertEqual(
            ScreenRecordingConfiguration.collisionFreeRecordingFilename(defaultFilename: filename) { _ in false },
            filename
        )
        XCTAssertEqual(
            ScreenRecordingConfiguration.collisionFreeRecordingFilename(defaultFilename: filename) { $0 == filename },
            "Saum_Recording_19700101_000000_2.mp4"
        )
        XCTAssertEqual(
            ScreenRecordingConfiguration.collisionFreeRecordingFilename(defaultFilename: filename) {
                [filename, "Saum_Recording_19700101_000000_3.mp4"].contains($0)
            },
            "Saum_Recording_19700101_000000_2.mp4"
        )
    }

    func testRecordingFilenameFallsBackToShortUUIDAfterNumericSuffixes() {
        let filename = "capture.mp4"
        let existing = Set([filename] + (2...999).map { "capture_\($0).mp4" })
        var uuidAttempts = 0
        let chosen = ScreenRecordingConfiguration.collisionFreeRecordingFilename(defaultFilename: filename) { candidate in
            if existing.contains(candidate) { return true }
            uuidAttempts += 1
            return uuidAttempts == 1
        }
        XCTAssertEqual(uuidAttempts, 2)
        XCTAssertFalse(existing.contains(chosen))
        XCTAssertTrue(chosen.hasPrefix("capture_"))
        XCTAssertTrue(chosen.hasSuffix(".mp4"))
        XCTAssertEqual(chosen.count, "capture_".count + 8 + ".mp4".count)
    }

    func testUnrelatedPatternIsRejected() throws {
        var stitcher = ScrollingScreenshotStitcher()
        _ = stitcher.append(try patternFrame(startY: 0))
        XCTAssertEqual(stitcher.append(try unrelatedFrame()), .rejectedOverlap)
    }

    func testSaveRecordingCopyPreservesSourceForSamePathSymlinkAndHardlink() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let payload = Data("recording-bytes-same-file".utf8)
        let sourceURL = directory.appendingPathComponent("recording.mp4")
        try payload.write(to: sourceURL)

        let symlinkURL = directory.appendingPathComponent("recording-symlink.mp4")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: sourceURL)

        let hardlinkURL = directory.appendingPathComponent("recording-hardlink.mp4")
        try FileManager.default.linkItem(at: sourceURL, to: hardlinkURL)

        try ScreenRecordingConfiguration.saveRecordingCopy(from: sourceURL, to: sourceURL)
        try ScreenRecordingConfiguration.saveRecordingCopy(from: sourceURL, to: symlinkURL)
        try ScreenRecordingConfiguration.saveRecordingCopy(from: sourceURL, to: hardlinkURL)

        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceURL.path))
        XCTAssertEqual(try Data(contentsOf: sourceURL), payload)
        XCTAssertEqual(try Data(contentsOf: symlinkURL), payload)
        XCTAssertEqual(try Data(contentsOf: hardlinkURL), payload)
    }

    func testSaveRecordingCopyCopiesToNewDestinationAndOverwritesExistingDistinctFile() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourcePayload = Data("fresh-recording-payload".utf8)
        let sourceURL = directory.appendingPathComponent("source.mp4")
        try sourcePayload.write(to: sourceURL)

        let newDestinationURL = directory.appendingPathComponent("copied.mp4")
        try ScreenRecordingConfiguration.saveRecordingCopy(from: sourceURL, to: newDestinationURL)
        XCTAssertEqual(try Data(contentsOf: newDestinationURL), sourcePayload)
        XCTAssertEqual(try Data(contentsOf: sourceURL), sourcePayload)

        let existingDestinationURL = directory.appendingPathComponent("existing.mp4")
        try Data("old-contents".utf8).write(to: existingDestinationURL)

        try ScreenRecordingConfiguration.saveRecordingCopy(from: sourceURL, to: existingDestinationURL)
        XCTAssertEqual(try Data(contentsOf: existingDestinationURL), sourcePayload)
        XCTAssertEqual(try Data(contentsOf: sourceURL), sourcePayload)
    }

    func testSaveRecordingCopyMissingSourceThrowsWithoutDeletingDestination() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let missingSourceURL = directory.appendingPathComponent("missing.mp4")
        let destinationPayload = Data("keep-me-intact".utf8)
        let destinationURL = directory.appendingPathComponent("existing.mp4")
        try destinationPayload.write(to: destinationURL)

        XCTAssertThrowsError(
            try ScreenRecordingConfiguration.saveRecordingCopy(from: missingSourceURL, to: destinationURL)
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: destinationURL.path))
        XCTAssertEqual(try Data(contentsOf: destinationURL), destinationPayload)
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("saum-recording-copy-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func patternFrame(
        startY: Int,
        scrollbarVariant: Int = 0,
        stickyHeader: Bool = false,
        floatingBottomButton: Bool = false,
        height: Int = 200
    ) throws -> CGImage {
        try makeImage(height: height) { x, y in
            if stickyHeader, y < 24 {
                return rgbValues(x: x, y: 7)
            }
            if floatingBottomButton, (72...88).contains(x), (166...182).contains(y) {
                return (255, 0, 0)
            }
            if scrollbarVariant > 0, x >= 136 {
                let value = UInt8((x + y * scrollbarVariant) % 256)
                return (value, 255 - value, value / 2)
            }
            return rgbValues(x: x, y: startY + y)
        }
    }

    private func unrelatedFrame() throws -> CGImage {
        try makeImage { x, y in
            let value = UInt8((x * 17 + y * 29 + 113) % 256)
            return (value, value &* 3, value ^ 0xA5)
        }
    }

    private func makeImage(
        width: Int = 160,
        height: Int = 200,
        color: (Int, Int) -> (UInt8, UInt8, UInt8)
    ) throws -> CGImage {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let (red, green, blue) = color(x, y)
                let offset = (y * width + x) * 4
                data[offset] = red
                data[offset + 1] = green
                data[offset + 2] = blue
                data[offset + 3] = 255
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func repeatedContentRGB(x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
        if y % 101 < 5 {
            return (UInt8(240 - x % 16), UInt8(x % 32), UInt8(200 + x % 32))
        }
        let value = UInt8((y % 32) * 7)
        return (value, UInt8((Int(value) + x) % 256), UInt8((Int(value) + x * 3) % 256))
    }

    private func hashedRGB(x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
        let value = (y * 7_919 + x * 104_729 + y * x * 31) % 65_521
        return (UInt8(value % 256), UInt8((value / 7) % 256), UInt8((value / 29) % 256))
    }

    private func rgbValues(x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
        let red = UInt8((x * 11 + y * 3) % 256)
        let green = UInt8((x * 5 + y * 13) % 256)
        let blue = UInt8((x * 19 + y * 7) % 256)
        return (red, green, blue)
    }

    private func expectedRGB(x: Int, y: Int) throws -> (UInt8, UInt8, UInt8) {
        let (red, green, blue) = rgbValues(x: x, y: y)
        return (red, green, blue)
    }

    private func rgb(_ image: CGImage, x: Int, y: Int) throws -> (UInt8, UInt8, UInt8) {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: image.width * 4,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let offset = (y * image.width + x) * 4
        return (data[offset], data[offset + 1], data[offset + 2])
    }
}

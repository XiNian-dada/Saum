import CoreGraphics
import Foundation
import SaumCore
import XCTest

final class GIFExportPolicyTests: XCTestCase {
    func testLandscapeAndPortraitSizingPreserveAspectRatio() throws {
        let landscape = try XCTUnwrap(GIFExportPolicy.plan(
            durationSeconds: 2,
            naturalSize: CGSize(width: 1_920, height: 1_080)
        ))
        XCTAssertEqual(landscape.outputPixelSize, CGSize(width: 960, height: 540))

        let portrait = try XCTUnwrap(GIFExportPolicy.plan(
            durationSeconds: 2,
            naturalSize: CGSize(width: 1_080, height: 1_920)
        ))
        XCTAssertEqual(portrait.outputPixelSize, CGSize(width: 540, height: 960))
    }

    func testDimensionsStayEvenAndNeverUpscale() throws {
        let scaled = try XCTUnwrap(GIFExportPolicy.plan(
            durationSeconds: 1,
            naturalSize: CGSize(width: 1_001, height: 501),
            maxDimension: 800
        ))
        XCTAssertTrue(Int(scaled.outputPixelSize.width).isMultiple(of: 2))
        XCTAssertTrue(Int(scaled.outputPixelSize.height).isMultiple(of: 2))
        XCTAssertLessThanOrEqual(scaled.outputPixelSize.width, 1_001)
        XCTAssertLessThanOrEqual(scaled.outputPixelSize.height, 501)

        let small = try XCTUnwrap(GIFExportPolicy.plan(
            durationSeconds: 1,
            naturalSize: CGSize(width: 320, height: 180)
        ))
        XCTAssertEqual(small.outputPixelSize, CGSize(width: 320, height: 180))
    }

    func testFrameCountAndDurationAreCapped() throws {
        let plan = try XCTUnwrap(GIFExportPolicy.plan(
            durationSeconds: 60,
            naturalSize: CGSize(width: 640, height: 480)
        ))
        XCTAssertEqual(plan.frameTimestamps.count, 240)
        XCTAssertLessThan(plan.frameTimestamps.last ?? 0, 20)
        XCTAssertEqual(plan.frameDelaySeconds, 1.0 / 12.0)
        XCTAssertTrue(plan.wasTrimmedToCap)

        let frameLimited = try XCTUnwrap(GIFExportPolicy.plan(
            durationSeconds: 10,
            naturalSize: CGSize(width: 640, height: 480),
            maxFrames: 5
        ))
        XCTAssertEqual(frameLimited.frameTimestamps.count, 5)
        XCTAssertTrue(frameLimited.wasTrimmedToCap)
    }

    func testTrimmedPlanKeepsUniformSourceTimeAxis() throws {
        let plan = try XCTUnwrap(GIFExportPolicy.plan(
            durationSeconds: 60,
            naturalSize: CGSize(width: 640, height: 480)
        ))
        XCTAssertTrue(plan.wasTrimmedToCap)
        XCTAssertEqual(plan.frameTimestamps.first, 0)
        XCTAssertEqual(try XCTUnwrap(plan.frameTimestamps.last), 239.0 / 12.0, accuracy: 0.000_001)
        let retained = [plan.frameTimestamps[2], plan.frameTimestamps[6], plan.frameTimestamps[235]]
        let first = plan.encodedDelay(from: 0, until: retained[1])
        let middle = plan.encodedDelay(from: retained[1], until: retained[2])
        let last = plan.encodedDelay(from: retained[2], until: nil)
        XCTAssertEqual(first, 0.50, accuracy: 0.000_001)
        XCTAssertEqual(middle, 19.08, accuracy: 0.000_001)
        XCTAssertEqual(last, 0.42, accuracy: 0.000_001)
        XCTAssertEqual(first + middle + last, 20, accuracy: 0.000_001)
        XCTAssertEqual(plan.encodedDelay(from: 0, until: nil), 20, accuracy: 0.000_001)
    }

    func testExtremeRatesCannotOverflowOrAllocateUnboundedTimestamps() throws {
        let plan = try XCTUnwrap(GIFExportPolicy.plan(
            durationSeconds: .greatestFiniteMagnitude,
            naturalSize: CGSize(width: 640, height: 480), targetFPS: .max, maxFrames: .max
        ))
        XCTAssertEqual(plan.frameTimestamps.count, GIFExportPolicy.maxFrames)
        XCTAssertTrue(plan.wasTrimmedToCap)
        XCTAssertNil(GIFExportPolicy.plan(
            durationSeconds: 1, naturalSize: CGSize(width: CGFloat(Int.max), height: 300), maxDimension: .max
        ))
    }

    func testInvalidInputsReturnNil() {
        XCTAssertNil(GIFExportPolicy.plan(durationSeconds: 0, naturalSize: CGSize(width: 100, height: 100)))
        XCTAssertNil(GIFExportPolicy.plan(durationSeconds: .infinity, naturalSize: CGSize(width: 100, height: 100)))
        XCTAssertNil(GIFExportPolicy.plan(durationSeconds: 1, naturalSize: CGSize(width: CGFloat.nan, height: 100)))
        XCTAssertNil(GIFExportPolicy.plan(durationSeconds: 1, naturalSize: CGSize(width: 1, height: 100)))
    }

    func testSupportedVideoExtensionsAreCaseInsensitive() {
        XCTAssertTrue(GIFExportPolicy.isSupportedVideoExtension("mp4"))
        XCTAssertTrue(GIFExportPolicy.isSupportedVideoExtension("MOV"))
        XCTAssertTrue(GIFExportPolicy.isSupportedVideoExtension("m4v"))
        XCTAssertFalse(GIFExportPolicy.isSupportedVideoExtension("gif"))
        XCTAssertFalse(GIFExportPolicy.isSupportedVideoExtension("movx"))
    }

    func testDestinationUsesFirstAvailableSiblingName() {
        let source = URL(fileURLWithPath: "/tmp/capture.mov")
        let occupied = ["capture.gif", "capture_2.gif"]
        let destination = GIFExportPolicy.collisionFreeGIFDestination(for: source) {
            occupied.contains($0.lastPathComponent)
        }
        XCTAssertEqual(destination, URL(fileURLWithPath: "/tmp/capture_3.gif"))
    }
}

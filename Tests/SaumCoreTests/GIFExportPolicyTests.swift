import CoreGraphics
import Foundation
import SaumCore
import Testing

struct GIFExportPolicyTests {
    @Test func landscapeAndPortraitSizingPreserveAspectRatio() throws {
        let landscape = try #require(GIFExportPolicy.plan(
            durationSeconds: 2,
            naturalSize: CGSize(width: 1_920, height: 1_080)
        ))
        #expect(landscape.outputPixelSize == CGSize(width: 960, height: 540))

        let portrait = try #require(GIFExportPolicy.plan(
            durationSeconds: 2,
            naturalSize: CGSize(width: 1_080, height: 1_920)
        ))
        #expect(portrait.outputPixelSize == CGSize(width: 540, height: 960))
    }

    @Test func dimensionsStayEvenAndNeverUpscale() throws {
        let scaled = try #require(GIFExportPolicy.plan(
            durationSeconds: 1,
            naturalSize: CGSize(width: 1_001, height: 501),
            maxDimension: 800
        ))
        #expect(Int(scaled.outputPixelSize.width).isMultiple(of: 2))
        #expect(Int(scaled.outputPixelSize.height).isMultiple(of: 2))
        #expect(scaled.outputPixelSize.width <= 1_001)
        #expect(scaled.outputPixelSize.height <= 501)

        let small = try #require(GIFExportPolicy.plan(durationSeconds: 1, naturalSize: CGSize(width: 320, height: 180)))
        #expect(small.outputPixelSize == CGSize(width: 320, height: 180))
    }

    @Test func frameCountAndDurationAreCapped() throws {
        let plan = try #require(GIFExportPolicy.plan(
            durationSeconds: 60,
            naturalSize: CGSize(width: 640, height: 480)
        ))
        #expect(plan.frameTimestamps.count == 240)
        #expect(plan.frameTimestamps.last ?? 0 < 20)
        #expect(plan.frameDelaySeconds == 1.0 / 12.0)
        #expect(plan.wasTrimmedToCap)

        let frameLimited = try #require(GIFExportPolicy.plan(
            durationSeconds: 10,
            naturalSize: CGSize(width: 640, height: 480),
            maxFrames: 5
        ))
        #expect(frameLimited.frameTimestamps.count == 5)
        #expect(frameLimited.wasTrimmedToCap)
    }

    @Test func invalidInputsReturnNil() {
        #expect(GIFExportPolicy.plan(durationSeconds: 0, naturalSize: CGSize(width: 100, height: 100)) == nil)
        #expect(GIFExportPolicy.plan(durationSeconds: .infinity, naturalSize: CGSize(width: 100, height: 100)) == nil)
        #expect(GIFExportPolicy.plan(durationSeconds: 1, naturalSize: CGSize(width: CGFloat.nan, height: 100)) == nil)
        #expect(GIFExportPolicy.plan(durationSeconds: 1, naturalSize: CGSize(width: 1, height: 100)) == nil)
    }

    @Test func supportedVideoExtensionsAreCaseInsensitive() {
        #expect(GIFExportPolicy.isSupportedVideoExtension("mp4"))
        #expect(GIFExportPolicy.isSupportedVideoExtension("MOV"))
        #expect(GIFExportPolicy.isSupportedVideoExtension("m4v"))
        #expect(!GIFExportPolicy.isSupportedVideoExtension("gif"))
        #expect(!GIFExportPolicy.isSupportedVideoExtension("movx"))
    }

    @Test func destinationUsesFirstAvailableSiblingName() {
        let source = URL(fileURLWithPath: "/tmp/capture.mov")
        let occupied = ["capture.gif", "capture_2.gif"]
        let destination = GIFExportPolicy.collisionFreeGIFDestination(for: source) {
            occupied.contains($0.lastPathComponent)
        }
        #expect(destination == URL(fileURLWithPath: "/tmp/capture_3.gif"))
    }
}

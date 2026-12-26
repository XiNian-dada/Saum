import CoreGraphics
import Foundation
import XCTest
@testable import SaumCore

final class ScrollingScreenshotStitcherMemoryTests: XCTestCase {
    func testWideFramesReserveSourceStripsAndCanvasIncludingRowPadding() {
        let stitcher = ScrollingScreenshotStitcher()
        let height = 2_880
        let stride = 5_120 * 4
        let maximum = stitcher.maximumTotalHeight(bytesPerRow: stride, frameHeight: height)
        let budget = ScrollingStitchConfiguration().maxLiveBufferBytes
        XCTAssertLessThan(maximum, 24_000)
        XCTAssertLessThanOrEqual((2 * maximum + height) * stride, budget)
        XCTAssertGreaterThan((2 * (maximum + 1) + height) * stride, budget)
        XCTAssertLessThan(stitcher.maximumTotalHeight(bytesPerRow: stride + 256, frameHeight: height), maximum)
    }

    func testCommittedStripHasCompactIndependentProviderAndOutputPreservesPixels() throws {
        let width = 64
        let height = 600
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                pixels[offset] = UInt8((x * 3 + y) % 256)
                pixels[offset + 1] = UInt8((x + y * 5) % 256)
                pixels[offset + 2] = UInt8((x * 7 + y * 11) % 256)
                pixels[offset + 3] = 255
            }
        }
        let data = Data(pixels)
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let source = try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo,
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))

        var stitcher = ScrollingScreenshotStitcher()
        guard case .initial = stitcher.append(source) else {
            return XCTFail("Expected the source to seed the stitcher")
        }
        let slices = try XCTUnwrap(Mirror(reflecting: stitcher).children.first { $0.label == "committedSlices" }?.value as? [CGImage])
        let slice = try XCTUnwrap(slices.first)
        let sliceData = try XCTUnwrap(slice.dataProvider?.data)
        let sourceData = try XCTUnwrap(source.dataProvider?.data)
        XCTAssertEqual(CFDataGetLength(sliceData), width * slice.height * 4)
        XCTAssertLessThan(slice.height, height)
        XCTAssertNotEqual(CFDataGetBytePtr(sliceData), CFDataGetBytePtr(sourceData))

        let stitched = try XCTUnwrap(stitcher.finalize())
        let outputData = try XCTUnwrap(stitched.dataProvider?.data)
        XCTAssertEqual(CFDataGetLength(outputData), data.count)
        XCTAssertEqual(try rgbaPixels(stitched), try rgbaPixels(source))
    }

    private func rgbaPixels(_ image: CGImage) throws -> [UInt8] {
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
        let buffer = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: buffer, count: image.width * image.height * 4))
    }
}

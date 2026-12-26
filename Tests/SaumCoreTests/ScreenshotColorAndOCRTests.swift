import XCTest
import CoreGraphics
@testable import SaumCore

final class ScreenshotColorAndOCRTests: XCTestCase {
    private let red = PickedPixelColor(r: 255, g: 0, b: 0)
    private let green = PickedPixelColor(r: 0, g: 255, b: 0)
    private let blue = PickedPixelColor(r: 0, g: 0, b: 255)

    private func checkerboard() throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 3, height: 3, bitsPerComponent: 8, bytesPerRow: 12,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let pixels = [red, green, red, blue, green, red, blue, red, blue]
        for (index, color) in pixels.enumerated() {
            data[index * 4] = color.r
            data[index * 4 + 1] = color.g
            data[index * 4 + 2] = color.b
            data[index * 4 + 3] = 255
        }
        return try XCTUnwrap(context.makeImage())
    }

    func testPixelCoordinatesStartAtTopLeft() throws {
        let image = try checkerboard()
        XCTAssertEqual(PixelColorSampler.sample(from: image, pixelX: 0, pixelY: 0), red)
        XCTAssertEqual(PixelColorSampler.sample(from: image, pixelX: 0, pixelY: 2), blue)
        XCTAssertEqual(PixelColorSampler.sample(from: image, pixelX: 1, pixelY: 1), green)
        XCTAssertNil(PixelColorSampler.sample(from: image, pixelX: -1, pixelY: 0))
        XCTAssertNil(PixelColorSampler.sample(from: image, pixelX: 3, pixelY: 0))
        XCTAssertNil(PixelColorSampler.sample(from: image, pixelX: 0, pixelY: 3))
    }

    func testFractionalCaptureScaleRoundTripsThroughPointAndPixelRects() {
        let selection = CGRect(x: 5.25, y: 9.5, width: 91.1, height: 42.6)
        let scaleX = 1_601.0 / 1_000.0 as CGFloat
        let scaleY = 1_203.0 / 750.0 as CGFloat
        let pixels = ScreenRecordingConfiguration.pixelAlignedRect(selection, scaleX: scaleX, scaleY: scaleY)
        let points = ScreenRecordingConfiguration.pixelAlignedPointRect(selection, scaleX: scaleX, scaleY: scaleY)
        XCTAssertEqual(ScreenRecordingConfiguration.pixelAlignedRect(points, scaleX: scaleX, scaleY: scaleY), pixels)
    }

    func testViewMappingAndClamping() throws {
        let image = try checkerboard()
        let size = CGSize(width: 30, height: 60)
        XCTAssertEqual(PixelColorSampler.sample(from: image, atViewPoint: CGPoint(x: 15, y: 30), viewSize: size), green)
        XCTAssertEqual(PixelColorSampler.sample(from: image, atViewPoint: CGPoint(x: 1, y: 59), viewSize: size), blue)
        XCTAssertEqual(PixelColorSampler.sample(from: image, atViewPoint: CGPoint(x: -20, y: -20), viewSize: size), red)
        XCTAssertEqual(PixelColorSampler.sample(from: image, atViewPoint: CGPoint(x: 300, y: 600), viewSize: size), blue)
        XCTAssertNil(PixelColorSampler.sample(from: image, atViewPoint: .zero, viewSize: .zero))
        XCTAssertNil(PixelColorSampler.sample(from: image, atViewPoint: CGPoint(x: CGFloat.nan, y: 0), viewSize: size))
    }

    func testGridOrientationAndEdges() throws {
        let image = try checkerboard()
        let grid = PixelColorSampler.sampleGrid(from: image, centerPixelX: 0, centerPixelY: 0, radius: 1)
        XCTAssertEqual(grid.count, 3)
        XCTAssertEqual(grid.map(\.count), [3, 3, 3])
        XCTAssertEqual(grid[0], [nil, nil, nil])
        XCTAssertNil(grid[1][0])
        XCTAssertEqual(grid[1][1], red)
        XCTAssertEqual(grid[2][1], blue)
        XCTAssertEqual(grid[2][2], green)
        let full = PixelColorSampler.sampleGrid(from: image, centerPixelX: 1, centerPixelY: 1, radius: 1)
        for row in 0..<3 {
            for column in 0..<3 {
                XCTAssertEqual(full[row][column], PixelColorSampler.sample(from: image, pixelX: column, pixelY: row))
            }
        }
        XCTAssertEqual(PixelColorSampler.sampleGrid(from: image, centerPixelX: 1, centerPixelY: 1, radius: 0), [[green]])
        XCTAssertEqual(PixelColorSampler.sampleGrid(from: image, centerPixelX: 0, centerPixelY: 0).count, 11)
        XCTAssertTrue(PixelColorSampler.sampleGrid(from: image, centerPixelX: 0, centerPixelY: 0, radius: -1).isEmpty)
        let outside = PixelColorSampler.sampleGrid(from: image, centerPixelX: -5, centerPixelY: -5, radius: 1)
        XCTAssertTrue(outside.flatMap { $0 }.allSatisfy { $0 == nil })
    }

    func testColorFormatsAndLuminance() {
        let color = PickedPixelColor(r: 255, g: 59, b: 48)
        XCTAssertEqual(color.hexString, "#FF3B30")
        XCTAssertEqual(color.rgbString, "rgb(255, 59, 48)")
        XCTAssertEqual(color.hslString, "hsl(3, 100%, 59%)")
        XCTAssertEqual(color.swiftUIString, "Color(red: 1.000, green: 0.231, blue: 0.188)")
        XCTAssertEqual(red.hslString, "hsl(0, 100%, 50%)")
        XCTAssertEqual(green.hslString, "hsl(120, 100%, 50%)")
        XCTAssertEqual(blue.hslString, "hsl(240, 100%, 50%)")
        let black = PickedPixelColor(r: 0, g: 0, b: 0)
        let white = PickedPixelColor(r: 255, g: 255, b: 255)
        XCTAssertEqual(black.hslString, "hsl(0, 0%, 0%)")
        XCTAssertEqual(white.hslString, "hsl(0, 0%, 100%)")
        XCTAssertEqual(black.relativeLuminance, 0)
        XCTAssertEqual(white.relativeLuminance, 1, accuracy: 0.000001)
        XCTAssertEqual(red.relativeLuminance, 0.2126, accuracy: 0.000001)
        XCTAssertTrue(black.isDark)
        XCTAssertFalse(white.isDark)
        XCTAssertFalse(green.isDark)
        XCTAssertTrue(color.isDark)
        let formats = PickedColorFormat.allCases
        XCTAssertEqual(formats.map(\.next), [.rgb, .hsl, .swiftUI, .hex])
        XCTAssertEqual(formats.map(\.id), ["hex", "rgb", "hsl", "swiftUI"])
        XCTAssertEqual(formats.map(\.labelKey), [
            "screenshot.color.format.hex", "screenshot.color.format.rgb",
            "screenshot.color.format.hsl", "screenshot.color.format.swiftui"
        ])
        XCTAssertEqual(formats.map { color.formatted(as: $0) }, [color.hexString, color.rgbString, color.hslString, color.swiftUIString])
    }

    private func box(_ text: String, _ x: CGFloat, _ y: CGFloat, height: CGFloat = 0.1) -> RecognizedTextBox {
        RecognizedTextBox(text: text, boundingBox: CGRect(x: x, y: y, width: 0.15, height: height))
    }

    func testOCRReadingOrderAndParagraphs() {
        let boxes = [
            box(" paragraph ", 0.1, 0.2), box("world", 0.4, 0.8), box("Second", 0.1, 0.68),
            box("Hello", 0.1, 0.81), box("line", 0.4, 0.68), box(" \n ", 0.1, 0.95)
        ]
        XCTAssertEqual(ScreenshotOCRFormatter.format(boxes), "Hello world\nSecond line\n\nparagraph")
    }

    func testOCRCJKAndPunctuation() {
        let boxes = [box("世界", 0.4, 0.8), box("你好", 0.1, 0.8), box("!", 0.7, 0.8)]
        XCTAssertEqual(ScreenshotOCRFormatter.format(boxes), "你好世界!")
        XCTAssertEqual(ScreenshotOCRFormatter.format([box("Hello", 0.1, 0.8), box(",", 0.3, 0.8), box("world", 0.5, 0.8)]), "Hello, world")
        XCTAssertEqual(ScreenshotOCRFormatter.format([]), "")
        XCTAssertEqual(ScreenshotOCRFormatter.format([box(" \n\t", 0.1, 0.8)]), "")
    }

    func testOCRFormattingDenseNonOverlappingRowsPreservesOrder() {
        let boxes = (0 ..< 400).map { index in
            box("row\(index)", 0.1, 0.998 - CGFloat(index) * 0.002, height: 0.0015)
        }

        let expected = (0 ..< 400).map { "row\($0)" }.joined(separator: "\n")
        XCTAssertEqual(ScreenshotOCRFormatter.format(boxes), expected)
    }
}

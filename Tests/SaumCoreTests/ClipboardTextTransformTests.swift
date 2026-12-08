import Foundation
import XCTest
@testable import SaumCore

final class ClipboardTextTransformTests: XCTestCase {
    func testFormatsAndMinifiesJSON() throws {
        let formatted = try XCTUnwrap(ClipboardTextTransformer.apply(.formatJSON, to: " {\"b\":2,\"a\":1} "))
        XCTAssertEqual(formatted, "{\n  \"a\" : 1,\n  \"b\" : 2\n}")
        XCTAssertEqual(ClipboardTextTransformer.apply(.minifyJSON, to: " [ 1, 2 ] "), "[1,2]")
        XCTAssertNil(ClipboardTextTransformer.apply(.formatJSON, to: "{bad}"))
        XCTAssertNil(ClipboardTextTransformer.apply(.minifyJSON, to: "\"not a container\""))
    }

    func testLineTransforms() {
        XCTAssertEqual(ClipboardTextTransformer.apply(.joinLines, to: " one \n\n two\t\n"), "one two")
        XCTAssertEqual(ClipboardTextTransformer.apply(.trimLines, to: " \t\n one \t\n\n two  \n"), "one\n\ntwo")
        XCTAssertNil(ClipboardTextTransformer.apply(.joinLines, to: " \n\t"))
        XCTAssertNil(ClipboardTextTransformer.apply(.trimLines, to: " \n\t"))
    }

    func testURLEncodingAndDecoding() {
        XCTAssertEqual(ClipboardTextTransformer.apply(.urlEncode, to: "a b/中"), "a%20b%2F%E4%B8%AD")
        XCTAssertEqual(ClipboardTextTransformer.apply(.urlEncode, to: "plain-text_~."), "plain-text_~.")
        XCTAssertEqual(ClipboardTextTransformer.apply(.urlDecode, to: "%E4%B8%AD%20text"), "中 text")
        XCTAssertNil(ClipboardTextTransformer.apply(.urlDecode, to: "plain text"))
        XCTAssertNil(ClipboardTextTransformer.apply(.urlDecode, to: "%GG"))
    }

    func testBase64DecodingAndRejections() {
        XCTAssertEqual(ClipboardTextTransformer.apply(.base64Decode, to: "5Lit5paH"), "中文")
        XCTAssertEqual(ClipboardTextTransformer.apply(.base64Decode, to: "8J-YgA"), "😀")
        XCTAssertEqual(ClipboardTextTransformer.apply(.base64Decode, to: " VGVz\ndA==\n"), "Test")
        XCTAssertNil(ClipboardTextTransformer.apply(.base64Decode, to: "%%%"))
        XCTAssertNil(ClipboardTextTransformer.apply(.base64Decode, to: "A"))
        XCTAssertNil(ClipboardTextTransformer.apply(.base64Decode, to: "+///"))
    }

    func testCaseTransforms() {
        XCTAssertEqual(ClipboardTextTransformer.apply(.uppercase, to: "Saum 中文"), "SAUM 中文")
        XCTAssertEqual(ClipboardTextTransformer.apply(.lowercase, to: "SAUM 中文"), "saum 中文")
    }

    func testAvailableTransformsAreContextualAndOrdered() {
        XCTAssertEqual(
            ClipboardTextTransformer.availableTransforms(for: "{\"value\":1}"),
            [.formatJSON, .minifyJSON, .urlEncode, .uppercase]
        )
        XCTAssertEqual(
            ClipboardTextTransformer.availableTransforms(for: "{\"Value\":1}"),
            [.formatJSON, .minifyJSON, .urlEncode, .uppercase, .lowercase]
        )
        XCTAssertEqual(
            ClipboardTextTransformer.availableTransforms(for: " one \ntwo"),
            [.joinLines, .trimLines, .urlEncode, .uppercase]
        )
        XCTAssertEqual(
            ClipboardTextTransformer.availableTransforms(for: "one\ntwo"),
            [.joinLines, .urlEncode, .uppercase]
        )
        XCTAssertEqual(
            ClipboardTextTransformer.availableTransforms(for: "a%20b"),
            [.urlDecode, .urlEncode, .uppercase]
        )
        XCTAssertEqual(
            ClipboardTextTransformer.availableTransforms(for: "8J-YgA"),
            [.base64Decode, .urlEncode, .uppercase, .lowercase]
        )
        XCTAssertEqual(
            ClipboardTextTransformer.availableTransforms(for: "plain", isPayloadDeferred: true),
            ClipboardTextTransform.allCases
        )
        XCTAssertEqual(ClipboardTextTransformer.availableTransforms(for: "{bad}"), [.urlEncode, .uppercase])
        XCTAssertEqual(ClipboardTextTransformer.availableTransforms(for: "ALL_CAPS"), [.urlEncode, .lowercase])
    }

    func testInputSizeLimitAppliesToEveryTransform() {
        let oversized = String(repeating: "a", count: ClipboardTextTransformer.maxInputBytes + 1)
        XCTAssertNil(ClipboardTextTransformer.apply(.uppercase, to: oversized))
        XCTAssertTrue(ClipboardTextTransformer.availableTransforms(for: oversized).isEmpty)
        XCTAssertNil(ClipboardTextTransformer.apply(.uppercase, to: ""))
    }
}

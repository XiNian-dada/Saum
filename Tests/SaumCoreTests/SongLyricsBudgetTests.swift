import XCTest
@testable import SaumCore

final class SongLyricsBudgetTests: XCTestCase {
    func testRejectsAReplayRowWithTooManyTimeTags() {
        let tags = (0..<65).map { index in
            String(format: "[%02d:%02d.00]", index / 60, index % 60)
        }.joined()

        XCTAssertNil(SongLyrics(synced: "\(tags)repeated", plain: nil))
    }

    func testRejectsAnOverlongLyricLine() {
        let line = String(repeating: "x", count: 16_385)

        XCTAssertNil(SongLyrics(synced: "[00:01.00]\(line)", plain: nil))
    }

    func testAcceptsNormalMultilineLyrics() throws {
        let lyrics = try XCTUnwrap(SongLyrics(
            synced: "[00:01.00]First line\n[00:03.25]Second line\n[00:05.50]Third line",
            plain: nil
        ))

        XCTAssertEqual(lyrics.lines.count, 3)
        XCTAssertEqual(lyrics.plain, "First line\nSecond line\nThird line")
    }

    func testBOMPreservesFirstLyricLine() throws {
        let lrc = try XCTUnwrap(SongLyrics(synced: "\u{FEFF}[00:01]first\n[00:02]second", plain: nil))
        let yrc = try XCTUnwrap(SongLyrics(wordTimed: "\u{FEFF}[1000,500](1000,500,0)first"))
        let qrc = try XCTUnwrap(SongLyrics(qqXML: "<Lyric_1 LyricContent=\"\u{FEFF}[1000,500]first(1000,500)\"/>"))
        XCTAssertEqual(lrc.lines.map(\.text), ["first", "second"])
        XCTAssertEqual(yrc.lines.map(\.text), ["first"])
        XCTAssertEqual(qrc.lines.map(\.text), ["first"])
        XCTAssertEqual(SongLyrics(synced: nil, plain: "\u{FEFF}plain")?.plain, "plain")
    }

    func testLRCOffsetTagsCountAgainstRowBudget() {
        let tags = String(repeating: "[offset:100]", count: 63)
        XCTAssertNotNil(SongLyrics(synced: tags + "[00:01]line", plain: nil))
        XCTAssertNil(SongLyrics(synced: tags + "[offset:100][00:01]line", plain: nil))
    }

    func testLRCChecksRawRowByteBudgetBeforeTrimming() {
        let padding = String(repeating: " ", count: 16_384 - "[00:01]line".utf8.count)
        XCTAssertNotNil(SongLyrics(synced: "[00:01]\(padding)line", plain: nil))
        XCTAssertNil(SongLyrics(synced: "[00:01] \(padding)line", plain: nil))
    }

    func testLRCClampsOffsetsInBothDirections() {
        let positive = SongLyrics(synced: "[offset:90000]\n[02:00]line", plain: nil)
        let negative = SongLyrics(synced: "[offset:-90000]\n[02:00]line", plain: nil)
        XCTAssertEqual(positive?.lines.first?.time, 60)
        XCTAssertEqual(negative?.lines.first?.time, 180)
    }

    func testQRCAndYRCCumulativeUTF8ByteBudget() {
        let text = String(repeating: "歌", count: 1_000)
        let yrcRow = "[1000,500](1000,500,0)\(text)\n"
        let qrcRow = "[1000,500]\(text)(1000,500)\n"
        for count in [174, 175] {
            let yrc = SongLyrics(wordTimed: String(repeating: yrcRow, count: count))
            let qrc = SongLyrics(qqXML: "<Lyric_1 LyricContent=\"\(String(repeating: qrcRow, count: count))\"/>")
            let expectedCount: Int? = count == 174 ? count : nil
            XCTAssertEqual(yrc?.lines.count, expectedCount)
            XCTAssertEqual(qrc?.lines.count, expectedCount)
        }
    }

    func testCRLFSeparatesTimedRows() {
        let lrc = SongLyrics(synced: "[offset:100]\r\n[00:01]first\r\n[00:02]second\r\n", plain: nil)
        let yrc = SongLyrics(wordTimed: "[1000,500](1000,500,0)first\r\n[2000,500](2000,500,0)second\r\n")
        let qrc = SongLyrics(qqXML: "<Lyric_1 LyricContent=\"[1000,500]first(1000,500)\r\n[2000,500]second(2000,500)\r\n\"/>")
        for lyrics in [lrc, yrc, qrc] { XCTAssertEqual(lyrics?.plain, "first\nsecond") }
        XCTAssertEqual(lrc?.lines.map(\.time), [0.9, 1.9])
    }
}

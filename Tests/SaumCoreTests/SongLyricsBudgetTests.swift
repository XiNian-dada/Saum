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
}

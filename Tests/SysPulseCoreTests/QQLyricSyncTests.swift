import XCTest
@testable import SysPulseCore

final class QQLyricSyncTests: XCTestCase {
    func testQRCFixtureAndMalformedPayload() {
        // Independent QRC encoder applied to a small synthetic zlib stream.
        let payload = "5e7b48799de85799c8c34300489d16b21af5d7e2906c6b1b9427aed467d4861f"
        XCTAssertEqual(QQLyricPayload.decode(payload.uppercased()), "word timing fixture")
        XCTAssertNil(QQLyricPayload.decode(String(payload.dropLast())))
        XCTAssertNil(QQLyricPayload.decode(String(repeating: "X", count: 16)))
        XCTAssertNil(QQLyricPayload.decode(String(repeating: "0", count: 16)))
    }

    func testQRCWordsKeepLiteralPunctuationAndTiming() throws {
        let xml = """
        <Lyric_1 LyricType="1" LyricContent="[ti:Sample]
        [5000,730]海(5040,160) &amp; (5200,30)風(5380,350)
        [8000,660](Oh)(8000,280)!(8500,150)
        [9500,300](9500,300)
        [10000,400]bad(10000,50)tail"/>
        """
        let lyrics = try XCTUnwrap(SongLyrics(qqXML: xml))
        XCTAssertEqual(lyrics.lines.map(\.text), ["海 & 風", "(Oh)!"])
        XCTAssertEqual(lyrics.lines[0].words.map(\.start), [5.04, 5.2, 5.38])
        XCTAssertEqual(lyrics.lines[0].words.last?.end, 5.73)
        let displayed = lyrics.lines[0].words(displaying: "海 & 风")
        XCTAssertEqual(displayed.map(\.text).joined(), "海 & 风")
        XCTAssertEqual(displayed.map(\.start), lyrics.lines[0].words.map(\.start))
        XCTAssertTrue(lyrics.lines[0].words(displaying: "海 & 月").isEmpty)
        XCTAssertTrue(lyrics.lines[0].words(displaying: "海和风").isEmpty)
        XCTAssertNil(SongLyrics(qqXML: "[00:12.00]line"))
    }

    func testOnlyObservedMatchingTransitionsAnchorProgress() throws {
        let text = "[00:10]风起\n[00:14]听见\n[00:20]远方\n[00:42]风起\n[00:46]听见\n[00:48]山河"
        let timeline = PlayerLyricTimeline(lyrics: try XCTUnwrap(SongLyrics(synced: text, plain: nil)), duration: 62)
        func sample(_ row: Int, _ line: String, previous: String?, next: String?, at now: Double,
                    id: String = "song", playing: Bool = true) -> NowPlayingTrack {
            .init(source: .qqMusic, trackID: id, title: "歌", artist: "人", duration: 0, elapsedAtSnapshot: 0,
                  snapshotDate: Date(timeIntervalSinceReferenceDate: now), isPlaying: playing,
                  liveLyric: .init(index: row, text: line, previous: previous, next: next))
        }
        let first = sample(20, "風起", previous: nil, next: "聽見", at: 2)
        let current = sample(21, "聽見", previous: "風起", next: "山河", at: 2.2)
        XCTAssertEqual(try XCTUnwrap(timeline.elapsed(previous: first, current: current)), 46.1, accuracy: 0.001)
        XCTAssertNil(timeline.elapsed(previous: nil, current: current))
        XCTAssertNil(timeline.elapsed(previous: current, current: current))
        XCTAssertNil(timeline.elapsed(previous: first, current: sample(21, "聽見", previous: "風起", next: nil, at: 2.2)))
        XCTAssertNil(timeline.elapsed(previous: first, current: current.updating(isPlaying: false)))
        XCTAssertNil(timeline.elapsed(previous: first, current: sample(21, "聽見", previous: "風起", next: "山河", at: 4)))
        XCTAssertNil(timeline.elapsed(previous: first, current: sample(21, "聽見", previous: "風起", next: "山河", at: 2.2, id: "new")))
        XCTAssertNil(timeline.elapsed(previous: first, current: sample(24, "聽見", previous: "風起", next: "山河", at: 2.2)))
        let anchored = current.updating(elapsed: 46.1, snapshotDate: current.snapshotDate, duration: 62, usesLyricClock: true)
        XCTAssertEqual(anchored.estimatedElapsed(at: current.snapshotDate.addingTimeInterval(1)), 47.1, accuracy: 0.001)
        XCTAssertEqual(anchored.updating(album: "专辑").liveLyric, current.liveLyric)
        XCTAssertNil(anchored.updating(liveLyric: .some(nil)).liveLyric)
    }
}

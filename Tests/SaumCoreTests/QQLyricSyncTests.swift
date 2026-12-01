import XCTest
@testable import SaumCore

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

    func testQQXMLHonorsOffsetAndMatchedWordsSurvivesLongLinesAndLineEnd() throws {
        let xml = """
        <Lyric_1 LyricType="1" LyricContent="[ti:Sample]
        [offset:500]
        [1000,4800]长(1000,1200)句(2200,1400)歌(3600,1200)词(4800,1000)
        [10000,2000]副(10000,900)歌(10900,1100)
        [40000,2000]副(40000,900)歌(40900,1100)"/>
        """
        let lyrics = try XCTUnwrap(SongLyrics(qqXML: xml))
        XCTAssertEqual(lyrics.lines[0].time, 0.5, accuracy: 0.001)
        XCTAssertEqual(lyrics.lines[0].words[0].start, 0.5, accuracy: 0.001)
        XCTAssertEqual(lyrics.lines[0].words[3].end, 5.3, accuracy: 0.001)

        // Past the old 2.5s cutoff on a long 5s line, word timing must stay matched.
        XCTAssertEqual(lyrics.matchedWords(displaying: "长句歌词", at: 4.7, near: 0).count, 4)
        // Right after line ends into an interlude (`activeIndex == nil`) or next line (`activeIndex == 1`),
        // a slightly lagging desktop UI cue still keeps its QRC words without flashing back to plain arrival sheen.
        XCTAssertEqual(lyrics.matchedWords(displaying: "长句歌词", at: 5.7, near: nil).count, 4)
        XCTAssertEqual(lyrics.matchedWords(displaying: "长句歌词", at: 5.7, near: 1).count, 4)
        // Distant repeated chorus outside window does not falsely match.
        XCTAssertTrue(lyrics.matchedWords(displaying: "副歌", at: 30.0, near: nil).isEmpty)
    }

    func testProvisionalElapsedAnchorsProgressBarImmediatelyAndDisambiguatesRepeatedChorus() throws {
        let text = "[00:08]前奏\n[00:12]风起\n[00:16]听见\n[00:22]远方\n[00:40]风起\n[00:45]听见\n[00:50]山河"
        let timeline = PlayerLyricTimeline(lyrics: try XCTUnwrap(SongLyrics(synced: text, plain: nil)), duration: 65)
        func sample(_ row: Int, _ line: String, previous: String?, next: String?) -> NowPlayingTrack {
            .init(source: .qqMusic, trackID: "song", title: "歌", artist: "人", duration: 0, elapsedAtSnapshot: 0,
                  snapshotDate: Date(timeIntervalSinceReferenceDate: 10), isPlaying: true,
                  liveLyric: .init(index: row, text: line, previous: previous, next: next))
        }

        // Single opening sample with no previous transition still resolves line time via Traditional->Simplified folding.
        let firstChorus = sample(10, "聽見", previous: "風起", next: "遠方")
        XCTAssertNil(timeline.elapsed(previous: nil, current: firstChorus))
        XCTAssertEqual(try XCTUnwrap(timeline.provisionalElapsed(for: firstChorus)), 16.0, accuracy: 0.001)

        // Repeated chorus with identical surrounding lines disambiguates using row proximity (row 5 vs row 1).
        let repeatedText = "[00:12]风起\n[00:16]副歌\n[00:22]落幕\n[00:40]风起\n[00:46]副歌\n[00:52]落幕"
        let repeatedTimeline = PlayerLyricTimeline(lyrics: try XCTUnwrap(SongLyrics(synced: repeatedText, plain: nil)), duration: 70)
        XCTAssertEqual(
            try XCTUnwrap(repeatedTimeline.provisionalElapsed(for: sample(5, "副歌", previous: "风起", next: "落幕"))),
            46.0, accuracy: 0.001
        )
        XCTAssertEqual(
            try XCTUnwrap(repeatedTimeline.provisionalElapsed(for: sample(1, "副歌", previous: "风起", next: "落幕"))),
            16.0, accuracy: 0.001
        )

        // Mismatched lyric context returns nil cleanly.
        XCTAssertNil(timeline.provisionalElapsed(for: sample(2, "不存在的歌词", previous: "风起", next: "山河")))
    }
}

import XCTest
@testable import SaumCore

final class NowPlayingPositionTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 100)

    private func lyricBoundarySleepSeconds(elapsed: TimeInterval, wake: TimeInterval, playbackRate: Double) -> TimeInterval {
        max(0.012, (wake - elapsed) / max(0.0625, playbackRate) + 0.008)
    }

    private func track(_ source: NowPlayingSource = .spotify, id: String = "recording") -> NowPlayingTrack {
        NowPlayingTrack(source: source, trackID: id, title: "Song", artist: "Artist", duration: 180,
                        elapsedAtSnapshot: 3, snapshotDate: start, isPlaying: true)
    }

    func testSlowCoverCannotMoveTheSampleClock() throws {
        let request = track()
        let sampledAt = start.addingTimeInterval(1)
        let position = try XCTUnwrap(NowPlayingPositionSample(elapsed: 48.5, sampledAt: sampledAt))
        let result = try XCTUnwrap(position.applying(to: request, requestedFor: request))
        XCTAssertEqual(result.estimatedElapsed(at: sampledAt.addingTimeInterval(4)), 52.5, accuracy: 0.001)
    }

    func testNewerPlayerStateAndDifferentRecordingsRejectOldSamples() throws {
        let request = track()
        let sampledAt = start.addingTimeInterval(1)
        let sample = try XCTUnwrap(NowPlayingPositionSample(elapsed: 12, sampledAt: sampledAt))
        let paused = request.updating(isPlaying: false, snapshotDate: sampledAt)
        let sought = request.updating(elapsed: 120, snapshotDate: sampledAt)
        for current in [paused, sought, track(.appleMusic), track(id: "other")] {
            XCTAssertNil(sample.applying(to: current, requestedFor: request))
        }
        XCTAssertNil(NowPlayingPositionSample(elapsed: .nan, sampledAt: sampledAt))
        XCTAssertNil(NowPlayingPositionSample(elapsed: -1, sampledAt: sampledAt))
    }

    func testDesktopAndMetadataReadsCannotUndoSeek() {
        for source in [NowPlayingSource.qqMusic, .netEase, .spotify, .appleMusic] {
            var gate = NowPlayingPositionGate()
            let before = gate
            gate.beginSeek(for: source)
            let during = gate
            XCTAssertFalse(gate.accepts(read: before, for: source))
            XCTAssertFalse(gate.accepts(read: during, for: source))
            gate.beginSeek(for: source)
            gate.finishSeek()
            XCTAssertFalse(gate.accepts(read: before, for: source))
            XCTAssertFalse(gate.accepts(read: during, for: source))
            XCTAssertTrue(gate.accepts(read: gate, for: source))
            XCTAssertTrue(gate.accepts(read: before, for: source == .netEase ? .qqMusic : .netEase))
        }
    }

    func testLyricBoundarySleepScalesByPlaybackRateAndClampsLowRates() {
        for (rate, seconds) in [(1.0, 2.008), (2.0, 1.008), (0.5, 4.008)] {
            XCTAssertEqual(
                lyricBoundarySleepSeconds(elapsed: 10, wake: 12, playbackRate: rate),
                seconds,
                accuracy: 0.000_001
            )
        }
        XCTAssertEqual(
            lyricBoundarySleepSeconds(elapsed: 10, wake: 12, playbackRate: 0),
            32.008,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            lyricBoundarySleepSeconds(elapsed: 10, wake: 10.001, playbackRate: 16),
            0.012,
            accuracy: 0.000_001
        )
    }
}

import XCTest
@testable import SaumCore

final class NowPlayingBaselineTests: XCTestCase {
    func testBaselineAcceptedWithoutNewerUpdate() {
        var gate = NowPlayingBaselineGate()
        let generation = gate.generation(for: .appleMusic)
        XCTAssertTrue(gate.acceptsBaseline(for: .appleMusic, capturedGeneration: generation))
    }

    func testBaselineRejectedAfterNewerNotification() {
        var gate = NowPlayingBaselineGate()
        let captured = gate.generation(for: .spotify)
        gate.noteUpdate(for: .spotify)
        XCTAssertFalse(gate.acceptsBaseline(for: .spotify, capturedGeneration: captured))
        XCTAssertTrue(gate.acceptsBaseline(for: .appleMusic, capturedGeneration: 0))
    }

    func testUnlaunchedPlayerIsNotQueried() {
        // Startup eligibility is the running-application check; absence means no task is scheduled.
        XCTAssertFalse(NowPlayingBaselineGate.shouldQuery(isPlayerRunning: false))
        XCTAssertTrue(NowPlayingBaselineGate.shouldQuery(isPlayerRunning: true))
    }

    func testAppleMusicBaselinePayloadStatesAndMissingFields() {
        let base: [AnyHashable: Any] = ["Name":"Song", "Artist":"Artist", "Total Time":180_000]
        XCTAssertTrue(isTrack(NowPlayingNotificationParser.parseAppleMusic(userInfo: base.merging(["Player State":"playing"]) { _, n in n }), playing: true))
        XCTAssertTrue(isTrack(NowPlayingNotificationParser.parseAppleMusic(userInfo: base.merging(["Player State":"paused"]) { _, n in n }), playing: false))
        XCTAssertEqual(NowPlayingNotificationParser.parseAppleMusic(userInfo: ["Player State":"stopped"]), .stopped)
        XCTAssertEqual(NowPlayingNotificationParser.parseAppleMusic(userInfo: ["Player State":"playing"]), .ignored)
    }

    func testSpotifyBaselinePayloadStatesAndMissingFields() {
        let base: [AnyHashable: Any] = ["Name":"Song", "Artist":"Artist", "Duration":180.0]
        XCTAssertTrue(isTrack(NowPlayingNotificationParser.parseSpotify(userInfo: base.merging(["Player State":"playing"]) { _, n in n }), playing: true))
        XCTAssertTrue(isTrack(NowPlayingNotificationParser.parseSpotify(userInfo: base.merging(["Player State":"paused"]) { _, n in n }), playing: false))
        XCTAssertEqual(NowPlayingNotificationParser.parseSpotify(userInfo: ["Player State":"stopped"]), .stopped)
        XCTAssertEqual(NowPlayingNotificationParser.parseSpotify(userInfo: ["Player State":"playing"]), .ignored)
    }

    func testAppleMusicBaselineOutputConvertsDurationSecondsToParserMilliseconds() {
        let outcome = NowPlayingBaselineGate.parseBaselineOutput(
            source: .appleMusic, stdout: "playing\tSong\tArtist\tAlbum\t123\t180\t42.5"
        )
        guard case .track(let track) = outcome else { return XCTFail("Expected Apple Music track") }
        XCTAssertEqual(track.duration, 180, accuracy: 0.001)
        XCTAssertEqual(track.elapsedAtSnapshot, 0, accuracy: 0.001) // Apple Music parser has no position field.
    }

    func testSpotifyBaselineOutputUsesMillisecondsDurationAndSecondsPosition() {
        let outcome = NowPlayingBaselineGate.parseBaselineOutput(
            source: .spotify, stdout: "playing\tSong\tArtist\tAlbum\ttrack-id\t180000\t42.5"
        )
        guard case .track(let track) = outcome else { return XCTFail("Expected Spotify track") }
        XCTAssertEqual(track.duration, 180, accuracy: 0.001)
        XCTAssertEqual(track.elapsedAtSnapshot, 42.5, accuracy: 0.001)
    }

    func testBaselineOutputDistinguishesStoppedFromUnavailableOrMalformed() {
        XCTAssertEqual(NowPlayingBaselineGate.parseBaselineOutput(source: .appleMusic, stdout: "stopped"), .stopped)
        XCTAssertEqual(NowPlayingBaselineGate.parseBaselineOutput(source: .appleMusic, stdout: "unavailable"), .ignored)
        XCTAssertEqual(NowPlayingBaselineGate.parseBaselineOutput(source: .spotify, stdout: "playing\tmissing"), .ignored)
    }

    private func isTrack(_ outcome: NowPlayingNotificationParser.ParseOutcome, playing: Bool) -> Bool {
        guard case .track(let track) = outcome else { return false }
        return track.isPlaying == playing
    }
}

import XCTest
@testable import SysPulseCore

final class NotchNowPlayingTests: XCTestCase {
    func testAppleMusicNotificationParsingAndProgressEstimation() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let info: [AnyHashable: Any] = [
            "Player State": "Playing",
            "Name": "Midnight City",
            "Artist": "M83",
            "Album": "Hurry Up, We're Dreaming",
            "Total Time": NSNumber(value: 243_000),
            "PersistentID": NSNumber(value: 42_001)
        ]

        let outcome = NowPlayingNotificationParser.parseAppleMusic(userInfo: info, now: t0)
        guard case .track(let track) = outcome else {
            return XCTFail("Expected .track")
        }
        XCTAssertEqual(track.source, .appleMusic)
        XCTAssertEqual(track.trackID, "am-42001")
        XCTAssertEqual(track.title, "Midnight City")
        XCTAssertEqual(track.subtitle, "M83 · Hurry Up, We're Dreaming")
        XCTAssertEqual(track.duration, 243.0, accuracy: 0.01)
        XCTAssertTrue(track.isPlaying)

        let tPlus30 = t0.addingTimeInterval(30)
        XCTAssertEqual(track.estimatedElapsed(at: tPlus30), 30.0, accuracy: 0.01)
        XCTAssertEqual(track.progressFraction(at: tPlus30), 30.0 / 243.0, accuracy: 0.001)

        // Pausing preserves estimated elapsed position cleanly
        var pausedInfo = info
        pausedInfo["Player State"] = "Paused"
        guard case .track(let paused) = NowPlayingNotificationParser.parseAppleMusic(
            userInfo: pausedInfo,
            now: tPlus30,
            previousTrack: track
        ) else {
            return XCTFail("Expected paused .track")
        }
        XCTAssertFalse(paused.isPlaying)
        XCTAssertEqual(paused.estimatedElapsed(at: tPlus30.addingTimeInterval(60)), 30.0, accuracy: 0.01)

        // Stopped clears track
        var stoppedInfo = info
        stoppedInfo["Player State"] = "Stopped"
        XCTAssertEqual(NowPlayingNotificationParser.parseAppleMusic(userInfo: stoppedInfo, now: tPlus30), .stopped)
    }

    func testSpotifyNotificationParsingHandlesSecondsAndMilliseconds() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let info: [AnyHashable: Any] = [
            "Player State": "Playing",
            "Name": "Resonance",
            "Artist": "HOME",
            "Album": "Odyssey",
            "Duration": 212.0,
            "Playback Position": 45.5,
            "Track ID": "spotify:track:123"
        ]
        guard case .track(let track) = NowPlayingNotificationParser.parseSpotify(userInfo: info, now: t0) else {
            return XCTFail("Expected Spotify .track")
        }
        XCTAssertEqual(track.source, .spotify)
        XCTAssertEqual(track.trackID, "sp-spotify:track:123")
        XCTAssertEqual(track.duration, 212.0, accuracy: 0.01)
        XCTAssertEqual(track.elapsedAtSnapshot, 45.5, accuracy: 0.01)

        XCTAssertEqual(NowPlayingTrack.formatClock(45.5), "0:45")
        XCTAssertEqual(NowPlayingTrack.formatClock(243), "4:03")
        XCTAssertEqual(NowPlayingTrack.formatClock(3665), "1:01:05")
    }

    func testNowPlayingPreferenceDefaultsOnAndDecodesExplicitOff() throws {
        let legacy = try JSONDecoder().decode(UserPreferences.self, from: Data(#"{"notchIslandEnabled":true}"#.utf8))
        XCTAssertTrue(legacy.notchShowNowPlaying)

        let explicitOff = try JSONDecoder().decode(UserPreferences.self, from: Data(#"{"notchShowNowPlaying":false}"#.utf8))
        XCTAssertFalse(explicitOff.notchShowNowPlaying)
    }

    func testQQControlsSeparateSongAndArtistWithoutReadingPlaylistRows() {
        let song = DesktopPlayerMetadata.song("歌曲名：One - Two - 歌手名：Artist", source: .qqMusic)
        XCTAssertEqual(song?.title, "One - Two")
        XCTAssertEqual(song?.artist, "Artist")
        XCTAssertNil(DesktopPlayerMetadata.song("播放列表：One - Two", source: .qqMusic))
        XCTAssertNil(DesktopPlayerMetadata.song("歌曲名： - 歌手名：Artist", source: .qqMusic))
    }

    func testNetEaseWindowTitlesAndBundleIdentity() {
        let song = DesktopPlayerMetadata.song("网易云音乐 - Track - Artist", source: .netEase)
        XCTAssertEqual(song?.title, "Track")
        XCTAssertEqual(song?.artist, "Artist")
        XCTAssertNil(DesktopPlayerMetadata.song("网易云音乐", source: .netEase))
        XCTAssertEqual(NowPlayingSource.netEase.bundleIdentifier, "com.netease.163music")
        XCTAssertEqual(NowPlayingSource.qqMusic.bundleIdentifier, "com.tencent.QQMusicMac")
    }
}

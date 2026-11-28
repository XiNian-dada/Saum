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
        XCTAssertFalse(legacy.notchShowLyrics)
        XCTAssertFalse(legacy.notchOnlineArtwork)
        let online = try JSONDecoder().decode(UserPreferences.self, from: Data(#"{"notchOnlineArtwork":true,"notchShowLyrics":true}"#.utf8))
        XCTAssertTrue(online.notchOnlineArtwork)
        XCTAssertTrue(online.notchShowLyrics)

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

    func testDesktopPlayerClocks() {
        XCTAssertEqual(DesktopPlayerMetadata.clock("00:00"), 0)
        XCTAssertEqual(DesktopPlayerMetadata.clock(" 04:10 "), 250)
        XCTAssertEqual(DesktopPlayerMetadata.clock("1:03:45"), 3825)
        XCTAssertEqual(DesktopPlayerMetadata.playbackTimes("01:12 / 04:00")?.elapsed, 72)
        XCTAssertEqual(DesktopPlayerMetadata.playbackTimes("01:12 / 04:00")?.duration, 240)
        XCTAssertNil(DesktopPlayerMetadata.playbackTimes("05:10 / 04:00"))
        XCTAssertNil(DesktopPlayerMetadata.playbackTimes("50%"))
        for invalid in ["04:60", ":", "4:", "4:1", "-1:20", "1:72:00", "4:10 / 4:50", "10秒"] {
            XCTAssertNil(DesktopPlayerMetadata.clock(invalid))
        }
    }

    func testCatalogRequiresExactRecordingAndChoosesNearestDuration() {
        let track = NowPlayingTrack(source: .qqMusic, trackID: "test", title: "Song", artist: "A / B",
                                    duration: 250, elapsedAtSnapshot: 10, isPlaying: true)
        let candidates = [("Song (Live)", ["A", "B"], 250.0, "Live"), ("Song", ["A"], 250, "Solo"),
                          ("Song", ["A", "B"], 227, "Edit"), ("Song", ["A", "B"], 248, "Old"),
                          ("Song", ["B", "A"], 250, "Album")]
        XCTAssertEqual(DesktopPlayerMetadata.recordingIndex(for: track, candidates: candidates), 4)
        XCTAssertNil(DesktopPlayerMetadata.recordingIndex(for: track, candidates: Array(candidates.prefix(3))))
        XCTAssertEqual(DesktopPlayerMetadata.recordingIndex(for: track.updating(album: "Old"), candidates: candidates), 3)
        let band = NowPlayingTrack(source: .netEase, trackID: "band", title: "Song", artist: "AC/DC",
                                   duration: 0, elapsedAtSnapshot: 0, isPlaying: true)
        XCTAssertEqual(DesktopPlayerMetadata.recordingIndex(for: band, candidates: [("Song", ["AC/DC"], 240, "")]), 0)
    }

    func testTimedLyricsHandleOffsetsRepeatedTimesAndInstrumentalGaps() throws {
        let lyrics = try XCTUnwrap(SongLyrics(synced: "[offset:500]\n[00:01.50][00:05]First\n[00:03]\n[00:04]Second", plain: nil))
        XCTAssertNil(lyrics.line(at: 0))
        XCTAssertEqual(lyrics.line(at: 1), "First")
        XCTAssertEqual(lyrics.line(at: 3), "")
        XCTAssertEqual(lyrics.line(at: 4), "Second")
        XCTAssertEqual(lyrics.line(at: 5), "First")
        XCTAssertEqual(lyrics.plain, "First\nSecond\nFirst")
        XCTAssertNil(SongLyrics(synced: "[ar:Artist]", plain: ""))
    }

    func testTimedLyricsFrameComputesInterludesNeighborsSweepAndWakeTimestamps() throws {
        let lrc = """
        [00:08.00]Waiting in a car
        [00:12.00]Waiting for a ride in the dark
        [00:16.50]
        [00:24.00]The night city grows
        """
        let lyrics = try XCTUnwrap(SongLyrics(synced: lrc, plain: nil))

        // Before first vocal line -> intro interlude with preview of line 0 and exact wake time
        let intro = try XCTUnwrap(lyrics.frame(at: 3.0, trackDuration: 243))
        XCTAssertTrue(intro.isInterlude)
        XCTAssertNil(intro.activeIndex)
        XCTAssertEqual(intro.nextText, "Waiting in a car")
        XCTAssertEqual(intro.nextWakeTime ?? -1, 8.0, accuracy: 0.001)

        // Mid-way through line 0 -> active progress = 0.5, nextText = line 1, wake = 12.0
        let mid0 = try XCTUnwrap(lyrics.frame(at: 10.0, trackDuration: 243))
        XCTAssertFalse(mid0.isInterlude)
        XCTAssertEqual(mid0.activeIndex, 0)
        XCTAssertEqual(mid0.activeText, "Waiting in a car")
        XCTAssertEqual(mid0.nextText, "Waiting for a ride in the dark")
        XCTAssertEqual(mid0.activeProgress, 0.5, accuracy: 0.001)
        XCTAssertEqual(mid0.nextWakeTime ?? -1, 12.0, accuracy: 0.001)

        // Explicit blank timestamp at 16.50 -> instrumental break with nextText skipping blank to 24.0
        let gap = try XCTUnwrap(lyrics.frame(at: 18.0, trackDuration: 243))
        XCTAssertTrue(gap.isInterlude)
        XCTAssertEqual(gap.previousText, "Waiting for a ride in the dark")
        XCTAssertEqual(gap.nextText, "The night city grows")
        XCTAssertEqual(gap.nextWakeTime ?? -1, 24.0, accuracy: 0.001)

        // Final line -> active with nil nextWakeTime and clamped sweep
        let final = try XCTUnwrap(lyrics.frame(at: 29.0, trackDuration: 243))
        XCTAssertFalse(final.isInterlude)
        XCTAssertEqual(final.activeText, "The night city grows")
        XCTAssertNil(final.nextText)
        XCTAssertEqual(final.activeProgress, 0.5, accuracy: 0.01)
    }

    func testLyricsRequireExactRecordingAndPreferTheMatchingAlbum() throws {
        let json = #"[{"trackName":"Track (Live)","artistName":"Artist","plainLyrics":"wrong"},{"trackName":"Track","artistName":"Other","plainLyrics":"wrong"},{"trackName":"Track","artistName":"Artist","albumName":"Old","duration":110,"plainLyrics":"old"},{"trackName":"Track","artistName":"Artist","albumName":"Album","duration":100,"plainLyrics":"wanted"}]"#
        let records = try JSONDecoder().decode([LyricsRecording].self, from: Data(json.utf8))
        func track(_ duration: Double) -> NowPlayingTrack {
            NowPlayingTrack(source: .qqMusic, trackID: "fixture", title: "Track", artist: "Artist", album: "Album", duration: duration, elapsedAtSnapshot: 0, isPlaying: true)
        }
        XCTAssertEqual(LyricsRecording.match(records, track: track(100))?.plain, "wanted")
        XCTAssertEqual(LyricsRecording.match(records, track: track(0))?.plain, "wanted")
        XCTAssertNil(LyricsRecording.match(records, track: track(200)))
    }

    func testTrackSeekCapabilityDefaultsBySourceAndPreservesExplicitOverride() {
        let apple = NowPlayingTrack(source: .appleMusic, trackID: "a", title: "T", artist: "A", duration: 200, elapsedAtSnapshot: 10, isPlaying: true)
        let spotify = NowPlayingTrack(source: .spotify, trackID: "s", title: "T", artist: "A", duration: 200, elapsedAtSnapshot: 10, isPlaying: true)
        let qq = NowPlayingTrack(source: .qqMusic, trackID: "q", title: "T", artist: "A", duration: 200, elapsedAtSnapshot: 10, isPlaying: true)
        let netEaseSeekable = NowPlayingTrack(source: .netEase, trackID: "n", title: "T", artist: "A", duration: 200, elapsedAtSnapshot: 10, isPlaying: true, canSeek: true)

        XCTAssertTrue(apple.canSeek)
        XCTAssertTrue(spotify.canSeek)
        XCTAssertFalse(qq.canSeek)
        XCTAssertTrue(netEaseSeekable.canSeek)
        XCTAssertTrue(netEaseSeekable.updating(isPlaying: false).canSeek)
        XCTAssertFalse(netEaseSeekable.updating(canSeek: false).canSeek)
    }

    func testDesktopClockCalibratorLocksOnSecondEdgeAndHandlesSeeks() {
        var calibrator = DesktopClockCalibrator()
        // First mid-track reading biases by +0.35s to counter integer truncation lag.
        let first = calibrator.evaluate(
            source: .qqMusic, trackID: "qq:1", rawElapsed: 16, duration: 240,
            isPlaying: true, currentEstimatedElapsed: nil, sampleHalfWindow: 0.10
        )
        XCTAssertTrue(first.shouldSnap)
        XCTAssertEqual(first.elapsed, 16.35, accuracy: 0.001)

        // Same integer second stays quiet without churn.
        let same = calibrator.evaluate(
            source: .qqMusic, trackID: "qq:1", rawElapsed: 16, duration: 240,
            isPlaying: true, currentEstimatedElapsed: 16.65, sampleHalfWindow: 0.10
        )
        XCTAssertFalse(same.shouldSnap)

        // Crisp +1s tick edge locks accurately onto 17.10s.
        let edge = calibrator.evaluate(
            source: .qqMusic, trackID: "qq:1", rawElapsed: 17, duration: 240,
            isPlaying: true, currentEstimatedElapsed: 16.85, sampleHalfWindow: 0.10
        )
        XCTAssertTrue(edge.shouldSnap)
        XCTAssertEqual(edge.elapsed, 17.10, accuracy: 0.001)

        // Steady subsequent +1s edge within 0.22s tolerance avoids redundant UI churn.
        let steady = calibrator.evaluate(
            source: .qqMusic, trackID: "qq:1", rawElapsed: 18, duration: 240,
            isPlaying: true, currentEstimatedElapsed: 18.08, sampleHalfWindow: 0.10
        )
        XCTAssertFalse(steady.shouldSnap)

        // Backwards seek snaps immediately and unlocks for the next edge.
        let sought = calibrator.evaluate(
            source: .qqMusic, trackID: "qq:1", rawElapsed: 5, duration: 240,
            isPlaying: true, currentEstimatedElapsed: 18.2, sampleHalfWindow: 0.10
        )
        XCTAssertTrue(sought.shouldSnap)
        XCTAssertEqual(sought.elapsed, 5.35, accuracy: 0.001)
    }

    func testAirPodsListeningModeHALDecodingAndSilentBaselineTracking() {
        XCTAssertEqual(AirPodsListeningMode(halValue: 1), .off)
        XCTAssertEqual(AirPodsListeningMode(halValue: 2), .noiseCancellation)
        XCTAssertEqual(AirPodsListeningMode(halValue: 3), .transparency)
        XCTAssertEqual(AirPodsListeningMode(halValue: 4), .adaptive)
        XCTAssertNil(AirPodsListeningMode(halValue: 0))
        XCTAssertNil(AirPodsListeningMode(halValue: 9))

        var tracker = AirPodsListeningModeTracker()
        // Initial observation silently captures baseline without firing a spurious HUD.
        XCTAssertNil(tracker.update(deviceKey: "bt:a", deviceName: "AirPods Pro", mode: .noiseCancellation))
        // Repeated identical mode stays quiet.
        XCTAssertNil(tracker.update(deviceKey: "bt:a", deviceName: "AirPods Pro", mode: .noiseCancellation))

        // Genuine mode switches emit notices with accurate previousMode.
        let toTransparency = tracker.update(deviceKey: "bt:a", deviceName: "AirPods Pro", mode: .transparency)
        XCTAssertEqual(toTransparency?.mode, .transparency)
        XCTAssertEqual(toTransparency?.previousMode, .noiseCancellation)

        let toAdaptive = tracker.update(deviceKey: "bt:a", deviceName: "AirPods Pro", mode: .adaptive)
        XCTAssertEqual(toAdaptive?.mode, .adaptive)
        XCTAssertEqual(toAdaptive?.previousMode, .transparency)

        // Disconnect pruning clears baseline so reconnect starts fresh and silent.
        tracker.prune(keeping: [])
        XCTAssertNil(tracker.update(deviceKey: "bt:a", deviceName: "AirPods Pro", mode: .off))
    }
}

import XCTest
@testable import SaumCore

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
        XCTAssertFalse(legacy.notchShowCollapsedLyrics)
        XCTAssertFalse(legacy.notchOnlineArtwork)
        let online = try JSONDecoder().decode(UserPreferences.self, from: Data(#"{"notchOnlineArtwork":true,"notchShowLyrics":true,"notchShowCollapsedLyrics":true}"#.utf8))
        XCTAssertTrue(online.notchOnlineArtwork)
        XCTAssertTrue(online.notchShowLyrics)
        XCTAssertTrue(online.notchShowCollapsedLyrics)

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

    func testQQWindowlessPlaybackKeepsTrackAndUsesTransportMenuState() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let playing = NowPlayingTrack(
            source: .qqMusic, trackID: "qq:track", title: "Song", artist: "Artist",
            duration: 240, elapsedAtSnapshot: 20, snapshotDate: start, isPlaying: true,
            liveLyric: PlayerLyricCue(index: 2, text: "line", previous: "before", next: "after")
        )

        let stillPlaying = try XCTUnwrap(DesktopPlayerMetadata.windowlessQQTrack(
            from: playing, playbackLabels: ["暂停"], sampledAt: start.addingTimeInterval(7)
        ))
        XCTAssertTrue(stillPlaying.isPlaying)
        XCTAssertEqual(stillPlaying.elapsedAtSnapshot, 27, accuracy: 0.01)
        XCTAssertNil(stillPlaying.liveLyric)

        let paused = try XCTUnwrap(DesktopPlayerMetadata.windowlessQQTrack(
            from: stillPlaying, playbackLabels: ["播放"], sampledAt: start.addingTimeInterval(12)
        ))
        XCTAssertFalse(paused.isPlaying)
        XCTAssertEqual(paused.elapsedAtSnapshot, 32, accuracy: 0.01)

        let pausePositionHeld = try XCTUnwrap(DesktopPlayerMetadata.windowlessQQTrack(
            from: paused, playbackLabels: [], sampledAt: start.addingTimeInterval(25)
        ))
        XCTAssertFalse(pausePositionHeld.isPlaying)
        XCTAssertEqual(pausePositionHeld.elapsedAtSnapshot, 32, accuracy: 0.01)
    }

    func testQQWindowlessFallbackExpiresAtTrackEndAndRejectsOtherPlayers() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let track = NowPlayingTrack(
            source: .qqMusic, trackID: "qq:short", title: "Song", artist: "Artist",
            duration: 40, elapsedAtSnapshot: 20, snapshotDate: start, isPlaying: true
        )
        XCTAssertNotNil(DesktopPlayerMetadata.windowlessQQTrack(
            from: track, playbackLabels: [], sampledAt: start.addingTimeInterval(19)
        ))
        XCTAssertNil(DesktopPlayerMetadata.windowlessQQTrack(
            from: track, playbackLabels: [], sampledAt: start.addingTimeInterval(21)
        ))

        let nonQQ = NowPlayingTrack(
            source: .spotify, trackID: "spotify:short", title: "Song", artist: "Artist",
            duration: 40, elapsedAtSnapshot: 20, snapshotDate: start, isPlaying: true
        )
        XCTAssertNil(DesktopPlayerMetadata.windowlessQQTrack(from: nonQQ, playbackLabels: ["暂停"], sampledAt: start))
    }

    func testQQMediaRemoteSnapshotAlignsClockAndValidatesPlayerIdentity() throws {
        let sampleDate = Date(timeIntervalSince1970: 1_800_000_000)
        let payload = #"{"status":"available","snapshot":{"bundleIdentifier":"com.tencent.QQMusicMac","processIdentifier":1234,"title":"Song","artist":"Artist","album":"Album","# +
            #""duration":250,"elapsedTime":27.5,"playbackRate":1.5,"timestamp":1799999997}}"#
        let response = try JSONDecoder().decode(DesktopNowPlayingResponse.self, from: Data(payload.utf8))
        XCTAssertEqual(response.status, .available)
        let snapshot = try XCTUnwrap(response.snapshot)
        let inactive = try JSONDecoder().decode(
            DesktopNowPlayingResponse.self,
            from: Data(#"{"status":"inactive"}"#.utf8)
        )
        XCTAssertEqual(inactive.status, .inactive)
        XCTAssertNil(inactive.snapshot)
        let track = try XCTUnwrap(DesktopPlayerMetadata.qqWindowlessTrack(
            from: snapshot, expectedProcessIdentifier: 1234, sampledAt: sampleDate
        ))

        XCTAssertEqual(track.source, .qqMusic)
        XCTAssertEqual(track.trackID, "qqMusic:4:SongArtist")
        XCTAssertEqual(track.duration, 250, accuracy: 0.001)
        XCTAssertEqual(track.elapsedAtSnapshot, 32, accuracy: 0.001)
        XCTAssertEqual(track.snapshotDate, sampleDate)
        XCTAssertTrue(track.isPlaying)
        XCTAssertEqual(track.playbackRate, 1.5, accuracy: 0.001)
        XCTAssertEqual(track.estimatedElapsed(at: sampleDate.addingTimeInterval(2)), 35, accuracy: 0.001)
        XCTAssertFalse(track.canSeek)

        let nextSnapshot = DesktopNowPlayingSnapshot(
            bundleIdentifier: snapshot.bundleIdentifier, processIdentifier: snapshot.processIdentifier,
            title: "Next Song", artist: snapshot.artist, album: snapshot.album,
            duration: snapshot.duration, elapsedTime: 0, playbackRate: snapshot.playbackRate,
            timestamp: sampleDate.timeIntervalSince1970
        )
        let nextTrack = try XCTUnwrap(DesktopPlayerMetadata.qqWindowlessTrack(
            from: nextSnapshot, expectedProcessIdentifier: 1234, sampledAt: sampleDate
        ))
        XCTAssertNotEqual(track.trackID, nextTrack.trackID)

        let wrongPID = DesktopNowPlayingSnapshot(
            bundleIdentifier: snapshot.bundleIdentifier, processIdentifier: 4321,
            title: snapshot.title, artist: snapshot.artist, album: snapshot.album,
            duration: snapshot.duration, elapsedTime: snapshot.elapsedTime,
            playbackRate: snapshot.playbackRate, timestamp: snapshot.timestamp
        )
        XCTAssertNil(DesktopPlayerMetadata.qqWindowlessTrack(
            from: wrongPID, expectedProcessIdentifier: 1234, sampledAt: sampleDate
        ))

        let wrongBundle = DesktopNowPlayingSnapshot(
            bundleIdentifier: "com.spotify.client", processIdentifier: 1234,
            title: snapshot.title, artist: snapshot.artist, album: snapshot.album,
            duration: snapshot.duration, elapsedTime: snapshot.elapsedTime,
            playbackRate: snapshot.playbackRate, timestamp: snapshot.timestamp
        )
        XCTAssertNil(DesktopPlayerMetadata.qqWindowlessTrack(
            from: wrongBundle, expectedProcessIdentifier: 1234, sampledAt: sampleDate
        ))
    }

    func testQQMediaRemoteSnapshotKeepsPauseAndClampsPosition() throws {
        let sampleDate = Date(timeIntervalSince1970: 1_800_000_000)
        let paused = DesktopNowPlayingSnapshot(
            bundleIdentifier: NowPlayingSource.qqMusic.bundleIdentifier, processIdentifier: 1234,
            title: "Song", artist: "Artist", album: "", duration: 250,
            elapsedTime: 47, playbackRate: 0, timestamp: sampleDate.timeIntervalSince1970 - 60
        )
        let pausedTrack = try XCTUnwrap(DesktopPlayerMetadata.qqWindowlessTrack(
            from: paused, expectedProcessIdentifier: 1234, sampledAt: sampleDate
        ))
        XCTAssertFalse(pausedTrack.isPlaying)
        XCTAssertEqual(pausedTrack.elapsedAtSnapshot, 47, accuracy: 0.001)

        let nearEnd = DesktopNowPlayingSnapshot(
            bundleIdentifier: NowPlayingSource.qqMusic.bundleIdentifier, processIdentifier: 1234,
            title: "Song", artist: "Artist", album: "", duration: 250,
            elapsedTime: 248, playbackRate: 2, timestamp: sampleDate.timeIntervalSince1970 - 5
        )
        let endedTrack = try XCTUnwrap(DesktopPlayerMetadata.qqWindowlessTrack(
            from: nearEnd, expectedProcessIdentifier: 1234, sampledAt: sampleDate
        ))
        XCTAssertEqual(endedTrack.elapsedAtSnapshot, 250, accuracy: 0.001)

        let malformed = DesktopNowPlayingSnapshot(
            bundleIdentifier: NowPlayingSource.qqMusic.bundleIdentifier, processIdentifier: 1234,
            title: "Song", artist: "Artist", album: "", duration: .infinity,
            elapsedTime: 0, playbackRate: 1, timestamp: sampleDate.timeIntervalSince1970
        )
        XCTAssertNil(DesktopPlayerMetadata.qqWindowlessTrack(
            from: malformed, expectedProcessIdentifier: 1234, sampledAt: sampleDate
        ))
    }

    func testQQWindowlessTransportEdgesFreezeAndResumeClockAcrossInterruption() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = DesktopNowPlayingSnapshot(
            bundleIdentifier: NowPlayingSource.qqMusic.bundleIdentifier, processIdentifier: 1234,
            title: "Song", artist: "Artist", album: "", duration: 250,
            elapsedTime: 20, playbackRate: 1.5, timestamp: start.timeIntervalSince1970
        )
        let playing = try XCTUnwrap(DesktopPlayerMetadata.qqWindowlessTrack(
            from: snapshot, expectedProcessIdentifier: 1234, sampledAt: start,
            playbackState: true
        ))
        let pauseAt = start.addingTimeInterval(2)
        let paused = try XCTUnwrap(DesktopPlayerMetadata.qqWindowlessTrack(
            from: snapshot, expectedProcessIdentifier: 1234, sampledAt: pauseAt,
            playbackState: false, previous: playing
        ))
        XCTAssertFalse(paused.isPlaying)
        XCTAssertEqual(paused.elapsedAtSnapshot, 23, accuracy: 0.001)
        XCTAssertEqual(paused.estimatedElapsed(at: pauseAt.addingTimeInterval(30)), 23, accuracy: 0.001)

        let resumeAt = pauseAt.addingTimeInterval(8)
        let resumed = try XCTUnwrap(DesktopPlayerMetadata.qqWindowlessTrack(
            from: snapshot, expectedProcessIdentifier: 1234, sampledAt: resumeAt,
            playbackState: true, previous: paused
        ))
        XCTAssertTrue(resumed.isPlaying)
        XCTAssertEqual(resumed.elapsedAtSnapshot, 23, accuracy: 0.001)
        XCTAssertEqual(resumed.estimatedElapsed(at: resumeAt.addingTimeInterval(2)), 26, accuracy: 0.001)
    }

    func testQQPlaybackStateRequiresAnUnambiguousTransportLabel() {
        XCTAssertEqual(DesktopPlayerMetadata.qqPlaybackState(from: ["暂停"]), true)
        XCTAssertEqual(DesktopPlayerMetadata.qqPlaybackState(from: ["Play"]), false)
        XCTAssertNil(DesktopPlayerMetadata.qqPlaybackState(from: []))
        XCTAssertNil(DesktopPlayerMetadata.qqPlaybackState(from: ["暂停", "播放"]))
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
        XCTAssertNil(intro.previousIndex)
        XCTAssertNil(intro.activeIndex)
        XCTAssertEqual(intro.nextIndex, 0)
        XCTAssertEqual(intro.nextText, "Waiting in a car")
        XCTAssertEqual(intro.nextWakeTime ?? -1, 8.0, accuracy: 0.001)

        // Mid-way through line 0 -> active progress = 0.5, nextText = line 1, wake = 12.0
        let mid0 = try XCTUnwrap(lyrics.frame(at: 10.0, trackDuration: 243))
        XCTAssertFalse(mid0.isInterlude)
        XCTAssertNil(mid0.previousIndex)
        XCTAssertEqual(mid0.activeIndex, 0)
        XCTAssertEqual(mid0.nextIndex, 1)
        XCTAssertEqual(mid0.activeText, "Waiting in a car")
        XCTAssertEqual(mid0.nextText, "Waiting for a ride in the dark")
        XCTAssertEqual(mid0.activeProgress, 0.5, accuracy: 0.001)
        XCTAssertEqual(mid0.nextWakeTime ?? -1, 12.0, accuracy: 0.001)

        // Explicit blank timestamp at 16.50 -> instrumental break with nextText skipping blank to 24.0
        let gap = try XCTUnwrap(lyrics.frame(at: 18.0, trackDuration: 243))
        XCTAssertTrue(gap.isInterlude)
        XCTAssertEqual(gap.previousIndex, 1)
        XCTAssertEqual(gap.nextIndex, 3)
        XCTAssertEqual(gap.previousText, "Waiting for a ride in the dark")
        XCTAssertEqual(gap.nextText, "The night city grows")
        XCTAssertEqual(gap.nextWakeTime ?? -1, 24.0, accuracy: 0.001)

        // Final line -> active with nil nextWakeTime and clamped sweep
        let final = try XCTUnwrap(lyrics.frame(at: 29.0, trackDuration: 243))
        XCTAssertFalse(final.isInterlude)
        XCTAssertEqual(final.previousIndex, 1)
        XCTAssertEqual(final.activeIndex, 3)
        XCTAssertNil(final.nextIndex)
        XCTAssertEqual(final.activeText, "The night city grows")
        XCTAssertNil(final.nextText)
        XCTAssertEqual(final.activeProgress, 0.5, accuracy: 0.01)
    }

    func testLyricsRequireExactRecordingAndPreferTheMatchingAlbum() throws {
        let json = #"[{"trackName":"Track (Live)","artistName":"Artist","plainLyrics":"wrong"},"# +
            #"{"trackName":"Track","artistName":"Other","plainLyrics":"wrong"},"# +
            #"{"trackName":"Track","artistName":"Artist","albumName":"Old","duration":110,"plainLyrics":"old"},"# +
            #"{"trackName":"Track","artistName":"Artist","albumName":"Album","duration":100,"plainLyrics":"wanted"}]"#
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

    func testDesktopClockUsesObservedEdgeAndKeepsFractionOnPauseAndResume() {
        var calibrator = DesktopClockCalibrator()
        func sample(_ second: Double, _ wall: Double, _ estimate: Double?, playing: Bool = true) -> DesktopClockCalibrator.Calibration {
            calibrator.evaluate(source: .qqMusic, trackID: "record", rawElapsed: second, duration: 240,
                                isPlaying: playing, currentEstimatedElapsed: estimate, sampledAt: Date(timeIntervalSince1970: wall))
        }
        XCTAssertTrue(sample(16, 0, nil).shouldSnap)
        XCTAssertFalse(sample(16, 0.6, 16.8).shouldSnap)
        let edge = sample(17, 0.68, 16.88)
        XCTAssertTrue(edge.shouldSnap)
        XCTAssertEqual(edge.elapsed, 17.04, accuracy: 0.001)
        XCTAssertEqual(sample(17, 1.11, 17.47, playing: false).elapsed, 17.47, accuracy: 0.001)
        XCTAssertEqual(sample(17, 3.11, 17.47).elapsed, 17.47, accuracy: 0.001)
        XCTAssertTrue(sample(5, 3.31, 17.67).shouldSnap)
        XCTAssertFalse(sample(7, 5.31, 7.35).shouldSnap)
    }

    func testDesktopClockSurvivesAppNapRepaintLagWithoutRewindingOrSkippingSeconds() {
        // Replays real macOS App Nap UI repaint behavior captured on background QQ Music:
        // true audio = 44.31 + t, while the AX label stalls up to ~2.1s, skips +2 seconds,
        // and occasionally emits a +1 transition nearly 1.0s late (48 -> 49 at true audio 49.98s).
        var calibrator = DesktopClockCalibrator()
        var anchorElapsed: TimeInterval = 0
        var anchorWall: TimeInterval = 0
        var initialized = false

        func feed(_ raw: Double, at wall: TimeInterval) -> DesktopClockCalibrator.Calibration {
            let est: TimeInterval? = initialized ? (anchorElapsed + (wall - anchorWall)) : nil
            let cal = calibrator.evaluate(
                source: .qqMusic,
                trackID: "qq-appnap",
                rawElapsed: raw,
                duration: 320,
                isPlaying: true,
                currentEstimatedElapsed: est,
                sampledAt: Date(timeIntervalSince1970: wall)
            )
            if !initialized || cal.shouldSnap {
                anchorElapsed = cal.elapsed
                anchorWall = wall
                initialized = true
            }
            return cal
        }

        // Initial lock on crisp 44 -> 45 edge at t=0.688s (true audio ≈ 45.00s)
        XCTAssertTrue(feed(44, at: 0.00).shouldSnap)
        XCTAssertFalse(feed(44, at: 0.20).shouldSnap)
        XCTAssertFalse(feed(44, at: 0.40).shouldSnap)
        XCTAssertFalse(feed(44, at: 0.60).shouldSnap)
        let lock = feed(45, at: 0.688)
        XCTAssertTrue(lock.shouldSnap)
        XCTAssertEqual(lock.elapsed, 45.044, accuracy: 0.01)

        // QQ Music freezes on 45 for 2.16s (App Nap coalescing), then jumps +2 to 47,
        // crisp 48, freezes on 48 for 1.95s, emits a LATE +1 to 49 at audio 49.98s, then +2 to 51, 52, +2 to 54.
        let schedule: [(wall: TimeInterval, raw: Double)] = [
            (0.88, 45), (1.08, 45), (1.28, 45), (1.48, 45), (1.68, 45),
            (1.88, 45), (2.08, 45), (2.28, 45), (2.48, 45), (2.68, 45),
            (2.847, 47), (3.05, 47), (3.25, 47), (3.45, 47), (3.65, 47),
            (3.722, 48), (3.92, 48), (4.12, 48), (4.32, 48), (4.52, 48),
            (4.72, 48), (4.92, 48), (5.12, 48), (5.32, 48), (5.52, 48),
            (5.670, 49), // <-- killer late +1 repaint (true audio 49.98s)! Must NOT rewind!
            (5.87, 49), (6.07, 49), (6.27, 49), (6.47, 49), (6.67, 49),
            (6.730, 51), (7.53, 51), (7.730, 52), (9.50, 52), (9.674, 54)
        ]

        var prevElapsed = lock.elapsed
        for step in schedule {
            let cal = feed(step.raw, at: step.wall)
            XCTAssertFalse(cal.shouldSnap, "App Nap lag at t=\(step.wall) raw=\(step.raw) must not snap")
            XCTAssertGreaterThanOrEqual(cal.elapsed, prevElapsed, "Clock must never jump backwards")
            prevElapsed = cal.elapsed
        }
        // Final clock stays within ~60ms of true audio (44.31 + 9.674 = 53.984s)
        XCTAssertEqual(prevElapsed, 54.03, accuracy: 0.08)

        // Single-track loop restart (54 -> 0) and genuine forward seek (+60s) still snap immediately.
        let loopRestart = feed(0, at: 10.0)
        XCTAssertTrue(loopRestart.shouldSnap)
        XCTAssertEqual(loopRestart.elapsed, 0, accuracy: 0.001)

        let forwardSeek = feed(65, at: 10.2)
        XCTAssertTrue(forwardSeek.shouldSnap)
        XCTAssertEqual(forwardSeek.elapsed, 65.35, accuracy: 0.01)

        // If an initial lock accidentally lands on a late App Nap tick (0.9s behind true audio),
        // the next on-time tick self-corrects forward without rewinding.
        var lateCalibrator = DesktopClockCalibrator()
        _ = lateCalibrator.evaluate(source: .qqMusic, trackID: "late", rawElapsed: 48, duration: 320,
                                    isPlaying: true, currentEstimatedElapsed: nil, sampledAt: Date(timeIntervalSince1970: 5.50))
        let lateLock = lateCalibrator.evaluate(source: .qqMusic, trackID: "late", rawElapsed: 49, duration: 320,
                                               isPlaying: true, currentEstimatedElapsed: 48.52, sampledAt: Date(timeIntervalSince1970: 5.67))
        XCTAssertTrue(lateLock.shouldSnap)
        XCTAssertEqual(lateLock.elapsed, 49.085, accuracy: 0.01)
        // 1.06s later true audio reaches 51.04s while estimate is only 50.145s; QQ ticks 51 -> self-corrects forward!
        let catchUp = lateCalibrator.evaluate(source: .qqMusic, trackID: "late", rawElapsed: 51, duration: 320,
                                              isPlaying: true, currentEstimatedElapsed: 50.145, sampledAt: Date(timeIntervalSince1970: 6.73))
        XCTAssertTrue(catchUp.shouldSnap)
        XCTAssertEqual(catchUp.elapsed, 51.35, accuracy: 0.35)
    }

    func testWordTimingsPreserveSubsecondStartsSpacesAndPauses() throws {
        let words = "[1000,1500](1010,90,0)红(0,0,0) (1400,800,0)叶\n[5000,300](5000,300,0)落"
        let lyrics = try XCTUnwrap(SongLyrics(wordTimed: words))
        XCTAssertEqual(lyrics.lines.first?.text, "红 叶")
        XCTAssertEqual(lyrics.lines[0].words.map(\.start), [1.01, 1.4])
        XCTAssertEqual(lyrics.lines[0].words.map(\.end), [1.1, 2.2])
        let word = lyrics.lines[0].words[1]
        XCTAssertEqual(word.nextHighlightChange(after: 1.2), 1.4)
        XCTAssertLessThan(word.highlightOpacity(at: 1.399), word.highlightOpacity(at: 1.4))
        XCTAssertEqual(word.highlightOpacity(at: 1.5), 1)
        XCTAssertEqual(word.nextHighlightChange(after: 1.6), 2.2)
        XCTAssertNil(word.nextHighlightChange(after: 2.2))
        XCTAssertEqual(lyrics.frame(at: 1.005)?.nextWakeTime, 2.2)
        XCTAssertTrue(lyrics.frame(at: 2.201, trackDuration: 8)?.isInterlude == true)
        XCTAssertTrue(lyrics.frame(at: 5.4, trackDuration: 8)?.isInterlude == true)
        XCTAssertNil(SongLyrics(wordTimed: "[10,20](broken)Text"))
        let line = try XCTUnwrap(SongLyrics(synced: "[00:01.075]A\n[00:01.275]B", plain: nil))
        XCTAssertEqual(line.frame(at: 1.274)?.activeText, "A")
        XCTAssertEqual(line.frame(at: 1.275)?.activeText, "B")
        let held = try XCTUnwrap(SongLyrics(synced: "[00:01.00]Hold\n[00:18.00]Next", plain: nil))
        XCTAssertEqual(held.frame(at: 14)?.activeText, "Hold")
        XCTAssertTrue(line.lines.allSatisfy { $0.words.isEmpty })

        // Apple Music Sing rising-tide motion: smooth liquid fill, monotonic silk lift (no popcorn drop-back),
        // lyrical swell on sustained notes, and soft trailing glow sheen.
        let pre = word.appleMusicMotion(at: 1.39)
        XCTAssertEqual(pre.fill, 0, accuracy: 0.001)
        XCTAssertEqual(pre.lift, 0, accuracy: 0.001)
        XCTAssertEqual(pre.glow, 0, accuracy: 0.001)

        let mid = word.appleMusicMotion(at: 1.80) // mid-way through 0.8s sustained syllable [1.4, 2.2]
        XCTAssertEqual(mid.fill, 0.5, accuracy: 0.02)
        XCTAssertGreaterThan(mid.lift, 1.0) // sustained vocal swell above lifted baseline
        XCTAssertGreaterThan(mid.glow, 1.0)

        let justBeforeEnd = word.appleMusicMotion(at: 2.199)
        let justAfterEnd = word.appleMusicMotion(at: 2.201)
        XCTAssertEqual(justBeforeEnd.glow, justAfterEnd.glow, accuracy: 0.02, "Glow must stay C0-continuous across word.end")

        let post = word.appleMusicMotion(at: 2.35) // 0.15s after end: stays elevated at ~1.0 while glow trails softly
        XCTAssertEqual(post.fill, 1.0, accuracy: 0.001)
        XCTAssertEqual(post.lift, 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(post.glow, 0.25)

        let settled = word.appleMusicMotion(at: 3.00) // settled: stays illuminated & elevated with soft residual sheen
        XCTAssertEqual(settled.fill, 1.0, accuracy: 0.001)
        XCTAssertEqual(settled.lift, 1.0, accuracy: 0.001)
        XCTAssertEqual(settled.glow, 0.16, accuracy: 0.01)
    }

    func testTraditionalChineseLyricDetectionAndContextualWordConversion() throws {
        XCTAssertEqual(SongLyrics.detectsTraditionalPreference(displayed: "愛是個什麼東西", source: "爱是个什么东西"), true)
        XCTAssertEqual(SongLyrics.detectsTraditionalPreference(displayed: "爱是个什么东西", source: "爱是个什么东西"), false)
        // Script-neutral lines must return nil (inconclusive) without overriding existing preference.
        XCTAssertNil(SongLyrics.detectsTraditionalPreference(displayed: "Midnight City", source: "Midnight City"))
        XCTAssertNil(SongLyrics.detectsTraditionalPreference(displayed: "我不哭", source: "我不哭"))

        let simplified = try XCTUnwrap(SongLyrics(wordTimed: "[1000,1200](1000,300,0)头(1300,300,0)发(1600,300,0)皇(1900,300,0)后"))
        let traditional = simplified.convertingToTraditionalChinese()
        XCTAssertEqual(traditional.lines.first?.text, "頭髮皇后")
        XCTAssertEqual(traditional.lines.first?.words.map(\.text), ["頭", "髮", "皇", "后"])
        XCTAssertEqual(traditional.lines.first?.words.map(\.start), [1.0, 1.3, 1.6, 1.9])
        XCTAssertEqual(traditional.lines.first?.words.map(\.end), [1.3, 1.6, 1.9, 2.2])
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

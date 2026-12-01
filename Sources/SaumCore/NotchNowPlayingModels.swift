import Foundation

public enum NowPlayingSource: String, Codable, Equatable, Sendable {
    case appleMusic, spotify, qqMusic, netEase

    public var bundleIdentifier: String {
        switch self {
        case .appleMusic: "com.apple.Music"
        case .spotify: "com.spotify.client"
        case .qqMusic: "com.tencent.QQMusicMac"
        case .netEase: "com.netease.163music"
        }
    }

    public var usesAccessibility: Bool { self == .qqMusic || self == .netEase }

    public func name(in language: AppLanguage) -> String {
        switch self {
        case .appleMusic: "Apple Music"
        case .spotify: "Spotify"
        case .qqMusic: L10n.string("notch.music.qq", language: language)
        case .netEase: L10n.string("notch.music.netease", language: language)
        }
    }

    public var displayName: String { name(in: .system) }

    public var symbolName: String {
        switch self {
        case .appleMusic: "music.note"
        case .spotify: "waveform"
        case .qqMusic: "music.note"
        case .netEase: "opticaldisc"
        }
    }
}

/// Immutable snapshot of the currently active music track for Notch Island resting ears and player card.
public struct NowPlayingTrack: Equatable, Sendable {
    public let source: NowPlayingSource
    public let trackID: String
    public let title: String
    public let artist: String
    public let album: String
    public let duration: TimeInterval
    public let elapsedAtSnapshot: TimeInterval
    public let snapshotDate: Date
    public let isPlaying: Bool
    public let playbackRate: Double
    public let artworkURL: URL?
    public let liveLyric: PlayerLyricCue?
    public let usesLyricClock: Bool
    public let canSeek: Bool

    public init(
        source: NowPlayingSource,
        trackID: String,
        title: String,
        artist: String,
        album: String = "",
        duration: TimeInterval,
        elapsedAtSnapshot: TimeInterval,
        snapshotDate: Date = Date(),
        isPlaying: Bool,
        playbackRate: Double = 1,
        artworkURL: URL? = nil,
        canSeek: Bool? = nil,
        liveLyric: PlayerLyricCue? = nil,
        usesLyricClock: Bool = false
    ) {
        self.source = source
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration.isFinite ? max(0, duration) : 0
        let safeElapsed = elapsedAtSnapshot.isFinite ? max(0, elapsedAtSnapshot) : 0
        self.elapsedAtSnapshot = self.duration > 0 ? min(safeElapsed, self.duration) : safeElapsed
        self.snapshotDate = snapshotDate
        self.isPlaying = isPlaying
        self.playbackRate = playbackRate.isFinite && playbackRate > 0 ? min(playbackRate, 16) : 1
        self.artworkURL = artworkURL
        self.liveLyric = liveLyric
        self.usesLyricClock = usesLyricClock
        self.canSeek = canSeek ?? !source.usesAccessibility
    }

    public var subtitle: String {
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let alb = album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !a.isEmpty && !alb.isEmpty {
            return "\(a) · \(alb)"
        }
        return !a.isEmpty ? a : alb
    }

    public func estimatedElapsed(at now: Date) -> TimeInterval {
        let delta = isPlaying ? max(0, now.timeIntervalSince(snapshotDate)) * playbackRate : 0
        let raw = max(0, elapsedAtSnapshot + delta)
        return duration > 0 ? min(raw, duration) : raw
    }

    public func progressFraction(at now: Date) -> Double {
        guard duration > 0.5 else { return 0 }
        return min(max(estimatedElapsed(at: now) / duration, 0), 1)
    }

    public func remainingSeconds(at now: Date) -> TimeInterval {
        guard duration > 0 else { return 0 }
        return max(0, duration - estimatedElapsed(at: now))
    }

    public func updating(
        isPlaying: Bool? = nil,
        playbackRate: Double? = nil,
        elapsed: TimeInterval? = nil,
        snapshotDate: Date = Date(),
        artworkURL: URL?? = nil,
        album: String? = nil,
        canSeek: Bool? = nil,
        duration: TimeInterval? = nil,
        liveLyric: PlayerLyricCue?? = nil,
        usesLyricClock: Bool? = nil
    ) -> NowPlayingTrack {
        NowPlayingTrack(
            source: source,
            trackID: trackID,
            title: title,
            artist: artist,
            album: album ?? self.album,
            duration: duration ?? self.duration,
            elapsedAtSnapshot: elapsed ?? estimatedElapsed(at: snapshotDate),
            snapshotDate: snapshotDate,
            isPlaying: isPlaying ?? self.isPlaying,
            playbackRate: playbackRate ?? self.playbackRate,
            artworkURL: artworkURL ?? self.artworkURL,
            canSeek: canSeek ?? self.canSeek,
            liveLyric: liveLyric ?? self.liveLyric,
            usesLyricClock: usesLyricClock ?? self.usesLyricClock
        )
    }

    public static func formatClock(_ rawSeconds: TimeInterval) -> String {
        guard rawSeconds.isFinite else { return "0:00" }
        let total = max(0, Int(rawSeconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

/// Bracket an integer-clock edge with two real sample times, preserving fractional position on pause,
/// while tolerating one-sided macOS App Nap UI repaint coalescing on background desktop players.
package struct DesktopClockCalibrator: Sendable {
    package struct Calibration: Equatable, Sendable {
        package let elapsed: TimeInterval
        package let shouldSnap: Bool
    }

    private struct State: Sendable {
        let trackID: String
        let second: Int
        let sampledAt: Date
        let playing: Bool
        let locked: Bool
        let aheadTransitions: Int
    }
    private var states: [NowPlayingSource: State] = [:]
    package init() {}

    package mutating func evaluate(
        source: NowPlayingSource, trackID: String, rawElapsed: TimeInterval, duration: TimeInterval,
        isPlaying: Bool, currentEstimatedElapsed estimate: TimeInterval?, sampledAt: Date
    ) -> Calibration {
        guard duration > 0, rawElapsed.isFinite, rawElapsed >= 0 else {
            return Calibration(elapsed: 0, shouldSnap: false)
        }
        let raw = min(duration, rawElapsed)
        let second = Int(raw)
        let previous = states[source].flatMap { $0.trackID == trackID ? $0 : nil }
        var locked = previous?.locked == true
        var aheadTransitions = previous?.aheadTransitions ?? 0
        defer {
            states[source] = State(
                trackID: trackID,
                second: second,
                sampledAt: sampledAt,
                playing: isPlaying,
                locked: locked,
                aheadTransitions: aheadTransitions
            )
        }
        let estimated = estimate ?? raw
        let withinSecond = min(duration, min(raw + 0.999, max(raw, estimated)))
        guard isPlaying else {
            locked = false
            aheadTransitions = 0
            let pauseChanged = previous?.second != second || previous?.playing == true
            return Calibration(elapsed: pauseChanged ? withinSecond : estimated, shouldSnap: pauseChanged)
        }
        guard let previous else {
            locked = false
            aheadTransitions = 0
            return Calibration(elapsed: second == 0 ? raw : min(duration, raw + 0.35), shouldSnap: true)
        }
        let step = second - previous.second
        let interval = sampledAt.timeIntervalSince(previous.sampledAt)

        // Resuming playback on the same displayed second keeps its saved sub-second fraction.
        if step == 0 && !previous.playing {
            aheadTransitions = 0
            return Calibration(elapsed: withinSecond, shouldSnap: true)
        }

        // Any decrease in displayed second is a genuine rewind or single-track loop restart.
        if step < 0 {
            locked = false
            aheadTransitions = 0
            return Calibration(elapsed: second == 0 ? raw : min(duration, raw + 0.35), shouldSnap: true)
        }

        // Tightly bracketed positive transition while playing (step 1..3 covers normal ticks and App Nap catch-ups).
        if previous.playing, step >= 1, step <= 3, interval > 0, interval <= 0.45 {
            let atEdge = min(duration, raw + interval / 2)
            if !locked && step == 1 {
                locked = true
                aheadTransitions = 0
                return Calibration(elapsed: atEdge, shouldSnap: true)
            }
            if !locked && atEdge > estimated + 0.14 {
                aheadTransitions = 0
                return Calibration(elapsed: atEdge, shouldSnap: true)
            }
            if locked {
                // One-sided floor-clock physics: an integer label can lag due to App Nap coalescing,
                // but cannot legitimately run ahead of true audio.
                // 1) If raw jumped ahead of our estimate (earlier late lock or small forward seek), tighten forward.
                if atEdge > estimated + 0.14 {
                    aheadTransitions = 0
                    return Calibration(elapsed: atEdge, shouldSnap: true)
                }
                // 2) Consistent with floor(trueAudio) == raw (even when App Nap delayed the repaint up to ~1s).
                if estimated <= raw + 1.25 {
                    aheadTransitions = 0
                    return Calibration(elapsed: estimated, shouldSnap: false)
                }
                // 3) Require consecutive ahead transitions before rewinding, filtering isolated App Nap bursts.
                aheadTransitions += 1
                if aheadTransitions >= 2 {
                    aheadTransitions = 0
                    return Calibration(elapsed: atEdge, shouldSnap: true)
                }
                return Calibration(elapsed: estimated, shouldSnap: false)
            }
        }

        // Stale-label hold (step == 0) or coarse-poll progression (interval > 0.45):
        // Tolerate up to 3.0s of one-sided App Nap UI freeze while catching genuine forward jumps promptly.
        if estimated >= raw - 0.14 && estimated < raw + 3.0 {
            if step >= 1 && estimated <= raw + 1.25 {
                aheadTransitions = 0
            }
            return Calibration(elapsed: estimated, shouldSnap: false)
        }

        // Genuine large forward seek or prolonged (>3s) playback stall.
        locked = false
        aheadTransitions = 0
        return Calibration(elapsed: min(duration, raw + 0.35), shouldSnap: true)
    }

    package mutating func reset(source: NowPlayingSource) {
        states[source] = nil
    }

    package mutating func resetAll() {
        states.removeAll()
    }
}

/// Pure parsers for Apple Music (`com.apple.Music.playerInfo`) and Spotify (`com.spotify.client.PlaybackStateChanged`)
/// distributed notifications.
public enum NowPlayingNotificationParser {
    public enum ParseOutcome: Equatable, Sendable {
        case track(NowPlayingTrack)
        case stopped
        case ignored
    }

    public static func parseAppleMusic(
        userInfo: [AnyHashable: Any],
        now: Date = Date(),
        previousTrack: NowPlayingTrack? = nil
    ) -> ParseOutcome {
        let stateRaw = (userInfo["Player State"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if stateRaw == "stopped" {
            return .stopped
        }
        guard stateRaw == "playing" || stateRaw == "paused" else {
            return .ignored
        }
        let title = (userInfo["Name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return .ignored }

        let artist = (userInfo["Artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let album = (userInfo["Album"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let totalMs = doubleValue(userInfo["Total Time"]) ?? 0
        let duration = totalMs > 0 ? totalMs / 1000.0 : 0

        let rawID: String = {
            if let num = userInfo["PersistentID"] as? NSNumber {
                return "am-\(num.int64Value)"
            }
            if let str = userInfo["PersistentID"] as? String, !str.isEmpty {
                return "am-\(str)"
            }
            return "am-\(title)|\(artist)|\(album)"
        }()

        let isSameTrack = previousTrack?.source == .appleMusic && previousTrack?.trackID == rawID
        let elapsed = isSameTrack ? (previousTrack?.estimatedElapsed(at: now) ?? 0) : 0

        return .track(
            NowPlayingTrack(
                source: .appleMusic,
                trackID: rawID,
                title: title,
                artist: artist,
                album: album,
                duration: duration,
                elapsedAtSnapshot: elapsed,
                snapshotDate: now,
                isPlaying: stateRaw == "playing"
            )
        )
    }

    public static func parseSpotify(
        userInfo: [AnyHashable: Any],
        now: Date = Date(),
        previousTrack: NowPlayingTrack? = nil
    ) -> ParseOutcome {
        let stateRaw = (userInfo["Player State"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if stateRaw == "stopped" {
            return .stopped
        }
        guard stateRaw == "playing" || stateRaw == "paused" else {
            return .ignored
        }
        let title = (userInfo["Name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return .ignored }

        let artist = (userInfo["Artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let album = (userInfo["Album"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDur = doubleValue(userInfo["Duration"]) ?? 0
        // Spotify distributed notifications report seconds, though some versions report ms (> 10_000).
        let duration = rawDur > 10_000 ? rawDur / 1000.0 : rawDur

        let rawID: String = {
            if let str = userInfo["Track ID"] as? String, !str.isEmpty {
                return "sp-\(str)"
            }
            return "sp-\(title)|\(artist)|\(album)"
        }()

        let isSameTrack = previousTrack?.source == .spotify && previousTrack?.trackID == rawID
        let position = doubleValue(userInfo["Playback Position"])
            ?? (isSameTrack ? previousTrack?.estimatedElapsed(at: now) : nil)
            ?? 0

        let artworkURL: URL? = (userInfo["Artwork URL"] as? String).flatMap(URL.init(string:))
            ?? (isSameTrack ? previousTrack?.artworkURL : nil)

        return .track(
            NowPlayingTrack(
                source: .spotify,
                trackID: rawID,
                title: title,
                artist: artist,
                album: album,
                duration: duration,
                elapsedAtSnapshot: position,
                snapshotDate: now,
                isPlaying: stateRaw == "playing",
                artworkURL: artworkURL
            )
        )
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }
}

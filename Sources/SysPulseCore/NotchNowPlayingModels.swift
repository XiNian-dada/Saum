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
    public let artworkURL: URL?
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
        artworkURL: URL? = nil,
        canSeek: Bool? = nil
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
        self.artworkURL = artworkURL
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
        let delta = isPlaying ? max(0, now.timeIntervalSince(snapshotDate)) : 0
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
        elapsed: TimeInterval? = nil,
        snapshotDate: Date = Date(),
        artworkURL: URL?? = nil,
        album: String? = nil,
        canSeek: Bool? = nil
    ) -> NowPlayingTrack {
        NowPlayingTrack(
            source: source,
            trackID: trackID,
            title: title,
            artist: artist,
            album: album ?? self.album,
            duration: duration,
            elapsedAtSnapshot: elapsed ?? estimatedElapsed(at: snapshotDate),
            snapshotDate: snapshotDate,
            isPlaying: isPlaying ?? self.isPlaying,
            artworkURL: artworkURL ?? self.artworkURL,
            canSeek: canSeek ?? self.canSeek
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

/// Calibrates integer-second quantized desktop player clocks (e.g. QQ Music / NetEase) by locking onto
/// crisp integer-second tick edges (`N -> N+1`), cutting lyric-to-audio drift from ±1.25s down to ~±0.10s.
package struct DesktopClockCalibrator: Sendable {
    package struct Calibration: Equatable, Sendable {
        package let elapsed: TimeInterval
        package let shouldSnap: Bool
    }

    private struct State: Sendable {
        var trackID: String
        var rawSecond: Int
        var calibrated: Bool
    }

    private var states: [NowPlayingSource: State] = [:]

    package init() {}

    /// Evaluates a freshly sampled integer-second reading against the current estimated playback clock.
    /// `sampleHalfWindow` is half the sampling cadence (~0.10s at 200ms polling).
    package mutating func evaluate(
        source: NowPlayingSource,
        trackID: String,
        rawElapsed: TimeInterval,
        duration: TimeInterval,
        isPlaying: Bool,
        currentEstimatedElapsed: TimeInterval?,
        sampleHalfWindow: TimeInterval = 0.10
    ) -> Calibration {
        guard duration > 0, rawElapsed.isFinite, rawElapsed >= 0 else {
            return Calibration(elapsed: max(0, rawElapsed), shouldSnap: false)
        }
        let clampedRaw = min(rawElapsed, duration)
        let rawSec = Int(clampedRaw.rounded(.down))

        if !isPlaying {
            states[source] = State(trackID: trackID, rawSecond: rawSec, calibrated: false)
            return Calibration(elapsed: clampedRaw, shouldSnap: false)
        }

        guard let prev = states[source], prev.trackID == trackID else {
            let initial = rawSec > 0 ? min(duration, Double(rawSec) + 0.35) : 0
            states[source] = State(trackID: trackID, rawSecond: rawSec, calibrated: rawSec == 0)
            return Calibration(elapsed: initial, shouldSnap: true)
        }

        let step = rawSec - prev.rawSecond
        if step == 0 {
            if let est = currentEstimatedElapsed, abs(est - (Double(rawSec) + 0.5)) > 1.15 {
                states[source] = State(trackID: trackID, rawSecond: rawSec, calibrated: false)
                return Calibration(elapsed: min(duration, Double(rawSec) + 0.35), shouldSnap: true)
            }
            return Calibration(elapsed: currentEstimatedElapsed ?? clampedRaw, shouldSnap: false)
        }

        if step == 1 || step == 2 {
            let edgeElapsed = min(duration, Double(rawSec) + sampleHalfWindow)
            let drift = currentEstimatedElapsed.map { abs($0 - edgeElapsed) } ?? .greatestFiniteMagnitude
            let shouldSnap = !prev.calibrated || drift > 0.22
            states[source] = State(trackID: trackID, rawSecond: rawSec, calibrated: true)
            return Calibration(elapsed: edgeElapsed, shouldSnap: shouldSnap)
        }

        let jumped = min(duration, Double(rawSec) + 0.35)
        states[source] = State(trackID: trackID, rawSecond: rawSec, calibrated: false)
        return Calibration(elapsed: jumped, shouldSnap: true)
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

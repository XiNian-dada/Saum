import Foundation

/// Per-player generation gate: a startup snapshot is valid only if no newer event arrived.
public struct NowPlayingBaselineGate: Sendable {
    private var generations: [NowPlayingSource: UInt64] = [:]

    public init() {}
    public static func shouldQuery(isPlayerRunning: Bool) -> Bool { isPlayerRunning }
    public mutating func generation(for source: NowPlayingSource) -> UInt64 { generations[source, default: 0] }
    public mutating func noteUpdate(for source: NowPlayingSource) { generations[source, default: 0] &+= 1 }
    public func acceptsBaseline(for source: NowPlayingSource, capturedGeneration: UInt64) -> Bool {
        generations[source, default: 0] == capturedGeneration
    }

    /// Parses seven tab-delimited AppleScript fields: state, title, artist, album, ID,
    /// duration, and position. AppleScript duration for Music is seconds; its notification
    /// parser expects milliseconds. Spotify duration is milliseconds (parser accepts ms or s),
    /// while both players' positions are seconds (Spotify parser consumes seconds directly).
    public static func parseBaselineOutput(source: NowPlayingSource, stdout: String) -> NowPlayingNotificationParser.ParseOutcome {
        let output = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if output.lowercased() == "stopped" { return .stopped }
        guard source == .appleMusic || source == .spotify else { return .ignored }
        let fields = output.components(separatedBy: "\t")
        guard fields.count == 7,
              let duration = Double(fields[5]), let position = Double(fields[6]),
              duration.isFinite, position.isFinite else { return .ignored }
        let info: [AnyHashable: Any]
        if source == .appleMusic {
            info = ["Player State": fields[0], "Name": fields[1], "Artist": fields[2], "Album": fields[3],
                    "PersistentID": fields[4], "Total Time": duration * 1000, "Player Position": position]
            return NowPlayingNotificationParser.parseAppleMusic(userInfo: info)
        }
        info = ["Player State": fields[0], "Name": fields[1], "Artist": fields[2], "Album": fields[3],
                "Track ID": fields[4], "Duration": duration, "Playback Position": position]
        return NowPlayingNotificationParser.parseSpotify(userInfo: info)
    }
}

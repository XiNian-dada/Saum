import Foundation

public enum DesktopPlayerMetadata {
    /// QQ Music exposes its current transport state through the app-level playback menu
    /// even when its main player window has been closed.
    public static func qqPlaybackState(from labels: [String]) -> Bool? {
        let play = ["播放", "继续播放", "开始播放", "Play", "Resume"]
        let pause = ["暂停", "暂停播放", "Pause"]
        let isPlaying = labels.contains(where: pause.contains)
        let isPaused = labels.contains(where: play.contains)
        guard isPlaying != isPaused else { return nil }
        return isPlaying
    }

    /// Keep a known QQ track usable when its AX player window disappears, using the app-level
    /// transport menu when available. Expire it at the known track end rather than treating a
    /// missing window as proof that playback stopped.
    public static func windowlessQQTrack(
        from previous: NowPlayingTrack,
        playbackLabels: [String],
        sampledAt: Date
    ) -> NowPlayingTrack? {
        guard previous.source == .qqMusic else { return nil }
        let elapsed = previous.estimatedElapsed(at: sampledAt)
        if previous.duration > 0, elapsed >= previous.duration { return nil }
        let isPlaying = qqPlaybackState(from: playbackLabels) ?? previous.isPlaying
        return previous.updating(isPlaying: isPlaying, elapsed: elapsed, snapshotDate: sampledAt, liveLyric: .some(nil))
    }

    public static func recordingIndex(for track: NowPlayingTrack, candidates: [(title: String, artists: [String], duration: Double, album: String)]) -> Int? {
        func key(_ s: String) -> String {
            s.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .widthInsensitive], locale: L10n.posixLocale)
        }
        let title = key(track.title), artist = key(track.artist)
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        let matches = candidates.indices.filter { i in
            let item = candidates[i]
            let names = item.artists.map(key).filter { !$0.isEmpty }
            let sameArtists: Bool
            if names.count == 1 {
                sameArtists = names[0] == artist
            } else {
                sameArtists = ["/", "、", ";", "；", ",", "，", " & "].contains { separator in
                    let listed = artist.components(separatedBy: separator).map(key)
                    return listed.count == names.count && Set(listed) == Set(names)
                }
            }
            return key(item.title) == title && sameArtists
                && (track.album.isEmpty || key(track.album) == key(item.album))
                && (track.duration == 0 || abs(item.duration - track.duration) <= 4)
        }
        if track.duration == 0 { return matches.first }
        return matches.min { abs(candidates[$0].duration - track.duration) < abs(candidates[$1].duration - track.duration) }
    }

    public static func clock(_ text: String) -> TimeInterval? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts[0].count <= 3, !parts[0].isEmpty else { return nil }
        var value = 0
        for (index, part) in parts.enumerated() {
            guard part.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(part),
                  index == 0 || (part.count == 2 && number < 60) else { return nil }
            value = value * 60 + number
        }
        return TimeInterval(value)
    }

    /// A desktop slider may expose the elapsed and total clocks together as its value description.
    public static func playbackTimes(_ value: String) -> (elapsed: TimeInterval, duration: TimeInterval)? {
        let parts = value.components(separatedBy: "/")
        guard parts.count == 2, let elapsed = clock(parts[0]), let duration = clock(parts[1]),
              duration > 0, elapsed <= duration else { return nil }
        return (elapsed, duration)
    }

    public static func song(_ label: String, source: NowPlayingSource) -> (title: String, artist: String)? {
        var text = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 1024 else { return nil }
        let separators: [String]
        switch source {
        case .qqMusic:
            guard let prefix = ["歌曲名：", "歌曲名:", "Song title: ", "Song name: "].first(where: text.hasPrefix) else { return nil }
            text.removeFirst(prefix.count)
            separators = [" - 歌手名：", " - 歌手名:", " - Artist: ", " - Singer: "]
        case .netEase:
            for prefix in ["网易云音乐 - ", "NeteaseCloudMusic - ", "NetEase Music - "] where text.hasPrefix(prefix) {
                text.removeFirst(prefix.count)
                break
            }
            separators = [" - ", " — ", " · ", " | "]
        default: return nil
        }
        for separator in separators {
            guard let range = text.range(of: separator, options: .backwards) else { continue }
            let title = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let artist = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !title.isEmpty && !artist.isEmpty { return (title, artist) }
        }
        return nil
    }
}

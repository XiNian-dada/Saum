import Foundation

public struct SongLyrics: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        public let time: TimeInterval
        public let text: String
    }

    public let lines: [Line]
    public let plain: String

    public init?(synced: String?, plain: String?) {
        var timed: [Line] = []
        var offset: TimeInterval = 0
        for row in (synced ?? "").split(whereSeparator: \.isNewline).prefix(2000) {
            var remainder = row[...]
            var times: [Double] = []
            while remainder.first == "[", let end = remainder.firstIndex(of: "]") {
                let tag = remainder[remainder.index(after: remainder.startIndex)..<end]
                remainder = remainder[remainder.index(after: end)...]
                if tag.hasPrefix("offset:"), let ms = Double(tag.dropFirst(7)), ms.isFinite {
                    offset = ms / 1000
                } else {
                    let parts = tag.split(separator: ":")
                    if parts.count == 2, let m = Int(parts[0]), (0...1440).contains(m),
                       let s = Double(parts[1]), (0..<60).contains(s) { times.append(Double(m * 60) + s) }
                }
            }
            let text = remainder.trimmingCharacters(in: .whitespaces)
            for time in times { timed.append(Line(time: time, text: text)) }
        }
        lines = timed.sorted { $0.time < $1.time }.map { Line(time: max(0, $0.time - offset), text: $0.text) }
        let supplied = plain?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.plain = supplied.isEmpty ? lines.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n") : supplied
        if self.plain.isEmpty { return nil }
    }

    public func line(at elapsed: TimeInterval) -> String? {
        var lower = 0, upper = lines.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if lines[middle].time <= elapsed { lower = middle + 1 } else { upper = middle }
        }
        return lower > 0 ? lines[lower - 1].text : nil
    }
}

public struct LyricsRecording: Decodable, Sendable {
    public let trackName: String
    public let artistName: String
    public let albumName: String?
    public let duration: Double?
    public let plainLyrics: String?
    public let syncedLyrics: String?

    public static func match(_ records: [Self], track: NowPlayingTrack) -> SongLyrics? {
        func normalized(_ s: String) -> String {
            s.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: L10n.posixLocale)
        }
        let title = normalized(track.title), artist = normalized(track.artist), album = normalized(track.album)
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        let exact = records.filter { normalized($0.trackName) == title && normalized($0.artistName) == artist }
        let sameAlbum = exact.filter { !album.isEmpty && normalized($0.albumName ?? "") == album }
        let candidates = sameAlbum.isEmpty ? exact : sameAlbum
        let sorted = candidates.sorted { abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration) }
        for candidate in track.duration > 0 ? sorted : candidates {
            if track.duration > 0, let d = candidate.duration, abs(d - track.duration) > 4 { continue }
            if let lyric = SongLyrics(synced: candidate.syncedLyrics, plain: candidate.plainLyrics) { return lyric }
        }
        return nil
    }
}

import Foundation

public enum DesktopPlayerMetadata {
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

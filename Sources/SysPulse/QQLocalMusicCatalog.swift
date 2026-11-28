import Foundation
import SQLite3
import SysPulseCore

/// Read only the current recording and its lyric payload from QQ Music's macOS catalog.
enum QQLocalMusicCatalog {
    private static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Containers/com.tencent.QQMusicMac/Data/Library/Application Support/QQMusicMac", isDirectory: true)

    private static func query<T>(_ path: String, sql: String, parameter: String, read: (OpaquePointer) -> T?) -> T? {
        let file = directory.appendingPathComponent(path)
        guard FileManager.default.isReadableFile(atPath: file.path) else { return nil }
        // With an active WAL, only open if its shared index already exists. Never create sidecars in QQ's container.
        let hasWAL = FileManager.default.fileExists(atPath: file.path + "-wal")
        guard !hasWAL || FileManager.default.isReadableFile(atPath: file.path + "-shm") else { return nil }
        let uri = file.absoluteString + (hasWAL ? "?mode=ro" : "?immutable=1")
        var db: OpaquePointer?
        let status = sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(db) }
        guard status == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        return parameter.withCString {
            guard sqlite3_bind_text(statement, 1, $0, -1, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_clear_bindings(statement) }
            return read(statement)
        }
    }

    static func recording(for track: NowPlayingTrack) -> DesktopMusicCatalog.Recording? {
        let sql = """
        SELECT id, name, singer, album, K_SONG_RESERVE1, K_SONG_RESERVE9, K_SONG_RESERVE12
        FROM SONGS WHERE name = ? LIMIT 17
        """
        return query("qqmusic.sqlite", sql: sql, parameter: track.title) { statement in
            var matches: [Int: DesktopMusicCatalog.Recording] = [:]
            var rows = 0
            func text(_ index: Int32) -> String {
                sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
            }
            while sqlite3_step(statement) == SQLITE_ROW {
                rows += 1
                guard rows <= 16 else { return nil }
                let id = Int(sqlite3_column_int64(statement, 0))
                let artists = text(2).split(whereSeparator: \.isNewline).map(String.init)
                let album = text(3), mid = text(4), seconds = sqlite3_column_double(statement, 6) / 1000
                guard id > 0, mid.utf8.count == 14, mid.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter) }),
                      (1...86400).contains(seconds),
                      DesktopPlayerMetadata.recordingIndex(for: track, candidates: [(text(1), artists, seconds, album)]) != nil else { continue }
                matches[id] = .init(id: mid, album: album, duration: seconds,
                                    artwork: DesktopMusicCatalog.qqArtworkURL(albumMID: text(5)), qqSongID: id)
            }
            return matches.count == 1 ? matches.values.first : nil
        }
    }

    static func lyrics(id: Int) -> SongLyrics? {
        let sql = "SELECT data FROM Cache WHERE keyId = ? AND length(data) <= 270336"
        let archive: Data? = query("iRRCache/rrdbcache.sqlite", sql: sql, parameter: "\(id).qrc") { statement in
            guard sqlite3_step(statement) == SQLITE_ROW, let blob = sqlite3_column_blob(statement, 0) else { return nil }
            return Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 0)))
        }
        guard let archive, let hex = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSString.self, from: archive),
              let xml = QQLyricPayload.decode(hex as String) else { return nil }
        return SongLyrics(qqXML: xml)
    }
}

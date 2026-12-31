import Foundation

enum M3UPlaylistFile {
    private static let maxBytes = 1024 * 1024
    private static let maxEntries = 2000
    private static let invalid = PlayerIssue("无法识别 M3U 歌单。请使用 UTF-8 或带 BOM 的 UTF-16 文件。", code: .invalidPlaylist)

    static func read(from url: URL, music: LocalMusicFiles) throws -> PlaylistImportPreview {
        guard url.isFileURL, ["m3u", "m3u8"].contains(url.pathExtension.lowercased()) else {
            throw PlayerIssue("请选择 .m3u 或 .m3u8 歌单文件。", code: .wrongExtension)
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var error: NSError?, result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { file in
            result = Result { try readBytes(file) }
        }
        if let error { throw error }
        guard let result else { throw invalid }
        let data = try result.get()
        let songs = try music.scan().songs
        return try parse(data, name: url.deletingPathExtension().lastPathComponent, songs: songs)
    }

    private static func readBytes(_ file: URL) throws -> Data {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw invalid }
        if let size = info.fileSize, size > maxBytes { throw tooLarge }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var data = Data()
        while data.count <= maxBytes {
            try Task.checkCancellation()
            guard let bytes = try handle.read(upToCount: min(64 * 1024, maxBytes + 1 - data.count)), !bytes.isEmpty else { break }
            data.append(bytes)
        }
        guard data.count <= maxBytes else { throw tooLarge }
        return data
    }

    private static var tooLarge: PlayerIssue { PlayerIssue("M3U 歌单大小不能超过 1 MiB。", code: .tooLarge) }

    static func parse(_ data: Data, name: String, songs: [LocalSong]) throws -> PlaylistImportPreview {
        guard data.count <= maxBytes else { throw tooLarge }
        let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        guard let raw = String(data: data, encoding: utf16 ? .utf16 : .utf8), !raw.contains("\0") else { throw invalid }
        let text = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
        var byFilename: [String: [LocalSong]] = [:], byTitle: [String: [LocalSong]] = [:]
        for song in songs {
            try Task.checkCancellation()
            let filename = song.originalName ?? "\(song.title).\(song.format.rawValue)"
            byFilename[key(filename), default: []].append(song)
            byTitle[key(song.title), default: []].append(song)
        }

        var title = trimmed(name), metadata = "", seen = Set<String>(), tracks: [Track] = [], total = 0
        for row in text.split(whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            let line = trimmed(String(row))
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                let upper = line.uppercased()
                guard !upper.hasPrefix("#EXT-X-") else { throw PlayerIssue("这是 HLS 直播或媒体清单，不是本地 M3U 歌单。", code: .unsupportedHLS) }
                if upper.hasPrefix("#PLAYLIST:") { title = trimmed(String(line.dropFirst(10))) }
                if upper.hasPrefix("#EXTINF:") {
                    metadata = line.firstIndex(of: ",").map { trimmed(String(line[line.index(after: $0)...])) } ?? ""
                }
                continue
            }
            defer { metadata = "" }
            total += 1
            guard total <= maxEntries else { throw PlayerIssue("M3U 歌单最多支持 \(maxEntries) 条记录，请拆分后导入。", code: .entryLimit) }
            // 清单里的路径只作为匹配线索，永远不打开路径指向的文件或网络地址。
            guard let filename = localFilename(line), let ext = filename.split(separator: ".").last,
                  LocalMusicFiles.supportsInputExtension(String(ext)) else { continue }
            let matches = byFilename[key(filename)] ?? []
            let match: LocalSong?
            if matches.count == 1 { match = matches.first }
            else {
                let entryTitle: String, artist: String?
                if let marker = metadata.range(of: " - ") {
                    artist = key(String(metadata[..<marker.lowerBound]))
                    entryTitle = key(String(metadata[marker.upperBound...]))
                } else { artist = nil; entryTitle = key(metadata) }
                let candidates = matches.isEmpty ? (byTitle[entryTitle] ?? []) : matches.filter { key($0.title) == entryTitle }
                let narrowed = candidates.filter { song in
                    (song.originalName.map { URL(fileURLWithPath: $0).pathExtension.lowercased() } ?? song.format.rawValue) == ext.lowercased()
                        && (artist.map { $0 == key(song.artist) } ?? true)
                }
                match = narrowed.count == 1 ? narrowed.first : nil
            }
            if let match, seen.insert(match.id).inserted { tracks.append(match.track) }
        }
        guard total > 0 else { throw PlayerIssue("M3U 文件中没有歌曲条目。", code: .emptyPlaylist) }
        return .init(title: title.isEmpty ? "M3U 歌单" : String(title.prefix(80)), tracks: tracks, total: total)
    }

    private static func localFilename(_ raw: String) -> String? {
        var path = raw
        if let comma = raw.firstIndex(of: ",") {
            let prefix = trimmed(String(raw[..<comma]))
            let tail = trimmed(String(raw[raw.index(after: comma)...]))
            if prefix.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil,
               tail.hasPrefix("/") || tail.hasPrefix("\\") || tail.contains(":\\") || tail.contains(":/") {
                // 安卓导出的本地条目可能写成「曲目编号, 路径」。
                path = tail
            }
        }
        let unix = path.replacingOccurrences(of: "\\", with: "/")
        if unix.hasPrefix("//") { return nil }
        if let colon = unix.firstIndex(of: ":"),
           !(unix.distance(from: unix.startIndex, to: colon) == 1 && unix[unix.index(after: colon)...].hasPrefix("/")) { return nil }
        guard !unix.hasSuffix("/"), let last = unix.split(separator: "/").last,
              last.contains("."), last.count <= 512 else { return nil }
        return String(last)
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func key(_ text: String) -> String {
        trimmed(text).precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

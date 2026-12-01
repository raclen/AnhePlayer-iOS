import Foundation

enum SongLyrics: Equatable {
    struct Line: Equatable {
        let seconds: Double
        let text: String
    }

    case timed([Line])
    case plain(String)

    static func load(for track: Track) async throws -> SongLyrics? {
        switch MusicPlatform(rawValue: track.source) {
        case .netease: return try await NeteasePresentation.lyrics(for: track)
        case .qq: return try await QQPresentation.lyrics(for: track)
        case nil: return nil
        }
    }

    func activeIndex(at seconds: Double) -> Int? {
        guard case .timed(let lines) = self, seconds.isFinite else { return nil }
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].seconds <= seconds { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }

    private static let timestamp = try! NSRegularExpression(pattern: #"^\[([0-9]{1,4}):([0-5]?[0-9])(?:[.:]([0-9]{1,3}))?\]"#)

    static func parse(_ raw: String) -> SongLyrics? {
        guard raw.utf8.count <= 512 * 1024 else { return nil }
        let rows = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var offset = 0.0
        for row in rows where row.lowercased().hasPrefix("[offset:") && row.hasSuffix("]") {
            let value = row.dropFirst(8).dropLast().trimmingCharacters(in: .whitespaces)
            if let ms = Int32(value) { offset = Double(ms) / 1000 }
        }
        var lines: [Line] = [], plain: [String] = []
        for row in rows {
            var text = row, times: [Double] = []
            while times.count < 32, let match = timestamp.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let whole = Range(match.range, in: text), let m = Range(match.range(at: 1), in: text),
                  let s = Range(match.range(at: 2), in: text), let minutes = Double(text[m]), let seconds = Double(text[s]) {
                let fraction = Range(match.range(at: 3), in: text).flatMap { Double("0.\(text[$0])") } ?? 0
                times.append(max(0, minutes * 60 + seconds + fraction + offset))
                text = String(text[whole.upperBound...])
            }
            text = text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            if times.isEmpty {
                if text.range(of: #"^\[[A-Za-z]+:.*\]$"#, options: .regularExpression) == nil { plain.append(text) }
            } else {
                lines.append(contentsOf: times.map { Line(seconds: $0, text: text) })
            }
        }
        if lines.isEmpty { return plain.isEmpty ? nil : .plain(plain.joined(separator: "\n")) }
        return .timed(lines.enumerated().sorted {
            $0.element.seconds == $1.element.seconds ? $0.offset < $1.offset : $0.element.seconds < $1.element.seconds
        }.map(\.element))
    }
}

enum NeteasePresentation {
    enum Resource { case songDetail, lyrics }

    static func request(for track: Track, resource: Resource) -> URLRequest? {
        guard track.source == "wy", !track.sourceId.isEmpty, track.sourceId.utf8.count <= 32,
              track.sourceId.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = "music.163.com"
        switch resource {
        case .songDetail:
            parts.path = "/api/song/detail/"
            parts.queryItems = [.init(name: "ids", value: "[\(track.sourceId)]")]
        case .lyrics:
            parts.path = "/api/song/lyric"
            parts.queryItems = [.init(name: "id", value: track.sourceId), .init(name: "lv", value: "-1"), .init(name: "tv", value: "-1")]
        }
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], root["code"] as? Int == 200 else {
            throw PlayerIssue("网易云暂时未返回歌曲资料。")
        }
        return root
    }

    static func parseLyrics(_ data: Data) throws -> SongLyrics? {
        let root = try jsonObject(data)
        if root["nolyric"] as? Bool == true || root["uncollected"] as? Bool == true { return nil }
        for key in ["lrc", "tlyric"] {
            if let value = (root[key] as? [String: Any])?["lyric"] as? String, let lyrics = SongLyrics.parse(value) { return lyrics }
        }
        return nil
    }

    static func parseArtworkURL(_ data: Data) throws -> URL? {
        let root = try jsonObject(data)
        guard let song = (root["songs"] as? [[String: Any]])?.first,
              let album = (song["album"] ?? song["al"]) as? [String: Any],
              let text = album["picUrl"] as? String, var parts = URLComponents(string: text),
              let host = parts.host?.lowercased(), host.hasSuffix(".music.126.net"),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = "https"
        if parts.query == nil { parts.queryItems = [.init(name: "param", value: "640y640")] }
        return parts.url.flatMap { Web.secureURL($0.absoluteString) }
    }

    private static func read(_ request: URLRequest, image: Bool = false) async throws -> Data {
        let (data, _) = try await Web.read(request, using: Web.catalog) { response in
            guard (200..<300).contains(response.statusCode), !image || response.mimeType?.hasPrefix("image/") == true else {
                throw PlayerIssue("无法读取网易云歌曲资料。")
            }
        }
        return data
    }

    static func lyrics(for track: Track) async throws -> SongLyrics? {
        guard let request = request(for: track, resource: .lyrics) else { return nil }
        let data = try await read(request)
        return try parseLyrics(data)
    }

    static func artwork(for track: Track) async throws -> Data? {
        guard let request = request(for: track, resource: .songDetail) else { return nil }
        let data = try await read(request)
        guard let url = try parseArtworkURL(data) else { return nil }
        return try await read(URLRequest(url: url, timeoutInterval: 12), image: true)
    }
}

enum QQPresentation {
    static func lyricsRequest(for track: Track) -> URLRequest? {
        guard track.source == MusicPlatform.qq.rawValue, QQCatalog.validMID(track.sourceId) else { return nil }
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = "c.y.qq.com"; parts.path = "/lyric/fcgi-bin/fcg_query_lyric_new.fcg"
        parts.queryItems = [("songmid", track.sourceId), ("format", "json"), ("nobase64", "1"), ("g_tk", "5381")]
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static let entity = try! NSRegularExpression(pattern: #"&(amp|lt|gt|quot|apos|nbsp|#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6});"#)

    private static func decodeEntities(_ raw: String) -> String {
        let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        var output = "", cursor = raw.startIndex
        // 一次解码，不把返回内容作为 HTML 渲染。
        for match in entity.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
            guard let tokenRange = Range(match.range(at: 1), in: raw), let range = Range(match.range, in: raw) else { continue }
            output.append(contentsOf: raw[cursor..<range.lowerBound])
            let token = String(raw[tokenRange])
            if let value = names[token] { output.append(value) }
            else {
                let digits = token.dropFirst()
                let hex = digits.first == "x" || digits.first == "X"
                if let code = UInt32(hex ? digits.dropFirst() : digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                    output.unicodeScalars.append(scalar)
                } else { output.append(contentsOf: raw[range]) }
            }
            cursor = range.upperBound
        }
        output.append(contentsOf: raw[cursor...])
        return output
    }

    static func parseLyrics(_ data: Data) throws -> SongLyrics? {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], root["code"] as? Int == 0,
              (root["retcode"] as? Int ?? 0) == 0 else { throw PlayerIssue("QQ 音乐暂时未返回歌词。") }
        guard let raw = root["lyric"] as? String else { return nil }
        let payload = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty, payload.utf8.count <= 512 * 1024 else { return nil }
        let text: String
        if !payload.contains("["), let data = Data(base64Encoded: payload.filter { !$0.isWhitespace }),
           let decoded = String(data: data, encoding: .utf8), decoded.contains("[") {
            text = decoded
        } else { text = payload }
        return SongLyrics.parse(decodeEntities(text))
    }

    static func lyrics(for track: Track) async throws -> SongLyrics? {
        guard let request = lyricsRequest(for: track) else { return nil }
        let (data, _) = try await Web.read(request, using: Web.catalog) { response in
            guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("无法读取 QQ 音乐歌词。") }
        }
        return try parseLyrics(data)
    }
}

enum SongArtwork {
    static func load(for track: Track) async throws -> Data? {
        if track.source == MusicPlatform.netease.rawValue { return try await NeteasePresentation.artwork(for: track) }
        guard track.source == MusicPlatform.qq.rawValue, let text = track.sourceData?.meta.picUrl,
              let url = Web.secureURL(text), url.host == "y.gtimg.cn", url.port == nil,
              url.path.hasPrefix("/music/photo_new/") else { return nil }
        let (data, _) = try await Web.read(URLRequest(url: url, timeoutInterval: 12), using: Web.catalog) { response in
            guard (200..<300).contains(response.statusCode), response.mimeType?.hasPrefix("image/") == true else {
                throw PlayerIssue("无法读取 QQ 音乐封面。")
            }
        }
        return data
    }
}

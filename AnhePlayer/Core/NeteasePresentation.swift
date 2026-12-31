import Foundation

struct SongPresentationTransport: Sendable {
    static let online = Self(session: Web.catalog)
    static let nowPlayingArtwork = Self(session: Web.session(allowsRedirects: false, resourceTimeout: 12))
    // 离线保存只使用既有目录入口。重定向响应不能为其他地址授予保存权限。
    static let offline = Self(session: Web.session(allowsRedirects: false, resourceTimeout: 12), forOfflineStorage: true)
    let session: URLSession
    var forOfflineStorage = false

    func read(_ request: URLRequest, image: Bool = false, failure: String) async throws -> Data {
        let (data, _) = try await Web.read(request, using: session) { response in
            guard (200..<300).contains(response.statusCode), !image || response.mimeType?.hasPrefix("image/") == true else {
                throw PlayerIssue(failure)
            }
            if forOfflineStorage {
                guard response.statusCode == 200, response.value(forHTTPHeaderField: "Content-Range") == nil,
                      let url = response.url, Web.secureURL(url.absoluteString) != nil else { throw PlayerIssue(failure) }
                let controls = response.value(forHTTPHeaderField: "Cache-Control") ?? ""
                let restricted = controls.split(separator: ",").contains { part in
                    let name = part.split(separator: "=", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces).lowercased()
                    return name == "no-store" || name == "no-cache" || name == "must-revalidate"
                }
                let pragma = response.value(forHTTPHeaderField: "Pragma") ?? ""
                guard !restricted, !pragma.lowercased().contains("no-cache") else {
                    throw PlayerIssue("资料服务要求不离线保存此响应。")
                }
            }
        }
        return data
    }
}

enum SongLyrics: Equatable, Codable, Sendable {
    struct Line: Equatable, Codable, Sendable {
        let seconds: Double
        let text: String
        var translation: String? = nil
    }

    case timed([Line])
    case plain(String)

    /// 按相近时间戳把译文并入已解析的定时歌词；纯文本或无译文时保持原样。
    static func attaching(translation: SongLyrics?, to lyrics: SongLyrics?) -> SongLyrics? {
        guard let lyrics else { return nil }
        guard case .timed(let mainLines) = lyrics, case .timed(let translationLines)? = translation else { return lyrics }
        // 译文行通常与原文时间戳一致，但可能带各自的 offset 或被轻微微调，按 0.35 秒内最近一条匹配。
        let candidates = translationLines.enumerated().compactMap { offset, line -> (offset: Int, seconds: Double, text: String)? in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, line.seconds.isFinite else { return nil }
            return (offset, line.seconds, text)
        }.sorted {
            $0.seconds == $1.seconds ? $0.offset < $1.offset : $0.seconds < $1.seconds
        }
        guard !candidates.isEmpty else { return lyrics }
        var merged = mainLines
        var cursor = 0
        for index in merged.indices {
            let seconds = merged[index].seconds
            guard seconds.isFinite else { continue }
            while cursor < candidates.count, candidates[cursor].seconds < seconds - 0.35 { cursor += 1 }
            var probe = cursor
            var best: (distance: Double, text: String)?
            while probe < candidates.count, candidates[probe].seconds <= seconds + 0.35 {
                let distance = abs(candidates[probe].seconds - seconds)
                if best == nil || distance < best!.distance { best = (distance, candidates[probe].text) }
                probe += 1
            }
            if let best, best.text != merged[index].text {
                merged[index].translation = best.text
            }
        }
        return .timed(merged)
    }

    static func isAvailable(for track: Track) -> Bool {
        switch MusicPlatform(rawValue: track.source) {
        case .netease, .qq, .kuwo, .kugou: return true
        case .qishui, nil: return false
        }
    }

    static func load(for track: Track, using transport: SongPresentationTransport = .online) async throws -> SongLyrics? {
        switch MusicPlatform(rawValue: track.source) {
        case .netease: return try await NeteasePresentation.lyrics(for: track, using: transport)
        case .qq: return try await QQPresentation.lyrics(for: track, using: transport)
        case .kuwo, .kugou: return try await KugouKuwoLyrics.load(for: track, using: transport)
        case .qishui, nil: return nil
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
        let original = (root["lrc"] as? [String: Any])?["lyric"] as? String
        let translation = (root["tlyric"] as? [String: Any])?["lyric"] as? String
        if let original, let lyrics = SongLyrics.parse(original) {
            return SongLyrics.attaching(translation: translation.flatMap(SongLyrics.parse), to: lyrics)
        }
        if let translation, let lyrics = SongLyrics.parse(translation) { return lyrics }
        return nil
    }

    static func parseArtworkURL(_ data: Data) throws -> URL? {
        let root = try jsonObject(data)
        guard let song = (root["songs"] as? [[String: Any]])?.first,
              let album = (song["album"] ?? song["al"]) as? [String: Any],
              let text = album["picUrl"] as? String else { return nil }
        return coverURL(text)
    }

    static func coverURL(_ text: String) -> URL? {
        guard var parts = URLComponents(string: text),
              let host = parts.host?.lowercased(), host.hasSuffix(".music.126.net"),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = "https"
        if parts.query == nil { parts.queryItems = [.init(name: "param", value: "640y640")] }
        return parts.url.flatMap { Web.secureURL($0.absoluteString) }
    }

    static func lyrics(for track: Track, using transport: SongPresentationTransport) async throws -> SongLyrics? {
        guard let request = request(for: track, resource: .lyrics) else { return nil }
        let data = try await transport.read(request, failure: "无法读取网易云歌词。")
        return try parseLyrics(data)
    }

    static func artwork(for track: Track, using transport: SongPresentationTransport) async throws -> Data? {
        guard let request = request(for: track, resource: .songDetail) else { return nil }
        let data = try await transport.read(request, failure: "无法读取网易云歌曲资料。")
        guard let url = try parseArtworkURL(data) else { return nil }
        return try await transport.read(URLRequest(url: url, timeoutInterval: 12), image: true, failure: "无法读取网易云封面。")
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

    private static func decodeLyricPayload(_ raw: String) -> String? {
        let payload = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty, payload.utf8.count <= 512 * 1024 else { return nil }
        if !payload.contains("["), let data = Data(base64Encoded: payload.filter { !$0.isWhitespace }),
           let decoded = String(data: data, encoding: .utf8), decoded.contains("[") {
            return MusicText.decodeEntities(decoded)
        }
        return MusicText.decodeEntities(payload)
    }

    static func parseLyrics(_ data: Data) throws -> SongLyrics? {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], root["code"] as? Int == 0,
              (root["retcode"] as? Int ?? 0) == 0 else { throw PlayerIssue("QQ 音乐暂时未返回歌词。") }
        guard let raw = root["lyric"] as? String, let text = decodeLyricPayload(raw),
              let lyrics = SongLyrics.parse(text) else { return nil }
        let translation = (root["trans"] as? String).flatMap(Self.decodeLyricPayload).flatMap(SongLyrics.parse)
        return SongLyrics.attaching(translation: translation, to: lyrics)
    }

    static func lyrics(for track: Track, using transport: SongPresentationTransport) async throws -> SongLyrics? {
        guard let request = lyricsRequest(for: track) else { return nil }
        let data = try await transport.read(request, failure: "无法读取 QQ 音乐歌词。")
        return try parseLyrics(data)
    }
}

enum SongArtwork {
    static func catalogURL(for track: Track) -> URL? {
        guard let platform = MusicPlatform(rawValue: track.source), let raw = track.sourceData?.meta.picUrl else { return nil }
        switch platform {
        case .netease: return NeteasePresentation.coverURL(raw)
        case .qq: return QQCatalog.coverURL(raw)
        case .kuwo, .kugou: return KugouKuwoCatalog.coverURL(raw, platform: platform)
        case .qishui: return QishuiCatalog.coverURL(raw)
        }
    }

    static func load(for track: Track, using transport: SongPresentationTransport = .online) async throws -> Data? {
        guard let platform = MusicPlatform(rawValue: track.source) else { return nil }
        let cover = catalogURL(for: track)
        if platform == .netease {
            if let url = cover {
                if transport.forOfflineStorage { return try await read(url, platform: platform, using: transport) }
                if let data = try? await read(url, platform: platform, using: transport),
                   SongArtworkImage.source(data, maxDimension: 4096) != nil { return data }
            }
            try Task.checkCancellation()
            return try await NeteasePresentation.artwork(for: track, using: transport)
        }
        if let cover, let data = try? await read(cover, platform: platform, using: transport),
           SongArtworkImage.source(data, maxDimension: 4096) != nil { return data }
        try Task.checkCancellation()
        // 酷我缺少有效图片时，只按原歌曲 RID 补查；不复用其他平台或候选曲目的 ID。
        guard platform == .kuwo, let request = KuwoSongArtwork.request(for: track) else { return nil }
        let data = try await transport.read(request, failure: "无法读取酷我原歌曲封面资料。")
        guard let url = try KuwoSongArtwork.parse(data, for: track) else { return nil }
        return try await read(url, platform: platform, using: transport)
    }

    private static func read(_ url: URL, platform: MusicPlatform, using transport: SongPresentationTransport) async throws -> Data {
        try await transport.read(URLRequest(url: url, timeoutInterval: 12), image: true, failure: "无法读取\(platform.title)封面。")
    }
}

enum KuwoSongArtwork {
    static func request(for track: Track) -> URLRequest? {
        guard track.source == "kw", (1...32).contains(track.sourceId.utf8.count),
              track.sourceId.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = "artistpicserver.kuwo.cn"; parts.path = "/pic.web"
        parts.queryItems = [.init(name: "type", value: "rid_pic"), .init(name: "pictype", value: "url"),
                            .init(name: "content", value: "list"), .init(name: "size", value: "500"), .init(name: "rid", value: track.sourceId)]
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("https://www.kuwo.cn/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func parse(_ data: Data, for track: Track) throws -> URL? {
        // 单 RID 请求只接受一个图片 URL；文本中多 URL、HTML/JSON、凭据或签名参数都拒绝。
        guard request(for: track) != nil, (1...4096).contains(data.count),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let image = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !image.isEmpty, !image.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let parts = URLComponents(string: image), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), host.range(of: #"^img[0-9]+(?:\.kwcdn)?\.kuwo\.cn$"#, options: .regularExpression) != nil,
              parts.query == nil, parts.fragment == nil, parts.path.hasPrefix("/star/"),
              parts.path.lowercased().hasSuffix(".jpg") || parts.path.lowercased().hasSuffix(".png") else { return nil }
        return KugouKuwoCatalog.coverURL(image, platform: .kuwo)
    }
}

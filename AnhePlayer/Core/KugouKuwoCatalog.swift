import Foundation

enum MusicText {
    private static let entity = try! NSRegularExpression(pattern: #"&(amp|lt|gt|quot|apos|nbsp|#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6});"#)
    private static let highlights = try! NSRegularExpression(pattern: #"(?i)</?(?:em|b|font)(?:\s+[^>]{0,100})?>"#)

    static func display(_ raw: String) -> String {
        let clean = highlights.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
        return decodeEntities(clean).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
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
}

enum KugouKuwoCatalog {
    typealias Object = [String: Any]
    private static let pageSize = 15
    private static let maximumOffset = 1500

    static func text(_ row: Object, _ keys: String...) -> String? {
        for key in keys {
            if let value = NeteaseCatalog.identifier(row[key]), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return value }
        }
        return nil
    }

    static func isHash(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }

    private static func isRID(_ value: String) -> Bool {
        (1...32).contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func request(for query: String, platform: MusicPlatform, offset: Int) throws -> URLRequest {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw PlayerIssue("请输入歌名或歌手。") }
        try validate(offset: offset)
        let page = offset / pageSize
        var parts = URLComponents()
        let referer: String
        let items: [(String, String)]
        parts.scheme = "https"
        switch platform {
        case .kuwo:
            parts.host = "search.kuwo.cn"; parts.path = "/r.s"; referer = "https://www.kuwo.cn/"
            items = [("client", "kt"), ("all", keyword), ("pn", String(page)), ("rn", String(pageSize)),
                     ("ver", "kwplayer_ar_9.2.2.1"), ("newver", "1"), ("ft", "music"), ("encoding", "utf8"),
                     ("rformat", "json"), ("vermerge", "1"), ("mobi", "1")]
        case .kugou:
            parts.host = "mobiles.kugou.com"; parts.path = "/api/v3/search/song"; referer = "https://www.kugou.com/"
            items = [("format", "json"), ("keyword", keyword), ("page", String(page + 1)),
                     ("pagesize", String(pageSize)), ("showtype", "1")]
        default: throw PlayerIssue("不支持此搜索平台。")
        }
        parts.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw PlayerIssue("搜索关键词无效。") }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func validate(offset: Int) throws {
        guard (0...maximumOffset).contains(offset), offset.isMultiple(of: pageSize) else { throw PlayerIssue("搜索页码超出范围。") }
    }

    static func search(_ query: String, platform: MusicPlatform, offset: Int) async throws -> CatalogPage {
        let request = try request(for: query, platform: platform, offset: offset)
        let (data, _) = try await Web.read(request, using: Web.catalog) { response in
            guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("\(platform.title)搜索失败（HTTP \(response.statusCode)）。") }
        }
        return try parse(data, platform: platform, offset: offset)
    }

    static func parse(_ data: Data, platform: MusicPlatform, offset: Int) throws -> CatalogPage {
        try validate(offset: offset)
        let unavailable = PlayerIssue("\(platform.title)搜索暂不可用，请稍后重试。")
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object else { throw unavailable }
        let rawRows: [Any]?
        let total: Int?
        switch platform {
        case .kuwo:
            rawRows = root["abslist"] as? [Any]; total = text(root, "TOTAL").flatMap { Int($0) }
        case .kugou:
            guard text(root, "status") == "1", let payload = root["data"] as? Object else { throw unavailable }
            rawRows = payload["info"] as? [Any]; total = text(payload, "total").flatMap { Int($0) }
        default: throw unavailable
        }
        guard let rawRows else {
            if total == 0 { return CatalogPage(tracks: [], nextOffset: nil) }
            throw unavailable
        }
        var seen = Set<String>()
        let tracks = rawRows.prefix(pageSize).compactMap { $0 as? Object }.compactMap { track($0, platform: platform) }
            .filter { seen.insert($0.id).inserted }
        let next = offset + pageSize
        let hasMore = total.map { next < $0 } ?? (rawRows.count >= pageSize)
        return CatalogPage(tracks: tracks, nextOffset: !rawRows.isEmpty && hasMore && next <= maximumOffset ? next : nil)
    }

    static func track(_ row: Object, platform: MusicPlatform) -> Track? {
        let id: String, title: String, artist: String, album: String
        let albumID: String?, cover: URL?, seconds: Int, qualities: [MusicInfo.Quality]
        if platform == .kuwo {
            guard let value = text(row, "MUSICRID", "id") else { return nil }
            id = value.hasPrefix("MUSIC_") ? String(value.dropFirst(6)) : value
            guard isRID(id) else { return nil }
            title = MusicText.display(text(row, "SONGNAME", "NAME", "name") ?? "")
            artist = MusicText.display(text(row, "ARTIST", "artist") ?? "")
            album = MusicText.display(text(row, "ALBUM", "album") ?? "")
            albumID = text(row, "ALBUMID", "albumid", "albumId")
            cover = firstCover(row, keys: ["albumpic", "pic"], platform: .kuwo)
                ?? kuwoCover(path: text(row, "web_albumpic_short"), type: "albumcover")
                ?? text(row, "hts_MVPIC").flatMap { coverURL($0, platform: .kuwo) }
                ?? kuwoCover(path: text(row, "web_artistpic_short"), type: "starheads")
            seconds = text(row, "DURATION", "duration").flatMap { Int($0) } ?? 0
            qualities = kuwoQualities(text(row, "N_MINFO", "MINFO", "nMinfo", "minfo") ?? "")
        } else if platform == .kugou {
            guard let hash = text(row, "hash"), isHash(hash) else { return nil }
            id = hash.lowercased()
            let filename = text(row, "filename") ?? ""
            let separator = filename.range(of: " - ")
            let fallbackTitle = separator.map { String(filename[$0.upperBound...]) } ?? filename
            let fallbackArtist = separator.map { String(filename[..<$0.lowerBound]) } ?? ""
            let authors = (row["authors"] as? [Object] ?? []).compactMap { text($0, "author_name", "name") }.joined(separator: " / ")
            title = MusicText.display(text(row, "songname", "songname_original", "audio_name") ?? fallbackTitle)
            artist = MusicText.display(text(row, "singername", "author_name") ?? (authors.isEmpty ? fallbackArtist : authors))
            album = MusicText.display(text(row, "album_name", "albumname", "remark") ?? "")
            albumID = text(row, "album_id")
            cover = firstCover(row, keys: ["image", "album_sizable_cover", "imgurl", "img"], platform: .kugou)
                ?? (row["trans_param"] as? Object).flatMap { firstCover($0, keys: ["union_cover"], platform: .kugou) }
            seconds = text(row, "duration").flatMap { Int($0) } ?? 0
            qualities = [.init(type: "128k")]
        } else { return nil }
        guard !title.isEmpty else { return nil }
        let duration = max(0, min(seconds, Int(Int32.max)))
        let source = platform.rawValue
        let qualityInfo = Dictionary(uniqueKeysWithValues: qualities.map { ($0.type, MusicInfo.QualityInfo(size: $0.size)) })
        let info = MusicInfo(id: "\(source)_\(id)", songmid: id, name: title, singer: artist, source: source,
                             interval: String(format: "%02d:%02d", duration / 60, duration % 60),
                             meta: .init(songId: id, albumName: album, albumId: albumID, qualitys: qualities,
                                         _qualitys: qualityInfo, picUrl: cover?.absoluteString,
                                         downloadQualitySynthetic: platform == .kugou ||
                                            (text(row, "N_MINFO", "MINFO", "nMinfo", "minfo") ?? "").range(of: #"(?:^|[,;])bitrate:(?:128|320|2000|4000|20900|22000)(?:[,;]|$)"#, options: .regularExpression) == nil ? true : nil),
                             hash: platform == .kugou ? id : nil)
        return Track(source: source, sourceId: id, title: title, artist: artist, seconds: duration, sourceData: info)
    }

    private static func kuwoQualities(_ spec: String) -> [MusicInfo.Quality] {
        var found: [String: MusicInfo.Quality] = [:]
        for item in spec.split(separator: ";") {
            let fields = Dictionary(item.split(separator: ",").compactMap { field -> (String, String)? in
                let pair = field.split(separator: ":", maxSplits: 1)
                return pair.count == 2 ? (String(pair[0]), String(pair[1])) : nil
            }, uniquingKeysWith: { _, last in last })
            let key: String
            switch fields["bitrate"].flatMap({ Int($0) }) {
            case 128?: key = "128k"
            case 320?: key = "320k"
            case 2000?: key = "flac"
            case 4000?, 20900?, 22000?: key = "flac24bit"
            default: continue
            }
            found[key] = .init(type: key, size: fields["size"])
        }
        return found.isEmpty ? [.init(type: "128k")] : ["128k", "320k", "flac", "flac24bit"].compactMap { found[$0] }
    }

    private static func firstCover(_ row: Object, keys: [String], platform: MusicPlatform) -> URL? {
        keys.lazy.compactMap { text(row, $0).flatMap { coverURL($0, platform: platform) } }.first
    }

    private static func kuwoCover(path: String?, type: String) -> URL? {
        guard let path else { return nil }
        let suffix = path.replacingOccurrences(of: #"^[0-9]+/"#, with: "", options: .regularExpression)
        guard suffix.range(of: #"^[A-Za-z0-9_-]+(?:/[A-Za-z0-9_-]+)*\.[A-Za-z0-9]{1,5}$"#, options: .regularExpression) != nil else { return nil }
        return coverURL("https://img1.kuwo.cn/star/\(type)/500/\(suffix)", platform: .kuwo)
    }

    static func coverURL(_ raw: String, platform: MusicPlatform) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "{size}", with: "480")
        let secure = value.hasPrefix("//") ? "https:\(value)" : value
        guard var parts = URLComponents(string: secure), parts.port == nil, parts.user == nil, parts.password == nil,
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = parts.host?.lowercased() else { return nil }
        switch platform {
        case .kuwo:
            guard host.hasSuffix(".kuwo.cn") else { return nil }
            if host.hasSuffix(".kwcdn.kuwo.cn") { parts.host = host.replacingOccurrences(of: ".kwcdn.kuwo.cn", with: ".kuwo.cn") }
        case .kugou: guard host.hasSuffix(".kugou.com") else { return nil }
        default: return nil
        }
        parts.scheme = "https"
        return parts.url.flatMap { Web.secureURL($0.absoluteString) }
    }
}

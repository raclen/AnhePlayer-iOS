import CoreFoundation
import Foundation

struct PlayerIssue: LocalizedError {
    let message: String
    let diagnosticCode: DiagnosticCode?
    init(_ message: String, code: DiagnosticCode? = nil) { self.message = message; diagnosticCode = code }
    var errorDescription: String? { message }
}

enum MusicPlatform: String, CaseIterable, Codable, Hashable, Sendable {
    case netease = "wy"
    case qq = "tx"
    case kuwo = "kw"
    case kugou = "kg"
    case qishui = "qs"

    var title: String {
        switch self {
        case .netease: return "网易云"
        case .qq: return "QQ 音乐"
        case .kuwo: return "酷我"
        case .kugou: return "酷狗"
        case .qishui: return "汽水音乐"
        }
    }

    func search(_ query: String, offset: Int) async throws -> CatalogPage {
        try await MusicSearchCache.shared.search(query, source: self, offset: offset)
    }

    func loadSearchPage(_ query: String, offset: Int) async throws -> CatalogPage {
        switch self {
        case .netease: return try await NeteaseCatalog.search(query, offset: offset)
        case .qq: return try await QQCatalog.search(query, offset: offset)
        case .kuwo, .kugou: return try await KugouKuwoCatalog.search(query, platform: self, offset: offset)
        case .qishui: return try await QishuiCatalog.shared.search(query, offset: offset)
        }
    }
}

struct CatalogPage: Sendable {
    let tracks: [Track]
    let nextOffset: Int?
}

struct Track: Identifiable, Codable, Equatable, Sendable {
    struct BackupOrigin: Codable, Equatable, Sendable {
        let platform, id: String
    }

    let source: String
    let sourceId: String
    let title: String
    let artist: String
    let seconds: Int
    let sourceData: MusicInfo?
    var backupOrigin: BackupOrigin? = nil
    var id: String { "\(source)_\(sourceId)" }
    var isRadio: Bool { source == "radio" }
    var isLocal: Bool { source == "local" }

    static let samples = [
        Track(source: "demo", sourceId: "dawn", title: "晨光", artist: "AnhePlayer · 离线试听 01", seconds: 12, sourceData: nil),
        Track(source: "demo", sourceId: "dusk", title: "暮色", artist: "AnhePlayer · 离线试听 02", seconds: 12, sourceData: nil)
    ]
}

struct MusicInfo: Codable, Equatable, Sendable {
    struct Quality: Codable, Equatable, Sendable {
        let type: String
        var size: String? = nil
        var hash: String? = nil
    }
    struct QualityInfo: Codable, Equatable, Sendable {
        var size: String? = nil
        var hash: String? = nil
    }
    struct LXFileFields: Codable, Equatable, Sendable {
        var numericSongID: String? = nil
        var strMediaMid: String? = nil
        var albumMid: String? = nil
        var albumAudioId: String? = nil
    }
    struct QishuiFields: Codable, Equatable, Sendable {
        struct Artist: Codable, Equatable, Sendable {
            let id, name: String
        }
        struct BitRate: Codable, Equatable, Sendable {
            let br: Int64?
            let size: Int64?
            let quality: String?

            private enum CodingKeys: String, CodingKey { case br, size, quality }

            init(br: Int64? = nil, size: Int64? = nil, quality: String? = nil) {
                self.br = br.flatMap { (0...10_000_000).contains($0) ? $0 : nil }
                self.size = size.flatMap { (0...21_474_836_480).contains($0) ? $0 : nil }
                self.quality = quality.flatMap { value in
                    let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (1...64).contains(text.utf8.count) && text.utf8.allSatisfy { (33...126).contains($0) } ? text : nil
                }
            }

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                func integer(_ key: CodingKeys) -> Int64? {
                    if let value = try? values.decode(Int64.self, forKey: key) { return value }
                    return (try? values.decode(String.self, forKey: key)).flatMap(Int64.init)
                }
                self.init(br: integer(.br), size: integer(.size), quality: try? values.decode(String.self, forKey: .quality))
            }

            var isEmpty: Bool { br == nil && size == nil && quality == nil }
        }
        let artists: [Artist]
        let duration: Double?
        var vid: String? = nil
        var bitRates: [BitRate]? = nil
    }
    struct Meta: Codable, Equatable, Sendable {
        let songId: String
        let albumName: String
        let albumId: String?
        let qualitys: [Quality]
        let _qualitys: [String: QualityInfo]
        var picUrl: String? = nil
        var downloadQualitySynthetic: Bool? = nil
    }
    let id, songmid, name, singer, source, interval: String
    var musicId: String? = nil
    let meta: Meta
    var mid: String? = nil
    var hash: String? = nil
    var qishui: QishuiFields? = nil
    var lxFile: LXFileFields? = nil
}

enum NeteaseCatalog {
    typealias Object = [String: Any]

    private static let pageSize = 15
    private static let maximumOffset = 1500

    static func request(for query: String, offset: Int = 0) throws -> URLRequest {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw PlayerIssue("请输入歌名或歌手。") }
        guard (0...maximumOffset).contains(offset) else { throw PlayerIssue("搜索页码超出范围。") }
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = "music.163.com"; parts.path = "/api/search/get/web"
        parts.queryItems = [("s", keyword), ("type", "1"), ("offset", String(offset)), ("limit", String(pageSize)), ("total", "true")]
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw PlayerIssue("搜索关键词无效。") }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        return req
    }

    static func search(_ query: String, offset: Int) async throws -> CatalogPage {
        let (data, response) = try await Web.read(request(for: query, offset: offset), using: Web.catalog)
        guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("网易云搜索失败（HTTP \(response.statusCode)）。") }
        return try parse(data, offset: offset)
    }

    static func parse(_ data: Data, offset: Int = 0) throws -> CatalogPage {
        guard (0...maximumOffset).contains(offset) else { throw PlayerIssue("搜索页码超出范围。") }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object,
              root["code"] as? Int == 200, let result = root["result"] as? Object else {
            throw PlayerIssue("网易云搜索暂不可用，请稍后重试。")
        }
        guard let rows = result["songs"] as? [Object] else {
            if result["songCount"] as? Int == 0 { return CatalogPage(tracks: [], nextOffset: nil) }
            throw PlayerIssue("网易云返回的数据中缺少歌曲列表。")
        }
        var seen = Set<String>()
        let pageRows = rows.prefix(pageSize)
        let tracks = pageRows.compactMap { track(from: $0) }.filter { seen.insert($0.sourceId).inserted }
        // 偏移量按服务端原始条目推进，不能按过滤或去重后的曲目数推进。
        let next = offset + pageRows.count
        let hasMore = (result["songCount"] as? Int).map { next < $0 } ?? (pageRows.count == pageSize)
        return CatalogPage(tracks: tracks, nextOffset: !pageRows.isEmpty && hasMore && next <= maximumOffset ? next : nil)
    }

    static func identifier(_ value: Any?) -> String? {
        if let value = value as? String { return value.isEmpty ? nil : value }
        return (value as? NSNumber)?.stringValue
    }

    static func track(from row: Object) -> Track? {
        guard let id = identifier(row["id"]), let title = row["name"] as? String, !title.isEmpty else { return nil }
        let album = (row["album"] ?? row["al"]) as? Object
        let artwork = (album?["picUrl"] as? String).flatMap(NeteasePresentation.coverURL)
        let artists = (row["artists"] ?? row["ar"]) as? [Object] ?? []
        let singer = artists.compactMap { $0["name"] as? String }.joined(separator: " / ")
        let seconds = max(0, ((row["duration"] ?? row["dt"]) as? Int ?? 0) / 1000)
        let info = MusicInfo(id: "wy_\(id)", songmid: id, name: title, singer: singer, source: "wy",
                             interval: String(format: "%02d:%02d", seconds / 60, seconds % 60), musicId: id,
                             meta: .init(songId: id, albumName: album?["name"] as? String ?? "", albumId: identifier(album?["id"]),
                                         qualitys: [.init(type: "128k")], _qualitys: ["128k": .init()], picUrl: artwork?.absoluteString,
                                         downloadQualitySynthetic: true))
        return Track(source: "wy", sourceId: id, title: title, artist: singer, seconds: seconds, sourceData: info)
    }
}

enum QQCatalog {
    private typealias Object = [String: Any]
    static let pageSize = 15
    private static let maximumOffset = 1500
    private static let unavailable = PlayerIssue("QQ 音乐搜索暂不可用，请稍后重试。")

    static func validateSearchOffset(_ offset: Int) throws {
        guard (0...maximumOffset).contains(offset), offset.isMultiple(of: pageSize) else { throw PlayerIssue("搜索页码超出范围。") }
    }

    static func request(for query: String, offset: Int) throws -> URLRequest {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw PlayerIssue("请输入歌名或歌手。") }
        try validateSearchOffset(offset)
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = "c.y.qq.com"; parts.path = "/soso/fcgi-bin/client_search_cp"
        parts.queryItems = [("p", String(offset / pageSize + 1)), ("n", String(pageSize)), ("w", keyword),
                            ("format", "json"), ("new_json", "1")]
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw PlayerIssue("搜索关键词无效。") }
        var request = URLRequest(url: url, timeoutInterval: QqSearch.timeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func search(_ query: String, offset: Int) async throws -> CatalogPage {
        try await QqSearch.shared.search(query, offset: offset)
    }

    static func parse(_ data: Data, offset: Int) throws -> CatalogPage {
        try validateSearchOffset(offset)
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object,
              integer(root["code"]) == 0, let payload = root["data"] as? Object,
              let song = payload["song"] as? Object else { throw unavailable }
        return try page(rows: song["list"], total: integer(song["totalnum"]), offset: offset)
    }

    static func parseSigned(_ data: Data, offset: Int) throws -> CatalogPage {
        try validateSearchOffset(offset)
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object, integer(root["code"]) == 0,
              let req = root["req"] as? Object, integer(req["code"]) == 0,
              let payload = req["data"] as? Object else { throw unavailable }
        let body = try optionalObject(payload["body"])
        let song = try optionalObject(body?["song"])
        let meta = payload["meta"] as? Object
        return try page(rows: song?["list"], total: integer(meta?["sum"]), offset: offset)
    }

    private static func optionalObject(_ value: Any?) throws -> Object? {
        guard let value, !(value is NSNull) else { return nil }
        guard let object = value as? Object else { throw unavailable }
        return object
    }

    private static func page(rows value: Any?, total rawTotal: Int?, offset: Int) throws -> CatalogPage {
        let total = rawTotal.flatMap { $0 >= 0 ? $0 : nil }
        let rows: [Any]
        if let list = value as? [Any] {
            rows = list
        } else if total == 0, value == nil || value is NSNull {
            rows = []
        } else {
            throw unavailable
        }
        var seen = Set<String>()
        let tracks = rows.prefix(pageSize).compactMap { value -> Track? in
            guard let row = value as? Object else { return nil }
            return track(from: row, albumMIDIsValid: validSearchAlbumMID)
        }.filter { seen.insert($0.sourceId).inserted }
        // QQ 音乐用页码而不是记录偏移量，过滤后的数量不参与计算。
        let next = offset + pageSize
        let hasMore = total.map { next < $0 } ?? (rows.count >= pageSize)
        return CatalogPage(tracks: tracks, nextOffset: !rows.isEmpty && hasMore && next <= maximumOffset ? next : nil)
    }

    private static func integer(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text) }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(number.stringValue)
    }

    static func validMID(_ text: String) -> Bool {
        (1...32).contains(text.utf8.count) && text.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }

    static func coverURL(_ text: String) -> URL? {
        Web.secureURL(text).flatMap { $0.host?.lowercased() == "y.gtimg.cn" && $0.port == nil && $0.path.hasPrefix("/music/photo_new/") ? $0 : nil }
    }

    static func track(from row: [String: Any]) -> Track? {
        track(from: row, albumMIDIsValid: validMID)
    }

    private static func validSearchAlbumMID(_ text: String) -> Bool {
        (1...32).contains(text.utf8.count) && text.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func track(from row: Object, albumMIDIsValid: (String) -> Bool) -> Track? {
        guard let mid = (row["songmid"] ?? row["mid"]) as? String, validMID(mid),
              let rawTitle = (row["songname"] ?? row["title"] ?? row["name"]) as? String else { return nil }
        let title = MusicText.display(rawTitle)
        guard !title.isEmpty else { return nil }
        let album = row["album"] as? Object
        let file = row["file"] as? Object
        let albumMID = [row["albummid"], album?["mid"]].compactMap { $0 as? String }.first(where: albumMIDIsValid)
        let mediaMID = [row["strMediaMid"], file?["media_mid"]].compactMap { $0 as? String }.first(where: validMID)
        let numericID = [row["songid"], row["id"]].compactMap(NeteaseCatalog.identifier).first(where: PublicPlaylistImport.isID)
        let cover = albumMID.map { "https://y.gtimg.cn/music/photo_new/T002R500x500M000\($0).jpg" }
        let singer = (row["singer"] as? [Object] ?? []).compactMap { $0["name"] as? String }.map(MusicText.display).joined(separator: " / ")
        let seconds = max(0, integer(row["interval"]) ?? 0)
        let source = MusicPlatform.qq.rawValue
        // 搜索的旧字段与歌单的 file 字段都只保留已声明的文件大小。
        let sizes: [(String, [Any?])] = [
            ("128k", [row["size128"], file?["size_128mp3"], file?["size_128"]]),
            ("320k", [row["size320"], file?["size_320mp3"], file?["size_320"]]),
            ("flac", [row["sizeflac"], file?["size_flac"]])
        ]
        let known: [MusicInfo.Quality] = sizes.compactMap { type, values in
            values.compactMap(integer).first(where: { $0 > 0 }).map { .init(type: type, size: String($0)) }
        }
        let qualities = known.isEmpty ? [.init(type: "128k")] : known
        let info = MusicInfo(id: "\(source)_\(mid)", songmid: mid, name: title, singer: singer, source: source,
                             interval: String(format: "%02d:%02d", seconds / 60, seconds % 60),
                             meta: .init(songId: mid, albumName: MusicText.display((row["albumname"] ?? album?["name"]) as? String ?? ""),
                                         albumId: NeteaseCatalog.identifier(row["albumid"] ?? album?["id"]),
                                         qualitys: qualities, _qualitys: Dictionary(uniqueKeysWithValues: qualities.map {
                                             ($0.type, MusicInfo.QualityInfo(size: $0.size))
                                         }), picUrl: cover, downloadQualitySynthetic: known.isEmpty ? true : nil), mid: mid,
                             lxFile: numericID == nil && mediaMID == nil && albumMID == nil ? nil :
                                .init(numericSongID: numericID, strMediaMid: mediaMID, albumMid: albumMID))
        return Track(source: source, sourceId: mid, title: title, artist: singer, seconds: seconds, sourceData: info)
    }
}

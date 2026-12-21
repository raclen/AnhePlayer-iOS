import CoreFoundation
import Foundation

/// 公开歌手目录与曲目分页；不读取账号，也不在浏览时解析播放地址。
enum ArtistSearch {
    struct Item: Identifiable, Equatable, Sendable {
        let platform: MusicPlatform
        let artistID: String
        let name: String
        let artwork: URL?
        let songCount: Int?
        let albumCount: Int?
        var id: String { "\(platform.rawValue)_\(artistID)" }

        init(platform: MusicPlatform, artistID: String, name: String, artwork: URL? = nil,
             songCount: Int? = nil, albumCount: Int? = nil) {
            self.platform = platform; self.artistID = artistID; self.name = name
            self.artwork = artwork; self.songCount = songCount; self.albumCount = albumCount
        }
    }

    struct Page: Sendable {
        let items: [Item]
        let nextOffset: Int?
    }

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    private typealias Object = [String: Any]
    static let pageSize = 15
    static let tracksPageSize = 30
    static let maximumOffset = 1500
    static let responseLimit = 2 * 1024 * 1024
    private static let session = Web.session(allowsRedirects: false, resourceTimeout: 20)
    private static let transport: Transport = { request in
        let (data, response) = try await Web.read(request, using: session, limit: responseLimit) { response in
            guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("歌手目录请求失败，请稍后重试。") }
        }
        return (data, response.statusCode)
    }

    static func search(_ query: String, platform: MusicPlatform, offset: Int) async throws -> Page {
        try Task.checkCancellation()
        if platform == .qishui {
            let page = try await QishuiCatalog.shared.searchArtists(query, offset: offset)
            try Task.checkCancellation()
            return page
        }
        return try await search(query, platform: platform, offset: offset, using: transport)
    }

    static func tracks(for artist: Item, offset: Int) async throws -> CatalogPage {
        try Task.checkCancellation()
        if artist.platform == .qishui {
            let page = try await QishuiCatalog.shared.artistTracks(artist.artistID, offset: offset)
            try Task.checkCancellation()
            return page
        }
        return try await tracks(for: artist, offset: offset, using: transport)
    }

    // 注入传输仅用于非 UI 协议 fixtures，正式路径始终使用隔离的 HTTPS 会话。
    static func search(_ query: String, platform: MusicPlatform, offset: Int, using transport: Transport) async throws -> Page {
        do {
            try Task.checkCancellation()
            let request = try request(query, platform: platform, offset: offset)
            let (data, status) = try await transport(request)
            try Task.checkCancellation()
            try validateResponse(data, status: status, platform: platform)
            return try parse(data, platform: platform, offset: offset)
        } catch { throw safe(error, platform: platform) }
    }

    static func tracks(for artist: Item, offset: Int, using transport: Transport,
                       songSearch: @Sendable (String, Int) async throws -> CatalogPage = { query, offset in
                           try await MusicPlatform.qq.search(query, offset: offset)
                       }) async throws -> CatalogPage {
        do {
            try Task.checkCancellation()
            try validateArtist(artist, offset: offset)
            if artist.platform == .qq && isNumericID(artist.artistID) {
                // 数字歌手 ID 不是 MID。复用匿名签名歌曲搜索，严格核对完整歌手名。
                guard !artist.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw unavailable(.qq) }
                let page = try await songSearch(artist.name, offset)
                try Task.checkCancellation()
                return CatalogPage(tracks: page.tracks.filter { belongsToArtist($0, named: artist.name) }, nextOffset: page.nextOffset)
            }
            let request = try tracksRequest(for: artist, offset: offset)
            let (data, status) = try await transport(request)
            try Task.checkCancellation()
            try validateResponse(data, status: status, platform: artist.platform)
            return try parseTracks(data, for: artist, offset: offset)
        } catch { throw safe(error, platform: artist.platform) }
    }

    static func request(_ query: String, platform: MusicPlatform, offset: Int) throws -> URLRequest {
        try validateOffset(offset, stride: pageSize, recordOffset: platform == .netease)
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty, keyword.count <= 512 else { throw PlayerIssue("请输入不超过 512 字的歌手名称。") }
        let page = offset / pageSize, limit = String(pageSize)
        switch platform {
        case .netease:
            return try makeRequest(platform, host: "music.163.com", path: "/api/search/get/web", parameters: [
                "s": keyword, "type": "100", "offset": String(offset), "limit": limit, "total": "true", "csrf_token": ""
            ])
        case .qq:
            return try makeRequest(platform, host: "c.y.qq.com", path: "/soso/fcgi-bin/client_search_cp", parameters: [
                "w": keyword, "t": "9", "p": String(page + 1), "n": limit, "format": "json"
            ])
        case .kugou:
            return try makeRequest(platform, host: "mobiles.kugou.com", path: "/api/v3/search/singer", parameters: [
                "keyword": keyword, "page": String(page + 1), "pagesize": limit, "format": "json"
            ])
        case .kuwo:
            return try makeRequest(platform, host: "search.kuwo.cn", path: "/r.s", parameters: [
                "all": keyword, "ft": "artist", "itemset": "new2012", "client": "kt", "pn": String(page),
                "rn": limit, "rformat": "json", "encoding": "utf8", "mobi": "1"
            ])
        case .qishui: throw unavailable(platform)
        }
    }

    static func tracksRequest(for artist: Item, offset: Int) throws -> URLRequest {
        try validateArtist(artist, offset: offset)
        let platform = artist.platform, id = artist.artistID, limit = String(tracksPageSize)
        switch platform {
        case .netease:
            return try makeRequest(platform, host: "music.163.com", path: "/api/v1/artist/songs", parameters: [
                "id": id, "offset": String(offset), "limit": limit
            ])
        case .qq:
            guard !isNumericID(id) else { throw unavailable(platform) }
            var request = try makeRequest(platform, host: "u.y.qq.com", path: "/cgi-bin/musicu.fcg", parameters: [:])
            request.httpMethod = "POST"
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "comm": ["ct": 24, "cv": 0, "uin": "0", "format": "json"],
                "req_0": ["module": "musichall.song_list_server", "method": "GetSingerSongList",
                          "param": ["singerMid": id, "begin": offset, "num": tracksPageSize, "order": 1]]
            ])
            return request
        case .kugou:
            return try makeRequest(platform, host: "mobiles.kugou.com", path: "/api/v3/singer/song", parameters: [
                "singerid": id, "page": String(offset / tracksPageSize + 1), "pagesize": limit, "version": "9108", "plat": "0"
            ])
        case .kuwo:
            let name = artist.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 512 else { throw unavailable(platform) }
            return try makeRequest(platform, host: "search.kuwo.cn", path: "/r.s", parameters: [
                "all": name, "ft": "music", "itemset": "web_2013", "client": "kt", "pn": String(offset / tracksPageSize),
                "rn": limit, "rformat": "json", "encoding": "utf8", "mobi": "1"
            ])
        case .qishui: throw unavailable(platform)
        }
    }

    static func parse(_ data: Data, platform: MusicPlatform, offset: Int) throws -> Page {
        try validateOffset(offset, stride: pageSize, recordOffset: platform == .netease)
        let root = try object(data, platform: platform)
        try business(root, platform: platform)
        let container: Object, rawRows: Any?, total: Int?
        switch platform {
        case .netease:
            guard let result = root["result"] as? Object else { throw unavailable(platform) }
            container = result; rawRows = result["artists"]; total = try count(result["artistCount"], platform: platform)
        case .qq:
            guard let result = root["data"] as? Object, let singer = result["singer"] as? Object else { throw unavailable(platform) }
            container = singer; rawRows = singer["list"]; total = try count(singer["totalnum"], platform: platform)
        case .kugou:
            if let result = root["data"] as? Object {
                container = result; rawRows = result["info"]; total = try count(result["total"], platform: platform)
            } else if let rows = root["data"] as? [Any] {
                container = [:]; rawRows = rows; total = nil
            } else { throw unavailable(platform) }
        case .kuwo:
            container = root; rawRows = root["abslist"]; total = try count(root["TOTAL"], platform: platform)
        case .qishui: throw unavailable(platform)
        }
        let rows = try rows(rawRows, total: total, platform: platform)
        var seen = Set<String>()
        let items = rows.prefix(pageSize).compactMap { ($0 as? Object).flatMap { item($0, platform: platform, container: container) } }
            .filter { seen.insert($0.id).inserted }
        guard rows.isEmpty ? (total.map { $0 <= offset } ?? true) : !items.isEmpty else { throw unavailable(platform) }
        return Page(items: items, nextOffset: next(offset, rawCount: rows.count, total: total, stride: pageSize,
                                                  recordOffset: platform == .netease))
    }

    static func parseTracks(_ data: Data, for artist: Item, offset: Int) throws -> CatalogPage {
        try validateArtist(artist, offset: offset)
        let platform = artist.platform
        let root = try object(data, platform: platform)
        try business(root, platform: platform)
        let rawRows: Any?, total: Int?, more: Bool?
        switch platform {
        case .netease:
            rawRows = root["songs"]; total = try count(root["total"], platform: platform)
            more = try boolean(root["more"], platform: platform)
        case .qq:
            guard let req = root["req_0"] as? Object, PlaylistSearch.text(req["code"]) == "0",
                  let body = req["data"] as? Object else { throw unavailable(platform) }
            rawRows = body["songList"]; total = try count(body["totalNum"], platform: platform); more = nil
        case .kugou:
            guard let body = root["data"] as? Object else { throw unavailable(platform) }
            rawRows = body["info"]; total = try count(body["total"], platform: platform); more = nil
        case .kuwo:
            rawRows = root["abslist"]; total = try count(root["TOTAL"], platform: platform); more = nil
        case .qishui: throw unavailable(platform)
        }
        let rows = try rows(rawRows, total: total, platform: platform)
        var seen = Set<String>()
        let parsed = rows.prefix(tracksPageSize).compactMap { value -> Track? in
            guard let row = value as? Object else { return nil }
            switch platform {
            case .netease: return NeteaseCatalog.track(from: row)
            case .qq: return (row["songInfo"] as? Object).flatMap { QQCatalog.track(from: $0) }
            case .kugou, .kuwo: return KugouKuwoCatalog.track(row, platform: platform)
            case .qishui: return nil
            }
        }
        guard rows.isEmpty ? (total.map { $0 <= offset } ?? true) : !parsed.isEmpty else { throw unavailable(platform) }
        // 酷我搜索按原始 ARTISTID 精确过滤；空匹配页仍保留上游下一页。
        let matching = platform == .kuwo ? rows.prefix(tracksPageSize).compactMap { value -> Track? in
            guard let row = value as? Object, PlaylistSearch.text(row["ARTISTID"]) == artist.artistID else { return nil }
            return KugouKuwoCatalog.track(row, platform: .kuwo)
        } : parsed
        let tracks = matching.filter { seen.insert($0.id).inserted }
        return CatalogPage(tracks: tracks, nextOffset: next(offset, rawCount: rows.count, total: total, stride: tracksPageSize,
                                                             recordOffset: platform == .netease, more: more))
    }

    private static func item(_ row: Object, platform: MusicPlatform, container: Object) -> Item? {
        let idKeys: [String], nameKeys: [String], picKeys: [String], songKeys: [String], albumKeys: [String]
        switch platform {
        case .netease:
            idKeys = ["id"]; nameKeys = ["name"]; picKeys = ["picUrl", "img1v1Url"]
            songKeys = ["musicSize", "songSize"]; albumKeys = ["albumSize"]
        case .qq:
            idKeys = ["singerMID", "singerID", "mid", "id"]; nameKeys = ["singerName", "name"]
            picKeys = ["singerPic", "pic"]; songKeys = ["songNum"]; albumKeys = ["albumNum"]
        case .kugou:
            idKeys = ["singerid", "singer_id", "id"]; nameKeys = ["singername", "name"]
            picKeys = ["pic", "image", "imgurl", "avatar"]; songKeys = ["songcount", "song_count"]; albumKeys = ["albumcount", "album_count"]
        case .kuwo:
            idKeys = ["ARTISTID", "artistid", "id"]; nameKeys = ["ARTIST", "artist", "name"]
            picKeys = ["PICPATH", "picpath"]; songKeys = ["SONGNUM", "songnum"]; albumKeys = ["ALBUMNUM", "albumnum"]
        case .qishui: return nil
        }
        guard let id = first(row, idKeys), validID(id, platform: platform), let rawName = first(row, nameKeys) else { return nil }
        let name = MusicText.display(String(rawName.prefix(512)))
        guard !name.isEmpty else { return nil }
        var pic = first(row, picKeys) ?? ""
        if platform == .kuwo, !pic.isEmpty, !pic.hasPrefix("http"), !pic.hasPrefix("//") {
            pic = (first(row, ["BASEPICPATH"]) ?? first(container, ["BASEPICPATH"]) ?? "") + pic
        }
        return Item(platform: platform, artistID: id, name: name, artwork: artwork(pic, platform: platform),
                    songCount: first(row, songKeys).flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil },
                    albumCount: first(row, albumKeys).flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil })
    }

    private static func artwork(_ raw: String, platform: MusicPlatform) -> URL? {
        if platform == .kugou || platform == .kuwo { return KugouKuwoCatalog.coverURL(raw, platform: platform) }
        let text = raw.hasPrefix("//") ? "https:\(raw)" : raw
        guard var parts = URLComponents(string: text), parts.port == nil, parts.user == nil, parts.password == nil,
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = parts.host?.lowercased() else { return nil }
        switch platform {
        case .netease: guard host.hasSuffix(".music.126.net") || host.hasSuffix(".music.163.com") else { return nil }
        case .qq: guard host == "y.gtimg.cn" || host.hasSuffix(".qpic.cn") else { return nil }
        default: return nil
        }
        parts.scheme = "https"
        return parts.url.flatMap { Web.secureURL($0.absoluteString) }
    }

    private static func first(_ row: Object, _ keys: [String]) -> String? {
        keys.compactMap { PlaylistSearch.text(row[$0]) }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func isNumericID(_ id: String) -> Bool {
        (1...32).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func validID(_ id: String, platform: MusicPlatform) -> Bool {
        platform == .qq ? QQCatalog.validMID(id) : isNumericID(id)
    }

    private static func validateArtist(_ artist: Item, offset: Int) throws {
        guard validID(artist.artistID, platform: artist.platform) else { throw PlayerIssue("歌手编号无效。") }
        let stride = artist.platform == .qq && isNumericID(artist.artistID) ? QQCatalog.pageSize : tracksPageSize
        try validateOffset(offset, stride: stride, recordOffset: artist.platform == .netease)
    }

    private static func validateOffset(_ offset: Int, stride: Int, recordOffset: Bool) throws {
        guard (0...maximumOffset).contains(offset), recordOffset || offset.isMultiple(of: stride) else {
            throw PlayerIssue("歌手目录页码超出范围。")
        }
    }

    private static func makeRequest(_ platform: MusicPlatform, host: String, path: String, parameters: [String: String]) throws -> URLRequest {
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = host; parts.path = path
        if !parameters.isEmpty { parts.queryItems = parameters.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) } }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw unavailable(platform) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        let referer: String
        switch platform {
        case .netease: referer = "https://music.163.com/"
        case .qq: referer = "https://y.qq.com/"
        case .kugou: referer = "https://www.kugou.com/"
        case .kuwo: referer = "https://www.kuwo.cn/"
        case .qishui: throw unavailable(platform)
        }
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func validateResponse(_ data: Data, status: Int, platform: MusicPlatform) throws {
        guard (200..<300).contains(status), !data.isEmpty, data.count <= responseLimit else { throw unavailable(platform) }
    }

    private static func object(_ data: Data, platform: MusicPlatform) throws -> Object {
        guard !data.isEmpty, data.count <= responseLimit, let root = (try? JSONSerialization.jsonObject(with: data)) as? Object else {
            throw unavailable(platform)
        }
        return root
    }

    private static func business(_ root: Object, platform: MusicPlatform) throws {
        switch platform {
        case .netease: guard PlaylistSearch.text(root["code"]) == "200" else { throw unavailable(platform) }
        case .qq: guard PlaylistSearch.text(root["code"]) == "0" else { throw unavailable(platform) }
        case .kugou:
            guard PlaylistSearch.text(root["status"]) == "1", root["errcode"] == nil || PlaylistSearch.text(root["errcode"]) == "0" else { throw unavailable(platform) }
        case .kuwo:
            guard root["result"] == nil || PlaylistSearch.text(root["result"]) == "ok",
                  root["code"] == nil || ["0", "200"].contains(PlaylistSearch.text(root["code"]) ?? "") else { throw unavailable(platform) }
        case .qishui: throw unavailable(platform)
        }
    }

    private static func count(_ value: Any?, platform: MusicPlatform) throws -> Int? {
        guard let value else { return nil }
        guard let count = PlaylistSearch.count(value) else { throw unavailable(platform) }
        return count
    }

    private static func boolean(_ value: Any?, platform: MusicPlatform) throws -> Bool? {
        guard let value else { return nil }
        if let text = value as? String, text == "true" || text == "false" { return text == "true" }
        // JSON 布尔不能与数字计数混淆。
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
        throw unavailable(platform)
    }

    private static func rows(_ value: Any?, total: Int?, platform: MusicPlatform) throws -> [Any] {
        if let rows = value as? [Any] { return rows }
        if value == nil, total == 0 { return [] }
        throw unavailable(platform)
    }

    private static func next(_ offset: Int, rawCount: Int, total: Int?, stride: Int, recordOffset: Bool, more: Bool? = nil) -> Int? {
        let next = offset + (recordOffset ? min(rawCount, stride) : stride)
        let hasMore = more ?? total.map { next < $0 } ?? (rawCount >= stride)
        return rawCount > 0 && hasMore && next <= maximumOffset ? next : nil
    }

    static func belongsToArtist(_ track: Track, named name: String) -> Bool {
        let expected = MusicText.display(name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expected.isEmpty else { return false }
        return track.artist.components(separatedBy: CharacterSet(charactersIn: "/、,&;；")).contains {
            MusicText.display($0).trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(expected) == .orderedSame
        }
    }

    private static func unavailable(_ platform: MusicPlatform) -> PlayerIssue {
        PlayerIssue("\(platform.title)歌手目录暂不可用，请稍后重试。")
    }

    private static func safe(_ error: Error, platform: MusicPlatform) -> Error {
        if error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled { return CancellationError() }
        return (error as? PlayerIssue) ?? unavailable(platform)
    }
}

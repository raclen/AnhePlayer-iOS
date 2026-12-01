import CoreFoundation
import Foundation

enum PlaylistSearch {
    struct Item: Identifiable, Equatable {
        let platform: MusicPlatform
        let sourceID, title, creator: String
        let songCount: Int?
        var id: String { "\(platform.rawValue)_\(sourceID)" }
    }

    struct Page {
        let items: [Item]
        let nextOffset: Int?
    }

    private typealias Object = [String: Any]
    static let pageSize = 15
    private static let maximumOffset = 1500

    static func supports(_ platform: MusicPlatform) -> Bool { platform != .qishui }

    static func search(_ query: String, platform: MusicPlatform, offset: Int, using session: URLSession = Web.catalog) async throws -> Page {
        let (bytes, _) = try await Web.read(request(query, platform: platform, offset: offset), using: session) { response in
            guard (200..<300).contains(response.statusCode) else {
                throw PlayerIssue("\(platform.title)歌单搜索失败（HTTP \(response.statusCode)）。")
            }
        }
        return try parse(bytes, platform: platform, offset: offset)
    }

    static func request(_ query: String, platform: MusicPlatform, offset: Int) throws -> URLRequest {
        try validate(platform, offset: offset)
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw PlayerIssue("请输入歌单关键词。") }
        let page = String(offset / pageSize), limit = String(pageSize)
        var parts = URLComponents()
        parts.scheme = "https"
        let referer: String, params: [String: String]
        switch platform {
        case .netease:
            parts.host = "music.163.com"; parts.path = "/api/search/get/web"; referer = "https://music.163.com/"
            params = ["s": keyword, "type": "1000", "offset": String(offset), "limit": limit, "total": "true", "csrf_token": ""]
        case .qq:
            parts.host = "c.y.qq.com"; parts.path = "/soso/fcgi-bin/client_music_search_songlist"; referer = "https://y.qq.com/"
            params = ["query": keyword, "page_no": page, "num_per_page": limit, "remoteplace": "txt.yqq.playlist", "format": "json",
                      "inCharset": "utf8", "outCharset": "utf-8", "platform": "yqq", "needNewCode": "0"]
        case .kuwo:
            parts.host = "search.kuwo.cn"; parts.path = "/r.s"; referer = "https://www.kuwo.cn/"
            params = ["all": keyword, "ft": "playlist", "itemset": "new2012", "client": "kt", "pn": page, "rn": limit,
                      "rformat": "json", "encoding": "utf8", "mobi": "1"]
        case .kugou:
            parts.host = "mobiles.kugou.com"; parts.path = "/api/v3/search/special"; referer = "https://www.kugou.com/"
            params = ["keyword": keyword, "page": String(offset / pageSize + 1), "pagesize": limit, "format": "json"]
        case .qishui: throw PlayerIssue("汽水音乐只支持搜索歌曲。")
        }
        parts.queryItems = params.sorted(by: { $0.key < $1.key }).map { .init(name: $0.key, value: $0.value) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw PlayerIssue("歌单关键词无效。") }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func parse(_ data: Data, platform: MusicPlatform, offset: Int) throws -> Page {
        try validate(platform, offset: offset)
        let issue = PlayerIssue("\(platform.title)未返回有效的歌单列表，请稍后重试。")
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object else { throw issue }
        let container: Object, rowsKey: String, totalKey: String
        switch platform {
        case .netease:
            guard text(root["code"]) == "200", let result = root["result"] as? Object else { throw issue }
            container = result; rowsKey = "playlists"; totalKey = "playlistCount"
        case .qq:
            guard text(root["code"]) == "0", let result = root["data"] as? Object else { throw issue }
            container = result; rowsKey = "list"; totalKey = "sum"
        case .kuwo:
            guard root["result"] == nil || text(root["result"]) == "ok",
                  root["code"] == nil || ["0", "200"].contains(text(root["code"]) ?? "") else { throw issue }
            container = root; rowsKey = "abslist"; totalKey = "TOTAL"
        case .kugou:
            guard text(root["status"]) == "1", root["errcode"] == nil || text(root["errcode"]) == "0",
                  let result = root["data"] as? Object else { throw issue }
            container = result; rowsKey = "info"; totalKey = "total"
        case .qishui: throw issue
        }
        return try page(container[rowsKey], total: count(container[totalKey]), platform: platform, offset: offset, issue: issue)
    }

    static func page(_ rawRows: Any?, total: Int?, platform: MusicPlatform, offset: Int, issue: PlayerIssue, ended: Bool = false) throws -> Page {
        let rows: [Any]
        if let list = rawRows as? [Any] { rows = list }
        else if rawRows == nil, total == 0 { rows = [] }
        else { throw issue }
        var seen = Set<String>()
        let items = rows.prefix(pageSize).compactMap { ($0 as? Object).flatMap { item($0, platform: platform) } }
            .filter { seen.insert($0.id).inserted }
        guard rows.isEmpty ? (total.map { $0 <= offset } ?? true) : !items.isEmpty else { throw issue }
        // 平台页跨度与返回/去重结果数无关，QQ 的一页有时不足 15 条。
        let next = offset + pageSize
        let more = !ended && !rows.isEmpty && (total.map { next < $0 } ?? (rows.count >= pageSize))
        return Page(items: items, nextOffset: more && next <= maximumOffset ? next : nil)
    }

    private static func item(_ row: Object, platform: MusicPlatform) -> Item? {
        let keys: (id: String, title: String, count: String)
        let creator: String?
        switch platform {
        case .netease: keys = ("id", "name", "trackCount"); creator = (row["creator"] as? Object)?["nickname"] as? String
        case .qq: keys = ("dissid", "dissname", "song_count"); creator = (row["creator"] as? Object)?["name"] as? String
        case .kuwo: keys = ("playlistid", "name", "songnum"); creator = row["nickname"] as? String
        case .kugou: keys = ("specialid", "specialname", "songcount"); creator = row["nickname"] as? String ?? row["singername"] as? String
        case .qishui: return nil
        }
        guard let id = text(row[keys.id]), PublicPlaylistImport.isID(id), let name = row[keys.title] as? String else { return nil }
        let title = MusicText.display(String(name.prefix(512)))
        guard !title.isEmpty else { return nil }
        let canonicalID = String(id.drop(while: { $0 == "0" }))
        return Item(platform: platform, sourceID: canonicalID, title: title,
                    creator: MusicText.display(String((creator ?? "").prefix(256))), songCount: count(row[keys.count]))
    }

    static func text(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        // Foundation 保留 JSON 整数的十进制值，不经 Double 中转；布尔值不是 ID 或计数。
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.stringValue
    }

    static func count(_ value: Any?) -> Int? {
        guard let text = text(value), let number = Int(text), number >= 0 else { return nil }
        return number
    }

    static func validate(_ platform: MusicPlatform, offset: Int) throws {
        guard supports(platform) else { throw PlayerIssue("汽水音乐只支持搜索歌曲。") }
        guard (0...maximumOffset).contains(offset), offset.isMultiple(of: pageSize) else { throw PlayerIssue("歌单搜索页码超出范围。") }
    }
}

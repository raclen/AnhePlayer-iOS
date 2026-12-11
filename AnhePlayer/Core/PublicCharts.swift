import CoreFoundation
import Foundation

enum PublicCharts {
    struct Item: Identifiable, Equatable {
        let platform: MusicPlatform
        let sourceID, title, subtitle: String
        let artwork: URL?
        var description: String = ""
        var id: String { "\(platform.rawValue)_rank_\(sourceID)" }
    }

    static let platforms: [MusicPlatform] = [.kugou, .netease, .qq, .kuwo]
    private static let pageSize = OnlineCollectionPage.size
    private static let transport = Web.session(allowsRedirects: false, resourceTimeout: 12)
    private typealias Object = [String: Any]

    static func list(_ platform: MusicPlatform, using session: URLSession = transport) async throws -> [Item] {
        if platform == .kuwo { return try await KuwoPublicDiscovery.charts(using: session) }
        let request: URLRequest
        switch platform {
        case .kugou: request = try makeRequest(platform, path: "/api/v3/rank/list", query: ["version": "9108", "plat": "0"])
        case .netease: request = try makeRequest(platform, path: "/api/toplist/detail")
        case .qq: request = try makeRequest(platform, path: "/v8/fcg-bin/fcg_myqq_toplist.fcg", query: ["format": "json"])
        case .kuwo, .qishui: throw PlayerIssue("暂不支持\(platform.title)排行榜。")
        }
        let root = try await read(request, platform: platform, using: session)
        let rows: [Any]?
        switch platform {
        case .kugou: rows = (root["data"] as? Object)?["info"] as? [Any]
        case .netease: rows = root["list"] as? [Any]
        case .qq: rows = (root["data"] as? Object)?["topList"] as? [Any]
        case .kuwo, .qishui: rows = nil
        }
        guard let rows else { throw invalid(platform) }
        var seen = Set<String>()
        let items = rows.compactMap { ($0 as? Object).flatMap { item($0, platform: platform) } }
            .filter { seen.insert($0.id).inserted }
        guard rows.isEmpty || !items.isEmpty else { throw invalid(platform) }
        return items
    }

    static func load(_ item: Item, using session: URLSession = transport) async throws -> PlaylistImportPreview {
        // 网易云的榜单 ID 本身就是歌单 ID；QQ 和酷狗的榜单编号不用于普通歌单接口。
        if item.platform == .netease {
            guard let id = chartID(item.sourceID) else { throw PlayerIssue("排行榜编号无效。") }
            return try await NeteasePlaylistImport.load(id, using: session)
        }
        var tracks: [Track] = [], seen = Set<String>(), total = 0
        for offset in stride(from: 0, to: PublicPlaylistImport.limit, by: pageSize) {
            try Task.checkCancellation()
            let page = try await browse(item, offset: offset, using: session)
            if page.tracks.isEmpty, page.total > offset { throw invalid(item.platform) }
            total = page.total
            tracks.append(contentsOf: page.tracks.filter { seen.insert($0.id).inserted })
            if page.nextOffset == nil { break }
        }
        try Task.checkCancellation()
        return .init(title: item.title, tracks: tracks, total: max(total, tracks.count))
    }

    static func browse(_ item: Item, offset: Int, using session: URLSession = transport) async throws -> OnlineCollectionPage {
        try OnlineCollectionPage.validate(offset)
        let platform = item.platform
        guard platforms.contains(platform) else { throw PlayerIssue("暂不支持\(platform.title)排行榜。") }
        guard let id = chartID(item.sourceID) else { throw PlayerIssue("排行榜编号无效。") }
        if platform == .netease {
            return try await NeteasePlaylistImport.browse(id, offset: offset, using: session, includeRanks: true)
        }
        if platform == .kuwo { return try await KuwoPublicDiscovery.chart(item, offset: offset, using: session) }

        let request: URLRequest
        if platform == .qq {
            request = try makeRequest(platform, path: "/v8/fcg-bin/fcg_v8_toplist_cp.fcg", query: [
                "format": "json", "topid": id, "page": "detail", "type": "top",
                "song_begin": String(offset), "song_num": String(pageSize)
            ])
        } else {
            request = try makeRequest(platform, path: "/api/v3/rank/song", query: [
                "rankid": id, "page": String(offset / pageSize + 1), "pagesize": String(pageSize), "version": "9108", "plat": "0"
            ])
        }
        let root = try await read(request, platform: platform, using: session)
        let reportedTotal: Int?, rows: [Any]?
        if platform == .qq {
            if let returnedID = (root["topinfo"] as? Object)?["topID"], chartID(returnedID) != id { throw invalid(platform) }
            if let returnedOffset = root["song_begin"], count(returnedOffset) != offset { throw invalid(platform) }
            reportedTotal = count(root["total_song_num"])
            rows = root["songlist"] as? [Any]
        } else {
            let data = root["data"] as? Object
            reportedTotal = count(data?["total"])
            rows = data?["info"] as? [Any]
        }
        guard let reportedTotal, let rows,
              rows.isEmpty ? offset >= reportedTotal : offset < reportedTotal else { throw invalid(platform) }
        var seen = Set<String>()
        var ranks: [String: Int] = [:]
        let page = rows.prefix(pageSize).enumerated().compactMap { index, value -> Track? in
            guard let row = value as? Object else { return nil }
            let track = platform == .qq ? QQCatalog.track(from: row["data"] as? Object ?? row) : KugouKuwoCatalog.track(row, platform: .kugou)
            guard let track, seen.insert(track.id).inserted else { return nil }
            ranks[track.id] = offset + index + 1
            return track
        }
        let info = root["topinfo"] as? Object ?? root["data"] as? Object ?? [:]
        let metadata = PublicCollectionMetadata(artwork: item.artwork, description: display(info["info"] ?? info["intro"]), ranks: ranks)
        return .init(title: item.title, tracks: page, total: reportedTotal,
                     nextOffset: OnlineCollectionPage.next(after: offset, rawCount: rows.count, total: reportedTotal), metadata: metadata)
    }

    static func artwork(for item: Item) async throws -> Data? {
        guard let url = item.artwork.flatMap({ artworkURL($0.absoluteString, platform: item.platform) }) else { return nil }
        let (data, _) = try await Web.read(URLRequest(url: url, timeoutInterval: 12), using: transport) { response in
            guard (200..<300).contains(response.statusCode), response.mimeType?.hasPrefix("image/") == true else {
                throw PlayerIssue("无法读取榜单封面。")
            }
        }
        return data
    }

    private static func item(_ row: Object, platform: MusicPlatform) -> Item? {
        let rawID: Any?, title: String, detail: String, cover: String
        let songCount: Int?
        switch platform {
        case .kugou:
            rawID = row["rankid"] ?? row["id"]; title = display(row["rankname"] ?? row["name"])
            detail = firstText(row["update_frequency"], row["intro"])
            cover = firstText(row["imgurl"], row["img_cover"], row["bannerurl"], row["album_img_9"])
            songCount = count(row["songcount"] ?? row["total"])
        case .netease:
            rawID = row["id"]; title = display(row["name"])
            detail = firstSong(row["tracks"], title: "first", artist: "second") ?? firstText(row["updateFrequency"], row["description"])
            cover = display(row["coverImgUrl"]); songCount = count(row["trackCount"])
        case .qq:
            rawID = row["id"]; title = display(row["topTitle"] ?? row["name"])
            detail = firstSong(row["songList"], title: "songname", artist: "singername") ?? ""
            cover = display(row["picUrl"]); songCount = nil
        case .kuwo, .qishui: return nil
        }
        guard let id = chartID(rawID), !title.isEmpty else { return nil }
        return .init(platform: platform, sourceID: id, title: title,
                     subtitle: detail.isEmpty ? songCount.map { "收录 \($0) 首" } ?? "" : detail,
                     artwork: artworkURL(cover, platform: platform),
                     description: MusicText.display(String(((row["description"] ?? row["intro"] ?? row["info"]) as? String ?? "").prefix(4096))))
    }

    private static func firstSong(_ value: Any?, title: String, artist: String) -> String? {
        for row in (value as? [Any] ?? []).prefix(3).compactMap({ $0 as? Object }) {
            let name = display(row[title]), singer = display(row[artist])
            if !name.isEmpty { return singer.isEmpty ? name : "\(name) · \(singer)" }
        }
        return nil
    }

    private static func firstText(_ values: Any?...) -> String {
        values.lazy.map { display($0) }.first(where: { !$0.isEmpty }) ?? ""
    }

    private static func display(_ value: Any?) -> String {
        MusicText.display(String((value as? String ?? "").prefix(1024)))
    }

    static func artworkURL(_ value: String, platform: MusicPlatform) -> URL? {
        let text = value.replacingOccurrences(of: "{size}", with: "480")
        guard var parts = URLComponents(string: text.hasPrefix("//") ? "https:\(text)" : text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), parts.port == nil, parts.user == nil, parts.password == nil,
              parts.fragment == nil, !parts.path.isEmpty else { return nil }
        switch platform {
        case .netease: guard host.hasSuffix(".music.126.net") else { return nil }
        case .qq: guard host == "y.gtimg.cn" || host == "y.qq.com" else { return nil }
        case .kugou: guard host.hasSuffix(".kugou.com") else { return nil }
        case .kuwo: return KugouKuwoCatalog.coverURL(text, platform: .kuwo)
        case .qishui: return nil
        }
        parts.scheme = "https"
        return parts.url
    }

    private static func makeRequest(_ platform: MusicPlatform, path: String, query: [String: String] = [:]) throws -> URLRequest {
        var parts = URLComponents()
        parts.scheme = "https"; parts.path = path
        let referer: String
        switch platform {
        case .kugou: parts.host = "mobiles.kugou.com"; referer = "https://www.kugou.com/"
        case .netease: parts.host = "music.163.com"; referer = "https://music.163.com/"
        case .qq: parts.host = "c.y.qq.com"; referer = "https://y.qq.com/"
        case .kuwo, .qishui: throw invalid(platform)
        }
        if !query.isEmpty { parts.queryItems = query.sorted(by: { $0.key < $1.key }).map { .init(name: $0.key, value: $0.value) } }
        guard let url = parts.url else { throw invalid(platform) }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func read(_ request: URLRequest, platform: MusicPlatform, using session: URLSession) async throws -> Object {
        let (data, _) = try await Web.read(request, using: session) { response in
            guard (200..<300).contains(response.statusCode) else {
                throw PlayerIssue("无法读取\(platform.title)排行榜（HTTP \(response.statusCode)）。")
            }
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object else { throw invalid(platform) }
        switch platform {
        case .netease: guard text(root["code"]) == "200" else { throw invalid(platform) }
        case .qq: guard text(root["code"]) == "0" else { throw invalid(platform) }
        case .kugou:
            guard text(root["status"]) == "1", root["errcode"] == nil || text(root["errcode"]) == "0" else { throw invalid(platform) }
        case .kuwo, .qishui: throw invalid(platform)
        }
        return root
    }

    private static func text(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.stringValue
    }

    private static func count(_ value: Any?) -> Int? {
        guard let number = text(value).flatMap({ Int($0) }), number >= 0 else { return nil }
        return number
    }

    private static func chartID(_ value: Any?) -> String? {
        guard let id = text(value), PublicPlaylistImport.isID(id) else { return nil }
        return String(id.drop(while: { $0 == "0" }))
    }

    private static func invalid(_ platform: MusicPlatform) -> PlayerIssue {
        PlayerIssue("\(platform.title)未返回有效的排行榜数据，请稍后重试。")
    }
}

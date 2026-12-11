import CommonCrypto
import Foundation

/// 酷我公开发现目录。协议常量是公开客户端参数，不读取或携带任何账号凭据。
enum KuwoPublicDiscovery {
    typealias Object = [String: Any]
    static let transport = Web.session(allowsRedirects: false, resourceTimeout: 12)
    private static let appID = "y67sprxhhpws"
    private static let key = Data([0x70, 0x57, 0x27, 0x3d, 0xc7, 0xfa, 0x29, 0xbf,
                                   0x39, 0x44, 0x2d, 0x72, 0xdd, 0x5e, 0x8c, 0xe4])
    private static var invalid: PlayerIssue { PlayerIssue("酷我未返回有效的公开目录，请稍后重试。") }

    static func charts(using session: URLSession) async throws -> [PublicCharts.Item] {
        let root = try await get(host: "qukudata.kuwo.cn", path: "/q.k", query: [
            "op": "query", "cont": "tree", "node": "2", "pn": "0", "rn": "1000", "fmt": "json", "level": "2"
        ], using: session)
        guard let rows = root["child"] as? [Any] else { throw invalid }
        var seen = Set<String>()
        let items = rows.prefix(1000).compactMap { value -> PublicCharts.Item? in
            guard let row = value as? Object, text(row, "source") == "1",
                  let id = identifier(row["sourceid"] ?? row["id"]), seen.insert(id).inserted else { return nil }
            let title = display(row["name"])
            guard !title.isEmpty else { return nil }
            return .init(platform: .kuwo, sourceID: id, title: title, subtitle: display(row["info"]),
                         artwork: cover(row, keys: ["pic", "img", "imgurl"]), description: display(row["info"]))
        }
        guard rows.isEmpty || !items.isEmpty else { throw invalid }
        return items
    }

    static func chartRequest(id: String, offset: Int, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws -> URLRequest {
        try OnlineCollectionPage.validate(offset)
        guard let id = identifier(id) else { throw invalid }
        let body: Object = ["uid": "", "devId": "", "sFrom": "kuwo_sdk", "user_type": "AP",
                            "carSource": "kwplayercar_ar_6.0.1.0_apk_keluze.apk", "id": id,
                            "pn": offset / OnlineCollectionPage.size, "rn": OnlineCollectionPage.size]
        let json = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        let encrypted = try aes(json, operation: CCOperation(kCCEncrypt)).base64EncodedString()
        let bytes = Data("\(appID)\(encrypted)\(now)".utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        _ = bytes.withUnsafeBytes { CC_MD5($0.baseAddress, CC_LONG(bytes.count), &digest) }
        return try request(host: "wbd.kuwo.cn", path: "/api/bd/bang/bang_info", query: [
            "data": encrypted, "time": String(now), "appId": appID,
            "sign": digest.map { String(format: "%02X", $0) }.joined()
        ])
    }

    static func decodeChart(_ data: Data) throws -> Object {
        guard let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let encoded = raw.removingPercentEncoding, let cipher = Data(base64Encoded: encoded),
              !cipher.isEmpty, cipher.count.isMultiple(of: kCCBlockSizeAES128) else { throw invalid }
        let plain = try aes(cipher, operation: CCOperation(kCCDecrypt))
        guard let text = String(data: plain, encoding: .utf8), let first = text.firstIndex(of: "{"),
              let last = text.lastIndex(of: "}"), first < last,
              let root = (try? JSONSerialization.jsonObject(with: Data(text[first...last].utf8))) as? Object,
              PlaylistSearch.text(root["code"]) == "200" else { throw invalid }
        return root
    }

    static func chart(_ item: PublicCharts.Item, offset: Int, using session: URLSession) async throws -> OnlineCollectionPage {
        let data = try await read(chartRequest(id: item.sourceID, offset: offset), using: session)
        let root = try decodeChart(data)
        guard let payload = root["data"] as? Object, let rows = payload["musiclist"] as? [Any],
              let total = PlaylistSearch.count(payload["total"]) else { throw invalid }
        if let returnedID = payload["id"], identifier(returnedID) != identifier(item.sourceID) { throw invalid }
        if let page = payload["pn"], PlaylistSearch.count(page) != offset / OnlineCollectionPage.size { throw invalid }
        return try chartPage(rows, total: total, item: item, offset: offset, payload: payload)
    }

    static func chartPage(_ rows: [Any], total: Int, item: PublicCharts.Item, offset: Int, payload: Object = [:]) throws -> OnlineCollectionPage {
        try OnlineCollectionPage.validate(offset)
        guard total >= 0, rows.isEmpty ? offset >= total : offset < total else { throw invalid }
        var seen = Set<String>(), ranks: [String: Int] = [:]
        let tracks = rows.prefix(OnlineCollectionPage.size).enumerated().compactMap { index, value -> Track? in
            guard let row = value as? Object, let song = KugouKuwoCatalog.track(row, platform: .kuwo),
                  seen.insert(song.id).inserted else { return nil }
            ranks[song.id] = offset + index + 1
            return song
        }
        guard rows.isEmpty || !tracks.isEmpty else { throw invalid }
        let details = PublicCollectionMetadata(artwork: cover(payload, keys: ["pic", "img"]) ?? item.artwork,
                                              description: display(payload["info"] ?? payload["intro"]), ranks: ranks)
        return .init(title: item.title, tracks: tracks, total: total,
                     nextOffset: OnlineCollectionPage.next(after: offset, rawCount: rows.count, total: total), metadata: details)
    }

    static func categories(using session: URLSession) async throws -> [PopularPlaylists.Group] {
        let root = try await get(host: "wapi.kuwo.cn", path: "/api/pc/classify/playlist/getTagList", query: [
            "cmd": "rcm_keyword_playlist", "user": "0", "prod": "kwplayer_pc_9.0.5.0", "vipver": "9.0.5.0",
            "source": "kwplayer_pc_9.0.5.0", "loginUid": "0", "loginSid": "0", "appUid": "76039576"
        ], using: session)
        return try categoryGroups(root)
    }

    static func categoryGroups(_ root: Object) throws -> [PopularPlaylists.Group] {
        guard let rows = root["data"] as? [Any] else { throw invalid }
        var seen = Set<String>(), groups: [PopularPlaylists.Group] = []
        for (index, value) in rows.prefix(100).enumerated() {
            guard let row = value as? Object, let entries = row["data"] as? [Any] else { throw invalid }
            let categories = entries.prefix(500).compactMap { value -> PopularPlaylists.Category? in
                guard let entry = value as? Object, text(entry, "digest") == "10000",
                      let id = identifier(entry["id"]), seen.insert(id).inserted else { return nil }
                let title = display(entry["name"])
                return title.isEmpty ? nil : .init(platform: .kuwo, sourceID: id, title: title)
            }
            let title = display(row["name"])
            if !categories.isEmpty { groups.append(.init(id: index, title: title.isEmpty ? "分类" : title, categories: categories)) }
        }
        return groups
    }

    static func playlists(category: PopularPlaylists.Category?, offset: Int, using session: URLSession) async throws -> PopularPlaylists.Page {
        try PlaylistSearch.validate(.kuwo, offset: offset)
        var query = ["loginUid": "0", "loginSid": "0", "appUid": "76039576",
                     "pn": String(offset / PlaylistSearch.pageSize + 1), "rn": String(PlaylistSearch.pageSize)]
        if let category {
            guard category.platform == .kuwo, let id = identifier(category.sourceID) else { throw invalid }
            query["id"] = id
        } else { query["order"] = "hot" }
        let path = category == nil ? "getRcmPlayList" : "getTagPlayList"
        let root = try await get(host: "wapi.kuwo.cn", path: "/api/pc/classify/playlist/\(path)", query: query, using: session)
        return try playlistPage(root, offset: offset)
    }

    static func playlistPage(_ root: Object, offset: Int) throws -> PopularPlaylists.Page {
        try PlaylistSearch.validate(.kuwo, offset: offset)
        guard let payload = root["data"] as? Object, let rows = payload["data"] as? [Any],
              let total = PlaylistSearch.count(payload["total"]) else { throw invalid }
        // 转为现有消费者的字段，不改全局歌单搜索适配器。
        let normalized: [Object] = rows.map { value in
            guard let row = value as? Object else { return [:] }
            return ["playlistid": row["id"] ?? NSNull(), "name": row["name"] ?? NSNull(),
                    "nickname": row["uname"] ?? NSNull(), "songnum": row["total"] ?? NSNull()]
        }
        let page = try PlaylistSearch.page(normalized, total: total, platform: .kuwo, offset: offset, issue: invalid)
        var metadata: [String: PublicCollectionMetadata] = [:]
        for row in rows.prefix(PlaylistSearch.pageSize).compactMap({ $0 as? Object }) {
            if let id = identifier(row["id"]), metadata["kw_\(id)"] == nil { metadata["kw_\(id)"] = .parse(row, platform: .kuwo) }
        }
        return .init(page, metadata: metadata)
    }

    static func identifier(_ value: Any?) -> String? {
        guard let text = PlaylistSearch.text(value), PublicPlaylistImport.isID(text) else { return nil }
        return String(text.drop(while: { $0 == "0" }))
    }

    static func display(_ value: Any?) -> String { MusicText.display(String((value as? String ?? "").prefix(4096))) }
    private static func text(_ row: Object, _ key: String) -> String? { PlaylistSearch.text(row[key]) }
    private static func cover(_ row: Object, keys: [String]) -> URL? {
        keys.compactMap { row[$0] as? String }.compactMap { KugouKuwoCatalog.coverURL($0, platform: .kuwo) }.first
    }

    private static func request(host: String, path: String, query: [String: String]) throws -> URLRequest {
        guard ["qukudata.kuwo.cn", "wbd.kuwo.cn", "wapi.kuwo.cn"].contains(host) else { throw invalid }
        var parts = URLComponents(); parts.scheme = "https"; parts.host = host; parts.path = path
        parts.queryItems = query.sorted(by: { $0.key < $1.key }).map { .init(name: $0.key, value: $0.value) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw invalid }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpShouldHandleCookies = false
        request.setValue("https://www.kuwo.cn/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func read(_ request: URLRequest, using session: URLSession) async throws -> Data {
        try Task.checkCancellation()
        let (data, _) = try await Web.read(request, using: session) { response in
            guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("酷我公开目录加载失败（HTTP \(response.statusCode)）。") }
        }
        try Task.checkCancellation()
        return data
    }

    private static func get(host: String, path: String, query: [String: String], using session: URLSession) async throws -> Object {
        let data = try await read(request(host: host, path: path, query: query), using: session)
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object,
              root["code"] == nil || PlaylistSearch.text(root["code"]) == "200" else { throw invalid }
        return root
    }

    private static func aes(_ data: Data, operation: CCOperation) throws -> Data {
        let capacity = data.count + kCCBlockSizeAES128
        var output = Data(count: capacity), written = 0
        let status = output.withUnsafeMutableBytes { dest in
            data.withUnsafeBytes { src in key.withUnsafeBytes { key in
                CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                        key.baseAddress, kCCKeySizeAES128, nil, src.baseAddress, data.count, dest.baseAddress, capacity, &written)
            } }
        }
        guard status == kCCSuccess else { throw invalid }
        return Data(output.prefix(written))
    }
}

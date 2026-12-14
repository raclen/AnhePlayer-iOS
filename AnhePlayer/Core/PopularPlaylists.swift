import Foundation

enum PopularPlaylists {
    struct Category: Identifiable, Hashable, Codable {
        let platform: MusicPlatform
        let sourceID, title: String
        var id: String { "\(platform.rawValue)_\(sourceID)" }
    }

    struct Group: Identifiable, Equatable {
        let id: Int
        let title: String
        let categories: [Category]
    }

    struct Page {
        let items: [PlaylistSearch.Item]
        let nextOffset: Int?
        var metadata: [String: PublicCollectionMetadata] = [:]

        init(_ page: PlaylistSearch.Page, metadata: [String: PublicCollectionMetadata] = [:]) {
            items = page.items; nextOffset = page.nextOffset; self.metadata = metadata
        }
    }

    static let platforms: [MusicPlatform] = [.kugou, .netease, .qq, .kuwo]
    private static let transport = Web.session(allowsRedirects: false, resourceTimeout: 12)
    private typealias Object = [String: Any]

    static func categories(_ platform: MusicPlatform, using session: URLSession = transport) async throws -> [Group] {
        if platform == .kuwo { return try await KuwoPublicDiscovery.categories(using: session) }
        let root: Object
        let groupRows: [Any]?, itemKey: String, groupNameKey: String
        switch platform {
        case .netease:
            root = try await get(platform, "/api/playlist/hottags", using: session)
            guard let tags = root["tags"] as? [Any] else { throw invalid(platform, "分类") }
            groupRows = [["name": "热门分类", "tags": tags] as Object]
            itemKey = "tags"; groupNameKey = "name"
        case .qq:
            root = try await get(platform, "/splcloud/fcgi-bin/fcg_get_diss_tag_conf.fcg", ["format": "json", "outCharset": "utf-8"], using: session)
            groupRows = (root["data"] as? Object)?["categories"] as? [Any]
            itemKey = "items"; groupNameKey = "categoryGroupName"
        case .kugou:
            root = try await get(platform, "/api/v3/tag/list", ["version": "9108", "plat": "0"], using: session)
            groupRows = (root["data"] as? Object)?["info"] as? [Any]
            itemKey = "children"; groupNameKey = "name"
        case .kuwo, .qishui: throw unsupported(platform)
        }
        let failure = invalid(platform, "分类")
        guard let groupRows else { throw failure }
        var seen = Set<String>(), groups: [Group] = []
        for (index, value) in groupRows.enumerated() {
            guard let row = value as? Object, let rawItems = row[itemKey] as? [Any] else { throw failure }
            let categories = rawItems.compactMap { value -> Category? in
                guard let entry = value as? Object else { return nil }
                let title = display(entry[platform == .qq ? "categoryName" : "name"])
                guard !title.isEmpty, title != "全部" else { return nil }
                let id: String
                if platform == .qq {
                    guard let rawID = PlaylistSearch.text(entry["categoryId"]), PublicPlaylistImport.isID(rawID), rawID != "10000000" else { return nil }
                    id = rawID
                } else { id = title }
                guard seen.insert(id).inserted else { return nil }
                return .init(platform: platform, sourceID: id, title: title)
            }
            let title = display(row[groupNameKey])
            if !categories.isEmpty { groups.append(.init(id: index, title: title.isEmpty ? "分类" : title, categories: categories)) }
        }
        return groups
    }

    static func list(_ platform: MusicPlatform, category: Category?, offset: Int,
                     using session: URLSession = transport) async throws -> Page {
        guard platforms.contains(platform) else { throw unsupported(platform) }
        try PlaylistSearch.validate(platform, offset: offset)
        if let category, category.platform != platform { throw PlayerIssue("歌单分类与所选平台不一致。") }
        let size = PlaylistSearch.pageSize, failure = invalid(platform, "列表")
        switch platform {
        case .netease:
            let root = try await get(platform, "/api/playlist/list", [
                "cat": category?.title ?? "全部", "order": "hot", "offset": String(offset),
                "limit": String(size), "total": offset == 0 ? "true" : "false"
            ], using: session)
            let page = try PlaylistSearch.page(root["playlists"], total: PlaylistSearch.count(root["total"]), platform: platform,
                                              offset: offset, issue: failure, ended: (root["more"] as? Bool) == false)
            return Page(page, metadata: metadata(root["playlists"], platform: platform, idKey: "id"))
        case .qq:
            let id = category?.sourceID ?? "10000000"
            guard PublicPlaylistImport.isID(id) else { throw PlayerIssue("QQ 音乐歌单分类编号无效。") }
            let root = try await get(platform, "/splcloud/fcgi-bin/fcg_get_diss_by_tag.fcg", [
                "format": "json", "outCharset": "utf-8", "categoryId": id, "sortId": "5",
                "sin": String(offset), "ein": String(offset + size - 1)
            ], using: session)
            guard let data = root["data"] as? Object else { throw failure }
            let page = try PlaylistSearch.page(data["list"], total: PlaylistSearch.count(data["sum"]), platform: platform, offset: offset, issue: failure)
            return Page(page, metadata: metadata(data["list"], platform: platform, idKey: "dissid"))
        case .kugou:
            // 和安卓版一样用公开歌单搜索呈现酷狗热门内容，不把标签 ID 当歌单 ID。
            return Page(try await PlaylistSearch.search(category?.title ?? "热门", platform: .kugou, offset: offset, using: session))
        case .kuwo: return try await KuwoPublicDiscovery.playlists(category: category, offset: offset, using: session)
        case .qishui: throw unsupported(platform)
        }
    }

    private static func metadata(_ value: Any?, platform: MusicPlatform, idKey: String) -> [String: PublicCollectionMetadata] {
        var result: [String: PublicCollectionMetadata] = [:]
        for row in (value as? [Object] ?? []).prefix(PlaylistSearch.pageSize) {
            if let id = KuwoPublicDiscovery.identifier(row[idKey]), result["\(platform.rawValue)_\(id)"] == nil {
                var item = row
                // QQ 分类列表用 imgurl，网易云用 coverImgUrl。
                if item["pic"] == nil { item["pic"] = row["imgurl"] }
                result["\(platform.rawValue)_\(id)"] = .parse(item, platform: platform)
            }
        }
        return result
    }

    private static func get(_ platform: MusicPlatform, _ path: String, _ query: [String: String] = [:], using session: URLSession) async throws -> Object {
        var parts = URLComponents()
        parts.scheme = "https"; parts.path = path
        let referer: String
        switch platform {
        case .netease: parts.host = "music.163.com"; referer = "https://music.163.com/"
        case .qq: parts.host = "c.y.qq.com"; referer = "https://y.qq.com/"
        case .kugou: parts.host = "mobiles.kugou.com"; referer = "https://www.kugou.com/"
        case .kuwo, .qishui: throw unsupported(platform)
        }
        if !query.isEmpty {
            parts.queryItems = query.sorted(by: { $0.key < $1.key }).map { .init(name: $0.key, value: $0.value) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        let failure = invalid(platform, "数据")
        guard let url = parts.url else { throw failure }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await Web.read(request, using: session) { response in
            guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("无法读取\(platform.title)热门歌单（HTTP \(response.statusCode)）。") }
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object else { throw failure }
        switch platform {
        case .netease: guard PlaylistSearch.text(root["code"]) == "200" else { throw failure }
        case .qq: guard PlaylistSearch.text(root["code"]) == "0" else { throw failure }
        case .kugou:
            guard PlaylistSearch.text(root["status"]) == "1", root["errcode"] == nil || PlaylistSearch.text(root["errcode"]) == "0" else { throw failure }
        case .kuwo, .qishui: throw unsupported(platform)
        }
        return root
    }

    private static func display(_ value: Any?) -> String {
        MusicText.display(String((value as? String ?? "").prefix(80)))
    }

    private static func unsupported(_ platform: MusicPlatform) -> PlayerIssue { PlayerIssue("暂不支持\(platform.title)热门歌单。") }
    private static func invalid(_ platform: MusicPlatform, _ scope: String) -> PlayerIssue { PlayerIssue("\(platform.title)未返回有效的热门歌单\(scope)，请稍后重试。") }
}

enum PopularPlaylistFilterHistory {
    static let storageKey = "popular-playlists-filter-history"
    static let maxEntries = 12

    static func restore(from data: Data, platform: MusicPlatform) -> [PopularPlaylists.Category] {
        let all = decodeAll(from: data)
        return all[platform.rawValue] ?? []
    }

    static func record(_ category: PopularPlaylists.Category, in data: Data) -> Data {
        let sourceID = category.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = category.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceID.isEmpty, !title.isEmpty else { return data }
        var all = decodeAll(from: data)
        let sanitized = PopularPlaylists.Category(platform: category.platform, sourceID: sourceID, title: title)
        let existing = (all[category.platform.rawValue] ?? []).filter { $0.sourceID != sourceID }
        all[category.platform.rawValue] = Array(([sanitized] + existing).prefix(maxEntries))
        return (try? JSONEncoder().encode(all)) ?? data
    }

    static func clear(platform: MusicPlatform, in data: Data) -> Data {
        var all = decodeAll(from: data)
        all.removeValue(forKey: platform.rawValue)
        if all.isEmpty { return Data() }
        return (try? JSONEncoder().encode(all)) ?? Data()
    }

    private static func decodeAll(from data: Data) -> [String: [PopularPlaylists.Category]] {
        guard !data.isEmpty,
              let decoded = try? JSONDecoder().decode([String: [PopularPlaylists.Category]].self, from: data)
        else { return [:] }
        var result: [String: [PopularPlaylists.Category]] = [:]
        for (rawPlatform, items) in decoded {
            guard let platform = MusicPlatform(rawValue: rawPlatform) else { continue }
            var seen = Set<String>()
            var clean: [PopularPlaylists.Category] = []
            for item in items where item.platform == platform {
                let sourceID = item.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !sourceID.isEmpty, !title.isEmpty, seen.insert(sourceID).inserted else { continue }
                clean.append(.init(platform: platform, sourceID: sourceID, title: title))
                if clean.count >= maxEntries { break }
            }
            if !clean.isEmpty {
                result[rawPlatform] = clean
            }
        }
        return result
    }
}

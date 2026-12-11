import Foundation

struct PublicCollectionMetadata {
    var artwork: URL? = nil
    var description: String = ""
    // 名次对应原始服务端位置，过滤无效项和去重不会让后续名次前移。
    var ranks: [String: Int] = [:]

    static func parse(_ row: [String: Any], platform: MusicPlatform) -> Self {
        let cover = ["coverImgUrl", "logo", "pic", "img", "imgurl"].compactMap { row[$0] as? String }
            .compactMap { PublicCharts.artworkURL($0, platform: platform) }.first
        let detail = ["description", "desc", "intro", "info"].compactMap { row[$0] as? String }.first ?? ""
        return .init(artwork: cover, description: MusicText.display(String(detail.prefix(4096))))
    }
}

struct OnlineCollectionPage {
    static let size = 50
    static let maximumTracks = 5_000
    let title: String
    let tracks: [Track]
    let total: Int
    let nextOffset: Int?
    var metadata: PublicCollectionMetadata = .init()

    static func validate(_ offset: Int, pageSize: Int = size) throws {
        guard (0..<maximumTracks).contains(offset), offset.isMultiple(of: pageSize) else {
            throw PlayerIssue("歌单页码超出范围。")
        }
    }

    static func next(after offset: Int, rawCount: Int, total: Int, pageSize: Int = size) -> Int? {
        let next = offset + pageSize
        return rawCount > 0 && next < min(total, maximumTracks) ? next : nil
    }
}

enum PublicPlaylistImport {
    static let limit = 200
    private static let transport = Web.session(allowsRedirects: false, resourceTimeout: 12)

    enum Platform: String, CaseIterable, Identifiable, Hashable {
        case netease, qq, kuwo, kugou
        var id: Self { self }
        var title: String {
            switch self {
            case .netease: return MusicPlatform.netease.title
            case .qq: return MusicPlatform.qq.title
            case .kuwo: return MusicPlatform.kuwo.title
            case .kugou: return MusicPlatform.kugou.title
            }
        }
    }

    static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 32 && text.utf8.allSatisfy { (48...57).contains($0) } && text.contains { $0 != "0" }
    }

    static func load(_ item: PlaylistSearch.Item, using session: URLSession = Web.catalog) async throws -> PlaylistImportPreview {
        guard isID(item.sourceID) else { throw PlayerIssue("歌单 ID 无效。") }
        let session = session === Web.catalog ? transport : session
        switch item.platform {
        case .netease: return try await NeteasePlaylistImport.load(item.sourceID, using: session)
        case .qq: return try await QQPlaylistImport.load(id: item.sourceID, using: session)
        case .kuwo, .kugou: return try await KugouKuwoPlaylistImport.load(id: item.sourceID, platform: item.platform, using: session)
        case .qishui: throw PlayerIssue("汽水音乐暂不支持在线歌单。")
        }
    }

    static func browse(_ item: PlaylistSearch.Item, offset: Int, using session: URLSession = Web.catalog) async throws -> OnlineCollectionPage {
        guard isID(item.sourceID) else { throw PlayerIssue("歌单 ID 无效。") }
        let session = session === Web.catalog ? transport : session
        switch item.platform {
        case .netease: return try await NeteasePlaylistImport.browse(item.sourceID, offset: offset, using: session)
        case .qq: return try await QQPlaylistImport.browse(id: item.sourceID, offset: offset, using: session)
        case .kuwo, .kugou: return try await KugouKuwoPlaylistImport.browse(item, offset: offset, using: session)
        case .qishui: throw PlayerIssue("汽水音乐暂不支持在线歌单。")
        }
    }

    static func load(_ input: String, idPlatform: Platform, using session: URLSession = Web.catalog) async throws -> PlaylistImportPreview {
        let session = session === Web.catalog ? transport : session
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isID(text) {
            switch idPlatform {
            case .netease: return try await NeteasePlaylistImport.load(text, using: session)
            case .qq: return try await QQPlaylistImport.load(id: text, using: session)
            case .kuwo: return try await KugouKuwoPlaylistImport.load(id: text, platform: .kuwo, using: session)
            case .kugou: return try await KugouKuwoPlaylistImport.load(id: text, platform: .kugou, using: session)
            }
        }
        if NeteasePlaylistImport.playlistID(text) != nil { return try await NeteasePlaylistImport.load(text, using: session) }
        if let id = QQPlaylistImport.playlistID(text) { return try await QQPlaylistImport.load(id: id, using: session) }
        for platform in [MusicPlatform.kuwo, .kugou] {
            if let id = KugouKuwoPlaylistImport.playlistID(text, platform: platform) {
                return try await KugouKuwoPlaylistImport.load(id: id, platform: platform, using: session)
            }
        }
        throw PlayerIssue("请粘贴受支持的公开歌单完整链接，或选择平台后输入歌单 ID。")
    }
}

enum NeteasePlaylistImport {
    private static let limit = PublicPlaylistImport.limit

    private struct Detail {
        let title: String
        let total: Int
        let orderedIDs: [String?]
        let embedded: [Track]
        let metadata: PublicCollectionMetadata
    }

    private static func isID(_ text: String) -> Bool {
        PublicPlaylistImport.isID(text)
    }

    static func playlistID(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isID(text) { return text }
        guard text.utf8.count <= 2048, let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(), ["music.163.com", "y.music.163.com"].contains(host),
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let route: URLComponents
        if let fragment = parts.percentEncodedFragment, fragment.hasPrefix("/"), parts.path.isEmpty || parts.path == "/" {
            guard let parsed = URLComponents(string: fragment) else { return nil }
            route = parsed
        } else { route = parts }
        var segments = route.path.split(separator: "/")
        if segments.first == "m" { segments.removeFirst() }
        if segments.first == "playlist", segments.count == 2, let last = segments.last, isID(String(last)) { return String(last) }
        guard segments == ["playlist"], let ids = route.queryItems?.filter({ $0.name == "id" }),
              ids.count == 1, let id = ids.first?.value, isID(id) else { return nil }
        return id
    }

    static func load(_ address: String, using session: URLSession = Web.catalog) async throws -> PlaylistImportPreview {
        guard let id = playlistID(address) else { throw PlayerIssue("请粘贴网易云公开歌单链接或输入歌单 ID。") }
        let detail = try await fetchDetail(id, using: session)
        let tracks = try await complete(detail.embedded, ids: detail.orderedIDs.prefix(limit).compactMap { $0 }, using: session)
        guard !tracks.isEmpty else { throw PlayerIssue("这个歌单没有可导入的歌曲。") }
        return .init(title: detail.title, tracks: tracks, total: detail.total)
    }

    static func browse(_ id: String, offset: Int, using session: URLSession, includeRanks: Bool = false) async throws -> OnlineCollectionPage {
        try OnlineCollectionPage.validate(offset)
        guard isID(id) else { throw PlayerIssue("网易云歌单 ID 无效。") }
        let detail = try await fetchDetail(id, using: session)
        let raw = detail.orderedIDs.dropFirst(offset).prefix(OnlineCollectionPage.size)
        let tracks = try await complete(detail.embedded, ids: raw.compactMap { $0 }, using: session)
        var metadata = detail.metadata
        if includeRanks {
            let songIDs = Dictionary(tracks.map { ($0.sourceId, $0.id) }, uniquingKeysWith: { first, _ in first })
            for (index, id) in raw.enumerated() {
                if let id, let trackID = songIDs[id], metadata.ranks[trackID] == nil { metadata.ranks[trackID] = offset + index + 1 }
            }
        }
        return .init(title: detail.title, tracks: tracks, total: detail.total,
                     nextOffset: OnlineCollectionPage.next(after: offset, rawCount: raw.count, total: detail.orderedIDs.count), metadata: metadata)
    }

    private static func fetchDetail(_ id: String, using session: URLSession) async throws -> Detail {
        let detail = try await read("/api/v6/playlist/detail", query: ["id": id, "n": "50"], using: session)
        guard let playlist = detail["playlist"] as? NeteaseCatalog.Object else { throw PlayerIssue("找不到此公开歌单。") }
        let title = (playlist["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = (playlist["tracks"] as? [NeteaseCatalog.Object] ?? []).prefix(limit)
        let embedded = rows.compactMap { NeteaseCatalog.track(from: $0) }.filter { isID($0.sourceId) }
        let trackIDs = playlist["trackIds"] as? [Any] ?? []
        let orderedIDs = trackIDs.isEmpty ? embedded.map { Optional($0.sourceId) }
            : trackIDs.prefix(OnlineCollectionPage.maximumTracks).map { row in
                NeteaseCatalog.identifier((row as? NeteaseCatalog.Object)?["id"]).flatMap { isID($0) ? $0 : nil }
            }
        return Detail(title: title.isEmpty ? "网易云歌单 \(id)" : title,
                      total: max(playlist["trackCount"] as? Int ?? 0, max(trackIDs.count, rows.count)),
                      orderedIDs: orderedIDs, embedded: embedded, metadata: .parse(playlist, platform: .netease))
    }

    private static func complete(_ embedded: [Track], ids: [String], using session: URLSession) async throws -> [Track] {
        var byID = Dictionary(embedded.map { ($0.sourceId, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let order = ids.filter { seen.insert($0).inserted }
        let missing = order.filter { byID[$0] == nil }
        for start in stride(from: 0, to: missing.count, by: 50) {
            try Task.checkCancellation()
            let batch = missing[start..<min(start + 50, missing.count)]
            let encodedIDs = batch.map { "\"\($0)\"" }.joined(separator: ",")
            let result = try await read("/api/song/detail/", query: ["ids": "[\(encodedIDs)]"], using: session)
            let rows = (result["songs"] as? [NeteaseCatalog.Object] ?? []).prefix(50)
            for row in rows {
                if let track = NeteaseCatalog.track(from: row), batch.contains(track.sourceId) { byID[track.sourceId] = track }
            }
        }
        try Task.checkCancellation()
        return order.compactMap { byID[$0] }
    }

    private static func read(_ path: String, query: [String: String], using session: URLSession) async throws -> NeteaseCatalog.Object {
        var parts = URLComponents()
        // 网络请求只使用固定的目录地址，不访问粘贴文本里的 URL。
        parts.scheme = "https"; parts.host = "music.163.com"; parts.path = path
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url else { throw PlayerIssue("歌单请求无效。") }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await Web.read(request, using: session) { response in
            guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("无法读取公开歌单（HTTP \(response.statusCode)）。") }
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? NeteaseCatalog.Object, root["code"] as? Int == 200 else {
            throw PlayerIssue("网易云暂未返回公开歌单，请稍后重试。")
        }
        return root
    }
}

enum QQPlaylistImport {
    private static let browseSize = 30
    private static let playlistTransport = Web.session(allowsRedirects: false, resourceTimeout: 12)

    static func playlistID(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 2048, let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = parts.host?.lowercased(), ["y.qq.com", "i.y.qq.com", "i2.y.qq.com"].contains(host),
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)
        if host == "y.qq.com", let last = path.last {
            let route = Array(path.dropLast())
            let playlistRoutes = [["playlist"], ["n", "ryqq", "playlist"], ["n", "ryqq_v2", "playlist"]]
            if playlistRoutes.contains(route), PublicPlaylistImport.isID(last) {
                return last
            }
        }
        let legacyPaths = ["/n2/m/share/details/taoge.html", "/n/m/detail/taoge/index.html"]
        guard parts.path == "/n3/other/pages/details/playlist.html" || (host != "i2.y.qq.com" && legacyPaths.contains(parts.path)) else { return nil }
        let ids = parts.queryItems?.filter { ["id", "disstid"].contains($0.name) } ?? []
        guard ids.count == 1, let id = ids.first?.value, PublicPlaylistImport.isID(id) else { return nil }
        return id
    }

    static func load(id: String, using session: URLSession) async throws -> PlaylistImportPreview {
        guard PublicPlaylistImport.isID(id) else { throw PlayerIssue("QQ 音乐歌单 ID 无效。") }
        let id = String(id.drop(while: { $0 == "0" }))
        let transport = session === Web.catalog ? playlistTransport : session
        let limit = PublicPlaylistImport.limit
        do {
            let legacy = try decode(await fetch(id: id, offset: 0, size: limit, using: transport), id: id, size: limit, offset: 0)
            if !legacy.tracks.isEmpty, legacy.rawCount >= min(legacy.total ?? legacy.rawCount, limit) {
                return .init(title: legacy.title, tracks: legacy.tracks, total: max(legacy.rawCount, legacy.total ?? 0))
            }
        } catch is PlayerIssue {
            // 旧接口可能对公开歌单仅返回隐私检查错误，改用公开目录接口读取。
            try Task.checkCancellation()
        }

        var title = "QQ 音乐歌单 \(id)", tracks: [Track] = [], seen = Set<String>(), offset = 0
        while offset < limit {
            try Task.checkCancellation()
            let size = limit - offset
            let page = try await fetchMusicu(id: id, offset: offset, size: size, using: transport)
            guard let total = page.total, let more = page.more else { throw invalidResponse }
            let next = offset + min(page.rawCount, size)
            if offset == 0 { title = page.title }
            tracks.append(contentsOf: page.tracks.filter { seen.insert($0.id).inserted })
            if next >= min(total, limit) {
                guard next <= total, (next < total) == more else { throw invalidResponse }
                guard !tracks.isEmpty else { throw PlayerIssue("这个歌单没有可导入的歌曲。") }
                return .init(title: title, tracks: tracks, total: total)
            }
            // 上游返回的原始条数才是游标；无效或重复曲目不改变下一次请求的位置。
            guard next > offset, more else { throw PlayerIssue("QQ 音乐歌单返回的曲目不完整，请稍后重试。") }
            offset = next
        }
        throw invalidResponse
    }

    static func browse(id: String, offset: Int, using session: URLSession) async throws -> OnlineCollectionPage {
        try OnlineCollectionPage.validate(offset, pageSize: browseSize)
        guard PublicPlaylistImport.isID(id) else { throw PlayerIssue("QQ 音乐歌单 ID 无效。") }
        let id = String(id.drop(while: { $0 == "0" }))
        let size = min(browseSize, OnlineCollectionPage.maximumTracks - offset)
        let transport = session === Web.catalog ? playlistTransport : session
        let page: (title: String, tracks: [Track], total: Int?, rawCount: Int, metadata: PublicCollectionMetadata)
        do {
            page = try decode(await fetch(id: id, offset: offset, size: size, using: transport), id: id, size: size, offset: offset)
        } catch is PlayerIssue {
            try Task.checkCancellation()
            // 旧接口可能对公开歌单只返回空的 cdlist。回退仍使用同一公开 ID 和页码。
            let fallback = try await fetchMusicu(id: id, offset: offset, size: size, using: transport)
            page = (fallback.title, fallback.tracks, fallback.total, fallback.rawCount, fallback.metadata)
        }
        let total = max(page.total ?? 0, offset + min(page.rawCount, size))
        if page.rawCount == 0, offset < total { throw PlayerIssue("QQ 音乐歌单本页未返回曲目。") }
        return .init(title: page.title, tracks: page.tracks, total: total, nextOffset: OnlineCollectionPage.next(
            after: offset, rawCount: page.rawCount, total: page.total ?? (page.rawCount >= size ? OnlineCollectionPage.maximumTracks : total),
            pageSize: browseSize), metadata: page.metadata)
    }

    private static var invalidResponse: PlayerIssue { PlayerIssue("QQ 音乐歌单接口响应异常，请稍后重试。") }

    private static func fetchMusicu(id: String, offset: Int, size: Int, using session: URLSession) async throws
        -> (title: String, tracks: [Track], total: Int?, rawCount: Int, more: Bool?, metadata: PublicCollectionMetadata) {
        let request = try musicuRequest(id: id, offset: offset, size: size)
        let (data, _) = try await Web.read(request, using: session) { response in
            guard response.statusCode == 200 else { throw invalidResponse }
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], root["code"] as? Int == 0,
              let envelope = root["req_0"] as? [String: Any], envelope["code"] as? Int == 0,
              let payload = envelope["data"] as? [String: Any] else { throw invalidResponse }
        if payload["code"] as? Int == -100006 || payload["subcode"] as? Int == 4000 {
            throw PlayerIssue("QQ 音乐歌单不可读取，请确认歌单存在且已公开。")
        }
        guard payload["code"] as? Int == 0, payload["subcode"] == nil || payload["subcode"] as? Int == 0,
              let info = payload["dirinfo"] as? [String: Any], NeteaseCatalog.identifier(info["id"]) == id,
              let rows = payload["songlist"] as? [Any] else { throw invalidResponse }
        let page = parseRows(rows, title: info["title"] ?? info["dissname"], total: payload["total_song_num"] ?? info["songnum"], id: id, size: size)
        let more = NeteaseCatalog.identifier(payload["hasmore"]).flatMap { value -> Bool? in
            switch value {
            case "0": return false
            case "1": return true
            default: return nil
            }
        }
        return (page.title, page.tracks, page.total, page.rawCount, more, .parse(info, platform: .qq))
    }

    static func musicuRequest(id: String, offset: Int, size: Int) throws -> URLRequest {
        guard PublicPlaylistImport.isID(id), let number = Int64(id),
              (0..<OnlineCollectionPage.maximumTracks).contains(offset),
              (1...PublicPlaylistImport.limit).contains(size) else {
            throw PlayerIssue("QQ 音乐歌单请求无效。")
        }
        let param: [String: Any] = ["disstid": number, "userinfo": 1, "tag": 1, "orderlist": 1,
                                    "song_begin": offset, "song_num": size, "onlysonglist": 0, "enc_host_uin": ""]
        let rpc: [String: Any] = ["module": "music.srfDissInfo.aiDissInfo", "method": "uniform_get_Dissinfo", "param": param]
        var request = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        var body: [String: Any] = ["req_0": rpc]
        // 大页使用公开网页目录的参数；默认客户端可能只返回 30 首。
        if size > browseSize {
            let client: [String: Any] = ["ct": 24, "cv": 0, "uin": "0", "format": "json", "platform": "yqq.json"]
            body["comm"] = client
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func fetch(id: String, offset: Int, size: Int, using session: URLSession) async throws -> Data {
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = "c.y.qq.com"; parts.path = "/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg"
        parts.queryItems = [("disstid", id), ("type", "1"), ("json", "1"), ("utf8", "1"), ("onlysong", "0"),
                            ("format", "json"), ("g_tk", "5381"), ("loginUin", "0"), ("hostUin", "0"),
                            ("inCharset", "utf8"), ("outCharset", "utf-8"), ("notice", "0"), ("platform", "yqq"), ("needNewCode", "0"),
                            ("song_begin", String(offset)), ("song_num", String(size))]
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = parts.url else { throw PlayerIssue("QQ 音乐歌单请求无效。") }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await Web.read(request, using: session) { response in
            guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("无法读取 QQ 音乐歌单（HTTP \(response.statusCode)）。") }
        }
        return data
    }

    static func parse(_ data: Data, id: String) throws -> PlaylistImportPreview {
        let page = try decode(data, id: id, size: PublicPlaylistImport.limit, offset: 0)
        guard !page.tracks.isEmpty else { throw PlayerIssue("这个歌单没有可导入的歌曲。") }
        return .init(title: page.title, tracks: page.tracks, total: max(page.rawCount, page.total ?? 0))
    }

    private static func decode(_ data: Data, id: String, size: Int, offset: Int) throws -> (title: String, tracks: [Track], total: Int?, rawCount: Int, metadata: PublicCollectionMetadata) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], root["code"] as? Int == 0,
              root["subcode"] == nil || root["subcode"] as? Int == 0,
              let playlists = root["cdlist"] as? [[String: Any]],
              let playlist = playlists.first(where: { NeteaseCatalog.identifier($0["disstid"]) == id }),
              (playlist["song_begin"] ?? root["song_begin"]).map({ NeteaseCatalog.identifier($0).flatMap { Int($0) } == offset }) ?? true,
              let rows = playlist["songlist"] as? [Any] else {
            throw PlayerIssue("找不到此 QQ 音乐公开歌单，或歌单暂不可用。")
        }
        let totals = [playlist["total_song_num"], playlist["songnum"]].compactMap { NeteaseCatalog.identifier($0).flatMap { Int($0) } }.filter { $0 >= 0 }
        let page = parseRows(rows, title: playlist["dissname"], total: totals.max(), id: id, size: size)
        return (page.title, page.tracks, page.total, page.rawCount, .parse(playlist, platform: .qq))
    }

    private static func parseRows(_ rows: [Any], title: Any?, total: Any?, id: String, size: Int)
        -> (title: String, tracks: [Track], total: Int?, rawCount: Int) {
        let name = MusicText.display(title as? String ?? "")
        let count = NeteaseCatalog.identifier(total).flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil }
        var seen = Set<String>()
        let tracks = rows.prefix(size).compactMap { ($0 as? [String: Any]).flatMap(QQCatalog.track(from:)) }
            .filter { seen.insert($0.id).inserted }
        return (name.isEmpty ? "QQ 音乐歌单 \(id)" : name, tracks, count, rows.count)
    }
}

enum KugouKuwoPlaylistImport {
    private typealias Object = [String: Any]
    private static let pageSize = OnlineCollectionPage.size
    private struct Page {
        let title: String?
        let total: Int
        let rows: [Any]
        var metadata: PublicCollectionMetadata = .init()
    }

    static func playlistID(_ text: String, platform: MusicPlatform) -> String? {
        guard text.utf8.count <= 2048, let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let routes: [[String]], queryKeys: [String]
        let path = parts.path.split(separator: "/").map(String.init)
        switch platform {
        case .kuwo:
            guard ["www.kuwo.cn", "m.kuwo.cn", "kuwo.cn"].contains(host) else { return nil }
            routes = [["playlist"], ["playlist_detail"], ["play_detail"]]; queryKeys = ["pid", "playlistId", "id"]
        case .kugou:
            guard ["www.kugou.com", "m.kugou.com", "kugou.com"].contains(host) else { return nil }
            routes = [["yy", "special", "single"], ["special", "single"], ["plist", "list"], ["playlist"]]; queryKeys = ["specialid", "id"]
        default: return nil
        }
        if let last = path.last, routes.contains(Array(path.dropLast())) {
            let id = platform == .kugou && last.hasSuffix(".html") ? String(last.dropLast(5)) : last
            return PublicPlaylistImport.isID(id) ? id : nil
        }
        guard routes.contains(path) else { return nil }
        let ids = parts.queryItems?.filter { queryKeys.contains($0.name) } ?? []
        guard ids.count == 1, let id = ids[0].value, PublicPlaylistImport.isID(id) else { return nil }
        return id
    }

    static func load(id: String, platform: MusicPlatform, using session: URLSession) async throws -> PlaylistImportPreview {
        guard (platform == .kuwo || platform == .kugou), PublicPlaylistImport.isID(id) else { throw PlayerIssue("歌单 ID 无效。") }
        let id = String(id.drop(while: { $0 == "0" }))
        let titleFallback = "\(platform.title)歌单 \(id)"
        var title = titleFallback, total = 0, tracks: [Track] = [], seen = Set<String>()
        for page in 0..<(PublicPlaylistImport.limit / pageSize) {
            try Task.checkCancellation()
            let result = try await fetchPage(id: id, platform: platform, page: page, using: session)
            if page == 0, let name = result.title { title = MusicText.display(name) }
            total = max(total, result.total)
            for row in result.rows.prefix(pageSize) {
                if let row = row as? Object, let track = KugouKuwoCatalog.track(row, platform: platform), seen.insert(track.id).inserted {
                    tracks.append(track)
                }
            }
            // 依服务端页号翻页，不使用过滤或去重后的曲目数推算。
            if result.rows.isEmpty || (page + 1) * pageSize >= total { break }
        }
        guard !tracks.isEmpty else { throw PlayerIssue("这个歌单没有可导入的歌曲。") }
        if platform == .kugou,
           let root = try? await read("/api/v3/special/info", platform: platform, query: ["specialid": id], using: session),
           KugouKuwoCatalog.text(root, "status") == "1", let data = root["data"] as? Object,
           KugouKuwoCatalog.text(data, "specialid") == id, let name = KugouKuwoCatalog.text(data, "specialname") {
            title = MusicText.display(name)
        }
        try Task.checkCancellation()
        return .init(title: title.isEmpty ? titleFallback : title, tracks: tracks, total: max(total, tracks.count))
    }

    static func browse(_ item: PlaylistSearch.Item, offset: Int, using session: URLSession) async throws -> OnlineCollectionPage {
        try OnlineCollectionPage.validate(offset)
        guard (item.platform == .kuwo || item.platform == .kugou), PublicPlaylistImport.isID(item.sourceID) else { throw PlayerIssue("歌单 ID 无效。") }
        let id = String(item.sourceID.drop(while: { $0 == "0" }))
        var page = try await fetchPage(id: id, platform: item.platform, page: offset / pageSize, using: session)
        if item.platform == .kugou, offset == 0 {
            do {
                let root = try await read("/api/v3/special/info", platform: .kugou, query: ["specialid": id], using: session)
                if KugouKuwoCatalog.text(root, "status") == "1", let info = root["data"] as? Object,
                   KugouKuwoCatalog.text(info, "specialid") == id { page.metadata = .parse(info, platform: .kugou) }
            } catch {
                // 资料缺失不阻断曲目；取消仍阻止提交本页。
                try Task.checkCancellation()
            }
        }
        if page.rows.isEmpty, offset < page.total { throw PlayerIssue("\(item.platform.title)歌单本页未返回曲目。") }
        var seen = Set<String>()
        let tracks = page.rows.prefix(pageSize).compactMap { row in
            (row as? Object).flatMap { KugouKuwoCatalog.track($0, platform: item.platform) }
        }.filter { seen.insert($0.id).inserted }
        let title = MusicText.display(page.title ?? "")
        return .init(title: title.isEmpty ? item.title : title, tracks: tracks, total: page.total,
                     nextOffset: OnlineCollectionPage.next(after: offset, rawCount: page.rows.count, total: page.total), metadata: page.metadata)
    }

    private static func fetchPage(id: String, platform: MusicPlatform, page: Int, using session: URLSession) async throws -> Page {
        let issue = PlayerIssue("\(platform.title)未返回有效的公开歌单。")
        if platform == .kuwo {
            let root = try await read("/pl.svc", platform: platform, query: ["op": "getlistinfo", "pid": id,
                "pn": String(page), "rn": String(pageSize), "encode": "utf8", "keyset": "pl2012", "vipver": "1", "newver": "1"], using: session)
            guard root["result"] as? String == "ok", KugouKuwoCatalog.text(root, "id") == id,
                  KugouKuwoCatalog.text(root, "pn").map({ Int($0) == page }) ?? true,
                  let rows = root["musiclist"] as? [Any], let total = count(root) else { throw issue }
            return Page(title: KugouKuwoCatalog.text(root, "title"), total: total, rows: rows, metadata: .parse(root, platform: .kuwo))
        }
        let root = try await read("/api/v3/special/song", platform: platform, query: ["specialid": id,
            "page": String(page + 1), "pagesize": String(pageSize), "format": "json"], using: session)
        guard KugouKuwoCatalog.text(root, "status") == "1", let data = root["data"] as? Object,
              let rows = data["info"] as? [Any], let total = count(data) else { throw issue }
        return Page(title: nil, total: total, rows: rows)
    }

    private static func count(_ object: Object) -> Int? {
        guard let count = KugouKuwoCatalog.text(object, "total").flatMap({ Int($0) }), count >= 0 else { return nil }
        return count
    }

    private static func read(_ path: String, platform: MusicPlatform, query: [String: String], using session: URLSession) async throws -> Object {
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = platform == .kuwo ? "nplserver.kuwo.cn" : "mobiles.kugou.com"; parts.path = path
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url else { throw PlayerIssue("歌单请求无效。") }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(platform == .kuwo ? "https://www.kuwo.cn/" : "https://www.kugou.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await Web.read(request, using: session) { response in
            guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("无法读取\(platform.title)歌单（HTTP \(response.statusCode)）。") }
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object else {
            throw PlayerIssue("\(platform.title)返回的歌单数据无效。")
        }
        return root
    }
}

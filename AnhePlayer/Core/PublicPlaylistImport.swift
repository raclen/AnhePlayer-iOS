import Foundation

enum PublicPlaylistImport {
    static let limit = 200

    struct Preview {
        let title: String
        let tracks: [Track]
        let total: Int
    }

    enum Platform: String, CaseIterable, Identifiable, Hashable {
        case netease, qq
        var id: Self { self }
        var title: String { self == .netease ? "网易云" : "QQ 音乐" }
    }

    static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 32 && text.utf8.allSatisfy { (48...57).contains($0) } && text.contains { $0 != "0" }
    }

    static func load(_ input: String, idPlatform: Platform, using session: URLSession = Web.catalog) async throws -> Preview {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isID(text) {
            switch idPlatform {
            case .netease: return try await NeteasePlaylistImport.load(text, using: session)
            case .qq: return try await QQPlaylistImport.load(id: text, using: session)
            }
        }
        if NeteasePlaylistImport.playlistID(text) != nil { return try await NeteasePlaylistImport.load(text, using: session) }
        if let id = QQPlaylistImport.playlistID(text) { return try await QQPlaylistImport.load(id: id, using: session) }
        throw PlayerIssue("请粘贴网易云或 QQ 音乐公开歌单的完整链接，或选择平台后输入歌单 ID。")
    }
}

enum NeteasePlaylistImport {
    private static let limit = PublicPlaylistImport.limit

    private struct Detail {
        let title: String
        let total: Int
        let orderedIDs: [String]
        let embedded: [Track]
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

    static func load(_ address: String, using session: URLSession = Web.catalog) async throws -> PublicPlaylistImport.Preview {
        guard let id = playlistID(address) else { throw PlayerIssue("请粘贴网易云公开歌单链接或输入歌单 ID。") }
        let detail = try await read("/api/v6/playlist/detail", query: ["id": id, "n": "50"], using: session)
        guard let playlist = detail["playlist"] as? NeteaseCatalog.Object else { throw PlayerIssue("找不到此公开歌单。") }
        let title = (playlist["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = (playlist["tracks"] as? [NeteaseCatalog.Object] ?? []).prefix(limit)
        let embedded = rows.compactMap { NeteaseCatalog.track(from: $0) }.filter { isID($0.sourceId) }
        let trackIDs = playlist["trackIds"] as? [NeteaseCatalog.Object] ?? []
        var seen = Set<String>()
        let orderedIDs = trackIDs.prefix(limit).compactMap { NeteaseCatalog.identifier($0["id"]) }
            .filter { isID($0) && seen.insert($0).inserted }
        let parsed = Detail(title: title.isEmpty ? "网易云歌单 \(id)" : title,
                            total: max(playlist["trackCount"] as? Int ?? 0, max(trackIDs.count, rows.count)),
                            orderedIDs: orderedIDs, embedded: embedded)
        return try await complete(parsed, using: session)
    }

    private static func complete(_ detail: Detail, using session: URLSession) async throws -> PublicPlaylistImport.Preview {
        var byID = Dictionary(detail.embedded.map { ($0.sourceId, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let order = detail.orderedIDs.isEmpty ? detail.embedded.map(\.sourceId).filter { seen.insert($0).inserted } : detail.orderedIDs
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
        let tracks = order.compactMap { byID[$0] }
        guard !tracks.isEmpty else { throw PlayerIssue("这个歌单没有可导入的歌曲。") }
        return .init(title: detail.title, tracks: tracks, total: detail.total)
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
    static func playlistID(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 2048, let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = parts.host?.lowercased(), ["y.qq.com", "i.y.qq.com"].contains(host),
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let path = parts.path.split(separator: "/")
        if host == "y.qq.com", let last = path.last {
            let route = Array(path.dropLast())
            if (route == ["playlist"] || route == ["n", "ryqq", "playlist"]), PublicPlaylistImport.isID(String(last)) {
                return String(last)
            }
        }
        guard parts.path == "/n2/m/share/details/taoge.html" || parts.path == "/n/m/detail/taoge/index.html" else { return nil }
        let ids = parts.queryItems?.filter { ["id", "disstid"].contains($0.name) } ?? []
        guard ids.count == 1, let id = ids.first?.value, PublicPlaylistImport.isID(id) else { return nil }
        return id
    }

    static func load(id: String, using session: URLSession) async throws -> PublicPlaylistImport.Preview {
        guard PublicPlaylistImport.isID(id) else { throw PlayerIssue("QQ 音乐歌单 ID 无效。") }
        let canonicalID = String(id.drop(while: { $0 == "0" }))
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = "c.y.qq.com"; parts.path = "/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg"
        parts.queryItems = [("disstid", canonicalID), ("type", "1"), ("json", "1"), ("utf8", "1"), ("onlysong", "0"),
                            ("format", "json"), ("g_tk", "5381"), ("loginUin", "0"), ("hostUin", "0"),
                            ("inCharset", "utf8"), ("outCharset", "utf-8"), ("notice", "0"), ("platform", "yqq"), ("needNewCode", "0")]
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = parts.url else { throw PlayerIssue("QQ 音乐歌单请求无效。") }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await Web.read(request, using: session) { response in
            guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("无法读取 QQ 音乐歌单（HTTP \(response.statusCode)）。") }
        }
        return try parse(data, id: canonicalID)
    }

    static func parse(_ data: Data, id: String) throws -> PublicPlaylistImport.Preview {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], root["code"] as? Int == 0,
              let playlists = root["cdlist"] as? [[String: Any]],
              let playlist = playlists.first(where: { NeteaseCatalog.identifier($0["disstid"]) == id }),
              let rows = playlist["songlist"] as? [Any] else {
            throw PlayerIssue("找不到此 QQ 音乐公开歌单，或歌单暂不可用。")
        }
        let name = MusicText.display(playlist["dissname"] as? String ?? "")
        var seen = Set<String>()
        let tracks = rows.prefix(PublicPlaylistImport.limit).compactMap { ($0 as? [String: Any]).flatMap(QQCatalog.track(from:)) }
            .filter { seen.insert($0.id).inserted }
        guard !tracks.isEmpty else { throw PlayerIssue("这个歌单没有可导入的歌曲。") }
        let totals = [playlist["total_song_num"], playlist["songnum"]].compactMap { NeteaseCatalog.identifier($0).flatMap { Int($0) } }
        return .init(title: name.isEmpty ? "QQ 音乐歌单 \(id)" : name, tracks: tracks, total: max(rows.count, totals.max() ?? 0))
    }
}

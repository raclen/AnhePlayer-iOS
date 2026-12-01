import Foundation

enum NeteasePlaylistImport {
    static let limit = 200

    struct Preview {
        let title: String
        let tracks: [Track]
        let total: Int
    }

    private struct Detail {
        let title: String
        let total: Int
        let orderedIDs: [String]
        let embedded: [Track]
    }

    private static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 32 && text.utf8.allSatisfy { (48...57).contains($0) } && text.contains { $0 != "0" }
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

    static func load(_ address: String, using session: URLSession = Web.catalog) async throws -> Preview {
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

    private static func complete(_ detail: Detail, using session: URLSession) async throws -> Preview {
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
        return Preview(title: detail.title, tracks: tracks, total: detail.total)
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

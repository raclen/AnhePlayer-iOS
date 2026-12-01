import Foundation

enum KugouKuwoLyrics {
    typealias Object = [String: Any]

    static func load(for track: Track, using session: URLSession = Web.catalog) async throws -> SongLyrics? {
        switch MusicPlatform(rawValue: track.source) {
        case .kuwo:
            guard (1...32).contains(track.sourceId.utf8.count),
                  track.sourceId.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            let root = try await read(host: "www.kuwo.cn", path: "/newh5/singles/songinfoandlrc",
                                      query: [("musicId", track.sourceId)], referer: "https://www.kuwo.cn/", using: session)
            return try parseKuwo(root)
        case .kugou:
            guard KugouKuwoCatalog.isHash(track.sourceId) else { return nil }
            let referer = "https://www.kugou.com/"
            let common = [("ver", "1"), ("client", "pc")]
            let keyword = [track.artist, track.title].filter { !$0.isEmpty }.joined(separator: " - ")
            var query = common + [("man", "yes"), ("keyword", String(keyword.prefix(240))), ("hash", track.sourceId)]
            if track.seconds > 0 && track.seconds <= 86_400 { query.append(("duration", String(track.seconds * 1000))) }
            let search = try await read(host: "lyrics.kugou.com", path: "/search", query: query, referer: referer, using: session)
            guard let candidate = try candidate(in: search, for: track) else { return nil }
            try Task.checkCancellation()
            let root = try await read(host: "lyrics.kugou.com", path: "/download",
                                      query: common + [("id", candidate.id), ("accesskey", candidate.key), ("fmt", "lrc"), ("charset", "utf8")],
                                      referer: referer, using: session)
            return try parseKugou(root)
        default: return nil
        }
    }

    private static func parseKuwo(_ root: Object) throws -> SongLyrics? {
        guard KugouKuwoCatalog.text(root, "status") == "200" else { throw PlayerIssue("酷我暂未返回歌曲歌词。") }
        guard let data = root["data"] as? Object, let rows = data["lrclist"] as? [Any] else { return nil }
        var lines: [SongLyrics.Line] = []
        for row in rows.prefix(5_000) {
            guard let item = row as? Object, let value = KugouKuwoCatalog.text(item, "time"), let time = Double(value),
                  time.isFinite, (0...86_400).contains(time), let rawText = item["lineLyric"] as? String else { continue }
            let text = MusicText.display(String(rawText.prefix(2_000)))
            if !text.isEmpty { lines.append(.init(seconds: time, text: text)) }
        }
        guard !lines.isEmpty else { return nil }
        return .timed(lines.enumerated().sorted {
            $0.element.seconds == $1.element.seconds ? $0.offset < $1.offset : $0.element.seconds < $1.element.seconds
        }.map(\.element))
    }

    private struct Candidate {
        let id: String
        let key: String
        let rank: Int
        let distance: Double
    }

    private static func matchKey(_ value: String) -> String {
        let text = MusicText.display(String(value.prefix(240)))
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    private static func candidate(in root: Object, for track: Track) throws -> Candidate? {
        let status = KugouKuwoCatalog.text(root, "status")
        let error = KugouKuwoCatalog.text(root, "errcode")
        let explicitError = KugouKuwoCatalog.text(root, "error_code", "errorcode", "errno")
        if [status, error, explicitError].contains("404") { return nil }
        guard status == "200" || status == "1", error == nil || error == "0" || error == "200",
              explicitError == nil || explicitError == "0" else { throw PlayerIssue("酷狗暂未返回歌曲歌词。") }
        let rows = (root["candidates"] ?? (root["data"] as? Object)?["candidates"]) as? [Any] ?? []
        let title = matchKey(track.title), singer = matchKey(track.artist)
        let expectedSeconds = track.seconds > 0 && track.seconds <= 86_400 ? Double(track.seconds) : nil
        var best: Candidate?
        for row in rows.prefix(100) {
            guard let entry = row as? Object, let id = KugouKuwoCatalog.text(entry, "id"),
                  (1...32).contains(id.utf8.count), id.utf8.allSatisfy({ (48...57).contains($0) }),
                  let key = KugouKuwoCatalog.text(entry, "accesskey"), KugouKuwoCatalog.isHash(key) else { continue }
            let sameHash = KugouKuwoCatalog.text(entry, "hash")?.lowercased() == track.sourceId.lowercased()
            let sameTitle = !title.isEmpty && KugouKuwoCatalog.text(entry, "song", "songname").map(matchKey) == title
            let sameSinger = !singer.isEmpty && KugouKuwoCatalog.text(entry, "singer", "singername").map(matchKey) == singer
            guard sameHash || sameTitle && (sameSinger || singer.isEmpty) else { continue }
            let duration = KugouKuwoCatalog.text(entry, "duration").flatMap { Double($0) }
                .flatMap { $0.isFinite && $0 > 0 ? $0 / 1000 : nil }
            let distance: Double
            if let expectedSeconds, let duration {
                distance = abs(expectedSeconds - duration)
                if !sameHash && distance > max(8, expectedSeconds * 0.05) { continue }
            } else {
                if !sameHash && !sameSinger { continue }
                distance = .infinity
            }
            let candidate = Candidate(id: id, key: key, rank: sameHash ? 0 : (sameSinger ? 1 : 2), distance: distance)
            if let previous = best, (candidate.rank, candidate.distance) >= (previous.rank, previous.distance) { continue }
            best = candidate
        }
        return best
    }

    private static func parseKugou(_ root: Object) throws -> SongLyrics? {
        let status = KugouKuwoCatalog.text(root, "status")
        let error = KugouKuwoCatalog.text(root, "errcode", "error_code", "errorcode", "errno")
        if status == "404" || error == "404" { return nil }
        guard status == "200" || status == "1", error == nil || error == "0" || error == "200" else {
            throw PlayerIssue("无法下载酷狗歌词。")
        }
        guard let value = KugouKuwoCatalog.text(root, "content") ?? (root["data"] as? Object).flatMap({ KugouKuwoCatalog.text($0, "content") }) else { return nil }
        guard value.utf8.count <= 768 * 1024, let data = Data(base64Encoded: value.filter { !$0.isWhitespace }),
              let decoded = String(data: data, encoding: .utf8) else { throw PlayerIssue("酷狗歌词格式无法读取。") }
        return SongLyrics.parse(decoded)
    }

    private static func read(host: String, path: String, query: [(String, String)], referer: String, using session: URLSession) async throws -> Object {
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = host; parts.path = path
        parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw PlayerIssue("歌词请求无效。") }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await Web.read(request, using: session) { response in
            guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("歌词服务暂不可用（HTTP \(response.statusCode)）。") }
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object else { throw PlayerIssue("歌词服务返回了无效数据。") }
        return root
    }
}

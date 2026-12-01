import Foundation

struct PlayerIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Track: Identifiable, Codable, Equatable {
    let source: String
    let sourceId: String
    let title: String
    let artist: String
    let seconds: Int
    let sourceData: MusicInfo?
    var id: String { "\(source)_\(sourceId)" }

    static let samples = [
        Track(source: "demo", sourceId: "dawn", title: "晨光", artist: "AnhePlayer · 离线试听 01", seconds: 12, sourceData: nil),
        Track(source: "demo", sourceId: "dusk", title: "暮色", artist: "AnhePlayer · 离线试听 02", seconds: 12, sourceData: nil)
    ]
}

struct MusicInfo: Codable, Equatable {
    struct Quality: Codable, Equatable { let type: String }
    struct QualityInfo: Codable, Equatable {}
    struct Meta: Codable, Equatable {
        let songId: String
        let albumName: String
        let albumId: String?
        let qualitys: [Quality]
        let _qualitys: [String: QualityInfo]
    }
    let id, songmid, name, singer, source, interval, musicId: String
    let meta: Meta
}

enum NeteaseCatalog {
    struct Page {
        let tracks: [Track]
        let nextOffset: Int?
    }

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

    static func search(_ query: String, offset: Int) async throws -> Page {
        let (data, response) = try await Web.read(request(for: query, offset: offset), using: Web.catalog)
        guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("网易云搜索失败（HTTP \(response.statusCode)）。") }
        return try parse(data, offset: offset)
    }

    static func parse(_ data: Data, offset: Int = 0) throws -> Page {
        typealias Object = [String: Any]
        guard (0...maximumOffset).contains(offset) else { throw PlayerIssue("搜索页码超出范围。") }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object,
              root["code"] as? Int == 200, let result = root["result"] as? Object else {
            throw PlayerIssue("网易云搜索暂不可用，请稍后重试。")
        }
        guard let rows = result["songs"] as? [Object] else {
            if result["songCount"] as? Int == 0 { return Page(tracks: [], nextOffset: nil) }
            throw PlayerIssue("网易云返回的数据中缺少歌曲列表。")
        }
        func identifier(_ value: Any?) -> String? {
            if let value = value as? String { return value.isEmpty ? nil : value }
            return (value as? NSNumber)?.stringValue
        }
        var seen = Set<String>()
        let pageRows = rows.prefix(pageSize)
        let tracks = pageRows.compactMap { row -> Track? in
            guard let id = identifier(row["id"]), let title = row["name"] as? String, !title.isEmpty,
                  seen.insert(id).inserted else { return nil }
            let album = (row["album"] ?? row["al"]) as? Object
            let artists = (row["artists"] ?? row["ar"]) as? [Object] ?? []
            let singer = artists.compactMap { $0["name"] as? String }.joined(separator: " / ")
            let seconds = max(0, ((row["duration"] ?? row["dt"]) as? Int ?? 0) / 1000)
            let info = MusicInfo(id: "wy_\(id)", songmid: id, name: title, singer: singer, source: "wy",
                                 interval: String(format: "%02d:%02d", seconds / 60, seconds % 60), musicId: id,
                                 meta: .init(songId: id, albumName: album?["name"] as? String ?? "", albumId: identifier(album?["id"]),
                                             qualitys: [.init(type: "128k")], _qualitys: ["128k": .init()]))
            return Track(source: "wy", sourceId: id, title: title, artist: singer, seconds: seconds, sourceData: info)
        }
        // 偏移量按服务端原始条目推进，不能按过滤或去重后的曲目数推进。
        let next = offset + pageRows.count
        let hasMore = (result["songCount"] as? Int).map { next < $0 } ?? (pageRows.count == pageSize)
        return Page(tracks: tracks, nextOffset: !pageRows.isEmpty && hasMore && next <= maximumOffset ? next : nil)
    }
}

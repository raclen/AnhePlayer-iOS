import Foundation

struct RadioStation: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name, country, language, codec: String
    let bitrate: Int

    var location: String {
        [country, language].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var format: String {
        [codec, bitrate > 0 ? "\(bitrate) kbps" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var subtitle: String {
        let details = [location, format].filter { !$0.isEmpty }
        return details.isEmpty ? "网络电台" : details.joined(separator: " · ")
    }

    var track: Track {
        .init(source: "radio", sourceId: id.uuidString.lowercased(), title: name, artist: subtitle, seconds: 0, sourceData: nil)
    }
}

enum RadioCatalog {
    enum Bitrate: Int, CaseIterable, Sendable {
        case all = 0, standard = 128, high = 192, max = 320

        var title: String {
            switch self {
            case .all: return "全部码率"
            case .standard, .high: return "≥ \(rawValue) kbps"
            case .max: return "320 kbps"
            }
        }
    }

    enum Order: String, Sendable {
        case popular = "clickcount", random
    }

    struct Filter: Equatable, Sendable {
        var country = "CN"
        var language = "chinese"
        var bitrate: Bitrate = .all
        var name = ""

        var normalized: Self {
            let region = country.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let tongue = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return .init(country: region.utf8.count == 2 && region.utf8.allSatisfy { (65...90).contains($0) } ? region : "",
                         language: (1...32).contains(tongue.utf8.count) && tongue.utf8.allSatisfy { (97...122).contains($0) } ? tongue : "",
                         bitrate: bitrate, name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
                            .trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    struct Page: Sendable {
        let stations: [RadioStation]
        let nextOffset: Int?
        let canCache: Bool
    }

    static let pageSize = 80
    private static let maxOffset = 8000
    private static let mirrors = ["de1.api.radio-browser.info", "de2.api.radio-browser.info"]
    private static let transport = Web.session(allowsRedirects: false)
    private static let invalidDirectory = PlayerIssue("电台目录返回了无效数据。")
    private typealias Object = [String: Any]

    static func search(_ filter: Filter, offset: Int = 0, order: Order = .popular, using session: URLSession = transport) async throws -> Page {
        let query = try searchQuery(filter, offset: offset, order: order)
        return try await read("/json/stations/search", query: query, using: session) { data, response in
            let rows = try decode(data)
            var seen = Set<UUID>()
            let stations = rows.prefix(pageSize).compactMap { ($0 as? Object).flatMap { record($0)?.station } }
                .filter { seen.insert($0.id).inserted }
            // 无效、重复或没有 HTTPS 的电台不占展示位，但仍要计入服务端偏移量。
            let next = offset + min(rows.count, pageSize)
            return Page(stations: stations, nextOffset: rows.count >= pageSize && next <= maxOffset ? next : nil,
                        canCache: canStore(response))
        }
    }

    static func favoriteMetadata(_ ids: [UUID], using session: URLSession = transport) async throws -> [RadioStation] {
        let requested = Set(ids), sorted = requested.map { $0.uuidString.lowercased() }.sorted()
        var stations: [RadioStation] = []
        for start in stride(from: 0, to: sorted.count, by: 50) {
            let batch = sorted[start..<min(start + 50, sorted.count)]
            let allowed = Set(batch.compactMap { UUID(uuidString: $0) })
            let result: [RadioStation] = try await read("/json/stations/byuuid",
                query: ["uuids": batch.joined(separator: ","), "limit": String(batch.count)], using: session) { data, response in
                guard canStore(response) else { throw invalidDirectory }
                return try decode(data).compactMap { value in
                    guard let row = value as? Object, let id = id(in: row), allowed.contains(id) else { return nil }
                    return metadata(row, id: id)
                }
            }
            stations.append(contentsOf: result)
        }
        var seen = Set<UUID>()
        return stations.filter { seen.insert($0.id).inserted }
    }

    static func resolve(_ track: Track, using session: URLSession = transport) async throws -> PlaybackAddress {
        guard track.isRadio, let id = UUID(uuidString: track.sourceId) else { throw PlayerIssue("无法识别电台编号。") }
        let candidates: [URL] = try await read("/json/stations/byuuid/\(id.uuidString.lowercased())", using: session) { data, _ in
            try decode(data).compactMap { value in
                guard let row = value as? Object, Self.id(in: row) == id,
                      let entry = record(row) else { return nil }
                return entry.url
            }
        }
        guard let url = candidates.first else { throw PlayerIssue("此电台暂无可用的 HTTPS 直播流，请尝试其他电台。") }
        return PlaybackAddress(url: url, upgradedToHTTPS: false)
    }

    static func searchQuery(_ filter: Filter, offset: Int, order: Order = .popular) throws -> [String: String] {
        guard (0...maxOffset).contains(offset), order != .random || offset == 0 else { throw PlayerIssue("电台页码超出范围。") }
        let filter = filter.normalized
        var query = ["hidebroken": "true", "limit": String(pageSize), "offset": String(offset), "order": order.rawValue]
        if order == .popular { query["reverse"] = "true" }
        if !filter.country.isEmpty { query["countrycode"] = filter.country }
        if !filter.language.isEmpty { query["language"] = filter.language }
        if filter.bitrate != .all { query["bitrateMin"] = String(filter.bitrate.rawValue) }
        if filter.bitrate == .max { query["bitrateMax"] = String(filter.bitrate.rawValue) }
        if !filter.name.isEmpty { query["name"] = filter.name }
        return query
    }

    private static func canStore(_ response: HTTPURLResponse) -> Bool {
        let directives = (response.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased().split(separator: ",")
        let restricted = directives.contains { directive in
            let name = directive.split(separator: "=").first?.trimmingCharacters(in: .whitespaces)
            return name == "no-store" || name == "no-cache" || name == "must-revalidate"
        }
        let pragma = response.value(forHTTPHeaderField: "Pragma")?.lowercased() ?? ""
        return !restricted && !pragma.contains("no-cache")
    }

    private static func read<T>(_ path: String, query: [String: String] = [:], using session: URLSession,
                                parse: (Data, HTTPURLResponse) throws -> T) async throws -> T {
        for host in mirrors {
            try Task.checkCancellation()
            var parts = URLComponents()
            parts.scheme = "https"; parts.host = host; parts.path = path
            if !query.isEmpty {
                parts.queryItems = query.sorted(by: { $0.key < $1.key }).map { .init(name: $0.key, value: $0.value) }
                parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            }
            guard let url = parts.url else { throw invalidDirectory }
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("AnhePlayer-iOS", forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await Web.read(request, using: session) { response in
                    guard (200..<300).contains(response.statusCode) else { throw invalidDirectory }
                }
                try Task.checkCancellation()
                return try parse(data, response)
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        throw PlayerIssue("暂时无法连接电台目录，请检查网络后重试。")
    }

    private static func decode(_ data: Data) throws -> [Any] {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { throw invalidDirectory }
        if !rows.isEmpty, !rows.contains(where: { ($0 as? Object).flatMap { id(in: $0) } != nil }) { throw invalidDirectory }
        return rows
    }

    private static func id(in row: Object) -> UUID? { (row["stationuuid"] as? String).flatMap { UUID(uuidString: $0) } }

    private static func record(_ row: Object) -> (station: RadioStation, url: URL)? {
        guard let id = id(in: row), (row["lastcheckok"] as? Int) == 1,
              let url = ["url_resolved", "url"].lazy.compactMap({ key in (row[key] as? String).flatMap(streamURL) }).first else { return nil }
        return (metadata(row, id: id), url)
    }

    private static func metadata(_ row: Object, id: UUID) -> RadioStation {
        let name = display(row["name"], limit: 160)
        return RadioStation(id: id, name: name.isEmpty ? "未命名电台" : name, country: display(row["country"], limit: 48),
                            language: display(row["language"], limit: 60), codec: display(row["codec"], limit: 20).uppercased(),
                            bitrate: min(10_000, max(0, row["bitrate"] as? Int ?? 0)))
    }

    private static func display(_ value: Any?, limit: Int) -> String {
        MusicText.display(String((value as? String ?? "").prefix(limit))).split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    private static func streamURL(_ raw: String) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 8192, !value.contains(where: { $0.isWhitespace || $0 == "\\" }),
              let url = Web.secureURL(value), url.fragment == nil,
              url.port.map({ (1...65535).contains($0) }) ?? true,
              let host = url.host?.lowercased() else { return nil }
        // 只接收 DNS 主机名，拒绝字面 IP、单标签和常见本地后缀；不放宽系统 ATS。
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last, tld.utf8.contains(where: { (97...122).contains($0) }),
              !["local", "lan", "internal", "localhost", "test", "invalid", "example", "onion"].contains(String(tld)),
              host != "home.arpa", !host.hasSuffix(".home.arpa"),
              labels.allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" && label.utf8.allSatisfy {
                      (97...122).contains($0) || (48...57).contains($0) || $0 == 45
                  }
              }) else { return nil }
        return url
    }
}

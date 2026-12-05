import CryptoKit
import Foundation

struct RadioStation: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name, country, language, codec: String
    let bitrate: Int
    var domesticID: String? = nil

    var location: String { [country, language].filter { !$0.isEmpty }.joined(separator: " · ") }
    var subtitle: String {
        let details = [location, codec, bitrate > 0 ? "\(bitrate) kbps" : ""].filter { !$0.isEmpty }
        return details.isEmpty ? "网络电台" : details.joined(separator: " · ")
    }
    var canPlay: Bool { domesticID.map(RadioCatalog.isDomesticID) ?? false }
    var track: Track {
        .init(source: "radio", sourceId: domesticID ?? id.uuidString.lowercased(), title: name, artist: subtitle, seconds: 0, sourceData: nil)
    }

    static func domestic(_ key: String, name: String, region: String) -> Self {
        // 旧收藏文件和 WebDAV 仍使用 UUID；国内频道由带命名空间的来源 ID 派生稳定界面标识。
        var bytes = Array(SHA256.hash(data: Data("AnhePlayer.radio:\(key)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                             bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return .init(id: id, name: name, country: region, language: "", codec: "", bitrate: 0, domesticID: key)
    }
}

enum RadioCatalog {
    enum Category: Int, CaseIterable, Hashable, Sendable {
        case music = 1, traffic = 3, economy = 4, arts = 5, city = 6, sports = 7, bilingual = 8,
             general = 9, life = 10, travel = 11, folk = 12, dialect = -1, news = 2

        var title: String {
            switch self {
            case .music: return "音乐台"
            case .traffic: return "交通台"
            case .economy: return "经济台"
            case .arts: return "文艺台"
            case .city: return "都市台"
            case .sports: return "体育台"
            case .bilingual: return "双语台"
            case .general: return "综合台"
            case .life: return "生活台"
            case .travel: return "旅游台"
            case .folk: return "曲艺台"
            case .dialect: return "方言台"
            case .news: return "资讯台"
            }
        }
    }

    struct Directory: Sendable {
        let stations: [RadioStation]
        let canCache: Bool
    }
    private struct Response<Value: Decodable>: Decodable { let code: Int; let data: Value? }
    private struct Rows: Decodable { let list: [Channel]; let hasMore: Bool }
    private struct Channel: Decodable { let id: Int64; let name, regionName, source: String?; let score: Int64? }
    private struct Stream: Decodable { let id: Int64; let playUrl: String? }
    private struct Cursor: Hashable { var id: Int64 = 0; var score: Int64 = -1 }
    private struct Preset {
        let station: RadioStation
        let address: String
        let categories: Set<Category>
        init(_ id: String, _ name: String, _ region: String, _ address: String, _ categories: Set<Category>) {
            station = .domestic(id, name: name, region: region); self.address = address; self.categories = categories
        }
    }

    private struct NetworkStation {
        let station: RadioStation
        let category: Category
        init(_ id: Int64, _ name: String, _ category: Category = .music) {
            station = .domestic("qtfm:\(id)", name: name, region: RadioCatalog.networkRegion)
            self.category = category
        }
    }

    static let nationwide = "全国"
    static let networkRegion = "网络台"
    static let regions = [nationwide, "央广", "北京", "天津", "河北", "山西", "内蒙古", "辽宁", "吉林", "黑龙江", "上海",
                          "江苏", "浙江", "安徽", "福建", "江西", "山东", "河南", "湖北", "湖南", "广东", "广西", "海南",
                          "重庆", "四川", "贵州", "云南", "西藏", "陕西", "甘肃", "青海", "宁夏", "新疆", networkRegion]
    private static let regionSet = Set(regions.dropFirst())
    private static let presets: [Preset] = [
        .init("cn:cnr-news", "中国之声", "央广", "https://ngcdn001.cnr.cn/live/zgzs/index.m3u8", [.news]),
        .init("cn:cnr-music", "音乐之声", "央广", "https://ngcdn001.cnr.cn/live/yyzs/index.m3u8", [.music]),
        .init("cn:gd-music", "广东音乐之声", "广东", "https://lhttp.qtfm.cn/live/1260/64k.mp3", [.music]),
        .init("cn:gd-pearl", "广东珠江经济台", "广东", "https://lhttp.qtfm.cn/live/1259/64k.mp3", [.economy, .dialect]),
        .init("cn:xm-asia-music", "AsiaFM亚洲音乐台", networkRegion, "https://live.xmcdn.com/live/764/64.m3u8", [.music]),
    ]
    private static let shanghai = RadioStation.domestic("wyfm:7", name: "上海动感101", region: "上海")
    // 蜻蜓 FM 407 专区完整快照，与 Android 保持同序；直播是否可用在播放时判断。
    private static let networkDirectory: [NetworkStation] = [
        .init(20500149, "两广之声音乐台"),
        .init(4804, "怀集音乐之声"),
        .init(4915, "清晨音乐台"),
        .init(15318569, "AsiaFM 亚洲粤语台"),
        .init(20500172, "国际新闻", .general),
        .init(20500150, "顺德音乐之声"),
        .init(5022107, "动听音乐台"),
        .init(15318341, "AsiaFM HD音乐台"),
        .init(20210755, "星河音乐"),
        .init(5021912, "AsiaFM 亚洲经典台"),
        .init(20071, "AsiaFM 亚洲天空台"),
        .init(20500187, "云梦音乐台"),
        .init(5022405, "AsiaFM 亚洲音乐台"),
        .init(20500215, "891线上音乐台"),
        .init(20500169, "新闻听天下", .general),
        .init(20500170, "海上财经", .economy),
        .init(20500208, "AsiaFM 亚洲热歌台"),
        .init(5022379, "西江之声", .general),
        .init(20026, "郁南音乐台"),
        .init(20500153, "CityFM城市音乐台"),
    ]
    static let directoryLimit = 3_000
    private static let pageSize = 1_000
    private static let transport = Web.session(allowsRedirects: false, resourceTimeout: 8)
    private static let invalidDirectory = PlayerIssue("国内电台目录返回了无效数据。")

    static func usesOnlineDirectory(_ category: Category?) -> Bool {
        // 上游缺少方言分类，双语筛选会回传全量，不能把普通频道误列进去。
        category != .bilingual && category != .dialect
    }

    static func networkStations(category: Category? = nil) -> [RadioStation] {
        networkDirectory.filter { category == nil || $0.category == category }.map(\.station)
    }

    static func isDomesticID(_ key: String) -> Bool {
        numericID(key, prefix: "wyfm:") != nil || numericID(key, prefix: "qtfm:") != nil ||
            presets.contains { $0.station.domesticID == key }
    }

    private static func numericID(_ key: String, prefix: String) -> Int64? {
        guard key.hasPrefix(prefix) else { return nil }
        let digits = key.dropFirst(prefix.count)
        guard (1...18).contains(digits.utf8.count), digits.utf8.first != 48,
              digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int64(digits)
    }

    static func list(category: Category?, online: [RadioStation]) -> [RadioStation] {
        let local = presets.filter { preset in category.map(preset.categories.contains) ?? true }.map(\.station)
        let supplement = category == nil || category == .music ? [shanghai] : []
        var seenIDs = Set<UUID>(), seenNames = Set<String>()
        return (local + online + supplement).filter {
            seenIDs.insert($0.id).inserted && seenNames.insert($0.country + "\u{0}" + compact($0.name)).inserted
        }
    }

    static func filter(_ stations: [RadioStation], region: String = nationwide, query: String) -> [RadioStation] {
        let term = compact(String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)))
        return stations.filter { station in
            (region == nationwide || station.country == region) && (term.isEmpty || compact(station.name).localizedCaseInsensitiveContains(term))
        }
    }

    private static func compact(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }

    static func directory(_ category: Category?, using session: URLSession = transport) async throws -> Directory {
        guard usesOnlineDirectory(category) else { return .init(stations: [], canCache: false) }
        var cursor = Cursor(), seenCursors = Set([Cursor()]), seen = Set<UUID>()
        var stations: [RadioStation] = [], canCache = true
        for _ in 0..<(directoryLimit / pageSize) {
            try Task.checkCancellation()
            let (data, http) = try await read("list", query: ["categoryId": String(category?.rawValue ?? 0), "regionId": "0",
                "limit": String(pageSize), "lastId": String(cursor.id), "score": String(cursor.score)], using: session)
            let payload = try JSONDecoder().decode(Response<Rows>.self, from: data)
            guard payload.code == 200, let rows = payload.data, rows.list.count <= pageSize else { throw invalidDirectory }
            for entry in rows.list {
                guard entry.source == "QT", let name = entry.name, let id = numericID("wyfm:\(entry.id)", prefix: "wyfm:") else { continue }
                let title = MusicText.display(String(name.prefix(160))).split(whereSeparator: \.isNewline).joined(separator: " ")
                let region = entry.regionName ?? (id == 619 ? "内蒙古" : "")
                guard !title.isEmpty, regionSet.contains(region) else { continue }
                let station = RadioStation.domestic("wyfm:\(id)", name: title, region: region)
                if seen.insert(station.id).inserted { stations.append(station) }
            }
            canCache = canCache && canStore(http)
            guard rows.hasMore else { return .init(stations: stations, canCache: canCache) }
            guard let tail = rows.list.last, tail.id > 0, let score = tail.score else { throw invalidDirectory }
            cursor = Cursor(id: tail.id, score: score)
            guard seenCursors.insert(cursor).inserted else { throw invalidDirectory }
        }
        throw PlayerIssue("国内电台目录暂未完整加载，请稍后重试。")
    }

    static func resolve(_ track: Track, using session: URLSession = transport) async throws -> PlaybackAddress {
        try Task.checkCancellation()
        guard track.isRadio else { throw PlayerIssue("无法识别电台编号。") }
        if let preset = presets.first(where: { $0.station.domesticID == track.sourceId }), let url = Web.secureURL(preset.address) {
            return .init(url: url, upgradedToHTTPS: false)
        }
        if let id = numericID(track.sourceId, prefix: "qtfm:"), let url = Web.secureURL("https://lhttp.qtfm.cn/live/\(id)/64k.mp3") {
            return .init(url: url, upgradedToHTTPS: false)
        }
        guard let id = numericID(track.sourceId, prefix: "wyfm:") else { throw PlayerIssue("旧收藏未收录国内直播地址，请从新目录选择电台。") }
        let (data, _) = try await read("currentinfo", query: ["channelId": String(id)], using: session)
        let payload = try JSONDecoder().decode(Response<Stream>.self, from: data)
        guard payload.code == 200, let stream = payload.data, stream.id == id, let raw = stream.playUrl,
              raw.utf8.count <= 8192, !raw.contains(where: { $0.isWhitespace || $0 == "\\" }),
              let url = Web.secureURL(raw), url.fragment == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased(), host.hasSuffix(".qtfm.cn") || host.hasSuffix(".qingting.fm") else {
            throw PlayerIssue("此电台暂无可用的 HTTPS 直播流，请尝试其他电台。")
        }
        return .init(url: url, upgradedToHTTPS: false)
    }

    private static func canStore(_ response: HTTPURLResponse) -> Bool {
        let directives = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
        let pragma = response.value(forHTTPHeaderField: "Pragma")?.lowercased() ?? ""
        return !["no-store", "no-cache", "must-revalidate"].contains(where: { directives.contains($0) }) && !pragma.contains("no-cache")
    }

    private static func read(_ action: String, query: [String: String], using session: URLSession) async throws -> (Data, HTTPURLResponse) {
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = "music.163.com"; parts.path = "/api/voice/broadcast/channel/\(action)"
        parts.queryItems = query.sorted(by: { $0.key < $1.key }).map { .init(name: $0.key, value: $0.value) }
        guard let url = parts.url else { throw invalidDirectory }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 7)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AnhePlayer-iOS", forHTTPHeaderField: "User-Agent")
        let result = try await Web.read(request, using: session, limit: 1024 * 1024) { response in
            guard (200..<300).contains(response.statusCode) else { throw PlayerIssue("暂时无法连接国内电台，请稍后重试。") }
        }
        try Task.checkCancellation()
        return result
    }
}

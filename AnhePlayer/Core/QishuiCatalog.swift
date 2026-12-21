import Foundation

actor QishuiCatalog {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    static let shared: QishuiCatalog = {
        // 目录令牌只发给固定服务，不跟随重定向，也不共享 Cookie 或磁盘缓存。
        let session = Web.session(allowsRedirects: false)
        return QishuiCatalog { request in
            let (data, response) = try await Web.read(request, using: session)
            return (data, response.statusCode)
        }
    }()

    private struct Token {
        let generation = UUID()
        let value: String
        let expiresAt: Date
    }

    private static let expiredCode: Int64 = 28001008
    private static let commonParameters = [
        "aid": "765213", "app_id": "765213", "app_name": "byte_autoservice_lite", "version_code": "100010",
        "version_name": "1.0.10", "channel": "bydSong", "sdk_aid": "753999", "caller_name": "luna_open_sdk",
        "sdk_version_code": "100000100", "sdk_version_name": "0.0.1", "sdk_channel": "Test", "vehicle_type": "BYD",
        "device_brand": "BYD", "device_type": "BYD", "device_platform": "android", "resolution": "1920x1080",
        "os_version": "13", "ac": "wifi"
    ]

    private let now: @Sendable () -> Date
    private let transport: Transport
    private let deviceID = String(UInt64.random(in: 1_000_000_000_000_000_000...9_999_999_999_999_999_999))
    private var token: Token?
    private var tokenRequest: Task<Token, Error>?

    init(now: @escaping @Sendable () -> Date = { Date() }, transport: @escaping Transport) {
        self.now = now
        self.transport = transport
    }

    func search(_ query: String, offset: Int) async throws -> CatalogPage {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw PlayerIssue("请输入歌名或歌手。") }
        guard offset == 0 else { throw PlayerIssue("汽水音乐仅支持搜索首屏。") }
        let searchID = UUID().uuidString.lowercased()
        let body = try JSONSerialization.data(withJSONObject: [
            "q": keyword, "cursor": "0", "search_id": searchID, "from_search_id": searchID, "search_method": "input",
            "search_type": "track", "search_scene": "normal", "scene_name": "search", "ab_param": "",
            "last_viewed_media": [String: String](), "common_params": [String: String]()
        ])
        for attempt in 0...1 {
            try Task.checkCancellation()
            let current = try await currentToken()
            try Task.checkCancellation()
            do {
                let data = try await call(request(body: body, accessToken: current.value))
                return try Self.parse(data)
            } catch let failure as QishuiBusinessError where failure.code == Self.expiredCode {
                // 旧请求收到失效通知时，不清空其他请求已刷新的令牌。
                if token?.generation == current.generation { token = nil }
                if attempt == 1 { throw failure.issue }
            } catch let failure as QishuiBusinessError { throw failure.issue }
        }
        throw PlayerIssue("汽水搜索暂不可用，请稍后重试。")
    }

    func searchArtists(_ query: String, offset: Int) async throws -> ArtistSearch.Page {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty, keyword.count <= 160 else { throw PlayerIssue("请输入有效的歌手名称。") }
        try Self.validateArtistOffset(offset)
        let searchID = UUID().uuidString.lowercased()
        let body: [String: Any] = [
            "q": keyword, "cursor": String(offset), "search_id": searchID, "from_search_id": searchID,
            "search_method": "input", "search_type": "artist", "search_scene": "normal", "scene_name": "search",
            "ab_param": "", "last_viewed_media": [String: String](), "common_params": [String: String]()
        ]
        return try await directory(body: body, path: "/search/") { try Self.parseArtists($0, offset: offset) }
    }

    func artistTracks(_ artistID: String, offset: Int) async throws -> CatalogPage {
        try Self.validateArtistOffset(offset)
        guard (1...32).contains(artistID.utf8.count), artistID.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw PlayerIssue("汽水歌手编号无效。")
        }
        return try await directory(body: ["artist_id": artistID, "cursor": String(offset), "count": 30],
                                   path: "/artist/tracks/") { try Self.parseArtistTracks($0, offset: offset) }
    }

    private static func validateArtistOffset(_ offset: Int) throws {
        guard (0...1500).contains(offset) else { throw PlayerIssue("汽水歌手目录页码超出范围。") }
    }

    private func directory<Output>(body: [String: Any], path: String, parse: (Data) throws -> Output) async throws -> Output {
        let payload = try JSONSerialization.data(withJSONObject: body)
        for attempt in 0...1 {
            try Task.checkCancellation()
            let current = try await currentToken()
            try Task.checkCancellation()
            do {
                let data = try await call(request(body: payload, accessToken: current.value, path: path))
                return try parse(data)
            }
            catch let failure as QishuiBusinessError where failure.code == Self.expiredCode {
                if token?.generation == current.generation { token = nil }
                if attempt == 1 { throw failure.issue }
            } catch let failure as QishuiBusinessError { throw failure.issue }
        }
        throw PlayerIssue("汽水歌手目录暂不可用，请稍后重试。")
    }

    static func parseArtists(_ data: Data, offset: Int) throws -> ArtistSearch.Page {
        try validateArtistOffset(offset)
        let response: QishuiResponse<QishuiArtistResults> = try decode(data)
        guard let groups = response.data?.resultGroups, groups.allSatisfy({ !$0.id.isEmpty }) else {
            throw PlayerIssue("汽水歌手目录缺少结果列表。")
        }
        guard let group = groups.first(where: { $0.id == "artists" }) else { return .init(items: [], nextOffset: nil) }
        guard let rows = group.hits, rows.count <= 100 else { throw PlayerIssue("汽水歌手列表格式异常。") }
        var seen = Set<String>()
        let items: [ArtistSearch.Item] = rows.compactMap { row in
            let base = row.entity.artist.baseInfo
            let name = MusicText.display(base.fullDisplayName ?? base.name ?? "")
            guard !name.isEmpty, seen.insert(base.id.value).inserted else { return nil }
            return .init(platform: .qishui, artistID: base.id.value, name: name, artwork: base.urlAvatar?.url,
                         songCount: (base.countTracks?.value).flatMap { $0 > 0 && $0 <= Int64(Int32.max) ? Int($0) : nil },
                         albumCount: (base.countAlbums?.value).flatMap { $0 > 0 && $0 <= Int64(Int32.max) ? Int($0) : nil })
        }
        let next = offset + rows.count
        return .init(items: items, nextOffset: group.hasMore?.value == true && !rows.isEmpty && next <= 1500 ? next : nil)
    }

    static func parseArtistTracks(_ data: Data, offset: Int) throws -> CatalogPage {
        try validateArtistOffset(offset)
        let response: QishuiResponse<QishuiArtistTracks> = try decode(data)
        guard let payload = response.data, payload.tracks.count <= 100 else { throw PlayerIssue("汽水歌手曲目列表格式异常。") }
        var seen = Set<String>()
        let tracks = payload.tracks.compactMap { song -> Track? in
            guard let track = try? song.mapped(), seen.insert(track.id).inserted else { return nil }
            return track
        }
        let next = offset + payload.tracks.count
        return .init(tracks: tracks, nextOffset: payload.hasMore?.value == true && !payload.tracks.isEmpty && next <= 1500 ? next : nil)
    }

    private func currentToken() async throws -> Token {
        if let token, token.expiresAt > now() { return token }
        if let tokenRequest { return try await tokenRequest.value }
        let task = Task<Token, Error> {
            // 等待中的搜索共用同一次刷新；单个搜索取消不会取消其它搜索的令牌请求。
            defer { tokenRequest = nil }
            let data = try await call(request())
            let response: QishuiResponse<QishuiStatus>
            do { response = try Self.decode(data) }
            catch let failure as QishuiBusinessError { throw failure.issue }
            guard let value = response.clientToken, (1...4096).contains(value.utf8.count),
                  value.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw PlayerIssue("汽水搜索未返回有效令牌，请稍后重试。")
            }
            let time = now()
            let expiresAt: Date
            if let expiry = response.expiresTime?.value {
                let ttl = TimeInterval(expiry) - time.timeIntervalSince1970
                guard ttl > 0 else { throw PlayerIssue("汽水搜索返回已过期令牌，请稍后重试。") }
                expiresAt = time.addingTimeInterval(min(3600, max(0, ttl - 30)))
            } else { expiresAt = time.addingTimeInterval(300) }
            let entry = Token(value: value, expiresAt: expiresAt)
            token = entry
            return entry
        }
        tokenRequest = task
        return try await task.value
    }

    private func request(body: Data? = nil, accessToken: String? = nil, path: String = "/search/") -> URLRequest {
        let isSearch = body != nil
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = isSearch ? "open.douyin.com" : "open.qishui.com"
        parts.path = "/api/luna/v1/platform" + (isSearch ? path : "/client/token/get/")
        var params = Self.commonParameters
        params["device_id"] = deviceID; params["did"] = deviceID; params["iid"] = deviceID
        params["vehicle_id"] = "qishui-\(deviceID)"
        params["_timestamp"] = String(Int64(now().timeIntervalSince1970))
        params["_nonce"] = String(UInt16.random(in: .min ... .max))
        if !isSearch { params["trigger_type"] = "cold_start" }
        parts.queryItems = params.sorted(by: { $0.key < $1.key }).map { .init(name: $0.key, value: $0.value) }
        // 主机、路径和查询参数形状固定，搜索词只进入 JSON 请求体。
        var request = URLRequest(url: parts.url!, timeoutInterval: 15)
        request.setValue("LunaOpenSDK/1.0.10", forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.setValue(accessToken, forHTTPHeaderField: "access-token")
        }
        return request
    }

    private func call(_ request: URLRequest) async throws -> Data {
        let result: (Data, Int)
        do { result = try await transport(request) }
        catch {
            try Task.checkCancellation()
            throw PlayerIssue("汽水搜索连接失败，请检查网络后重试。")
        }
        try Task.checkCancellation()
        guard (200..<300).contains(result.1) else { throw PlayerIssue("汽水搜索请求失败（HTTP \(result.1)）。") }
        guard result.0.count <= 4 * 1024 * 1024 else { throw PlayerIssue("汽水目录响应过大，请稍后重试。") }
        return result.0
    }

    static func parse(_ data: Data) throws -> CatalogPage {
        let response: QishuiResponse<QishuiResults> = try decode(data)
        guard let groups = response.data?.resultGroups, groups.allSatisfy({ !$0.id.isEmpty }) else {
            throw PlayerIssue("汽水搜索接口缺少有效结果列表，请稍后重试。")
        }
        guard let group = groups.first(where: { $0.id == "tracks" }) else { return CatalogPage(tracks: [], nextOffset: nil) }
        guard let hits = group.hits else { throw PlayerIssue("汽水搜索返回的歌曲列表格式异常。") }
        var seen = Set<String>(), tracks: [Track] = []
        for hit in hits {
            let track = try hit.entity.track.mapped()
            if seen.insert(track.sourceId).inserted { tracks.append(track) }
            if tracks.count == 15 { break }
        }
        return CatalogPage(tracks: tracks, nextOffset: nil)
    }

    private static func decode<Payload>(_ data: Data) throws -> QishuiResponse<Payload> {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(QishuiResponse<Payload>.self, from: data) }
        catch let failure as QishuiBusinessError { throw failure }
        catch { throw PlayerIssue("汽水搜索返回空响应或无效数据，请稍后重试。") }
    }

    static func coverURL(_ raw: String) -> URL? {
        let text = raw.hasPrefix("http://") ? "https://\(raw.dropFirst(7))" : raw
        guard let url = Web.secureURL(text), let host = url.host?.lowercased(), host.hasSuffix(".douyinpic.com"),
              url.port == nil, url.query == nil, url.fragment == nil, !url.path.isEmpty else { return nil }
        return url
    }
}

private struct QishuiInteger: Decodable {
    let value: Int64
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self), let number = Int64(text) { value = number }
        else { value = try container.decode(Int64.self) }
    }
}

private struct QishuiIdentifier: Decodable {
    let value: String
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        // 不经过 Double，原样保留 19 位 ID，也保留字符串前导零。
        if let text = try? container.decode(String.self) { value = text }
        else { value = String(try container.decode(UInt64.self)) }
        guard (1...32).contains(value.utf8.count), value.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "汽水 ID 格式无效")
        }
    }
}

private struct QishuiBusinessError: Error {
    let code: Int64
    var issue: PlayerIssue { PlayerIssue("汽水搜索暂不可用（错误码 \(code)），请稍后重试。") }
}

private struct QishuiStatus: Decodable { let errorCode: QishuiInteger? }

private struct QishuiFlag: Decodable {
    let value: Bool
    init(from decoder: Decoder) throws {
        let values = try decoder.singleValueContainer()
        if let flag = try? values.decode(Bool.self) { value = flag }
        else if let text = try? values.decode(String.self), text == "true" || text == "false" { value = text == "true" }
        else { throw DecodingError.dataCorruptedError(in: values, debugDescription: "目录分页标记无效") }
    }
}

private struct QishuiArtistResults: Decodable {
    struct Group: Decodable {
        let id: String
        let hits: [Hit]?
        let hasMore: QishuiFlag?
        private enum CodingKeys: String, CodingKey { case id, data, hasMore }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            hits = id == "artists" ? try values.decodeIfPresent([Hit].self, forKey: .data) : nil
            hasMore = id == "artists" ? try values.decodeIfPresent(QishuiFlag.self, forKey: .hasMore) : nil
        }
    }
    struct Hit: Decodable {
        struct Entity: Decodable { let artist: Artist }
        let entity: Entity
    }
    struct Artist: Decodable {
        struct Base: Decodable {
            let id: QishuiIdentifier
            let name, fullDisplayName: String?
            let urlAvatar: QishuiResults.Cover?
            let countTracks, countAlbums: QishuiInteger?
        }
        let baseInfo: Base
    }
    let resultGroups: [Group]?
}

private struct QishuiArtistTracks: Decodable {
    let tracks: [QishuiResults.Song]
    let hasMore: QishuiFlag?
}

private struct QishuiResponse<Payload: Decodable>: Decodable {
    let data: Payload?
    let clientToken: String?
    let expiresTime: QishuiInteger?

    private enum CodingKeys: String, CodingKey { case errNo, data, clientToken, expiresTime }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let code = try values.decode(QishuiInteger.self, forKey: .errNo).value
        if code != 0 { throw QishuiBusinessError(code: code) }
        let nested = try values.decodeIfPresent(QishuiStatus.self, forKey: .data)?.errorCode?.value ?? 0
        if nested != 0 { throw QishuiBusinessError(code: nested) }
        data = try values.decodeIfPresent(Payload.self, forKey: .data)
        clientToken = try values.decodeIfPresent(String.self, forKey: .clientToken)
        expiresTime = try values.decodeIfPresent(QishuiInteger.self, forKey: .expiresTime)
    }
}

private struct QishuiResults: Decodable {
    struct Group: Decodable {
        let id: String
        let hits: [Hit]?
        private enum CodingKeys: String, CodingKey { case id, data }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            hits = id == "tracks" ? try values.decodeIfPresent([Hit].self, forKey: .data) : nil
        }
    }

    struct Hit: Decodable {
        struct Entity: Decodable { let track: Song }
        let entity: Entity
    }

    struct Song: Decodable {
        struct Base: Decodable {
            let id: QishuiIdentifier
            let name: String
            let durationMs: QishuiInteger?
        }
        struct Link: Decodable {
            let id: QishuiIdentifier?
            let name: String?
        }
        struct Related: Decodable {
            let artistLinks: [Link]?
            let albumLink: Link?
        }
        struct Display: Decodable { let coverUrl: Cover? }
        struct PlayerPart: Decodable {
            let vid: String?
            let bitRates: [MusicInfo.QishuiFields.BitRate]?
        }
        struct PlayerInfo: Decodable {
            let vid: String?
            let full: PlayerPart?
            let preview: PlayerPart?
        }

        let baseInfo: Base
        let relatedInfo: Related?
        let displayInfo: Display?
        let vid: String?
        let preview: PlayerPart?
        let playerInfo: PlayerInfo?
        let bitRates: [MusicInfo.QishuiFields.BitRate]?

        private enum CodingKeys: String, CodingKey { case baseInfo, relatedInfo, displayInfo, vid, preview, playerInfo, bitRates }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            baseInfo = try values.decode(Base.self, forKey: .baseInfo)
            relatedInfo = try values.decodeIfPresent(Related.self, forKey: .relatedInfo)
            displayInfo = try values.decodeIfPresent(Display.self, forKey: .displayInfo)
            // 可选取流元数据损坏不阻断目录；仅解码白名单，地址及凭据没有对应字段。
            vid = try? values.decode(String.self, forKey: .vid)
            preview = try? values.decode(PlayerPart.self, forKey: .preview)
            playerInfo = try? values.decode(PlayerInfo.self, forKey: .playerInfo)
            bitRates = try? values.decode([MusicInfo.QishuiFields.BitRate].self, forKey: .bitRates)
        }

        private var safeVID: String? {
            [vid, preview?.vid, playerInfo?.vid, playerInfo?.full?.vid, playerInfo?.preview?.vid]
                .compactMap { $0 }.first { value in
                    (1...256).contains(value.utf8.count) && value.utf8.allSatisfy {
                        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
                    }
                }
        }

        private var safeBitRates: [MusicInfo.QishuiFields.BitRate]? {
            for rows in [bitRates, playerInfo?.full?.bitRates, playerInfo?.preview?.bitRates] {
                let cleaned = Array((rows ?? []).filter { !$0.isEmpty }.prefix(32))
                if !cleaned.isEmpty { return cleaned }
            }
            return nil
        }

        func mapped() throws -> Track {
            let title = MusicText.display(baseInfo.name)
            guard !title.isEmpty else { throw PlayerIssue("汽水搜索结果缺少歌曲名称。") }
            let artists: [MusicInfo.QishuiFields.Artist] = (relatedInfo?.artistLinks ?? []).compactMap { item in
                let name = MusicText.display(item.name ?? "")
                return name.isEmpty ? nil : .init(id: item.id?.value ?? "", name: name)
            }
            let singer = artists.isEmpty ? "未知歌手" : artists.map(\.name).joined(separator: " / ")
            let duration = baseInfo.durationMs.flatMap { (0...(Int64(Int32.max) * 1000)).contains($0.value) ? Double($0.value) / 1000 : nil }
            let seconds = Int(duration?.rounded() ?? 0), id = baseInfo.id.value, source = MusicPlatform.qishui.rawValue
            let album = relatedInfo?.albumLink
            let info = MusicInfo(id: "\(source)_\(id)", songmid: id, name: title, singer: singer, source: source,
                                 interval: String(format: "%02d:%02d", seconds / 60, seconds % 60),
                                 meta: .init(songId: id, albumName: MusicText.display(album?.name ?? ""), albumId: album?.id?.value,
                                             qualitys: [], _qualitys: [:], picUrl: displayInfo?.coverUrl?.url?.absoluteString),
                                 qishui: .init(artists: artists, duration: duration, vid: safeVID, bitRates: safeBitRates))
            // bit_rates 不冒充洛雪 qualitys，仅保留脚本所需的 vid/br/size/quality。
            return Track(source: source, sourceId: id, title: title, artist: singer, seconds: seconds, sourceData: info)
        }
    }

    struct Cover: Decodable {
        private struct Fields: Decodable {
            let uri, templatePrefix: String?
            let urls: [String]?
        }
        let url: URL?

        init(from decoder: Decoder) throws {
            let values = try decoder.singleValueContainer()
            if let text = try? values.decode(String.self) { url = QishuiCatalog.coverURL(text); return }
            let cover = try? values.decode(Fields.self)
            let uri = cover?.uri ?? "", template = cover?.templatePrefix ?? ""
            if uri.range(of: #"^[A-Za-z0-9_-]+(?:/[A-Za-z0-9_-]+)*$"#, options: .regularExpression) != nil,
               template.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil {
                url = QishuiCatalog.coverURL("https://p3-luna.douyinpic.com/img/\(uri)~\(template)-resize:960:960.png")
            } else {
                url = cover?.urls?.lazy.compactMap { candidate -> URL? in
                    if !uri.isEmpty, candidate.hasSuffix("/"), !candidate.contains(uri) {
                        return QishuiCatalog.coverURL(candidate + uri)
                    }
                    return QishuiCatalog.coverURL(candidate)
                }.first
            }
        }
    }

    let resultGroups: [Group]?
}

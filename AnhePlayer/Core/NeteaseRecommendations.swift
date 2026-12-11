import CommonCrypto
import Foundation
import Security

enum NeteaseRecommendationTab: String, CaseIterable, Identifiable {
    case radar, daily, fm
    var id: Self { self }
    var title: String {
        switch self { case .radar: return "私人雷达"; case .daily: return "每日推荐"; case .fm: return "私人漫游" }
    }
}

struct NeteaseCredential: Equatable {
    // 只保存账号授权所需的 Cookie，不接收请求头、网址或第三方凭据。
    let cookie: String
    static let names = ["MUSIC_U", "__csrf", "NMTID", "__remember_me"]

    init(_ raw: String) throws {
        guard !raw.isEmpty, raw.utf8.count <= 8192,
              raw.utf8.allSatisfy({ (32...126).contains($0) }) else { throw PlayerIssue("请输入有效的网易云 Cookie。") }
        var values: [String: String] = [:]
        for part in raw.split(separator: ";") {
            let pair = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let name = String(pair[0]), value = String(pair[1])
            if Self.names.contains(name), !value.isEmpty {
                guard !value.contains(where: { $0.isWhitespace || $0 == "," || $0 == "\"" || $0 == "\\" }),
                      values[name] == nil || values[name] == value else { throw PlayerIssue("网易云 Cookie 存在冲突或无效字段。") }
                values[name] = value
            }
        }
        guard values["MUSIC_U"] != nil else { throw PlayerIssue("Cookie 中缺少 MUSIC_U，请重新获取网易云登录授权。") }
        cookie = Self.names.compactMap { name in values[name].map { "\(name)=\($0)" } }.joined(separator: "; ")
    }

    var csrf: String {
        cookie.split(separator: ";").first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("__csrf=") }
            .map { String($0.trimmingCharacters(in: .whitespaces).dropFirst(7)) } ?? ""
    }
}

struct NeteaseProfile: Equatable {
    let id, nickname: String
}

enum NeteaseAccountError: LocalizedError {
    case expired
    var errorDescription: String? { "网易云登录已失效，请重新授权。" }
}

enum NeteaseWeAPI {
    struct Encrypted { let params, encSecKey: String }
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".utf8)

    static func encrypt(_ data: Data, secret: Data? = nil) throws -> Encrypted {
        let key: Data
        if let secret { key = secret } else {
            // 拒绝采样，避免取模偏差；仅在普通请求线程生成，不进入音频回调。
            var bytes: [UInt8] = []
            while bytes.count < 16 {
                var byte: UInt8 = 0
                guard SecRandomCopyBytes(kSecRandomDefault, 1, &byte) == errSecSuccess else { throw failure }
                if byte < 248 { bytes.append(alphabet[Int(byte) % alphabet.count]) }
            }
            key = Data(bytes)
        }
        guard key.count == 16, key.allSatisfy({ alphabet.contains($0) }) else { throw failure }
        let first = try aes(data, key: Data("0CoJUm6Qyw8W8jud".utf8)).base64EncodedString()
        let params = try aes(Data(first.utf8), key: key).base64EncodedString()
        // 系统 Security 实现无填充 RSA 模幂，不把账号授权交给洛雪 JavaScript 运行时。
        let modulus = "00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7"
        let pairs = stride(from: 0, to: modulus.count, by: 2).map { offset -> UInt8 in
            let start = modulus.index(modulus.startIndex, offsetBy: offset)
            return UInt8(modulus[start..<modulus.index(start, offsetBy: 2)], radix: 16)!
        }
        let der = Data([0x30, 0x81, 0x89, 0x02, 0x81, 0x81] + pairs + [0x02, 0x03, 0x01, 0x00, 0x01])
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                       kSecAttrKeyClass as String: kSecAttrKeyClassPublic, kSecAttrKeySizeInBits as String: 1024]
        guard let rsa = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil),
              SecKeyIsAlgorithmSupported(rsa, .encrypt, .rsaEncryptionRaw) else { throw failure }
        let input = Data(repeating: 0, count: 112) + Data(key.reversed())
        guard let encrypted = SecKeyCreateEncryptedData(rsa, .rsaEncryptionRaw, input as CFData, nil) as Data?, encrypted.count == 128 else { throw failure }
        return .init(params: params, encSecKey: encrypted.map { String(format: "%02x", $0) }.joined())
    }

    static func form(_ encrypted: Encrypted) -> Data {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let params = encrypted.params.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return Data("params=\(params)&encSecKey=\(encrypted.encSecKey)".utf8)
    }

    private static var failure: PlayerIssue { PlayerIssue("网易云请求加密失败，请稍后重试。") }
    private static func aes(_ data: Data, key: Data) throws -> Data {
        guard key.count == kCCKeySizeAES128 else { throw failure }
        let iv = Data("0102030405060708".utf8), capacity = data.count + kCCBlockSizeAES128
        var output = Data(count: capacity), written = 0
        let status = output.withUnsafeMutableBytes { dest in
            data.withUnsafeBytes { src in key.withUnsafeBytes { key in iv.withUnsafeBytes { iv in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        key.baseAddress, kCCKeySizeAES128, iv.baseAddress, src.baseAddress, data.count,
                        dest.baseAddress, capacity, &written)
            } } }
        }
        guard status == kCCSuccess else { throw failure }
        return Data(output.prefix(written))
    }
}

struct NeteaseRecommendationsAPI {
    typealias Object = [String: Any]
    enum Endpoint: String {
        case qrKey = "/weapi/login/qrcode/unikey"
        case qrCheck = "/weapi/login/qrcode/client/login"
        case profile = "/weapi/w/nuser/account/get"
        case daily = "/weapi/v3/discovery/recommend/songs"
        case fm = "/weapi/v1/radio/get"
        case resources = "/weapi/v1/discovery/recommend/resource"
        case playlists = "/weapi/user/playlist"
        case detail = "/weapi/v6/playlist/detail"
    }
    enum QRStatus {
        case waiting, scanned, expired, authorized(NeteaseCredential)
    }
    struct Collection {
        let title, detail: String
        let tracks: [Track]
    }
    struct MyPlaylist: Identifiable, Equatable {
        let id, title, creator: String
        let createdByMe: Bool
        let songCount: Int?
    }
    struct MyPlaylistPage {
        let items: [MyPlaylist]
        let nextOffset: Int?
    }
    struct MyPlaylistDetail {
        let id, title: String
        // 原始位置用于翻页；展示与播放曲目另外按稳定 ID 去重。
        let songIDs: [String]
    }
    static let myPlaylistPageSize = 50
    static let maximumMyPlaylistOffset = 100_000
    private static let transport = Web.session(allowsRedirects: false)
    private let session: URLSession
    init(session: URLSession? = nil) { self.session = session ?? Self.transport }

    static func request(_ endpoint: Endpoint, fields: Object = [:], credential: NeteaseCredential? = nil) throws -> URLRequest {
        var fields = fields; fields["csrf_token"] = credential?.csrf ?? ""
        let encrypted = try NeteaseWeAPI.encrypt(JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]))
        var request = URLRequest(url: URL(string: "https://music.163.com\(endpoint.rawValue)")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"; request.httpBody = NeteaseWeAPI.form(encrypted)
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Origin")
        request.setValue(credential?.cookie, forHTTPHeaderField: "Cookie")
        return request
    }

    private func post(_ endpoint: Endpoint, _ fields: Object = [:], _ credential: NeteaseCredential? = nil) async throws -> (Object, HTTPURLResponse) {
        let (data, response) = try await Web.read(Self.request(endpoint, fields: fields, credential: credential), using: session) { http in
            if [301, 401].contains(http.statusCode) { throw NeteaseAccountError.expired }
            guard http.statusCode == 200, http.url?.scheme == "https", http.url?.host == "music.163.com",
                  http.url?.path == endpoint.rawValue else { throw PlayerIssue("网易云请求失败（HTTP \(http.statusCode)），请稍后重试。") }
        }
        try Task.checkCancellation()
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object else { throw PlayerIssue("网易云返回了无法识别的数据。") }
        if [301, 401].contains(root["code"] as? Int ?? 0) { throw NeteaseAccountError.expired }
        return (root, response)
    }

    func qrKey() async throws -> String {
        let (root, _) = try await post(.qrKey, ["type": 1])
        guard root["code"] as? Int == 200, let key = root["unikey"] as? String,
              !key.isEmpty, key.utf8.count <= 512, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw PlayerIssue("无法生成网易云登录二维码，请重试。") }
        return key
    }

    func checkQR(_ key: String) async throws -> QRStatus {
        let (root, response) = try await post(.qrCheck, ["key": key, "type": 1])
        switch root["code"] as? Int {
        case 800: return .expired
        case 801: return .waiting
        case 802: return .scanned
        case 803:
            var headers: [String: String] = [:]
            for (name, value) in response.allHeaderFields { headers[String(describing: name)] = String(describing: value) }
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: response.url!)
                .filter { NeteaseCredential.names.contains($0.name) }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            return .authorized(try NeteaseCredential(cookies + "; " + (root["cookie"] as? String ?? "")))
        default: throw PlayerIssue("暂时无法确认扫码状态，请重试。")
        }
    }

    func profile(_ credential: NeteaseCredential) async throws -> NeteaseProfile {
        let (root, _) = try await post(.profile, [:], credential)
        guard root["code"] as? Int == 200, let row = root["profile"] as? Object,
              let id = validID(row["userId"]), let nickname = row["nickname"] as? String,
              !nickname.isEmpty else { throw NeteaseAccountError.expired }
        return .init(id: id, nickname: String(nickname.prefix(100)))
    }

    func myPlaylists(credential: NeteaseCredential, profile: NeteaseProfile, offset: Int) async throws -> MyPlaylistPage {
        guard validID(profile.id) != nil else { throw Self.myPlaylistFailure }
        try Self.checkMyPlaylistOffset(offset)
        let (root, _) = try await post(.playlists, ["uid": profile.id, "offset": offset,
                                                  "limit": Self.myPlaylistPageSize, "includeVideo": false], credential)
        return try Self.myPlaylistPage(root, userID: profile.id, offset: offset)
    }

    func myPlaylistDetail(_ id: String, credential: NeteaseCredential) async throws -> MyPlaylistDetail {
        guard validID(id) != nil else { throw Self.myPlaylistFailure }
        let (root, _) = try await post(.detail, ["id": id, "n": 1, "s": 0], credential)
        return try Self.myPlaylistDetail(root, id: id)
    }

    static func myPlaylistSongsRequest(_ ids: [String], credential: NeteaseCredential) throws -> URLRequest {
        guard !ids.isEmpty, ids.count <= myPlaylistPageSize, ids.allSatisfy({ validID($0) != nil }) else { throw myPlaylistFailure }
        var seen = Set<String>()
        let unique = ids.filter { seen.insert($0).inserted }
        var parts = URLComponents(string: "https://music.163.com/api/song/detail/")!
        parts.queryItems = [.init(name: "ids", value: "[\(unique.joined(separator: ","))]")]
        guard let url = parts.url else { throw myPlaylistFailure }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Origin")
        request.setValue(credential.cookie, forHTTPHeaderField: "Cookie")
        return request
    }

    func myPlaylistSongs(_ ids: [String], credential: NeteaseCredential) async throws -> [Track] {
        if ids.isEmpty { return [] }
        let request = try Self.myPlaylistSongsRequest(ids, credential: credential)
        let (data, _) = try await Web.read(request, using: session) { http in
            if [301, 401].contains(http.statusCode) { throw NeteaseAccountError.expired }
            guard http.statusCode == 200, http.url?.scheme == "https", http.url?.host == "music.163.com",
                  http.url?.path == "/api/song/detail/" else { throw Self.myPlaylistFailure }
        }
        try Task.checkCancellation()
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object else { throw Self.myPlaylistFailure }
        return try Self.myPlaylistSongs(root, ids: ids)
    }

    static func myPlaylistPage(_ root: Object, userID: String, offset: Int) throws -> MyPlaylistPage {
        try checkMyPlaylistOffset(offset)
        try checkMyPlaylistResponse(root)
        guard validID(userID) != nil, let rows = root["playlist"] as? [Object],
              let more = root["more"] as? NSNumber, CFGetTypeID(more) == CFBooleanGetTypeID(),
              !more.boolValue || !rows.isEmpty else { throw myPlaylistFailure }
        var seen = Set<String>(), items: [MyPlaylist] = []
        for row in rows {
            let creator = row["creator"] as? Object
            guard let id = validID(row["id"]), let owner = validID(creator?["userId"] ?? row["userId"]) else { throw myPlaylistFailure }
            let title = String((row["name"] as? String ?? "未命名歌单").prefix(200))
            let count = nonnegativeCount(row["trackCount"])
            guard row["trackCount"] == nil || count != nil else { throw myPlaylistFailure }
            if seen.insert(id).inserted {
                items.append(.init(id: id, title: title.isEmpty ? "未命名歌单" : title,
                                   creator: String((creator?["nickname"] as? String ?? "").prefix(100)),
                                   createdByMe: owner == userID, songCount: count))
            }
        }
        // 首屏可能额外附送「我喜欢的音乐」，不能用返回数或去重后数量推进游标。
        return .init(items: items, nextOffset: more.boolValue ? offset + myPlaylistPageSize : nil)
    }

    static func myPlaylistDetail(_ root: Object, id: String) throws -> MyPlaylistDetail {
        try checkMyPlaylistResponse(root)
        guard validID(id) != nil, let playlist = root["playlist"] as? Object, validID(playlist["id"]) == id,
              let rows = playlist["trackIds"] as? [Object], rows.count <= 100_000 else { throw myPlaylistFailure }
        let count = nonnegativeCount(playlist["trackCount"])
        guard playlist["trackCount"] == nil || count != nil, (count ?? rows.count) <= rows.count else { throw myPlaylistFailure }
        let ids = try rows.map { row -> String in
            guard let id = validID(row["id"]) else { throw myPlaylistFailure }; return id
        }
        return .init(id: id, title: String((playlist["name"] as? String ?? "我的歌单").prefix(200)), songIDs: ids)
    }

    static func myPlaylistSongs(_ root: Object, ids: [String]) throws -> [Track] {
        try checkMyPlaylistResponse(root)
        guard ids.count <= myPlaylistPageSize, ids.allSatisfy({ validID($0) != nil }),
              let rows = root["songs"] as? [Object] else { throw myPlaylistFailure }
        let expected = Set(ids), songs = tracks(rows.filter { validID($0["id"]).map { expected.contains($0) } ?? false })
        let byID = Dictionary(uniqueKeysWithValues: songs.map { ($0.sourceId, $0) })
        guard expected.allSatisfy({ byID[$0] != nil }) else { throw myPlaylistFailure }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }.compactMap { byID[$0] }
    }

    private static var myPlaylistFailure: PlayerIssue { PlayerIssue("网易云账号歌单数据不完整或暂不可用，请稍后重试。") }
    private static func checkMyPlaylistResponse(_ root: Object) throws {
        if [301, 401].contains(root["code"] as? Int ?? 0) { throw NeteaseAccountError.expired }
        guard root["code"] as? Int == 200 else { throw myPlaylistFailure }
    }
    private static func checkMyPlaylistOffset(_ offset: Int) throws {
        guard (0...maximumMyPlaylistOffset).contains(offset), offset.isMultiple(of: myPlaylistPageSize) else { throw myPlaylistFailure }
    }
    private static func nonnegativeCount(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let count = Int(number.stringValue), count >= 0 else { return nil }
        return count
    }

    func collection(_ tab: NeteaseRecommendationTab, credential: NeteaseCredential, profile: NeteaseProfile) async throws -> Collection {
        switch tab {
        case .daily, .fm:
            let (root, _) = try await post(tab == .daily ? .daily : .fm, ["offset": 0, "total": true, "limit": 30], credential)
            return .init(title: tab.title, detail: tab == .fm ? "刷新获取下一批歌曲，不会替换正在播放的队列。" : "根据你的网易云音乐口味每日更新。", tracks: try Self.songs(root, tab: tab))
        case .radar:
            let (root, _) = try await post(.resources, [:], credential)
            guard root["code"] as? Int == 200, let rows = root["recommend"] as? [Object] else { throw PlayerIssue("私人雷达加载失败，请稍后重试。") }
            var radar = Self.radar(in: rows)
            if radar == nil {
                let (playlists, _) = try await post(.playlists, ["uid": profile.id, "offset": 0, "limit": 100], credential)
                if let rows = playlists["playlist"] as? [Object] { radar = Self.radar(in: rows) }
            }
            guard let radar, let id = validID(radar["id"]) else {
                throw PlayerIssue("当前账号暂未找到私人雷达，可先收听每日推荐或私人漫游。")
            }
            let (detail, _) = try await post(.detail, ["id": id, "n": 1000, "s": 0], credential)
            guard detail["code"] as? Int == 200, let playlist = detail["playlist"] as? Object,
                  validID(playlist["id"]) == id, let rows = playlist["tracks"] as? [Object] else { throw PlayerIssue("私人雷达歌单暂时无法读取。") }
            let title = String((playlist["name"] as? String ?? "私人雷达").prefix(100))
            let total = playlist["trackCount"] as? Int ?? rows.count
            let tracks = Self.tracks(rows)
            return .init(title: title, detail: total > rows.count ? "已载入 \(tracks.count) 首；暂仅展示上游返回的曲目。" : "根据你的音乐口味定制。", tracks: tracks)
        }
    }

    static func songs(_ root: Object, tab: NeteaseRecommendationTab) throws -> [Track] {
        guard root["code"] as? Int == 200 else { throw PlayerIssue("网易云推荐暂不可用，请稍后重试。") }
        let data = root["data"] as? Object
        let rows: [Object]?
        switch tab {
        case .daily: rows = data?["dailySongs"] as? [Object] ?? root["recommend"] as? [Object]
        case .fm: rows = root["data"] as? [Object] ?? data?["songs"] as? [Object] ?? root["songs"] as? [Object]
        case .radar: rows = nil
        }
        guard let rows else { throw PlayerIssue("网易云推荐缺少歌曲列表，请稍后重试。") }
        return tracks(rows)
    }

    private static func tracks(_ rows: [Object]) -> [Track] {
        var seen = Set<String>()
        return rows.prefix(1000).compactMap { row -> Track? in
            let song = row["songInfo"] as? Object ?? row["song"] as? Object ?? row
            guard let id = validID(song["id"]), seen.insert(id).inserted,
                  var track = NeteaseCatalog.track(from: song) else { return nil }
            // 只给既有音源传普通网易云元数据；授权和推荐响应从不进入 sourceData。
            if var info = track.sourceData {
                let album = (song["al"] ?? song["album"]) as? Object
                let artwork = (album?["picUrl"] as? String).flatMap(Self.publicArtwork)
                let old = info.meta
                info = MusicInfo(id: info.id, songmid: info.songmid, name: info.name, singer: info.singer, source: info.source, interval: info.interval,
                                 musicId: info.musicId, meta: .init(songId: old.songId, albumName: old.albumName, albumId: validID(old.albumId),
                                                                 qualitys: old.qualitys, _qualitys: old._qualitys, picUrl: artwork?.absoluteString))
                track = Track(source: track.source, sourceId: track.sourceId, title: track.title, artist: track.artist, seconds: track.seconds, sourceData: info)
            }
            return track
        }
    }

    private static func publicArtwork(_ text: String) -> URL? {
        guard let url = PublicCharts.artworkURL(text, platform: .netease),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // 封面只保留公开图片与已知尺寸参数，拒绝可能携带私有授权的任意查询字段。
        if let query = parts.queryItems, !query.isEmpty {
            guard query.count == 1, query[0].name == "param", let size = query[0].value,
                  size.range(of: "^[0-9]{1,4}y[0-9]{1,4}$", options: .regularExpression) != nil else { return nil }
        }
        return url
    }

    private static func radar(in rows: [Object]) -> Object? {
        rows.first { ($0["name"] as? String)?.contains("私人雷达") == true && validID($0["id"]) != nil }
    }
}

private func validID(_ value: Any?) -> String? {
    guard let id = PlaylistSearch.text(value), PublicPlaylistImport.isID(id), id.contains(where: { $0 != "0" }) else { return nil }
    return id
}

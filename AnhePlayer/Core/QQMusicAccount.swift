import Combine
import Foundation
import Security

// 账号凭据与普通目录/洛雪曲目完全隔离；只允许下列固定的官方 HTTPS 入口。
enum QQMusicOfficial {
    static let entry = URL(string: "https://y.qq.com/n/ryqq_v2/profile/")!
    static let profilePath = "/rsc/fcgi-bin/fcg_get_profile_homepage.fcg"
    static let createdPath = "/rsc/fcgi-bin/fcg_user_created_diss"
    static let collectedPath = "/fav/fcgi-bin/fcg_get_profile_order_asset.fcg"
    static let musicuPath = "/cgi-bin/musicu.fcg"
    static let profileURLs = ["c.y.qq.com", "c6.y.qq.com"].map { URL(string: "https://\($0)\(profilePath)")! }
    static let musicuURLs = ["u.y.qq.com", "u6.y.qq.com"].map { URL(string: "https://\($0)\(musicuPath)")! }
    static let apiURLs = profileURLs + musicuURLs + [createdPath, collectedPath].flatMap { path in
        ["c.y.qq.com", "c6.y.qq.com"].map { URL(string: "https://\($0)\(path)")! }
    }
    static let cookieProbes = [entry, URL(string: "https://y.qq.com/")!,
                               URL(string: "https://y.qq.com/portal/wx_redirect.html")!] + apiURLs
    static let navigationHosts: Set<String> = [
        "y.qq.com", "c.y.qq.com", "c6.y.qq.com", "u.y.qq.com", "u6.y.qq.com", "i.y.qq.com",
        "graph.qq.com", "xui.ptlogin2.qq.com", "ssl.ptlogin2.qq.com", "ssl.ptlogin2.graph.qq.com",
        "ptlogin2.qq.com", "open.weixin.qq.com", "login.weixin.qq.com"
    ]
    static let cookieNames = ["qqmusic_key", "qm_keyst", "qqmusic_uin", "uin", "p_uin", "wxuin", "login_type", "tmeLoginType"]
    static let cookieDomains: Set<String> = ["qq.com", "y.qq.com", "c.y.qq.com", "c6.y.qq.com", "u.y.qq.com", "u6.y.qq.com"]

    static func allowsNavigation(_ url: URL?) -> Bool {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.scheme?.lowercased() == "https" && parts.user == nil && parts.password == nil &&
            (parts.port == nil || parts.port == 443) && navigationHosts.contains(parts.host?.lowercased() ?? "")
    }

    static func uid(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "o" || value.first == "O" { value.removeFirst() }
        value = String(value.drop(while: { $0 == "0" }))
        return (5...19).contains(value.count) && value.utf8.allSatisfy { (48...57).contains($0) } ? value : nil
    }

    static func text(_ object: [String: Any], _ keys: String...) -> String {
        for key in keys {
            if let value = object[key] as? String, !value.isEmpty { return value }
            if let value = object[key] as? NSNumber { return value.stringValue }
        }
        return ""
    }
}

enum QQMusicAccountError: Error, LocalizedError {
    case missingSession, expired, identity, response, rejected, changed, keychain, permission
    var errorDescription: String? {
        switch self {
        case .missingSession: return "尚未检测到可核验的 QQ 音乐会话，请先在官方网页完成本人授权。"
        case .expired: return "QQ 音乐登录已失效，请重新授权。"
        case .identity: return "QQ 音乐未能证明这是本次登录的本人账号，请重新登录。"
        case .response: return "官方接口未返回可验证的数据，本次不能确认登录成功。"
        case .rejected: return "QQ 音乐未接受本次请求，请稍后重试。"
        case .changed: return "网页会话已变化，本次验证已作废，请重新验证。"
        case .keychain: return "未能访问本机钥匙串，请解锁设备后重试。"
        case .permission: return "官方未提供该内容的访问权限，不能读取或以公开内容替代。"
        }
    }
    static func message(_ error: Error) -> String {
        (error as? QQMusicAccountError)?.errorDescription ?? "无法连接 QQ 音乐官方服务，请检查网络后重试。"
    }
}

// 每个地址分别选取适用的音乐 Cookie，绝不把不同地址的字段拼成一份凭据。
// 本结构不接受粘贴、脚本或外部客户端输入；调用者只应使用本页非持久 WKWebView 的快照。
struct QQMusicCredential: Codable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    private let headers: [String: String]
    let uid: String
    let loginType: Int
    private let key: String
    var description: String { "QQMusicCredential(redacted)" }
    var debugDescription: String { description }
    var csrf: Int {
        var hash: UInt32 = 5381
        for unit in key.utf16 { hash = (hash &* 33) &+ UInt32(unit) }
        return Int(hash & 0x7fff_ffff)
    }

    private struct Identity: Equatable { let uid: String; let type: Int; let key: String }
    private static func identity(_ header: String) -> Identity? {
        guard header.utf8.count <= 32_768 else { return nil }
        var values: [String: String] = [:]
        for field in header.split(separator: ";") {
            let pair = field.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { return nil }
            let name = String(pair[0]), value = String(pair[1])
            guard QQMusicOfficial.cookieNames.contains(name), values[name] == nil,
                  !value.isEmpty, value.utf8.allSatisfy({ (33...126).contains($0) && $0 != 59 }) else { return nil }
            values[name] = value
        }
        guard let key = values["qqmusic_key"] ?? values["qm_keyst"], key.utf8.count <= 8192 else { return nil }
        if let alias = values["qm_keyst"], let primary = values["qqmusic_key"], alias != primary { return nil }
        // 官网 login_type 与接口 tmeLoginType 的 QQ/微信取值相反。
        let type: Int
        if let explicit = values["tmeLoginType"], ["1", "2"].contains(explicit) { type = Int(explicit)! }
        else if values["login_type"] == "1" { type = 2 }
        else if values["login_type"] == "2" { type = 1 }
        else { type = values["wxuin"] != nil && values["qqmusic_uin"] == nil ? 1 : 2 }
        if let webType = values["login_type"], ["1", "2"].contains(webType),
           type != (webType == "1" ? 2 : 1) { return nil }
        let names = type == 1 ? ["wxuin", "uin", "qqmusic_uin", "p_uin"] : ["qqmusic_uin", "uin", "p_uin"]
        guard let uid = names.compactMap({ values[$0].flatMap(QQMusicOfficial.uid) }).first else { return nil }
        guard names.compactMap({ values[$0].flatMap(QQMusicOfficial.uid) }).allSatisfy({ $0 == uid }) else { return nil }
        return Identity(uid: uid, type: type, key: key)
    }

    static func candidates(cookies: [HTTPCookie], now: Date = Date()) -> [Self] {
        // 先过滤来源与名称，才读取值；不保留 ptlogin、微信或其他域的票据。
        let allowed = cookies.filter {
            QQMusicOfficial.cookieDomains.contains($0.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))) &&
            QQMusicOfficial.cookieNames.contains($0.name) && ($0.expiresDate == nil || $0.expiresDate! > now)
        }
        var snapshots: [String: String] = [:]
        for url in QQMusicOfficial.cookieProbes {
            let host = url.host!, path = url.path.isEmpty ? "/" : url.path
            let matching = allowed.filter { cookie in
                let domain = cookie.domain.lowercased()
                let base = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
                let hostMatches = host == base || (domain.hasPrefix(".") && host.hasSuffix("." + base))
                let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
                let pathMatches = path == cookiePath || (path.hasPrefix(cookiePath) &&
                    (cookiePath.hasSuffix("/") || path.dropFirst(cookiePath.count).first == "/"))
                return hostMatches && pathMatches
            }
            var fields: [String] = [], ambiguous = false
            for name in QQMusicOfficial.cookieNames {
                let choices = matching.filter { $0.name == name }.sorted { $0.path.count > $1.path.count }
                guard let chosen = choices.first else { continue }
                if choices.contains(where: { $0.path.count == chosen.path.count && $0.value != chosen.value }) {
                    ambiguous = true; break
                }
                fields.append("\(name)=\(chosen.value)")
            }
            let header = fields.joined(separator: "; ")
            if !ambiguous, identity(header) != nil { snapshots[url.absoluteString] = header }
        }
        var results: [Self] = []
        // 只有能在本人核验地址独立组成会话的候选才有资格参与验证。
        for url in QQMusicOfficial.profileURLs {
            guard let header = snapshots[url.absoluteString], let id = identity(header) else { continue }
            // 官网换号时不同地址可能短暂保留两个人的会话；全部收敛前一律不保存旧账号。
            guard snapshots.values.allSatisfy({ identity($0) == id }) else { continue }
            let matching = snapshots.filter { identity($0.value) == id }
            let candidate = Self(headers: matching, uid: id.uid, loginType: id.type, key: id.key)
            if !results.contains(candidate) { results.append(candidate) }
        }
        return results
    }

    func header(for url: URL) throws -> String {
        guard QQMusicOfficial.apiURLs.contains(url), let header = headers[url.absoluteString],
              Self.identity(header) == Identity(uid: uid, type: loginType, key: key) else { throw QQMusicAccountError.missingSession }
        return header
    }
    func endpoint(in urls: [URL]) throws -> URL {
        guard let url = urls.first(where: { (try? header(for: $0)) != nil }) else { throw QQMusicAccountError.missingSession }
        return url
    }
    func validateStored() throws {
        guard headers.keys.allSatisfy({ key in QQMusicOfficial.cookieProbes.contains { $0.absoluteString == key } }),
              headers.values.allSatisfy({ Self.identity($0) == Identity(uid: uid, type: loginType, key: key) }) else {
            throw QQMusicAccountError.response
        }
        _ = try endpoint(in: QQMusicOfficial.profileURLs)
    }
}

private struct QQMusicKeychain {
    private var record: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "cc.loc.anheplayer.ios.qqmusic",
         kSecAttrAccount as String: "official-web-session-v1", kSecAttrSynchronizable as String: false]
    }
    func load() throws -> QQMusicCredential? {
        var query = record, result: CFTypeRef?
        query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, data.count <= 256_000,
              let candidate = try? JSONDecoder().decode(QQMusicCredential.self, from: data) else { throw QQMusicAccountError.keychain }
        try candidate.validateStored()
        return candidate
    }
    func save(_ candidate: QQMusicCredential) throws {
        try candidate.validateStored()
        let data = try JSONEncoder().encode(candidate)
        guard data.count <= 256_000 else { throw QQMusicAccountError.keychain }
        let changes: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var item = record; changes.forEach { item[$0.key] = $0.value }
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecSuccess { return }
        guard status == errSecDuplicateItem,
              SecItemUpdate(record as CFDictionary, changes as CFDictionary) == errSecSuccess else { throw QQMusicAccountError.keychain }
    }
    func remove() throws {
        let status = SecItemDelete(record as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw QQMusicAccountError.keychain }
    }
}

struct QQMusicProfile { let uid: String; let nickname: String }
struct QQMusicPlaylist: Identifiable, Equatable {
    let id: String
    let title: String
    let creator: String
    let songCount: Int?
}
struct QQMusicPlaylistPage { let items: [QQMusicPlaylist]; let nextOffset: Int? }
struct QQMusicTrackPage { let title: String; let tracks: [Track]; let nextOffset: Int? }

struct QQMusicAccountAPI {
    typealias Object = [String: Any]
    private static let transport = Web.session(allowsRedirects: false, resourceTimeout: 18)
    static let pageSize = 30

    // 没有 Cookie、HTTP 200、昵称或公开资料的捷径；先请求固定 userid=0。
    func profile(_ credential: QQMusicCredential) async throws -> QQMusicProfile {
        let current = try await creator(credential, userID: "0")
        if try !matchesNumericID(current, expected: credential.uid) {
            guard let marker = marker(current) else { throw QQMusicAccountError.response }
            let matched = try await creator(credential, userID: credential.uid)
            _ = try matchesNumericID(matched, expected: credential.uid)
            guard marker == self.marker(matched) else { throw QQMusicAccountError.identity }
        }
        let nickname = MusicText.display(QQMusicOfficial.text(current, "nick", "nickname"))
        return QQMusicProfile(uid: credential.uid, nickname: nickname.isEmpty ? "QQ 音乐用户" : String(nickname.prefix(100)))
    }

    private func creator(_ credential: QQMusicCredential, userID: String) async throws -> Object {
        let url = try credential.endpoint(in: QQMusicOfficial.profileURLs)
        let root = try await fetch(url, credential: credential, query: [
            "format": "json", "ct": "24", "cid": "205360838", "userid": userID, "hostUin": "0",
            "reqfrom": "1", "reqtype": "0", "needNewCode": "0", "g_tk": String(credential.csrf),
            "g_tk_new_20200303": String(credential.csrf)
        ])
        try checkCode(root)
        guard let data = root["data"] as? Object, let creator = data["creator"] as? Object else { throw QQMusicAccountError.response }
        guard ["1", "true"].contains(QQMusicOfficial.text(creator, "ishost")) else { throw QQMusicAccountError.identity }
        return creator
    }
    private func matchesNumericID(_ creator: Object, expected: String) throws -> Bool {
        var ids: [String] = []
        for key in ["uin", "uin_web"] {
            let raw = QQMusicOfficial.text(creator, key).trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty || raw.utf8.allSatisfy({ $0 == 48 }) { continue }
            guard let id = QQMusicOfficial.uid(raw) else { throw QQMusicAccountError.response }
            ids.append(id)
        }
        guard !ids.contains(where: { $0 != expected }) else { throw QQMusicAccountError.identity }
        return !ids.isEmpty
    }
    private func marker(_ creator: Object) -> String? {
        guard let marker = creator["encrypt_uin"] as? String, (4...256).contains(marker.count),
              marker.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return marker
    }

    func recommendations(_ credential: QQMusicCredential) async throws -> [Track] {
        let data = try await musicu(credential, module: "music.radioProxy.MbTrackRadioSvr", method: "get_radio_track", param: [
            "id": 99, "num": 20, "from": 0, "scene": 0, "song_ids": [String]()
        ])
        return try tracks(data, field: "tracks")
    }
    func playlists(_ credential: QQMusicCredential, collected: Bool, offset: Int) async throws -> QQMusicPlaylistPage {
        guard (0...100_000).contains(offset) else { throw QQMusicAccountError.response }
        let path = collected ? QQMusicOfficial.collectedPath : QQMusicOfficial.createdPath
        let url = try credential.endpoint(in: QQMusicOfficial.apiURLs.filter { $0.path == path })
        var query = ["format": "json", "outCharset": "utf-8", "g_tk": String(credential.csrf),
                     "g_tk_new_20200303": String(credential.csrf), "sin": String(offset)]
        if collected {
            query.merge(["ct": "20", "cid": "205360956", "userid": credential.uid, "reqtype": "3",
                         "ein": String(offset + Self.pageSize - 1)]) { _, new in new }
        } else {
            query.merge(["hostuin": credential.uid, "size": String(Self.pageSize + 1)]) { _, new in new }
        }
        let root = try await fetch(url, credential: credential, query: query)
        try checkCode(root)
        guard let data = root["data"] as? Object, let rows = data[collected ? "cdlist" : "disslist"] as? [Object] else {
            throw QQMusicAccountError.response
        }
        let total = Int(QQMusicOfficial.text(data, collected ? "totaldiss" : "totoal", "total"))
        if rows.isEmpty, let total, offset < total { throw QQMusicAccountError.response }
        let consumed = min(rows.count, Self.pageSize)
        var seen = Set<String>()
        let items = rows.prefix(consumed).compactMap { row -> QQMusicPlaylist? in
            let id = QQMusicOfficial.text(row, "dissid", "tid")
            guard validPlaylistID(id), seen.insert(id).inserted else { return nil }
            let title = MusicText.display(QQMusicOfficial.text(row, "dissname", "diss_name", "title", "name"))
            let creator = (row["creator"] as? Object).map { QQMusicOfficial.text($0, "name", "nick") } ?? QQMusicOfficial.text(row, "nickname")
            let count = Int(QQMusicOfficial.text(row, "songnum", "song_cnt", "song_num"))
            return .init(id: id, title: title.isEmpty ? "未命名歌单" : String(title.prefix(200)),
                         creator: String(MusicText.display(creator).prefix(100)), songCount: count.flatMap { $0 >= 0 ? $0 : nil })
        }
        let next = offset + consumed
        let more = total.map { next < $0 } ?? (collected ? rows.count >= Self.pageSize : rows.count > Self.pageSize)
        return .init(items: items, nextOffset: consumed > 0 && more ? next : nil)
    }
    func playlistTracks(_ credential: QQMusicCredential, id: String, offset: Int) async throws -> QQMusicTrackPage {
        guard validPlaylistID(id), let numeric = Int64(id), (0...100_000).contains(offset) else { throw QQMusicAccountError.response }
        let data = try await musicu(credential, module: "music.srfDissInfo.aiDissInfo", method: "uniform_get_Dissinfo", param: [
            "disstid": numeric, "song_begin": offset, "song_num": Self.pageSize, "ctx": 1, "userinfo": 1, "tag": 1, "orderlist": 1
        ])
        if data["code"] != nil { try checkCode(data) }
        let info = data["dirinfo"] as? Object ?? [:]
        let reported = QQMusicOfficial.text(info, "id", "disstid", "tid")
        if validPlaylistID(reported), reported != id { throw QQMusicAccountError.identity }
        guard let rows = data["songlist"] as? [Object] else { throw QQMusicAccountError.response }
        let parsed = try tracks(data, field: "songlist")
        let total = Int(QQMusicOfficial.text(data, "total_song_num")) ?? Int(QQMusicOfficial.text(info, "songnum"))
        let more: Bool
        switch QQMusicOfficial.text(data, "hasmore") {
        case "true", "1": more = true
        case "false", "0": more = false
        default: more = total.map { offset + rows.count < $0 } ?? (rows.count >= Self.pageSize)
        }
        if rows.isEmpty && more { throw QQMusicAccountError.response }
        return .init(title: String(MusicText.display(QQMusicOfficial.text(info, "title", "dissname")).prefix(200)),
                     tracks: parsed, nextOffset: more ? offset + rows.count : nil)
    }
    private func validPlaylistID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) } && (Int64(id) ?? 0) > 0
    }
    private func tracks(_ data: Object, field: String) throws -> [Track] {
        guard let rows = data[field] as? [Object] else { throw QQMusicAccountError.response }
        let parsed = rows.compactMap { QQCatalog.track(from: $0["track"] as? Object ?? $0) }
        guard parsed.count == rows.count else { throw QQMusicAccountError.response }
        var seen = Set<String>()
        // QQCatalog 只投影公开曲目字段；原始账号响应绝不进入 MusicInfo、备份或脚本。
        return parsed.filter { seen.insert($0.id).inserted }
    }
    private func musicu(_ credential: QQMusicCredential, module: String, method: String, param: Object) async throws -> Object {
        let url = try credential.endpoint(in: QQMusicOfficial.musicuURLs)
        let body: Object = ["comm": ["ct": 24, "cv": 0, "uin": credential.uid, "tmeLoginType": credential.loginType,
                                     "g_tk": credential.csrf, "g_tk_new_20200303": credential.csrf,
                                     "format": "json", "platform": "yqq.json"],
                            "req_0": ["module": module, "method": method, "param": param]]
        let root = try await fetch(url, credential: credential, body: body)
        try checkCode(root)
        guard let node = root["req_0"] as? Object else { throw QQMusicAccountError.response }
        try checkCode(node)
        guard let data = node["data"] as? Object else { throw QQMusicAccountError.response }
        return data
    }
    private func checkCode(_ object: Object) throws {
        switch QQMusicOfficial.text(object, "code") {
        case "0": return
        case "1000": throw QQMusicAccountError.expired
        case "": throw QQMusicAccountError.response
        default: throw QQMusicAccountError.rejected
        }
    }
    private func fetch(_ endpoint: URL, credential: QQMusicCredential, query: [String: String] = [:], body: Object? = nil) async throws -> Object {
        guard QQMusicOfficial.apiURLs.contains(endpoint) else { throw QQMusicAccountError.permission }
        var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) } }
        guard let url = parts.url else { throw QQMusicAccountError.response }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 16)
        request.setValue(try credential.header(for: endpoint), forHTTPHeaderField: "Cookie")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // 不冒充 Android、QQ 客户端或其他第三方应用身份。
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpMethod = "POST"; request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        let (data, _) = try await Web.read(request, using: Self.transport, limit: 4_000_000) { response in
            guard response.url == url else { throw QQMusicAccountError.rejected }
            if response.statusCode == 401 { throw QQMusicAccountError.expired }
            if response.statusCode == 403 { throw QQMusicAccountError.permission }
            guard (200..<300).contains(response.statusCode) else { throw QQMusicAccountError.rejected }
        }
        try Task.checkCancellation()
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object else { throw QQMusicAccountError.response }
        return root
    }
}

@MainActor
final class QQMusicAccount: ObservableObject {
    @Published private(set) var profile: QQMusicProfile?
    @Published private(set) var sessionID = UUID()
    @Published private(set) var hasSavedLogin = false
    @Published private(set) var verifying = false
    @Published private(set) var problem: String?
    @Published private(set) var recommendations: [Track]?
    @Published private(set) var playlists: [QQMusicPlaylist] = []
    @Published private(set) var nextPlaylistOffset: Int?
    @Published private(set) var loading = false
    @Published private(set) var contentProblem: String?
    private var credential: QQMusicCredential?
    private let api = QQMusicAccountAPI()
    private let store = QQMusicKeychain()
    private var attemptID = UUID()
    private var loadID = UUID()
    private var restored = false
    private var loadedTab: QQMusicTab?

    func restore(force: Bool = false) async {
        guard force || !restored else { return }
        restored = true
        let attempt = UUID(); attemptID = attempt; verifying = true; problem = nil
        defer { if attemptID == attempt { verifying = false } }
        do {
            hasSavedLogin = true
            guard let candidate = try store.load() else { hasSavedLogin = false; return }
            let user = try await api.profile(candidate)
            try Task.checkCancellation()
            guard attempt == attemptID else { return }
            credential = candidate; profile = user; clearContent(); sessionID = UUID()
        } catch {
            guard attempt == attemptID else { return }
            if Task.isCancelled { restored = false; return }
            credential = nil; profile = nil; clearContent()
            problem = QQMusicAccountError.message(error)
        }
    }

    func login(_ candidate: QQMusicCredential, isCurrent: @MainActor () async -> Bool) async throws {
        let attempt = UUID(); attemptID = attempt; verifying = true
        defer { if attemptID == attempt { verifying = false } }
        let user = try await api.profile(candidate)
        try Task.checkCancellation()
        guard attempt == attemptID, await isCurrent() else { throw QQMusicAccountError.changed }
        // 核验前后重读本页会话；跨 await 后再次检查代次，关窗/换号不能提交迟到结果。
        try Task.checkCancellation()
        guard attempt == attemptID else { throw CancellationError() }
        try store.save(candidate)
        credential = candidate; profile = user; hasSavedLogin = true; restored = true
        problem = nil; clearContent(); sessionID = UUID()
    }
    func cancelLogin() { attemptID = UUID(); verifying = false }
    func cancelWork() { cancelLogin(); loadID = UUID(); loading = false; if credential == nil { restored = false } }
    func beginLogin() { cancelWork() }
    func logout() {
        cancelWork(); sessionID = UUID()
        credential = nil; profile = nil; clearContent(); restored = true
        do { try store.remove(); hasSavedLogin = false; problem = nil }
        catch { problem = QQMusicAccountError.message(error) }
    }
    private func clearContent() {
        loadID = UUID(); recommendations = nil; playlists = []; nextPlaylistOffset = nil
        loadedTab = nil; loading = false; contentProblem = nil
    }
    func load(_ tab: QQMusicTab, force: Bool = false, more: Bool = false) async {
        guard let credential, profile != nil, !loading, force || more || loadedTab != tab else { return }
        let offset = more ? nextPlaylistOffset : 0
        guard let offset else { return }
        let request = UUID(), session = sessionID
        loadID = request; loading = true; contentProblem = nil
        defer { if loadID == request { loading = false } }
        do {
            // 防止过期凭据被上游降级为游客推荐；每次读取账号内容前先重新核验当前本人。
            _ = try await api.profile(credential)
            try Task.checkCancellation()
            guard request == loadID, session == sessionID else { return }
            switch tab {
            case .recommendations:
                let tracks = try await api.recommendations(credential)
                try Task.checkCancellation()
                guard request == loadID, session == sessionID else { return }
                recommendations = tracks
            case .created, .collected:
                let page = try await api.playlists(credential, collected: tab == .collected, offset: offset)
                try Task.checkCancellation()
                guard request == loadID, session == sessionID else { return }
                var seen = Set<String>()
                playlists = ((more ? playlists : []) + page.items).filter { seen.insert($0.id).inserted }
                nextPlaylistOffset = page.nextOffset
            }
            loadedTab = tab
        } catch {
            guard !Task.isCancelled, request == loadID, session == sessionID else { return }
            if case QQMusicAccountError.expired = error {
                self.credential = nil; profile = nil; clearContent(); sessionID = UUID()
                problem = QQMusicAccountError.message(error)
            } else { contentProblem = QQMusicAccountError.message(error) }
        }
    }
    func detail(_ id: String, offset: Int, session: UUID) async throws -> QQMusicTrackPage {
        guard session == sessionID, let credential, profile != nil else { throw QQMusicAccountError.changed }
        do {
            _ = try await api.profile(credential)
            try Task.checkCancellation()
            guard session == sessionID else { throw QQMusicAccountError.changed }
            let result = try await api.playlistTracks(credential, id: id, offset: offset)
            try Task.checkCancellation()
            guard session == sessionID else { throw QQMusicAccountError.changed }
            return result
        } catch {
            if !Task.isCancelled, session == sessionID, case QQMusicAccountError.expired = error {
                self.credential = nil; profile = nil; clearContent(); sessionID = UUID()
                problem = QQMusicAccountError.message(error)
            }
            throw error
        }
    }
    func selectTab() {
        loadID = UUID(); loading = false; contentProblem = nil
        playlists = []; nextPlaylistOffset = nil; loadedTab = nil
    }
}

enum QQMusicTab: String, CaseIterable, Identifiable {
    case recommendations = "猜你喜欢", created = "我的歌单", collected = "收藏歌单"
    var id: String { rawValue }
}

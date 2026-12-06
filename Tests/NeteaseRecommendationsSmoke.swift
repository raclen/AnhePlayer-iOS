import Foundation

private final class NeteaseFixture: URLProtocol {
    static var profileCode = 200
    static var qrCode = 801
    static var slowProfile = false
    static var hasRadar = true
    private let lock = NSLock()
    private var stopped = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { lock.lock(); stopped = true; lock.unlock() }

    override func startLoading() {
        guard let url = request.url, url.host == "music.163.com", url.scheme == "https", request.httpMethod == "POST",
              request.value(forHTTPHeaderField: "Origin") == "https://music.163.com",
              request.value(forHTTPHeaderField: "Referer") == "https://music.163.com/",
              request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let body: String
        var headers = ["Content-Type": "application/json"]
        let cookie = request.value(forHTTPHeaderField: "Cookie")
        switch url.path {
        case "/weapi/login/qrcode/unikey":
            precondition(cookie == nil)
            body = #"{"code":200,"unikey":"fixture-qr-key"}"#
        case "/weapi/login/qrcode/client/login":
            precondition(cookie == nil)
            headers["Set-Cookie"] = "MUSIC_U=fixture; Path=/; Secure; HttpOnly"
            body = #"{"code":\#(Self.qrCode)}"#
        case "/weapi/w/nuser/account/get":
            precondition(cookie?.contains("MUSIC_U=") == true)
            body = Self.profileCode == 200 ? #"{"code":200,"profile":{"userId":9007199254740993,"nickname":"测试用户"}}"# : #"{"code":\#(Self.profileCode)}"#
        case "/weapi/v3/discovery/recommend/songs":
            precondition(cookie?.contains("MUSIC_U=") == true)
            body = #"{"code":200,"data":{"dailySongs":[{"id":"002","name":"推荐","ar":[{"name":"甲"}],"al":{"id":3,"name":"专辑","picUrl":"http://p1.music.126.net/cover.jpg"},"dt":12000,"cookie":"must-not-leak"}]}}"#
        case "/weapi/v1/radio/get": body = #"{"code":301}"#
        case "/weapi/v1/discovery/recommend/resource":
            body = Self.hasRadar ? #"{"code":200,"recommend":[{"id":713,"name":"专属私人雷达"}]}"# : #"{"code":200,"recommend":[]}"#
        case "/weapi/user/playlist": body = #"{"code":200,"playlist":[]}"#
        case "/weapi/v6/playlist/detail":
            body = #"{"code":200,"playlist":{"id":713,"name":"专属私人雷达","trackCount":1,"tracks":[{"id":3,"name":"雷达歌曲"}]}}"#
        default: client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        if Self.slowProfile && url.path.hasSuffix("/account/get") {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { self.deliver(body, response) }
        } else { deliver(body, response) }
    }

    private func deliver(_ body: String, _ response: HTTPURLResponse) {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class NeteaseMemoryStore: NeteaseCredentialStore {
    var value: NeteaseCredential?
    var failSave = false, failRemove = false
    func load() throws -> NeteaseCredential? { value }
    func save(_ credential: NeteaseCredential) throws {
        if failSave { throw PlayerIssue("fixture save failure") }; value = credential
    }
    func remove() throws {
        if failRemove { throw PlayerIssue("fixture remove failure") }; value = nil
    }
}

enum NeteaseRecommendationsSmoke {
    @MainActor static func run() async throws {
        let cookie = try NeteaseCredential("unrelated=discard; MUSIC_U=fixture; __csrf=fixture-csrf")
        precondition(cookie.cookie == "MUSIC_U=fixture; __csrf=fixture-csrf" && cookie.csrf == "fixture-csrf")
        for raw in ["", "MUSIC_U=", "MUSIC_U=one\r\nX-Header: value", "MUSIC_U=a; MUSIC_U=b", "MUSIC_U=has space", "MUSIC_U=abc,def", "MUSIC_U=" + String(repeating: "a", count: 9000)] {
            do { _ = try NeteaseCredential(raw); preconditionFailure("无效授权必须拒绝") } catch { }
        }
        // 与 Android 同参数的独立 Node.js AES/RSA 结果比对，不访问真实账号。
        let encrypted = try NeteaseWeAPI.encrypt(Data(#"{"csrf_token":"","type":1}"#.utf8), secret: Data("abcdefghijklmnop".utf8))
        precondition(encrypted.params == "Xq7VamFhKH1OmZhJfUWqvpZ2lC4WFu7MJP4CqlfvuBsescbBLl9zPY4Dt82J5ErB")
        precondition(encrypted.encSecKey == "d15a1683c992095d0c234c19966605c5c5964911268bbeda8cb8d08d834913e59d53b32358903a121b5fca784c1f5ae44951fd02524df58ecc98e52cc7cf8689b42c2e93ddf05b0592512d87f5960467e2f086c018849d76014d323500e30f13ef4cafbb0cf5a66731a3f1776c75ca35d0062dac70a3e33245afabcf47938487")
        let encoded = String(decoding: NeteaseWeAPI.form(.init(params: "a+/=", encSecKey: "123")), as: UTF8.self)
        precondition(encoded == "params=a%2B%2F%3D&encSecKey=123")
        let request = try NeteaseRecommendationsAPI.request(.daily, credential: cookie)
        precondition(request.url?.host == "music.163.com" && request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "Cookie") == cookie.cookie)
        precondition(!String(decoding: request.httpBody!, as: UTF8.self).contains("fixture"))

        let rows = try JSONSerialization.jsonObject(with: Data(#"{"code":200,"data":{"dailySongs":[{"id":9007199254740993,"name":"甲"},{"id":"002","name":"乙"},{"id":"002","name":"重复"},{"id":true,"name":"布尔值不是ID"},{"id":"-1","name":"无效"}]}}"#.utf8)) as! [String: Any]
        let tracks = try NeteaseRecommendationsAPI.songs(rows, tab: .daily)
        precondition(tracks.map(\.sourceId) == ["9007199254740993", "002"] && tracks.allSatisfy { $0.source == "wy" })
        let fm = try NeteaseRecommendationsAPI.songs(["code": 200, "data": [["songInfo": ["id": "003", "name": "漫游"]]]], tab: .fm)
        precondition(fm.first?.sourceId == "003")
        do { _ = try NeteaseRecommendationsAPI.songs(["code": 200], tab: .daily); preconditionFailure("缺失字段不能伪装为空列表") } catch { }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NeteaseFixture.self]; configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let api = NeteaseRecommendationsAPI(session: session)
        let key = try await api.qrKey(); precondition(key == "fixture-qr-key")
        for code in [800, 801, 802, 803] {
            NeteaseFixture.qrCode = code
            switch (code, try await api.checkQR(key)) {
            case (800, .expired), (801, .waiting), (802, .scanned): break
            case (803, .authorized(let value)): precondition(value.cookie == "MUSIC_U=fixture")
            default: preconditionFailure("扫码状态映射错误")
            }
        }
        let store = NeteaseMemoryStore(), account = NeteaseAccount(api: api, store: NeteaseMemoryStore())
        precondition(account.profile == nil && !account.hasSavedLogin)
        let state = NeteaseAccount(api: api, store: store)
        try await state.login(cookie)
        precondition(state.profile?.id == "9007199254740993" && state.hasSavedLogin && store.value == cookie)
        await state.load(.daily)
        let daily = state.collections[.daily]!.tracks
        precondition(daily.count == 1 && daily[0].sourceData?.meta.picUrl == "https://p1.music.126.net/cover.jpg")
        let persisted = String(decoding: try JSONEncoder().encode(daily), as: UTF8.self)
        precondition(!persisted.contains("fixture") && !persisted.contains("must-not-leak") && !persisted.contains("MUSIC_U"))
        await state.load(.radar)
        precondition(state.collections[.radar]?.tracks.first?.sourceId == "3")
        NeteaseFixture.hasRadar = false
        await state.load(.radar, force: true)
        precondition(state.errors[.radar] != nil && state.collections[.radar]?.tracks.first?.sourceId == "3")
        NeteaseFixture.hasRadar = true

        store.failSave = true
        do { try await state.login(NeteaseCredential("MUSIC_U=replacement")); preconditionFailure("存储失败不能替换账号") } catch { }
        precondition(store.value == cookie && state.profile != nil && state.collections[.daily] != nil)
        store.failSave = false; store.failRemove = true
        state.logout(); precondition(store.value == cookie && state.profile != nil)
        store.failRemove = false
        await state.load(.fm)
        precondition(state.expired && state.profile == nil && state.collections.isEmpty && store.value == cookie)
        state.logout(); precondition(store.value == nil && !state.hasSavedLogin && !state.expired)

        // 退出后晚到的验证结果不可重新保存账号；同样验证取消授权不写入钥匙串。
        NeteaseFixture.slowProfile = true
        let pending = Task { try await state.login(cookie) }
        try await Task.sleep(nanoseconds: 30_000_000)
        state.logout()
        do { try await pending.value; preconditionFailure("过期请求必须丢弃") } catch { }
        precondition(store.value == nil && state.profile == nil)
        let cancelled = Task { try await state.login(cookie) }
        try await Task.sleep(nanoseconds: 30_000_000); cancelled.cancel()
        do { try await cancelled.value; preconditionFailure("取消请求必须丢弃") } catch { }
        precondition(store.value == nil && state.profile == nil)
        NeteaseFixture.slowProfile = false
        NeteaseFixture.profileCode = 301
        do { try await state.login(cookie); preconditionFailure("失效授权必须拒绝") } catch is NeteaseAccountError { }
        NeteaseFixture.profileCode = 200
        store.value = cookie
        let restored = NeteaseAccount(api: api, store: store)
        await restored.restore()
        precondition(restored.profile != nil && restored.hasSavedLogin)
        print("网易云推荐：加密向量、扫码状态、授权隔离、推荐映射、私人雷达、账号失效、持久化失败和异步取消检查通过")
    }
}

import Foundation

// 独立非 UI 可执行回归，不接触真实账号，也不改现有 ProtocolSmoke 的入口。
// macOS：与现有协议命令相同编译 Core/*.swift，但仅传入本文件作为 @main。
private final class MyPlaylistsFixture: URLProtocol {
    static let playlistsPath = "/weapi/user/playlist"
    static let detailPath = "/weapi/v6/playlist/detail"
    static let songsPath = "/api/song/detail/"
    static var pages: [[String: Any]] = []
    static var pageIndex = 0
    static var failurePath: String?
    static var failureCode = 500
    static var delayedPath: String?
    static var missingSong = false
    private static let pathsLock = NSLock()
    private static var recordedPaths: [String] = []
    static var paths: [String] {
        pathsLock.lock(); defer { pathsLock.unlock() }; return recordedPaths
    }
    static let songIDs = (1...252).map { String($0) } + ["1", "2"]
    private let lock = NSLock()
    private var stopped = false

    static func reset() {
        pages = [page([row("713", owner: "101"), row("714", owner: "202")], more: true),
                 page([row("713", owner: "101"), row("715", owner: "101")], more: false)]
        pageIndex = 0; failurePath = nil; failureCode = 500
        delayedPath = nil; missingSong = false
        pathsLock.lock(); recordedPaths = []; pathsLock.unlock()
    }
    static func row(_ id: String, owner: String) -> [String: Any] {
        ["id": id, "name": "歌单\(id)", "creator": ["userId": owner, "nickname": "创建者"],
         "trackCount": songIDs.count, "privateResponse": "discard-this-private-field"]
    }
    static func page(_ rows: [[String: Any]], more: Bool) -> [String: Any] {
        ["code": 200, "more": more, "playlist": rows]
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { lock.lock(); stopped = true; lock.unlock() }

    override func startLoading() {
        guard let url = request.url else { preconditionFailure("缺少请求 URL") }
        precondition(url.scheme == "https" && url.host == "music.163.com")
        precondition(request.value(forHTTPHeaderField: "Referer") == "https://music.163.com/")
        precondition(request.value(forHTTPHeaderField: "Origin") == "https://music.163.com")
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        precondition(!request.httpShouldHandleCookies)
        let cookie = request.value(forHTTPHeaderField: "Cookie")!
        precondition(cookie == "MUSIC_U=fixture" || cookie == "MUSIC_U=replacement")
        Self.pathsLock.lock(); Self.recordedPaths.append(url.path); Self.pathsLock.unlock()
        let root: [String: Any]
        if Self.failurePath == url.path { root = ["code": Self.failureCode] }
        else {
            switch url.path {
            case "/weapi/w/nuser/account/get":
                precondition(request.httpMethod == "POST")
                root = ["code": 200, "profile": ["userId": cookie.contains("replacement") ? "202" : "101", "nickname": "测试用户"]]
            case Self.playlistsPath:
                precondition(request.httpMethod == "POST")
                root = Self.pages[min(Self.pageIndex, Self.pages.count - 1)]; Self.pageIndex += 1
            case Self.detailPath:
                precondition(request.httpMethod == "POST")
                root = ["code": 200, "playlist": ["id": "713", "name": "完整账号歌单", "trackCount": Self.songIDs.count,
                                                    "trackIds": Self.songIDs.map { ["id": $0] }]]
            case Self.songsPath:
                precondition(request.httpMethod == "GET")
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
                precondition(query.count == 1 && query[0].name == "ids")
                let numbers = try! JSONSerialization.jsonObject(with: Data(query[0].value!.utf8)) as! [NSNumber]
                let ids = numbers.map(\.stringValue)
                precondition(ids.count <= 50 && Set(ids).count == ids.count)
                let songs: [[String: Any]] = ids.reversed().dropFirst(Self.missingSong ? 1 : 0).map {
                    ["id": $0, "name": "曲目\($0)", "ar": [["name": "歌手"]], "dt": 12000,
                     "al": ["id": "99", "name": "专辑", "picUrl": "https://p1.music.126.net/cover.jpg"],
                     "cookie": "discard-this-private-field", "url": "https://private.invalid/stream"]
                }
                root = ["code": 200, "songs": songs, "privateResponse": "discard-this-private-field"]
            default: preconditionFailure("不能请求热榜、公开歌单、网页或无关域名")
            }
        }
        let body = try! JSONSerialization.data(withJSONObject: root)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        if Self.delayedPath == url.path {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { self.deliver(body, response) }
        } else { deliver(body, response) }
    }
    private func deliver(_ body: Data, _ response: HTTPURLResponse) {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class MyPlaylistsStore: NeteaseCredentialStore {
    var value: NeteaseCredential?
    var failSave = false
    func load() throws -> NeteaseCredential? { value }
    func save(_ credential: NeteaseCredential) throws {
        if failSave { throw PlayerIssue("测试存储失败") }; value = credential
    }
    func remove() throws { value = nil }
}

enum NeteaseMyPlaylistsSmoke {
    typealias API = NeteaseRecommendationsAPI
    static func rejected(_ operation: () throws -> Void) {
        do { try operation(); preconditionFailure("损坏或失效的协议必须拒绝") } catch { }
    }

    @MainActor static func run() async throws {
        MyPlaylistsFixture.reset()
        let large = "9007199254740993"
        let rows: [API.Object] = [MyPlaylistsFixture.row(large, owner: "101"), MyPlaylistsFixture.row("002", owner: "202"), MyPlaylistsFixture.row(large, owner: "101")]
        let page = try API.myPlaylistPage(MyPlaylistsFixture.page(rows, more: true), userID: "101", offset: 0)
        precondition(page.items.map(\.id) == [large, "002"] && page.nextOffset == 50)
        precondition(page.items.map(\.createdByMe) == [true, false])
        let last = try API.myPlaylistPage(MyPlaylistsFixture.page([], more: false), userID: "101", offset: 50)
        precondition(last.nextOffset == nil && last.items.isEmpty)
        let invalidPages: [API.Object] = [["code": 200, "more": true, "playlist": []], ["code": 200, "playlist": rows],
                                 ["code": 200, "more": 1, "playlist": rows], ["code": 200, "more": false, "playlist": [["id": "1"]]],
                                 ["code": 200, "more": false, "playlist": [["id": true, "creator": ["userId": "101"]]]]]
        for root in invalidPages {
            rejected { _ = try API.myPlaylistPage(root, userID: "101", offset: 0) }
        }
        for offset in [-1, 1, 100_050] { rejected { _ = try API.myPlaylistPage(MyPlaylistsFixture.page(rows, more: true), userID: "101", offset: offset) } }
        rejected { _ = try API.myPlaylistDetail(["code": 200, "playlist": ["id": "714", "trackIds": []]], id: "713") }
        rejected { _ = try API.myPlaylistDetail(["code": 200, "playlist": ["id": "713", "trackCount": 2, "trackIds": [["id": "1"]]]], id: "713") }
        rejected { _ = try API.myPlaylistDetail(["code": 200, "playlist": ["id": "713", "trackCount": true, "trackIds": []]], id: "713") }
        rejected { _ = try API.myPlaylistDetail(["code": 200, "playlist": ["id": "713", "trackIds": [["id": false]]]], id: "713") }
        let detail = try API.myPlaylistDetail(["code": 200, "playlist": ["id": "713", "trackIds": [["id": large], ["id": "002"], ["id": large]]]], id: "713")
        precondition(detail.songIDs == [large, "002", large])
        let songs = try API.myPlaylistSongs(["code": 200, "songs": [["id": "002", "name": "乙"], ["id": large, "name": "甲"]]], ids: detail.songIDs)
        precondition(songs.map(\.sourceId) == [large, "002"] && songs.map(\.id) == ["wy_\(large)", "wy_002"])
        rejected { _ = try API.myPlaylistSongs(["code": 200, "songs": [["id": "1", "name": "甲"]]], ids: ["1", "2"]) }
        rejected { _ = try API.myPlaylistSongs(["code": 301], ids: ["1"]) }
        let unsafeCover = try API.myPlaylistSongs(["code": 200, "songs": [["id": "1", "name": "歌曲", "cookie": "MUSIC_U=fixture",
                                    "al": ["id": "invalid-private-id", "picUrl": "https://p1.music.126.net/cover.jpg?cookie=fixture"]]]], ids: ["1"])
        precondition(unsafeCover[0].sourceData?.meta.picUrl == nil && unsafeCover[0].sourceData?.meta.albumId == nil)
        let cookie = try NeteaseCredential("MUSIC_U=fixture; unrelated=discard")
        let request = try API.myPlaylistSongsRequest(["1", "2", "1"], credential: cookie)
        precondition(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "[1,2]")
        rejected { _ = try API.myPlaylistSongsRequest(["https://attacker.invalid"], credential: cookie) }
        rejected { _ = try API.myPlaylistSongsRequest(Array(repeating: "1", count: 51), credential: cookie) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MyPlaylistsFixture.self]
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false; configuration.urlCache = nil
        let transport = URLSession(configuration: configuration)
        defer { transport.invalidateAndCancel() }
        let api = API(session: transport), store = MyPlaylistsStore()
        let state = NeteaseAccount(api: api, store: store)
        await state.loadMyPlaylists()
        await state.loadMyPlaylist("713", session: state.sessionID, version: state.myPlaylistsVersion)
        precondition(MyPlaylistsFixture.paths.isEmpty, "未验证账号不能发起私有请求")
        try await state.login(cookie)
        await state.loadMyPlaylists()
        precondition(state.myPlaylists.count == 2 && state.myPlaylistsNextOffset == 50)
        MyPlaylistsFixture.failurePath = MyPlaylistsFixture.playlistsPath
        await state.loadMyPlaylists()
        precondition(state.myPlaylists.count == 2 && state.myPlaylistsNextOffset == 50 && state.myPlaylistsError != nil)
        MyPlaylistsFixture.failurePath = nil
        await state.loadMyPlaylists()
        precondition(state.myPlaylists.map(\.id) == ["713", "714", "715"] && state.myPlaylistsNextOffset == nil)
        let session = state.sessionID, version = state.myPlaylistsVersion
        let count = MyPlaylistsFixture.paths.count
        await state.loadMyPlaylist("999", session: session, version: version)
        await state.loadMyPlaylist("713", session: UUID(), version: version)
        precondition(MyPlaylistsFixture.paths.count == count, "不在账号列表或旧会话中的歌单不可请求")
        await state.loadMyPlaylist("713", session: session, version: version)
        precondition(state.myPlaylist?.tracks.count == 50 && state.myPlaylist?.nextOffset == 50)
        MyPlaylistsFixture.missingSong = true
        await state.loadMyPlaylist("713", session: session, version: version)
        precondition(state.myPlaylist?.tracks.count == 50 && state.myPlaylist?.nextOffset == 50 && state.myPlaylistError != nil)
        MyPlaylistsFixture.missingSong = false
        await state.loadMyPlaylist("713", session: session, version: version, allRemaining: true)
        precondition(state.myPlaylist?.tracks.map(\.sourceId) == (1...252).map { String($0) })
        precondition(state.myPlaylist?.nextOffset == nil && state.myPlaylist?.detail.songIDs.count == 254)
        let persisted = String(decoding: try JSONEncoder().encode(state.myPlaylist!.tracks), as: UTF8.self)
        for privateText in ["MUSIC_U", "fixture", "discard-this-private-field", "private.invalid", "trackIds", "privateResponse"] {
            precondition(!persisted.contains(privateText), "普通曲目不能携带凭据或私有原响应")
        }
        store.failSave = true
        do { try await state.login(NeteaseCredential("MUSIC_U=replacement")); preconditionFailure("存储失败不能替换会话") } catch { }
        precondition(state.sessionID == session && state.myPlaylist?.tracks.count == 252)
        store.failSave = false

        // 刷新列表使旧详情版本失效；旧详情不可继续翻页。
        MyPlaylistsFixture.pageIndex = 0
        await state.loadMyPlaylists(force: true, allRemaining: true)
        precondition(state.myPlaylists.count == 3 && state.myPlaylist == nil && state.myPlaylistsVersion != version)
        let afterRefresh = MyPlaylistsFixture.paths.count
        await state.loadMyPlaylist("713", session: session, version: version)
        precondition(MyPlaylistsFixture.paths.count == afterRefresh)

        // 延迟列表响应不能污染切换后的账号；取消与退出不能提交迟到详情。
        MyPlaylistsFixture.delayedPath = MyPlaylistsFixture.playlistsPath; MyPlaylistsFixture.pageIndex = 0
        let oldList = Task { await state.loadMyPlaylists(force: true) }
        await waitForRequest(MyPlaylistsFixture.playlistsPath, after: afterRefresh)
        try await state.login(NeteaseCredential("MUSIC_U=replacement"))
        await oldList.value
        precondition(state.profile?.id == "202" && state.myPlaylists.isEmpty)
        MyPlaylistsFixture.delayedPath = nil; MyPlaylistsFixture.pageIndex = 0
        try await state.login(cookie)
        await state.loadMyPlaylists()
        let currentSession = state.sessionID, currentVersion = state.myPlaylistsVersion
        MyPlaylistsFixture.delayedPath = MyPlaylistsFixture.detailPath
        let beforeDetail = MyPlaylistsFixture.paths.count
        let cancelled = Task { await state.loadMyPlaylist("713", session: currentSession, version: currentVersion) }
        await waitForRequest(MyPlaylistsFixture.detailPath, after: beforeDetail)
        cancelled.cancel(); await cancelled.value
        precondition(state.myPlaylist == nil && !state.myPlaylistLoading)
        let beforeLogout = MyPlaylistsFixture.paths.count
        let late = Task { await state.loadMyPlaylist("713", session: currentSession, version: currentVersion) }
        await waitForRequest(MyPlaylistsFixture.detailPath, after: beforeLogout)
        state.logout(); await late.value
        precondition(state.profile == nil && state.myPlaylist == nil && state.myPlaylists.isEmpty && store.value == nil)

        MyPlaylistsFixture.delayedPath = nil; MyPlaylistsFixture.pageIndex = 0
        try await state.login(cookie)
        await state.loadMyPlaylists()
        MyPlaylistsFixture.failurePath = MyPlaylistsFixture.detailPath; MyPlaylistsFixture.failureCode = 301
        let beforeExpired = state.sessionID
        await state.loadMyPlaylist("713", session: beforeExpired, version: state.myPlaylistsVersion)
        precondition(state.expired && state.profile == nil && state.myPlaylists.isEmpty && state.sessionID != beforeExpired)
        precondition(store.value == cookie, "失效授权保留在钥匙串供显式处理，但不能继续私有请求")
        print("我的歌单：创建/收藏、原始50条游标、完整254位置/252稳定曲目、失败原页重试、私有数据隔离、取消/切换/退出/失效检查通过")
    }

    @MainActor private static func waitForRequest(_ path: String, after count: Int) async {
        for _ in 0..<100 {
            if MyPlaylistsFixture.paths.dropFirst(count).contains(path) { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        preconditionFailure("测试请求未启动")
    }
}

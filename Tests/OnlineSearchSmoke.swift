import Foundation

private actor SearchRequestLog {
    private(set) var requests: [URLRequest] = []

    func record(_ request: URLRequest) { requests.append(request) }
}

private final class SearchFixtureClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: TimeInterval = 0

    func now() -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return instant
    }

    func set(_ time: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        instant = time
    }
}

private actor SearchFixtureGate {
    private var entered = false
    private var released = false
    private var observer: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true
        observer?.resume()
        observer = nil
        if !released { await withCheckedContinuation { waiter = $0 } }
    }

    func waitForEntry() async {
        if !entered { await withCheckedContinuation { observer = $0 } }
    }

    func release() {
        released = true
        waiter?.resume()
        waiter = nil
    }
}

private actor SearchLoadLog {
    struct Call: Equatable {
        let source: MusicPlatform
        let query: String
        let offset: Int
    }

    private(set) var calls: [Call] = []

    func record(_ source: MusicPlatform, _ query: String, _ offset: Int) -> Int {
        calls.append(.init(source: source, query: query, offset: offset))
        return calls.count
    }
}

enum OnlineSearchSmoke {
    private static let signedSong = #"{"mid":"SongA","id":9007199254740993,"title":"夜曲","interval":226,"singer":[{"name":"周杰伦"}],"album":{"mid":"Album-A","id":88,"name":"十一月的萧邦"},"file":{"media_mid":"FileA","size_128mp3":12,"size_320mp3":30,"size_flac":120}}"#
    private static let legacy = Data(#"{"code":"0","data":{"song":{"totalnum":16,"list":[{"songmid":"LegacyA","songid":"00056","songname":"旧版歌曲","strMediaMid":"LegacyFile","albummid":"Legacy_Album-A","size320":90}]}}}"#.utf8)

    static func run() async throws {
        try await checkSignedSearch()
        try await checkFallbackAndEmptyPage()
        try await checkFailuresAndCancellation()
        try await checkCacheKeysAndExpiry()
        try await checkCacheEvictionAndFailures()
        print("在线歌曲搜索签名、匿名回退、取消和短期缓存：通过")
    }

    private static func signed(_ rows: [String], total: String) -> Data {
        Data(#"{"code":0,"req":{"code":0,"data":{"meta":{"sum":\#(total)},"body":{"song":{"list":[\#(rows.joined(separator: ","))]}}}}}"#.utf8)
    }

    private static func checkSignedSearch() async throws {
        let vectors = [
            "": "zzcf0e03e5gx4qeiq5cfgdyqwu7sdqfsb5fro3aa45053",
            "abc": "zzc163db6e8l6noj1uu5ylcp8kabaw6rnxos4b998e04e",
            "QQ/夜曲🎵": "zzc7a37174q7yvorlvavwqqlfcupfnfncnapc125347cc"
        ]
        for (text, expected) in vectors { precondition(QqSearch.signature(Data(text.utf8)) == expected) }

        let requests = SearchRequestLog()
        let searchID = "0123456789ABCDEF0123456789ABCDEF00042"
        let keyword = "夜曲 + \"/\\🎵\n下一行"
        let search = QqSearch(searchID: { searchID }) { request in
            await requests.record(request)
            return (signed([signedSong, signedSong, "{}", "null"], total: #""31""#), 200)
        }
        let page = try await search.search("  \(keyword) \t", offset: 15)
        let recorded = await requests.requests
        precondition(recorded.count == 1)
        let request = recorded[0]
        let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        precondition(parts.scheme == "https" && parts.host == "u.y.qq.com" && parts.path == "/cgi-bin/musics.fcg")
        precondition(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        precondition(request.value(forHTTPHeaderField: "User-Agent") == "QQMusic 14090508(android 12)")
        checkAnonymous(request)

        let body = request.httpBody!
        precondition(parts.queryItems == [URLQueryItem(name: "sign", value: QqSearch.signature(body))])
        let root = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        let comm = root["comm"] as! [String: Any]
        let req = root["req"] as! [String: Any]
        let param = req["param"] as! [String: Any]
        precondition(comm["uin"] as? String == "0" && comm["psrf_qqaccess_token"] as? String == "")
        precondition(req["module"] as? String == "music.search.SearchCgiService" && req["method"] as? String == "DoSearchForQQMusicDesktop")
        precondition(param["query"] as? String == keyword && param["searchid"] as? String == searchID)
        precondition(param["page_num"] as? Int == 2 && param["num_per_page"] as? Int == 15)

        precondition(page.nextOffset == 30 && page.tracks.count == 1)
        let track = page.tracks[0]
        let info = track.sourceData!
        precondition(track.id == "tx_SongA" && track.seconds == 226 && track.artist == "周杰伦")
        precondition(info.songmid == "SongA" && info.mid == "SongA" && info.meta.songId == "SongA")
        precondition(info.lxFile?.numericSongID == "9007199254740993" && info.lxFile?.strMediaMid == "FileA")
        precondition(info.lxFile?.albumMid == "Album-A" && info.meta.albumId == "88")
        precondition(info.meta.picUrl == "https://y.gtimg.cn/music/photo_new/T002R500x500M000Album-A.jpg")
        precondition(info.meta.qualitys.map(\.type) == ["128k", "320k", "flac"])
        let rawPage = try QQCatalog.parseSigned(signed(Array(repeating: signedSong, count: 14) + ["null"], total: "null"), offset: 0)
        precondition(rawPage.tracks.count == 1 && rawPage.nextOffset == 15)
    }

    private static func checkFallbackAndEmptyPage() async throws {
        let good = signed([signedSong], total: "1")
        let failures: [(Data, Int)] = [
            (good, 503), (good, 302), (Data([0xC0, 0xAF]), 200), (Data(#"{"invalid"#.utf8), 200),
            (Data(#"{"code":-1,"req":{"code":0}}"#.utf8), 200),
            (Data(#"{"code":0,"req":{"code":7,"data":{"meta":{"sum":0}}}}"#.utf8), 200),
            (Data(#"{"code":false,"req":{"code":0,"data":{"meta":{"sum":0}}}}"#.utf8), 200),
            (Data(#"{"code":0,"req":{"code":0,"data":{"meta":{"sum":0},"body":{"song":[]}}}}"#.utf8), 200),
            (good + Data(repeating: 0x20, count: QqSearch.bodyLimit - good.count + 1), 200)
        ]
        let keyword = "A+B & 夜曲🎵"
        for failure in failures {
            let requests = SearchRequestLog()
            let search = QqSearch { request in
                await requests.record(request)
                return request.httpMethod == "POST" ? failure : (legacy, 200)
            }
            let page = try await search.search(keyword, offset: 15)
            let recorded = await requests.requests
            precondition(recorded.map(\.httpMethod) == ["POST", "GET"])
            let request = recorded[1]
            checkAnonymous(request)
            let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            precondition(parts.scheme == "https" && parts.host == "c.y.qq.com" && parts.path == "/soso/fcgi-bin/client_search_cp")
            precondition(request.httpBody == nil && parts.percentEncodedQuery?.contains("A%2BB") == true)
            precondition(Dictionary(uniqueKeysWithValues: parts.queryItems!.map { ($0.name, $0.value ?? "") }) ==
                         ["p": "2", "n": "15", "w": keyword, "format": "json", "new_json": "1"])
            precondition(page.nextOffset == nil && page.tracks.map(\.id) == ["tx_LegacyA"])
            let file = page.tracks[0].sourceData?.lxFile
            precondition(file?.numericSongID == "00056" && file?.strMediaMid == "LegacyFile" && file?.albumMid == "Legacy_Album-A")
        }

        let emptyResponses = [
            signed([], total: "30"), signed(["{}"], total: "1"),
            Data(#"{"code":"0","req":{"code":"0","data":{"meta":{"sum":0}}}}"#.utf8)
        ]
        for body in emptyResponses {
            let search = QqSearch { request in
                precondition(request.httpMethod == "POST")
                return (body, 200)
            }
            let page = try await search.search(keyword, offset: 0)
            precondition(page.tracks.isEmpty && page.nextOffset == nil)
        }
    }

    private static func checkAnonymous(_ request: URLRequest) {
        precondition(!request.httpShouldHandleCookies && request.timeoutInterval == 5)
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil && request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    private static func checkFailuresAndCancellation() async throws {
        let requests = SearchRequestLog()
        let search = QqSearch { request in
            await requests.record(request)
            if request.httpMethod == "POST" { throw URLError(.timedOut) }
            throw PlayerIssue("https://private.invalid/ 原始搜索词和响应")
        }
        do {
            _ = try await search.search("原始搜索词", offset: 0)
            preconditionFailure("两次失败应返回固定错误。")
        } catch let error as PlayerIssue {
            precondition(error.message == "QQ 音乐搜索暂不可用，请稍后重试。")
        }
        let recorded = await requests.requests
        precondition(recorded.map(\.httpMethod) == ["POST", "GET"])

        let gate = SearchFixtureGate()
        let cancelled = QqSearch { request in
            precondition(request.httpMethod == "POST")
            await gate.wait()
            return (Data(), 500)
        }
        let task = Task { try await cancelled.search("取消中的搜索", offset: 0) }
        await gate.waitForEntry()
        task.cancel()
        await gate.release()
        try requireCancellation(await task.result)
    }

    private static func checkCacheKeysAndExpiry() async throws {
        let clock = SearchFixtureClock()
        let log = SearchLoadLog()
        let cache = MusicSearchCache(now: { clock.now() }) { source, query, offset in
            _ = await log.record(source, query, offset)
            return CatalogPage(tracks: [], nextOffset: nil)
        }
        _ = try await cache.search("  A+B\n", source: .qq, offset: 0)
        clock.set(299)
        _ = try await cache.search("A+B", source: .qq, offset: 0)
        _ = try await cache.search("A+B", source: .qq, offset: 15)
        _ = try await cache.search("A+B", source: .netease, offset: 0)
        _ = try await cache.search("A B", source: .qq, offset: 0)
        _ = try await cache.search("é", source: .qq, offset: 0)
        _ = try await cache.search("e\u{301}", source: .qq, offset: 0)
        clock.set(300)
        _ = try await cache.search("A+B", source: .qq, offset: 0)
        let calls = await log.calls
        precondition(calls.count == 7 && calls[0] == calls[6] && calls[0].query == "A+B")
        precondition(calls[1].offset == 15 && calls[2].source == .netease && calls[3].query == "A B")
        precondition(Array(calls[4].query.utf8) != Array(calls[5].query.utf8))
    }

    private static func checkCacheEvictionAndFailures() async throws {
        let log = SearchLoadLog()
        let cache = MusicSearchCache(now: { 0 }) { source, query, offset in
            _ = await log.record(source, query, offset)
            return CatalogPage(tracks: Track.samples, nextOffset: 15)
        }
        for number in 0..<20 { _ = try await cache.search("条目\(number)", source: .qq, offset: 0) }
        _ = try await cache.search("条目0", source: .qq, offset: 0)
        _ = try await cache.search("条目20", source: .qq, offset: 0)
        let cached = try await cache.search("条目0", source: .qq, offset: 0)
        _ = try await cache.search("条目1", source: .qq, offset: 0)
        let calls = await log.calls
        precondition(cached.tracks == Track.samples && cached.nextOffset == 15)
        precondition(calls.count == 22 && calls.last?.query == "条目1")

        let retryLog = SearchLoadLog()
        let gate = SearchFixtureGate()
        let retry = MusicSearchCache { source, query, offset in
            let count = await retryLog.record(source, query, offset)
            if count == 1 { throw PlayerIssue("不应暴露的搜索词和响应") }
            if count == 2 { await gate.wait() }
            return CatalogPage(tracks: [], nextOffset: nil)
        }
        do {
            _ = try await retry.search("重试", source: .kuwo, offset: 0)
            preconditionFailure("失败不应成为缓存结果。")
        } catch let error as PlayerIssue {
            precondition(error.message == "酷我搜索暂不可用，请稍后重试。")
        }
        let task = Task { try await retry.search("重试", source: .kuwo, offset: 0) }
        await gate.waitForEntry()
        task.cancel()
        await gate.release()
        try requireCancellation(await task.result)
        _ = try await retry.search("重试", source: .kuwo, offset: 0)
        _ = try await retry.search("重试", source: .kuwo, offset: 0)
        let retries = await retryLog.calls
        precondition(retries.count == 3)
    }

    private static func requireCancellation(_ result: Result<CatalogPage, Error>) throws {
        do {
            _ = try result.get()
            preconditionFailure("取消应保留 CancellationError。")
        } catch is CancellationError { }
    }
}

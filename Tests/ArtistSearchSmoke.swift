import Foundation

// 独立非 UI 协议 smoke；macOS 将此文件与 Core 编译，并加 -D ARTIST_SEARCH_SMOKE。
enum ArtistSearchSmoke {
    static func run() async throws {
        try checkRequests()
        try checkArtists()
        try checkTracks()
        try checkInvalidPages()
        try await checkTransportAndCancellation()
        try await checkQQNumericFallback()
        print("歌手搜索与曲目分页：公开请求、字符串 ID、原始偏移、过滤、业务码、响应边界与取消通过")
    }

    private static func data(_ text: String) -> Data { Data(text.utf8) }
    private static func json(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    private static func artist(_ platform: MusicPlatform, id: String = "42", name: String = "周杰伦") -> ArtistSearch.Item {
        .init(platform: platform, artistID: id, name: name)
    }
    private static func params(_ request: URLRequest) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
    }
    private static func rejects(_ action: () throws -> Void) {
        do { try action(); preconditionFailure("无效目录没有被拒绝") } catch { precondition(error is PlayerIssue) }
    }

    private static func checkRequests() throws {
        let query = "  周杰伦 + 🎵 & 朋友  "
        for platform in [MusicPlatform.netease, .qq, .kugou, .kuwo] {
            let request = try ArtistSearch.request(query, platform: platform, offset: 15)
            let values = params(request)
            precondition(request.url?.scheme == "https" && request.timeoutInterval == 15)
            precondition(!request.httpShouldHandleCookies && request.value(forHTTPHeaderField: "Cookie") == nil)
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            precondition(["s", "w", "keyword", "all"].compactMap { values[$0] }.first == query.trimmingCharacters(in: .whitespacesAndNewlines))
            precondition(request.url!.absoluteString.contains("%2B"))
            switch platform {
            case .netease: precondition(values["type"] == "100" && values["offset"] == "15")
            case .qq: precondition(values["t"] == "9" && values["p"] == "2")
            case .kugou: precondition(values["page"] == "2")
            case .kuwo: precondition(values["ft"] == "artist" && values["pn"] == "1")
            case .qishui: preconditionFailure()
            }
        }
        let request = try ArtistSearch.tracksRequest(for: artist(.qq, id: "SingerAbC"), offset: 30)
        let root = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let req = root["req_0"] as! [String: Any], body = req["param"] as! [String: Any]
        precondition(request.httpMethod == "POST" && request.url?.host == "u.y.qq.com")
        precondition(req["method"] as? String == "GetSingerSongList" && body["singerMid"] as? String == "SingerAbC")
        precondition(body["begin"] as? Int == 30 && body["num"] as? Int == 30)
        let neteaseRequest = try ArtistSearch.tracksRequest(for: artist(.netease), offset: 7)
        let kugouRequest = try ArtistSearch.tracksRequest(for: artist(.kugou), offset: 30)
        let kuwoRequest = try ArtistSearch.tracksRequest(for: artist(.kuwo), offset: 30)
        precondition(params(neteaseRequest)["offset"] == "7")
        precondition(params(kugouRequest)["page"] == "2")
        precondition(params(kuwoRequest)["pn"] == "1")
        rejects { _ = try ArtistSearch.request("", platform: .netease, offset: 0) }
        rejects { _ = try ArtistSearch.request("a", platform: .qq, offset: 1) }
        rejects { _ = try ArtistSearch.request("a", platform: .kuwo, offset: -15) }
        rejects { _ = try ArtistSearch.request("a", platform: .kugou, offset: 1515) }
        rejects { _ = try ArtistSearch.tracksRequest(for: artist(.kugou, id: "../42"), offset: 0) }
        rejects { _ = try ArtistSearch.tracksRequest(for: artist(.qq, id: "MID"), offset: 15) }
    }

    private static func checkArtists() throws {
        let row = #"{"id":9007199254740993,"name":"<em>周</em>杰伦 &amp; 朋友","musicSize":33,"picUrl":"http://p1.music.126.net/cover.jpg"}"#
        let rows = Array(repeating: row, count: 14) + [#"{"id":true,"name":"无效编号"}"#]
        let page = try ArtistSearch.parse(data(#"{"code":200,"result":{"artistCount":16,"artists":[\#(rows.joined(separator: ","))]}}"#), platform: .netease, offset: 0)
        precondition(page.items.count == 1 && page.nextOffset == 15)
        precondition(page.items[0].artistID == "9007199254740993" && page.items[0].name == "周杰伦 & 朋友")
        precondition(page.items[0].artwork?.scheme == "https" && page.items[0].songCount == 33)
        let short = try ArtistSearch.parse(data(#"{"code":200,"result":{"artistCount":3,"artists":[\#(row)]}}"#), platform: .netease, offset: 0)
        precondition(short.nextOffset == 1)
        let qq = try ArtistSearch.parse(data(#"{"code":"0","data":{"singer":{"totalnum":16,"list":[{"singerMID":"SingerAbC","singerName":"周杰伦"},{"singerMID":"SingerAbC","singerName":"重复"}]}}}"#), platform: .qq, offset: 0)
        precondition(qq.items.count == 1 && qq.items[0].artistID == "SingerAbC" && qq.nextOffset == 15)
        let kg = try ArtistSearch.parse(data(#"{"status":1,"errcode":0,"data":[{"singerid":"00042","singername":"歌手"}]}"#), platform: .kugou, offset: 0)
        precondition(kg.items.first?.artistID == "00042" && kg.nextOffset == nil)
        let kw = try ArtistSearch.parse(data(#"{"result":"ok","TOTAL":"16","BASEPICPATH":"http://img1.kuwo.cn/star/","abslist":[{"ARTISTID":"42","ARTIST":"歌手","PICPATH":"artist.jpg","SONGNUM":"3"}]}"#), platform: .kuwo, offset: 0)
        precondition(kw.items[0].artwork?.absoluteString == "https://img1.kuwo.cn/star/artist.jpg" && kw.nextOffset == 15)
        let empty = try ArtistSearch.parse(data(#"{"code":200,"result":{"artistCount":0}}"#), platform: .netease, offset: 0)
        precondition(empty.items.isEmpty && empty.nextOffset == nil)
        let end = try ArtistSearch.parse(data(#"{"code":0,"data":{"singer":{"totalnum":1600,"list":[{"singerMID":"A","singerName":"歌手"}]}}}"#), platform: .qq, offset: 1500)
        precondition(end.nextOffset == nil)
        // 汽水初始化接口只包含目录元数据，不要求调用方伪造歌曲或鉴权字段。
        let qs = ArtistSearch.Item(platform: .qishui, artistID: "9007199254740993", name: "歌手")
        let qsPage = ArtistSearch.Page(items: [qs], nextOffset: 37)
        precondition(qs.id == "qs_9007199254740993" && qsPage.nextOffset == 37 && qs.artwork == nil)
    }

    private static func checkTracks() throws {
        let song: [String: Any] = ["id": "9007199254740993", "name": "歌曲", "dt": 123000,
                                   "ar": [["name": "周杰伦"]], "al": ["id": "8", "name": "专辑"]]
        let ne = try ArtistSearch.parseTracks(json(["code": 200, "songs": Array(repeating: song, count: 30), "more": true]), for: artist(.netease), offset: 0)
        precondition(ne.tracks.count == 1 && ne.nextOffset == 30 && ne.tracks[0].seconds == 123)
        precondition(ne.tracks[0].sourceData?.songmid == "9007199254740993" && ne.tracks[0].source == "wy")
        let short = try ArtistSearch.parseTracks(json(["code": 200, "songs": [song], "more": true]), for: artist(.netease), offset: 30)
        precondition(short.nextOffset == 31)
        let qqSong: [String: Any] = ["mid": "SongAbC", "id": "9007199254740993", "title": "歌曲", "interval": 123,
                                     "singer": [["name": "周杰伦"]], "file": ["media_mid": "MediaAbC", "size_320mp3": 99]]
        let qqRoot: [String: Any] = ["code": 0, "req_0": ["code": 0, "data": ["totalNum": 31, "songList": Array(repeating: ["songInfo": qqSong], count: 30)]]]
        let qq = try ArtistSearch.parseTracks(json(qqRoot), for: artist(.qq, id: "SingerAbC"), offset: 0)
        precondition(qq.tracks.count == 1 && qq.nextOffset == 30 && qq.tracks[0].sourceId == "SongAbC")
        precondition(qq.tracks[0].sourceData?.lxFile?.strMediaMid == "MediaAbC")
        let kgSong = ["hash": "ABCDEF0123456789ABCDEF0123456789", "filename": "歌手 - 歌曲", "duration": "123"]
        let kg = try ArtistSearch.parseTracks(json(["status": 1, "data": ["total": 31, "info": Array(repeating: kgSong, count: 30)]]), for: artist(.kugou), offset: 0)
        precondition(kg.tracks.count == 1 && kg.nextOffset == 30 && kg.tracks[0].sourceData?.hash == "abcdef0123456789abcdef0123456789")
        let other = ["MUSICRID": "MUSIC_12", "SONGNAME": "其他歌手的歌", "ARTISTID": "99", "ARTIST": "其他人"]
        let matching = ["MUSICRID": "MUSIC_13", "SONGNAME": "歌曲", "ARTISTID": "42", "ARTIST": "周杰伦"]
        let kw = try ArtistSearch.parseTracks(json(["TOTAL": 31, "abslist": Array(repeating: other, count: 29) + [matching]]), for: artist(.kuwo), offset: 0)
        precondition(kw.tracks.map(\.sourceId) == ["13"] && kw.nextOffset == 30)
        let filtered = try ArtistSearch.parseTracks(json(["TOTAL": 31, "abslist": Array(repeating: other, count: 30)]), for: artist(.kuwo), offset: 0)
        precondition(filtered.tracks.isEmpty && filtered.nextOffset == 30)
        let ended = try ArtistSearch.parseTracks(json(["code": 200, "songs": [song], "more": false]), for: artist(.netease), offset: 0)
        precondition(ended.nextOffset == nil)
    }

    private static func checkInvalidPages() throws {
        for text in [#"{}"#, #"{"code":403,"result":{"artistCount":0}}"#,
                     #"{"code":200,"result":{"artistCount":1}}"#,
                     #"{"code":200,"result":{"artistCount":1,"artists":[]}}"#,
                     #"{"code":200,"result":{"artistCount":true,"artists":[]}}"#,
                     #"{"code":200,"result":{"artists":[{"id":true,"name":"布尔编号"}]}}"#] {
            rejects { _ = try ArtistSearch.parse(data(text), platform: .netease, offset: 0) }
        }
        rejects { _ = try ArtistSearch.parse(data(#"{"status":1,"errcode":3,"data":[]}"#), platform: .kugou, offset: 0) }
        rejects { _ = try ArtistSearch.parse(data(#"{"code":403,"TOTAL":0}"#), platform: .kuwo, offset: 0) }
        rejects { _ = try ArtistSearch.parseTracks(data(#"{"code":200,"songs":[],"more":1}"#), for: artist(.netease), offset: 0) }
        rejects { _ = try ArtistSearch.parseTracks(data(#"{"code":0,"req_0":{"code":2,"data":{"totalNum":0}}}"#), for: artist(.qq, id: "MID"), offset: 0) }
        rejects { _ = try ArtistSearch.parseTracks(data(#"{"status":1,"data":{"total":1,"info":[{}]}}"#), for: artist(.kugou), offset: 0) }
        rejects { _ = try ArtistSearch.parse(Data(repeating: 32, count: ArtistSearch.responseLimit + 1), platform: .qq, offset: 0) }
    }

    private static func checkTransportAndCancellation() async throws {
        let empty = data(#"{"code":200,"result":{"artistCount":0}}"#)
        for (bytes, status) in [(empty, 403), (Data(), 200), (Data(repeating: 32, count: ArtistSearch.responseLimit + 1), 200)] {
            do {
                _ = try await ArtistSearch.search("歌手", platform: .netease, offset: 0, using: { _ in (bytes, status) })
                preconditionFailure("无效 HTTP 响应没有被拒绝")
            } catch { precondition(error is PlayerIssue) }
        }
        let gate = ArtistSmokeGate()
        let pending = Task {
            try await ArtistSearch.search("歌手", platform: .netease, offset: 0, using: { _ in
                await gate.wait(); return (empty, 200)
            })
        }
        await gate.waitForEntry(); pending.cancel(); await gate.release()
        do { _ = try await pending.value; preconditionFailure("取消后仍接受了迟到结果") } catch { precondition(error is CancellationError) }
        do {
            _ = try await ArtistSearch.tracks(for: artist(.kugou), offset: 0, using: { _ in throw URLError(.cancelled) })
            preconditionFailure("取消被吞掉")
        } catch { precondition(error is CancellationError) }
        do {
            _ = try await ArtistSearch.search("不能泄露的查询", platform: .netease, offset: 0, using: { _ in throw URLError(.badServerResponse) })
            preconditionFailure()
        } catch { precondition((error as? PlayerIssue)?.message == "网易云歌手目录暂不可用，请稍后重试。") }
    }

    private static func checkQQNumericFallback() async throws {
        let same = Track(source: "tx", sourceId: "A", title: "歌曲", artist: "周杰伦 / 朋友", seconds: 0, sourceData: nil)
        let other = Track(source: "tx", sourceId: "B", title: "歌曲", artist: "周杰伦合唱团", seconds: 0, sourceData: nil)
        let page = try await ArtistSearch.tracks(for: artist(.qq), offset: 15, using: { _ in
            preconditionFailure("数字歌手 ID 不应冒充 MID 访问详情")
        }, songSearch: { query, offset in
            precondition(query == "周杰伦" && offset == 15)
            return CatalogPage(tracks: [same, other], nextOffset: 30)
        })
        precondition(page.tracks.map(\.sourceId) == ["A"] && page.nextOffset == 30)
    }
}

private actor ArtistSmokeGate {
    private var entered = false
    private var released = false
    private var observer: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true; observer?.resume(); observer = nil
        if !released { await withCheckedContinuation { waiter = $0 } }
    }
    func waitForEntry() async {
        if !entered { await withCheckedContinuation { observer = $0 } }
    }
    func release() { released = true; waiter?.resume(); waiter = nil }
}

#if ARTIST_SEARCH_SMOKE
@main
private enum ArtistSearchSmokeMain {
    static func main() async throws { try await ArtistSearchSmoke.run() }
}
#endif

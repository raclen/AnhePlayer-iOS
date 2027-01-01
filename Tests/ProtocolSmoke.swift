import AVFoundation
import CryptoKit
import Darwin
import Foundation

private struct WmaFixtureConverter: WmaConverting {
    let flac: URL
    var failure: WmaConversionError? = nil

    func convertToFLAC(_ source: URL, to destination: URL, maxOutputBytes: Int64, shouldCancel: @escaping () -> Bool) throws {
        precondition(!FileManager.default.fileExists(atPath: destination.path))
        if shouldCancel() { throw WmaConversionError.cancelled }
        if let failure { throw failure }
        try FileManager.default.copyItem(at: flac, to: destination)
    }
}

private final class WmaCancellationFixture: WmaConverting, @unchecked Sendable {
    let started = DispatchSemaphore(value: 0)

    func convertToFLAC(_ source: URL, to destination: URL, maxOutputBytes: Int64, shouldCancel: @escaping () -> Bool) throws {
        started.signal()
        for _ in 0..<500 {
            if shouldCancel() { throw WmaConversionError.cancelled }
            Thread.sleep(forTimeInterval: 0.01)
        }
        throw WmaConversionError.io
    }
}

// 真实 URLSession 的挂起请求，用于验证 Swift Task 取消会到达所属底层请求。
private final class CancellationFixtureProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var started: Set<String> = []
    private static var stopped: Set<String> = []
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "cancellation.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.started.insert(request.url!.path); Self.lock.unlock()
        // 不回响应，等待应用主动取消，不能依赖请求自己的网络超时。
    }
    override func stopLoading() {
        Self.lock.lock(); Self.stopped.insert(request.url!.path); Self.lock.unlock()
    }
    static func contains(_ path: String, cancelled: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return (cancelled ? stopped : started).contains(path)
    }
}

private final class WebDAVFixtureProtocol: URLProtocol {
    static let backup = Data(#"{"version":1,"futureRoot":{"keep":true},"createdAt":1760000000000,"musicSheets":[{"id":"favorite","title":"默认收藏","musicList":[{"platform":"wy","id":9007199254740993,"title":"远端收藏","typeUrl":{"128k":"https://ignore.invalid/signed"}}]},{"id":"android-original","title":"共同歌单","futureSheet":"keep","musicList":[{"platform":"tx","id":"Ab1","title":"QQ 示例","songId":23}]},{"id":"__radio_favorite__","title":"电台收藏","musicList":[{"platform":"radio-browser","id":"11111111-0000-4000-8000-111111111111","title":"远端电台","url":"https://ignore.invalid/live?signed=secret","radioBrowser":{"bitrate":128}}]},{"id":"other-only","title":"其他平台","musicList":[{"platform":"mg","id":"0001","title":"其他平台曲目","extra":"keep"}]}]}"#.utf8)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { }

    override func startLoading() {
        guard let url = request.url, url.host == "webdav.invalid", url.scheme == "https",
              request.value(forHTTPHeaderField: "Authorization") == "Basic Zml4dHVyZTpwYXNz",
              request.value(forHTTPHeaderField: "Cookie") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let path = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var status = 500, headers = ["Content-Type": "application/json"], body = Data()
        if request.httpMethod == "PROPFIND" {
            guard request.value(forHTTPHeaderField: "Depth") == "0" else { preconditionFailure("PROPFIND 必须 Depth: 0") }
            switch path {
            case "dav", "dav/AnhePlayer", "race/AnhePlayer", "weak/AnhePlayer", "empty": status = 207
            case "empty/AnhePlayer": status = 404
            default: break
            }
        } else {
            switch (request.httpMethod ?? "", path) {
            case ("GET", "dav/AnhePlayer/AnhePlayerBackup.json"), ("GET", "race/AnhePlayer/AnhePlayerBackup.json"):
                status = 200; headers["ETag"] = "\"snapshot\""; body = Self.backup
            case ("GET", "empty/AnhePlayer/AnhePlayerBackup.json"): status = 404
            case ("GET", "weak/AnhePlayer/AnhePlayerBackup.json"): status = 200; headers["ETag"] = "W/\"old\""; body = Self.backup
            case ("MKCOL", "empty/AnhePlayer"): status = 201
            case ("PUT", "empty/AnhePlayer/AnhePlayerBackup.json") where request.value(forHTTPHeaderField: "If-None-Match") == "*": status = 201
            case ("PUT", "dav/AnhePlayer/AnhePlayerBackup.json") where request.value(forHTTPHeaderField: "If-Match") == "\"snapshot\"": status = 204
            case ("PUT", "race/AnhePlayer/AnhePlayerBackup.json") where request.value(forHTTPHeaderField: "If-Match") == "\"snapshot\"": status = 412
            default: break
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

// 替代远程目录/音源服务，不替换 Swift 网络适配器、JavaScriptCore 或异步回调。
private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.scheme == "https", url.user == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let fixture: (status: Int, mime: String, body: Data)
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = components?.queryItems
        switch (url.host ?? "", request.httpMethod ?? "", components?.path ?? "") {
        case ("music.163.com", "GET", "/api/voice/broadcast/channel/list"):
            guard query?.contains(.init(name: "limit", value: "1000")) == true,
                  query?.contains(.init(name: "regionId", value: "0")) == true,
                  request.value(forHTTPHeaderField: "Cookie") == nil else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
            }
            if query?.contains(.init(name: "categoryId", value: "1")) == true,
               query?.contains(.init(name: "lastId", value: "0")) == true,
               query?.contains(.init(name: "score", value: "-1")) == true {
                fixture = (200, "application/json", Data(#"{"code":200,"data":{"hasMore":true,"list":[{"id":7,"name":"上海动感101","regionName":"上海","source":"QT","score":721},{"id":7,"name":"重复","regionName":"上海","source":"QT","score":721},{"id":619,"name":"鄂尔多斯蒙语综合广播","regionName":null,"source":"QT","score":806},{"id":31,"name":"非传统电台","regionName":null,"source":"RADIO_GPT","score":38}]}}"#.utf8))
            } else if query?.contains(.init(name: "categoryId", value: "1")) == true,
                      query?.contains(.init(name: "lastId", value: "31")) == true,
                      query?.contains(.init(name: "score", value: "38")) == true {
                fixture = (200, "application/json", Data(#"{"code":200,"data":{"hasMore":false,"list":[{"id":123,"name":"广东测试台","regionName":"广东","source":"QT","score":20}]}}"#.utf8))
            } else if query?.contains(.init(name: "categoryId", value: "2")) == true {
                fixture = (200, "application/json", Data(#"{"code":200,"data":{"hasMore":false,"list":[]}}"#.utf8))
            } else if query?.contains(.init(name: "categoryId", value: "7")) == true {
                fixture = (200, "application/json", Data(#"{"code":200,"data":{"hasMore":true,"list":[{"id":99,"name":"重复页","regionName":"广东","source":"QT","score":20}]}}"#.utf8))
            } else { fixture = (503, "application/json", Data()) }
        case ("music.163.com", "GET", "/api/voice/broadcast/channel/currentinfo"):
            if query?.contains(.init(name: "channelId", value: "7")) == true {
                fixture = (200, "application/json", Data(#"{"code":200,"data":{"id":7,"playUrl":"https://ls-open.qingting.fm/live/1.m3u8?sign=a%2Bb"}}"#.utf8))
            } else if query?.contains(.init(name: "channelId", value: "123")) == true {
                fixture = (200, "application/json", Data(#"{"code":200,"data":{"id":123,"playUrl":"https://ls-open.qingting.fm.example.com/live"}}"#.utf8))
            } else {
                fixture = (200, "application/json", Data(#"{"code":200,"data":{"id":7,"playUrl":"https://ls-open.qingting.fm/live.m3u8"}}"#.utf8))
            }
        case ("www.kuwo.cn", "GET", "/newh5/singles/songinfoandlrc") where query?.contains(URLQueryItem(name: "musicId", value: "007")) == true:
            fixture = (200, "application/json", Data(#"{"status":200,"data":{"lrclist":[{"lineLyric":"第二行","time":"8"},{"lineLyric":"第一 &amp; 行","time":"1.5"},{"lineLyric":"无效","time":"-1"},{"lineLyric":"无效","time":"NaN"}]}}"#.utf8))
        case ("lyrics.kugou.com", "GET", "/search") where query?.contains(URLQueryItem(name: "hash", value: "0123456789abcdef0123456789abcdef")) == true:
            fixture = (200, "application/json", Data(#"{"status":200,"errcode":200,"candidates":[{"id":"1","accesskey":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","song":"测试","singer":"乙","duration":95000},{"id":"2","accesskey":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","song":"测试 (Live)","singer":"甲","duration":95000},{"id":"3","accesskey":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","song":"测试（Live）","singer":"乙","duration":95000}]}"#.utf8))
        case ("lyrics.kugou.com", "GET", "/download") where query?.contains(URLQueryItem(name: "id", value: "3")) == true
            && query?.contains(URLQueryItem(name: "fmt", value: "lrc")) == true:
            let content = Data("\u{FEFF}[00:02.50]现场歌词".utf8).base64EncodedString()
            fixture = (200, "application/json", Data(#"{"status":200,"content":"\#(content)"}"#.utf8))
        case ("music.163.com", "GET", "/api/v6/playlist/detail") where query?.contains(URLQueryItem(name: "id", value: "713")) == true:
            fixture = (200, "application/json", Data(#"{"code":200,"playlist":{"name":"公开歌单","trackCount":4,"trackIds":[{"id":"002"},{"id":9007199254740993},{"id":"002"},{"id":3}],"tracks":[{"id":9007199254740993,"name":"已有详情","ar":[{"name":"甲"}],"al":{"picUrl":"http://p1.music.126.net/embedded.jpg"},"dt":12000}]}}"#.utf8))
        case ("music.163.com", "GET", "/api/toplist/detail") where query == nil && request.value(forHTTPHeaderField: "Referer") == "https://music.163.com/":
            fixture = (200, "application/json", Data(#"{"code":200,"list":[{"id":713,"name":"网易云榜单","coverImgUrl":"http://p1.music.126.net/a.jpg","tracks":[{"first":"示例","second":"甲"}]},{"id":"713","name":"重复"},{"id":true,"name":"无效"}]}"#.utf8))
        case ("c.y.qq.com", "GET", "/v8/fcg-bin/fcg_myqq_toplist.fcg") where query?.contains(.init(name: "format", value: "json")) == true:
            fixture = (200, "application/json", Data(#"{"code":0,"data":{"topList":[{"id":"04","topTitle":"<em>QQ 榜单</em>","picUrl":"//y.gtimg.cn/top.jpg","songList":[{"songname":"单曲","singername":"乙"}]},{"id":5,"topTitle":"封面回退","picUrl":"https://y.gtimg.cn.example/cover.jpg"}]}}"#.utf8))
        case ("c.y.qq.com", "GET", "/v8/fcg-bin/fcg_v8_toplist_cp.fcg")
            where query?.contains(.init(name: "song_num", value: "50")) == true
               && query?.contains(.init(name: "type", value: "top")) == true:
            let id = query?.first(where: { $0.name == "topid" })?.value
            let offset = query?.first(where: { $0.name == "song_begin" })?.value
            switch (id, offset) {
            case ("4", "0"):
                fixture = (200, "application/json", Data(#"{"code":0,"song_begin":0,"topinfo":{"topID":"4"},"total_song_num":52,"songlist":[{"data":{"songmid":"Ab1","songname":"第一曲","albummid":"AbAlbum1"}},null,{"data":{"songmid":"Ab2","songname":"第二曲"}}]}"#.utf8))
            case ("4", "50"):
                fixture = (200, "application/json", Data(#"{"code":0,"song_begin":50,"topinfo":{"topID":4},"total_song_num":52,"songlist":[{"data":{"songmid":"Ab2","songname":"重复"}},{"data":{"songmid":"Ab3","songname":"第三曲","singer":[{"name":"乙"}]}}]}"#.utf8))
            case ("5", "0"):
                fixture = (200, "application/json", Data(#"{"code":0,"song_begin":0,"topinfo":{"topID":4},"total_song_num":0,"songlist":[]}"#.utf8))
            default: client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
            }
        case ("mobiles.kugou.com", "GET", "/api/v3/rank/list")
            where query?.contains(.init(name: "version", value: "9108")) == true && request.value(forHTTPHeaderField: "Cookie") == nil:
            fixture = (200, "application/json", Data(#"{"status":1,"errcode":0,"data":{"info":[{"rankid":9007199254740993,"rankname":"酷狗榜单","update_frequency":"每日更新","imgurl":"http://imge.kugou.com/mcommon/{size}/cover.jpg"}]}}"#.utf8))
        case ("mobiles.kugou.com", "GET", "/api/v3/rank/song")
            where query?.contains(.init(name: "rankid", value: "9007199254740993")) == true
               && query?.contains(.init(name: "pagesize", value: "50")) == true:
            guard let number = query?.first(where: { $0.name == "page" })?.value.flatMap({ Int($0) }), (1...5).contains(number) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
            }
            let rows = (1...50).map { value in
                let hash = String(format: "%032x", (number - 1) * 50 + value)
                return #"{"hash":"\#(hash)","songname":"榜单第 \#(number) 页","authors":[{"author_name":"甲"}],"duration":20,"image":"https://imge.kugou.com.invalid/bad.jpg","album_sizable_cover":"http://imge.kugou.com/stdmusic/{size}/rank-track.jpg"}"#
            }.joined(separator: ",")
            fixture = (200, "application/json", Data(#"{"status":1,"errcode":0,"data":{"total":500,"info":[\#(rows)]}}"#.utf8))
        case ("mobiles.kugou.com", "GET", "/api/v3/rank/song") where query?.contains(.init(name: "rankid", value: "6")) == true:
            fixture = (200, "application/json", Data(#"{"status":1,"data":{"total":0,"info":[]}}"#.utf8))
        case ("mobiles.kugou.com", "GET", "/api/v3/rank/song") where query?.contains(.init(name: "rankid", value: "7")) == true:
            fixture = (200, "application/json", Data(#"{"status":1,"data":{"total":3,"info":[]}}"#.utf8))
        case ("music.163.com", "GET", "/api/playlist/hottags"):
            fixture = (200, "application/json", Data(#"{"code":200,"tags":[{"name":"流行+A"},{"name":"流行+A"},{"name":"全部"}]}"#.utf8))
        case ("music.163.com", "GET", "/api/playlist/list")
            where query?.contains(.init(name: "cat", value: "流行+A")) == true && url.absoluteString.contains("%2B")
               && query?.contains(.init(name: "order", value: "hot")) == true:
            fixture = (200, "application/json", Data(#"{"code":200,"total":90,"more":false,"playlists":[{"id":713,"name":"网易热门","trackCount":4}]}"#.utf8))
        case ("c.y.qq.com", "GET", "/splcloud/fcgi-bin/fcg_get_diss_tag_conf.fcg"):
            fixture = (200, "application/json", Data(#"{"code":0,"data":{"categories":[{"categoryGroupName":"流派","items":[{"categoryId":10000000,"categoryName":"全部"},{"categoryId":6,"categoryName":"流行"},{"categoryId":"bad","categoryName":"无效"}]}]}}"#.utf8))
        case ("c.y.qq.com", "GET", "/splcloud/fcgi-bin/fcg_get_diss_by_tag.fcg")
            where query?.contains(.init(name: "categoryId", value: "6")) == true && query?.contains(.init(name: "sin", value: "15")) == true
               && query?.contains(.init(name: "ein", value: "29")) == true:
            fixture = (200, "application/json", Data(#"{"code":0,"data":{"sum":42,"list":[{"dissid":"713","dissname":"QQ 热门","creator":{"name":"乙"}}]}}"#.utf8))
        case ("c.y.qq.com", "GET", "/splcloud/fcgi-bin/fcg_get_diss_by_tag.fcg")
            where query?.contains(.init(name: "categoryId", value: "10000000")) == true:
            fixture = (200, "application/json", Data(#"{"code":0,"data":{"sum":0,"list":[]}}"#.utf8))
        case ("mobiles.kugou.com", "GET", "/api/v3/tag/list"):
            fixture = (200, "application/json", Data(#"{"status":1,"data":{"info":[{"name":"语种","children":[{"name":"华语","special_tag_id":3}]}]}}"#.utf8))
        case ("mobiles.kugou.com", "GET", "/api/v3/search/special")
            where query?.contains(.init(name: "keyword", value: "华语")) == true && query?.contains(.init(name: "page", value: "2")) == true:
            fixture = (200, "application/json", Data(#"{"status":1,"data":{"total":16,"info":[{"specialid":804,"specialname":"酷狗热门"}]}}"#.utf8))
        case ("music.163.com", "GET", "/api/search/get/web")
            where query?.contains(URLQueryItem(name: "s", value: "A+B & 音乐")) == true
                && query?.contains(URLQueryItem(name: "type", value: "1000")) == true:
            fixture = (200, "application/json", Data(#"{"code":200,"result":{"playlistCount":1,"playlists":[{"id":713,"name":"测试 &amp; 歌单","creator":{"nickname":"甲"},"trackCount":4}]}}"#.utf8))
        case ("music.163.com", "GET", "/api/song/detail/") where query?.contains(URLQueryItem(name: "ids", value: #"["002","3"]"#)) == true:
            fixture = (200, "application/json", Data(#"{"code":200,"songs":[{"id":"002","name":"补全曲目","artists":[{"name":"乙"}],"album":{"picUrl":"https://p1.music.126.net/completed.jpg"},"duration":23000}]}"#.utf8))
        case ("c.y.qq.com", "GET", "/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg")
            where query?.contains(URLQueryItem(name: "disstid", value: "713")) == true
                && query?.contains(URLQueryItem(name: "song_num", value: "30")) == true:
            let offset = query?.first(where: { $0.name == "song_begin" })?.value
            switch offset {
            case "0":
                fixture = (200, "application/json", Data(#"{"code":0,"cdlist":[{"disstid":713,"song_begin":0,"songnum":32,"songlist":[null,{"songmid":"First","songname":"第一页"}]}]}"#.utf8))
            case "30":
                fixture = (200, "application/json", Data(#"{"code":0,"cdlist":[]}"#.utf8))
            default: client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
            }
        case ("u.y.qq.com", "POST", "/cgi-bin/musicu.fcg") where request.value(forHTTPHeaderField: "Cookie") == nil:
            fixture = (200, "application/json", Data(#"{"code":0,"req_0":{"code":0,"data":{"code":0,"dirinfo":{"id":713,"songnum":32},"songlist":[{"mid":"First","title":"重复"},{"mid":"Last","title":"末页"}]}}}"#.utf8))
        case ("c.y.qq.com", "GET", "/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg")
            where query?.contains(URLQueryItem(name: "disstid", value: "713")) == true
                && query?.contains(URLQueryItem(name: "song_num", value: "200")) == true
                && request.value(forHTTPHeaderField: "Referer") == "https://y.qq.com/":
            fixture = (200, "application/json", Data(#"{"code":0,"cdlist":[{"disstid":700,"songlist":[]},{"disstid":713,"dissname":"QQ &amp; 公开歌单","total_song_num":"6","songlist":[{"songmid":"001AbC","songname":"首曲","singer":[{"name":"乙"}],"interval":100,"albummid":"00Album","albumid":7,"pay":{"token":"not-saved"}},null,{"songmid":"../invalid","songname":"无效"},{"songmid":"00Def","songname":"第二曲","interval":75},{"songmid":"001AbC","songname":"重复"},null]}]}"#.utf8))
        case ("nplserver.kuwo.cn", "GET", "/pl.svc")
            where query?.contains(URLQueryItem(name: "pid", value: "803")) == true
                && query?.contains(URLQueryItem(name: "rn", value: "50")) == true:
            let page = query?.first(where: { $0.name == "pn" })?.value.flatMap { Int($0) } ?? -1
            switch page {
            case 0:
                let rows = (1...50).map { #"{"id":"00\#($0)","name":"酷我 \#($0)","artist":"甲","duration":84,"albumpic":"http://img1.kuwo.cn/star/albumcover/a.jpg"}"# }.joined(separator: ",")
                fixture = (200, "application/json", Data(#"{"result":"ok","id":803,"pn":0,"title":"酷我 &amp; 歌单","total":53,"musiclist":[\#(rows)]}"#.utf8))
            case 1:
                fixture = (200, "application/json", Data(#"{"result":"ok","id":803,"pn":1,"total":53,"musiclist":[{"id":"0050","name":"重复"},null,{"id":"0053","name":"实际末曲"}]}"#.utf8))
            default:
                client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
            }
        case ("mobiles.kugou.com", "GET", "/api/v3/special/song")
            where query?.contains(URLQueryItem(name: "specialid", value: "804")) == true
                && query?.contains(URLQueryItem(name: "page", value: "1")) == true:
            fixture = (200, "application/json", Data(#"{"status":1,"data":{"total":2,"info":[{"hash":"0123456789ABCDEF0123456789ABCDEF","filename":"歌手甲 - <em>示例</em> - Live","duration":"120","trans_param":{"union_cover":"http://imge.kugou.com/stdmusic/{size}/cover.jpg"}},{"hash":"bad","filename":"无效"}]}}"#.utf8))
        case ("mobiles.kugou.com", "GET", "/api/v3/special/info") where query?.contains(URLQueryItem(name: "specialid", value: "804")) == true:
            fixture = (200, "application/json", Data(#"{"status":1,"data":{"specialid":804,"specialname":"酷狗公开歌单"}}"#.utf8))
        case ("fixture.invalid", "POST", "/resolve") where request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-www-form-urlencoded") == true:
            fixture = (200, "application/json", Data(#"{"url":"https://media.invalid/fixture.m4a"}"#.utf8))
        case ("fixture.invalid", "GET", "/bridge-fault/http"), ("fixture.invalid", "GET", "/bridge-fault/async"):
            fixture = (500, "text/plain", Data("Internal Server Error".utf8))
        case ("fixture.invalid", "GET", "/bridge-fault/ok"):
            fixture = (200, "application/json", Data(#"{"url":"https://media.invalid/parallel.m4a"}"#.utf8))
        case ("fixture.invalid", "GET", "/download") where url.query == "version=1":
            fixture = (200, "text/plain", Data("""
                // @name 链接音源
                lx.on('request', () => 'http://media.invalid/a%2Fb.mp3?sig=a%2Bb%2Fc&v=1')
                lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })
                """.utf8))
        case ("fixture.invalid", "GET", "/page.js"):
            fixture = (200, "text/html", Data("<!doctype html><title>预览</title>".utf8))
        case ("fixture.invalid", "GET", "/html-no-mime"):
            fixture = (200, "application/octet-stream", Data("  \n<html><title>登录页</title>".utf8))
        case ("fixture.invalid", "GET", "/missing.js"):
            fixture = (404, "text/plain", Data())
        case ("fixture.invalid", "GET", "/invalid-encoding"):
            fixture = (200, "application/octet-stream", Data([0xff]))
        case ("fixture.invalid", "GET", "/oversize"):
            fixture = (200, "application/javascript", Data(repeating: 0x41, count: 2 * 1024 * 1024 + 1))
        case ("fixture.invalid", "GET", "/incompatible"):
            fixture = (200, "application/javascript", Data("throw Error('private-token')".utf8))
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        var headers = ["Content-Type": fixture.mime]
        if url.host == "music.163.com", components?.path == "/api/voice/broadcast/channel/list", query?.contains(.init(name: "categoryId", value: "2")) == true {
            headers["Cache-Control"] = "public, No-StOrE"
        }
        let response = HTTPURLResponse(url: url, statusCode: fixture.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: fixture.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class OfflineAudioFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.scheme == "https", url.host == "offline.fixture.invalid",
              url.query == "sig=do-not-persist", request.httpMethod == "GET",
              request.value(forHTTPHeaderField: "Accept-Encoding") == "identity",
              request.value(forHTTPHeaderField: "Cookie") == nil, request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let audio: Data
        do { audio = try Data(contentsOf: directory.appendingPathComponent("AnhePlayer/Resources/\(url.path == "/second" ? "dusk" : "dawn").m4a")) }
        catch { client?.urlProtocol(self, didFailWithError: error); return }
        var body = audio, status = 200
        var headers = ["Content-Type": "application/octet-stream", "Content-Length": "\(audio.count)"]
        switch url.path {
        case "/first", "/second": break
        case "/expired":
            status = 403; body = Data("expired".utf8); headers["Content-Length"] = "\(body.count)"
        case "/no-store": headers["Cache-Control"] = "private, no-store"
        case "/partial": status = 206; headers["Content-Range"] = "bytes 0-\(audio.count - 1)/\(audio.count + 1)"
        case "/short-body": headers["Content-Length"] = "\(audio.count + 10)"
        case "/oversize": headers.removeValue(forKey: "Content-Length")
        case "/playlist":
            body = Data("#EXTM3U\n#EXT-X-VERSION:3\nhttps://offline.fixture.invalid/first\n".utf8)
            headers["Content-Length"] = "\(body.count)"
        default: client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class GlobalRadioFixture: URLProtocol {
    static let secureID = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
    static let insecureID = UUID(uuidString: "11111111-2222-4333-8444-555555555556")!
    static let duplicateNameID = UUID(uuidString: "11111111-2222-4333-8444-555555555557")!
    static let duplicateStreamID = UUID(uuidString: "11111111-2222-4333-8444-555555555558")!
    static let nextID = UUID(uuidString: "11111111-2222-4333-8444-555555555559")!
    static let stream = "https://fixture.radio.net/listen.m3u8?sig=not-stored"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.scheme == "https", url.host?.hasSuffix(".api.radio-browser.info") == true,
              request.value(forHTTPHeaderField: "Cookie") == nil, request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let first: [String: Any] = ["stationuuid": Self.secureID.uuidString, "name": "全球测试台",
            "country": "日本", "countrycode": "JP", "state": "Tokyo", "language": "日语", "lastcheckok": 1,
            "url_resolved": Self.stream, "bitrate": 320]
        let second: [String: Any] = ["stationuuid": Self.insecureID.uuidString, "name": "明文台",
            "lastcheckok": 1, "url": Self.stream, "url_resolved": "http://fixture.radio.net/direct"]
        let sameName: [String: Any] = ["stationuuid": Self.duplicateNameID.uuidString, "name": "全球测试台 Radio",
            "country": "日本", "countrycode": "JP", "state": "Tokyo", "lastcheckok": 1,
            "url_resolved": "https://fixture.radio.net/other.m3u8"]
        let sameStream: [String: Any] = ["stationuuid": Self.duplicateStreamID.uuidString, "name": "别名全球电台",
            "country": "美国", "countrycode": "US", "lastcheckok": 1,
            "url_resolved": "http://fixture.radio.net:80/listen.m3u8?sig=rotated"]
        let nextPageStation: [String: Any] = ["stationuuid": Self.nextID.uuidString, "name": "后一页新增台",
            "country": "韩国", "countrycode": "KR", "lastcheckok": 1,
            "url_resolved": "https://fixture.radio.net/next.m3u8"]
        let rows: [[String: Any]]
        switch url.path {
        case "/json/stations/search":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard query.contains(.init(name: "countrycode", value: "JP")),
                  query.contains(.init(name: "name", value: "测试")),
                  !query.contains(where: { ["language", "bitrateMin", "bitrateMax", "tag"].contains($0.name) }) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
            }
            if query.contains(.init(name: "offset", value: "0")) {
                rows = [first, second, sameName, sameStream] + Array(repeating: first, count: RadioBrowser.pageSize - 4)
            } else if query.contains(.init(name: "offset", value: String(RadioBrowser.pageSize))) {
                rows = [first, nextPageStation]
            } else { rows = [] }
        case "/json/stations/byuuid/\(Self.secureID.uuidString.lowercased())": rows = [first]
        case "/json/stations/byuuid/\(Self.insecureID.uuidString.lowercased())": rows = [second]
        default: client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rows) else { return }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class OfflinePresentationFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.scheme == "https", request.value(forHTTPHeaderField: "Cookie") == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = components?.queryItems
        var headers = ["Content-Type": "application/json", "Cache-Control": "public, max-age=86400"]
        let data: Data
        switch (components?.host, components?.path) {
        case ("music.163.com", "/api/song/lyric"):
            if query?.contains(.init(name: "id", value: "9007199254740993")) == true { headers["Cache-Control"] = "private, No-StOrE" }
            data = Data(#"{"code":200,"lrc":{"lyric":"[00:01.25]第一行\n[00:03.50]第二行"}}"#.utf8)
        case ("music.163.com", "/api/song/detail/"):
            let ids = query?.first { $0.name == "ids" }?.value
            let image: String
            switch ids {
            case "[9007199254740993]": image = "restricted"
            case "[884]": preconditionFailure("曲目已有有效封面，无需查询详情")
            case "[885]": image = "invalid"
            default: image = "cover"
            }
            data = Data(#"{"code":200,"songs":[{"album":{"picUrl":"https://p1.music.126.net/\#(image).png"}}]}"#.utf8)
        case ("p1.music.126.net", "/invalid.png"):
            headers["Content-Type"] = "image/png"
            data = Data("不是图片".utf8)
        case ("p1.music.126.net", "/cover.png"), ("p1.music.126.net", "/restricted.png"):
            headers["Content-Type"] = "image/png"
            if url.path == "/restricted.png" { headers["Cache-Control"] = "no-store" }
            let project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            do { data = try Data(contentsOf: project.appendingPathComponent("AnhePlayer/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png")) }
            catch { client?.urlProtocol(self, didFailWithError: error); return }
        default: client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class NoNetworkPresentationFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { preconditionFailure("离线资料、下载封面和电台不得发起封面请求") }
    override func stopLoading() {}
}

private actor QishuiFixture {
    let payload: Data
    let alwaysRejectToken: Bool
    var tokenCount = 0
    var received: [String] = []
    private var delayedSearch: CheckedContinuation<Void, Never>?
    private var searchStarted: CheckedContinuation<Void, Never>?
    private var didStart = false

    init(payload: Data, alwaysRejectToken: Bool = false) {
        self.payload = payload
        self.alwaysRejectToken = alwaysRejectToken
    }

    func response(to request: URLRequest) async throws -> (Data, Int) {
        let url = request.url!
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        precondition(parts.scheme == "https" && request.value(forHTTPHeaderField: "Cookie") == nil)
        let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } })
        precondition(query["device_id"]?.count == 19 && query["did"] == query["device_id"] && query["iid"] == query["device_id"])
        precondition(query["aid"] == "765213" && query["_timestamp"] == "1800000000" && UInt16(query["_nonce"] ?? "") != nil)
        precondition(request.value(forHTTPHeaderField: "User-Agent") == "LunaOpenSDK/1.0.10")
        let token = request.value(forHTTPHeaderField: "access-token")
        if url.host == "open.qishui.com" {
            precondition(parts.path == "/api/luna/v1/platform/client/token/get/")
            precondition(request.httpMethod == "GET" && token == nil && query["trigger_type"] == "cold_start")
            tokenCount += 1
            return (Data(#"{"err_no":0,"expires_time":1800000120,"client_token":"fixture-\#(tokenCount)"}"#.utf8), 200)
        }
        precondition(url.host == "open.douyin.com" && parts.path == "/api/luna/v1/platform/search/" && request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json; charset=UTF-8" && query["trigger_type"] == nil)
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let keyword = body["q"] as! String
        precondition(body["cursor"] as? String == "0" && body["search_type"] as? String == "track")
        precondition((body["search_id"] as? String).flatMap(UUID.init(uuidString:)) != nil && body["search_id"] as? String == body["from_search_id"] as? String)
        precondition((body["common_params"] as? [String: Any])?.isEmpty == true)
        received.append("\(keyword):\(token ?? "none")")
        if token == "fixture-1" || alwaysRejectToken {
            if keyword == "迟到" && !alwaysRejectToken {
                await withCheckedContinuation { continuation in
                    delayedSearch = continuation
                    didStart = true
                    searchStarted?.resume(); searchStarted = nil
                }
            }
            return (Data(#"{"err_no":0,"data":{"error_code":"28001008","result_groups":{"ignored":true}}}"#.utf8), 200)
        }
        return (payload, 200)
    }

    func waitForDelayedSearch() async {
        if didStart { return }
        await withCheckedContinuation { searchStarted = $0 }
    }

    func releaseDelayedSearch() { delayedSearch?.resume(); delayedSearch = nil }
}

@main
enum ProtocolSmoke {
    static func main() async throws {
        // Release 优化下断言可能直接 trap；保留实时阶段输出用于定位非 UI 回归。
        setbuf(stdout, nil)
        print("原生协议 smoke 开始")
        checkPlaybackOrder()
        checkOnlineMusicProgress()
        checkExpiredAudioLink()
        try await OnlineSearchSmoke.run()
        try await ArtistSearchSmoke.run()
        try await QishuiBatchSmoke.run()
        try await WebDAVCompanionSmoke.run()
        try await WebDAVDirectorySmoke.run()
        try await WebDAVSourceSmoke.run()
        try await DownloadQualitySmoke.run()
        try await OnlinePlaybackRecoverySmoke.run()
        try checkQQMusicCredentialScope()
        try checkAudioEffectsSettings()
        try await NeteaseRecommendationsSmoke.run()
        try await NeteaseMyPlaylistsSmoke.run()
        try await LocalImportDeadlineSmoke.run()
        try await LocalMusicShardSmoke.run()
        checkPlaybackQueueEditing()
        checkListOrdering()
        checkSongDetails()
        try QmcCryptoSmoke.run()
        try FeaturePortSmoke.run()
        checkNowPlayingArtworkState()
        func file(_ name: String) -> URL { URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(name) }
        let rows = try NeteaseCatalog.parse(Data(contentsOf: file("Tests/fixtures/catalog.json"))).tracks
        precondition(rows.count == 2 && rows[0].artist == "甲 / 乙" && rows[0].sourceId == "9007199254740993" && rows[1].sourceId == "002")
        let info = rows[0].sourceData!
        precondition(info.meta.songId == info.musicId && info.interval == "00:12")
        let search = try NeteaseCatalog.request(for: " A+B & 音乐 ")
        precondition(search.url!.absoluteString.contains("A%2BB"))
        try checkCatalogPagination()
        let form = try Web.scriptRequest(url: "https://fixture.invalid", options: ["method":"POST", "form":["value":"A+B & 音乐"]])
        precondition(String(decoding: form.httpBody!, as: UTF8.self) == "value=A%2BB%20%26%20%E9%9F%B3%E4%B9%90")
        precondition(Web.secureURL("https://user@fixture.invalid") == nil && Web.secureURL("http://fixture.invalid") == nil)
        try checkPlaybackAddresses()
        try checkNeteasePresentation(track: rows[0])
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let runtime = LXRuntime(session: URLSession(configuration: config)); defer { runtime.close() }
        let script = try checkSourceFile(file("Tests/fixtures/source.js"), temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        let bridgeURL = file("AnhePlayer/Resources/lx-bridge.js")
        let bridge = try String(contentsOf: bridgeURL, encoding: .utf8)
        try await runtime.start(script: script.script, name: script.name, bootstrap: bridge)
        let resolved = try await runtime.resolve(info)
        precondition(resolved.url.absoluteString == "https://media.invalid/fixture.m4a" && !resolved.upgradedToHTTPS)
        print("原生搜索映射 → JavaScriptCore 初始化 → HTTPS 模拟传输 → 播放地址：通过")
        try await checkSourceCallbackIsolation(bridge: bridge, info: info)
        try await checkSourceCancellation(bridge: bridge, info: info)
        try await checkQQCatalogAndPlayback(bridge: bridgeURL, netease: info,
                                            temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkKugouKuwoCatalog(bridge: bridgeURL)
        try await checkKugouKuwoLyrics()
        try await checkQishuiCatalog(bridge: bridgeURL, legacy: info)
        try await checkSynchronousSourceInitialization(bridge: bridgeURL)
        try await checkSourceActivation(bridge: bridgeURL, temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true), track: rows[0])
        try await checkSourceLeaseOwnership(bridge: bridgeURL, temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true), track: rows[0])
        try await checkListeningLibrary(tracks: rows, temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkWebDAV(temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkLocalPlaylists(tracks: rows, temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkOnlinePlaylistFavorites(temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkPlaylistBrowsing(temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkPlaylistBatchEditing(temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkLibraryBatchSelection(temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkNeteasePlaylistImport()
        try await checkQQPlaylistImport(temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkKugouKuwoPlaylistImport()
        try await checkPlaylistSearch()
        try await checkPublicCharts(bridge: bridgeURL)
        try await checkPopularPlaylists()
        try checkKuwoPublicDiscovery()
        try await checkRadioCatalog(temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkLocalMusic(mp3: file("Tests/fixtures/local/tagged.mp3"), flac: file("Tests/fixtures/local/sample.flac"),
                                  m4a: file("AnhePlayer/Resources/dawn.m4a"), withArtwork: file("Tests/fixtures/local/embedded-cover.mp3"),
                                  temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkWmaImport(flac: file("Tests/fixtures/local/sample.flac"),
                                 fixtures: file("native/wma/tests/fixtures"),
                                 temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        let m4aLyrics = try EmbeddedSongLyrics.readTags(at: file("Tests/fixtures/local/embedded-lyrics.m4a"))
        precondition(m4aLyrics == .timed([.init(seconds: 0.15, text: "M4A fixture lyric")]))
        try await checkSongMetadataMatching(temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        print("既有离线下载回归开始")
        try await checkOfflineDownloads(bridge: bridgeURL, tracks: rows, temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        print("MP3 封面回归开始")
        try await MP3ArtworkSmoke.run()
        try await checkLXPlaylistFile(bridge: bridgeURL, temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkPlaybackQuality(bridge: bridgeURL, temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        try await checkSupport()
    }

    @MainActor private static func checkOfflineDownloads(bridge: URL, tracks: [Track], temp: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let root = temp.appendingPathComponent("离线副本", isDirectory: true)
        let files = OfflineDownloadFiles(directory: root)
        let initial = try files.scan()
        precondition(initial.items.isEmpty && !OfflineDownloadFiles.canDownload(Track.samples[0]))
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [OfflineAudioFixture.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let presentationConfig = URLSessionConfiguration.ephemeral; presentationConfig.protocolClasses = [OfflinePresentationFixture.self]
        let presentationSession = URLSession(configuration: presentationConfig); defer { presentationSession.invalidateAndCancel() }
        let transport = SongPresentationTransport(session: presentationSession, forOfflineStorage: true)
        let rejectingConfig = URLSessionConfiguration.ephemeral; rejectingConfig.protocolClasses = [NoNetworkPresentationFixture.self]
        let rejectingSession = URLSession(configuration: rejectingConfig); defer { rejectingSession.invalidateAndCancel() }
        let rejecting = SongPresentationTransport(session: rejectingSession)
        let local = LocalMusicFiles(directory: temp.appendingPathComponent("本地曲库", isDirectory: true))
        func url(_ path: String) -> URL { URL(string: "https://offline.fixture.invalid/\(path)?sig=do-not-persist")! }
        func withDuration(_ track: Track, _ seconds: Int) -> Track {
            .init(source: track.source, sourceId: track.sourceId, title: track.title, artist: track.artist, seconds: seconds, sourceData: track.sourceData)
        }
        let first = tracks[0], second = withDuration(tracks[1], 12)
        func expectRejected(_ track: Track, path: String, issue: String? = nil, using store: OfflineDownloadFiles? = nil) async throws {
            do {
                let store = store ?? files
                let staged = try await store.stage(track, from: url(path), using: session)
                store.discard(staged)
                preconditionFailure("不应保存此响应：\(path)")
            } catch let error as PlayerIssue {
                if let issue { precondition(error.message.contains(issue), error.message) }
            } catch let error as URLError where path == "short-body" && error.code != .badURL {
                // URLSession 也可以在下载器收到结尾前先报告传输截断。
            }
        }
        try await expectRejected(first, path: "no-store", issue: "不保存")
        try await expectRejected(first, path: "partial", issue: "206")
        try await expectRejected(first, path: "short-body")
        try await expectRejected(first, path: "playlist", issue: "分段流")
        try await expectRejected(withDuration(first, 120), path: "first", issue: "试听片段")
        try await expectRejected(first, path: "oversize", issue: "128 MiB", using: .init(directory: root, byteLimit: 16_000))

        let cancel = Task {
            try await files.stage(first, from: url("first"), using: session) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { _ = try await cancel.value; preconditionFailure("取消后不能保留暂存副本") }
        catch is CancellationError { }
        let afterFailures = try fm.contentsOfDirectory(atPath: root.path)
        precondition(afterFailures.isEmpty)

        let listeningURL = temp.appendingPathComponent("listening.json"), playlistURL = temp.appendingPathComponent("playlists.json")
        let listening = ListeningLibrary(storageURL: listeningURL), playlists = LocalPlaylists(storageURL: playlistURL)
        listening.toggleFavorite(first)
        precondition(playlists.create("离线两首", tracks: [first, second]))
        precondition(listening.storeQueue(.init(tracks: [first, second], index: 0, seconds: 1.5)))

        let stage = try await files.stage(first, from: url("first"), using: session)
        defer { files.discard(stage) }
        precondition(files.address(for: first) == nil)
        let saved = try files.commit(stage)
        precondition(saved.record.track == first && saved.available && saved.record.format == .m4a)

        // 走真实音源回调、下载状态和发布流程，而不使用真实的外部服务。
        let script = temp.appendingPathComponent("offline-fixture.js")
        try Data("""
            const attempts = Object.create(null);
            lx.on(lx.EVENT_NAMES.request, ({ info }) => {
                const id = info.musicInfo.meta.songId;
                const count = attempts[id] = (attempts[id] || 0) + 1;
                const path = id === 'retry' && count === 1 ? 'no-store'
                    : (id === 'expired' && count === 1) || (id === 'expired-twice' && count <= 2) ? 'expired'
                    : 'second';
                return `https://offline.fixture.invalid/${path}?sig=do-not-persist`;
            });
            lx.send(lx.EVENT_NAMES.inited, { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } });
            """.utf8).write(to: script)
        let sources = SourceLibrary(storageURL: temp.appendingPathComponent("active.json"), bridgeURL: bridge)
        await sources.importFile(script)
        guard case .imported? = sources.feedback else { preconditionFailure("测试音源未启用") }
        let downloader = OfflineDownloads(sources: sources, files: files, session: session, presentationTransport: transport)
        await downloader.reload()
        func fixtureTrack(_ id: String) -> Track {
            NeteaseCatalog.track(from: ["id": id, "name": id, "dt": 12_000])!
        }
        func waitForDownload() async throws {
            for _ in 0..<400 {
                if downloader.job == nil { return }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            throw PlayerIssue("单曲下载没有在预期时间内结束。")
        }
        let retried = fixtureTrack("retry"), cancelled = fixtureTrack("cancelled")
        precondition(!downloader.start(first) && !downloader.start(Track.samples[0]))
        precondition(downloader.start(cancelled) && !downloader.start(second))
        let cancelledJob = downloader.job!.id
        downloader.cancel(cancelledJob)
        precondition(!downloader.start(second))
        try await waitForDownload()
        precondition(downloader.failure == nil && files.address(for: cancelled) == nil && files.address(for: second) == nil)

        precondition(downloader.start(retried))
        downloader.cancel(cancelledJob)
        precondition(downloader.job?.cancelling == false)
        try await waitForDownload()
        precondition(downloader.failure?.track == retried && downloader.failure?.message.contains("不保存") == true)
        precondition(files.address(for: second) == nil && files.address(for: retried) == nil)
        precondition(downloader.start(retried))
        try await waitForDownload()
        precondition(downloader.failure == nil && downloader.item(for: retried)?.available == true)
        precondition(downloader.start(second))
        try await waitForDownload()
        precondition(downloader.failure == nil && downloader.items.map(\.record.track) == [second, retried, first])

        let secondPresentation = files.presentation(for: second)!
        let timed = SongLyrics.timed([.init(seconds: 1.25, text: "第一行"), .init(seconds: 3.5, text: "第二行")])
        precondition(secondPresentation.lyrics() == timed, "新下载的定时歌词未保存或时间错位")
        let savedCover = secondPresentation.artwork()
        precondition(savedCover?.starts(with: [0xff, 0xd8]) == true, "新下载的封面未保存为可读取的 JPEG")
        let firstAudio = files.address(for: first)!.url
        let originalBytes = try Data(contentsOf: firstAudio)
        precondition(downloader.fillPresentation(for: first) && !downloader.start(cancelled))
        try await waitForDownload()
        let restricted = files.presentation(for: first)!
        precondition(restricted.lyrics() == nil && restricted.artwork() == nil && downloader.failure == nil)
        precondition(downloader.presentationMessage?.contains("音频不受影响") == true)
        let missingDownloadedCover = await PlaybackSongPresentation(local: local, downloads: files)
            .systemArtwork(for: first, allowsNetwork: true, using: rejecting)
        precondition(missingDownloadedCover == nil, "只有音频的下载副本不能回退到在线封面")
        let unchangedAudio = try Data(contentsOf: firstAudio)
        precondition(unchangedAudio == originalBytes)

        // 模拟旧下载只有音频；仅清除资料，再用已有副本补齐。
        let lyricsFile = secondPresentation.directory.appendingPathComponent("lyrics.json")
        let coverFile = secondPresentation.directory.appendingPathComponent("cover.jpg")
        try fm.removeItem(at: lyricsFile)
        let coverBefore = try Data(contentsOf: coverFile)
        let secondAudio = files.address(for: second)!.url
        let secondBefore = try Data(contentsOf: secondAudio)
        let revisionBefore = downloader.presentationVersions[second.id]
        precondition(downloader.fillPresentation(for: second))
        try await waitForDownload()
        let coverAfter = try Data(contentsOf: coverFile), audioAfter = try Data(contentsOf: secondAudio)
        precondition(secondPresentation.lyrics() == timed && coverAfter == coverBefore && audioAfter == secondBefore)
        precondition(downloader.presentationVersions[second.id] != revisionBefore)

        let restarted = OfflineDownloadFiles(directory: root)
        let scan = try restarted.scan()
        precondition(scan.unreadable == 0 && Set(scan.items.map(\.id)) == Set([first.id, second.id, retried.id]))
        let restoredPlaylist = LocalPlaylists(storageURL: playlistURL).lists[0].tracks
        let restoredLibrary = ListeningLibrary(storageURL: listeningURL)
        precondition(restoredPlaylist == [first, second] && restoredLibrary.favorites == [first] && restoredLibrary.queue?.tracks == restoredPlaylist)
        let offline = SourceLibrary(storageURL: temp.appendingPathComponent("empty.json"))
        for track in restoredPlaylist {
            let address = try await offline.playbackAddress(for: track, offlineDownloads: restarted)
            precondition(address.url.isFileURL && !address.upgradedToHTTPS)
            let audio = try await LocalMusicFiles.asset(at: address.url).loadTracks(withMediaType: .audio)
            precondition(!audio.isEmpty)
            let json = try String(contentsOf: address.url.deletingLastPathComponent().appendingPathComponent("song.json"), encoding: .utf8)
            precondition(!json.contains("do-not-persist") && !json.contains("offline.fixture.invalid"))
        }
        let firstFile = restarted.address(for: first)!.url
        try Data([0x00]).write(to: firstFile)
        let unavailable = try restarted.scan().items.first { $0.id == first.id }
        precondition(unavailable?.available == false && restarted.address(for: first) == nil)
        await downloader.reload(force: true)
        precondition(downloader.item(for: first)?.available == false && !downloader.start(first))
        let localPresentation = PlaybackSongPresentation(local: local, downloads: restarted)
        let restoredLyrics = try await localPresentation.lyrics(for: second, offlineOnly: false, using: rejecting)
        let restoredCover = try await localPresentation.artwork(for: second, offlineOnly: true, using: rejecting)
        precondition(restoredLyrics.isOffline && restoredLyrics.lyrics?.activeIndex(at: 3.5) == 1 && restoredCover == coverBefore)
        let absentLyrics = try await localPresentation.lyrics(for: retried, offlineOnly: false, using: rejecting)
        let absentCover = try await localPresentation.artwork(for: cancelled, offlineOnly: true, using: rejecting)
        precondition(absentLyrics.isOffline && absentLyrics.lyrics == nil && absentCover == nil)
        for allowsNetwork in [true, false] {
            let systemCover = await localPresentation.systemArtwork(for: second, allowsNetwork: allowsNetwork, using: rejecting)
            precondition(systemCover?.width == 640 && systemCover?.height == 640)
        }
        let online = try await localPresentation.lyrics(for: first, offlineOnly: false, using: .init(session: presentationSession))
        precondition(!online.isOffline && online.lyrics == timed)
        let missingArtwork = Track(source: "wy", sourceId: "881", title: "缺封面", artist: "甲", seconds: 20, sourceData: nil)
        let brokenArtwork = NeteaseCatalog.track(from: ["id": "882", "name": "坏封面",
            "al": ["picUrl": "https://p1.music.126.net/invalid.png"]])!
        let untrustedArtwork = NeteaseCatalog.track(from: ["id": "883", "name": "非允许图片地址",
            "album": ["picUrl": "https://p1.music.126.net.invalid/cover.png"]])!
        precondition(untrustedArtwork.sourceData?.meta.picUrl == nil)
        let imageTransport = SongPresentationTransport(session: presentationSession)
        for track in [missingArtwork, brokenArtwork] {
            let offlineCover = try await localPresentation.artwork(for: track, offlineOnly: true, using: imageTransport)
            let onlineCover = try await localPresentation.artwork(for: track, offlineOnly: false, using: imageTransport)
            precondition(offlineCover == nil && onlineCover.flatMap { SongArtworkImage.thumbnail($0) } != nil)
        }
        let catalogArtwork = NeteaseCatalog.track(from: ["id": "884", "name": "目录封面",
            "al": ["picUrl": "https://p1.music.126.net/restricted.png"]])!
        for track in [catalogArtwork, missingArtwork, brokenArtwork] {
            let cover = await localPresentation.systemArtwork(for: track, allowsNetwork: true, using: imageTransport)
            let offline = await localPresentation.systemArtwork(for: track, allowsNetwork: false, using: rejecting)
            precondition(cover?.width == 640 && cover?.height == 640 && offline == nil)
            precondition(restarted.presentation(for: track) == nil)
        }
        let badArtwork = Track(source: "wy", sourceId: "885", title: "无有效封面", artist: "甲", seconds: 20, sourceData: nil)
        let invalidCover = await localPresentation.systemArtwork(for: badArtwork, allowsNetwork: true, using: imageTransport)
        let station = Track(source: "radio", sourceId: "fixture", title: "电台", artist: "", seconds: 0, sourceData: nil)
        let radioCover = await localPresentation.systemArtwork(for: station, allowsNetwork: true, using: rejecting)
        precondition(invalidCover == nil && radioCover == nil)
        let sample = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("AnhePlayer/Resources/dawn.m4a")
        let importReport = try await local.importFiles([sample])
        let imported = importReport.added[0]
        let offlineFiles = OfflinePlaybackFiles(local: local, downloads: restarted)
        let mixed = [first, second, cancelled, imported.track, retried]
        precondition(playlists.create("混合歌单", tracks: mixed))
        let available = offlineFiles.availableTracks(in: playlists.lists[1].tracks)
        precondition(available == [second, imported.track, retried])
        precondition(offlineFiles.availableTracks(in: [first, cancelled]).isEmpty)
        let offlineDetails = try SongFileDetails.read(for: second, local: local, downloads: restarted)
        let missingDetails = try SongFileDetails.read(for: first, local: local, downloads: restarted)
        precondition(offlineDetails?.byteCount == Int64(secondBefore.count) && missingDetails == nil)
        for track in available {
            let address = try offlineFiles.address(for: track)
            precondition(address.url.isFileURL)
        }
        do {
            _ = try offlineFiles.address(for: first)
            preconditionFailure("离线队列不能对不可用副本回退到在线取流")
        } catch let issue as PlayerIssue { precondition(issue.message.contains("离线副本")) }
        precondition(ListeningLibrary(storageURL: listeningURL).queue?.offlineOnly == nil)
        let savedOffline = ListeningLibrary.QueueSnapshot(tracks: available, index: 1, seconds: 0.5, offlineOnly: true)
        precondition(listening.storeQueue(savedOffline) && ListeningLibrary(storageURL: listeningURL).queue == savedOffline)
        try restarted.remove(saved.record)
        try local.remove(imported)
        precondition(restarted.address(for: first) == nil && restarted.address(for: second) != nil)
        precondition(offlineFiles.availableTracks(in: mixed) == [second, retried])
        let fallback = try await sources.playbackAddress(for: first, offlineDownloads: restarted)
        precondition(!fallback.url.isFileURL)
        precondition(LocalPlaylists(storageURL: playlistURL).lists[0].tracks == restoredPlaylist && ListeningLibrary(storageURL: listeningURL).favorites == [first])
        precondition(LocalPlaylists(storageURL: playlistURL).lists[1].tracks == mixed)
        try restarted.remove(downloader.item(for: second)!.record)
        precondition(!fm.fileExists(atPath: lyricsFile.path) && !fm.fileExists(atPath: coverFile.path) && restarted.address(for: second) == nil)
        let removedSystemCover = await localPresentation.systemArtwork(for: second, allowsNetwork: false, using: rejecting)
        precondition(removedSystemCover == nil)
        precondition(LocalPlaylists(storageURL: playlistURL).lists[0].tracks == restoredPlaylist)

        let expired = fixtureTrack("expired"), expiredTwice = fixtureTrack("expired-twice")
        precondition(downloader.start(expired))
        try await waitForDownload()
        precondition(downloader.failure == nil && files.address(for: expired) != nil)
        precondition(downloader.start(expiredTwice))
        try await waitForDownload()
        precondition(downloader.failure?.track == expiredTwice && downloader.failure?.message.contains("已失效") == true)
        precondition(files.address(for: expiredTwice) == nil)
        let leftover = try fm.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".pending-") }
        precondition(leftover.isEmpty)
        print("离线下载：单曲互斥、取消和重试；离线歌单：保序筛选、仅使用本地副本与队列恢复验证通过")
        print("离线歌词与封面：下载时保存、补齐不重下音频、尊重 no-store、无网读取及随副本清理通过")
    }

    private static func checkWmaImport(flac: URL, fixtures: URL, temp: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let input = temp.appendingPathComponent("原始歌曲.WMA")
        try Data("fixture wma source".utf8).write(to: input)
        let original = try Data(contentsOf: input)
        let root = temp.appendingPathComponent("library")
        let converter = WmaFixtureConverter(flac: flac)
        let files = LocalMusicFiles(directory: root, wmaConverter: converter)
        let first = try await files.importFiles([input])
        guard let song = first.added.first else { preconditionFailure("WMA 应导入：\(first.rejected)") }
        precondition(song.format == .flac && song.originalName == "原始歌曲.WMA")
        let expectedID = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
        precondition(song.id == expectedID)
        let renamed = temp.appendingPathComponent("重命名.wma")
        try fm.copyItem(at: input, to: renamed)
        let duplicate = try await files.importFiles([renamed])
        precondition(duplicate.duplicates == 1)
        let playlist = try M3UPlaylistFile.parse(Data("#EXTM3U\n原始歌曲.WMA\n".utf8), name: "测试", songs: [song])
        precondition(playlist.tracks == [song.track])
        let address = try files.playbackAddress(for: song.track).url
        precondition(address.pathExtension == "flac")
        let entryNames = try fm.contentsOfDirectory(atPath: address.deletingLastPathComponent().path)
        precondition(!entryNames.contains("source.wma") && !entryNames.contains(where: { $0.hasSuffix(".wma") }))
        try fm.removeItem(at: address)
        let repaired = try await files.importFiles([renamed])
        precondition(repaired.added == [song] && fm.fileExists(atPath: address.path))
        try fm.removeItem(at: address)
        let invalidFlac = temp.appendingPathComponent("invalid.flac")
        try Data("not audio".utf8).write(to: invalidFlac)
        let invalidRepair = LocalMusicFiles(directory: root, wmaConverter: WmaFixtureConverter(flac: invalidFlac))
        let rejectedRepair = try await invalidRepair.importFiles([input])
        precondition(rejectedRepair.added.isEmpty && rejectedRepair.rejected.count == 1 && !fm.fileExists(atPath: address.path))
        let validRepair = try await files.importFiles([input])
        precondition(validRepair.added == [song])
        let afterImport = try Data(contentsOf: input)
        precondition(afterImport == original)

        let folder = temp.appendingPathComponent("folder")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: input, to: folder.appendingPathComponent("folder.WMA"))
        let folderFiles = LocalMusicFiles(directory: temp.appendingPathComponent("folder-library"), wmaConverter: converter)
        let folderReport = try await folderFiles.importFolder(folder)
        precondition(folderReport.added.first?.id == expectedID && folderReport.added.first?.originalName == "folder.WMA")

        let failureRoot = temp.appendingPathComponent("failure")
        let failing = LocalMusicFiles(directory: failureRoot, wmaConverter: WmaFixtureConverter(flac: flac, failure: .protected))
        let failed = try await failing.importFiles([input])
        precondition(failed.added.isEmpty && failed.rejected.first?.reason.contains("DRM") == true)
        let failedScan = try failing.scan()
        precondition(failedScan.songs.isEmpty)
        let cancelling = LocalMusicFiles(directory: failureRoot, wmaConverter: WmaFixtureConverter(flac: flac, failure: .cancelled))
        do { _ = try await cancelling.importFiles([input]); preconditionFailure("取消应中止导入") }
        catch is CancellationError { }
        let remaining = try fm.contentsOfDirectory(atPath: failureRoot.path)
        precondition(remaining.isEmpty)
        let cancellationFixture = WmaCancellationFixture()
        let cancellationRoot = temp.appendingPathComponent("cancel-running")
        let cancellableFiles = LocalMusicFiles(directory: cancellationRoot, wmaConverter: cancellationFixture)
        let task = Task.detached { try await cancellableFiles.importFiles([input]) }
        precondition(cancellationFixture.started.wait(timeout: .now() + 5) == .success)
        task.cancel()
        do { _ = try await task.value; preconditionFailure("运行中的转换应响应取消") }
        catch is CancellationError { }
        let afterCancellation = try fm.contentsOfDirectory(atPath: cancellationRoot.path)
        precondition(afterCancellation.isEmpty)

        #if canImport(AnheWMA)
        let real = LocalMusicFiles(directory: temp.appendingPathComponent("real"))
        let samples = ["standard-v1.wma", "standard-v2.wma", "pro-5.1.wma", "lossless-24.wma"]
            .map { fixtures.appendingPathComponent($0) }
        let imported = try await real.importFiles(samples)
        precondition(imported.added.count == samples.count && imported.rejected.isEmpty, "真实 WMA 导入失败：\(imported.rejected)")
        for track in imported.added.map(\.track) {
            let url = try real.playbackAddress(for: track).url
            precondition(url.pathExtension == "flac")
        }
        #endif
        print("WMA 导入：原文件身份、去重、缺失副本修复、失败和取消通过")
    }

    @MainActor private static func checkLocalMusic(mp3: URL, flac: URL, m4a: URL, withArtwork: URL, temp: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let root = temp.appendingPathComponent("曲库", isDirectory: true)
        let files = LocalMusicFiles(directory: root)
        let empty = try files.scan()
        precondition(empty.songs.isEmpty && empty.unavailable == 0)
        let renamed = temp.appendingPathComponent("另一个文件名.MP3")
        let malformed = temp.appendingPathComponent("损坏.flac")
        let unsupported = temp.appendingPathComponent("错误.txt")
        try fm.copyItem(at: mp3, to: renamed)
        try Data("#EXTM3U\nhttps://fixture.invalid/audio\n".utf8).write(to: malformed)
        try Data("text".utf8).write(to: unsupported)
        let original = try Data(contentsOf: renamed)
        let report = try await files.importFiles([mp3, malformed, flac, m4a, renamed, unsupported])
        precondition(report.added.map(\.format) == [.mp3, .flac, .m4a] && report.duplicates == 1 && report.rejected.count == 2)
        let tagged = report.added[0]
        precondition(tagged.title == "Fixture Sunrise" && tagged.artist == "Fixture Artist" && tagged.album == "Fixture Album")
        let fileDetails = try SongFileDetails.read(for: tagged.track, local: files, downloads: OfflineDownloadFiles(directory: temp.appendingPathComponent("no-downloads")))
        precondition(fileDetails?.format == "MP3" && fileDetails?.byteCount == Int64(original.count))
        precondition((fileDetails?.sampleRate ?? 0) > 0 && (fileDetails?.channelCount ?? 0) > 0)
        precondition(report.added.allSatisfy { $0.folderComponents == nil })
        precondition(LocalSong.matching(" sunrise\tALBUM ", in: report.added) == [tagged])
        precondition(LocalSong.matching("fixture artist", in: report.added) == [tagged])
        precondition(LocalSong.matching("sunrise missing", in: report.added).isEmpty)
        precondition(LocalSong.matching(" \n ", in: report.added) == report.added)
        let untagged = LocalSong(id: "other", title: "音频", artist: "", album: "", seconds: 1, format: .m4a)
        let albums = LocalSongGroup.collect([untagged, tagged], by: .album)
        let artists = LocalSongGroup.collect([untagged, tagged], by: .artist)
        precondition(albums.map(\.id.title) == ["Fixture Album", "未知专辑"] && albums.first?.id.contains(tagged) == true)
        precondition(artists.map(\.id.title) == ["Fixture Artist", "未知歌手"] && artists.last?.id.contains(untagged) == true)
        precondition(report.added[2].title == "dawn" && report.added[2].seconds == 12)
        let originalAfterImport = try Data(contentsOf: renamed)
        precondition(original == originalAfterImport && tagged.track.sourceData == nil && tagged.track.isLocal)

        let listeningURL = temp.appendingPathComponent("音乐历史.json"), playlistsURL = temp.appendingPathComponent("本地歌单.json")
        let listening = ListeningLibrary(storageURL: listeningURL), playlists = LocalPlaylists(storageURL: playlistsURL)
        let tracks = report.added.map(\.track)
        let snapshot = ListeningLibrary.QueueSnapshot(tracks: tracks, index: 1, seconds: 0.5)
        precondition(listening.storeQueue(snapshot) && playlists.create("离线测试", tracks: tracks))
        listening.toggleFavorite(tagged.track); listening.recordPlayback(tagged.track)
        let restored = ListeningLibrary(storageURL: listeningURL)
        precondition(restored.queue == snapshot && restored.favorites == [tagged.track] && restored.recent.first?.track == tagged.track)
        precondition(LocalPlaylists(storageURL: playlistsURL).lists.first?.tracks == tracks)

        let restarted = LocalMusicFiles(directory: root)
        let scan = try restarted.scan()
        precondition(scan.songs.count == 3 && scan.unavailable == 0)
        for track in restored.queue!.tracks {
            let address = try restarted.playbackAddress(for: track)
            precondition(address.url.isFileURL && address.url.deletingLastPathComponent().lastPathComponent == track.sourceId)
            let asset = LocalMusicFiles.asset(at: address.url)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            precondition(!audioTracks.isEmpty)
        }
        let savedURL = try restarted.playbackAddress(for: tagged.track).url
        try fm.removeItem(at: savedURL)
        let scannedMissing = try restarted.scan()
        precondition(scannedMissing.unavailable == 1 && scannedMissing.songs.count == 2)
        do { _ = try restarted.playbackAddress(for: tagged.track); preconditionFailure("缺失的副本不应解析成功") }
        catch is PlayerIssue { }
        let repaired = try await restarted.importFiles([renamed])
        precondition(repaired.added == [tagged])
        try restarted.remove(tagged)
        precondition(fm.fileExists(atPath: renamed.path))
        let addedAgain = try await restarted.importFiles([renamed])
        precondition(addedAgain.added.first?.track == tagged.track)
        let withoutLyrics = try await restarted.lyrics(for: tagged.track)
        precondition(withoutLyrics == nil)

        let artworkLibrary = LocalMusicFiles(directory: temp.appendingPathComponent("带封面曲库", isDirectory: true))
        let artworkImport = try await artworkLibrary.importFiles([withArtwork])
        guard let withCover = artworkImport.added.first else { preconditionFailure("带内嵌封面的测试音频未导入") }
        let presentation = PlaybackSongPresentation(local: artworkLibrary, downloads: .init(directory: temp.appendingPathComponent("空下载库")))
        let embeddedImage = await presentation.systemArtwork(for: withCover.track, allowsNetwork: false)
        precondition(embeddedImage?.width == 64 && embeddedImage?.height == 64, "系统封面应读到本地 MP3 的内嵌图片")
        try await checkEmbeddedSongLyrics(mp3: mp3, temp: temp)

        let folder = temp.appendingPathComponent("选中的文件夹", isDirectory: true)
        let subfolder = folder.appendingPathComponent("子目录", isDirectory: true)
        try fm.createDirectory(at: subfolder, withIntermediateDirectories: true)
        try fm.copyItem(at: mp3, to: subfolder.appendingPathComponent("Song.MP3"))
        try fm.copyItem(at: flac, to: folder.appendingPathComponent("Twilight.flac"))
        try fm.copyItem(at: m4a, to: subfolder.appendingPathComponent("Morning.m4a"))
        try fm.createSymbolicLink(at: folder.appendingPathComponent("out.mp3"), withDestinationURL: mp3)
        let lyricsURL = subfolder.appendingPathComponent("song.LRC")
        let lyric = "[00:00.10]第一行\n[00:00.50]第二行"
        try lyric.data(using: .utf16)!.write(to: lyricsURL)
        try Data("[00:00.20]错误目录".utf8).write(to: folder.appendingPathComponent("Song.lrc"))
        try Data([0xff, 0x00, 0xfe]).write(to: folder.appendingPathComponent("Twilight.lrc"))
        try fm.createSymbolicLink(at: subfolder.appendingPathComponent("Morning.lrc"), withDestinationURL: lyricsURL)
        let namedCover = subfolder.appendingPathComponent("sOnG.PNG")
        let commonCover = subfolder.appendingPathComponent("folder.png")
        let portrait = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABAAAAAYCAIAAAB8wupbAAAAGklEQVR4nGMwbC8iCTGMahjVMKphVANtNQAAkza/ELOOk0sAAAAASUVORK5CYII=")!
        let landscape = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABgAAAAQCAIAAACDRijCAAAAGklEQVR4nGMwbC+iCmIYNWjUoFGDRg2iDAEAlsW/EGZ7R/gAAAAASUVORK5CYII=")!
        try portrait.write(to: namedCover)
        try landscape.write(to: commonCover)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("cover.png"), withDestinationURL: namedCover)
        let folderLibrary = LocalMusicFiles(directory: temp.appendingPathComponent("文件夹曲库", isDirectory: true))
        let folderReport = try await folderLibrary.importFolder(folder)
        precondition(folderReport.added.count == 3 && folderReport.duplicates == 0 && folderReport.lyricsAdded == 1 && folderReport.artworkAdded == 2,
                     "文件夹样本：音频 \(folderReport.added.map(\.format))，重复 \(folderReport.duplicates)，歌词 \(folderReport.lyricsAdded)，拒绝 \(folderReport.rejected)")
        precondition(folderReport.rejected.map(\.name) == ["Twilight.lrc"])
        let groupedSongs = try folderLibrary.scan().songs
        let groups = LocalSongGroup.collect(groupedSongs, by: .folder)
        let topLabels = ["选中的文件夹"], subLabels = ["选中的文件夹", "子目录"]
        precondition(groups.count == 2 && groups.first { $0.id.labels == topLabels }?.count == 1)
        let subGroup = groups.first { $0.id.labels == subLabels }!
        precondition(subGroup.count == 2 && Set(groupedSongs.filter { subGroup.id.contains($0) }.map(\.track.id)) == [tracks[0].id, tracks[2].id])
        precondition(Set(groupedSongs.map(\.track.id)) == Set(tracks.map(\.id)))
        let copiedLyrics = try await folderLibrary.lyrics(for: tagged.track)
        guard case .timed(let lines)? = copiedLyrics else { preconditionFailure("应从同目录的 UTF-16 LRC 得到时间轴") }
        precondition(lines.map(\.text) == ["第一行", "第二行"] && copiedLyrics?.activeIndex(at: 0.5) == 1)
        let noLinkedLyrics = try await folderLibrary.lyrics(for: report.added[2].track)
        precondition(noLinkedLyrics == nil)
        let named = try await folderLibrary.artwork(for: tagged.track)
        let common = try await folderLibrary.artwork(for: tracks[2])
        let outside = try await folderLibrary.artwork(for: tracks[1])
        precondition(named.flatMap(SongArtworkImage.thumbnail)?.width == 16 && common.flatMap(SongArtworkImage.thumbnail)?.width == 24
                     && outside == nil && folderReport.presentationChanged == Set([tracks[0].id, tracks[2].id]))
        try Data("[00:00.20]不覆盖已导入的歌词".utf8).write(to: lyricsURL)
        try landscape.write(to: namedCover)
        let repeatedFolder = try await folderLibrary.importFolder(folder)
        let afterRepeat = try await folderLibrary.lyrics(for: tagged.track)
        let artworkAfterRepeat = try await folderLibrary.artwork(for: tagged.track)
        precondition(repeatedFolder.duplicates == 3 && repeatedFolder.lyricsAdded == 0 && repeatedFolder.foldersAssigned == 0 && afterRepeat == copiedLyrics)
        precondition(repeatedFolder.artworkAdded == 0 && artworkAfterRepeat == named)
        let supplemented = try await restarted.importFolder(folder)
        let supplementedLyrics = try await restarted.lyrics(for: tagged.track)
        precondition(supplemented.duplicates == 3 && supplemented.added.isEmpty && supplemented.foldersAssigned == 3 && supplemented.lyricsAdded == 1 && supplementedLyrics != nil)
        let supplementedSongs = try restarted.scan().songs
        precondition(supplementedSongs.first { $0.id == tagged.id }?.folderComponents == subLabels)
        precondition(supplementedSongs.first { $0.id == tagged.id }?.track == tagged.track)
        let otherFolder = temp.appendingPathComponent("同内容的另一个文件夹", isDirectory: true)
        try fm.createDirectory(at: otherFolder, withIntermediateDirectories: false)
        try fm.copyItem(at: mp3, to: otherFolder.appendingPathComponent("same.mp3"))
        let otherReport = try await restarted.importFolder(otherFolder)
        let afterOtherImport = try restarted.scan().songs
        precondition(otherReport.duplicates == 1 && otherReport.foldersAssigned == 0 && Set(afterOtherImport.map(\.id)) == Set(tracks.map(\.sourceId)))
        precondition(afterOtherImport.first { $0.id == tagged.id }?.folderComponents == subLabels)
        try checkM3U(folderLibrary: folderLibrary, tracks: tracks, temp: temp)
        let forged = Track(source: "local", sourceId: "../另一个文件名.MP3", title: "非法路径", artist: "", seconds: 1, sourceData: nil)
        do { _ = try restarted.playbackAddress(for: forged); preconditionFailure("不应按队列中的任意路径访问文件") }
        catch is PlayerIssue { }
        print("本地音乐：MP3/M4A/FLAC、离线队列、曲库搜索、文件夹分类和 LRC 关联验证通过")
    }

    private static func checkEmbeddedSongLyrics(mp3: URL, temp: URL) async throws {
        func synchsafe(_ size: Int) -> Data { Data([21, 14, 7, 0].map { UInt8((size >> $0) & 127) }) }
        func little(_ size: Int) -> Data { Data([0, 8, 16, 24].map { UInt8((size >> $0) & 255) }) }
        let payload = Data([3, 0x65, 0x6e, 0x67, 0]) + Data("[00:00.25]内嵌行".utf8)
        let frame = Data("USLT".utf8) + synchsafe(payload.count) + Data([0, 0]) + payload
        let id3 = Data([0x49, 0x44, 0x33, 4, 0, 0]) + synchsafe(frame.count) + frame
        let original = try Data(contentsOf: mp3)
        let previousTagSize = original.starts(with: [0x49, 0x44, 0x33])
            ? 10 + original[6..<10].reduce(0) { ($0 << 7) | Int($1) } : 0
        let audio = temp.appendingPathComponent("embedded-lyrics.mp3")
        try (id3 + Data(original.dropFirst(previousTagSize))).write(to: audio)
        let files = LocalMusicFiles(directory: temp.appendingPathComponent("embedded-lyrics-library"))
        let imported = try await files.importFiles([audio])
        guard let track = imported.added.first?.track else { preconditionFailure("应支持带歌词标签的 MP3") }
        let stored = try await files.lyrics(for: track)
        precondition(stored == .timed([.init(seconds: 0.25, text: "内嵌行")]))
        let tags = Data("LYRICS=纯文本歌词".utf8)
        let block = little(0) + little(1) + little(tags.count) + tags
        let flac = temp.appendingPathComponent("vorbis-tags.flac")
        try (Data("fLaC".utf8) + Data([0x84, 0, 0, UInt8(block.count)]) + block).write(to: flac)
        let vorbis = try EmbeddedSongLyrics.readTags(at: flac)
        precondition(vorbis == .plain("纯文本歌词"))
        try (Data("fLaC".utf8) + Data([0x84, 0, 0, 8, 255, 255, 255, 255, 0, 0, 0, 0])).write(to: flac)
        let corrupt = try EmbeddedSongLyrics.readTags(at: flac)
        precondition(corrupt == nil)
    }

    private actor MatchCalls {
        var searches = 0, requests = 0
        func searched() { searches += 1 }
        func fetched() { requests += 1 }
        func counts() -> (Int, Int) { (searches, requests) }
    }

    private static func checkSongMetadataMatching(temp: URL) async throws {
        let target = Track(source: "qs", sourceId: "530", title: "同一首歌", artist: "甲 / 乙", seconds: 210, sourceData: nil)
        func track(_ platform: MusicPlatform, _ id: String, _ title: String = "同一首歌", _ artist: String = "乙 & 甲", _ duration: Int = 211) -> Track {
            Track(source: platform.rawValue, sourceId: id, title: title, artist: artist, seconds: duration, sourceData: nil)
        }
        let correct = track(.qq, "Ab1"), duplicate = track(.qq, "Ab2")
        let live = track(.netease, "31", "同一首歌（Live）")
        let long = track(.kuwo, "43", "同一首歌", "乙 / 甲", 228)
        let namesake = track(.kugou, "44", "同一首歌", "另一位歌手")
        let query = SongMetadataMatcher.queries(for: target)[0]
        let ranked = SongMetadataMatcher.rank([live, long, namesake, correct, duplicate, correct], for: target, query: query)
        precondition(ranked.count == 5 && Set(ranked.filter(\.strict).map(\.id)) == [correct.id, duplicate.id])
        precondition(SongMetadataMatcher.unambiguous(ranked).isEmpty)
        let filename = Track(source: "local", sourceId: "test", title: "甲 - 同一首歌", artist: "未知歌手", seconds: 210, sourceData: nil)
        precondition(SongMetadataMatcher.queries(for: filename).map(\.title) == ["同一首歌", "甲"])
        let calls = MatchCalls()
        let lyrics = SongLyrics.plain("来自匹配候选")
        let matcher = SongMetadataMatcher(search: { platform, _ in
            await calls.searched()
            return [correct, live, long, namesake].filter { $0.source == platform.rawValue }
        }, fetch: { candidate, kind in
            await calls.fetched()
            guard candidate.id == correct.id else { return nil }
            return kind == .lyrics ? .lyrics(lyrics) : .artwork(Data([0x01]))
        })
        let presentation = PlaybackSongPresentation(local: .init(directory: temp), downloads: .init(directory: temp), matcher: matcher)
        let blocked = try await presentation.lyrics(for: target, offlineOnly: true, autoMatch: true, selected: lyrics)
        let disabled = try await presentation.lyrics(for: target, offlineOnly: false)
        let blockedCover = try await presentation.artwork(for: target, offlineOnly: true, autoMatch: true, selected: Data([1]))
        let before = await calls.counts()
        precondition(blocked.lyrics == nil && blocked.isOffline && disabled.lyrics == nil && blockedCover == nil && before.0 == 0 && before.1 == 0)
        let matched = try await presentation.lyrics(for: target, offlineOnly: false, autoMatch: true)
        let matchedCover = try await presentation.artwork(for: target, offlineOnly: false, autoMatch: true)
        let after = await calls.counts()
        precondition(matched.lyrics == lyrics && !matched.isOffline && matchedCover == Data([1]) && after.0 == 4 && after.1 == 2)
        let manual = try await matcher.candidates(for: target, query: query, refresh: true)
        precondition(manual.first?.id == correct.id && manual.contains { $0.id == live.id && !$0.strict })
        print("歌词与封面：版本冲突、时长、手动候选、缺失资料兜底及离线不联网验证通过")
    }

    @MainActor private static func checkM3U(folderLibrary: LocalMusicFiles, tracks: [Track], temp: URL) throws {
        let fixture = "\u{FEFF}" + [
            "#EXTM3U", "#PLAYLIST:离线播放列表", #"C:\Music\TWILIGHT.FLAC"#,
            "android_id, /storage/emulated/0/Music/Song.mp3", "./unused/Song.MP3",
            "#EXTINF:1,Fixture Artist - Fixture Sunrise", "https://fixture.invalid/Song.mp3",
            "#EXTINF:12,Morning", "../其他目录/OldName.m4a", "file:///tmp/Song.MP3", "missing.mp3"
        ].joined(separator: "\r\n")
        // 同名文件不在清单所在目录；只能通过已导入曲库匹配。
        let m3u = temp.appendingPathComponent("迁移.M3U8")
        try Data(fixture.utf8).write(to: m3u)
        let preview = try M3UPlaylistFile.read(from: m3u, music: folderLibrary)
        precondition(preview.title == "离线播放列表" && preview.total == 7 && preview.tracks.map(\.id) == [tracks[1].id, tracks[0].id, tracks[2].id])
        let playlists = LocalPlaylists(storageURL: temp.appendingPathComponent("m3u-playlists.json"))
        precondition(playlists.lists.isEmpty && playlists.create(preview.title, tracks: preview.tracks))
        let id = playlists.lists[0].id
        precondition(playlists.add(preview.tracks, to: id) && playlists.lists[0].tracks == preview.tracks)

        let song = try folderLibrary.scan().songs.first { $0.track.id == tracks[0].id }!
        var ambiguous = LocalSong(id: String(repeating: "a", count: 64), title: song.title, artist: "Other Artist", album: "", seconds: song.seconds, format: .mp3)
        ambiguous.originalName = song.originalName
        let skipped = try M3UPlaylistFile.parse(Data("Song.mp3".utf8), name: "测试", songs: [song, ambiguous])
        let selected = try M3UPlaylistFile.parse("#EXTINF:1,Fixture Artist - Fixture Sunrise\nSong.mp3".data(using: .utf16)!,
                                                  name: "测试", songs: [song, ambiguous])
        precondition(skipped.tracks.isEmpty && selected.tracks == [song.track])
        do {
            _ = try M3UPlaylistFile.parse(Data("#EXTM3U\n#EXT-X-VERSION:3\nSong.mp3".utf8), name: "HLS", songs: [song])
            preconditionFailure("不要将 HLS 当作本地歌单")
        } catch let error as PlayerIssue { precondition(error.message.contains("HLS")) }
        let legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(song)) as! [String: Any]
        let oldRecord = try JSONSerialization.data(withJSONObject: legacy.filter { $0.key != "originalName" && $0.key != "folderComponents" })
        let restored = try JSONDecoder().decode(LocalSong.self, from: oldRecord)
        precondition(restored.originalName == nil && restored.folderComponents == nil && restored.track == song.track)
        precondition(LocalSongGroup.collect([restored], by: .folder).first?.id.title == "未分文件夹")
        print("本地 M3U：曲库匹配、原顺序、歧义跳过与 HLS 拒绝通过")
    }

    @MainActor private static func checkWebDAV(temp: URL) async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [WebDAVFixtureProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        func client(_ folder: String) throws -> WebDAVClient {
            let profile = try WebDAVConfiguration(address: "https://webdav.invalid/\(folder)", username: "fixture", password: "pass", autoSync: false)
            return WebDAVClient(profile, session: session)
        }
        for address in ["http://webdav.invalid", "https://user@webdav.invalid", "https://webdav.invalid/?token=x", "https://webdav.invalid/#x"] {
            let rejected = try? WebDAVConfiguration(address: address, username: "fixture", password: "pass", autoSync: false)
            precondition(rejected == nil)
        }
        let dav = try client("dav")
        try await dav.check()
        let davTarget = try await dav.prepareForWriting()
        guard let file = try await dav.read(from: davTarget) else { preconditionFailure("应读取到安卓格式备份") }
        precondition(file.etag == "\"snapshot\"")
        let remote = try WebDAVBackup.decode(file.data)
        let preview = remote.preview
        precondition(preview.favorites == 1 && preview.stations == 1 && preview.songs == 1 && preview.skipped == 1 && !preview.canReplace)
        let online = Track(source: "wy", sourceId: "0007", title: "本机在线条目", artist: "甲", seconds: 12, sourceData: nil)
        let localOnly = Track(source: "local", sourceId: "local-only", title: "只在本机", artist: "", seconds: 0, sourceData: nil)
        let original = WebDAVLocalState(playlists: [.init(id: UUID(), name: "共同歌单", tracks: [online, localOnly])], favorites: [localOnly], stations: [])
        let combined = remote.merging(original.export())
        precondition(combined.hasChanges)
        let encoded = try combined.document.encode()
        let encodedObject = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        precondition((encodedObject?["futureRoot"] as? [String: Any])?["keep"] as? Bool == true)
        let encodedSheets = encodedObject?["musicSheets"] as? [[String: Any]]
        precondition(encodedSheets?.first(where: { $0["id"] as? String == "android-original" })?["futureSheet"] as? String == "keep")
        let decoded = try WebDAVBackup.decode(encoded)
        let stable = try original.importing(decoded, replacing: false)
        precondition(stable.favorites.map(\.sourceId) == ["local-only", "9007199254740993"])
        precondition(stable.playlists.count == 1 && stable.playlists[0].id == original.playlists[0].id
                     && stable.playlists[0].backupID == "android-original" && stable.playlists[0].tracks.map(\.sourceId) == ["0007", "local-only", "Ab1"])
        precondition(stable.stations.count == 1 && !decoded.merging(stable.export()).hasChanges)
        precondition(decoded.sheets.last?.rows.first?["extra"] as? String == "keep")
        let imported = try stable.importing(remote, replacing: true)
        precondition(imported.playlists[0].tracks.map(\.sourceId) == ["local-only", "Ab1"])
        let outbound = try stable.export().encode()
        precondition(!String(decoding: outbound, as: UTF8.self).contains("ignore.invalid"))
        precondition(String(decoding: outbound, as: UTF8.self).contains("/m3u/stations/byuuid/"))
        precondition((try? WebDAVBackup.decode(Data(#"{"version":2,"musicSheets":[]}"#.utf8))) == nil)
        let aliases = try WebDAVBackup.decode(Data(#"{"version":1,"musicSheets":[{"id":"favorite","title":"默认收藏","musicList":[{"platform":"网易云音乐","id":"wy@0007","title":"同曲","url":"https://ignore.invalid/live"},{"platform":"demo-tx","id":"QQ音乐@AbC","title":"QQ","songmid":"AbC","strMediaMid":"Media1","albumMid":"AlBum","songId":9876543210987654321},{"platform":"酷我音乐","id":"kw@music_008","title":"酷我"},{"platform":"汽水音乐","id":"qishui@9007199254740993","title":"汽水"},{"platform":"酷狗音乐","id":"HASH_KG_1","title":"酷狗","hash":"HASH_KG_1","albumAudioId":123456789},{"platform":"mg","id":"mg@1","title":"仅在远端"},{"platform":"酷狗概念版","id":"00112233445566778899aabbccddeeff","title":"不支持"},{"platform":"网易云音乐","id":"tx@ABC","title":"来源冲突"}]}]}"#.utf8))
        let existingAliases = WebDAVLocalState(playlists: [], favorites: [online], stations: [])
        precondition(!aliases.merging(existingAliases.export()).hasChanges)
        let importedAliases = try existingAliases.importing(aliases, replacing: false)
        precondition(importedAliases.favorites.map(\.id) == ["wy_0007", "tx_AbC", "kw_008", "qs_9007199254740993", "kg_HASH_KG_1"])
        precondition(importedAliases.favorites[0].source == "wy" && importedAliases.favorites[0].sourceId == "0007"
                     && importedAliases.favorites[0].sourceData?.source == "wy" && importedAliases.favorites[0].sourceData?.meta.songId == "0007")
        precondition(importedAliases.favorites[1].sourceData?.songmid == "AbC" && importedAliases.favorites[1].sourceData?.source == "tx")
        precondition(importedAliases.favorites[1].sourceData?.lxFile?.numericSongID == "9876543210987654321"
                     && importedAliases.favorites[1].sourceData?.lxFile?.strMediaMid == "Media1"
                     && importedAliases.favorites[1].sourceData?.lxFile?.albumMid == "AlBum")
        precondition(importedAliases.favorites[4].sourceData?.lxFile?.albumAudioId == "123456789")
        precondition(aliases.preview.skipped == 3 && !aliases.preview.canReplace)
        let aliasesExport = try importedAliases.export().encode()
        let aliasesRows = try WebDAVBackup.decode(aliasesExport).sheets[0].rows
        precondition(aliasesRows[0]["platform"] as? String == "网易云音乐" && aliasesRows[0]["id"] as? String == "wy@0007")
        precondition(aliasesRows[1]["platform"] as? String == "demo-tx" && aliasesRows[1]["id"] as? String == "QQ音乐@AbC")
        precondition(aliasesRows[1]["songId"] as? String == "9876543210987654321" && aliasesRows[1]["strMediaMid"] as? String == "Media1"
                     && aliasesRows[1]["albumMid"] as? String == "AlBum")
        precondition(aliasesRows[4]["platform"] as? String == "酷狗音乐" && aliasesRows[4]["id"] as? String == "HASH_KG_1"
                     && aliasesRows[4]["hash"] as? String == "HASH_KG_1" && aliasesRows[4]["albumAudioId"] as? String == "123456789")
        precondition(!String(decoding: aliasesExport, as: UTF8.self).contains("ignore.invalid"))
        let syntheticBackup = try WebDAVBackup.decode(Data(#"{"version":1,"musicSheets":[{"id":"favorite","title":"默认收藏","musicList":[{"platform":"wy","id":"wy@128000","title":"旧备份占位","types":[{"type":"128k"}]}]}]}"#.utf8))
        let syntheticTrack = syntheticBackup.sheets[0].rows.first.flatMap { WebDAVBackup.track($0) }
        precondition(syntheticTrack?.sourceData?.meta.downloadQualitySynthetic == true)
        let detailedBackup = try WebDAVBackup.decode(Data(#"{"version":1,"musicSheets":[{"id":"favorite","title":"默认收藏","musicList":[{"platform":"wy","id":"wy@128001","title":"真实 128k","types":[{"type":"128k","size":"3.1MB"}]}]}]}"#.utf8))
        let detailedTrack = detailedBackup.sheets[0].rows.first.flatMap { WebDAVBackup.track($0) }
        precondition(detailedTrack?.sourceData?.meta.downloadQualitySynthetic == nil)
        let numericQQ = WebDAVBackup.track(["platform": "tx", "id": 123456, "title": "MusicFree QQ", "songmid": "AbCdEf"])
        precondition(numericQQ?.sourceId == "AbCdEf" && numericQQ?.sourceData?.songmid == "AbCdEf"
                     && numericQQ?.sourceData?.lxFile?.numericSongID == "123456")
        let numericQQRow = numericQQ.flatMap { WebDAVBackup.row(for: $0) }
        precondition(numericQQRow?["platform"] as? String == "tx" && numericQQRow?["id"] as? String == "123456"
                     && numericQQRow?["songmid"] as? String == "AbCdEf" && numericQQRow?["songId"] as? String == "123456")
        let metaQQ = WebDAVBackup.track(["platform": "tx", "id": "tx@123456", "title": "meta QQ", "meta": ["songId": "GhIjKl"] as [String: Any]])
        precondition(metaQQ?.sourceId == "GhIjKl" && metaQQ?.sourceData?.lxFile?.numericSongID == "123456")
        let ridKuwo = WebDAVBackup.track(["platform": "kw", "id": "kw@music_123", "rid": "456", "title": "酷我 rid"])
        precondition(ridKuwo?.sourceId == "456" && ridKuwo?.sourceData?.songmid == "456")
        let ridKuwoRow = ridKuwo.flatMap { WebDAVBackup.row(for: $0) }
        precondition(ridKuwoRow?["platform"] as? String == "kw" && ridKuwoRow?["id"] as? String == "kw@music_123"
                     && ridKuwoRow?["songmid"] as? String == "456")
        let rawQQ = WebDAVBackup.track(["platform": "QQ音乐", "id": "tx@001ABC", "title": "稻香", "media_mid": "002DEF",
                                        "raw": ["songid": 102065756, "albummid": "003ALB"] as [String: Any]])
        precondition(rawQQ?.sourceId == "001ABC" && rawQQ?.sourceData?.lxFile?.strMediaMid == "002DEF"
                     && rawQQ?.sourceData?.lxFile?.albumMid == "003ALB" && rawQQ?.sourceData?.lxFile?.numericSongID == "102065756")
        let protocolCover = WebDAVBackup.track(["platform": "网易云音乐", "id": "网易云音乐@186016", "title": "晴天",
                                                "artwork": "//p1.music.126.net/cover.jpg"])
        precondition(protocolCover?.sourceId == "186016" && protocolCover?.sourceData?.meta.picUrl?.contains("p1.music.126.net/cover.jpg") == true)
        let richInfo = MusicInfo(id: "wy_0007", songmid: "0007", name: "完整元数据", singer: "甲", source: "wy", interval: "00:12",
                                 meta: .init(songId: "0007", albumName: "专辑", albumId: "9", qualitys: [.init(type: "flac")],
                                             _qualitys: ["flac": .init(size: "10M")], picUrl: "https://p1.music.126.net/cover.jpg"))
        let localRich = Track(source: "wy", sourceId: "0007", title: "本机标题", artist: "本机歌手", seconds: 12, sourceData: richInfo)
        let remoteSimple = try WebDAVBackup.decode(Data(#"{"version":1,"musicSheets":[{"id":"favorite","title":"默认收藏","musicList":[{"platform":"wy","id":"wy@0007","title":"远端标题","artist":"远端歌手"}]}]}"#.utf8))
        let mergedRich = try WebDAVLocalState(playlists: [], favorites: [localRich], stations: []).importing(remoteSimple, replacing: false)
        precondition(mergedRich.favorites.count == 1 && mergedRich.favorites[0].sourceData == richInfo
                     && mergedRich.favorites[0].title == "本机标题" && mergedRich.favorites[0].backupOrigin?.id == "wy@0007")
        let mergedFill = try WebDAVLocalState(playlists: [], favorites: [Track(source: "wy", sourceId: "0007", title: "本机标题", artist: "本机歌手", seconds: 12, sourceData: nil)], stations: []).importing(remoteSimple, replacing: false)
        precondition(mergedFill.favorites[0].sourceData?.songmid == "0007" && mergedFill.favorites[0].sourceData?.source == "wy"
                     && mergedFill.favorites[0].title == "本机标题")
        try await dav.write(encoded, replacing: file, to: davTarget)
        let empty = try client("empty")
        let emptyTarget = try await empty.prepareForWriting()
        let absent = try await empty.read(from: emptyTarget); precondition(absent == nil)
        try await empty.write(outbound, replacing: nil, to: emptyTarget)
        for (folder, expected) in [("race", "已变更"), ("weak", "ETag")] {
            let other = try client(folder)
            let target = try await other.prepareForWriting()
            guard let previous = try await other.read(from: target) else { preconditionFailure("测试服务器已有文件") }
            do { try await other.write(outbound, replacing: previous, to: target); preconditionFailure("不应覆盖云端") }
            catch let error as PlayerIssue { precondition(error.message.contains(expected)) }
        }

        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let listening = ListeningLibrary(storageURL: temp.appendingPathComponent("listening.json"))
        let queue = ListeningLibrary.QueueSnapshot(tracks: [online], index: 0, seconds: 9)
        precondition(listening.storeQueue(queue))
        let first = try listening.prepareBackupWrite(stable.favorites)!
        let cannotWrite = try WebDAVLocalWrite(url: temp.appendingPathComponent("missing-dir/cannot-write"), data: Data()) { }
        do { try WebDAVLocalWrite.apply([first, cannotWrite]); preconditionFailure("后续写失败必须尝试回滚") }
        catch is PlayerIssue { }
        let afterError = ListeningLibrary(storageURL: first.url)
        precondition(afterError.favorites.isEmpty && afterError.queue == queue && listening.favorites.isEmpty)
        try WebDAVLocalWrite.apply([first])
        let afterRestore = ListeningLibrary(storageURL: first.url)
        precondition(afterRestore.favorites == stable.favorites && afterRestore.queue == queue)
        print("WebDAV：兼容备份、跨端合并、条件写入和恢复保护通过")
    }

    @MainActor private static func checkRadioCatalog(temp: URL) async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let musicDirectory = try await RadioCatalog.directory(.music, using: session)
        precondition(musicDirectory.canCache && musicDirectory.stations.count == 3)
        let station = musicDirectory.stations[0], invalidStream = musicDirectory.stations[2]
        precondition(station.name == "上海动感101" && station.country == "上海" && station.track.sourceId == "wyfm:7")
        precondition(station.track.isRadio && station.track.sourceData == nil && station.track.seconds == 0)
        precondition(station.id == RadioStation.domestic("wyfm:7", name: "旧台名", region: "上海").id && musicDirectory.stations[1].country == "内蒙古")
        let music = RadioCatalog.list(category: .music, online: musicDirectory.stations)
        precondition(RadioCatalog.filter(music, region: "上海", query: " 动感 101 ") == [station])
        precondition(RadioCatalog.filter(music, region: "广东", query: "上海").isEmpty)
        precondition(RadioCatalog.Category.allCases.count == 13 && !RadioCatalog.usesOnlineDirectory(.bilingual))
        precondition(RadioCatalog.list(category: .dialect, online: []).map(\.name) == ["广东珠江经济台"])
        let empty = try await RadioCatalog.directory(.bilingual, using: session)
        precondition(empty.stations.isEmpty)
        let failedCategories: [RadioCatalog.Category?] = [nil, .sports]
        for failed in failedCategories {
            do {
                _ = try await RadioCatalog.directory(failed, using: session)
                preconditionFailure("非成功响应或重复游标不能当作有效目录")
            } catch is PlayerIssue { }
        }
        let address = try await RadioCatalog.resolve(station.track, using: session)
        precondition(address.url.absoluteString == "https://ls-open.qingting.fm/live/1.m3u8?sign=a%2Bb" && !address.upgradedToHTTPS)
        let preset = try await RadioCatalog.resolve(RadioStation.domestic("cn:cnr-news", name: "中国之声", region: "央广").track, using: session)
        precondition(preset.url.host == "ngcdn001.cnr.cn")
        let network = RadioCatalog.networkStations()
        precondition(network.count == 20 && Set(network.map(\.id)).count == network.count)
        precondition(network.prefix(4).map(\.domesticID) == ["qtfm:20500149", "qtfm:4804", "qtfm:4915", "qtfm:15318569"])
        precondition(network[13].domesticID == "qtfm:20500215" && network[18].domesticID == "qtfm:20026")
        precondition(network.allSatisfy { $0.canPlay && $0.country == RadioCatalog.networkRegion && $0.track.sourceData == nil })
        precondition(RadioCatalog.networkStations(category: .general).map(\.domesticID) == ["qtfm:20500172", "qtfm:20500169", "qtfm:5022379"])
        precondition(RadioCatalog.networkStations(category: .economy).map(\.domesticID) == ["qtfm:20500170"])
        precondition(RadioCatalog.networkStations(category: .dialect).isEmpty)
        precondition(RadioCatalog.filter(network, region: RadioCatalog.networkRegion, query: "asiafm 亚洲音乐台").map(\.domesticID) == ["qtfm:5022405"])
        let networkMusic = RadioCatalog.networkStations(category: .music)
        precondition(RadioCatalog.filter(networkMusic, region: RadioCatalog.networkRegion, query: "891 线上音乐台") == [network[13]])
        precondition(RadioCatalog.filter(networkMusic, region: RadioCatalog.networkRegion, query: "郁南音乐台") == [network[18]])
        let networkAddress = try await RadioCatalog.resolve(network[0].track, using: session)
        precondition(networkAddress.url.absoluteString == "https://lhttp.qtfm.cn/live/20500149/64k.mp3")
        let outsideNetwork = RadioStation.domestic("qtfm:999999999999999999", name: "目录外的旧收藏", region: RadioCatalog.networkRegion)
        precondition(outsideNetwork.canPlay && !network.contains { $0.id == outsideNetwork.id })
        let savedNetworkStations = [("20500215", network[13]), ("20026", network[18]), ("999999999999999999", outsideNetwork)]
        for (channelID, channel) in savedNetworkStations {
            let savedAddress = try await RadioCatalog.resolve(channel.track, using: session)
            precondition(savedAddress.url.absoluteString == "https://lhttp.qtfm.cn/live/\(channelID)/64k.mp3")
        }
        precondition(!RadioCatalog.isDomesticID("qtfm:01"))
        for invalid in [invalidStream, musicDirectory.stations[1]] {
            do {
                _ = try await RadioCatalog.resolve(invalid.track, using: session)
                preconditionFailure("主机或编号不符的直播地址不能播放")
            } catch is PlayerIssue { }
        }

        var recovery = RadioPlaybackRecovery()
        precondition(recovery.next(canStep: true, canReconnect: false) == nil)
        recovery.beginStep(-1, remaining: 10)
        for _ in 0..<4 { precondition(recovery.next(canStep: true, canReconnect: false) == .step(-1)) }
        precondition(recovery.next(canStep: true, canReconnect: false) == nil)
        recovery = RadioPlaybackRecovery()
        let delays: [UInt64] = [1_500, 3_000, 6_000, 10_000, 15_000]
        for (index, delay) in delays.enumerated() {
            precondition(recovery.next(canStep: true, canReconnect: true) == .reconnect(attempt: index + 1, delay: delay))
        }
        precondition(recovery.next(canStep: true, canReconnect: true) == nil)

        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let cacheURL = temp.appendingPathComponent("radio-directory.json")
        let cache = RadioDirectoryCache(storageURL: cacheURL)
        let now = Date(timeIntervalSinceReferenceDate: 50_000)
        await cache.store(musicDirectory, for: .music, at: now)
        let reopened = RadioDirectoryCache(storageURL: cacheURL)
        let warm = await reopened.snapshot(for: .music, at: now.addingTimeInterval(10))
        let separate = await reopened.snapshot(for: nil, at: now)
        let staleDate = now.addingTimeInterval(RadioDirectoryCache.freshness + 1)
        let stale = await reopened.snapshot(for: .music, at: staleDate)
        let expired = await reopened.snapshot(for: .music, at: now.addingTimeInterval(RadioDirectoryCache.retention + 1))
        precondition(warm?.stations == musicDirectory.stations && warm?.isFresh(at: now.addingTimeInterval(10)) == true)
        precondition(separate == nil && stale?.isFresh(at: staleDate) == false && expired == nil)
        let cacheJSON = try String(contentsOf: cacheURL, encoding: .utf8)
        precondition(!cacheJSON.contains("https:") && !cacheJSON.contains("sign="))
        let restricted = try await RadioCatalog.directory(.news, using: session)
        precondition(!restricted.canCache)
        await reopened.store(musicDirectory, for: .news, at: now)
        await reopened.store(restricted, for: .news, at: now.addingTimeInterval(1))
        let finalCache = RadioDirectoryCache(storageURL: cacheURL)
        let rejected = await finalCache.snapshot(for: .news, at: now.addingTimeInterval(2))
        let retained = await finalCache.snapshot(for: .music, at: now.addingTimeInterval(2))
        precondition(rejected == nil && retained?.stations == musicDirectory.stations)

        let file = temp.appendingPathComponent("电台.json")
        let favorites = RadioFavorites(storageURL: file)
        let legacy = RadioStation(id: UUID(), name: "旧收藏", country: "中国", language: "中文", codec: "MP3", bitrate: 128)
        if let change = try favorites.prepareBackupWrite([legacy]) { try WebDAVLocalWrite.apply([change]) }
        favorites.toggle(station)
        let restarted = RadioFavorites(storageURL: file)
        let legacyOnly = try restarted.backupStations()
        precondition(restarted.stations(for: .domestic) == [station] && restarted.stations(for: .global) == [legacy] && legacyOnly == [legacy])
        restarted.toggle(legacy)
        let afterHidingLegacy = try restarted.backupStations()
        precondition(restarted.stations(for: .global).isEmpty && afterHidingLegacy == [legacy])
        if let change = try restarted.prepareBackupWrite([]) { try WebDAVLocalWrite.apply([change]) }
        precondition(RadioFavorites(storageURL: file).stations == [station])
        let domesticFile = file.appendingPathExtension("domestic")
        let persisted = try String(contentsOf: domesticFile, encoding: .utf8)
        precondition(!persisted.contains("https:") && !persisted.contains("sign="))
        let corrupt = Data("corrupt".utf8)
        try corrupt.write(to: domesticFile)
        let damaged = RadioFavorites(storageURL: file)
        damaged.toggle(station)
        let afterFailure = try Data(contentsOf: domesticFile)
        precondition(damaged.problem != nil && afterFailure == corrupt)
        let recent = RadioRecentHistory.record(station, in: RadioRecentHistory.record(station, in: [], at: now), at: staleDate)
        let restoredRecent = RadioRecentHistory.restore(try JSONEncoder().encode(recent))
        precondition(restoredRecent.count == 1 && restoredRecent.first?.playedAt == staleDate)
        for (channelID, channel) in savedNetworkStations {
            let networkFavoritesFile = temp.appendingPathComponent("网络台-\(channelID).json")
            RadioFavorites(storageURL: networkFavoritesFile).toggle(channel)
            precondition(RadioFavorites(storageURL: networkFavoritesFile).stations == [channel])
            let networkHistory = try JSONEncoder().encode(RadioRecentHistory.record(channel, in: [], at: now))
            precondition(RadioRecentHistory.restore(networkHistory).first?.station == channel)
        }

        let globalConfig = URLSessionConfiguration.ephemeral; globalConfig.protocolClasses = [GlobalRadioFixture.self]
        let globalSession = URLSession(configuration: globalConfig); defer { globalSession.invalidateAndCancel() }
        let filter = RadioBrowser.Filter(country: "jp", name: " 测试 ")
        let filteredQuery = try RadioBrowser.searchQuery(.init(country: "jp", name: "测试"), offset: 0)
        let allCountriesQuery = try RadioBrowser.searchQuery(.init(country: "", name: "测试"), offset: 0)
        precondition(filteredQuery["countrycode"] == "JP" && allCountriesQuery["countrycode"] == nil)
        let oldFilters = try RadioBrowser.searchQuery(.init(country: "jp", name: "测试"), offset: 0)
        precondition(!oldFilters.keys.contains(where: { ["language", "bitrateMin", "bitrateMax", "tag"].contains($0) }))
        let globalPage = try await RadioBrowser.search(filter, using: globalSession)
        precondition(globalPage.stations.map(\.id) == [GlobalRadioFixture.secureID, GlobalRadioFixture.insecureID])
        precondition(globalPage.stations[0].isGlobal && globalPage.stations[0].canPlay && !globalPage.stations[1].canPlay)
        precondition(globalPage.candidates.contains { $0.station.id == GlobalRadioFixture.duplicateNameID })
        precondition(globalPage.candidates.contains { $0.station.id == GlobalRadioFixture.duplicateStreamID })
        precondition(!globalPage.stations.contains { $0.id == GlobalRadioFixture.duplicateStreamID })
        precondition(!globalPage.stations.contains { $0.id == GlobalRadioFixture.duplicateNameID })
        precondition(globalPage.nextOffset == RadioBrowser.pageSize && globalPage.canCache)
        let more = try await RadioBrowser.search(filter, offset: globalPage.nextOffset!, using: globalSession)
        precondition(more.stations.map(\.id) == [GlobalRadioFixture.secureID, GlobalRadioFixture.nextID] && more.nextOffset == nil)
        let continued = RadioStationDeduplicator.deduplicate(more.candidates, continuing: globalPage.deduplicationState)
        precondition(continued.stations.map(\.id) == [GlobalRadioFixture.nextID])
        let mergedStations = globalPage.stations + continued.stations
        precondition(mergedStations.map(\.id) == [GlobalRadioFixture.secureID, GlobalRadioFixture.insecureID,
                                                  GlobalRadioFixture.nextID])
        let regionalIDs = (0..<5).map { _ in UUID() }
        let regionalStations = regionalIDs.map {
            RadioStation(id: $0, name: "City Radio", country: "美国", language: "", codec: "", bitrate: 0,
                         origin: RadioStation.globalOrigin)
        }
        let regionalCandidates = [
            RadioStationDeduplicator.Candidate(station: regionalStations[0], streamURL: "https://us-ca.example/live",
                                               countryCode: "us", state: "California"),
            RadioStationDeduplicator.Candidate(station: regionalStations[1], streamURL: "https://hk.example/live",
                                               countryCode: "HK", state: "California"),
            RadioStationDeduplicator.Candidate(station: regionalStations[2], streamURL: "https://us-tx.example/live",
                                               countryCode: "US", state: "Texas"),
            RadioStationDeduplicator.Candidate(station: regionalStations[3], streamURL: "https://us-ca-alt.example/live",
                                               countryCode: "US", state: " california "),
            RadioStationDeduplicator.Candidate(station: regionalStations[4], streamURL: "https://us-unknown.example/live",
                                               countryCode: "US", state: nil),
        ]
        var normalizedRegional = regionalStations[3]
        normalizedRegional = .init(id: normalizedRegional.id, name: "City Radio Radio", country: "美国", language: "",
                                   codec: "", bitrate: 0, origin: RadioStation.globalOrigin)
        let regionalCandidatesWithVariant = [
            regionalCandidates[0],
            regionalCandidates[1],
            regionalCandidates[2],
            RadioStationDeduplicator.Candidate(station: normalizedRegional, streamURL: "https://us-ca-alt.example/live",
                                               countryCode: "US", state: "California"),
            regionalCandidates[4],
        ]
        precondition(RadioStationDeduplicator.deduplicate(regionalCandidatesWithVariant).stations.map(\.id) ==
                     [regionalIDs[0], regionalIDs[1], regionalIDs[2], regionalIDs[4]])
        let globalAddress = try await RadioCatalog.resolve(globalPage.stations[0].track, using: globalSession)
        precondition(globalAddress.url.absoluteString == GlobalRadioFixture.stream)
        do {
            _ = try await RadioCatalog.resolve(globalPage.stations[1].track, using: globalSession)
            preconditionFailure("全球直播不回退到明文地址")
        } catch is PlayerIssue {}
        let globalHistory = RadioRecentHistory.record(globalPage.stations[0], in: [], at: now)
        let globalHistoryData = try JSONEncoder().encode(globalHistory)
        precondition(RadioRecentHistory.restore(globalHistoryData).isEmpty)
        precondition(RadioRecentHistory.restore(globalHistoryData, global: true) == globalHistory)
        let tenHistory = (0..<RadioRecentHistory.limit + 3).map { offset in
            RadioRecentEntry(station: RadioStation.domestic("qtfm:\(offset + 1)", name: "最近 \(offset)", region: "中国"),
                             playedAt: now.addingTimeInterval(Double(offset)))
        }
        let tenHistoryData = try JSONEncoder().encode(tenHistory)
        precondition(RadioRecentHistory.restore(tenHistoryData).count == RadioRecentHistory.limit)
        let globalFavoritesFile = temp.appendingPathComponent("global.json")
        let globalFavorites = RadioFavorites(storageURL: globalFavoritesFile)
        globalFavorites.toggle(globalPage.stations[0])
        let loadedGlobalFavorites = RadioFavorites(storageURL: globalFavoritesFile)
        let globalBackup = try loadedGlobalFavorites.backupStations()
        precondition(loadedGlobalFavorites.stations(for: .domestic).isEmpty && globalBackup.isEmpty)
        precondition(loadedGlobalFavorites.stations(for: .global) == [globalPage.stations[0]])
        let storedGlobal = try String(contentsOf: globalFavoritesFile.appendingPathExtension("global"), encoding: .utf8)
        precondition(!storedGlobal.contains("fixture.radio.net") && !storedGlobal.contains("sig="))

        let library = ListeningLibrary(storageURL: temp.appendingPathComponent("音乐.json"))
        let musicQueue = ListeningLibrary.QueueSnapshot(tracks: Track.samples, index: 1, seconds: 3.5)
        precondition(library.storeQueue(musicQueue))
        precondition(!library.storeQueue(.init(tracks: [station.track], index: 0, seconds: 0)))
        library.toggleFavorite(station.track); library.recordPlayback(station.track)
        precondition(library.queue == musicQueue && library.favorites.isEmpty && library.recent.isEmpty)
        print("国内电台：目录游标、筛选、按需 HTTPS 取流、缓存限制、旧收藏兼容与本机历史通过")
    }

    private static func checkPopularPlaylists() async throws {
        precondition(PopularPlaylists.platforms == [.kugou, .netease, .qq, .kuwo])
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let wyGroups = try await PopularPlaylists.categories(.netease, using: session)
        let qqGroups = try await PopularPlaylists.categories(.qq, using: session)
        let kgGroups = try await PopularPlaylists.categories(.kugou, using: session)
        precondition(wyGroups.count == 1 && wyGroups[0].categories.map(\.title) == ["流行+A"])
        precondition(qqGroups.count == 1 && qqGroups[0].title == "流派" && qqGroups[0].categories.map(\.sourceID) == ["6"])
        precondition(kgGroups.count == 1 && kgGroups[0].categories.map(\.title) == ["华语"])
        let wyCategory = wyGroups[0].categories[0], qqCategory = qqGroups[0].categories[0], kgCategory = kgGroups[0].categories[0]
        let wy = try await PopularPlaylists.list(.netease, category: wyCategory, offset: 0, using: session)
        let qq = try await PopularPlaylists.list(.qq, category: qqCategory, offset: 15, using: session)
        let kg = try await PopularPlaylists.list(.kugou, category: kgCategory, offset: 15, using: session)
        let empty = try await PopularPlaylists.list(.qq, category: nil, offset: 0, using: session)
        precondition(wy.items.map(\.id) == ["wy_713"] && wy.nextOffset == nil)
        precondition(qq.items.map(\.id) == ["tx_713"] && qq.items[0].creator == "乙" && qq.nextOffset == 30)
        precondition(kg.items.map(\.id) == ["kg_804"] && kg.nextOffset == nil)
        precondition(empty.items.isEmpty && empty.nextOffset == nil)
        let preview = try await PublicPlaylistImport.load(qq.items[0], using: session)
        precondition(preview.tracks.map(\.id) == ["tx_001AbC", "tx_00Def"])
        do { _ = try await PopularPlaylists.list(.qq, category: wyCategory, offset: 0, using: session); preconditionFailure("不能使用其他平台的分类") }
        catch is PlayerIssue { }
        do { _ = try await PopularPlaylists.list(.qq, category: nil, offset: 1, using: session); preconditionFailure("不能请求无效偏移量") }
        catch is PlayerIssue { }
        var historyData = Data()
        for index in 1...15 {
            historyData = PopularPlaylistFilterHistory.record(.init(platform: .netease, sourceID: "cat_\(index)", title: "分类\(index)"), in: historyData)
        }
        let wyHistory = PopularPlaylistFilterHistory.restore(from: historyData, platform: .netease)
        precondition(wyHistory.count == PopularPlaylistFilterHistory.maxEntries && wyHistory.first?.sourceID == "cat_15")
        historyData = PopularPlaylistFilterHistory.record(.init(platform: .netease, sourceID: "cat_10", title: "分类10"), in: historyData)
        precondition(PopularPlaylistFilterHistory.restore(from: historyData, platform: .netease).first?.sourceID == "cat_10")
        historyData = PopularPlaylistFilterHistory.record(.init(platform: .qq, sourceID: "100", title: "流行"), in: historyData)
        precondition(PopularPlaylistFilterHistory.restore(from: historyData, platform: .qq).map(\.sourceID) == ["100"])
        historyData = PopularPlaylistFilterHistory.clear(platform: .netease, in: historyData)
        precondition(PopularPlaylistFilterHistory.restore(from: historyData, platform: .netease).isEmpty)
        precondition(PopularPlaylistFilterHistory.restore(from: historyData, platform: .qq).map(\.sourceID) == ["100"])
        print("热门歌单：三平台分类、全部分类、分页、筛选历史与公开歌单预览通过")
    }

    private static func checkKuwoPublicDiscovery() throws {
        let request = try KuwoPublicDiscovery.chartRequest(id: "00501", offset: 50, now: 1_760_000_000_000)
        let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        precondition(parts.scheme == "https" && parts.host == "wbd.kuwo.cn" && parts.path == "/api/bd/bang/bang_info")
        let names = Set((parts.queryItems ?? []).map(\.name))
        precondition(names == ["data", "time", "appId", "sign"] && request.value(forHTTPHeaderField: "Cookie") == nil)
        let item = PublicCharts.Item(platform: .kuwo, sourceID: "501", title: "酷我测试榜", subtitle: "", artwork: nil)
        let rows: [Any] = [NSNull(), ["id": "9007199254740993", "name": "曲目甲", "artist": "作者", "duration": "215",
                                    "albumpic": "invalid.jpg", "pic": "//img1.kuwo.cn/star/albumcover/track.jpg"],
                           ["id": "9007199254740993", "name": "重复曲目"]]
        let page = try KuwoPublicDiscovery.chartPage(rows, total: 120, item: item, offset: 50)
        precondition(page.tracks.map(\.sourceId) == ["9007199254740993"] && page.tracks.first?.source == "kw")
        precondition(page.tracks.first?.seconds == 215 && page.metadata.ranks["kw_9007199254740993"] == 52 && page.nextOffset == 100)
        precondition(SongArtwork.catalogURL(for: page.tracks[0])?.absoluteString == "https://img1.kuwo.cn/star/albumcover/track.jpg")
        let categories = try KuwoPublicDiscovery.categoryGroups(["data": [["name": "语种", "data": [
            ["id": "00501", "name": "华语", "digest": "10000"], ["id": "502", "name": "不支持的类型", "digest": "1"]
        ]]]])
        precondition(categories.count == 1 && categories[0].categories.map(\.sourceID) == ["501"])
        do {
            _ = try KuwoPublicDiscovery.decodeChart(Data("不是榜单".utf8))
            preconditionFailure("损坏的酷我响应不得被当成空榜单")
        } catch is PlayerIssue {}
        print("酷我公开发现：独立榜单请求、字符串曲目身份、原始名次与分类验证通过")
    }

    private static func checkPublicCharts(bridge: URL) async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        precondition(PublicCharts.platforms == [.kugou, .netease, .qq, .kuwo])
        let wy = try await PublicCharts.list(.netease, using: session)
        let tx = try await PublicCharts.list(.qq, using: session)
        let kg = try await PublicCharts.list(.kugou, using: session)
        precondition(wy.count == 1 && wy[0].id == "wy_rank_713" && wy[0].subtitle == "示例 · 甲")
        precondition(wy[0].artwork?.absoluteString == "https://p1.music.126.net/a.jpg")
        precondition(tx.map(\.sourceID) == ["4", "5"] && tx[0].title == "QQ 榜单" && tx[0].subtitle == "单曲 · 乙")
        precondition(tx[0].artwork?.absoluteString == "https://y.gtimg.cn/top.jpg" && tx[1].artwork == nil)
        precondition(kg.count == 1 && kg[0].id == "kg_rank_9007199254740993" && kg[0].subtitle == "每日更新")
        precondition(kg[0].artwork?.absoluteString == "https://imge.kugou.com/mcommon/480/cover.jpg")
        let wySongs = try await PublicCharts.load(wy[0], using: session)
        let txSongs = try await PublicCharts.load(tx[0], using: session)
        let kgSongs = try await PublicCharts.load(kg[0], using: session)
        let kgPage = try await PublicCharts.browse(kg[0], offset: 200, using: session)
        precondition(kgPage.nextOffset == 250 && kgPage.total == 500 && kgPage.tracks.first?.sourceId == String(format: "%032x", 201))
        let txPage = try await PublicCharts.browse(tx[0], offset: 50, using: session)
        precondition(txPage.nextOffset == nil && txPage.tracks.map(\.id) == ["tx_Ab2", "tx_Ab3"])
        precondition(wySongs.tracks.map(\.sourceId) == ["002", "9007199254740993"] && wySongs.tracks.allSatisfy { $0.source == "wy" })
        precondition(wySongs.tracks.compactMap { SongArtwork.catalogURL(for: $0)?.absoluteString } == [
            "https://p1.music.126.net/completed.jpg?param=640y640", "https://p1.music.126.net/embedded.jpg?param=640y640"
        ])
        precondition(txSongs.title == "QQ 榜单" && txSongs.total == 52 && txSongs.tracks.map(\.id) == ["tx_Ab1", "tx_Ab2", "tx_Ab3"])
        precondition(txSongs.tracks.last?.sourceData?.mid == "Ab3" && txSongs.tracks.last?.artist == "乙")
        precondition(SongArtwork.catalogURL(for: txSongs.tracks[0])?.absoluteString == "https://y.gtimg.cn/music/photo_new/T002R500x500M000AbAlbum1.jpg")
        precondition(kgSongs.total == 500 && kgSongs.tracks.count == 200 && kgSongs.tracks.first?.artist == "甲")
        precondition(SongArtwork.catalogURL(for: kgSongs.tracks[0])?.absoluteString == "https://imge.kugou.com/stdmusic/480/rank-track.jpg")
        precondition(kgSongs.tracks.last?.sourceId == String(format: "%032x", 200) && kgSongs.tracks.last?.sourceData?.source == "kg")
        let empty = try await PublicCharts.load(.init(platform: .kugou, sourceID: "6", title: "空榜单", subtitle: "", artwork: nil), using: session)
        precondition(empty.total == 0 && empty.tracks.isEmpty)
        for item in [tx[1], .init(platform: .kugou, sourceID: "7", title: "异常榜单", subtitle: "", artwork: nil),
                     .init(platform: .kugou, sourceID: "16&rankid=7", title: "无效 ID", subtitle: "", artwork: nil)] {
            do { _ = try await PublicCharts.load(item, using: session); preconditionFailure("无效榜单不能返回正常预览") }
            catch is PlayerIssue { }
        }
        do { _ = try await PublicCharts.list(.qishui, using: session); preconditionFailure("汽水不支持公开排行榜") }
        catch is PlayerIssue { }

        let runtime = LXRuntime(); defer { runtime.close() }
        let script = """
            lx.on('request', ({ source, info: { musicInfo } }) => {
                const id = source === 'tx' ? musicInfo.mid : musicInfo.hash
                if (source !== musicInfo.source || !id) throw Error('missing catalog identity')
                return `https://media.invalid/${source}/${id}`
            })
            lx.send('inited', { sources: {
                tx: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] },
                kg: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] }
            } })
            """
        try await runtime.start(script: script, name: "公开榜单路由测试", bootstrap: String(contentsOf: bridge, encoding: .utf8))
        let qqAddress = try await runtime.resolve(txSongs.tracks[2].sourceData!)
        let kgAddress = try await runtime.resolve(kgSongs.tracks[199].sourceData!)
        precondition(qqAddress.url.path == "/tx/Ab3" && kgAddress.url.path == "/kg/\(String(format: "%032x", 200))")
        print("公开排行榜：三平台目录、分页、200 首上限与洛雪曲目路由通过")
    }

    private static func checkPlaylistSearch() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let result = try await PlaylistSearch.search(" A+B & 音乐 ", platform: .netease, offset: 0, using: session)
        precondition(result.items.count == 1 && result.nextOffset == nil)
        let first = result.items[0]
        precondition(first.id == "wy_713" && first.title == "测试 & 歌单" && first.creator == "甲" && first.songCount == 4)
        let preview = try await PublicPlaylistImport.load(first, using: session)
        let wyPage = try await PublicPlaylistImport.browse(first, offset: 0, using: session)
        precondition(wyPage.tracks == preview.tracks && wyPage.total == 4 && wyPage.nextOffset == nil)
        let tx0 = try await QQPlaylistImport.browse(id: "713", offset: 0, using: session)
        let tx1 = try await QQPlaylistImport.browse(id: "713", offset: 30, using: session)
        let fallbackRequest = try QQPlaylistImport.musicuRequest(id: "713", offset: 30, size: 30)
        let payload = try JSONSerialization.jsonObject(with: fallbackRequest.httpBody!) as? [String: Any]
        let rpc = payload?["req_0"] as? [String: Any]
        let param = rpc?["param"] as? [String: Any]
        precondition(rpc?["method"] as? String == "uniform_get_Dissinfo" && param?["disstid"] as? Int == 713)
        precondition(param?["song_begin"] as? Int == 30 && param?["song_num"] as? Int == 30)
        precondition(tx0.nextOffset == 30 && tx0.tracks.map(\.sourceId) == ["First"])
        precondition(tx1.nextOffset == nil && tx1.total == 32 && tx1.tracks.map(\.sourceId) == ["First", "Last"])
        precondition(OnlineCollectionPage.next(after: 4_950, rawCount: 50, total: 6_000) == nil)
        precondition((try? OnlineCollectionPage.validate(5_000)) == nil)
        precondition(preview.title == "公开歌单" && preview.tracks.map(\.id) == ["wy_002", "wy_9007199254740993"])

        let request = try PlaylistSearch.request("A+B", platform: .qq, offset: 15)
        precondition(request.url?.absoluteString.contains("query=A%2BB") == true && request.url?.query?.contains("page_no=1") == true)
        let qqPayload = Data(#"{"code":0,"data":{"sum":"31","list":[{"dissid":"000713","dissname":"<em>QQ 歌单</em>","song_count":7},{"dissid":713,"dissname":"重复"},null]}}"#.utf8)
        let qq = try PlaylistSearch.parse(qqPayload, platform: .qq, offset: 15)
        precondition(qq.items.count == 1 && qq.items[0].id == "tx_713" && qq.items[0].songCount == 7 && qq.nextOffset == 30)
        let end = try PlaylistSearch.parse(qqPayload, platform: .qq, offset: 30)
        precondition(end.nextOffset == nil)
        let kuwo = try PlaylistSearch.parse(Data(#"{"TOTAL":"16","abslist":[{"playlistid":"9876543210987654321","name":"酷我歌单","nickname":"乙","songnum":3}]}"#.utf8), platform: .kuwo, offset: 0)
        precondition(kuwo.items.first?.id == "kw_9876543210987654321" && kuwo.items.first?.creator == "乙" && kuwo.nextOffset == 15)
        let kugou = try PlaylistSearch.parse(Data(#"{"status":1,"errcode":0,"data":{"total":1,"info":[{"specialid":9007199254740993,"specialname":"酷狗歌单","songcount":5}]}}"#.utf8), platform: .kugou, offset: 0)
        precondition(kugou.items.first?.id == "kg_9007199254740993" && kugou.nextOffset == nil)
        let empty = try PlaylistSearch.parse(Data(#"{"status":1,"data":{"total":0}}"#.utf8), platform: .kugou, offset: 0)
        precondition(empty.items.isEmpty && empty.nextOffset == nil)
        for body in [#"{"code":0,"data":{"sum":4,"list":[]}}"#, #"{"code":0,"data":{"list":[{"dissid":true,"dissname":"无效 ID"}]}}"#, #"{"code":500}"#] {
            do { _ = try PlaylistSearch.parse(Data(body.utf8), platform: .qq, offset: 0); preconditionFailure("无效结果不能当成空歌单列表") }
            catch is PlayerIssue { }
        }
        do { _ = try PlaylistSearch.request("测试", platform: .qishui, offset: 0); preconditionFailure("汽水不支持歌单搜索") }
        catch is PlayerIssue { }
        print("公开歌单搜索：四平台映射、独立分页、精确 ID 与预览通过")
    }

    @MainActor
    private static func checkSupport() throws {
        let sample = Data(#"{"tag_name":"v0.2.10","draft":false,"prerelease":false,"assets":[{"name":"AnhePlayer-iOS-v0.2.10-unsigned.ipa","state":"uploaded","size":15}]}"#.utf8)
        let version = try AppRelease.version(in: sample)
        precondition(version == "0.2.10" && AppRelease.isNewer(version, than: "0.2.9"))
        precondition(!AppRelease.isNewer("0.2.9", than: version) && !AppRelease.isNewer("0.2.10-beta", than: version))
        let noAsset = Data(#"{"tag_name":"v0.2.10","draft":false,"prerelease":false,"assets":[]}"#.utf8)
        precondition((try? AppRelease.version(in: noAsset)) == nil)

        func releaseJSON(tag: String, assets: [[String: Any]], draft: Bool = false, prerelease: Bool = false) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "tag_name": tag, "draft": draft, "prerelease": prerelease, "assets": assets,
            ])
        }
        func asset(_ name: String, state: String = "uploaded", size: Int = 100) -> [String: Any] {
            ["name": name, "state": state, "size": size]
        }
        // 现行带构建号的发布命名（如线上 v0.1.39）必须能识别；与不带构建号的旧命名共存也可识别。
        let buildTagged = try releaseJSON(tag: "v0.1.39", assets: [
            asset("anhe-wma-source-ffmpeg-8.1.4-v0.1.39.tar.xz"),
            asset("AnhePlayer-iOS-v0.1.39-build51-unsigned.ipa"),
            asset("SHA256SUMS.txt"),
        ])
        let buildVersion = try AppRelease.version(in: buildTagged)
        precondition(buildVersion == "0.1.39")
        let mixed = try releaseJSON(tag: "v0.2.10", assets: [
            asset("AnhePlayer-iOS-v0.2.10-build51-unsigned.ipa", state: "uploading"),
            asset("AnhePlayer-iOS-v0.2.10-unsigned.ipa"),
        ])
        let mixedVersion = try AppRelease.version(in: mixed)
        precondition(mixedVersion == "0.2.10")
        // 版本号不匹配的 IPA、非数字或空构建号、未上传完成、零大小及预发布版本都不能被当成有效发布。
        for badAssets in [
            [asset("AnhePlayer-iOS-v0.2.11-build51-unsigned.ipa")],
            [asset("AnhePlayer-iOS-v0.2.10-build-unsigned.ipa")],
            [asset("AnhePlayer-iOS-v0.2.10-buildabc-unsigned.ipa")],
            [asset("AnhePlayer-iOS-v0.2.10-build51-unsigned.ipa", state: "new")],
            [asset("AnhePlayer-iOS-v0.2.10-build51-unsigned.ipa", size: 0)],
            [asset("AnhePlayer-iOS-v0.2.10-build51-unsigned.zip")],
        ] {
            precondition((try? AppRelease.version(in: releaseJSON(tag: "v0.2.10", assets: badAssets))) == nil)
        }
        let preRelease = try releaseJSON(tag: "v0.2.10-beta", assets: [asset("AnhePlayer-iOS-v0.2.10-beta-unsigned.ipa")])
        precondition((try? AppRelease.version(in: preRelease)) == nil)
        let flaggedDraft = try releaseJSON(tag: "v0.2.10", assets: [asset("AnhePlayer-iOS-v0.2.10-build51-unsigned.ipa")], draft: true)
        precondition((try? AppRelease.version(in: flaggedDraft)) == nil)
        checkRuntimeLog()
        print("支持页：版本与 IPA 校验、诊断格式与错误分类、截断与清空通过")
    }

    @MainActor
    private static func checkRuntimeLog() {
        var now: TimeInterval = 30
        let diagnostics = AppDiagnostics(capacity: 4, clock: { now })
        let os = OperatingSystemVersion(majorVersion: 18, minorVersion: 7, patchVersion: 7)
        diagnostics.record(.app, .launch)
        now += 1
        let picker = diagnostics.newTrace(.lx)
        diagnostics.record(.playlistImport, .chooseFiles, trace: picker)
        now += 0.125
        diagnostics.record(.player, .queueRows, count: 3, index: 1)
        let prefetch = diagnostics.newTrace(.prefetch)
        now += 0.5
        let untrusted = "untrusted-value\n[00:00:00.000][E][App]"
        let issue = PlayerIssue(untrusted, code: .scriptFailure)
        diagnostics.record(.player, .resolveFailed, trace: prefetch, platform: PlaybackLogPlatform(source: untrusted),
                           reason: .classify(issue))
        diagnostics.record(.playlistImport, .previewFailed, trace: picker,
                           fileType: AppDiagnostics.FileType(rawValue: untrusted) ?? .other, reason: .badGzip)
        let report = diagnostics.report(version: "0.1.40", build: "52", system: os)
        let lines = report.components(separatedBy: "\n")
        precondition(lines.count == 6 && lines[0].contains("AnhePlayer 0.1.40 (52) | iOS 18.7.7"))
        precondition(lines[1].contains("entries=4 capacity=4 dropped=1 order=oldest_first index_base=0"))
        precondition(!report.contains("event=launch") && !report.contains("untrusted-value"))
        precondition(lines[2].range(of: #"^\[[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}\]\[I\]\[PlaylistImport\] event=picker_requested "#, options: .regularExpression) != nil)
        precondition(lines[3].contains("[D][Player] event=queue_rows seq=3 t_ms=1125 count=3 index=1"))
        precondition(lines[4].contains("[W][Player] event=resolve_failed") && lines[4].hasSuffix("op=2 mode=prefetch elapsed_ms=500 platform=unknown reason=script_failure"))
        precondition(lines[5].contains("[E][PlaylistImport] event=preview_failed") && lines[5].hasSuffix("op=1 mode=lx elapsed_ms=625 type=other reason=invalid_gzip"))
        precondition(!diagnostics.report(version: untrusted, build: untrusted, system: os).contains("untrusted-value"))
        precondition(DiagnosticCode.classify(URLError(.timedOut)) == .timeout)
        precondition(DiagnosticCode.classify(CocoaError(.fileReadNoPermission)) == .accessDenied)
        precondition(DiagnosticCode.classify(CocoaError(.userCancelled)) == .cancelled)
        precondition(DiagnosticCode.classify(URLError(.notConnectedToInternet)) == .offline)
        precondition(DiagnosticCode.classify(CancellationError()) == .cancelled)
        precondition(DiagnosticCode.classify(PlayerIssue(untrusted)) == .unknown)
        precondition(DiagnosticCode.playback(.stallTimeout) == .stallTimeout)
        diagnostics.record(.playlistImport, .previewFailed, trace: picker, reason: .cancelled)
        precondition(diagnostics.entries.last?.line.contains("[I][PlaylistImport] event=cancelled") == true)
        diagnostics.clear()
        precondition(diagnostics.entries.isEmpty && diagnostics.dropped == 0)
        precondition(!diagnostics.report(version: "1", build: "2", system: os).contains("event="))
        diagnostics.record(.playlistImport, .chooseFiles, trace: diagnostics.newTrace(.lx))
        precondition(diagnostics.entries.count == 1 && diagnostics.entries[0].line.contains("seq=7 t_ms=1625 op=3 mode=lx elapsed_ms=0"))
        let bounded = AppDiagnostics(capacity: 1_000)
        for _ in 0...300 { bounded.record(.settings, .page) }
        precondition(bounded.entries.count == 300 && bounded.dropped == 1)
    }

    @MainActor
    private static func checkPlaybackQuality(bridge: URL, temp: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let suite = "anhe-protocol-\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let storageURL = temp.appendingPathComponent("音源.json"), file = temp.appendingPathComponent("音质.js")
        let script = """
            // @name 音质测试
            lx.on('request', ({ source, info }) => `https://media.invalid/${source}/${info.type}`)
            lx.send('inited', { sources: { kw: { type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k'] } } })
            """
        try Data(script.utf8).write(to: file)
        let sources = SourceLibrary(storageURL: storageURL, bridgeURL: bridge, preferences: preferences)
        precondition(sources.preferredQuality == .high && sources.downloadQuality == .high)
        await sources.importFile(file)
        precondition(sources.name == "音质测试")
        let info = MusicInfo(id: "kw_42", songmid: "42", name: "示例", singer: "甲", source: "kw", interval: "00:10",
                             meta: .init(songId: "42", albumName: "", albumId: nil, qualitys: [.init(type: "128k"), .init(type: "320k")], _qualitys: [:]))
        let track = Track(source: "kw", sourceId: "42", title: "示例", artist: "甲", seconds: 10, sourceData: info)
        let initial = try await sources.playbackAddress(for: track)
        precondition(initial.url.lastPathComponent == "320k")
        sources.setDownloadQuality(.hiRes)
        sources.setPreferredQuality(.standard)
        let restarted = SourceLibrary(storageURL: storageURL, bridgeURL: bridge, preferences: UserDefaults(suiteName: suite)!)
        precondition(restarted.preferredQuality == .standard && restarted.downloadQuality == .hiRes)
        let standard = try await restarted.playbackAddress(for: track)
        let downloaded = try await restarted.downloadAddress(for: track, quality: restarted.downloadQuality)
        precondition(standard.url.lastPathComponent == "128k" && downloaded.url.lastPathComponent == "320k")
        restarted.setDownloadQuality(.standard)
        restarted.setPreferredQuality(.hiRes)
        let fallback = try await restarted.playbackAddress(for: track)
        let standardDownload = try await restarted.downloadAddress(for: track, quality: restarted.downloadQuality)
        precondition(fallback.url.lastPathComponent == "320k" && standardDownload.url.lastPathComponent == "128k")
        print("播放和下载音质：独立持久化、取流匹配和不支持时降级通过")
    }

    @MainActor
    private static func checkLXPlaylistFile(bridge: URL, temp: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let staging = temp.appendingPathComponent("gzip-input")
        func gzip(_ input: Data) throws -> Data {
            try input.write(to: staging)
            let pipe = Pipe(), process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
            process.arguments = ["-n", "-c", staging.path]
            process.standardOutput = pipe
            try process.run()
            let compressed = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            precondition(process.terminationStatus == 0)
            return compressed
        }
        let qq = #"{"id":"not-the-platform-id","source":"tx","name":"<em>首曲</em>","singer":"甲","interval":"01:02:03","meta":{"songId":"001AbC","id":9876543210987654321,"strMediaMid":"Media1","albumMid":"Ab09","albumName":"示例专辑","albumId":7,"qualitys":[{"type":"flac","size":"10.5 MB","url":"https://fixture.invalid/secret"}],"_qualitys":{"flac":{"size":"10.5 MB"}}},"typeUrl":{"flac":"https://fixture.invalid/secret"}}"#
        let kg = #"{"source":"kg","name":"酷狗歌曲","interval":"03:13","meta":{"songId":42,"hash":"0123456789ABCDEF0123456789ABCDEF","albumAudioId":9007199254740993,"picUrl":"http://imge.kugou.com/stdmusic/{size}/cover.jpg","qualitys":[{"type":"128k"},{"type":"320k","size":"8M"}],"_qualitys":{"320k":{"hash":"0123456789ABCDEF0123456789ABCDE0"}}}}"#
        let v2 = Data(#"{"type":"playListPart_v2","data":{"name":"混合歌单","list":[\#(qq),\#(kg),\#(qq),null,{"source":"mg","name":"不支持","meta":{"songId":"42"}},{"source":"qs","name":"不支持","meta":{"songId":"100"}}]}}"#.utf8)
        let archive = try gzip(v2)
        let file = temp.appendingPathComponent("混合歌单.LXMC")
        try archive.write(to: file)
        let imported = try LXPlaylistFile.read(from: file)
        precondition(imported.count == 1 && imported[0].title == "混合歌单" && imported[0].total == 6)
        let tracks = imported[0].tracks
        precondition(tracks.map(\.id) == ["tx_001AbC", "kg_0123456789abcdef0123456789abcdef"])
        precondition(tracks[0].seconds == 3723 && tracks[1].seconds == 193 && tracks[0].title == "首曲")
        precondition(tracks[0].sourceData?.lxFile?.numericSongID == "9876543210987654321" && tracks[0].sourceData?.meta.albumId == "7")
        precondition(tracks[1].sourceData?.songmid == "42" && tracks[1].sourceData?.lxFile?.albumAudioId == "9007199254740993")
        precondition(tracks[1].sourceData?.meta.picUrl == "https://imge.kugou.com/stdmusic/480/cover.jpg")

        let legacy = Data(("\u{FEFF}" + #"{"type":"playList","data":[{"name":"旧版","list":[{"source":"kw","songmid":"MUSIC_0042","name":"酷我歌曲","interval":"00:63","types":[{"type":"128k"}]},{"source":"wy","songmid":9876543210987654321,"name":"网易云歌曲","img":"https://p1.music.126.net/cover.png?token=not-saved","_types":{"320k":{"size":1234}}}]},{"list":[]}]}"#).utf8)
        let plainFile = temp.appendingPathComponent("旧版.json")
        try legacy.write(to: plainFile)
        let old = try LXPlaylistFile.read(from: plainFile)
        do {
            _ = try LXPlaylistFile.read(from: plainFile.appendingPathExtension("txt"))
            preconditionFailure("选错文件时应在读取前拒绝")
        } catch let issue as PlayerIssue { precondition(issue.diagnosticCode == .wrongExtension) }
        precondition(old.map(\.title) == ["旧版", "未命名歌单 2"] && old[1].tracks.isEmpty)
        precondition(old[0].tracks.map(\.id) == ["kw_0042", "wy_9876543210987654321"] && old[0].tracks[0].seconds == 0)
        precondition(old[0].tracks[1].sourceData?.meta.picUrl == nil && old[0].tracks[1].sourceData?.meta.qualitys.map(\.type) == ["320k"])
        let midpoint = v2.count / 2
        let multiMember = try gzip(Data(v2.prefix(midpoint))) + gzip(Data(v2.dropFirst(midpoint)))
        let combined = try LXPlaylistFile.parse(multiMember)
        precondition(combined[0].tracks == tracks)

        func rejects(_ data: Data, containing text: String, code: DiagnosticCode = .invalidPlaylist) throws {
            do { _ = try LXPlaylistFile.parse(data); preconditionFailure("非法文件不应被接受") }
            catch let issue as PlayerIssue { precondition(issue.message.contains(text) && issue.diagnosticCode == code) }
        }
        try rejects(Data(#"{"type":"setting","data":{}}"#.utf8), containing: "不是设置或完整备份")
        try rejects(Data(#"{"type":"playListPart_v2","data":{"list":null}}"#.utf8), containing: "无法识别")
        try rejects(Data([31, 139, 8]), containing: "无法解压", code: .badGzip)
        var damaged = archive
        damaged[damaged.count - 8] ^= 1
        try rejects(damaged, containing: "无法解压", code: .badGzip)
        try rejects(archive + Data([0xff]), containing: "无法解压", code: .badGzip)
        let oversize = Data(repeating: 0, count: 8 * 1024 * 1024 + 1)
        try rejects(oversize, containing: "超过 8 MiB", code: .tooLarge)
        try rejects(try gzip(oversize), containing: "超过 8 MiB", code: .tooLarge)
        let rows = String(repeating: "null,", count: 20_000) + "null"
        try rejects(Data(#"{"type":"playListPart","data":{"list":[\#(rows)]}}"#.utf8), containing: "20,000", code: .entryLimit)

        let storage = temp.appendingPathComponent("歌单.json")
        let playlists = LocalPlaylists(storageURL: storage)
        precondition(playlists.lists.isEmpty)
        precondition(playlists.create(imported[0].title, tracks: tracks))
        let id = playlists.lists[0].id
        precondition(playlists.add(tracks + old[0].tracks, to: id) && playlists.add(old[0].tracks, to: id))
        let restored = LocalPlaylists(storageURL: storage).lists[0].tracks
        precondition(restored == tracks + old[0].tracks)
        let persisted = try String(contentsOf: storage, encoding: .utf8)
        precondition(!persisted.contains("secret") && !persisted.contains("not-saved") && !persisted.contains("not-the-platform-id"))

        let runtime = LXRuntime(); defer { runtime.close() }
        let script = """
            lx.on('request', ({ source, action, info: { type, musicInfo: m } }) => {
                if (action !== 'musicUrl' || m.lxFile || !m.typeUrl || Object.keys(m.typeUrl).length) throw Error('bad base')
                if (source === 'tx' && type === 'flac' && m.mid === '001AbC' && m.songmid === m.mid &&
                    m.songId === '9876543210987654321' && m.meta.id === m.songId && m.strMediaMid === 'Media1' &&
                    m.meta.albumMid === 'Ab09' && m.albumName === '示例专辑' && m.types[0].size === '10.5 MB') return 'https://media.invalid/tx.flac'
                if (source === 'kg' && type === '320k' && m.meta.hash === m.hash && m.songmid === '42' &&
                    m.albumAudioId === '9007199254740993' && m._types['320k'].hash === '0123456789abcdef0123456789abcde0') return 'https://media.invalid/kg.mp3'
                throw Error('bad row')
            })
            lx.send('inited', { sources: {
                tx: { type: 'music', actions: ['musicUrl'], qualitys: ['flac'] },
                kg: { type: 'music', actions: ['musicUrl'], qualitys: ['320k'] }
            } })
            """
        try await runtime.start(script: script, name: "洛雪歌单参数测试", bootstrap: String(contentsOf: bridge, encoding: .utf8))
        let txAddress = try await runtime.resolve(restored[0].sourceData!)
        let kgAddress = try await runtime.resolve(restored[1].sourceData!)
        precondition(txAddress.url.absoluteString == "https://media.invalid/tx.flac" && kgAddress.url.absoluteString == "https://media.invalid/kg.mp3")
        print("洛雪文件：旧版/v2、gzip 与大小校验、追加去重及 JavaScriptCore 取流参数通过")
    }

    private static func checkQishuiCatalog(bridge: URL, legacy: MusicInfo) async throws {
        let song = #"{"entity":{"track":{"base_info":{"id":9876543210987654321,"name":"<em>目录</em> &amp; 歌曲","duration_ms":123789},"related_info":{"artist_links":[{"id":"007","name":"甲"},{"id":9007199254740993,"name":"乙"}],"album_link":{"id":"009","name":"测试集"}},"display_info":{"cover_url":{"uri":"example/covers/artwork","template_prefix":"fixture"}},"player_info":{"fixture_play_token":"not-saved"},"bit_rates":[{"vid":"not-saved"}]}}}"#
        let extra = (1...18).map { #"{"entity":{"track":{"base_info":{"id":"00\#($0)","name":"后续曲目"}}}}"# }
        let songs = ([song, song] + extra).joined(separator: ",")
        let payload = Data(#"{"err_no":0,"data":{"result_groups":[{"id":"albums","data":{}},{"id":"tracks","has_more":true,"data":[\#(songs)]}]}}"#.utf8)
        let fixture = QishuiFixture(payload: payload)
        let catalog = QishuiCatalog(now: { Date(timeIntervalSince1970: 1_800_000_000) }) { try await fixture.response(to: $0) }
        let delayed = Task { try await catalog.search("迟到", offset: 0) }
        await fixture.waitForDelayedSearch()
        let page: CatalogPage
        do { page = try await catalog.search(" A+B & 音乐 ", offset: 0) }
        catch { await fixture.releaseDelayedSearch(); throw error }
        await fixture.releaseDelayedSearch()
        let otherPage = try await delayed.value
        let calls = await fixture.received, tokens = await fixture.tokenCount
        precondition(tokens == 2 && calls == ["迟到:fixture-1", "A+B & 音乐:fixture-1", "A+B & 音乐:fixture-2", "迟到:fixture-2"])
        precondition(page.tracks.count == 15 && page.nextOffset == nil && otherPage.tracks == page.tracks)
        guard let track = page.tracks.first, let info = track.sourceData else { preconditionFailure("汽水目录为空") }
        let id = "9876543210987654321"
        let cover = "https://p3-luna.douyinpic.com/img/example/covers/artwork~fixture-resize:960:960.png"
        precondition(track.source == "qs" && track.id == "qs_\(id)" && info.id == track.id && info.songmid == id && info.meta.songId == id)
        precondition(track.title == "目录 & 歌曲" && track.artist == "甲 / 乙" && track.seconds == 124 && info.interval == "02:04")
        precondition(info.meta.picUrl == cover && info.meta.albumId == "009" && info.qishui?.duration == 123.789 && info.meta.qualitys.isEmpty)
        precondition(info.qishui?.artists.map(\.id) == ["007", "9007199254740993"] && page.tracks[1].sourceId == "001")
        precondition(QishuiCatalog.coverURL("https://p3-luna.douyinpic.com.invalid/a.png") == nil)
        precondition(QishuiCatalog.coverURL("https://p3-luna.douyinpic.com/a.png?token=value") == nil)
        let stored = try JSONEncoder().encode([track])
        let json = String(decoding: stored, as: UTF8.self)
        precondition(!["player_info", "bit_rates", "not-saved", "fixture-1", "fixture-2"].contains { json.contains($0) })
        let restored = try JSONDecoder().decode([Track].self, from: stored)
        let restoredLegacy = try JSONDecoder().decode(MusicInfo.self, from: JSONEncoder().encode(legacy))
        precondition(restored == [track] && restoredLegacy == legacy && restoredLegacy.qishui == nil)
        let empty = try QishuiCatalog.parse(Data(#"{"err_no":0,"data":{"result_groups":[]}}"#.utf8))
        precondition(empty.tracks.isEmpty && empty.nextOffset == nil)
        for response in ["", #"{"err_no":0,"data":{}}"#, #"{"err_no":0,"data":{"result_groups":[{"id":"tracks"}]}}"#] {
            do { _ = try QishuiCatalog.parse(Data(response.utf8)); preconditionFailure("异常结果不能当作空目录") }
            catch is PlayerIssue {}
        }
        do { _ = try await catalog.search("无分页", offset: 15); preconditionFailure("汽水不支持分页") }
        catch is PlayerIssue {}

        let rejecting = QishuiFixture(payload: payload, alwaysRejectToken: true)
        let failing = QishuiCatalog(now: { Date(timeIntervalSince1970: 1_800_000_000) }) { try await rejecting.response(to: $0) }
        do { _ = try await failing.search("令牌失效", offset: 0); preconditionFailure("应报告刷新失败") }
        catch let issue as PlayerIssue { precondition(issue.message.contains("28001008") && !issue.message.contains("fixture")) }
        let failedTokens = await rejecting.tokenCount, failedCalls = await rejecting.received
        precondition(failedTokens == 2 && failedCalls.count == 2)

        let runtime = LXRuntime(); defer { runtime.close() }
        let script = """
            lx.on('request', ({ source, action, info }) => {
                const m = info.musicInfo
                if (source !== 'qishui' || m.source !== source || action !== 'musicUrl' || info.type !== 'flac' ||
                    m.id !== '\(id)' || m.songId !== m.id || m.songmid !== m.id || m.meta.songId !== m.id ||
                    m.artists[1].id !== '9007199254740993' || m.album.id !== '009' || m.album.url_cover !== '\(cover)' ||
                    m.duration !== 123.789 || m.meta.qualitys.length || m.player_info || m.bit_rates || m.qishui) throw Error('bad arguments')
                return 'https://media.invalid/qs.mp3'
            })
            lx.send('inited', { sources: { qishui: { type: 'music', actions: ['musicUrl'], qualitys: ['flac'] } } })
            """
        try await runtime.start(script: script, name: "汽水协议测试", bootstrap: String(contentsOf: bridge, encoding: .utf8))
        let address = try await runtime.resolve(restored[0].sourceData!)
        precondition(address.url.absoluteString == "https://media.invalid/qs.mp3")
        print("汽水首屏、令牌刷新与并发、目录持久化及 JavaScriptCore 脚本参数：通过")
    }

    private static func checkKugouKuwoLyrics() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let kuwo = Track(source: "kw", sourceId: "007", title: "酷我测试", artist: "甲", seconds: 20, sourceData: nil)
        let transport = SongPresentationTransport(session: session)
        let kw = try await KugouKuwoLyrics.load(for: kuwo, using: transport)
        precondition(kw == .timed([.init(seconds: 1.5, text: "第一 & 行"), .init(seconds: 8, text: "第二行")]))
        precondition(kw?.activeIndex(at: 7) == 0 && kw?.activeIndex(at: 8) == 1)
        let kugou = Track(source: "kg", sourceId: "0123456789abcdef0123456789abcdef", title: "测试 (Live)", artist: "乙", seconds: 95, sourceData: nil)
        let kg = try await KugouKuwoLyrics.load(for: kugou, using: transport)
        precondition(kg == .timed([.init(seconds: 2.5, text: "现场歌词")]))
        let unmatched = Track(source: "kg", sourceId: kugou.sourceId, title: "另一首歌曲", artist: "乙", seconds: 95, sourceData: nil)
        let absent = try await KugouKuwoLyrics.load(for: unmatched, using: transport)
        precondition(absent == nil)
        print("酷我歌词时间轴、酷狗版本匹配和定向下载：通过")
    }

    private static func checkKugouKuwoCatalog(bridge: URL) async throws {
        let kuwoSearch = try KugouKuwoCatalog.request(for: " A+B ", platform: .kuwo, offset: 15)
        let kugouSearch = try KugouKuwoCatalog.request(for: " A+B ", platform: .kugou, offset: 15)
        precondition(kuwoSearch.url?.host == "search.kuwo.cn" && kuwoSearch.url?.query?.contains("pn=1") == true)
        precondition(kugouSearch.url?.host == "mobiles.kugou.com" && kugouSearch.url?.query?.contains("page=2") == true)
        precondition(kugouSearch.url?.absoluteString.contains("A%2BB") == true)
        let kwData = Data(#"{"TOTAL":"31","abslist":[null,{"MUSICRID":"MUSIC_0009007199254740993","SONGNAME":"<em>十年</em>&amp;歌","ARTIST":"甲","DURATION":"120","ALBUMID":"002","web_albumpic_short":"120/s4s51/98/2558130779.jpg","N_MINFO":"bitrate:320,size:4Mb;bitrate:128,size:2Mb"},{"MUSICRID":"MUSIC_0009007199254740993","SONGNAME":"重复"}]}"#.utf8)
        let kw = try KugouKuwoCatalog.parse(kwData, platform: .kuwo, offset: 15)
        precondition(kw.nextOffset == 30 && kw.tracks.count == 1)
        let kuwo = kw.tracks[0]
        let kuwoInfo = kuwo.sourceData!
        precondition(kuwo.id == "kw_0009007199254740993" && kuwo.title == "十年&歌" && kuwo.seconds == 120)
        precondition(kuwoInfo.songmid == kuwo.sourceId && kuwoInfo.musicId == nil && kuwoInfo.meta.albumId == "002")
        precondition(kuwoInfo.meta.qualitys.map(\.type) == ["128k", "320k"] && kuwoInfo.meta._qualitys["320k"]?.size == "4Mb")
        precondition(kuwoInfo.meta.picUrl == "https://img1.kuwo.cn/star/albumcover/500/s4s51/98/2558130779.jpg")
        let kgData = Data(#"{"status":1,"data":{"total":16,"info":[{"hash":"0123456789ABCDEF0123456789ABCDEF","songname":"<em>酷狗</em>","singername":"乙","duration":95,"image":"http://imge.kugou.com/stdmusic/{size}/cover.jpg"},{"hash":"bad","songname":"无效"}]}}"#.utf8)
        let kg = try KugouKuwoCatalog.parse(kgData, platform: .kugou, offset: 15)
        precondition(kg.nextOffset == nil && kg.tracks.count == 1)
        let kugou = kg.tracks[0]
        let kugouInfo = kugou.sourceData!
        precondition(kugou.id == "kg_0123456789abcdef0123456789abcdef" && kugou.title == "酷狗" && kugou.seconds == 95)
        precondition(kugouInfo.hash == kugou.sourceId && kugouInfo.meta.songId == kugou.sourceId)
        precondition(kugouInfo.meta.picUrl == "https://imge.kugou.com/stdmusic/480/cover.jpg")
        precondition(KugouKuwoCatalog.coverURL("https://img1.kuwo.cn.example/cover.jpg", platform: .kuwo) == nil)
        precondition(KugouKuwoCatalog.coverURL("https://imge.kugou.com/cover.jpg", platform: .kuwo) == nil)
        let saved = try JSONDecoder().decode([Track].self, from: JSONEncoder().encode([kuwo, kugou]))
        precondition(saved == [kuwo, kugou])

        let runtime = LXRuntime(); defer { runtime.close() }
        let script = """
            lx.on('request', ({ source, info }) => {
                const song = info.musicInfo
                if (source === 'kw' && song.songmid === '0009007199254740993' && info.type === '320k') return 'https://media.invalid/kw.mp3'
                if (source === 'kg' && song.hash === '0123456789abcdef0123456789abcdef' && info.type === '128k') return 'http://media.invalid/kg.mp3'
                throw Error('unexpected track')
            })
            lx.send('inited', { sources: {
                kw: { type: 'music', actions: ['musicUrl'], qualitys: ['320k'] },
                kg: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] }
            } })
            """
        try await runtime.start(script: script, name: "酷我酷狗协议测试", bootstrap: String(contentsOf: bridge, encoding: .utf8))
        let resolvedKuwo = try await runtime.resolve(saved[0].sourceData!)
        let resolvedKugou = try await runtime.resolve(saved[1].sourceData!)
        precondition(resolvedKuwo.url.absoluteString == "https://media.invalid/kw.mp3" && !resolvedKuwo.upgradedToHTTPS)
        precondition(resolvedKugou.url.absoluteString == "https://media.invalid/kg.mp3" && resolvedKugou.upgradedToHTTPS)
        print("酷我 RID、酷狗 hash、分页和独立音质取流：通过")
    }

    @MainActor
    private static func checkQQCatalogAndPlayback(bridge: URL, netease: MusicInfo, temp: URL) async throws {
        let request = try QQCatalog.request(for: " A+B & 音乐 ", offset: 15)
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
        precondition(request.url?.host == "c.y.qq.com" && request.url?.absoluteString.contains("A%2BB") == true)
        precondition(query?.queryItems?.contains(URLQueryItem(name: "p", value: "2")) == true)
        let payload = Data(#"{"code":0,"data":{"song":{"totalnum":"30","list":[{"songmid":"001AbC","songid":"9007199254740993","strMediaMid":"FileMID","songname":"测试 &amp; 回归","singer":[{"name":"甲"},{"name":"乙"}],"interval":120,"albummid":"00Album","albumname":"测试集","albumid":7,"size128":200,"size320":"400","sizeflac":0},{"mid":"001AbC","title":"重复"},{"mid":"../bogus","title":"无效"}]}}}"#.utf8)
        let first = try QQCatalog.parse(payload, offset: 0)
        let last = try QQCatalog.parse(payload, offset: 15)
        precondition(first.nextOffset == 15 && last.nextOffset == nil && first.tracks.count == 1)
        let track = first.tracks[0]
        precondition(track.id == "tx_001AbC" && track.title == "测试 & 回归" && track.artist == "甲 / 乙" && track.seconds == 120)
        let info = track.sourceData!
        precondition(info.songmid == "001AbC" && info.mid == "001AbC" && info.musicId == nil && info.meta.songId == "001AbC")
        precondition(info.meta.picUrl == "https://y.gtimg.cn/music/photo_new/T002R500x500M00000Album.jpg")
        precondition(info.meta.qualitys.map(\.type) == ["128k", "320k"] && info.meta._qualitys["320k"]?.size == "400")
        let nested = QQCatalog.track(from: ["mid": "NestedMID", "title": "歌单曲目", "strMediaMid": "bad/url",
                                            "file": ["media_mid": "NestedFile", "size_flac": 1024]])?.sourceData
        precondition(nested?.lxFile?.strMediaMid == "NestedFile" && nested?.meta.qualitys.map(\.type) == ["flac"])
        precondition(QQCatalog.track(from: ["mid": "LegacyMID", "title": "旧曲目"])?.sourceData?.meta.qualitys.map(\.type) == ["128k"])
        try checkQQLyrics(track: track)

        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let source = temp.appendingPathComponent("qq-fixture.js")
        try Data("""
            lx.on('request', ({ source, action, info }) => {
                const song = info.musicInfo
                if (source !== 'tx' || action !== 'musicUrl' || info.type !== '320k' ||
                    song.songmid !== '001AbC' || song.mid !== '001AbC' || song.meta.songId !== '001AbC' ||
                    song.strMediaMid !== 'FileMID' || song.meta.strMediaMid !== 'FileMID' ||
                    song.songId !== '9007199254740993' || song.albumMid !== '00Album' || song._types['320k'].size !== '400') throw Error('unexpected metadata')
                return 'http://media.invalid/qq.mp3'
            })
            lx.send('inited', { sources: { tx: { type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k'] } } })
            """.utf8).write(to: source)
        let domain = "AnhePlayer.qq-catalog-test.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        let sources = SourceLibrary(storageURL: temp.appendingPathComponent("active-source.json"), bridgeURL: bridge, preferences: preferences)
        await sources.importFile(source)
        precondition(sources.activeID != nil)
        sources.setPreferredQuality(.high)
        let libraryURL = temp.appendingPathComponent("listening-library.json")
        let library = ListeningLibrary(storageURL: libraryURL)
        library.toggleFavorite(track)
        let restored = ListeningLibrary(storageURL: libraryURL).favorites.first!
        let playback = try await sources.playbackAddress(for: restored)
        precondition(playback.url.absoluteString == "https://media.invalid/qq.mp3" && playback.upgradedToHTTPS)
        let unsupported = Track(source: netease.source, sourceId: netease.songmid, title: netease.name, artist: netease.singer,
                                seconds: 12, sourceData: netease)
        do {
            _ = try await sources.playbackAddress(for: unsupported)
            preconditionFailure("不应把网易云曲目交给只支持 QQ 音乐的脚本")
        } catch let issue as PlayerIssue { precondition(issue.message.contains("网易云")) }
        print("QQ 音乐搜索映射、来源持久化、原生取流和平台隔离：通过")
    }

    private static func checkQQLyrics(track: Track) throws {
        let request = QQPresentation.lyricsRequest(for: track)
        precondition(request?.url?.host == "c.y.qq.com" && request?.url?.query?.contains("songmid=001AbC") == true)
        precondition(QQPresentation.lyricsRequest(for: Track.samples[0]) == nil)
        let raw = Data(#"{"code":0,"retcode":0,"lyric":"[ti:测试]&#10;[00:01.50]A &amp; B&#x0a;[00:02]&#x97F3;&#20048;"}"#.utf8)
        let timed = try QQPresentation.parseLyrics(raw)
        precondition(timed == .timed([.init(seconds: 1.5, text: "A & B"), .init(seconds: 2, text: "音乐")]))
        let encoded = Data("[00:03.5]QQ &lt;测试&gt;".utf8).base64EncodedString()
        let payload = try JSONSerialization.data(withJSONObject: ["code": 0, "lyric": encoded])
        let decoded = try QQPresentation.parseLyrics(payload)
        precondition(decoded == .timed([.init(seconds: 3.5, text: "QQ <测试>")]))
        let absent = try QQPresentation.parseLyrics(Data(#"{"code":0,"lyric":""}"#.utf8))
        precondition(absent == nil)
        print("QQ 音乐歌词请求、转义及 Base64 解析：通过")
    }

    private static func checkAudioEffectsSettings() throws {
        precondition(AudioEffectsPreset.all.count == 10 && Set(AudioEffectsPreset.all.map(\.id)).count == 10)
        var settings = AudioEffectsSettings.defaults
        precondition(settings.isValid && !settings.enabled)
        for preset in AudioEffectsPreset.all {
            settings.select(preset)
            precondition(settings.isValid && settings.enabled && settings.gains.count == 10)
            let restored = try JSONDecoder().decode(AudioEffectsSettings.self, from: JSONEncoder().encode(settings))
            precondition(restored == settings)
        }
        settings.setGain(99, at: 0)
        precondition(settings.isValid && settings.presetID == "custom" && settings.gains[0] == 12)
        settings.setGain(-99, at: 9)
        settings.setPreamp(-99)
        precondition(settings.isValid && settings.gains[9] == -12 && settings.preamp == -24)
        let saved = settings
        settings.setGain(.nan, at: 0); settings.setGain(3, at: 10); settings.setPreamp(.infinity)
        precondition(settings == saved)
        settings.enabled = false
        precondition(settings.isValid && settings.gains == saved.gains)
        settings.gains.removeLast()
        precondition(!settings.isValid)
        settings = .defaults; settings.presetID = "unknown"
        precondition(!settings.isValid)
        settings = .defaults; settings.gains[0] = 1
        precondition(!settings.isValid)
        print("音效预设、参数边界、自定义标记及持久化数据校验：通过")
    }

    private static func checkPlaybackOrder() {
        let a = UUID(), b = UUID(), c = UUID(), new = UUID()
        let ids = [a, b, c]
        let sequential = PlaybackOrder()
        precondition(sequential.next(after: b, in: ids) == c && sequential.next(after: c, in: ids) == nil)
        precondition(sequential.skip(-1, from: a, in: ids) == nil)
        let repeatAll = PlaybackOrder(.repeatAll)
        precondition(repeatAll.next(after: c, in: ids) == a && repeatAll.skip(-1, from: a, in: ids) == c)
        precondition(repeatAll.next(after: a, in: [a]) == a && repeatAll.skip(1, from: a, in: [a]) == nil)
        let repeatOne = PlaybackOrder(.repeatOne)
        precondition(repeatOne.next(after: b, in: ids) == b && repeatOne.skip(1, from: b, in: ids) == c)
        precondition(repeatOne.next(after: new, in: ids) == nil)
        var shuffle = PlaybackOrder(.shuffle, ids: ids, current: a, savedOrder: [0, 2, 1])
        precondition(shuffle.next(after: a, in: ids) == c && shuffle.next(after: c, in: ids) == b)
        precondition(shuffle.next(after: b, in: ids) == a && shuffle.skip(-1, from: a, in: ids) == b)
        let edited = [a, new, b]
        shuffle.reconcile(with: edited, current: a, playNext: [new])
        precondition(shuffle.traversal(in: edited) == [a, new, b] && shuffle.savedOrder(in: edited) == [0, 1, 2])
        let another = UUID(), last = UUID(), appended = edited + [another, last]
        shuffle.reconcile(with: appended, current: a)
        precondition(shuffle.traversal(in: appended) == [a, new, b, another, last] && shuffle.next(after: a, in: appended) == new)
        var batchShuffle = PlaybackOrder(.shuffle, ids: ids, current: a, savedOrder: [0, 2, 1])
        let queued = [a, new, another, b, c]
        batchShuffle.reconcile(with: queued, current: a, playNext: [new, another])
        precondition(batchShuffle.traversal(in: queued) == [a, new, another, c, b])
        precondition(batchShuffle.next(after: a, in: queued) == new && batchShuffle.next(after: new, in: queued) == another)
        precondition(batchShuffle.savedOrder(in: queued) == [0, 1, 2, 4, 3])
        batchShuffle.reconcile(with: queued, current: a, playNext: [a, c, c, UUID(), b])
        precondition(batchShuffle.traversal(in: queued) == [a, c, b, new, another])
        var withoutCurrent = PlaybackOrder(.shuffle, ids: ids, current: a, savedOrder: [0, 2, 1])
        withoutCurrent.reconcile(with: [b, c, new, another], current: a, playNext: [another, new])
        precondition(withoutCurrent.traversal(in: [b, c, new, another]) == [c, b, another, new])
        var ordinary = PlaybackOrder(.sequential)
        ordinary.reconcile(with: queued, current: a, playNext: [new, another])
        precondition(ordinary.traversal(in: queued) == queued)
        let repaired = PlaybackOrder(.shuffle, ids: ids, current: b, savedOrder: [0, 0, 3]).traversal(in: ids)
        precondition(repaired.first == b && Set(repaired) == Set(ids) && repaired.count == ids.count)
        print("播放顺序：列表循环、单曲循环、随机顺序恢复与编辑通过")
    }

    private static func checkPlaybackQueueEditing() {
        let shared = Track(source: "wy", sourceId: "1", title: "Shared Side", artist: "Alpha", seconds: 120, sourceData: nil)
        let other = Track(source: "kw", sourceId: "1", title: "Other Side", artist: "Beta", seconds: 130, sourceData: nil)
        let a = PlaybackQueueEntry(track: shared), b = PlaybackQueueEntry(track: shared)
        let c = PlaybackQueueEntry(track: other), d = PlaybackQueueEntry(track: other)
        let entries = [a, b, c, d], ids = entries.map(\.id)
        precondition(a.track.id == b.track.id && a.id != b.id)
        precondition(PlaybackQueueBrowsing(query: "  ").visibleEntries(in: entries) == entries)
        let matching = PlaybackQueueBrowsing(query: "alpha side").visibleEntries(in: entries)
        precondition(matching == [a, b])
        precondition(PlaybackQueueBrowsing(query: "ALPHA other").visibleEntries(in: entries).isEmpty)
        precondition(PlaybackQueueBrowsing(query: "beta").visibleEntries(in: [d, a, c, b]) == [d, c])

        var selection = PlaybackQueueSelection()
        selection.toggle(c.id)
        selection.toggle(a.id)
        precondition(selection.ids == [a.id, c.id] && !selection.ids.contains(b.id))
        selection.toggleVisible(Set(matching.map(\.id)))
        precondition(selection.ids == [a.id, b.id, c.id])
        selection.toggleVisible(Set(matching.map(\.id)))
        precondition(selection.ids == [c.id])
        selection.toggleVisible([])
        selection.retain([d, c, b, a])
        precondition(selection.ids == [c.id])
        selection.retain([a, b, d])
        precondition(selection.ids.isEmpty)

        let sequential = PlaybackOrder()
        let kept = PlaybackQueueRemoval(entries: entries, currentID: b.id, removing: [a.id, c.id], order: sequential)
        precondition(kept?.entries == [b, d] && kept?.currentID == b.id)
        let duplicate = PlaybackQueueRemoval(entries: entries, currentID: a.id, removing: [a.id], order: sequential)
        precondition(duplicate?.entries == [b, c, d] && duplicate?.currentID == b.id && duplicate?.shouldAutoplay == true)
        let skipBatch = PlaybackQueueRemoval(entries: entries, currentID: a.id, removing: [a.id, b.id, c.id], order: sequential)
        precondition(skipBatch?.entries == [d] && skipBatch?.currentID == d.id && skipBatch?.shouldAutoplay == true)
        let tail = PlaybackQueueRemoval(entries: entries, currentID: c.id, removing: [c.id, d.id], order: sequential)
        precondition(tail?.entries == [a, b] && tail?.currentID == b.id && tail?.shouldAutoplay == false)
        let repeatOne = PlaybackQueueRemoval(entries: entries, currentID: a.id, removing: [a.id, b.id], order: PlaybackOrder(.repeatOne))
        precondition(repeatOne?.currentID == c.id && repeatOne?.shouldAutoplay == true)
        let repeatAll = PlaybackQueueRemoval(entries: entries, currentID: d.id, removing: [a.id, d.id], order: PlaybackOrder(.repeatAll))
        precondition(repeatAll?.entries == [b, c] && repeatAll?.currentID == b.id && repeatAll?.shouldAutoplay == true)

        var shuffle = PlaybackOrder(.shuffle, ids: ids, current: a.id, savedOrder: [2, 0, 3, 1])
        let shuffled = PlaybackQueueRemoval(entries: entries, currentID: a.id, removing: [a.id, d.id], order: shuffle)
        precondition(shuffled?.entries == [b, c] && shuffled?.currentID == b.id && shuffled?.shouldAutoplay == true)
        shuffle.reconcile(with: [b.id, c.id], current: b.id)
        precondition(shuffle.traversal(in: [b.id, c.id]) == [c.id, b.id])
        let wrapped = PlaybackQueueRemoval(entries: [b, c], currentID: b.id, removing: [b.id], order: shuffle)
        precondition(wrapped?.currentID == c.id && wrapped?.shouldAutoplay == true)

        for mode in PlaybackMode.allCases {
            let order = PlaybackOrder(mode, ids: ids, current: b.id, savedOrder: [2, 0, 3, 1])
            let empty = PlaybackQueueRemoval(entries: entries, currentID: b.id, removing: Set(ids), order: order)
            precondition(empty?.entries.isEmpty == true && empty?.currentID == nil && empty?.shouldAutoplay == false)
            let one = PlaybackQueueRemoval(entries: [a], currentID: a.id, removing: [a.id], order: PlaybackOrder(mode, ids: [a.id]))
            precondition(one?.entries.isEmpty == true && one?.currentID == nil && one?.shouldAutoplay == false)
        }
        precondition(PlaybackQueueRemoval(entries: entries, currentID: a.id, removing: [], order: sequential) == nil)
        precondition(PlaybackQueueRemoval(entries: entries, currentID: a.id, removing: [UUID()], order: sequential) == nil)
        precondition(PlaybackQueueRemoval(entries: entries, currentID: UUID(), removing: [a.id], order: sequential) == nil)
        precondition(PlaybackQueueRemoval(entries: [a, a], currentID: a.id, removing: [a.id], order: sequential) == nil)
        let staleOrder = PlaybackOrder(.shuffle, ids: [a.id, b.id], current: a.id, savedOrder: [0, 1])
        precondition(PlaybackQueueRemoval(entries: entries, currentID: a.id, removing: [a.id], order: staleOrder) == nil)
        print("队列搜索、多选独立条目、整组移除、当前项保留和各播放模式接续：通过")
    }

    private static func checkNowPlayingArtworkState() {
        let first = UUID(), duplicate = UUID(), revised = UUID()
        var state = NowPlayingArtworkState<String>()
        let original = state.select(entryID: first)!
        precondition(state.accept("封面一", for: original))
        precondition(state.select(entryID: first) == nil && state.artwork == "封面一")

        let next = state.select(entryID: duplicate)!
        precondition(state.artwork == nil && !state.accept("迟到的封面", for: original))
        precondition(state.accept(nil, for: next) && state.artwork == nil)
        let revisited = state.select(entryID: first)!
        precondition(revisited != original && !state.accept("旧请求", for: original))
        precondition(state.accept("返回上一首", for: revisited))

        let updated = state.select(entryID: first, revision: revised)!
        precondition(state.artwork == nil && !state.accept("旧版本", for: revisited))
        precondition(state.accept("补齐封面", for: updated))
        precondition(state.select(entryID: nil) == nil && state.request == nil && state.artwork == nil)
        precondition(!state.accept("清空后迟到", for: updated))

        let restored = state.select(entryID: first, onlineEligible: true)!
        precondition(!restored.allowsNetwork)
        let started = state.select(entryID: first, onlineEligible: true, wantsPlay: true)!
        precondition(started.allowsNetwork && !state.accept("恢复时的旧结果", for: restored))
        precondition(state.accept("在线封面", for: started))
        precondition(state.select(entryID: first, onlineEligible: true) == nil && state.artwork == "在线封面")
        let offline = state.select(entryID: first, wantsPlay: true)!
        precondition(!offline.allowsNetwork && state.artwork == nil && !state.accept("迟到的在线封面", for: started))
        let playingOnline = state.select(entryID: first, onlineEligible: true, wantsPlay: true)!
        precondition(playingOnline.allowsNetwork)
        let pausedNewEntry = state.select(entryID: duplicate, onlineEligible: true)!
        precondition(!pausedNewEntry.allowsNetwork && !state.accept("换曲后迟到", for: playingOnline))
        precondition(SongArtworkImage.thumbnail(Data("not an image".utf8)) == nil)
        print("系统封面请求：换曲清除、迟到结果、补齐刷新及在线播放边界通过")
    }

    private static func checkSongDetails() {
        let local = LocalSong(id: "local", title: "本地歌曲", artist: "AC/DC", album: "本地专辑", seconds: 120, format: .mp3)
        let details = SongDetails(track: local.track, localSongs: [local])
        precondition(details.title == local.title && details.seconds == 120 && details.artists == ["AC/DC"])
        precondition(details.artistTarget("AC/DC") == .local(.init(kind: .artist, song: local)))
        precondition(details.albumTarget == .local(.init(kind: .album, song: local)))
        let missing = SongDetails(track: local.track, localSongs: [])
        precondition(missing.localSong == nil && missing.artistTarget("AC/DC") == nil && missing.albumTarget == nil)
        let empty = LocalSong(id: "empty", title: "无标签", artist: "", album: "", seconds: 0, format: .m4a)
        let noTags = SongDetails(track: empty.track, localSongs: [empty])
        precondition(noTags.artists.isEmpty && noTags.albumTarget == nil)
        for platform in MusicPlatform.allCases {
            let info = MusicInfo(id: "test", songmid: "1", name: "歌曲", singer: "甲 / 乙 / 甲", source: platform.rawValue, interval: "02:00",
                                 meta: .init(songId: "1", albumName: " 专辑 ", albumId: "platform-album-id", qualitys: [], _qualitys: [:]))
            let track = Track(source: platform.rawValue, sourceId: "1", title: "歌曲", artist: info.singer, seconds: 120, sourceData: info)
            let online = SongDetails(track: track, localSongs: [local])
            precondition(online.localSong == nil && online.artists == ["甲", "乙"] && online.sourceTitle == platform.title)
            precondition(online.artistTarget("乙") == .search(.init(query: "乙", platform: platform)))
            precondition(online.albumTarget == .search(.init(query: "专辑", platform: platform)))
            precondition(online.artistTarget("其他歌手") == nil)
        }
        var info = MusicInfo(id: "qs_1", songmid: "1", name: "歌曲", singer: "旧歌手文本", source: "qs", interval: "02:00",
                             meta: .init(songId: "1", albumName: "", albumId: nil, qualitys: [], _qualitys: [:]))
        info.qishui = .init(artists: [.init(id: "a", name: "甲"), .init(id: "b", name: "乙"), .init(id: "a", name: "甲")], duration: nil)
        let qishui = Track(source: "qs", sourceId: "1", title: "歌曲", artist: info.singer, seconds: 120, sourceData: info)
        let structured = SongDetails(track: qishui, localSongs: [])
        precondition(structured.artists == ["甲", "乙"] && structured.artistTarget("甲") == .search(.init(query: "甲", platform: .qishui)))
        let unknown = Track(source: "other", sourceId: "1", title: "歌曲", artist: "歌手", seconds: 0, sourceData: nil)
        precondition(SongDetails(track: unknown, localSongs: []).artistTarget("歌手") == nil)
        precondition(SongDetails(track: Track.samples[0], localSongs: []).albumTarget == nil)
        print("歌曲详情：本地标签、多人歌手、按原平台搜索及不可用入口保护通过")
    }

    private static func checkListOrdering() {
        let rows = ["a", "b", "c", "d", "e"]
        precondition(ListOrdering.moving(rows, from: IndexSet(integer: 0), to: 5) == ["b", "c", "d", "e", "a"])
        precondition(ListOrdering.moving(rows, from: IndexSet([2, 4]), to: 1) == ["a", "c", "e", "b", "d"])
        precondition(ListOrdering.moving(rows, from: IndexSet(integer: 2), to: 3) == rows)
        precondition(ListOrdering.moving(rows, from: IndexSet(integer: 5), to: 0) == nil)
        precondition(ListOrdering.moving(rows, from: IndexSet(integer: 1), to: 6) == nil)
    }

    private static func checkNeteasePlaylistImport() async throws {
        let link = "https://music.163.com/#/playlist?id=713"
        for input in [" 713 ", link, "http://music.163.com/playlist?id=713", "https://y.music.163.com/m/playlist/713"] {
            precondition(NeteasePlaylistImport.playlistID(input) == "713")
        }
        for input in ["0", "https://music.163.com.example/playlist?id=713", "https://music.163.com/song?id=713",
                      "https://music.163.com/playlist?id=713&id=714", "https://user@music.163.com/playlist?id=713"] {
            precondition(NeteasePlaylistImport.playlistID(input) == nil)
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let preview = try await PublicPlaylistImport.load(link, idPlatform: .qq, using: session)
        precondition(preview.title == "公开歌单" && preview.total == 4)
        precondition(preview.tracks.map(\.sourceId) == ["002", "9007199254740993"])
        precondition(preview.tracks.first?.sourceData?.musicId == "002")
        print("网易云公开歌单识别、曲目补全和原排序：通过")
    }

    private final class QQShareFixture: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let url = request.url, url.scheme == "https", request.value(forHTTPHeaderField: "Cookie") == nil,
                  request.value(forHTTPHeaderField: "Referer") == "https://y.qq.com/" else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
            }
            let body: String
            switch (url.host ?? "", request.httpMethod ?? "", url.path) {
            case ("c.y.qq.com", "GET", "/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg"):
                body = #"{"code":0,"subcode":4000,"msg":"check privacy error!"}"#
            case ("u.y.qq.com", "POST", "/cgi-bin/musicu.fcg"):
                let rows = (1...200).map { #"{"id":\#($0),"mid":"Song\#($0)","title":"测试曲目","file":{"media_mid":"MediaA"},"album":{"mid":"AlbumA","name":"专辑"},"url":"https://fixture.invalid/not-persisted"}"# }.joined(separator: ",")
                body = #"{"code":0,"req_0":{"code":0,"data":{"code":0,"subcode":0,"dirinfo":{"id":12345678901,"title":"QQ 分享歌单","songnum":205},"total_song_num":205,"hasmore":1,"songlist":[\#(rows)]}}}"#
            default:
                client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    @MainActor
    private static func checkQQPlaylistImport(temp: URL) async throws {
        let link = "https://y.qq.com/n/ryqq/playlist/713"
        for input in [link, "http://y.qq.com/playlist/713", "https://i.y.qq.com/n2/m/share/details/taoge.html?id=713&ADTAG=share",
                      "https://y.qq.com/n/m/detail/taoge/index.html?disstid=713", "https://y.qq.com/n/ryqq_v2/playlist/713"] {
            precondition(QQPlaylistImport.playlistID(input) == "713")
        }
        for input in ["https://y.qq.com.example/n/ryqq/playlist/713", "https://y.qq.com/n/ryqq/songDetail/713",
                      "https://i.y.qq.com/n2/m/share/details/taoge.html?id=713&disstid=714", "https://user@y.qq.com/playlist/713",
                      "https://y.qq.com/playlist/0", "https://c6.y.qq.com/base/fcgi-bin/u?__=123"] {
            precondition(QQPlaylistImport.playlistID(input) == nil)
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let preview = try await PublicPlaylistImport.load(link, idPlatform: .netease, using: session)
        let numeric = try await PublicPlaylistImport.load(" 00713 ", idPlatform: .qq, using: session)
        precondition(preview.title == "QQ & 公开歌单" && preview.total == 6 && preview.tracks == numeric.tracks)
        precondition(preview.tracks.map(\.id) == ["tx_001AbC", "tx_00Def"])
        precondition(preview.tracks[0].sourceData?.mid == "001AbC" && preview.tracks[0].sourceData?.meta.albumId == "7")
        do {
            _ = try QQPlaylistImport.parse(Data(#"{"code":0,"cdlist":[{"disstid":714,"songlist":[]}]}"#.utf8), id: "713")
            preconditionFailure("不能把另一张歌单当作当前结果")
        } catch is PlayerIssue {}
        let many = (1...205).map { #"{"songmid":"mid\#($0)","songname":"曲目"}"# }.joined(separator: ",")
        let capped = try QQPlaylistImport.parse(Data(#"{"code":0,"cdlist":[{"disstid":"713","songlist":[\#(many)]}]}"#.utf8), id: "713")
        precondition(capped.total == 205 && capped.tracks.count == 200 && capped.tracks.last?.sourceId == "mid200")

        let shareLink = "https://i2.y.qq.com/n3/other/pages/details/playlist.html?id=12345678901"
        precondition(QQPlaylistImport.playlistID(shareLink) == "12345678901")
        precondition(QQPlaylistImport.playlistID(shareLink + "&id=2") == nil)
        let shareConfig = URLSessionConfiguration.ephemeral; shareConfig.protocolClasses = [QQShareFixture.self]
        let shareSession = URLSession(configuration: shareConfig); defer { shareSession.invalidateAndCancel() }
        let shared = try await PublicPlaylistImport.load(shareLink, idPlatform: .netease, using: shareSession)
        precondition(shared.title == "QQ 分享歌单" && shared.total == 205 && shared.tracks.count == 200)
        precondition(shared.tracks.first?.sourceId == "Song1" && shared.tracks.last?.sourceId == "Song200")
        precondition(shared.tracks.first?.sourceData?.lxFile?.numericSongID == "1")
        precondition(shared.tracks.first?.sourceData?.lxFile?.strMediaMid == "MediaA")
        let sharedData = try JSONEncoder().encode(shared.tracks)
        precondition(!String(decoding: sharedData, as: UTF8.self).contains("not-persisted"))
        let request = try QQPlaylistImport.musicuRequest(id: "12345678901", offset: 199, size: 1)
        let payload = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
        let param = (payload?["req_0"] as? [String: Any])?["param"] as? [String: Any]
        precondition(param?["song_begin"] as? Int == 199 && param?["song_num"] as? Int == 1)

        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let url = temp.appendingPathComponent("local-playlists.json")
        let store = LocalPlaylists(storageURL: url)
        precondition(store.create("已有歌单", with: preview.tracks[1]))
        let id = store.lists[0].id
        precondition(store.add(preview.tracks, to: id) && store.add(preview.tracks, to: id))
        precondition(LocalPlaylists(storageURL: url).lists.first?.tracks == [preview.tracks[1], preview.tracks[0]])
        precondition(!store.add(preview.tracks, to: UUID()))
        let saved = try String(contentsOf: url, encoding: .utf8)
        precondition(!saved.contains("not-saved"))
        print("QQ 音乐公开歌单识别、目录映射、导入上限与追加去重：通过")
    }

    private static func checkKugouKuwoPlaylistImport() async throws {
        let kwLink = "https://www.kuwo.cn/playlist_detail/803"
        let kgLink = "https://www.kugou.com/yy/special/single/804.html"
        precondition(KugouKuwoPlaylistImport.playlistID(kwLink, platform: .kuwo) == "803")
        precondition(KugouKuwoPlaylistImport.playlistID("https://m.kuwo.cn/play_detail?pid=803", platform: .kuwo) == "803")
        precondition(KugouKuwoPlaylistImport.playlistID(kgLink, platform: .kugou) == "804")
        precondition(KugouKuwoPlaylistImport.playlistID("https://m.kugou.com/plist/list/804", platform: .kugou) == "804")
        precondition(KugouKuwoPlaylistImport.playlistID("https://www.kuwo.cn.example/playlist_detail/803", platform: .kuwo) == nil)
        precondition(KugouKuwoPlaylistImport.playlistID("https://www.kugou.com/song?id=804", platform: .kugou) == nil)
        precondition(KugouKuwoPlaylistImport.playlistID("https://www.kugou.com/playlist?id=804&specialid=805", platform: .kugou) == nil)

        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let kw = try await PublicPlaylistImport.load(kwLink, idPlatform: .qq, using: session)
        precondition(kw.title == "酷我 & 歌单" && kw.total == 53 && kw.tracks.count == 51)
        precondition(kw.tracks.first?.id == "kw_001" && kw.tracks.last?.id == "kw_0053")
        precondition(kw.tracks.first?.sourceData?.songmid == "001" && kw.tracks.first?.sourceData?.meta.picUrl == "https://img1.kuwo.cn/star/albumcover/a.jpg")
        let kg = try await PublicPlaylistImport.load(kgLink, idPlatform: .netease, using: session)
        let numeric = try await PublicPlaylistImport.load(" 00804 ", idPlatform: .kugou, using: session)
        precondition(kg.title == "酷狗公开歌单" && kg.total == 2 && kg.tracks.count == 1 && numeric.tracks == kg.tracks)
        let track = kg.tracks[0]
        precondition(track.sourceData?.hash == "0123456789abcdef0123456789abcdef" && track.title == "示例 - Live" && track.artist == "歌手甲")
        precondition(track.sourceData?.meta.picUrl == "https://imge.kugou.com/stdmusic/480/cover.jpg")
        print("酷我、酷狗公开歌单的固定 HTTPS 目录、分页顺序、去重与曲目映射：通过")
    }

    @MainActor
    private static func checkLocalPlaylists(tracks: [Track], temp: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let url = temp.appendingPathComponent("local-playlists.json")
        let playlists = LocalPlaylists(storageURL: url)
        precondition(playlists.lists.isEmpty && playlists.problem == nil)
        precondition(!LocalPlaylists.isValidName(" \n") && !LocalPlaylists.isValidName(String(repeating: "a", count: 81)) && LocalPlaylists.isValidName(" 测试歌单 "))
        precondition(!playlists.create(" \n") && playlists.lists.isEmpty && playlists.problem != nil)
        playlists.clearProblem()
        precondition(playlists.problem == nil)
        precondition(playlists.create(" 测试歌单 ", with: tracks[0]))
        let id = playlists.lists[0].id
        precondition(playlists.lists[0].name == "测试歌单")
        precondition(playlists.add(tracks[1], to: id) && playlists.add(tracks[0], to: id))
        precondition(playlists.rename(id, to: "新的名称"))
        let restored = LocalPlaylists(storageURL: url)
        precondition(restored.lists.first?.id == id && restored.lists.first?.name == "新的名称")
        precondition(restored.lists.first?.tracks == tracks && restored.lists.first?.tracks[1].sourceData?.musicId == "002")
        restored.moveTracks(in: id, from: IndexSet(integer: 1), to: 0)
        precondition(LocalPlaylists(storageURL: url).lists.first?.tracks == [tracks[1], tracks[0]])
        restored.removeTrack(tracks[0].id, from: id)
        precondition(LocalPlaylists(storageURL: url).lists.first?.tracks == [tracks[1]])
        restored.remove(id)
        precondition(LocalPlaylists(storageURL: url).lists.isEmpty)
        let invalid = Data("broken-playlists".utf8)
        try invalid.write(to: url)
        let damaged = LocalPlaylists(storageURL: url)
        precondition(damaged.problem != nil && !damaged.create("不会覆盖"))
        let unchanged = try Data(contentsOf: url)
        precondition(unchanged == invalid)
        print("本地歌单创建、添加去重、重命名、重新打开及防覆盖：通过")
    }

    @MainActor
    private static func checkOnlinePlaylistFavorites(temp: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let url = temp.appendingPathComponent("online-playlist-favorites.json")
        let favorites = OnlinePlaylistFavorites(storageURL: url)
        let item = PlaylistSearch.Item(platform: .netease, sourceID: "123", title: "公开歌单", creator: "创建者", songCount: 8)
        let other = PlaylistSearch.Item(platform: .netease, sourceID: "456", title: "另一歌单", creator: "创建者", songCount: nil)
        precondition(favorites.items.isEmpty && !favorites.contains(item))
        precondition(favorites.toggle(item, artwork: "https://img.invalid/cover.jpg"))
        precondition(favorites.contains(item) && favorites.items.count == 1)
        precondition(favorites.toggle(item) && favorites.items.isEmpty)
        precondition(favorites.toggle(item) && favorites.toggle(other))
        let restored = OnlinePlaylistFavorites(storageURL: url)
        precondition(restored.items.map(\.id) == [item.id, other.id])
        precondition(restored.remove(restored.items[0]) && restored.items.map(\.id) == [other.id])
        precondition(!restored.contains(item))
        print("在线歌单收藏独立持久化、去重、取消与重启恢复：通过")
    }

    @MainActor
    private static func checkPlaylistBrowsing(temp: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let url = temp.appendingPathComponent("local-playlists.json")
        func track(_ id: String, _ title: String, _ artist: String) -> Track {
            Track(source: "local", sourceId: id, title: title, artist: artist, seconds: 1, sourceData: nil)
        }
        let first = track("1", "Song 10", "Alpha")
        let second = track("2", "Song 2", "Zulu")
        let third = track("3", "Song 2", "Alpha")
        let fourth = track("4", "Café", "Zulu")
        let tracks = [first, second, third, fourth]
        let playlists = LocalPlaylists(storageURL: url)
        precondition(playlists.create("浏览测试", tracks: tracks))
        let saved = try Data(contentsOf: url)

        func browse(_ query: String = "", _ order: PlaylistTrackBrowsing.Order = .original) -> [Track] {
            PlaylistTrackBrowsing(query: query, order: order).visibleTracks(in: playlists.lists[0].tracks)
        }
        precondition(browse(" \n\t") == tracks)
        precondition(browse(" alpha\tSONG ") == [first, third])
        precondition(browse("CAFE") == [fourth])
        precondition(browse("song missing").isEmpty)
        precondition(browse("", .titleAscending) == [fourth, second, third, first])
        precondition(browse("", .titleDescending) == [first, second, third, fourth])
        precondition(browse("", .artistAscending) == [first, third, second, fourth])
        precondition(browse("", .artistDescending) == [second, fourth, first, third])
        precondition(browse("SONG Alpha", .titleAscending) == [third, first])

        let original = PlaylistTrackBrowsing(query: " \n ", order: .original)
        precondition(!original.isFiltering && original.allowsManualReorder && original.visibleTracks(in: []).isEmpty)
        let filtering = PlaylistTrackBrowsing(query: "song", order: .original)
        precondition(filtering.isFiltering && !filtering.allowsManualReorder)
        for order in PlaylistTrackBrowsing.Order.allCases where order != .original {
            precondition(!PlaylistTrackBrowsing(query: "", order: order).allowsManualReorder)
        }

        let afterBrowsing = try Data(contentsOf: url)
        precondition(afterBrowsing == saved && playlists.lists[0].tracks == tracks)
        precondition(LocalPlaylists(storageURL: url).lists.first?.tracks == tracks)
        print("本地歌单多词搜索、稳定排序与原顺序保护：通过")
    }

    @MainActor
    private static func checkPlaylistBatchEditing(temp: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let url = temp.appendingPathComponent("local-playlists.json")
        let a = Track(source: "wy", sourceId: "1", title: "B Side", artist: "Alpha", seconds: 3, sourceData: nil)
        let b = Track(source: "kw", sourceId: "1", title: "A Side", artist: "Beta", seconds: 4, sourceData: nil)
        let c = Track(source: "wy", sourceId: "2", title: "C Side", artist: "Alpha", seconds: 5, sourceData: nil)
        let tracks = [a, b, c]
        var selection = TrackSelection()
        selection.toggle(b.id)
        let visible = PlaylistTrackBrowsing(query: "alpha", order: .titleDescending).visibleTracks(in: tracks)
        precondition(visible == [c, a])
        let visibleIDs = Set(visible.map(\.id))
        selection.toggleVisible(visibleIDs)
        precondition(selection.tracks(in: tracks) == tracks)
        selection.toggleVisible(visibleIDs)
        precondition(selection.tracks(in: tracks) == [b])
        selection.toggle(b.id)
        precondition(selection.ids.isEmpty)
        selection.toggleVisible(visibleIDs)
        selection.retain([a, b])
        precondition(selection.ids == [a.id])
        selection.toggle(b.id)

        let playlists = LocalPlaylists(storageURL: url)
        precondition(playlists.create("来源歌单", tracks: tracks))
        precondition(playlists.create("目标歌单", tracks: [c, b]))
        let source = playlists.lists[0].id, target = playlists.lists[1].id
        precondition(playlists.add(selection.tracks(in: playlists.lists[0].tracks), to: target))
        precondition(playlists.lists[0].tracks == tracks && playlists.lists[1].tracks == [c, b, a])
        precondition(playlists.create("所选新歌单", tracks: selection.tracks(in: playlists.lists[0].tracks)))
        precondition(playlists.lists[2].tracks == [a, b])
        let listening = ListeningLibrary(storageURL: temp.appendingPathComponent("favorites.json"))
        precondition(listening.setFavorite([a, b, a], to: true) && listening.favorites == [a, b])
        precondition(listening.setFavorite([a], to: false) && listening.favorites == [b])
        precondition(playlists.removeTracks(selection.ids.union(["missing"]), from: source))
        let restored = LocalPlaylists(storageURL: url)
        precondition(restored.lists[0].tracks == [c] && restored.lists[1].tracks == [c, b, a])
        let saved = try Data(contentsOf: url)
        precondition(!restored.removeTracks(selection.ids, from: UUID()))
        let afterMissingTarget = try Data(contentsOf: url)
        precondition(saved == afterMissingTarget)
        print("歌单多选、跨筛选保留、追加去重与批量移除：通过")
    }

    @MainActor
    private static func checkLibraryBatchSelection(temp: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let songs = [
            LocalSong(id: String(repeating: "a", count: 64), title: "A Side", artist: "Alpha", album: "First", seconds: 3,
                      format: .mp3, folderComponents: ["One"]),
            LocalSong(id: String(repeating: "b", count: 64), title: "B Side", artist: "Beta", album: "Second", seconds: 4,
                      format: .flac, folderComponents: ["Two"]),
            LocalSong(id: String(repeating: "c", count: 64), title: "C Side", artist: "Alpha", album: "Second", seconds: 5,
                      format: .m4a, folderComponents: ["Two"])
        ]
        let tracks = songs.map(\.track)
        var selection = TrackSelection()
        selection.toggle(tracks[1].id)
        let matches = LocalSong.matching("alpha", in: songs)
        selection.toggleVisible(Set(matches.map { $0.track.id }))
        precondition(selection.tracks(in: tracks) == tracks)
        let folder = LocalSongGroup.ID(kind: .folder, song: songs[1])
        let visible = LocalSong.matching("second beta", in: songs).filter { folder.contains($0) }
        precondition(visible == [songs[1]])
        selection.retain(tracks)
        precondition(selection.tracks(in: tracks) == tracks)
        selection.toggleVisible(Set(visible.map { $0.track.id }))
        precondition(selection.tracks(in: tracks) == [tracks[0], tracks[2]])
        selection.toggleVisible([])
        precondition(selection.tracks(in: tracks) == [tracks[0], tracks[2]])
        selection.retain([tracks[0], tracks[1]])
        precondition(selection.tracks(in: tracks) == [tracks[0]])

        let url = temp.appendingPathComponent("listening.json")
        let library = ListeningLibrary(storageURL: url)
        precondition(library.setFavorite(tracks, to: true))
        for track in tracks.reversed() { library.recordPlayback(track, at: Date(timeIntervalSince1970: 10)) }
        let queue = ListeningLibrary.QueueSnapshot(tracks: [tracks[0], tracks[0], tracks[1]], index: 1, seconds: 1.5)
        precondition(library.storeQueue(queue))
        selection.toggle(tracks[2].id)
        let history = library.recent.map(\.track)
        let chosen = selection.tracks(in: history)
        precondition(chosen == [tracks[0], tracks[2]])
        precondition(PlaylistTrackBrowsing(query: "beta", order: .original).visibleTracks(in: history) == [tracks[1]])
        precondition(selection.tracks(in: history) == chosen)
        let saved = try Data(contentsOf: url)
        precondition(!library.removeRecent(Set<String>()))
        let afterEmptySelection = try Data(contentsOf: url)
        precondition(saved == afterEmptySelection)
        precondition(library.removeRecent(selection.ids.union(["missing"])))
        let restored = ListeningLibrary(storageURL: url)
        precondition(restored.recent.map(\.track) == [tracks[1]] && restored.favorites == tracks && restored.queue == queue)
        selection.retain(restored.recent.map(\.track))
        precondition(selection.ids.isEmpty)
        selection.toggle(tracks[0].id)
        selection.toggle(tracks[2].id)
        precondition(restored.setFavorite(selection.tracks(in: restored.favorites), to: false))
        precondition(restored.favorites == [tracks[1]] && restored.recent.map(\.track) == [tracks[1]] && restored.queue == queue)

        let writable = temp.appendingPathComponent("writable")
        try fm.createDirectory(at: writable, withIntermediateDirectories: false)
        let blocked = ListeningLibrary(storageURL: writable.appendingPathComponent("listening.json"))
        precondition(blocked.setFavorite(tracks, to: true))
        for track in tracks.reversed() { blocked.recordPlayback(track) }
        precondition(blocked.storeQueue(queue))
        let original = try Data(contentsOf: writable.appendingPathComponent("listening.json"))
        let retained = temp.appendingPathComponent("retained", isDirectory: true)
        try fm.moveItem(at: writable, to: retained)
        try Data("not a directory".utf8).write(to: writable)
        precondition(!blocked.removeRecent(Set(tracks.map(\.id))))
        precondition(blocked.problem != nil && blocked.recent.map(\.track) == tracks && blocked.favorites == tracks && blocked.queue == queue)
        let afterFailure = try Data(contentsOf: retained.appendingPathComponent("listening.json"))
        precondition(afterFailure == original)
        print("本地分类与曲库搜索多选保留、可见全选、批量记录移除和收藏隔离：通过")
    }

    private static func checkCatalogPagination() throws {
        let request = try NeteaseCatalog.request(for: "测试", offset: 15)
        precondition(request.url?.query?.contains("offset=15") == true)
        let first = try NeteaseCatalog.parse(Data(#"{"code":200,"result":{"songCount":18,"songs":[{"id":"001","name":"首曲"},{"id":"001","name":"重复"},{"id":"002"}]}}"#.utf8))
        precondition(first.tracks.map(\.sourceId) == ["001"] && first.nextOffset == 3)
        let last = try NeteaseCatalog.parse(Data(#"{"code":200,"result":{"songCount":18,"songs":[{"id":"017","name":"十七"},{"id":"018","name":"十八"}]}}"#.utf8), offset: 16)
        precondition(last.tracks.count == 2 && last.nextOffset == nil)
        let empty = try NeteaseCatalog.parse(Data(#"{"code":200,"result":{"songCount":18,"songs":[]}}"#.utf8), offset: 15)
        precondition(empty.tracks.isEmpty && empty.nextOffset == nil)
        print("网易云搜索按服务端条目数翻页，重复或缺项不影响偏移量：通过")
    }

    private static func checkNeteasePresentation(track: Track) throws {
        let request = NeteasePresentation.request(for: track, resource: .lyrics)
        precondition(request?.url?.query?.contains("id=9007199254740993") == true)
        precondition(NeteasePresentation.request(for: Track.samples[0], resource: .songDetail) == nil)
        let payload = Data(#"{"code":200,"lrc":{"lyric":"[offset:150]\n[ti:测试]\n[00:01.25][00:04.100]重复\n[00:02]第二行\n[00:03.20] "}}"#.utf8)
        guard let lyrics = try NeteasePresentation.parseLyrics(payload), case .timed(let lines) = lyrics else {
            preconditionFailure("应解析带偏移量和多个时间标签的 LRC")
        }
        precondition(lines.map(\.text) == ["重复", "第二行", "重复"])
        precondition(abs(lines[0].seconds - 1.4) < 0.001 && abs(lines[1].seconds - 2.15) < 0.001)
        precondition(lyrics.activeIndex(at: 0) == nil && lyrics.activeIndex(at: 3) == 1 && lyrics.activeIndex(at: 8) == 2)
        precondition(SongLyrics.parse("[ar:测试]\n普通文本") == .plain("普通文本"))
        let noLyrics = try NeteasePresentation.parseLyrics(Data(#"{"code":200,"nolyric":true}"#.utf8))
        precondition(noLyrics == nil)
        let cover = try NeteasePresentation.parseArtworkURL(Data(#"{"code":200,"songs":[{"album":{"picUrl":"http://p1.music.126.net/a.jpg"}}]}"#.utf8))
        precondition(cover?.absoluteString == "https://p1.music.126.net/a.jpg?param=640y640")
        let invalidCover = try NeteasePresentation.parseArtworkURL(Data(#"{"code":200,"songs":[{"album":{"picUrl":"https://p1.music.126.net.example/a.jpg"}}]}"#.utf8))
        precondition(invalidCover == nil)
        print("网易云封面 URL 与 LRC 时间、偏移量、无歌词及安全回退：通过")
    }

    @MainActor
    private static func checkListeningLibrary(tracks: [Track], temp: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let url = temp.appendingPathComponent("listening-library.json")
        let library = ListeningLibrary(storageURL: url)
        precondition(library.problem == nil && library.favorites.isEmpty && library.recent.isEmpty)
        library.toggleFavorite(tracks[0])
        library.recordPlayback(tracks[0], at: Date(timeIntervalSince1970: 1))
        library.recordPlayback(tracks[1], at: Date(timeIntervalSince1970: 2))
        library.recordPlayback(tracks[0], at: Date(timeIntervalSince1970: 3))
        library.toggleFavorite(Track.samples[0])
        library.recordPlayback(Track.samples[0])
        let restored = ListeningLibrary(storageURL: url)
        precondition(restored.favorites == [tracks[0]] && restored.recent.map(\.track) == tracks)
        precondition(restored.queue == nil)
        precondition(restored.favorites[0].sourceData?.musicId == "9007199254740993")
        precondition(restored.recent[0].playedAt == Date(timeIntervalSince1970: 3))
        restored.removeRecent(tracks[0])
        precondition(restored.recent.map(\.track) == [tracks[1]] && restored.isFavorite(tracks[0]))
        restored.clearRecent()
        precondition(ListeningLibrary(storageURL: url).recent.isEmpty)
        let snapshot = ListeningLibrary.QueueSnapshot(tracks: [tracks[1], tracks[0], tracks[0]], index: 2, seconds: 4.5,
                                                       mode: .shuffle, shuffledPositions: [2, 0, 1])
        precondition(restored.storeQueue(snapshot))
        let withQueue = ListeningLibrary(storageURL: url)
        precondition(withQueue.queue == snapshot && withQueue.isFavorite(tracks[0]))
        precondition(withQueue.queue?.tracks[0].sourceData?.musicId == "002")
        precondition(withQueue.setFavorite([tracks[1], tracks[0], tracks[1]], to: true))
        precondition(withQueue.favorites == [tracks[1], tracks[0]] && withQueue.queue == snapshot)
        precondition(withQueue.setFavorite([tracks[0]], to: false))
        precondition(withQueue.favorites == [tracks[1]] && withQueue.recent.isEmpty)
        precondition(withQueue.setFavorite(tracks, to: true) && withQueue.favorites == tracks)
        let batchRestored = ListeningLibrary(storageURL: url)
        precondition(batchRestored.favorites == tracks && batchRestored.queue == snapshot && batchRestored.recent.isEmpty)
        precondition(batchRestored.setFavorite(tracks, to: false) && batchRestored.favorites.isEmpty)
        let radio = Track(source: "radio", sourceId: "fixture", title: "直播", artist: "", seconds: 0, sourceData: nil)
        precondition(!batchRestored.setFavorite([Track.samples[0], radio], to: true))
        precondition(batchRestored.favorites.isEmpty && batchRestored.queue == snapshot)
        precondition(batchRestored.setFavorite([Track.samples[0], tracks[1], radio, tracks[1]], to: true))
        precondition(batchRestored.favorites == [tracks[1]])
        precondition(!withQueue.storeQueue(.init(tracks: tracks, index: 9, seconds: 0)))
        precondition(!withQueue.storeQueue(.init(tracks: tracks, index: 0, seconds: .infinity)))
        precondition(!withQueue.storeQueue(.init(tracks: tracks, index: 0, seconds: 1e20)))
        precondition(ListeningLibrary(storageURL: url).queue == snapshot)
        let empty = ListeningLibrary.QueueSnapshot(tracks: [], index: 0, seconds: 0)
        precondition(restored.storeQueue(empty) && ListeningLibrary(storageURL: url).queue == empty)
        restored.toggleFavorite(tracks[0])
        precondition(ListeningLibrary(storageURL: url).favorites.isEmpty)
        let invalid = Data("broken-data".utf8)
        try invalid.write(to: url)
        let corrupt = ListeningLibrary(storageURL: url)
        corrupt.toggleFavorite(tracks[0])
        precondition(!corrupt.setFavorite(tracks, to: true) && corrupt.favorites.isEmpty)
        precondition(!corrupt.removeRecent(Set(tracks.map(\.id))) && corrupt.recent.isEmpty)
        let unchanged = try Data(contentsOf: url)
        precondition(corrupt.problem != nil && unchanged == invalid)
        print("单曲与批量收藏、最近播放及队列快照持久化，保留重复曲目、进度和来源参数，异常数据不覆盖：通过")
    }

    private static func checkPlaybackAddresses() throws {
        let upgrade = try Web.playbackAddress("HTTP://media.invalid:8443/%E9%9F%B3%2F1.mp3?sig=A%2BB%2Fc")
        precondition(upgrade.upgradedToHTTPS && upgrade.url.absoluteString == "https://media.invalid:8443/%E9%9F%B3%2F1.mp3?sig=A%2BB%2Fc")
        for invalid in ["http:///song", "http://user@fixture.invalid/song", "file:///tmp/a", "//fixture.invalid/song"] {
            do {
                _ = try Web.playbackAddress(invalid)
                preconditionFailure("不应接受无效的播放地址")
            } catch let issue as PlayerIssue { precondition(!issue.message.contains(invalid)) }
        }
        do {
            _ = try Web.scriptRequest(url: "http://fixture.invalid/song", options: [:])
            preconditionFailure("播放地址升级不应放宽脚本请求协议")
        } catch is PlayerIssue { }
        print("播放地址仅升级协议并保留签名参数，脚本请求仍拒绝 HTTP：通过")
    }

    private static func checkSourceCallbackIsolation(bridge: String, info: MusicInfo) async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let runtime = LXRuntime(session: URLSession(configuration: config)); defer { runtime.close() }
        let script = """
        lx.on('request', ({ info }) => new Promise(resolve => {
            const mode = info.musicInfo.id
            if (mode === 'timer') { setTimeout(() => { throw Error('不可回显的错误') }, 1); return }
            lx.request('https://fixture.invalid/bridge-fault/' + mode, {}, mode === 'async'
                ? async (_, response) => { resolve(JSON.parse(response.body).url) }
                : (_, response) => { resolve(mode === 'ok' ? response.body.url : JSON.parse(response.body).url) })
        }))
        lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })
        """
        try await runtime.start(script: script, name: "回调隔离", bootstrap: bridge)
        func song(_ id: String) -> MusicInfo {
            MusicInfo(id: id, songmid: info.songmid, name: info.name, singer: info.singer,
                      source: info.source, interval: info.interval, meta: info.meta)
        }
        func checkFailure(_ mode: String) async throws {
            do {
                _ = try await runtime.resolve(song(mode))
                preconditionFailure("音源回调异常未让所属请求失败")
            } catch let issue as PlayerIssue {
                precondition(issue.message == "音源回调出错，请重试或更换脚本。", "回调异常未直接结束请求或未脱敏")
            }
        }
        let healthy = song("ok")
        async let parallel = runtime.resolve(healthy)
        try await checkFailure("http")
        let address = try await parallel
        precondition(address.url.absoluteString == "https://media.invalid/parallel.m4a")
        try await checkFailure("async")
        try await checkFailure("timer")
        let afterFailure = try await runtime.resolve(healthy)
        precondition(afterFailure.url == address.url)
        print("JavaScriptCore HTTP 错误页、异步拒绝与定时器异常按请求隔离：通过")
    }

    private static func checkOnlineMusicProgress() {
        let attempt = UUID()
        var starting = OnlineMusicPlaybackProgress(attemptID: attempt, now: 0, position: 0)
        precondition(starting.linkRetryDeadline == 18)
        precondition(starting.sample(now: 17.9, position: 0, seeking: false) == nil)
        precondition(!starting.hasConfirmedProgress && starting.lastProgressPosition == nil)
        precondition(starting.sample(now: 18, position: 0, seeking: false) == .startup)
        var waiting = OnlineMusicPlaybackProgress(attemptID: attempt, now: 0, position: 0)
        precondition(waiting.sample(now: 1, position: 100, seeking: false, playing: false) == nil)
        precondition(waiting.sample(now: 2, position: 100, seeking: false, playing: true) == nil)
        precondition(!waiting.hasConfirmedProgress && waiting.lastProgressPosition == nil)
        precondition(waiting.sample(now: 18, position: 200, seeking: false, playing: false) == .startup)
        var oscillating = OnlineMusicPlaybackProgress(attemptID: attempt, now: 0, position: 10)
        precondition(oscillating.sample(now: 1, position: 9, seeking: false) == nil)
        precondition(oscillating.sample(now: 2, position: 10, seeking: false) == nil && !oscillating.hasConfirmedProgress)
        precondition(oscillating.sample(now: 18, position: 10, seeking: false) == .startup)

        // 已恢复到正数位置也不能算起播；只有相对实际基线的推进才确认。
        var playing = OnlineMusicPlaybackProgress(attemptID: attempt, now: 0, position: 120)
        precondition(playing.sample(now: 1, position: 120, seeking: false) == nil && !playing.hasConfirmedProgress)
        precondition(playing.sample(now: 2, position: 120.1, seeking: false) == nil && !playing.hasConfirmedProgress)
        precondition(playing.sample(now: 3, position: 120.25, seeking: false) == nil && playing.hasConfirmedProgress)
        precondition(playing.lastProgressPosition == 120.25)
        precondition(playing.linkRetryDeadline == 28)
        precondition(playing.sample(now: 27.9, position: 120.25, seeking: false) == nil)
        precondition(playing.sample(now: 28, position: 120.25, seeking: false) == .stalled)

        var seeking = OnlineMusicPlaybackProgress(attemptID: attempt, now: 0, position: 0)
        precondition(seeking.sample(now: 1, position: 90, seeking: true) == nil)
        precondition(seeking.linkRetryDeadline == nil)
        precondition(seeking.sample(now: 2, position: 90, seeking: false) == nil)
        precondition(!seeking.hasConfirmedProgress && seeking.lastProgressPosition == nil)
        precondition(seeking.sample(now: 19.9, position: 90, seeking: false) == nil)
        precondition(seeking.sample(now: 20, position: 90, seeking: false) == .startup)
        var stuckSeek = OnlineMusicPlaybackProgress(attemptID: attempt, now: 0, position: 0)
        precondition(stuckSeek.sample(now: 1, position: 90, seeking: true) == nil)
        precondition(stuckSeek.sample(now: 19, position: 91, seeking: true) == .seeking)

        // seek 后只记录已推进的实际位置，反向抖动/无效采样不续期。
        var afterSeek = OnlineMusicPlaybackProgress(attemptID: attempt, now: 0, position: 0)
        precondition(afterSeek.sample(now: 1, position: 1, seeking: false) == nil)
        precondition(afterSeek.sample(now: 2, position: 60, seeking: true) == nil)
        precondition(afterSeek.sample(now: 3, position: 60, seeking: false) == nil)
        precondition(afterSeek.lastProgressPosition == 1)
        precondition(afterSeek.sample(now: 4, position: 60.5, seeking: false) == nil)
        precondition(afterSeek.lastProgressPosition == 60.5)
        precondition(afterSeek.sample(now: 5, position: Double.nan, seeking: false) == nil)
        precondition(afterSeek.sample(now: 6, position: 60.4, seeking: false) == nil)
        precondition(afterSeek.sample(now: 29, position: nil, seeking: false) == .stalled)

        // 暂停后重新建立检测器，不继承旧截止；另一原生项（包括重复条目）必须重新确认。
        var resumed = OnlineMusicPlaybackProgress(attemptID: attempt, now: 100, position: 60.5)
        precondition(resumed.sample(now: 117.9, position: 60.5, seeking: false) == nil && !resumed.hasConfirmedProgress)
        let nextAttempt = UUID()
        var next = OnlineMusicPlaybackProgress(attemptID: nextAttempt, now: 200, position: 0)
        precondition(next.sample(now: 201, position: 0, seeking: false) == nil && !next.hasConfirmedProgress)
        precondition(!PlaybackItemFailureOwnership.accepts(attempt, current: nextAttempt, lastActive: attempt))
        precondition(!PlaybackItemFailureOwnership.accepts(attempt, current: nil, lastActive: nextAttempt))
        precondition(PlaybackItemFailureOwnership.accepts(nextAttempt, current: nextAttempt, lastActive: attempt))
        precondition(PlaybackItemFailureOwnership.accepts(nextAttempt, current: nil, lastActive: nextAttempt))
        print("在线音乐起播/无进展/seek 有界检测、真实时间推进、暂停恢复和迟到失败归属：通过")
    }

    private static func checkExpiredAudioLink() {
        for status in [401, 403, 410] { precondition(ExpiredAudioLink.canRefresh(httpStatus: status)) }
        for status in [200, 404, 407, 408, 429, 500, -1011] { precondition(!ExpiredAudioLink.canRefresh(httpStatus: status)) }
        precondition(ExpiredAudioLink.confirmsNativeFailure(status: -12660, domain: "CoreMediaErrorDomain", comment: "HTTP 403: Forbidden"))
        precondition(ExpiredAudioLink.confirmsNativeFailure(status: -12666, domain: "CoreMediaErrorDomain", comment: "unrecognized http response 410"))
        precondition(!ExpiredAudioLink.confirmsNativeFailure(status: -12937, domain: "CoreMediaErrorDomain", comment: "Authentication Error"))
        precondition(!ExpiredAudioLink.confirmsNativeFailure(status: -1001, domain: NSURLErrorDomain, comment: "HTTP 403: Forbidden"))
        let original = URL(string: "https://offline.fixture.invalid/audio?sig=first#item")!
        precondition(ExpiredAudioLink.matchesRequest(original, URL(string: "https://offline.fixture.invalid/audio?sig=first")))
        precondition(!ExpiredAudioLink.matchesRequest(original, URL(string: "https://offline.fixture.invalid/audio?sig=late")))
        precondition(!ExpiredAudioLink.matchesRequest(original, URL(string: "https://offline.fixture.invalid/chunk?sig=first")))
        print("直链过期条件：显式 HTTP 状态、请求身份和其他失败不重取验证通过")
    }

    private static func checkQQMusicCredentialScope() throws {
        func stub(_ name: String, _ value: String, domain: String, path: String = "/") -> HTTPCookie {
            HTTPCookie(properties: [.domain: domain, .path: path, .name: name, .value: value, .secure: "TRUE"])!
        }
        let endpoint = QQMusicOfficial.profileURLs[0]
        let q = [stub("qm_keyst", "fixture-key", domain: ".qq.com"),
                 stub("qqmusic_uin", "123456", domain: ".qq.com"),
                 stub("login_type", "1", domain: ".qq.com"),
                 stub("unrelated", "must-be-dropped", domain: ".qq.com"),
                 stub("qqmusic_key", "must-be-dropped", domain: "qq.com.fixture.invalid")]
        let candidates = QQMusicCredential.candidates(cookies: q)
        precondition(candidates.count == 1 && candidates[0].uid == "123456" && candidates[0].loginType == 2)
        let header = try candidates[0].header(for: endpoint)
        precondition(header.contains("qm_keyst=fixture-key") && !header.contains("must-be-dropped"))
        precondition(!String(reflecting: candidates[0]).contains("fixture-key"))
        let outside = URL(string: "https://qq.com.fixture.invalid/")!
        precondition((try? candidates[0].header(for: outside)) == nil)
        let conflicting = q + [stub("qm_keyst", "another-fixture", domain: "c.y.qq.com", path: "/rsc/fcgi-bin")]
        precondition(QQMusicCredential.candidates(cookies: conflicting).isEmpty)
        print("QQ 音乐会话：官方地址、白名单、地址间冲突拒绝与凭据脱敏验证通过")
    }

    private static func checkSourceCancellation(bridge: String, info: MusicInfo) async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CancellationFixtureProtocol.self]
        let runtime = LXRuntime(session: URLSession(configuration: config)); defer { runtime.close() }
        let script = """
        lx.on('request', ({ info }) => new Promise(resolve => {
            const mode = info.musicInfo.id
            if (mode === 'healthy') { setTimeout(() => resolve('https://media.invalid/healthy'), 40); return }
            lx.request('https://cancellation.invalid/' + mode, {}, () => resolve('https://media.invalid/late'))
            setTimeout(() => resolve('https://media.invalid/late-timer'), 60000)
        }))
        lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })
        """
        try await runtime.start(script: script, name: "取消隔离", bootstrap: bridge)
        func song(_ id: String) -> MusicInfo {
            MusicInfo(id: id, songmid: info.songmid, name: info.name, singer: info.singer,
                      source: info.source, interval: info.interval, meta: info.meta)
        }
        func wait(_ path: String, cancelled: Bool) async throws {
            for _ in 0..<400 {
                if CancellationFixtureProtocol.contains(path, cancelled: cancelled) { return }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            preconditionFailure("原生挂起请求未按预期启动或取消")
        }
        let pending = Task { try await runtime.resolve(song("cancelled")) }
        try await wait("/cancelled", cancelled: false)
        async let parallel = runtime.resolve(song("healthy"))
        pending.cancel()
        do { _ = try await pending.value; preconditionFailure("已取消解析不应返回 URL") }
        catch is CancellationError { }
        try await wait("/cancelled", cancelled: true)
        let address = try await parallel
        precondition(address.url.absoluteString == "https://media.invalid/healthy")
        // 注入短预算仅用于测试；下载和默认运行时仍是 35 秒。
        let timingOut = Task { try await runtime.resolve(song("timed-out"), timeout: 1) }
        try await wait("/timed-out", cancelled: false)
        do { _ = try await timingOut.value; preconditionFailure("解析未按预算结束") }
        catch let issue as PlayerIssue { precondition(issue.message.contains("解析超时")) }
        try await wait("/timed-out", cancelled: true)
        let afterTimeout = try await runtime.resolve(song("healthy"))
        precondition(afterTimeout.url == address.url)
        let alreadyCancelled = Task { try await runtime.resolve(song("never-started")) }
        alreadyCancelled.cancel()
        do { _ = try await alreadyCancelled.value; preconditionFailure("预先取消的解析不应成功") }
        catch is CancellationError { }
        print("原生 Task 取消与解析超时清理所属 HTTP/定时器，并行取流和后续请求不受影响：通过")
    }

    private static func checkSynchronousSourceInitialization(bridge: URL) async throws {
        let bootstrap = try String(contentsOf: bridge, encoding: .utf8)
        let script = """
        const { EVENT_NAMES, on, send, utils } = globalThis.lx;
        const device = utils.buffer.bufToString(utils.crypto.randomBytes(16), 'hex');
        if (device.length !== 32 || utils.crypto.md5('') !== 'd41d8cd98f00b204e9800998ecf8427e') {
            throw Error('原生工具回调未正确桥接');
        }
        on(EVENT_NAMES.request, () => 'https://fixture.invalid/song');
        send(EVENT_NAMES.inited, { sources: {
            kw: { type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k', 'flac', 'flac24bit'] },
            kg: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] },
            tx: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] },
            wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] }
        } });
        """
        for _ in 0..<24 {
            let runtime = LXRuntime(); defer { runtime.close() }
            try await runtime.start(script: script, name: "同步协议样例", bootstrap: bootstrap)
        }
        for (incomplete, stage) in [
            ("lx.on('request', () => 'https://fixture.invalid/song');", "等待脚本发送 inited 就绪声明"),
            ("lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'] } } });", "等待脚本注册 request 解析回调")
        ] {
            let runtime = LXRuntime(); defer { runtime.close() }
            do {
                try await runtime.start(script: incomplete, name: "未完成初始化样例", bootstrap: bootstrap)
                preconditionFailure("未完成初始化的脚本不应被启用")
            } catch let issue as PlayerIssue {
                precondition(issue.message.contains("阶段：\(stage)") && !issue.message.contains("检查网络"))
            }
        }
        let broken = bootstrap.replacingOccurrences(of: "(function (host, meta) {",
                                                    with: "(function (host, meta) { host = { ...host, finish: {} };")
        precondition(broken != bootstrap)
        let runtime = LXRuntime(); defer { runtime.close() }
        do {
            try await runtime.start(script: script, name: "原生桥失败样例", bootstrap: broken)
            preconditionFailure("不可调用的原生桥接口不应被启用")
        } catch let issue as PlayerIssue {
            precondition(issue.message == "内置音源桥初始化失败。")
        }
        print("原生 block 回调、随机字节与解构同步初始化：连续 24 次通过；无效桥接口立即失败；初始化超时阶段可区分")
    }

    @MainActor
    private static func checkSourceActivation(bridge: URL, temp: URL, track: Track) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let saved = temp.appendingPathComponent("active-source.json")
        let library = SourceLibrary(storageURL: saved, bridgeURL: bridge)
        let source = temp.appendingPathComponent("异步音源.js")
        let declaration = "lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })"
        let resolver = "lx.on('request', () => 'https://fixture.invalid/song')"
        try Data("\(declaration); setTimeout(() => \(resolver), 20)".utf8).write(to: source)
        await library.importFile(source)
        guard case .imported? = library.feedback, library.name == "异步音源", library.savedSources.count == 1 else {
            preconditionFailure("异步注册的音源未启用")
        }
        let original = try Data(contentsOf: saved)
        let bad = temp.appendingPathComponent("失败的音源.js")
        try Data("setTimeout(() => { \(declaration); \(resolver); throw Error('private-token') }, 1)".utf8).write(to: bad)
        await library.importFile(bad)
        guard case .failure(let message)? = library.feedback, message.contains("初始化回调"), !message.contains("private-token"),
              library.name == "异步音源" else { preconditionFailure("初始化异常没有被识别，或覆盖了原音源") }
        let unchanged = try Data(contentsOf: saved)
        precondition(unchanged == original)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config)
        let legacy = try JSONEncoder().encode(SourceScript.read(from: source))
        try legacy.write(to: saved, options: .atomic)
        let online = SourceLibrary(storageURL: saved, bridgeURL: bridge, downloadSession: session)
        await online.restore()
        precondition(online.name == "异步音源" && online.savedSources.count == 1)
        let legacyAfterRead = try Data(contentsOf: saved)
        precondition(legacyAfterRead == legacy)
        print("音源文件导入 → 异步初始化 → 失败不覆盖 → 恢复旧格式音源：通过")

        await online.importLink(" \nhttps://fixture.invalid/download?version=1\t")
        guard case .imported? = online.feedback, online.name == "链接音源", online.savedSources.count == 2, !online.busy else {
            preconditionFailure("无 .js 后缀的脚本直链未启用")
        }
        let downloaded = try Data(contentsOf: saved)
        precondition(downloaded != legacy)
        for (address, expected) in [
            ("http://fixture.invalid/download", "有效的 HTTPS"),
            ("https://user@fixture.invalid/download", "有效的 HTTPS"),
            ("https://fixture.invalid/page.js", "直接下载地址"),
            ("https://fixture.invalid/html-no-mime", "直接下载地址"),
            ("https://fixture.invalid/missing.js", "HTTP 404"),
            ("https://fixture.invalid/invalid-encoding", "UTF-8"),
            ("https://fixture.invalid/oversize", "2 MB"),
            ("https://fixture.invalid/incompatible", "脚本加载时出错"),
            ("https://fixture.invalid/network-error", "检查链接和网络")
        ] {
            await online.importLink(address)
            guard case .failure(let message)? = online.feedback, message.contains(expected), !message.contains("private-token"),
                  online.name == "链接音源", !online.busy else { preconditionFailure("链接导入错误未正确处理：\(expected)") }
            let savedAfterFailure = try Data(contentsOf: saved)
            precondition(savedAfterFailure == downloaded)
        }
        let active = try await online.playbackAddress(for: track)
        precondition(active.url.absoluteString == "https://media.invalid/a%2Fb.mp3?sig=a%2Bb%2Fc&v=1" && active.upgradedToHTTPS)
        let onlineID = online.activeID!
        await online.importLink("https://fixture.invalid/download?version=1")
        precondition(online.activeID == onlineID && online.savedSources.count == 2)
        let offline = SourceLibrary(storageURL: saved, bridgeURL: bridge, downloadSession: session)
        session.invalidateAndCancel()
        let restored = try await offline.playbackAddress(for: track)
        precondition(offline.activeID == onlineID && restored.url == active.url && restored.upgradedToHTTPS)
        let firstID = offline.savedSources.first { $0.name == "异步音源" }!.id
        await offline.select(firstID)
        let switched = try await offline.playbackAddress(for: track)
        precondition(offline.activeID == firstID && switched.url.absoluteString == "https://fixture.invalid/song")
        let relaunched = SourceLibrary(storageURL: saved, bridgeURL: bridge, downloadSession: session)
        await relaunched.restore()
        precondition(relaunched.activeID == firstID && relaunched.savedSources.count == 2)
        relaunched.remove(onlineID)
        precondition(relaunched.activeID == firstID && relaunched.savedSources.count == 1)
        relaunched.remove(firstID)
        let empty = SourceLibrary(storageURL: saved, bridgeURL: bridge)
        await empty.restore()
        precondition(empty.activeID == nil && empty.savedSources.isEmpty)
        let invalidStore = Data("invalid-source-list".utf8)
        try invalidStore.write(to: saved, options: .atomic)
        let damaged = SourceLibrary(storageURL: saved, bridgeURL: bridge)
        await damaged.restore()
        await damaged.importFile(source)
        let dataAfterImport = try Data(contentsOf: saved)
        precondition(damaged.unreadableStore && dataAfterImport == invalidStore)
        damaged.resetUnreadableStore()
        let afterReset = SourceLibrary(storageURL: saved, bridgeURL: bridge)
        await afterReset.restore()
        precondition(!afterReset.unreadableStore && afterReset.savedSources.isEmpty)
        print("多音源保存与去重 → 离线恢复和切换 → 移除 → HTTPS 播放地址：通过")
    }

    @MainActor
    private static func checkSourceLeaseOwnership(bridge: URL, temp: URL, track: Track) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let firstID = UUID(), lazyID = UUID(), thirdID = UUID()
        func script(_ name: String, _ body: String) -> SourceScript { SourceScript(name: name, script: body) }
        let first = script("首选", "lx.on('request', () => 'https://media.invalid/first'); lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })")
        let lazy = script("延迟源", "const marker = lx.utils.buffer.bufToString(lx.utils.crypto.randomBytes(8), 'hex'); lx.on('request', () => new Promise(resolve => setTimeout(() => resolve('https://media.invalid/' + marker), 300))); lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })")
        let third = script("手选源", "lx.on('request', () => 'https://media.invalid/third'); lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })")
        let storage = temp.appendingPathComponent("sources.json")
        let document: [String: Any] = [
            "version": 1,
            "entries": [
                ["id": firstID.uuidString, "source": try JSONSerialization.jsonObject(with: JSONEncoder().encode(first))],
                ["id": lazyID.uuidString, "source": try JSONSerialization.jsonObject(with: JSONEncoder().encode(lazy))],
                ["id": thirdID.uuidString, "source": try JSONSerialization.jsonObject(with: JSONEncoder().encode(third))]
            ],
            "activeID": firstID.uuidString
        ]
        try JSONSerialization.data(withJSONObject: document).write(to: storage)
        let sources = SourceLibrary(storageURL: storage, bridgeURL: bridge)
        await sources.restore()
        let initialRevision = sources.defaultRevision
        let leaseA = sources.reserveLease(for: lazyID)!, leaseB = sources.reserveLease(for: lazyID)!
        let routeTask = Task { try await sources.playbackRoute(for: track, sourceID: lazyID, resolveTimeout: 4) }
        let parallelTask = Task { try await sources.downloadAddress(for: track, quality: .high, lease: leaseA) }
        try await Task.sleep(nanoseconds: 25_000_000)
        await sources.select(thirdID)
        let manuallySelectedRevision = sources.defaultRevision
        precondition(manuallySelectedRevision > initialRevision && sources.activeID == thirdID)
        let frozenRoute = try await routeTask.value
        let parallelAddress = try await parallelTask.value
        precondition(frozenRoute.defaultRevision == initialRevision,
                     "取流完成时不得把旧音源地址贴上手选源的新 revision")
        precondition(frozenRoute.address.url == parallelAddress.url,
                     "同一脚本 ID 的并发 lease 应复用单个懒加载 Runtime")
        precondition(!sources.promoteDefault(sourceID: lazyID, fingerprint: frozenRoute.fingerprint,
                                             expectedRevision: frozenRoute.defaultRevision),
                     "手选音源之后的旧起播结果不能覆盖默认选择")
        let confirmedRoute = try await sources.playbackRoute(for: track, sourceID: lazyID, resolveTimeout: 4)
        let beforePromotion = sources.defaultRevision
        precondition(sources.promoteDefault(sourceID: lazyID, fingerprint: confirmedRoute.fingerprint,
                                            expectedRevision: confirmedRoute.defaultRevision))
        precondition(sources.activeID == lazyID && sources.defaultRevision > beforePromotion,
                     "当前 revision 且脚本指纹匹配时应原子保存默认音源")
        precondition(!sources.promoteDefault(sourceID: lazyID, fingerprint: confirmedRoute.fingerprint,
                                             expectedRevision: confirmedRoute.defaultRevision),
                     "默认音源提交后必须递增 revision，拒绝同一旧起播结果再次提交")

        let survivorLease = sources.reserveLease(for: lazyID)!
        let cancelledLease = sources.reserveLease(for: lazyID)!
        let cancelled = Task {
            defer { sources.release(cancelledLease) }
            return try await sources.downloadAddress(for: track, quality: .high, lease: cancelledLease)
        }
        let survivor = Task {
            defer { sources.release(survivorLease) }
            return try await sources.downloadAddress(for: track, quality: .high, lease: survivorLease)
        }
        try await Task.sleep(nanoseconds: 25_000_000)
        sources.remove(lazyID)
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("已取消 owner 不应返回播放地址") }
        catch is CancellationError { }
        let survivingAddress = try await survivor.value
        precondition(survivingAddress.url == frozenRoute.address.url,
                     "移除脚本及取消另一个 owner 不得关闭仍被 lease 保活的 Runtime")
        sources.release(leaseA); sources.release(leaseB)
        print("SourceLibrary leases: lazy Runtime sharing, frozen revision, manual selection priority, removal and owner cancellation passed")
    }

    private static func checkSourceFile(_ fixture: URL, temp: URL) throws -> SourceScript {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let url = temp.appendingPathComponent("音源测试.JS")
        try fm.copyItem(at: fixture, to: url)
        let script = try SourceScript.read(from: url)
        precondition(script.name == "协议测试（仅用于测试，不是音乐服务）" && !script.script.isEmpty)
        func reject(_ name: String, _ data: Data) throws {
            let url = temp.appendingPathComponent(name)
            try data.write(to: url)
            do {
                _ = try SourceScript.read(from: url)
                preconditionFailure("不应接受 \(name)")
            } catch is PlayerIssue { }
        }
        try reject("误标.js.txt", Data(script.script.utf8))
        try reject("空白.js", Data(" \n".utf8))
        try reject("非 UTF-8.js", Data([0xff]))
        try reject("超限.js", Data(repeating: 0x41, count: 2 * 1024 * 1024 + 1))
        print("音源文件协调读取、扩展名、编码和大小校验：通过")
        return script
    }
}

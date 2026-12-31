import Combine
import Foundation

// 独立非 UI smoke；由 macOS 测试入口调用，不向 ProtocolSmoke 或 UI 测试添加脚手架。
enum WebDAVCompanionSmoke {
    @MainActor static func main() async throws { try await run() }
    @MainActor static func run() async throws {
        try checkSharedFixtures()
        checkThreeWayMerge()
        try checkDocumentsAndPlans()
        try checkLimits()
        try await checkConditionalTransport()
        try await checkControlledStorage()
        print("WebDAV 扩展：共享指纹、三路合并、分区开关、未知保留、条件写、限制和受控恢复通过")
    }

    private static func entry(_ key: String, _ fingerprint: String) -> WebDAVCompanion.Entry {
        .init(key: key, fingerprint: fingerprint, value: ["id": key])
    }
    private static func checkSharedFixtures() throws {
        // 与 Android CompanionSyncMapperTest 及桌面样例逐字一致。
        precondition(WebDAVCompanion.stableHash("old") == "bd2b9bd6bb729f7a3")
        precondition(WebDAVCompanion.lxIdentity(name: "测试音源 v1", version: "1", url: "https://example.com/a.js", script: "old") == "name:3db6effec047e2a24")
        let radio = WebDAVCompanion.parse([["id": "qtfm:42", "name": "测试台", "country": "cn", "url": "https://ignored.invalid/live"]],
                                          section: .domesticRadio, supportsRadio: { $0 == "qtfm:42" })
        precondition(radio.entries.count == 1 && radio.entries[0].fingerprint == "cfdf021046537ef4e")
        precondition(radio.entries[0].value["url"] == nil)
        let playlist = WebDAVCompanion.parse([["sourceId": "wy", "playlistId": "9007199254740993", "name": "公开歌单",
                                               "subtitle": "创建者", "songCount": 3, "bookmarkedAt": 100, "cookie": "not-a-credential"]], section: .onlinePlaylists)
        precondition(playlist.entries[0].key == "wy:9007199254740993" && playlist.entries[0].value["cookie"] == nil)
        let special = "乐🎵\u{0}é\n\"\\"
        precondition(WebDAVCompanion.stableHash(special) == "ae1f3d61c9b59b3d8")
        let a = WebDAVCompanion.parse([["name": "测试音源 v1", "version": "1", "script": "old", "addedAt": 0]], section: .lxSources).entries[0]
        let b = WebDAVCompanion.parse([["name": "测试音源", "script": "old", "addedAt": 200]], section: .lxSources).entries[0]
        precondition(a.key == b.key && a.fingerprint == b.fingerprint)
        precondition(WebDAVCompanion.lxIdentity(name: "自定义音源", version: nil, url: "https://example.com/a.js", script: "old").hasPrefix("url:"))
        precondition(WebDAVCompanion.lxIdentity(name: "", version: nil, url: nil, script: "old") == "hash:bd2b9bd6bb729f7a3")
        precondition(WebDAVCompanion.lxIdentity(name: " ＡＢＣ  v1 ", version: "V1", url: nil, script: "old")
                     == WebDAVCompanion.lxIdentity(name: "abc", version: nil, url: nil, script: "new"))
    }

    private static func checkThreeWayMerge() {
        let old = entry("a", "old"), changed = entry("a", "new"), other = entry("b", "b")
        let first = WebDAVCompanion.merge(local: [old], remote: [other], base: nil)
        precondition(first.entries.map(\.key) == ["a", "b"] && first.conflicts == 0)
        let base = WebDAVCompanion.fingerprints(first.entries)
        precondition(WebDAVCompanion.merge(local: [], remote: first.entries, base: base).entries.isEmpty)
        precondition(WebDAVCompanion.merge(local: first.entries, remote: [], base: base).entries.isEmpty)
        for (local, remote) in [([changed], [WebDAVCompanion.Entry]()), ([], [changed])] {
            let result = WebDAVCompanion.merge(local: local, remote: remote, base: ["a": "old"])
            precondition(result.entries[0].fingerprint == "new" && result.conflicts == 1)
        }
        precondition(WebDAVCompanion.merge(local: [], remote: [], base: ["a": "old"]).entries.isEmpty)
        let both = WebDAVCompanion.merge(local: [changed], remote: [entry("a", "remote")], base: ["a": "old"])
        precondition(both.entries[0].fingerprint == "new" && both.conflicts == 1)
        let unilateral = WebDAVCompanion.merge(local: [old], remote: [changed], base: ["a": "old"])
        precondition(unilateral.entries[0].fingerprint == "new" && unilateral.conflicts == 0)
        precondition(WebDAVCompanion.merge(local: [changed], remote: [changed], base: ["a": "old"]).conflicts == 0)
    }

    private static func checkDocumentsAndPlans() throws {
        let raw = Data(#"{"version":1,"futureRoot":{"keep":9007199254740993},"sections":{"futureSection":{"items":[{"value":"保留🎵"}]},"onlinePlaylists":{"items":[{"sourceId":"future","playlistId":"7","name":"未知"}]},"lxSources":{"items":[{"name":"云端音源","script":"remote"}]},"domesticRadio":{"futureMetadata":true,"items":[{"id":"future:42","name":"未来台"}]}}}"#.utf8)
        let document = try WebDAVCompanion.Document(data: raw)
        let local = WebDAVCompanion.parse([["id": "qtfm:42", "name": "测试台", "country": "CN"]], section: .domesticRadio).entries
        let plan = try WebDAVCompanion.plan(document: document, local: [.domesticRadio: local], bases: [:], backupOnly: false)
        precondition(plan.needsUpload && plan.targets.count == 1 && plan.summary.skipped == 1)
        let encoded = try plan.document.encode()
        let root = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        let original = try JSONSerialization.jsonObject(with: raw) as! [String: Any]
        precondition(NSDictionary(dictionary: root["futureRoot"] as! [String: Any]).isEqual(to: original["futureRoot"] as! [String: Any]))
        let sections = root["sections"] as! [String: Any], previous = original["sections"] as! [String: Any]
        for key in ["futureSection", "onlinePlaylists", "lxSources"] {
            precondition(NSDictionary(dictionary: sections[key] as! [String: Any]).isEqual(to: previous[key] as! [String: Any]))
        }
        precondition((sections["domesticRadio"] as! [String: Any])["futureMetadata"] as? Bool == true)
        let restored = try WebDAVCompanion.Document(data: encoded)
        let rows = try restored.items(.domesticRadio)!
        precondition(rows.count == 2 && rows[1]["id"] as? String == "future:42")

        let missing = try WebDAVCompanion.plan(document: .init(), local: [.domesticRadio: local],
                                               bases: ["domesticRadio": WebDAVCompanion.fingerprints(local)], backupOnly: false)
        precondition(missing.targets[.domesticRadio]?.count == 1)
        let empty = WebDAVCompanion.Document().replacing([.domesticRadio: []])
        let deleted = try WebDAVCompanion.plan(document: empty, local: [.domesticRadio: local],
                                               bases: ["domesticRadio": WebDAVCompanion.fingerprints(local)], backupOnly: false)
        precondition(deleted.targets[.domesticRadio]?.isEmpty == true)
        let unionBackup = try WebDAVCompanion.plan(document: empty, local: [.domesticRadio: local],
                                                   bases: ["domesticRadio": WebDAVCompanion.fingerprints(local)], backupOnly: true)
        precondition(unionBackup.targets.isEmpty && unionBackup.needsUpload)
        let disabled = try WebDAVCompanion.plan(document: document, local: [:], bases: [:], backupOnly: false)
        precondition(!disabled.needsUpload && disabled.targets.isEmpty)
        let noCompanion = try WebDAVCompanion.restorePlan(document: nil, local: [.domesticRadio: local], replacing: true)
        precondition(noCompanion.targets.isEmpty)
        let missingRestore = try WebDAVCompanion.restorePlan(document: .init(), local: [.domesticRadio: local], replacing: true)
        precondition(missingRestore.targets.isEmpty)
        let emptyRestore = try WebDAVCompanion.restorePlan(document: empty, local: [.domesticRadio: local], replacing: true)
        precondition(emptyRestore.targets[.domesticRadio]?.isEmpty == true)
        precondition(WebDAVRestorePreview(backup: nil, companion: emptyRestore.summary).canReplace)
        precondition(!WebDAVRestorePreview(backup: nil, companion: plan.summary).canReplace)
        let noSongs = WebDAVBackup.Preview(date: nil, playlists: 0, songs: 0, favorites: 0, stations: 0, skipped: 0)
        precondition(!WebDAVRestorePreview(backup: noSongs, companion: emptyRestore.summary).canReplace)
        let oldSource = WebDAVCompanion.parse([["name": "损坏前音源", "script": "old"]], section: .lxSources).entries
        let oldBase = WebDAVCompanion.fingerprints(oldSource)
        let damaged = WebDAVCompanion.Document().replacing([.lxSources: [["name": "损坏前音源", "script": ""]]])
        let safe = try WebDAVCompanion.plan(document: damaged, local: [.lxSources: oldSource], bases: ["lxSources": oldBase], backupOnly: false)
        precondition(safe.targets[.lxSources]?.count == 1 && safe.bases["lxSources"] == oldBase && safe.summary.skipped == 1)
        precondition(WebDAVCompanion.cleanUpdateURL("https://example.com/source.js?token=private") == nil)
        precondition(WebDAVCompanion.cleanUpdateURL("https://user:pass@example.com/source.js") == nil)
        precondition(WebDAVCompanion.cleanUpdateURL("http://example.com/source.js") == nil)
        let append = try WebDAVCompanion.restorePlan(document: empty, local: [.domesticRadio: local], replacing: false)
        precondition(append.targets[.domesticRadio]?.count == 1 && append.summary.domesticRadio == 1)
        let clippedPlaylist = WebDAVCompanion.parse([["sourceId": "wy", "playlistId": "7", "name": String(repeating: "歌", count: 161)]], section: .onlinePlaylists)
        precondition((clippedPlaylist.entries.first?.value["name"] as? String)?.utf16.count == 160)
        let overlongPlaylist = WebDAVCompanion.parse([["sourceId": "wy", "playlistId": String(repeating: "7", count: 257), "name": "超限"]], section: .onlinePlaylists)
        precondition(overlongPlaylist.entries.isEmpty && overlongPlaylist.passthrough.count == 1)
        for invalid in [#"{"version":2,"sections":{}}"#, #"{"version":true}"#, #"{"version":1,"sections":[]}"#] {
            precondition((try? WebDAVCompanion.Document(data: Data(invalid.utf8))) == nil)
        }
        let malformed = try WebDAVCompanion.Document(data: Data(#"{"version":1,"sections":{"domesticRadio":{"items":[null]}}}"#.utf8))
        do { _ = try malformed.items(.domesticRadio); preconditionFailure("非对象条目不得当空列表") } catch is PlayerIssue { }
    }

    private static func checkLimits() throws {
        let atLimit = String(repeating: "x", count: WebDAVCompanion.scriptLimit)
        precondition(WebDAVCompanion.parse([["name": "边界", "script": atLimit]], section: .lxSources).entries.count == 1)
        precondition(WebDAVCompanion.parse([["name": "超限", "script": atLimit + "x"]], section: .lxSources).passthrough.count == 1)
        let large = WebDAVCompanion.Document().replacing([.lxSources: [["name": "总量超限", "script": String(repeating: "x", count: WebDAVCompanion.byteLimit)]]])
        precondition((try? large.encode()) == nil)
        precondition((try? WebDAVCompanion.Document(data: Data(repeating: 0x20, count: WebDAVCompanion.byteLimit + 1))) == nil)
        for section in WebDAVCompanion.Section.allCases {
            do {
                try WebDAVCompanion.validateCount((0...section.limit).map { entry(String($0), "fingerprint") }, section: section)
                preconditionFailure("合并结果超限应拒绝上传及恢复")
            } catch is PlayerIssue { }
        }
    }

    private static func checkConditionalTransport() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [WebDAVCompanionFixtureProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        func client(_ mode: String) throws -> WebDAVClient {
            let config = try WebDAVConfiguration(address: "https://webdav.invalid/\(mode)/", username: "fixture", password: "pass", autoSync: false)
            return WebDAVClient(config, session: session)
        }
        let existing = try client("existing")
        let existingTarget = try await existing.prepareForWriting()
        let remote = try await existing.read(resource: .companion, from: existingTarget)
        precondition(remote?.etag == "\"fixture\"")
        try await existing.write(Data("{}".utf8), replacing: remote, resource: .companion, to: existingTarget)
        let missing = try client("missing")
        let missingTarget = try await missing.prepareForWriting()
        let absent = try await missing.read(resource: .companion, from: missingTarget); precondition(absent == nil)
        try await missing.write(Data("{}".utf8), replacing: nil, resource: .companion, to: missingTarget)
        for mode in ["weak", "race", "redirect", "oversize"] {
            let guarded = try client(mode)
            let target = try await guarded.prepareForWriting()
            do {
                let file = try await guarded.read(resource: .companion, from: target)
                try await guarded.write(Data("{}".utf8), replacing: file, resource: .companion, to: target)
                preconditionFailure("弱 ETag、412、重定向或超限不得当成功")
            } catch is PlayerIssue { }
        }
    }

    @MainActor private static func checkControlledStorage() async throws {
        let fm = FileManager.default
        let directory = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("temp/webdav-companion-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let radioURL = directory.appendingPathComponent("radio.json"), onlineURL = directory.appendingPathComponent("online.json")
        let radio = RadioFavorites(storageURL: radioURL), online = OnlinePlaylistFavorites(storageURL: onlineURL)
        let legacy = RadioStation(id: UUID(), name: "旧收藏", country: "CN", language: "", codec: "", bitrate: 0)
        if let write = try radio.prepareBackupWrite([legacy]) { try WebDAVLocalWrite.apply([write]) }
        let record = WebDAVCompanion.parse([["id": "qtfm:42", "name": "测试台", "country": "CN"]], section: .domesticRadio).entries[0]
        if let write = try radio.prepareCompanionWrite([WebDAVCompanion.station(record)!]) { try WebDAVLocalWrite.apply([write]) }
        let keptLegacy = try radio.backupStations(); precondition(keptLegacy == [legacy])
        let playlist = WebDAVCompanion.parse([["sourceId": "wy", "playlistId": "0007", "name": "公开", "bookmarkedAt": 100]], section: .onlinePlaylists).entries[0]
        let favorite = WebDAVCompanion.onlinePlaylist(playlist)!
        let write = try online.prepareCompanionWrite([favorite])!
        let configuration = try WebDAVConfiguration(address: "https://webdav.invalid/server/", username: "fixture", password: "pass", autoSync: false)
        let bases = WebDAVCompanionBaselines(storageURL: directory.appendingPathComponent("bases.json"))
        let target = WebDAVClient.Target(folder: URL(string: "https://webdav.invalid/server/AnhePlayer/")!, mode: .verified)
        let next = ["onlinePlaylists": WebDAVCompanion.fingerprints([playlist])]
        let baseline = try bases.prepareWrite(next, for: target, username: configuration.username)
        let failure = try WebDAVLocalWrite(url: directory.appendingPathComponent("missing/file"), data: Data()) { preconditionFailure("失败不能发布") }
        do { try WebDAVLocalWrite.apply([write, baseline, failure]); preconditionFailure("写入失败应回滚本机和基线") } catch is PlayerIssue { }
        let stillEmpty = try bases.sections(for: target, username: configuration.username)
        precondition(online.items.isEmpty && stillEmpty.isEmpty && !fm.fileExists(atPath: onlineURL.path))
        try WebDAVLocalWrite.apply([write, baseline])
        let persisted = try bases.sections(for: target, username: configuration.username)
        precondition(online.items == [favorite] && persisted == next)
        let reopened = OnlinePlaylistFavorites(storageURL: onlineURL)
        precondition(reopened.items[0].sourceID == "0007" && reopened.items[0].bookmarkedAt == 100)
        let otherTarget = WebDAVClient.Target(folder: URL(string: "https://webdav.invalid/other/AnhePlayer/")!, mode: .verified)
        let otherBase = try bases.sections(for: otherTarget, username: configuration.username); precondition(otherBase.isEmpty)
        let metadata = try String(contentsOf: directory.appendingPathComponent("bases.json"), encoding: .utf8)
        precondition(!metadata.contains("https:") && !metadata.contains("fixture") && !metadata.contains("pass"))
        let corrupt = Data("broken".utf8); try corrupt.write(to: onlineURL)
        let damaged = OnlinePlaylistFavorites(storageURL: onlineURL)
        do { _ = try damaged.companionFavorites(); preconditionFailure("读取损坏不能变成空快照") } catch { }
        do { _ = try damaged.prepareCompanionWrite([]); preconditionFailure("读取损坏不能覆写") } catch { }
        let unchanged = try Data(contentsOf: onlineURL); precondition(unchanged == corrupt)
        let suite = "WebDAVCompanionSmoke-\(UUID().uuidString)", preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        precondition(!WebDAVContentOptions.load(preferences).lxSources)
        var selection = WebDAVContentOptions(); selection.domesticRadio = false; selection.lxSources = true
        try selection.save(preferences); precondition(WebDAVContentOptions.load(preferences) == selection)
    }
}

#if WEBDAV_COMPANION_SMOKE
@main
private enum WebDAVCompanionSmokeMain {
    @MainActor static func main() async throws { try await WebDAVCompanionSmoke.run() }
}
#endif

private final class WebDAVCompanionFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { }
    private static func path(of url: URL) -> String {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
    }
    override func startLoading() {
        let url = request.url!, mode = url.pathComponents[1], method = request.httpMethod!
        let path = Self.path(of: url)
        var status = 200, headers: [String: String] = ["ETag": "\"fixture\""], data = Data(#"{"version":1,"sections":{}}"#.utf8)
        if method == "PROPFIND" {
            status = mode == "missing" && path.hasSuffix("/AnhePlayer/") ? 404 : 207
            data = Data()
        } else if method == "GET" {
            precondition(url.lastPathComponent == "AnhePlayerSyncData.json")
            if mode == "missing" { status = 404 }
            if mode == "weak" { headers["ETag"] = "W/\"fixture\"" }
            if mode == "redirect" { status = 302; headers["Location"] = "https://ignored.invalid/" }
            if mode == "oversize" { headers["Content-Length"] = String(WebDAVCompanion.byteLimit + 1); data = Data() }
        } else if method == "PUT" {
            precondition(url.lastPathComponent == "AnhePlayerSyncData.json")
            precondition(mode != "weak", "弱 ETag 不能发送 PUT")
            if mode == "missing" {
                precondition(request.value(forHTTPHeaderField: "If-None-Match") == "*" && request.value(forHTTPHeaderField: "If-Match") == nil)
            } else {
                precondition(request.value(forHTTPHeaderField: "If-Match") == "\"fixture\"" && request.value(forHTTPHeaderField: "If-None-Match") == nil)
            }
            status = mode == "race" ? 412 : 204; data = Data()
        } else if method == "MKCOL" {
            precondition(mode == "missing" && path.hasSuffix("/AnhePlayer/"))
            status = 201; data = Data()
        } else { preconditionFailure("未预期的 WebDAV 方法") }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

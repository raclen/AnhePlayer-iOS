import AVFoundation
import Foundation

private final class MP3ArtworkFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.scheme == "https", request.value(forHTTPHeaderField: "Cookie") == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil else { preconditionFailure("封面请求必须隔离且使用 HTTPS") }
        var headers = ["Content-Type": "application/json"]
        let data: Data
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        switch (components?.host, components?.percentEncodedPath) {
        case ("mp3.fixture.invalid", "/tagged.mp3"), ("mp3.fixture.invalid", "/embedded-cover.mp3"):
            data = try! Data(contentsOf: URL(fileURLWithPath: "Tests/fixtures/local" ).appendingPathComponent(url.lastPathComponent))
            headers["Content-Length"] = "\(data.count)"
        case ("music.163.com", "/api/song/lyric"):
            data = Data(#"{"code":200,"nolyric":true}"#.utf8)
        case ("music.163.com", "/api/song/detail/"):
            if url.query?.contains("202") == true { headers["Cache-Control"] = "no-store" }
            data = Data(#"{"code":200,"songs":[{"album":{"picUrl":"https://p1.music.126.net/fixture.png"}}]}"#.utf8)
        case ("p1.music.126.net", "/fixture.png"):
            data = try! Data(contentsOf: URL(fileURLWithPath: "AnhePlayer/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))
            headers["Content-Type"] = "image/png"
        case ("artistpicserver.kuwo.cn", "/pic.web"):
            let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            precondition(query == ["type": "rid_pic", "pictype": "url", "content": "list", "size": "500", "rid": "00123"])
            data = Data("http://img1.kwcdn.kuwo.cn/star/albumcover/500/fixture.jpg".utf8)
            headers["Content-Type"] = "text/plain"
        case ("img1.kuwo.cn", "/star/albumcover/500/fixture.jpg"):
            data = try! Data(contentsOf: URL(fileURLWithPath: "AnhePlayer/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))
            headers["Content-Type"] = "image/png"
        default: preconditionFailure("不能跨平台匹配或请求未知地址")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

enum MP3ArtworkSmoke {
    @MainActor static func run() async throws {
        let fm = FileManager.default
        let workspace = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let temp = workspace.appendingPathComponent("temp/mp3-artwork-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let tagged = workspace.appendingPathComponent("Tests/fixtures/local/tagged.mp3")
        let existing = workspace.appendingPathComponent("Tests/fixtures/local/embedded-cover.mp3")
        let image = try Data(contentsOf: workspace.appendingPathComponent("AnhePlayer/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))
        let cover = SongArtworkImage.jpegThumbnail(image)!
        print("MP3 writer 保留与拒绝边界")
        try checkWriter(tagged: tagged, existing: existing, cover: cover, temp: temp, workspace: workspace)
        print("MP3 下载与原子资料发布")
        try await checkDownloads(tagged: tagged, existing: existing, cover: cover, temp: temp)
        try checkKuwo()
        print("MP3 封面：v2.3/v2.4/裸流、原标签与音频保持、APIC 回读、原子大小记录、补齐幂等、失败回退及原 RID 校验通过")
    }

    private static func checkWriter(tagged: URL, existing: URL, cover: Data, temp: URL, workspace: URL) throws {
        let fm = FileManager.default, original = try Data(contentsOf: tagged)
        let oldTag = try MP3ArtworkWriter.readTag(at: tagged)
        let tail = Data(original.dropFirst(oldTag.offset))
        func frame(_ id: String, _ bytes: Data, version: UInt8) -> Data {
            Data(id.utf8) + MP3ArtworkWriter.encodeSize(bytes.count, syncSafe: version == 4) + Data([0, 0]) + bytes
        }
        for version in [UInt8(3), UInt8(4)] {
            print("MP3 ID3 v2.\(version)")
            let tags = frame("TIT2", Data([3]) + Data("中文标题".utf8), version: version)
                + frame("TXXX", Data([3, 0]) + Data("未知资料保留".utf8), version: version) + Data(repeating: 0, count: 19)
            let input = temp.appendingPathComponent("v\(version).mp3"), output = temp.appendingPathComponent("v\(version)-written.mp3")
            try (Data("ID3".utf8) + Data([version, 0, 0]) + MP3ArtworkWriter.encodeSize(tags.count, syncSafe: true) + tags + tail).write(to: input)
            let size = try MP3ArtworkWriter.prepare(at: input, jpeg: cover, to: output)
            let result = try Data(contentsOf: output), read = try MP3ArtworkWriter.readTag(at: output)
            precondition(read.artwork == cover && read.version == version && result.count == size)
            precondition(read.body.suffix(tags.count) == tags && Data(result.dropFirst(read.offset)) == tail)
            let before = try Data(contentsOf: input)
            precondition(before.suffix(tail.count) == tail, "输入文件绝不能被改写")
        }
        let raw = temp.appendingPathComponent("raw.mp3"), written = temp.appendingPathComponent("raw-written.mp3")
        print("MP3 裸流与已有封面")
        try tail.write(to: raw)
        _ = try MP3ArtworkWriter.prepare(at: raw, jpeg: cover, to: written)
        let rawRead = try MP3ArtworkWriter.readTag(at: written), rawBytes = try Data(contentsOf: written)
        precondition(rawRead.artwork == cover && Data(rawBytes.dropFirst(rawRead.offset)) == tail)
        let existingArtwork = try MP3ArtworkWriter.artwork(at: existing)
        precondition(existingArtwork != nil)
        func rejected(_ input: URL, jpeg: Data? = nil) throws {
            let output = temp.appendingPathComponent("rejected-\(UUID().uuidString).mp3")
            let before = try Data(contentsOf: input)
            do { _ = try MP3ArtworkWriter.prepare(at: input, jpeg: jpeg ?? cover, to: output); preconditionFailure("必须保守拒绝") }
            catch is PlayerIssue { }
            let after = try Data(contentsOf: input)
            precondition(after == before && !fm.fileExists(atPath: output.path))
        }
        try rejected(existing)
        print("MP3 拒绝错误容器与复杂标签")
        try rejected(tagged, jpeg: Data("not-an-image".utf8))
        try rejected(workspace.appendingPathComponent("AnhePlayer/Resources/dawn.m4a"))
        try rejected(workspace.appendingPathComponent("Tests/fixtures/local/sample.flac"))
        for (index, header) in [Data([2, 0, 0]), Data([3, 0, 0x80]), Data([4, 0, 0x40]), Data([4, 0, 0x10])].enumerated() {
            var bad = original; bad.replaceSubrange(3..<6, with: header)
            let input = temp.appendingPathComponent("unsupported\(index).mp3")
            try bad.write(to: input); try rejected(input)
        }
        var bad = original; bad[6] = 0xff
        let broken = temp.appendingPathComponent("broken.mp3")
        try bad.write(to: broken); try rejected(broken)
        bad = original; bad.replaceSubrange(14..<18, with: Data([0x7f, 0x7f, 0x7f, 0x7f]))
        try bad.write(to: broken); try rejected(broken)
        // 封面超过余量时，在任何输出之前拒绝，不把 128 MiB 副本变成不可用。
        let large = temp.appendingPathComponent("limit.mp3"), overflow = temp.appendingPathComponent("overflow.mp3")
        try tail.write(to: large)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(MP3ArtworkWriter.maximumFileBytes)); try handle.close()
        do { _ = try MP3ArtworkWriter.prepare(at: large, jpeg: cover, to: overflow); preconditionFailure("大小溢出不能保存") }
        catch is PlayerIssue { }
        precondition(!fm.fileExists(atPath: overflow.path))
    }

    private static func checkDownloads(tagged: URL, existing: URL, cover: Data, temp: URL) async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MP3ArtworkFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let transport = SongPresentationTransport(session: session, forOfflineStorage: true)
        let kuwo = KugouKuwoCatalog.track(["id": "00123", "name": "原歌曲", "artist": "歌手"], platform: .kuwo)!
        let kuwoImage = try await SongArtwork.load(for: kuwo, using: transport)
        precondition(kuwoImage != nil, "酷我原 RID 文本接口必须完成 HTTPS 图片回读")
        let root = temp.appendingPathComponent("downloads", isDirectory: true), files = OfflineDownloadFiles(directory: root)
        func track(_ id: Int) -> Track { NeteaseCatalog.track(from: ["id": id, "name": "封面回归", "dt": 0])! }
        let first = track(101), restricted = track(202), withImage = track(203), failed = track(204)
        func download(_ track: Track, name: String = "tagged.mp3") async throws -> OfflineDownloadFiles.Item {
            let staged = try await files.stage(track, from: URL(string: "https://mp3.fixture.invalid/\(name)")!, using: session)
            defer { files.discard(staged) }
            return try files.commit(staged)
        }
        let original = try await download(first)
        print("MP3 首次下载提交完成")
        let input = files.address(for: first)!.url, before = try Data(contentsOf: input)
        let update = try await files.fillPresentation(for: first, using: transport)
        print("MP3 补齐结果 embedded=\(String(describing: update.mp3Embedded)) available=\(update.item.available) failure=\(update.embeddingFailure ?? "none")")
        let read = try MP3ArtworkWriter.readTag(at: input), after = try Data(contentsOf: input)
        precondition(update.mp3Embedded == true && update.item.available && update.item.record.byteCount == after.count)
        precondition(update.item.record.savedAt == original.record.savedAt && update.item.record.track == first && after.count > before.count)
        let old = try MP3ArtworkWriter.readTag(at: tagged)
        precondition(Data(after.dropFirst(read.offset)) == Data(before.dropFirst(old.offset)))
        precondition(read.artwork == files.presentation(for: first)!.artwork())
        let audio = try await LocalMusicFiles.asset(at: input).loadTracks(withMediaType: .audio)
        precondition(!audio.isEmpty)
        let common = try await LocalMusicFiles.asset(at: input).load(.commonMetadata)
        let artworkItem = AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierArtwork).first
        let nativeArtwork = try await artworkItem?.load(.dataValue)
        print("MP3 Apple 原生封面回读=\(nativeArtwork != nil)")
        precondition(nativeArtwork == read.artwork, "Apple 原生读回必须识别新增 APIC")
        let restarted = OfflineDownloadFiles(directory: root), scan = try restarted.scan()
        precondition(scan.items[0].available && scan.items[0].record.byteCount == after.count && restarted.address(for: first) != nil)
        let metadata = try Data(contentsOf: input.deletingLastPathComponent().appendingPathComponent("song.json"))
        let repeated = try await files.fillPresentation(for: first, using: transport)
        let repeatedBytes = try Data(contentsOf: input), repeatedMetadata = try Data(contentsOf: input.deletingLastPathComponent().appendingPathComponent("song.json"))
        precondition(repeated.mp3Embedded == true && repeatedBytes == after && repeatedMetadata == metadata)
        let cancel = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await files.fillPresentation(for: first, using: transport) }
        do { _ = try await cancel.value; preconditionFailure("取消不能写入") } catch is CancellationError { }
        _ = try await download(restricted)
        let noStore = try await files.fillPresentation(for: restricted, using: transport)
        precondition(noStore.mp3Embedded == false && files.presentation(for: restricted)?.artwork() == nil && noStore.item.available)
        _ = try await download(withImage, name: "embedded-cover.mp3")
        let originalImageBytes = try Data(contentsOf: files.address(for: withImage)!.url)
        let imageResult = try await files.fillPresentation(for: withImage, using: transport)
        let imageBytes = try Data(contentsOf: files.address(for: withImage)!.url)
        let existingImage = try MP3ArtworkWriter.artwork(at: existing)
        precondition(imageResult.mp3Embedded == true && imageBytes == originalImageBytes)
        precondition(files.presentation(for: withImage)?.artwork() == SongArtworkImage.jpegThumbnail(existingImage!))
        _ = try await download(failed)
        let failedURL = files.address(for: failed)!.url
        var unsupported = try Data(contentsOf: failedURL); unsupported[5] = 0x80
        try unsupported.write(to: failedURL)
        let fallback = try await files.fillPresentation(for: failed, using: transport)
        let retained = try Data(contentsOf: failedURL)
        precondition(fallback.mp3Embedded == false && fallback.presentation.hasArtwork && fallback.item.available && retained == unsupported)
        precondition(files.address(for: failed) != nil && files.presentation(for: failed)?.artwork() != nil)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
        precondition(!leftovers.contains(where: { $0.hasPrefix(".pending-") }))
    }

    private static func checkKuwo() throws {
        let track = KugouKuwoCatalog.track(["id": "00123", "name": "原歌曲", "artist": "歌手"], platform: .kuwo)!
        let request = KuwoSongArtwork.request(for: track)!
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        precondition(request.url?.scheme == "https" && request.url?.host == "artistpicserver.kuwo.cn" && query?.contains(.init(name: "rid", value: "00123")) == true)
        let good = Data("http://img1.kwcdn.kuwo.cn/star/albumcover/test.jpg\r\n".utf8)
        let cover = try KuwoSongArtwork.parse(good, for: track)
        precondition(cover?.absoluteString == "https://img1.kuwo.cn/star/albumcover/test.jpg")
        for text in ["http://img1.kuwo.cn/star/a.jpg\nhttp://img1.kuwo.cn/star/b.jpg", "<html>301</html>", "{\"status\":301}",
                     "https://img1.kuwo.cn.invalid/star/test.jpg", "https://evil.kwcdn.kuwo.cn/star/a.jpg",
                     "https://user@img1.kuwo.cn/star/a.jpg", "https://img1.kuwo.cn:443/star/a.jpg",
                     "https://img1.kuwo.cn/star/a.jpg?token=secret", "https://img1.kuwo.cn/star/a.jpg#fragment", "file:///star/a.jpg"] {
            let rejected = try KuwoSongArtwork.parse(Data(text.utf8), for: track)
            precondition(rejected == nil, "多地址、伪造域名或鉴权参数不能用作封面")
        }
        let invalid = KugouKuwoCatalog.track(["id": "1", "name": "原歌曲"], platform: .kuwo)!
        let foreign = Track(source: "wy", sourceId: invalid.sourceId, title: invalid.title, artist: "", seconds: 0, sourceData: nil)
        precondition(KuwoSongArtwork.request(for: foreign) == nil, "不跨平台复用 RID")
    }
}

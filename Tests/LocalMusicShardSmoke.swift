import Foundation

// 独立非 UI 回归入口；macOS smoke 可加入本文件并调用 run()，不依赖 Player 或 UIKit。
enum LocalMusicShardSmoke {
    @MainActor static func run() async throws {
        let fm = FileManager.default
        let workspace = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let temp = workspace.appendingPathComponent("temp/local-music-shard-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        try checkTags(in: temp)
        checkMerge()
        try await checkFilePreparation(in: temp)
        try await checkStorage(workspace: workspace, temp: temp)
        print("本地曲库分片：中文标签、字段合并、离线资料边界与副本删除通过")
    }

    private static func checkFilePreparation(in temp: URL) async throws {
        for state in [LocalMusicCloudFile.State.local, .ready] {
            try await LocalMusicCloudFile.wait(state: { state }, start: { preconditionFailure("本机文件不能触发 iCloud 下载") })
        }
        var reads = 0, starts = 0
        try await LocalMusicCloudFile.wait(pollNanoseconds: 1_000_000, state: {
            reads += 1
            return reads >= 3 ? .ready : .waiting
        }, start: { starts += 1 })
        precondition(starts == 1 && reads == 3)
        do {
            try await LocalMusicCloudFile.wait(state: { .failed }, start: { preconditionFailure("已失败的云文件不应静默重试") })
            preconditionFailure("云文件失败不能被视作准备成功")
        } catch let issue as PlayerIssue { precondition(issue.message.contains("下载失败")) }
        do {
            try await LocalMusicCloudFile.wait(seconds: 0.01, pollNanoseconds: 1_000_000, state: { .waiting }, start: {})
            preconditionFailure("云文件等待必须有期限")
        } catch let issue as PlayerIssue { precondition(issue.message.contains("尚未下载完成")) }
        let pending = Task {
            try await LocalMusicCloudFile.wait(seconds: 60, pollNanoseconds: 1_000_000, state: { .waiting }, start: {})
        }
        pending.cancel()
        do { try await pending.value; preconditionFailure("取消应结束云文件等待") }
        catch is CancellationError {}

        let stagingURL = try { () throws -> URL in
            let staging = try LocalMusicImportDirectory(root: temp)
            defer { withExtendedLifetime(staging) {} }
            try Data("temporary".utf8).write(to: staging.url.appendingPathComponent("audio.mp3"))
            precondition(FileManager.default.fileExists(atPath: staging.url.path))
            return staging.url
        }()
        precondition(!FileManager.default.fileExists(atPath: stagingURL.path))

        let source = temp.appendingPathComponent("选择原件.MP3")
        try Data("original".utf8).write(to: source)
        let access = LocalMusicImportAccess([source, source])
        withExtendedLifetime(access) { precondition(FileManager.default.fileExists(atPath: source.path)) }
        let original = try Data(contentsOf: source)
        precondition(original == Data("original".utf8))
        let cancellation = LocalMusicImportCancellation()
        cancellation.cancel()
        do {
            try cancellation.commit { try Data("changed".utf8).write(to: source) }
            preconditionFailure("取消后的任务不能写入正式文件")
        } catch is CancellationError {}
        let unchanged = try Data(contentsOf: source)
        precondition(unchanged == original)
        print("本地文件准备：本机文件不下载、云文件就绪/失败/超时/取消、暂存清理及原件不变通过")
    }

    private static func checkTags(in temp: URL) throws {
        func number(_ value: Int, littleEndian: Bool = false) -> Data {
            let bytes = (0..<4).map { UInt8((value >> ($0 * 8)) & 255) }
            return Data(littleEndian ? bytes : Array(bytes.reversed()))
        }
        func frame(_ id: String, _ value: String, encoding: UInt8 = 0) -> Data {
            let text = Data([encoding]) + Data(value.utf8)
            return Data(id.utf8) + number(text.count) + Data([0, 0]) + text
        }
        let body = frame("TIT2", "中文歌名") + frame("TPE1", "林俊杰") + frame("TALB", "测试专辑")
            + frame("TCON", "(13)") + frame("TYER", "2024") + frame("TRCK", "3/12") + frame("TPOS", "2/2")
        let size = (0..<4).reversed().map { UInt8((body.count >> ($0 * 7)) & 127) }
        let file = temp.appendingPathComponent("tags.mp3")
        try (Data("ID3".utf8) + Data([3, 0, 0]) + Data(size) + body).write(to: file)
        let tags = try EmbeddedSongLyrics.metadata(at: file)
        precondition(tags.title == "中文歌名" && tags.artist == "林俊杰" && tags.album == "测试专辑")
        precondition(tags.genre == "Pop" && tags.year == 2024 && tags.trackNumber == 3 && tags.discNumber == 2)
        let broken = String(data: Data("中文".utf8), encoding: .isoLatin1)!
        precondition(LocalSongTagText.repair(broken) == "中文")
        precondition(LocalSongTagText.repair("Beyoncé") == "Beyoncé")
        precondition(LocalSongTagText.decodeLegacy(Data([0x42, 0x6a, 0xf6, 0x72, 0x6b])) == "Björk")
        let gb = Data([0xd6, 0xd0, 0xce, 0xc4])
        precondition(LocalSongTagText.decodeLegacy(gb) == "中文")
        precondition(LocalSongTagText.clean("坏\u{FFFD}标签").isEmpty)

        var block = number(0, littleEndian: true) + number(6, littleEndian: true)
        for value in ["TITLE=FLAC 中文", "ARTIST=歌手", "GENRE=流行", "DATE=2023-09-01", "TRACKNUMBER=4/10", "DISCNUMBER=1"] {
            let bytes = Data(value.utf8)
            block += number(bytes.count, littleEndian: true) + bytes
        }
        let flac = temp.appendingPathComponent("tags.flac")
        let header = Data([0x84, UInt8((block.count >> 16) & 255), UInt8((block.count >> 8) & 255), UInt8(block.count & 255)])
        try (Data("fLaC".utf8) + header + block).write(to: flac)
        let vorbis = try EmbeddedSongLyrics.metadata(at: flac)
        precondition(vorbis.title == "FLAC 中文" && vorbis.genre == "流行" && vorbis.year == 2023)
        precondition(vorbis.trackNumber == 4 && vorbis.discNumber == 1)
        try Data([0x49, 0x44, 0x33]).write(to: file)
        let truncated = try EmbeddedSongLyrics.metadata(at: file)
        precondition(truncated.title.isEmpty)
    }

    private static func checkMerge() {
        let old = LocalSong(id: String(repeating: "a", count: 64), title: "file", artist: "", album: "已有专辑",
                            seconds: 120, format: .mp3, originalName: "file.mp3", folderComponents: ["保留分类"])
        var tags = LocalSongTags()
        for (field, value) in [("title", "补齐歌名"), ("artist", "补齐歌手"), ("album", "新专辑"),
                               ("genre", "流行"), ("year", "2024"), ("track", "7/12"), ("disc", "2/3")] {
            tags.set(field, value)
        }
        let merged = LocalMusicFiles.merge(tags, into: old)
        precondition(merged.id == old.id && merged.seconds == old.seconds && merged.format == old.format)
        precondition(merged.originalName == old.originalName && merged.folderComponents == old.folderComponents)
        precondition(merged.title == "补齐歌名" && merged.artist == "补齐歌手" && merged.album == "已有专辑")
        precondition(merged.genre == "流行" && merged.year == 2024 && merged.trackNumber == 7 && merged.discNumber == 2)
        precondition(LocalMusicFiles.merge(tags, into: merged) == merged)
        let legacy = Data(#"{"id":"a","title":"旧记录","artist":"","album":"","seconds":1,"format":"mp3"}"#.utf8)
        let decoded = try! JSONDecoder().decode(LocalSong.self, from: legacy)
        precondition(decoded.genre == nil && decoded.metadataVersion == nil && decoded.trackNumber == nil)
    }

    @MainActor private static func checkStorage(workspace: URL, temp: URL) async throws {
        let fm = FileManager.default
        let source = workspace.appendingPathComponent("Tests/fixtures/local/tagged.mp3")
        let original = try Data(contentsOf: source)
        let files = LocalMusicFiles(directory: temp.appendingPathComponent("library", isDirectory: true))
        let imported = try await files.importFiles([source])
        let song = imported.added[0], address = try files.playbackAddress(for: song.track).url
        let directory = address.deletingLastPathComponent()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LocalMusicMaterialProtocol.self]
        config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let transport = SongPresentationTransport(session: session, forOfflineStorage: true)
        let matcher = SongMetadataMatcher(search: { _, _ in [] }, fetch: { _, _ in preconditionFailure("保存不得使用预览传输") },
                                          offlineFetch: { track, _ in
            try await SongLyrics.load(for: track, using: transport).map { .lyrics($0) }
        })
        func candidate(_ id: String) -> SongMetadataMatcher.Candidate {
            .init(track: .init(source: "wy", sourceId: id, title: "候选", artist: "歌手", seconds: 120, sourceData: nil),
                  score: 100, distance: 0, strict: true)
        }
        for id in ["111", "112", "113", "114", "115"] {
            do {
                _ = try await files.saveMatchedPresentation(for: song.track, candidate: candidate(id), kind: .lyrics, matcher: matcher)
                preconditionFailure("受限响应不应保存")
            } catch { }
            precondition(!fm.fileExists(atPath: directory.appendingPathComponent("matched-lyrics.json").path))
        }
        let update = try await files.saveMatchedPresentation(for: song.track, candidate: candidate("116"), kind: .lyrics, matcher: matcher)
        precondition(update.changed && update.hasLyrics)
        let saved = try await files.lyrics(for: song.track)
        precondition(saved == SongLyrics.parse("[00:01]离线中文歌词"))
        let unchanged = try await files.saveMatchedPresentation(for: song.track, candidate: candidate("116"), kind: .lyrics, matcher: matcher)
        precondition(!unchanged.changed)
        let names = try fm.contentsOfDirectory(atPath: directory.path).sorted()
        precondition(names == ["audio.mp3", "matched-lyrics.json", "song.json"])
        let persisted = try Data(contentsOf: directory.appendingPathComponent("matched-lyrics.json"))
        precondition(!String(decoding: persisted, as: UTF8.self).contains("https://"))
        try Data("[00:01]导入歌词".utf8).write(to: directory.appendingPathComponent("lyrics.lrc"))
        let preferred = try await files.lyrics(for: song.track)
        precondition(preferred == SongLyrics.parse("[00:01]导入歌词"))

        var legacySong = song
        legacySong.metadataVersion = nil
        try JSONEncoder().encode(legacySong).write(to: directory.appendingPathComponent("song.json"), options: .atomic)
        let refreshed = try await files.refreshTags(legacySong)
        precondition(refreshed.id == song.id && refreshed.metadataVersion != nil && refreshed.title == song.title)
        let library = LocalMusic(files: files)
        await library.reload()
        let retainedReference = song.track
        // 缺失音频的有效记录仍可安全清理，且只返回一次成功项。
        try fm.removeItem(at: address)
        let removed = library.removeCopyFiles([song.track, song.track, Track.samples[0]])
        precondition(removed == [song.track] && library.songs.isEmpty)
        precondition(retainedReference == song.track && !fm.fileExists(atPath: directory.path))
        let sourceAfter = try Data(contentsOf: source)
        precondition(sourceAfter == original)
    }
}

private final class LocalMusicMaterialProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let id = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
        var headers = ["Content-Type": "application/json"]
        switch id {
        case "111": headers["Cache-Control"] = "private, no-store"
        case "112": headers["Cache-Control"] = "no-cache"
        case "113": headers["Cache-Control"] = "must-revalidate"
        case "114": headers["Pragma"] = "no-cache"
        default: break
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: id == "115" ? 302 : 200,
                                       httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"code":200,"lrc":{"lyric":"[00:01]离线中文歌词"}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

import Foundation

// 独立非 UI smoke；主入口由集成方调用 run()，不修改 ProtocolSmoke.swift。
enum DownloadQualitySmoke {
    private static func track(_ id: String, qualities: [MusicInfo.Quality] = [.init(type: "128k")],
                              sizes: [String: MusicInfo.QualityInfo] = [:]) -> Track {
        let info = MusicInfo(id: id, songmid: id, name: id, singer: "fixture", source: "wy", interval: "00:12",
                             meta: .init(songId: id, albumName: "fixture", albumId: nil, qualitys: qualities, _qualitys: sizes))
        return Track(source: "wy", sourceId: id, title: id, artist: "fixture", seconds: 12, sourceData: info)
    }

    private static let script = """
    // @name 下载音质 smoke
    lx.on('request', ({info}) => {
      const id = info.musicInfo.meta.songId;
      if (id === 'owner-cancel') return new Promise(resolve => setTimeout(() => resolve('https://fixture.invalid/late'), 100));
      const url = 'https://fixture.invalid/media/' + id + '?type=' + info.type + '&source=original';
      return id === 'reported' ? {url, quality:'128k', token:'must-not-persist'} : url;
    });
    lx.send('inited', {sources:{wy:{type:'music',actions:['musicUrl'],qualitys:['128k','320k','flac']},
      tx:{type:'music',actions:['musicUrl'],qualitys:['128k','320k']},kw:{type:'music',actions:['musicUrl'],qualitys:['128k']}}});
    """

    @MainActor static func run() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let temp = root.appendingPathComponent("temp/download-quality-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let bridge = root.appendingPathComponent("AnhePlayer/Resources/lx-bridge.js")
        let bootstrap = try String(contentsOf: bridge, encoding: .utf8)
        let runtime = LXRuntime()
        defer { runtime.close() }
        try await runtime.start(script: script, name: "fixture", bootstrap: bootstrap)
        let unknown = track("unknown")
        let stub = try await runtime.downloadPlan(unknown.sourceData!)
        precondition(!stub.requiresSelection && stub.options.map(\.quality) == ["128k"], "无详情的单个 128k 只是目录占位")
        let noMetadata = track("missing", qualities: [])
        let emptyPlan = try await runtime.downloadPlan(noMetadata.sourceData!)
        precondition(!emptyPlan.requiresSelection && emptyPlan.options.isEmpty)
        let direct = try await runtime.resolveDownload(noMetadata.sourceData!, requestedQuality: nil, preferredQuality: .high)
        precondition(direct.requestedQuality == nil && direct.attemptedQuality == "320k" && direct.resolvedQuality == nil)
        let explicit = track("explicit", qualities: [.init(type: "128k", size: "1048576"), .init(type: "flac", size: "12.5 MB")])
        let plan = try await runtime.downloadPlan(explicit.sourceData!)
        precondition(plan.requiresSelection && plan.options.map(\.quality) == ["128k", "flac"])
        precondition(plan.options.allSatisfy { $0.sizeLabel != nil })
        let singleDetailed = track("detailed", sizes: ["128k": .init(size: "1024")])
        let detailedPlan = try await runtime.downloadPlan(singleDetailed.sourceData!)
        precondition(detailedPlan.requiresSelection)
        let noIntersection = track("unsupported", qualities: [.init(type: "flac24bit")])
        do { _ = try await runtime.downloadPlan(noIntersection.sourceData!); preconditionFailure("无交集不得伪装成未知档位") }
        catch is PlayerIssue { }
        do {
            _ = try await runtime.resolveDownload(explicit.sourceData!, requestedQuality: .hiRes, preferredQuality: .standard)
            preconditionFailure("明确选择不得静默改为另一个请求档位")
        } catch is PlayerIssue { }
        let selected = try await runtime.resolveDownload(explicit.sourceData!, requestedQuality: .lossless, preferredQuality: .standard)
        precondition(selected.requestedQuality == "flac" && selected.attemptedQuality == "flac" && selected.resolvedQuality == nil,
                     "字符串 URL 不能把尝试档位当成实际档位")
        let reported = try await runtime.resolveDownload(track("reported", qualities: explicit.sourceData!.meta.qualitys).sourceData!,
                                                         requestedQuality: .lossless, preferredQuality: .standard)
        precondition(reported.resolvedQuality == "128k" && reported.requestedQuality == "flac")
        // 播放仍保持原来的字符串 URL、偏好和回退路径。
        let playback = try await runtime.resolve(explicit.sourceData!, preferredQuality: .high)
        precondition(URLComponents(url: playback.url, resolvingAgainstBaseURL: false)?.queryItems?.contains(.init(name: "type", value: "128k")) == true)
        let cancelled = Task { try await runtime.resolveDownload(track("owner-cancel").sourceData!, requestedQuality: nil, preferredQuality: .high) }
        try await Task.sleep(nanoseconds: 10_000_000); cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("取消 owner 不得返回结果") } catch is CancellationError { }
        let survivor = try await runtime.resolveDownload(unknown.sourceData!, requestedQuality: nil, preferredQuality: .high)
        precondition(survivor.address.url.path.hasSuffix("unknown"))

        precondition(DownloadQualityPlan.sizeLabel(nil) == nil && DownloadQualityPlan.sizeLabel("https://private.invalid/size") == nil)
        precondition(DownloadQualityPlan.sizeLabel("0") == nil && DownloadQualityPlan.sizeLabel("-1 MB") == nil)
        let lossy = DownloadAudioProperties(format: "m4a", bitRate: 128_000, sampleRate: 44_100, lossless: false)
        let result = DownloadQualityResult(requestedQuality: "flac", attemptedQuality: "flac", resolvedQuality: nil, audio: lossy)
        precondition(result.warning?.contains("有损") == true && result.summary.contains("音源未报告实际档位"))
        let uncertain = DownloadQualityResult(requestedQuality: "flac24bit", attemptedQuality: "flac24bit", resolvedQuality: nil,
                                             audio: .init(format: "flac", sampleRate: 96_000, lossless: true))
        precondition(uncertain.warning == nil, "采样率和请求档位不得冒充已测 24-bit")
        let depth = DownloadQualityResult(requestedQuality: "flac24bit", attemptedQuality: "flac24bit", resolvedQuality: nil,
                                         audio: .init(format: "flac", bitDepth: 16, lossless: true))
        precondition(depth.warning?.contains("不足 24-bit") == true)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadQualityURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        DownloadQualityURLProtocol.reset(audio: try Data(contentsOf: root.appendingPathComponent("AnhePlayer/Resources/dawn.m4a")))
        let suite = "download-quality-\(UUID().uuidString)", preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        var searched: [MusicPlatform] = []
        let sources = SourceLibrary(storageURL: temp.appendingPathComponent("source.json"), bridgeURL: bridge,
                                    preferences: preferences, downloadSearch: { _, platform in
            searched.append(platform)
            let info = MusicInfo(id: "tx_match", songmid: "match", name: "reported", singer: "fixture", source: "tx", interval: "00:12",
                                 meta: .init(songId: "match", albumName: "fixture", albumId: nil, qualitys: [], _qualitys: [:]))
            return [Track(source: "tx", sourceId: "live", title: "reported (Live)", artist: "fixture", seconds: 12, sourceData: info),
                    Track(source: "tx", sourceId: "match", title: "reported", artist: "fixture", seconds: 12, sourceData: info)]
        })
        let scriptFile = temp.appendingPathComponent("fixture.js")
        try script.write(to: scriptFile, atomically: true, encoding: .utf8)
        await sources.importFile(scriptFile)
        precondition(sources.activeID != nil)
        let originalSource = sources.activeID!
        let files = OfflineDownloadFiles(directory: temp.appendingPathComponent("downloads", isDirectory: true))
        let downloads = OfflineDownloads(sources: sources, files: files, session: session,
                                         presentationTransport: .init(session: session, forOfflineStorage: true))
        await downloads.reload()
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<400 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            throw PlayerIssue("下载音质 smoke 等待超时。")
        }
        precondition(downloads.begin(explicit) && !downloads.start(unknown))
        try await wait { downloads.selection != nil }
        let cancelledSelection = downloads.selection!
        precondition(DownloadQualityURLProtocol.mediaPaths.isEmpty, "选质前不得取流或下载")
        downloads.cancelSelection(cancelledSelection.id)
        precondition(downloads.canStart && downloads.selection == nil)
        precondition(downloads.begin(explicit))
        try await wait { downloads.selection != nil }
        let selection = downloads.selection!
        downloads.cancel(cancelledSelection.id)
        precondition(downloads.job?.cancelling == false, "旧取消不能影响新任务")
        // 选择期间改默认/删除旧脚本后仍沿用已持有的旧 lease。
        let replacement = temp.appendingPathComponent("replacement.js")
        try script.replacingOccurrences(of: "source=original", with: "source=replacement").write(to: replacement, atomically: true, encoding: .utf8)
        await sources.importFile(replacement)
        sources.remove(originalSource)
        sources.setDownloadQuality(.standard)
        precondition(downloads.start(selection, quality: .lossless))
        try await wait { downloads.job == nil }
        let saved = downloads.item(for: explicit)!
        precondition(saved.available && saved.record.qualityResult?.requestedQuality == "flac")
        precondition(saved.record.qualityResult?.resolvedQuality == nil && saved.record.qualityResult?.audio.format == "m4a")
        precondition(DownloadQualityURLProtocol.mediaPaths.first?.contains("source=original") == true)
        let oldRecord = OfflineDownload(track: unknown, format: .m4a, byteCount: 1, savedAt: .now)
        let decoded = try JSONDecoder().decode(OfflineDownload.self, from: JSONEncoder().encode(oldRecord))
        precondition(decoded.qualityResult == nil, "旧下载记录必须兼容")
        let savedJSON = String(decoding: try JSONEncoder().encode(saved.record), as: UTF8.self)
        precondition(!savedJSON.contains("https:") && !savedJSON.contains("must-not-persist"))

        let retried = track("retry", qualities: explicit.sourceData!.meta.qualitys)
        precondition(downloads.start(retried, quality: .lossless))
        try await wait { downloads.job == nil }
        precondition(downloads.failure?.requestedQuality == .lossless && files.address(for: retried) == nil, "no-store 不得发布")
        sources.setDownloadQuality(.standard)
        precondition(downloads.begin(retried))
        try await wait { downloads.job == nil }
        precondition(downloads.failure == nil && downloads.item(for: retried)?.record.qualityResult?.requestedQuality == "flac")
        precondition(DownloadQualityURLProtocol.mediaPaths.filter { $0.contains("/retry?") }.allSatisfy { $0.contains("type=flac") },
                     "新入口重试也必须保留手选档位")
        precondition(downloads.begin(unknown))
        let oldID = downloads.job!.id
        downloads.cancel(oldID)
        precondition(!downloads.start(track("blocked")))
        try await wait { downloads.job == nil }
        precondition(downloads.start(unknown))
        downloads.cancel(oldID)
        try await wait { downloads.job == nil }
        precondition(downloads.item(for: unknown)?.available == true && downloads.failure == nil)
        let scan = try files.scan()
        precondition(scan.items.count == 3)
        precondition(searched.isEmpty, "手选与非 320k 偏好不应跨平台")
        sources.setDownloadQuality(.high)
        let original = track("reported", qualities: [])
        let sourceBefore = sources.activeID
        precondition(downloads.begin(original))
        try await wait { downloads.job == nil }
        let matched = downloads.item(for: original)?.record
        precondition(matched?.track == original && matched?.qualityResult?.attemptedQuality == "320k")
        precondition(matched?.qualityResult?.resolvedQuality == nil && sources.activeID == sourceBefore)
        let links = DownloadQualityURLProtocol.mediaPaths.filter { $0.contains("/match?") }
        precondition(links.count == 2 && links.allSatisfy { $0.contains("type=320k") }, "地址过期只刷新命中的同曲 320k")
        precondition(searched == [.qq], "不搜索不支持目标档位的平台，也不重复匹配")
        print("DownloadQualitySmoke: plans, strict intersection, requested/reported/measured quality, lease, no-store, retry and owner cancellation passed")
    }
}

#if DOWNLOAD_QUALITY_SMOKE
@main
enum DownloadQualitySmokeMain {
    @MainActor static func main() async throws { try await DownloadQualitySmoke.run() }
}
#endif

private final class DownloadQualityURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var audio = Data()
    private static var paths: [String] = []
    static var mediaPaths: [String] { lock.lock(); defer { lock.unlock() }; return paths }
    static func reset(audio: Data) { lock.lock(); defer { lock.unlock() }; self.audio = audio; paths = [] }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.lock.lock()
        let media = url.host == "fixture.invalid" && url.path.hasPrefix("/media/")
        if media { Self.paths.append(url.path + "?" + (url.query ?? "")) }
        let restricted = url.path.hasSuffix("/retry") && Self.paths.filter { $0.contains("/retry?") }.count == 1
        let expired = url.path.hasSuffix("/match") && Self.paths.filter { $0.contains("/match?") }.count == 1
        let payload = media ? Self.audio : Data("{}".utf8)
        Self.lock.unlock()
        let response = HTTPURLResponse(url: url, statusCode: expired ? 403 : (media ? 200 : 404), httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": media ? "audio/mp4" : "application/json", "Content-Length": "\(payload.count)",
            "Cache-Control": restricted ? "no-store" : "private"
        ])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

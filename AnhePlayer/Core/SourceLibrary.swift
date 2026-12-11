import Combine
import Foundation

enum PlaybackQuality: String, CaseIterable, Identifiable {
    case standard = "128k", high = "320k", lossless = "flac", hiRes = "flac24bit"

    var id: Self { self }
    var title: String {
        switch self {
        case .standard: return "128 kbps"
        case .high: return "320 kbps"
        case .lossless: return "FLAC 无损"
        case .hiRes: return "FLAC 24-bit"
        }
    }
}

@MainActor
final class SourceLibrary: ObservableObject {
    @Published private(set) var name: String?
    @Published private var store = Store()
    @Published private(set) var unreadableStore = false
    @Published private(set) var activity: Activity?
    @Published private(set) var feedback: Feedback?
    @Published private(set) var preferredQuality: PlaybackQuality
    @Published private(set) var downloadQuality: PlaybackQuality
    var busy: Bool { activity != nil }
    var activeID: UUID? { name == nil ? nil : store.activeID }
    var savedSources: [SourceSummary] {
        store.entries.map { SourceSummary(id: $0.id, name: $0.source.name, version: annotation("version", $0.source.script)) }
    }
    private var runtime: LXRuntime?
    private var restored = false
    private var restoration: Task<Void, Never>?
    private let storageURL: URL?
    private let bridgeURL: URL?
    private let downloadSession: URLSession
    private let preferences: UserDefaults
    private static let qualityKey = "preferred-playback-quality"
    private static let downloadQualityKey = "preferred-download-quality"
    private static let maximumSources = 8

    struct SourceSummary: Identifiable {
        let id: UUID
        let name, version: String
    }

    private struct Entry: Codable {
        let id: UUID
        let source: SourceScript
    }

    private struct Store: Codable {
        var version = 1
        var entries: [Entry] = []
        var activeID: UUID?
    }

    enum Activity: String {
        case reading = "正在读取文件…"
        case downloading = "正在下载音源…"
        case validating = "正在验证音源…"
    }
    enum Feedback {
        case imported
        case switched
        case failure(String)
    }

    init(storageURL: URL? = nil, bridgeURL: URL? = Bundle.main.url(forResource: "lx-bridge", withExtension: "js"),
         downloadSession: URLSession = Web.sourceDownloads, preferences: UserDefaults = .standard) {
        self.storageURL = storageURL
        self.bridgeURL = bridgeURL
        self.downloadSession = downloadSession
        self.preferences = preferences
        preferredQuality = preferences.string(forKey: Self.qualityKey).flatMap(PlaybackQuality.init(rawValue:)) ?? .high
        downloadQuality = preferences.string(forKey: Self.downloadQualityKey).flatMap(PlaybackQuality.init(rawValue:)) ?? .high
    }

    func setPreferredQuality(_ quality: PlaybackQuality) {
        guard quality != preferredQuality else { return }
        preferences.set(quality.rawValue, forKey: Self.qualityKey)
        preferredQuality = quality
    }

    func setDownloadQuality(_ quality: PlaybackQuality) {
        guard quality != downloadQuality else { return }
        preferences.set(quality.rawValue, forKey: Self.downloadQualityKey)
        downloadQuality = quality
    }

    private func location() throws -> URL {
        if let storageURL { return storageURL }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("active-source.json")
    }

    func restore() async {
        if let restoration { await restoration.value; return }
        guard !restored else { return }
        let task = Task { await restoreSavedSources() }
        restoration = task
        await task.value
        restored = true; restoration = nil
    }

    private func restoreSavedSources() async {
        let saved: Store
        do {
            let url = try location()
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            if let legacy = try? decoder.decode(SourceScript.self, from: data) {
                let id = UUID()
                saved = Store(entries: [Entry(id: id, source: legacy)], activeID: id)
            } else {
                saved = try decoder.decode(Store.self, from: data)
            }
            let ids = Set(saved.entries.map(\.id))
            guard saved.version == 1, saved.entries.count <= Self.maximumSources, ids.count == saved.entries.count,
                  saved.activeID.map({ ids.contains($0) }) ?? true else { throw CocoaError(.fileReadCorruptFile) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        } catch {
            unreadableStore = true; reportFailure("无法读取已保存的音源；原数据未更改。"); return
        }
        store = saved
        guard let entry = saved.entries.first(where: { $0.id == saved.activeID }) else { return }
        activity = .validating; defer { activity = nil }
        do {
            let candidate = try await prepare(entry.source)
            install(candidate, name: entry.source.name)
        } catch { reportFailure((error as? PlayerIssue)?.message ?? "已保存的音源无法恢复，可移除后重新导入。") }
    }

    func importFile(_ url: URL) async {
        await importScript(.reading) {
            try await Task.detached(priority: .userInitiated) { try SourceScript.read(from: url) }.value
        }
    }

    func importLink(_ address: String) async {
        await importScript(.downloading) {
            try await SourceScript.download(from: address, using: downloadSession)
        }
    }

    private func importScript(_ initialActivity: Activity, load: () async throws -> SourceScript) async {
        await restore()
        guard !busy else { reportFailure("当前正在处理另一个音源，请稍后重试。"); return }
        guard !unreadableStore else { reportFailure("音源列表不可读取，请先处理损坏的音源数据。"); return }
        feedback = nil; activity = initialActivity; defer { activity = nil }
        AppDiagnostics.shared.record(.source, initialActivity == .reading ? .importFile : .importLink)
        do {
            let saved = try await load()
            var updated = store
            let entry: Entry
            if let existing = store.entries.first(where: { $0.source.script == saved.script }) {
                entry = existing
            } else {
                guard updated.entries.count < Self.maximumSources else { throw PlayerIssue("最多保存 8 个音源，请先移除一个旧音源。") }
                entry = Entry(id: UUID(), source: saved)
                updated.entries.insert(entry, at: 0)
            }
            updated.activeID = entry.id
            activity = .validating
            AppDiagnostics.shared.record(.source, .activate)
            try await activate(entry.source, saving: updated)
            feedback = .imported
            AppDiagnostics.shared.record(.source, .success)
        } catch { reportFailure((error as? PlayerIssue)?.message ?? "无法保存音源；原有音源未更改。") }
    }

    func reportFailure(_ message: String) {
        AppDiagnostics.shared.record(.source, .failure)
        feedback = .failure(message)
    }

    private func prepare(_ saved: SourceScript) async throws -> LXRuntime {
        guard let bridgeURL else { throw PlayerIssue("安装包缺少音源桥。") }
        let candidate = LXRuntime()
        do {
            try await candidate.start(script: saved.script, name: saved.name, bootstrap: String(contentsOf: bridgeURL, encoding: .utf8))
            return candidate
        } catch { candidate.close(); throw error }
    }

    private func install(_ candidate: LXRuntime?, name: String?) {
        runtime?.close(); runtime = candidate; self.name = name
    }

    private func persist(_ updated: Store) throws {
        try JSONEncoder().encode(updated).write(to: location(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        store = updated
    }

    private func activate(_ source: SourceScript, saving updated: Store) async throws {
        let candidate = try await prepare(source)
        do { try persist(updated) }
        catch { candidate.close(); throw error }
        install(candidate, name: source.name)
    }

    func select(_ id: UUID) async {
        await restore()
        guard !busy, id != activeID, let entry = store.entries.first(where: { $0.id == id }) else { return }
        feedback = nil; activity = .validating; defer { activity = nil }
        do {
            var updated = store
            updated.activeID = id
            try await activate(entry.source, saving: updated)
            feedback = .switched
        } catch { reportFailure((error as? PlayerIssue)?.message ?? "无法切换音源；原有音源未更改。") }
    }

    func remove(_ id: UUID) {
        guard !busy, store.entries.contains(where: { $0.id == id }) else { return }
        var updated = store
        updated.entries.removeAll { $0.id == id }
        let wasActive = updated.activeID == id
        if wasActive { updated.activeID = nil }
        do {
            try persist(updated)
            if wasActive { install(nil, name: nil) }
            feedback = nil
        } catch { reportFailure("无法移除已保存的音源。") }
    }

    func resetUnreadableStore() {
        guard !busy, unreadableStore else { return }
        do {
            try persist(Store())
            unreadableStore = false; feedback = nil
        } catch { reportFailure("无法清除损坏的音源数据。") }
    }

    func playbackAddress(for track: Track, offlineDownloads: OfflineDownloadFiles? = nil,
                         resolveTimeout: TimeInterval = 10) async throws -> PlaybackAddress {
        if let address = offlineDownloads?.address(for: track) { return address }
        if track.source == "demo", let url = Bundle.main.url(forResource: track.sourceId, withExtension: "m4a") {
            return PlaybackAddress(url: url, upgradedToHTTPS: false)
        }
        // 播放取流与原生起播分开计时；下载仍沿用默认解析预算，不因播放检测缩短。
        return try await resolveOnline(track, quality: preferredQuality, timeout: resolveTimeout)
    }

    func downloadAddress(for track: Track, quality: PlaybackQuality) async throws -> PlaybackAddress {
        try await resolveOnline(track, quality: quality)
    }

    private func resolveOnline(_ track: Track, quality: PlaybackQuality, timeout: TimeInterval = 35) async throws -> PlaybackAddress {
        guard let info = track.sourceData, info.source == track.source, let platform = MusicPlatform(rawValue: info.source) else {
            throw PlayerIssue("无法识别歌曲来源。")
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        func remaining() throws -> TimeInterval {
            let time = deadline - ProcessInfo.processInfo.systemUptime
            guard time > 0 else { throw PlayerIssue("音源取流超时，请稍后重试。") }
            return time
        }
        await restore()
        try Task.checkCancellation()
        guard let runtime else { throw PlayerIssue("请先在「洛雪音源」通过文件或链接导入支持\(platform.title)的音源脚本。") }
        do { return try await runtime.resolve(info, preferredQuality: quality, timeout: try remaining()) }
        catch {
            // 切换关闭旧运行时可能取消正在取流的请求；如果仍需播放，用新的音源再解析一次。
            guard !Task.isCancelled, let replacement = self.runtime, replacement !== runtime else { throw error }
            return try await replacement.resolve(info, preferredQuality: quality, timeout: try remaining())
        }
    }
}

struct SourceScript: Codable {
    let name, script: String
    private static let maximumSize = 2 * 1024 * 1024

    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == "js"
    }

    static func read(from url: URL) throws -> Self {
        guard accepts(url) else {
            throw PlayerIssue("请选择 .js 格式的洛雪音源；如果文件名以 .js.txt 结尾，请先核对内容和扩展名。")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            // 由文件提供方先准备内容（例如 iCloud 下载），在协调期间完成限量读取。
            var coordinationError: NSError?
            var result: Result<Data, Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
                result = Result { try readData(at: readableURL) }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw CocoaError(.fileReadUnknown) }
            return try parse(result.get(), fallbackName: url.deletingPathExtension().lastPathComponent)
        } catch let issue as PlayerIssue {
            throw issue
        } catch {
            throw PlayerIssue("无法读取音源文件。若文件在云端，请先在「文件」中下载到本机再重试。")
        }
    }

    static func download(from address: String, using session: URLSession) async throws -> Self {
        let link = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.contains(where: \.isWhitespace), let url = Web.secureURL(link) else {
            throw PlayerIssue("请输入有效的 HTTPS 音源脚本下载地址。")
        }
        do {
            let (data, _) = try await Web.read(URLRequest(url: url, timeoutInterval: 20), using: session) { http in
                guard (200..<300).contains(http.statusCode) else { throw PlayerIssue("下载音源失败（HTTP \(http.statusCode)）。") }
                let mime = http.mimeType?.lowercased()
                guard mime != "text/html", mime != "application/xhtml+xml" else {
                    throw PlayerIssue("链接返回的是网页，请使用音源脚本的直接下载地址（如 GitHub 的 Raw 链接）。")
                }
            }
            let filename = url.deletingPathExtension().lastPathComponent
            let fallbackName = filename.isEmpty || filename == "/" ? (url.host ?? "链接音源") : filename
            return try parse(data, fallbackName: fallbackName)
        } catch let issue as PlayerIssue {
            throw issue
        } catch {
            throw PlayerIssue("无法下载音源，请检查链接和网络后重试。")
        }
    }

    private static func readData(at url: URL) throws -> Data {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw PlayerIssue("请选择一个 .js 文件，而不是文件夹。")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while data.count <= maximumSize {
            guard let chunk = try handle.read(upToCount: min(65536, maximumSize + 1 - data.count)), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        return data
    }

    private static func parse(_ data: Data, fallbackName: String) throws -> Self {
        guard data.count <= maximumSize, let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PlayerIssue("音源需为不超过 2 MB 的非空 UTF-8 脚本。")
        }
        let title = annotation("name", text)
        return Self(name: title.isEmpty ? fallbackName : title, script: text)
    }
}

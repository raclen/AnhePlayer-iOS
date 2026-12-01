import Combine
import Foundation

@MainActor
final class SourceLibrary: ObservableObject {
    @Published private(set) var name: String?
    @Published private(set) var hasSavedScript = false
    @Published private(set) var activity: Activity?
    @Published private(set) var feedback: Feedback?
    var busy: Bool { activity != nil }
    private var runtime: LXRuntime?
    private var restored = false
    private let storageURL: URL?
    private let bridgeURL: URL?
    private let downloadSession: URLSession

    enum Activity: String {
        case reading = "正在读取文件…"
        case downloading = "正在下载音源…"
        case validating = "正在验证音源…"
    }
    enum Feedback {
        case imported
        case failure(String)
    }

    init(storageURL: URL? = nil, bridgeURL: URL? = Bundle.main.url(forResource: "lx-bridge", withExtension: "js"),
         downloadSession: URLSession = Web.sourceDownloads) {
        self.storageURL = storageURL
        self.bridgeURL = bridgeURL
        self.downloadSession = downloadSession
    }

    private func location() throws -> URL {
        if let storageURL { return storageURL }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("active-source.json")
    }

    func restore() async {
        guard !restored else { return }; restored = true
        do {
            let url = try location()
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            activity = .validating; hasSavedScript = true; defer { activity = nil }
            let saved = try JSONDecoder().decode(SourceScript.self, from: Data(contentsOf: url))
            try await activate(saved, persist: false)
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
        feedback = nil; activity = initialActivity; defer { activity = nil }
        do {
            let saved = try await load()
            activity = .validating
            try await activate(saved, persist: true)
            feedback = .imported
        } catch { reportFailure((error as? PlayerIssue)?.message ?? "无法保存音源；原有音源未更改。") }
    }

    func reportFailure(_ message: String) { feedback = .failure(message) }

    private func activate(_ saved: SourceScript, persist: Bool) async throws {
        guard let bridgeURL else { throw PlayerIssue("安装包缺少音源桥。") }
        let candidate = LXRuntime()
        do {
            try await candidate.start(script: saved.script, name: saved.name, bootstrap: String(contentsOf: bridgeURL, encoding: .utf8))
            if persist { try JSONEncoder().encode(saved).write(to: location(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        } catch { candidate.close(); throw error }
        runtime?.close(); runtime = candidate; name = saved.name; hasSavedScript = true
    }

    func remove() {
        guard !busy else { return }
        do {
            let url = try location()
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            runtime?.close(); runtime = nil; name = nil; hasSavedScript = false; feedback = nil
        } catch { reportFailure("无法移除已保存的音源。") }
    }

    func playbackAddress(for track: Track) async throws -> PlaybackAddress {
        if track.source == "demo", let url = Bundle.main.url(forResource: track.sourceId, withExtension: "m4a") {
            return PlaybackAddress(url: url, upgradedToHTTPS: false)
        }
        guard let info = track.sourceData, info.source == "wy" else { throw PlayerIssue("无法识别歌曲来源。") }
        guard let runtime else { throw PlayerIssue("请先在「洛雪音源」通过文件或链接导入支持网易云的音源脚本。") }
        return try await runtime.resolve(info)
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

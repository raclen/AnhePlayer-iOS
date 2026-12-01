import Combine
import Foundation

@MainActor
final class SourceLibrary: ObservableObject {
    @Published private(set) var name: String?
    @Published private(set) var busy = false
    @Published private(set) var hasSavedScript = false
    @Published var notice: String?
    private var runtime: LXRuntime?
    private var restored = false

    private struct Saved: Codable { let name, script: String }
    private func location() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("active-source.json")
    }

    func restore() async {
        guard !restored, !busy else { return }; restored = true
        do {
            let url = try location()
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            busy = true; hasSavedScript = true; defer { busy = false }
            let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: url))
            try await activate(saved, persist: false)
        } catch { notice = (error as? PlayerIssue)?.message ?? "已保存的音源无法恢复，可移除后重新导入。" }
    }

    func importFile(_ url: URL) async {
        guard !busy else { return }; busy = true; defer { busy = false }; notice = nil
        do {
            let saved = try await Task.detached(priority: .userInitiated) { () throws -> Saved in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard url.pathExtension.lowercased() == "js" else { throw PlayerIssue("请选择 .js 格式的洛雪音源。") }
                let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
                let limit = 2 * 1024 * 1024
                var data = Data()
                while data.count <= limit {
                    guard let chunk = try handle.read(upToCount: min(65536, limit + 1 - data.count)), !chunk.isEmpty else { break }
                    data.append(chunk)
                }
                guard data.count <= limit, let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw PlayerIssue("音源需为不超过 2 MB 的非空 UTF-8 脚本。")
                }
                let title = annotation("name", text)
                return Saved(name: title.isEmpty ? url.deletingPathExtension().lastPathComponent : title, script: text)
            }.value
            try await activate(saved, persist: true)
        } catch { notice = (error as? PlayerIssue)?.message ?? "无法导入文件；原有音源未更改。" }
    }

    private func activate(_ saved: Saved, persist: Bool) async throws {
        guard let url = Bundle.main.url(forResource: "lx-bridge", withExtension: "js") else { throw PlayerIssue("安装包缺少音源桥。") }
        let candidate = LXRuntime()
        do {
            try await candidate.start(script: saved.script, name: saved.name, bootstrap: String(contentsOf: url, encoding: .utf8))
            if persist { try JSONEncoder().encode(saved).write(to: location(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        } catch { candidate.close(); throw error }
        runtime?.close(); runtime = candidate; name = saved.name; hasSavedScript = true
    }

    func remove() {
        guard !busy else { return }
        do {
            let url = try location()
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            runtime?.close(); runtime = nil; name = nil; hasSavedScript = false; notice = nil
        } catch { notice = "无法移除已保存的音源。" }
    }

    func url(for track: Track) async throws -> URL {
        if track.source == "demo", let url = Bundle.main.url(forResource: track.sourceId, withExtension: "m4a") { return url }
        guard let info = track.sourceData, info.source == "wy" else { throw PlayerIssue("无法识别歌曲来源。") }
        guard let runtime else { throw PlayerIssue("请先在「洛雪音源」导入支持网易云的 .js 文件。") }
        return try await runtime.resolve(info)
    }
}

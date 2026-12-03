import Combine
import Foundation

@MainActor
final class WebDAVSync: ObservableObject {
    @Published private(set) var configuration: WebDAVConfiguration?
    @Published private(set) var operation: String?
    @Published private(set) var message: String?
    @Published private(set) var problem: String?
    @Published private(set) var preview: WebDAVBackup.Preview?
    @Published private(set) var lastSync: Date?

    private let playlists: LocalPlaylists
    private let listening: ListeningLibrary
    private let radio: RadioFavorites
    private var pendingRestore: WebDAVBackup?
    private var subscriptions = Set<AnyCancellable>()
    private var autoTask: Task<Void, Never>?
    private var foreground = false, applying = false, needsLaterSync = false
    private var keychainLoaded = false
    private var wantsPreview = false

    init(playlists: LocalPlaylists, listening: ListeningLibrary, radio: RadioFavorites) {
        self.playlists = playlists; self.listening = listening; self.radio = radio
        loadConfiguration()
        playlists.$lists.removeDuplicates().dropFirst().sink { [weak self] _ in self?.localChanged() }.store(in: &subscriptions)
        listening.backupFavoriteChanges.sink { [weak self] _ in self?.localChanged() }.store(in: &subscriptions)
        radio.$stations.removeDuplicates().dropFirst().sink { [weak self] _ in self?.localChanged() }.store(in: &subscriptions)
    }

    private func loadConfiguration() {
        guard !keychainLoaded else { return }
        report {
            configuration = try WebDAVKeychain.load()
            keychainLoaded = true
        }
    }

    func setForeground(_ active: Bool) {
        guard active != foreground else { return }
        foreground = active
        if active { loadConfiguration(); scheduleAuto() }
        else { autoTask?.cancel(); autoTask = nil }
    }

    @discardableResult func save(address: String, username: String, password: String, autoSync: Bool) -> Bool {
        report {
            let candidate = try draft(address: address, username: username, password: password, autoSync: autoSync)
            try WebDAVKeychain.save(candidate)
            if configuration != candidate { lastSync = nil }
            configuration = candidate; keychainLoaded = true
            discardPreview(schedule: false)
            autoTask?.cancel(); autoTask = nil; needsLaterSync = false
            message = "已保存到本机钥匙串。"
            scheduleAuto()
        }
    }

    @discardableResult func clearConfiguration() -> Bool {
        report {
            try WebDAVKeychain.remove()
            configuration = nil; keychainLoaded = true; lastSync = nil
            autoTask?.cancel(); autoTask = nil; needsLaterSync = false
            discardPreview(schedule: false)
            message = "已清除本机配置，云端备份未删除。"
        }
    }

    func test(address: String, username: String, password: String) {
        guard operation == nil else { return }
        do {
            let candidate = try draft(address: address, username: username, password: password, autoSync: false)
            perform("正在测试连接…") {
                try await WebDAVClient(candidate).check()
                return "WebDAV 连接成功。"
            }
        } catch { show(error) }
    }

    func backup() {
        run("正在备份…") { client in
            let remote = try await client.read()
            let local = try self.snapshot().export()
            if let remote {
                let existing = try WebDAVBackup.decode(remote.data)
                let combined = existing.merging(local)
                guard combined.hasChanges else { return "云端已包含本机可同步的内容。" }
                try await client.write(combined.document.encode(), replacing: remote)
            } else {
                try await client.write(local.encode(), replacing: nil)
            }
            return "备份成功。保留了云端原有条目。"
        }
    }

    func loadPreview() {
        guard operation == nil, preview == nil, configuration != nil else { return }
        wantsPreview = true
        run("正在读取恢复预览…") { client in
            guard let remote = try await client.read() else { throw PlayerIssue("服务器上没有 AnhePlayer 备份。") }
            guard self.wantsPreview else { return "已关闭恢复预览，本机未修改。" }
            let document = try WebDAVBackup.decode(remote.data)
            self.pendingRestore = document; self.preview = document.preview
            return "请选择恢复方式，尚未修改本机。"
        }
    }

    func restore(replacing: Bool) {
        guard let pendingRestore, let preview, !replacing || preview.canReplace else { return }
        report {
            let local = try snapshot()
            try apply(local.importing(pendingRestore, replacing: replacing))
            discardPreview(schedule: false)
            needsLaterSync = false
            message = replacing ? "已按预览覆盖可恢复内容。" : "已将备份追加到本机。"
        }
    }

    func discardPreview(schedule: Bool = true) {
        wantsPreview = false; pendingRestore = nil; preview = nil
        if schedule, needsLaterSync { scheduleAuto() }
    }

    func synchronize() {
        run("正在双向同步…", satisfiesAutoSync: true) { client in
            let remote = try await client.read()
            let local = try self.snapshot(), upload = local.export()
            let status: String
            if let remote {
                let existing = try WebDAVBackup.decode(remote.data)
                let combined = existing.merging(upload)
                let mergedLocal = try local.importing(combined.document, replacing: false)
                if combined.hasChanges { try await client.write(combined.document.encode(), replacing: remote) }
                guard try self.snapshot() == local else {
                    self.needsLaterSync = true
                    throw PlayerIssue("同步期间本机内容有新变更，未覆盖本机，请重新同步。")
                }
                try self.apply(mergedLocal)
                status = combined.hasChanges || mergedLocal != local ? "双向合并同步完成。" : "两端没有需要合并的新内容。"
            } else {
                try await client.write(upload.encode(), replacing: nil)
                status = "已创建云端备份。"
            }
            self.lastSync = .now
            return status
        }
    }

    private func draft(address: String, username: String, password: String, autoSync: Bool) throws -> WebDAVConfiguration {
        if !password.isEmpty { return try .init(address: address, username: username, password: password, autoSync: autoSync) }
        let server = try WebDAVConfiguration.normalizedServer(address)
        guard let configuration, configuration.server == server,
              configuration.username == username.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw PlayerIssue("新地址或账号需要重新输入 WebDAV 密码。")
        }
        return try .init(address: address, username: username, password: configuration.password, autoSync: autoSync)
    }

    private func snapshot() throws -> WebDAVLocalState {
        .init(playlists: try playlists.backupPlaylists(), favorites: try listening.backupFavorites(), stations: try radio.backupStations())
    }

    private func apply(_ state: WebDAVLocalState) throws {
        applying = true; defer { applying = false }
        let writes = [try playlists.prepareBackupWrite(state.playlists), try listening.prepareBackupWrite(state.favorites),
                      try radio.prepareBackupWrite(state.stations)].compactMap { $0 }
        try WebDAVLocalWrite.apply(writes)
    }

    private func localChanged() {
        guard !applying, configuration?.autoSync == true else { return }
        needsLaterSync = true
        scheduleAuto()
    }

    private func scheduleAuto() {
        guard foreground, configuration?.autoSync == true else { return }
        guard operation == nil, preview == nil else { needsLaterSync = true; return }
        autoTask?.cancel()
        autoTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled, self.foreground else { return }
            self.autoTask = nil
            self.synchronize()
        }
    }

    private func run(_ title: String, satisfiesAutoSync: Bool = false, _ work: @escaping @MainActor (WebDAVClient) async throws -> String) {
        guard operation == nil, preview == nil else { return }
        guard let configuration else { problem = "请先保存 WebDAV 配置。"; return }
        perform(title, satisfiesAutoSync: satisfiesAutoSync) { try await work(WebDAVClient(configuration)) }
    }

    private func perform(_ title: String, satisfiesAutoSync: Bool = false, _ work: @escaping @MainActor () async throws -> String) {
        guard operation == nil else { return }
        needsLaterSync = !satisfiesAutoSync && (needsLaterSync || autoTask != nil)
        autoTask?.cancel(); autoTask = nil
        operation = title; message = nil; problem = nil
        AppDiagnostics.shared.record(.backup, .start)
        Task {
            defer {
                operation = nil
                if needsLaterSync { scheduleAuto() }
            }
            do {
                message = try await work()
                AppDiagnostics.shared.record(.backup, .success)
            } catch {
                AppDiagnostics.shared.record(.backup, .failure)
                show(error)
            }
        }
    }

    @discardableResult private func report(_ work: () throws -> Void) -> Bool {
        guard operation == nil else { return false }
        message = nil; problem = nil
        do { try work(); return true }
        catch { show(error); return false }
    }

    private func show(_ error: Error) {
        message = nil
        let code = (error as? URLError)?.code
        if let issue = error as? PlayerIssue { problem = issue.message }
        else if code == .serverCertificateUntrusted || code == .secureConnectionFailed { problem = "WebDAV TLS 验证失败。请检查服务器证书。" }
        else if code != nil { problem = "无法连接 WebDAV，请检查网络和服务地址后重试。" }
        else { problem = "无法完成 WebDAV 操作，请检查备份或本机存储后重试。" }
    }
}

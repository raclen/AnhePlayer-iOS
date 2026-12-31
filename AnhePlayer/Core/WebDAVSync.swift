import Combine
import Foundation

@MainActor
final class WebDAVSync: ObservableObject {
    @Published private(set) var configuration: WebDAVConfiguration?
    @Published private(set) var operation: String?
    @Published private(set) var message: String?
    @Published private(set) var problem: String?
    @Published private(set) var preview: WebDAVRestorePreview?
    @Published private(set) var lastSync: Date?
    @Published private(set) var content: WebDAVContentOptions
    @Published private(set) var companionSummary: WebDAVCompanionSummary?

    private let playlists: LocalPlaylists
    private let listening: ListeningLibrary
    private let radio: RadioFavorites
    private let onlineFavorites: OnlinePlaylistFavorites?
    private let sourceStore: (any WebDAVCompanionSourceStore)?
    private let preferences: UserDefaults
    private let baselines: WebDAVCompanionBaselines
    private var pendingRestore: WebDAVBackup?
    private var pendingCompanion: WebDAVCompanion.Document?
    private var pendingTarget: WebDAVClient.Target?
    private var previewContent: WebDAVContentOptions?
    private var subscriptions = Set<AnyCancellable>()
    private var autoTask: Task<Void, Never>?
    private var foreground = false, applying = false, needsLaterSync = false
    private var keychainLoaded = false
    private var wantsPreview = false

    init(playlists: LocalPlaylists, listening: ListeningLibrary, radio: RadioFavorites,
         onlineFavorites: OnlinePlaylistFavorites? = nil, sourceStore: (any WebDAVCompanionSourceStore)? = nil,
         preferences: UserDefaults = .standard, baselines: WebDAVCompanionBaselines? = nil) {
        self.playlists = playlists; self.listening = listening; self.radio = radio
        self.onlineFavorites = onlineFavorites; self.sourceStore = sourceStore
        self.preferences = preferences; self.baselines = baselines ?? WebDAVCompanionBaselines()
        self.content = WebDAVContentOptions.load(preferences)
        loadConfiguration()
        playlists.$lists.removeDuplicates().dropFirst().sink { [weak self] _ in self?.localChanged() }.store(in: &subscriptions)
        listening.backupFavoriteChanges.sink { [weak self] _ in self?.localChanged() }.store(in: &subscriptions)
        radio.$stations.removeDuplicates().dropFirst().sink { [weak self] _ in self?.localChanged() }.store(in: &subscriptions)
        onlineFavorites?.$items.removeDuplicates().dropFirst().sink { [weak self] _ in self?.localChanged() }.store(in: &subscriptions)
        sourceStore?.companionChanges.sink { [weak self] _ in self?.localChanged() }.store(in: &subscriptions)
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

    @discardableResult func save(address: String, username: String, password: String, autoSync: Bool,
                                 content selection: WebDAVContentOptions? = nil) -> Bool {
        report {
            let candidate = try draft(address: address, username: username, password: password, autoSync: autoSync)
            let selection = selection ?? content
            guard !selection.isEmpty else { throw PlayerIssue("请至少开启一项同步内容。") }
            // 重新开启分区先取并集，不能把关闭期间的本机缺失误当删除。
            let keeping = Set(WebDAVCompanion.Section.allCases.filter {
                selection.enabled.contains($0) && content.enabled.contains($0)
            }.map(\.rawValue))
            try WebDAVLocalWrite.apply([baselines.prepareClearingDisabledSections(for: candidate, keeping: keeping)])
            try WebDAVKeychain.save(candidate)
            try selection.save(preferences); content = selection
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
            companionSummary = nil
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
            let target = try await client.prepareForWriting()
            let companion = try await self.companionPlan(client, target: target, backupOnly: true)
            if self.content.songs {
                let remote = try await client.read(from: target)
                let local = try self.snapshot().export()
                if let remote {
                    let existing = try WebDAVBackup.decode(remote.data)
                    let combined = existing.merging(local)
                    if combined.hasChanges { try await client.write(combined.document.encode(), replacing: remote, to: target) }
                } else { try await client.write(local.encode(), replacing: nil, to: target) }
            }
            if let companion, companion.plan.needsUpload {
                try await client.write(companion.plan.document.encode(), replacing: companion.remote, resource: .companion, to: target)
            }
            // 单向备份没有应用云端并集，绝不推进用于判断删除的基线。
            self.companionSummary = companion?.plan.summary
            return "备份成功，保留了云端原有条目；未推进扩展删除基线。"
        }
    }

    func loadPreview() {
        guard operation == nil, preview == nil, configuration != nil else { return }
        wantsPreview = true
        run("正在读取恢复预览…") { client in
            let target = try await client.resolveForReading()
            let remote: WebDAVClient.RemoteFile?
            let extended: WebDAVClient.RemoteFile?
            if let target {
                remote = self.content.songs ? try await client.read(from: target) : nil
                extended = self.content.enabled.isEmpty ? nil : try await client.read(resource: .companion, from: target)
            } else {
                remote = nil; extended = nil
            }
            guard self.wantsPreview else { return "已关闭恢复预览，本机未修改。" }
            let document = try remote.map { try WebDAVBackup.decode($0.data) }
            let companion = try extended.map { try WebDAVCompanion.Document(data: $0.data) }
            guard document != nil || companion != nil else { throw PlayerIssue("服务器上没有已选内容的 AnhePlayer 备份。") }
            let selected = Dictionary(uniqueKeysWithValues: self.content.enabled.map { ($0, [WebDAVCompanion.Entry]()) })
            let plan = try WebDAVCompanion.restorePlan(document: companion, local: selected, replacing: true)
            guard document != nil || !plan.summary.sections.isEmpty else {
                throw PlayerIssue("云端没有已选扩展分区，本机内容不会被清空。")
            }
            self.pendingRestore = document; self.pendingCompanion = companion; self.pendingTarget = target; self.previewContent = self.content
            self.preview = .init(backup: document?.preview, companion: plan.summary)
            return "请选择恢复方式，尚未修改本机。"
        }
    }

    func restore(replacing: Bool) {
        guard let preview, let configuration, let target = pendingTarget, !replacing || preview.canReplace, operation == nil,
              previewContent == content else { return }
        let backup = pendingRestore, companion = pendingCompanion
        perform("正在验证并恢复…") {
            let local = backup != nil ? try self.snapshot() : nil
            let sections = try self.content.enabled.filter { try companion?.items($0) != nil }
            let extendedLocal = try self.companionSnapshot(sections: sections)
            let plan = try WebDAVCompanion.restorePlan(document: companion, local: extendedLocal, replacing: replacing)
            guard !replacing || plan.summary.skipped == 0 else { throw PlayerIssue("存在未识别的扩展条目，不能覆盖本机；请使用合并恢复。") }
            var writes = try await self.companionWrites(plan.targets)
            if let backup, let local { writes += try self.localWrites(local.importing(backup, replacing: replacing)) }
            var bases = try self.baselines.sections(for: target, username: configuration.username)
            // 单向恢复不等于两端达成一致，下次同步必须先并集。
            for section in plan.targets.keys { bases.removeValue(forKey: section.rawValue) }
            if !plan.targets.isEmpty { writes.append(try self.baselines.prepareWrite(bases, for: target, username: configuration.username)) }
            let oldUnchanged = try local.map { try self.snapshot() == $0 } ?? true
            guard oldUnchanged, self.sameCompanion(extendedLocal, try self.companionSnapshot(sections: sections)) else {
                throw PlayerIssue("验证期间本机内容有新变更，请重新读取预览；未覆盖本机。")
            }
            try self.applyWrites(writes)
            self.companionSummary = plan.summary
            self.discardPreview(schedule: false); self.needsLaterSync = false
            return replacing ? "已按预览覆盖已选可恢复内容；恢复的音源未自动启用。" : "已追加已选内容；恢复的音源未自动启用。"
        }
    }

    func discardPreview(schedule: Bool = true) {
        wantsPreview = false; pendingRestore = nil; pendingCompanion = nil; pendingTarget = nil; preview = nil; previewContent = nil
        if schedule, needsLaterSync { scheduleAuto() }
    }

    func synchronize() {
        run("正在双向同步…", satisfiesAutoSync: true) { client in
            let target = try await client.prepareForWriting()
            let companion = try await self.companionPlan(client, target: target, backupOnly: false)
            let writes = try await self.companionWrites(companion?.plan.targets ?? [:])
            var status = "已完成所选扩展内容同步。"
            if self.content.songs { status = try await self.synchronizeSongs(client, target: target) }
            if let companion {
                if companion.plan.needsUpload {
                    try await client.write(companion.plan.document.encode(), replacing: companion.remote, resource: .companion, to: target)
                }
                guard self.sameCompanion(companion.local, try self.companionSnapshot()) else {
                    self.needsLaterSync = true
                    throw PlayerIssue("同步期间本机扩展内容有新变更，未覆盖本机或推进基线，请重新同步。")
                }
                guard let configuration = self.configuration else { throw PlayerIssue("WebDAV 配置已失效。") }
                let baseline = try self.baselines.prepareWrite(companion.plan.bases, for: target, username: configuration.username)
                try self.applyWrites(writes + [baseline])
                self.companionSummary = companion.plan.summary
            }
            self.lastSync = .now
            if companion != nil { return self.content.songs ? "歌曲备份与所选扩展内容同步完成。" : "所选扩展内容同步完成。" }
            return status
        }
    }

    // 保持旧文件双向并集、不传播删除的行为，不复用扩展三路合并。
    private func synchronizeSongs(_ client: WebDAVClient, target: WebDAVClient.Target) async throws -> String {
        let remote = try await client.read(from: target)
        let local = try self.snapshot(), upload = local.export()
        let status: String
        if let remote {
            let existing = try WebDAVBackup.decode(remote.data)
            let combined = existing.merging(upload)
            let mergedLocal = try local.importing(combined.document, replacing: false)
            if combined.hasChanges { try await client.write(combined.document.encode(), replacing: remote, to: target) }
            guard try self.snapshot() == local else {
                self.needsLaterSync = true
                throw PlayerIssue("同步期间本机内容有新变更，未覆盖本机，请重新同步。")
            }
            try self.apply(mergedLocal)
            status = combined.hasChanges || mergedLocal != local ? "双向合并同步完成。" : "两端没有需要合并的新内容。"
        } else {
            try await client.write(upload.encode(), replacing: nil, to: target)
            status = "已创建云端备份。"
        }
        return status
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
        try applyWrites(localWrites(state))
    }

    private func localWrites(_ state: WebDAVLocalState) throws -> [WebDAVLocalWrite] {
        [try playlists.prepareBackupWrite(state.playlists), try listening.prepareBackupWrite(state.favorites),
                      try radio.prepareBackupWrite(state.stations)].compactMap { $0 }
    }

    private func applyWrites(_ writes: [WebDAVLocalWrite]) throws {
        applying = true; defer { applying = false }
        try WebDAVLocalWrite.apply(writes)
    }

    private struct CompanionOperation {
        let remote: WebDAVClient.RemoteFile?
        let local: [WebDAVCompanion.Section: [WebDAVCompanion.Entry]]
        let plan: WebDAVCompanion.Plan
    }

    private func companionPlan(_ client: WebDAVClient, target: WebDAVClient.Target, backupOnly: Bool) async throws -> CompanionOperation? {
        guard !content.enabled.isEmpty else { return nil }
        let remote = try await client.read(resource: .companion, from: target)
        let document = try remote.map { try WebDAVCompanion.Document(data: $0.data) }
        let local = try companionSnapshot()
        guard let configuration else { throw PlayerIssue("WebDAV 配置已失效。") }
        let bases = try baselines.sections(for: target, username: configuration.username)
        let plan = try WebDAVCompanion.plan(document: document, local: local, bases: bases, backupOnly: backupOnly)
        // 在任何远端写入前检查编码及总大小，不能上传一半才发现扩展超限。
        _ = try plan.document.encode()
        return .init(remote: remote, local: local, plan: plan)
    }

    private func companionSnapshot(sections: [WebDAVCompanion.Section]? = nil) throws -> [WebDAVCompanion.Section: [WebDAVCompanion.Entry]] {
        var result: [WebDAVCompanion.Section: [WebDAVCompanion.Entry]] = [:]
        for section in sections ?? content.enabled {
            let parsed: WebDAVCompanion.Parsed
            switch section {
            case .domesticRadio:
                parsed = WebDAVCompanion.parse(WebDAVCompanion.radioRecords(try radio.companionStations()), section: section)
            case .onlinePlaylists:
                guard let onlineFavorites else { throw PlayerIssue("在线歌单收藏同步尚未接入本机存储，未上传空列表。") }
                parsed = WebDAVCompanion.parse(WebDAVCompanion.playlistRecords(try onlineFavorites.companionFavorites()), section: section)
            case .lxSources:
                guard let sourceStore else { throw PlayerIssue("音源同步尚未接入验证与存储接口，未上传空列表。") }
                let entries = try sourceStore.companionSnapshot()
                parsed = WebDAVCompanion.parse(entries.map(\.value), section: section)
                guard parsed.fingerprints == WebDAVCompanion.fingerprints(entries) else { throw PlayerIssue("本机音源同步身份校验失败。") }
            }
            guard parsed.passthrough.isEmpty else { throw PlayerIssue("本机扩展内容存在不支持的条目，已停止同步避免丢失数据。") }
            try WebDAVCompanion.validateCount(parsed.entries, section: section)
            result[section] = parsed.entries
        }
        return result
    }

    private func sameCompanion(_ first: [WebDAVCompanion.Section: [WebDAVCompanion.Entry]],
                               _ second: [WebDAVCompanion.Section: [WebDAVCompanion.Entry]]) -> Bool {
        first.mapValues(WebDAVCompanion.fingerprints) == second.mapValues(WebDAVCompanion.fingerprints)
    }

    private func companionWrites(_ targets: [WebDAVCompanion.Section: [WebDAVCompanion.Entry]]) async throws -> [WebDAVLocalWrite] {
        var writes: [WebDAVLocalWrite] = []
        if let entries = targets[.lxSources] {
            guard let sourceStore else { throw PlayerIssue("音源同步验证接口未接入。") }
            if let write = try await sourceStore.prepareCompanionWrite(entries) { writes.append(write) }
        }
        if let entries = targets[.domesticRadio] {
            let values = entries.compactMap(WebDAVCompanion.station)
            guard values.count == entries.count else { throw PlayerIssue("国内电台恢复校验失败。") }
            if let write = try radio.prepareCompanionWrite(values) { writes.append(write) }
        }
        if let entries = targets[.onlinePlaylists] {
            guard let onlineFavorites else { throw PlayerIssue("在线歌单同步存储未接入。") }
            let values = entries.compactMap(WebDAVCompanion.onlinePlaylist)
            guard values.count == entries.count else { throw PlayerIssue("在线歌单恢复校验失败。") }
            if let write = try onlineFavorites.prepareCompanionWrite(values) { writes.append(write) }
        }
        return writes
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
        guard !content.isEmpty else { problem = "请至少开启一项同步内容。"; return }
        perform(title, satisfiesAutoSync: satisfiesAutoSync) { try await work(WebDAVClient(configuration)) }
    }

    private func perform(_ title: String, satisfiesAutoSync: Bool = false, _ work: @escaping @MainActor () async throws -> String) {
        guard operation == nil else { return }
        needsLaterSync = !satisfiesAutoSync && (needsLaterSync || autoTask != nil)
        autoTask?.cancel(); autoTask = nil
        operation = title; message = nil; problem = nil; companionSummary = nil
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

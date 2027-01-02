import Combine
import CryptoKit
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
final class SourceLibrary: ObservableObject, WebDAVCompanionSourceStore {
    @Published private(set) var name: String?
    @Published private var store = Store()
    @Published private(set) var unreadableStore = false
    @Published private(set) var activity: Activity?
    @Published private(set) var feedback: Feedback?
    @Published private(set) var preferredQuality: PlaybackQuality
    @Published private(set) var downloadQuality: PlaybackQuality
    var busy: Bool { activity != nil }
    var activeID: UUID? { name == nil ? nil : store.activeID }
    @Published private(set) var defaultRevision = 0
    @Published private(set) var updateAlerts: [UUID: UpdateAlert] = [:]
    @Published private(set) var pendingUpdateQueue: [UpdateAlert] = []
    var savedSources: [SourceSummary] {
        store.entries.map { SourceSummary(id: $0.id, name: $0.source.name, version: annotation("version", $0.source.script)) }
    }
    private final class RuntimeSlot {
        let id = UUID()
        let fingerprint: String
        let sourceID: UUID
        let name: String
        let script: String
        var runtime: LXRuntime?
        var preparing: Task<LXRuntime, Error>?
        var owners = Set<UUID>()
        var removed = false

        init(sourceID: UUID, source: SourceScript) {
            self.sourceID = sourceID; self.name = source.name; self.script = source.script
            fingerprint = source.fingerprint
        }
    }

    // currentSlots 只指向每个脚本 ID 的当前版本；slots 保留被删除或换指纹的旧代，供在途 lease 继续使用。
    private var currentSlots: [UUID: RuntimeSlot] = [:]
    private var slots: [UUID: RuntimeSlot] = [:]
    private var restored = false
    private var restoration: Task<Void, Never>?
    private let storageURL: URL?
    private let bridgeURL: URL?
    private let downloadSession: URLSession
    private let preferences: UserDefaults
    private let downloadSearch: DownloadSourceMatcher.Search
    private static let qualityKey = "preferred-playback-quality"
    private static let downloadQualityKey = "preferred-download-quality"
    private static let dismissedUpdateAlertsKey = "dismissed-source-update-alerts"
    private static let maximumSources = 20

    struct UpdateAlert: Identifiable, Equatable {
        let sourceID: UUID
        let sourceName: String
        let currentVersion: String
        let log: String
        let updateURL: URL?
        var id: UUID { sourceID }
        // 仅持久化摘要，避免更新日志或带查询参数的更新链接原样落入偏好设置。
        var fingerprint: String {
            let raw = "\(log)\n\(updateURL?.absoluteString ?? "")"
            return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    struct SourceSummary: Identifiable {
        let id: UUID
        let name, version: String
    }

    struct SourceDescriptor: Equatable, Sendable {
        let id: UUID
        let name: String
        let fingerprint: String
    }

    struct SourceLease: Equatable, Sendable {
        fileprivate let sourceID: UUID
        fileprivate let slotID: UUID
        fileprivate let fingerprint: String
        fileprivate let ownerID: UUID
        fileprivate let name: String
        fileprivate let script: String
        fileprivate let defaultRevision: Int
    }

    struct PlaybackRoute: Sendable {
        let address: PlaybackAddress
        let sourceID: UUID
        let sourceName: String
        let fingerprint: String
        let defaultRevision: Int
    }

    private struct Entry: Codable {
        let id: UUID
        let source: SourceScript
        var companionVersion: String? = nil
        var companionAddedAt: Int64? = nil
        var companionURL: String? = nil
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
        case replaced
        case switched
        case failure(String)
    }

    init(storageURL: URL? = nil, bridgeURL: URL? = Bundle.main.url(forResource: "lx-bridge", withExtension: "js"),
         downloadSession: URLSession = Web.sourceDownloads, preferences: UserDefaults = .standard,
         downloadSearch: @escaping DownloadSourceMatcher.Search = { query, target in
             try await target.search(query, offset: 0).tracks
         }) {
        self.storageURL = storageURL
        self.bridgeURL = bridgeURL
        self.downloadSession = downloadSession
        self.preferences = preferences
        self.downloadSearch = downloadSearch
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
        defaultRevision &+= 1
        guard let entry = saved.entries.first(where: { $0.id == saved.activeID }) else { return }
        activity = .validating; defer { activity = nil }
        do {
            _ = try await ensureRuntime(for: entry.id, source: entry.source)
            name = entry.source.name
        } catch { reportFailure((error as? PlayerIssue)?.message ?? "已保存的音源无法恢复，可移除后重新导入。", reason: .classify(error)) }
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

    func replaceFile(_ url: URL, targetID: UUID) async -> Result<SourceSummary, PlayerIssue> {
        await replaceScript(targetID: targetID, initialActivity: .reading) {
            try await Task.detached(priority: .userInitiated) { try SourceScript.read(from: url) }.value
        }
    }

    private func replaceScript(targetID: UUID, initialActivity: Activity, load: () async throws -> SourceScript) async -> Result<SourceSummary, PlayerIssue> {
        await restore()
        guard !busy else {
            let issue = PlayerIssue("当前正在处理另一个音源，请稍后重试。")
            reportFailure(issue.message); return .failure(issue)
        }
        guard !unreadableStore else {
            let issue = PlayerIssue("音源列表不可读取，请先处理损坏的音源数据。")
            reportFailure(issue.message); return .failure(issue)
        }
        guard let targetIndex = store.entries.firstIndex(where: { $0.id == targetID }) else {
            let issue = PlayerIssue("未找到要替换的音源。")
            reportFailure(issue.message); return .failure(issue)
        }

        defaultRevision &+= 1
        feedback = nil; activity = initialActivity; defer { activity = nil }
        AppDiagnostics.shared.record(.source, initialActivity == .reading ? .importFile : .importLink)
        do {
            let saved = try await load()
            let currentEntry = store.entries[targetIndex]
            guard saved.script != currentEntry.source.script else {
                throw PlayerIssue("所选脚本与当前版本相同，无需替换。")
            }
            guard !store.entries.contains(where: { $0.id != targetID && $0.source.script == saved.script }) else {
                throw PlayerIssue("该版本的音源已存在，请先移除重复项。")
            }

            activity = .validating
            AppDiagnostics.shared.record(.source, .activate)
            let candidate = try await prepare(saved, sourceID: targetID)
            var updated = store
            updated.entries[targetIndex] = Entry(id: targetID, source: saved)

            do {
                try persist(updated)
            } catch {
                candidate.close()
                throw error
            }

            let slot = RuntimeSlot(sourceID: targetID, source: saved)
            slot.runtime = candidate
            if let oldSlot = currentSlots.removeValue(forKey: targetID) {
                oldSlot.removed = true
                if oldSlot.owners.isEmpty {
                    oldSlot.runtime?.close(); oldSlot.runtime = nil; slots[oldSlot.id] = nil
                }
            }
            currentSlots[targetID] = slot
            slots[slot.id] = slot
            if updated.activeID == targetID {
                name = saved.name
            }
            clearUpdateAlert(for: targetID)
            setUpdateAlertDismissed(sourceID: targetID, fingerprint: nil)
            feedback = .replaced
            AppDiagnostics.shared.record(.source, .success)
            return .success(SourceSummary(id: targetID, name: saved.name, version: annotation("version", saved.script)))
        } catch {
            let issue = (error as? PlayerIssue) ?? PlayerIssue("无法替换音源；原有音源未更改。")
            reportFailure(issue.message, reason: .classify(error))
            return .failure(issue)
        }
    }

    private func importScript(_ initialActivity: Activity, load: () async throws -> SourceScript) async {
        await restore()
        guard !busy else { reportFailure("当前正在处理另一个音源，请稍后重试。"); return }
        guard !unreadableStore else { reportFailure("音源列表不可读取，请先处理损坏的音源数据。"); return }
        defaultRevision &+= 1
        feedback = nil; activity = initialActivity; defer { activity = nil }
        AppDiagnostics.shared.record(.source, initialActivity == .reading ? .importFile : .importLink)
        do {
            let saved = try await load()
            var updated = store
            let entry: Entry
            if let existing = store.entries.first(where: { $0.source.script == saved.script }) {
                entry = existing
            } else {
                guard updated.entries.count < Self.maximumSources else { throw PlayerIssue("最多保存 20 个音源，请先移除一个旧音源。") }
                entry = Entry(id: UUID(), source: saved)
                updated.entries.insert(entry, at: 0)
            }
            updated.activeID = entry.id
            activity = .validating
            AppDiagnostics.shared.record(.source, .activate)
            try await activate(entry.source, saving: updated)
            feedback = .imported
            AppDiagnostics.shared.record(.source, .success)
        } catch { reportFailure((error as? PlayerIssue)?.message ?? "无法保存音源；原有音源未更改。", reason: .classify(error)) }
    }

    func reportFailure(_ message: String, reason: DiagnosticCode = .unknown) {
        AppDiagnostics.shared.record(.source, .failure, reason: reason)
        feedback = .failure(message)
    }

    private func prepare(_ saved: SourceScript, sourceID: UUID? = nil) async throws -> LXRuntime {
        guard let bridgeURL else { throw PlayerIssue("安装包缺少音源桥。") }
        let candidate = LXRuntime()
        do {
            try await candidate.start(script: saved.script, name: saved.name, bootstrap: String(contentsOf: bridgeURL, encoding: .utf8)) { [weak self] log, url in
                guard let sourceID else { return }
                Task { @MainActor [weak self] in
                    self?.recordUpdateAlert(sourceID: sourceID, source: saved, log: log, updateURL: url)
                }
            }
            return candidate
        } catch { candidate.close(); throw error }
    }

    private func recordUpdateAlert(sourceID: UUID, source: SourceScript, log: String, updateURL: URL?) {
        let entry = store.entries.first(where: { $0.id == sourceID })
        let matchesStored = entry?.source.fingerprint == source.fingerprint
        let matchesCurrentSlot = currentSlots[sourceID]?.fingerprint == source.fingerprint
        guard matchesStored || matchesCurrentSlot else { return }
        let alert = UpdateAlert(
            sourceID: sourceID,
            sourceName: entry?.source.name ?? source.name,
            currentVersion: annotation("version", source.script),
            log: log,
            updateURL: updateURL
        )
        updateAlerts[sourceID] = alert
        let isActive = store.activeID == sourceID || (!matchesStored && matchesCurrentSlot)
        if isActive, !isUpdateAlertDismissed(alert),
           !pendingUpdateQueue.contains(where: { $0.sourceID == sourceID }) {
            pendingUpdateQueue.append(alert)
        }
    }

    func dismissUpdatePrompt(_ sourceID: UUID) {
        pendingUpdateQueue.removeAll { $0.sourceID == sourceID }
    }

    private func clearUpdateAlert(for sourceID: UUID) {
        updateAlerts.removeValue(forKey: sourceID)
        dismissUpdatePrompt(sourceID)
    }

    func isUpdateAlertDismissed(_ alert: UpdateAlert) -> Bool {
        let map = preferences.dictionary(forKey: Self.dismissedUpdateAlertsKey) as? [String: String] ?? [:]
        return map[alert.sourceID.uuidString] == alert.fingerprint
    }

    func setUpdateAlertDismissed(_ alert: UpdateAlert, dismissed: Bool) {
        setUpdateAlertDismissed(sourceID: alert.sourceID, fingerprint: dismissed ? alert.fingerprint : nil)
    }

    private func setUpdateAlertDismissed(sourceID: UUID, fingerprint: String?) {
        var map = preferences.dictionary(forKey: Self.dismissedUpdateAlertsKey) as? [String: String] ?? [:]
        if let fingerprint {
            map[sourceID.uuidString] = fingerprint
        } else {
            map.removeValue(forKey: sourceID.uuidString)
        }
        if map.isEmpty {
            preferences.removeObject(forKey: Self.dismissedUpdateAlertsKey)
        } else {
            preferences.set(map, forKey: Self.dismissedUpdateAlertsKey)
        }
    }

    private func ensureRuntime(for id: UUID, source: SourceScript) async throws -> RuntimeSlot {
        if let current = currentSlots[id], current.fingerprint == source.fingerprint, !current.removed {
            return try await ensureRuntime(in: current, source: source)
        }
        let slot = RuntimeSlot(sourceID: id, source: source)
        currentSlots[id] = slot; slots[slot.id] = slot
        return try await ensureRuntime(in: slot, source: source)
    }

    private func ensureRuntime(in slot: RuntimeSlot, source: SourceScript) async throws -> RuntimeSlot {
        if let runtime = slot.runtime { return slot }
        if let preparing = slot.preparing {
            let runtime = try await preparing.value
            if slot.removed && slot.owners.isEmpty {
                runtime.close(); throw CancellationError()
            }
            slot.runtime = runtime
            slot.preparing = nil
            return slot
        }
        let task = Task { try await self.prepare(source, sourceID: slot.sourceID) }
        slot.preparing = task
        do {
            let runtime = try await task.value
            if slot.removed && slot.owners.isEmpty {
                runtime.close(); throw CancellationError()
            }
            slot.runtime = runtime
            slot.preparing = nil
            return slot
        } catch {
            slot.preparing = nil
            if slot.owners.isEmpty {
                if currentSlots[slot.sourceID]?.id == slot.id { currentSlots[slot.sourceID] = nil }
                slots[slot.id] = nil
            }
            throw error
        }
    }

    private func sourceEntry(_ id: UUID) -> Entry? {
        store.entries.first { $0.id == id }
    }

    func sourceDescriptors() -> [SourceDescriptor] {
        let ordered = store.activeID.flatMap { active in
            store.entries.first { $0.id == active }.map { [$0] } ?? []
        } ?? []
        let rest = store.entries.filter { $0.id != store.activeID }
        return (ordered + rest).map { .init(id: $0.id, name: $0.source.name, fingerprint: $0.source.fingerprint) }
    }

    func sourceDescriptor(for id: UUID) -> SourceDescriptor? {
        sourceDescriptors().first { $0.id == id }
    }

    func reserveLease(for id: UUID? = nil) -> SourceLease? {
        guard let id = id ?? store.activeID, let entry = sourceEntry(id) else { return nil }
        let slot: RuntimeSlot
        if let current = currentSlots[id], current.fingerprint == entry.source.fingerprint, !current.removed { slot = current }
        else {
            slot = RuntimeSlot(sourceID: id, source: entry.source)
            currentSlots[id] = slot; slots[slot.id] = slot
        }
        let lease = SourceLease(sourceID: id, slotID: slot.id, fingerprint: entry.source.fingerprint, ownerID: UUID(),
                                name: entry.source.name, script: entry.source.script, defaultRevision: defaultRevision)
        slot.owners.insert(lease.ownerID)
        return lease
    }

    func release(_ lease: SourceLease) {
        guard let slot = slots[lease.slotID], slot.fingerprint == lease.fingerprint else { return }
        slot.owners.remove(lease.ownerID)
        if slot.removed, slot.owners.isEmpty {
            slot.preparing?.cancel(); slot.preparing = nil
            slot.runtime?.close(); slot.runtime = nil
            slots[slot.id] = nil
        }
    }

    private func runtime(for lease: SourceLease) async throws -> RuntimeSlot {
        guard let slot = slots[lease.slotID], slot.fingerprint == lease.fingerprint,
              slot.owners.contains(lease.ownerID) else { throw PlayerIssue("音源调用已失效。") }
        let source = SourceScript(name: lease.name, script: lease.script)
        _ = try await ensureRuntime(in: slot, source: source)
        slot.owners.insert(lease.ownerID)
        return slot
    }

    func supportedPlatforms(for lease: SourceLease, timeout: TimeInterval = 15) async throws -> [MusicPlatform] {
        let slot = try await withTimeout(timeout) { try await self.runtime(for: lease) }
        return MusicPlatform.allCases.filter { slot.runtime?.supportedPlatforms.contains($0) == true }
    }

    func supportedPlatforms(for sourceID: UUID, timeout: TimeInterval = 15) async throws -> [MusicPlatform] {
        guard let lease = reserveLease(for: sourceID) else { throw PlayerIssue("已保存的音源不存在。") }
        defer { release(lease) }
        return try await supportedPlatforms(for: lease, timeout: timeout)
    }

    func promoteDefault(sourceID: UUID, fingerprint: String, expectedRevision: Int) -> Bool {
        guard !busy, defaultRevision == expectedRevision,
              let entry = sourceEntry(sourceID), entry.source.fingerprint == fingerprint else { return false }
        guard store.activeID != sourceID else { return true }
        var updated = store; updated.activeID = sourceID
        do {
            try persist(updated)
            name = entry.source.name
            defaultRevision &+= 1
            return true
        } catch { return false }
    }

    func containsSource(_ sourceID: UUID, fingerprint: String) -> Bool {
        sourceEntry(sourceID)?.source.fingerprint == fingerprint
    }

    private func persist(_ updated: Store) throws {
        try JSONEncoder().encode(updated).write(to: location(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        store = updated
    }

    var companionChanges: AnyPublisher<Void, Never> {
        $store.map { $0.entries.map { [$0.id.uuidString, $0.source.name, $0.source.fingerprint, $0.companionVersion ?? "", $0.companionURL ?? ""].joined(separator: "\u{0}") } }
            .removeDuplicates().dropFirst().map { _ -> Void in }.eraseToAnyPublisher()
    }

    private func companionEntries(_ entries: [Entry]) throws -> [WebDAVCompanion.Entry] {
        let rows: [WebDAVCompanion.Row] = entries.map { entry in
            var row: WebDAVCompanion.Row = ["name": entry.source.name, "script": entry.source.script,
                                            "addedAt": entry.companionAddedAt ?? 0]
            let version = entry.companionVersion ?? annotation("version", entry.source.script)
            if !version.isEmpty { row["version"] = version }
            if let url = WebDAVCompanion.cleanUpdateURL(entry.companionURL) { row["url"] = url }
            return row
        }
        let parsed = WebDAVCompanion.parse(rows, section: .lxSources)
        guard parsed.passthrough.isEmpty, parsed.entries.count == entries.count else {
            throw PlayerIssue("音源名称或内容不适合同步，或存在同名重复音源；请先整理音源列表。")
        }
        try WebDAVCompanion.validateCount(parsed.entries, section: .lxSources)
        return parsed.entries
    }

    func companionSnapshot() throws -> [WebDAVCompanion.Entry] {
        guard restored, !unreadableStore else { throw PlayerIssue("音源列表尚未完整读取，请稍后同步。") }
        return try companionEntries(store.entries)
    }

    func prepareCompanionWrite(_ entries: [WebDAVCompanion.Entry]) async throws -> WebDAVLocalWrite? {
        await restore()
        guard !busy, !unreadableStore else { throw PlayerIssue("音源正在处理或无法读取，请稍后同步。") }
        try WebDAVCompanion.validateCount(entries, section: .lxSources)
        let current = try companionSnapshot()
        let existing = Dictionary(uniqueKeysWithValues: zip(current.map(\.key), store.entries))
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let original = try encoder.encode(store), revision = defaultRevision, previousName = name
        var updated = Store(entries: [], activeID: store.activeID)
        // 独立候选验证不占用人工操作的 busy 锁；手动导入/换源/删除递增 revision 后使旧写入作废。
        for entry in entries {
            try Task.checkCancellation()
            guard let title = entry.value["name"] as? String, let script = entry.value["script"] as? String else {
                throw PlayerIssue("云端音源缺少名称或脚本，未应用恢复。")
            }
            let source = try SourceScript.synchronized(name: title, script: script)
            let old = existing[entry.key]
            if old?.source.fingerprint != source.fingerprint {
                // 使用隔离候选验证，不接入 currentSlots，不获取播放地址，不自动启用。
                let candidate = try await prepare(source)
                candidate.close()
            }
            updated.entries.append(.init(id: old?.id ?? UUID(), source: source,
                                         companionVersion: (entry.value["version"] as? String) ?? "",
                                         companionAddedAt: WebDAVCompanion.integer(entry.value["addedAt"]),
                                         companionURL: WebDAVCompanion.cleanUpdateURL(entry.value["url"] as? String)))
        }
        let rebuilt = try companionEntries(updated.entries)
        guard rebuilt.map(\.key) == entries.map(\.key), WebDAVCompanion.fingerprints(rebuilt) == WebDAVCompanion.fingerprints(entries) else {
            throw PlayerIssue("云端音源身份无法安全转换，未保存或启用任何音源。")
        }
        if let active = updated.activeID,
           !updated.entries.contains(where: { entry in entry.id == active && store.entries.first(where: { $0.id == active })?.source.fingerprint == entry.source.fingerprint }) {
            updated.activeID = nil
        }
        guard defaultRevision == revision, try encoder.encode(store) == original else {
            throw PlayerIssue("音源验证期间本机列表有新变更，请重新同步。")
        }
        let data = try encoder.encode(updated)
        guard data != original else { return nil }
        let committed = updated
        return try WebDAVLocalWrite(url: location(), data: data, validate: { [weak self] in
            guard let self, self.defaultRevision == revision, try encoder.encode(self.store) == original else {
                throw PlayerIssue("同步期间已手动切换或修改音源，未覆盖本机列表。")
            }
        }) { [weak self] in
            guard let self else { return }
            let obsolete = self.store.entries.filter { old in
                !committed.entries.contains { $0.id == old.id && $0.source.fingerprint == old.source.fingerprint }
            }
            self.store = committed
            self.name = committed.activeID == nil ? nil : previousName
            self.defaultRevision &+= 1
            for old in obsolete {
                self.clearUpdateAlert(for: old.id)
                if let slot = self.currentSlots.removeValue(forKey: old.id) {
                    slot.removed = true
                    if slot.owners.isEmpty { slot.runtime?.close(); slot.runtime = nil; self.slots[slot.id] = nil }
                }
            }
        }
    }

    private func activate(_ source: SourceScript, saving updated: Store) async throws {
        let id = updated.activeID ?? UUID()
        _ = try await ensureRuntime(for: id, source: source)
        do { try persist(updated) }
        catch { throw error }
        name = source.name
    }

    func select(_ id: UUID) async {
        await restore()
        guard !busy, id != activeID, let entry = store.entries.first(where: { $0.id == id }) else { return }
        defaultRevision &+= 1
        feedback = nil; activity = .validating; defer { activity = nil }
        do {
            var updated = store
            updated.activeID = id
            try await activate(entry.source, saving: updated)
            feedback = .switched
        } catch { reportFailure((error as? PlayerIssue)?.message ?? "无法切换音源；原有音源未更改。", reason: .classify(error)) }
    }

    func remove(_ id: UUID) {
        guard !busy, store.entries.contains(where: { $0.id == id }) else { return }
        defaultRevision &+= 1
        var updated = store
        updated.entries.removeAll { $0.id == id }
        let wasActive = updated.activeID == id
        if wasActive { updated.activeID = nil }
        do {
            try persist(updated)
            if wasActive {
                name = nil
            }
            clearUpdateAlert(for: id)
            setUpdateAlertDismissed(sourceID: id, fingerprint: nil)
            if let slot = currentSlots.removeValue(forKey: id) {
                slot.removed = true
                if slot.owners.isEmpty {
                    slot.runtime?.close(); slot.runtime = nil; slots[slot.id] = nil
                }
            }
            feedback = nil
        } catch { reportFailure("无法移除已保存的音源。") }
    }

    func resetUnreadableStore() {
        guard !busy, unreadableStore else { return }
        defaultRevision &+= 1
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
        let route = try await playbackRoute(for: track, resolveTimeout: resolveTimeout)
        return route.address
    }

    func downloadAddress(for track: Track, quality: PlaybackQuality) async throws -> PlaybackAddress {
        await restore()
        let lease = reserveLease()
        guard let lease else { throw PlayerIssue("请先在「洛雪音源」启用音源脚本。", code: .noSource) }
        defer { release(lease) }
        return try await resolveOnline(track, quality: quality, timeout: 35, lease: lease)
    }

    func playbackRoute(for track: Track, resolveTimeout: TimeInterval = 10, lease: SourceLease? = nil) async throws -> PlaybackRoute {
        await restore()
        let revision = lease?.defaultRevision ?? defaultRevision
        let ownLease = lease == nil ? reserveLease() : nil
        guard let current = lease ?? ownLease else { throw PlayerIssue("请先在「洛雪音源」通过文件或链接导入音源脚本。", code: .noSource) }
        defer { if let ownLease { release(ownLease) } }
        let address = try await resolveOnline(track, quality: preferredQuality, timeout: resolveTimeout, lease: current)
        return PlaybackRoute(address: address, sourceID: current.sourceID, sourceName: current.name, fingerprint: current.fingerprint,
                             defaultRevision: revision)
    }

    func playbackRoute(for track: Track, sourceID: UUID, resolveTimeout: TimeInterval = 10) async throws -> PlaybackRoute {
        guard let lease = reserveLease(for: sourceID) else { throw PlayerIssue("已保存的音源不存在。", code: .noSource) }
        defer { release(lease) }
        let revision = lease.defaultRevision
        let address = try await resolveOnline(track, quality: preferredQuality, timeout: resolveTimeout, lease: lease)
        return PlaybackRoute(address: address, sourceID: lease.sourceID, sourceName: lease.name, fingerprint: lease.fingerprint,
                             defaultRevision: revision)
    }

    func downloadAddress(for track: Track, quality: PlaybackQuality, lease: SourceLease) async throws -> PlaybackAddress {
        try await resolveOnline(track, quality: quality, timeout: 35, lease: lease)
    }

    func downloadPlan(for track: Track, preferredQuality: PlaybackQuality? = nil, lease: SourceLease) async throws -> DownloadQualityPlan {
        guard let info = track.sourceData, info.source == track.source,
              let platform = MusicPlatform(rawValue: info.source) else { throw PlayerIssue("无法识别歌曲来源。") }
        let deadline = ProcessInfo.processInfo.systemUptime + 35
        let slot = try await withTimeout(35) { try await self.runtime(for: lease) }
        guard let runtime = slot.runtime else {
            throw PlayerIssue("音源运行时尚未就绪。", code: .sourceNotReady)
        }
        let preference = preferredQuality ?? downloadQuality
        let automatic = DownloadFallbackPolicy.isAutomatic(original: track, requestedQuality: nil, preferredQuality: preference)
        guard runtime.supportedPlatforms.contains(platform) else {
            if automatic { return DownloadQualityPlan(options: [], selectionKnown: false) }
            throw PlayerIssue("当前音源不支持此歌曲来源的下载。", code: .unsupportedPlatform)
        }
        try Task.checkCancellation()
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw PlayerIssue("音源取流超时，请稍后重试。", code: .resolveTimeout) }
        return try await runtime.downloadPlan(info, preferredQuality: automatic ? preference : nil, timeout: remaining)
    }

    func downloadResolution(for track: Track, requestedQuality: PlaybackQuality?, preferredQuality: PlaybackQuality,
                            lease: SourceLease, refreshing previous: DownloadResolution? = nil) async throws -> DownloadResolution {
        guard let info = track.sourceData, info.source == track.source,
              let platform = MusicPlatform(rawValue: info.source) else { throw PlayerIssue("无法识别歌曲来源。") }
        let deadline = ProcessInfo.processInfo.systemUptime + 35
        let slot = try await withTimeout(35) { try await self.runtime(for: lease) }
        guard let runtime = slot.runtime else { throw PlayerIssue("音源运行时尚未就绪。", code: .sourceNotReady) }
        try Task.checkCancellation()
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw PlayerIssue("音源取流超时，请稍后重试。", code: .resolveTimeout) }
        // 过期重取沿用命中的曲目和实际请求档位，不能重新开启另一轮跨平台搜索。
        if let previous, let matched = previous.matchedTrack, let matchedInfo = matched.sourceData {
            var refreshed = try await runtime.resolveDownloadTarget(matchedInfo, target: .high, timeout: remaining)
            guard DownloadFallbackPolicy.acceptsTarget(refreshed) else { throw PlayerIssue("同曲 320k 下载地址已失效。") }
            refreshed.matchedTrack = matched
            return refreshed
        }
        let automatic = previous == nil && DownloadFallbackPolicy.isAutomatic(
            original: track, requestedQuality: requestedQuality, preferredQuality: preferredQuality)
        guard automatic else {
            guard runtime.supportedPlatforms.contains(platform) else {
                throw PlayerIssue("当前音源不支持此歌曲来源的下载。", code: .unsupportedPlatform)
            }
            let preference = previous?.attemptedQuality.flatMap(PlaybackQuality.init(rawValue:)) ?? preferredQuality
            return try await runtime.resolveDownload(info, requestedQuality: requestedQuality, preferredQuality: preference,
                                                     timeout: remaining)
        }

        var originalResolution: DownloadResolution?
        var originalFailure: Error?
        do {
            let resolution = try await runtime.resolveDownload(info, requestedQuality: nil, preferredQuality: .high, timeout: remaining)
            try Task.checkCancellation()
            if !DownloadFallbackPolicy.originalNeedsFallback(resolution) { return resolution }
            originalResolution = resolution
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            originalFailure = error
        }
        try Task.checkCancellation()
        let matcher = DownloadSourceMatcher(search: downloadSearch, resolve: { candidate, timeout in
            guard let candidateInfo = candidate.sourceData, candidateInfo.source == candidate.source else {
                throw PlayerIssue("匹配曲目缺少下载音源参数。")
            }
            return try await runtime.resolveDownloadTarget(candidateInfo, target: DownloadFallbackPolicy.target, timeout: timeout)
        })
        if let match = try await matcher.findAlternative(for: track, supportedPlatforms: runtime.download320Platforms) {
            var resolution = match.resolution
            resolution.matchedTrack = match.track
            return resolution
        }
        try Task.checkCancellation()
        if let originalResolution { return originalResolution }
        // 原平台取址失败而不是已返回低档时，最后只在原曲与脚本都允许的范围内补试一次 128k。
        if runtime.supportedPlatforms.contains(platform) {
            do {
                let lower = try await runtime.resolveDownloadTarget(info, target: .standard, timeout: DownloadFallbackPolicy.lookupBudget)
                return DownloadResolution(address: lower.address, requestedQuality: nil,
                                          attemptedQuality: lower.attemptedQuality, resolvedQuality: lower.resolvedQuality)
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        throw originalFailure ?? PlayerIssue("当前音源没有可用的下载地址。")
    }

    private func resolveOnline(_ track: Track, quality: PlaybackQuality, timeout: TimeInterval = 35,
                               lease: SourceLease) async throws -> PlaybackAddress {
        guard let info = track.sourceData, info.source == track.source, let platform = MusicPlatform(rawValue: info.source) else {
            throw PlayerIssue("无法识别歌曲来源。")
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        func remaining() throws -> TimeInterval {
            let time = deadline - ProcessInfo.processInfo.systemUptime
            guard time > 0 else { throw PlayerIssue("音源取流超时，请稍后重试。", code: .resolveTimeout) }
            return time
        }
        try Task.checkCancellation()
        let slot = try await runtime(for: lease)
        guard slot.runtime?.supportedPlatforms.contains(platform) == true else {
            throw PlayerIssue("当前音源不支持\(platform.title)播放。", code: .unsupportedPlatform)
        }
        guard let runtime = slot.runtime else { throw PlayerIssue("音源运行时尚未就绪。", code: .sourceNotReady) }
        return try await runtime.resolve(info, preferredQuality: quality, timeout: try remaining())
    }

    private func withTimeout<T>(_ seconds: TimeInterval, operation: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                throw PlayerIssue("音源初始化超时，请重试或更换脚本。", code: .initTimeout)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}

struct SourceScript: Codable {
    let name, script: String
    var fingerprint: String { SHA256.hash(data: Data(script.utf8)).map { String(format: "%02x", $0) }.joined() }
    private static let maximumSize = 2 * 1024 * 1024

    static func synchronized(name: String, script: String) throws -> Self {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf16.count <= 200 else { throw PlayerIssue("云端音源名称无效。") }
        let parsed = try parse(Data(script.utf8), fallbackName: title)
        return .init(name: title, script: parsed.script)
    }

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
            guard !startsWithHTMLDocument(data) else {
                throw PlayerIssue("链接返回的是网页，请使用音源脚本的直接下载地址（如 GitHub 的 Raw 链接）。")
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

    private static func startsWithHTMLDocument(_ data: Data) -> Bool {
        guard var prefix = String(data: data.prefix(512), encoding: .utf8) else { return false }
        prefix = prefix.replacingOccurrences(of: "\u{FEFF}", with: "", options: .anchored)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html") ||
            prefix.hasPrefix("<head") || prefix.hasPrefix("<body")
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

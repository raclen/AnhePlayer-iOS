import Combine
import Foundation

/// SourceLibrary 由主集成方实现。验证可以初始化隔离运行时，但不得启用、执行取流或更换当前音源。
@MainActor
protocol WebDAVCompanionSourceStore: AnyObject {
    var companionChanges: AnyPublisher<Void, Never> { get }
    func companionSnapshot() throws -> [WebDAVCompanion.Entry]
    /// 验证所有新增／变更脚本后才返回写入；失败必须抛出，不得部分保存。
    /// 保留仍存在且内容未变化的本机默认项；恢复的新脚本不自动启用。
    func prepareCompanionWrite(_ entries: [WebDAVCompanion.Entry]) async throws -> WebDAVLocalWrite?
}

struct WebDAVContentOptions: Codable, Equatable {
    var songs = true
    var domesticRadio = true
    var onlinePlaylists = true
    var lxSources = false
    var enabled: [WebDAVCompanion.Section] {
        WebDAVCompanion.Section.allCases.filter {
            switch $0 {
            case .domesticRadio: return domesticRadio
            case .onlinePlaylists: return onlinePlaylists
            case .lxSources: return lxSources
            }
        }
    }
    var isEmpty: Bool { !songs && enabled.isEmpty }
    private static let key = ["webdav", "content", "options", "v1"].joined(separator: "-")
    static func load(_ preferences: UserDefaults) -> Self {
        guard let data = preferences.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        return value
    }
    func save(_ preferences: UserDefaults) throws { preferences.set(try JSONEncoder().encode(self), forKey: Self.key) }
}

struct WebDAVCompanionSummary {
    var domesticRadio = 0, onlinePlaylists = 0, lxSources = 0, conflicts = 0, skipped = 0
    var sections = Set<WebDAVCompanion.Section>()
    mutating func record(_ section: WebDAVCompanion.Section, count: Int) {
        sections.insert(section)
        switch section {
        case .domesticRadio: domesticRadio = count
        case .onlinePlaylists: onlinePlaylists = count
        case .lxSources: lxSources = count
        }
    }
}

struct WebDAVRestorePreview {
    let backup: WebDAVBackup.Preview?
    let companion: WebDAVCompanionSummary
    var date: Date? { backup?.date }
    var playlists: Int { backup?.playlists ?? 0 }
    var songs: Int { backup?.songs ?? 0 }
    var favorites: Int { backup?.favorites ?? 0 }
    var stations: Int { backup?.stations ?? 0 }
    var skipped: Int { (backup?.skipped ?? 0) + companion.skipped }
    // 显式空扩展分区可用于清空；缺失分区绝不成为恢复目标。
    var canReplace: Bool {
        skipped == 0 && (backup == nil || backup?.canReplace == true)
            && (backup?.canReplace == true || !companion.sections.isEmpty)
    }
}

extension WebDAVCompanion {
    struct Plan {
        let document: Document
        let needsUpload: Bool
        let targets: [Section: [Entry]]
        let bases: [String: Base]
        let summary: WebDAVCompanionSummary
    }
    static func plan(document: Document?, local: [Section: [Entry]], bases: [String: Base], backupOnly: Bool) throws -> Plan {
        let source = document ?? Document()
        var replacements: [Section: [Row]] = [:], targets: [Section: [Entry]] = [:], nextBases = bases
        var summary = WebDAVCompanionSummary()
        for section in Section.allCases where local[section] != nil {
            let entries = local[section] ?? []
            let remote = try source.items(section).map { parse($0, section: section) }
            // 未识别行不等于删除证据：该分区只做并集，保留原基线，避免误删本机内容。
            let uncertain = remote?.passthrough.isEmpty == false
            let result = remote.map { merge(local: entries, remote: $0.entries, base: backupOnly || uncertain ? nil : bases[section.rawValue]) }
                ?? Merge(entries: entries.sorted { $0.key < $1.key }, conflicts: 0)
            try validateCount(result.entries, section: section)
            summary.record(section, count: result.entries.count); summary.conflicts += result.conflicts
            summary.skipped += remote?.passthrough.count ?? 0
            if remote == nil || remote?.fingerprints != fingerprints(result.entries) {
                replacements[section] = result.entries.map(\.value) + (remote?.passthrough ?? [])
            }
            if !backupOnly {
                targets[section] = result.entries
                if !uncertain { nextBases[section.rawValue] = fingerprints(result.entries) }
            }
        }
        return .init(document: source.replacing(replacements), needsUpload: !replacements.isEmpty,
                     targets: targets, bases: nextBases, summary: summary)
    }
    static func restorePlan(document: Document?, local: [Section: [Entry]], replacing: Bool) throws -> Plan {
        var targets: [Section: [Entry]] = [:], summary = WebDAVCompanionSummary()
        if let document {
            for section in Section.allCases where local[section] != nil {
                guard let rows = try document.items(section) else { continue }
                let parsed = parse(rows, section: section)
                let result = replacing ? Merge(entries: parsed.entries, conflicts: 0)
                    : merge(local: local[section] ?? [], remote: parsed.entries, base: nil)
                try validateCount(result.entries, section: section)
                targets[section] = result.entries
                summary.record(section, count: result.entries.count)
                summary.conflicts += result.conflicts; summary.skipped += parsed.passthrough.count
            }
        }
        return .init(document: document ?? Document(), needsUpload: false, targets: targets, bases: [:], summary: summary)
    }
    static func radioRecords(_ stations: [RadioStation]) -> [Row] {
        stations.compactMap { station in
            guard let id = station.domesticID else { return nil }
            let name = trim(station.name).isEmpty ? id : station.name
            let country = trim(station.country).uppercased()
            return ["id": id, "name": name, "country": country.utf16.count == 2 ? country : "CN"]
        }
    }
    static func playlistRecords(_ values: [OnlinePlaylistFavorite]) -> [Row] {
        values.map { value in
            var row: Row = ["sourceId": value.platform.rawValue, "playlistId": value.sourceID, "name": value.title,
                            "subtitle": value.creator, "bookmarkedAt": value.bookmarkedAt ?? 0]
            if let artwork = value.artwork { row["coverUrl"] = artwork }
            if let count = value.songCount { row["songCount"] = count }
            return row
        }
    }
    static func station(_ entry: Entry) -> RadioStation? {
        guard let id = entry.value["id"] as? String, let name = entry.value["name"] as? String,
              let country = entry.value["country"] as? String else { return nil }
        return .domestic(id, name: name, region: country)
    }
    static func onlinePlaylist(_ entry: Entry) -> OnlinePlaylistFavorite? {
        guard let source = entry.value["sourceId"] as? String, let platform = MusicPlatform(rawValue: source),
              let id = entry.value["playlistId"] as? String, let name = entry.value["name"] as? String else { return nil }
        return .init(platform: platform, sourceID: id, title: name, creator: entry.value["subtitle"] as? String ?? "",
                     songCount: integer(entry.value["songCount"]).map { Int($0) }, artwork: entry.value["coverUrl"] as? String,
                     bookmarkedAt: integer(entry.value["bookmarkedAt"]) ?? 0)
    }
}

/// 文档只含服务器身份的哈希和条目指纹，不持久化连接地址、账号或脚本。
@MainActor
final class WebDAVCompanionBaselines {
    typealias Sections = [String: WebDAVCompanion.Base]
    private struct Store: Codable { var version = 1; var servers: [String: Sections] = [:] }
    private let storageURL: URL?
    init(storageURL: URL? = nil) { self.storageURL = storageURL }
    static func serverKey(folder: URL, username: String) -> String {
        let folderString = folder.absoluteString
        let suffix = "/AnhePlayer/", component = "AnhePlayer/"
        let base: String
        if folderString.hasSuffix(suffix) {
            // 物理目录的父地址与旧配置地址等价：单层沿用旧根键，旧双层沿用旧显式键，且不会串读。
            base = String(folderString.dropLast(component.count))
        } else {
            base = "folder:" + folderString
        }
        return WebDAVCompanion.stableHash(base + "\u{0}" + username)
    }
    private func location() throws -> URL {
        if let storageURL { return storageURL }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("webdav-companion-bases.json")
    }
    private func read() throws -> Store {
        do {
            let data = try Data(contentsOf: location())
            guard data.count <= WebDAVCompanion.byteLimit else { throw CocoaError(.fileReadCorruptFile) }
            let store = try JSONDecoder().decode(Store.self, from: data)
            guard store.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
            return store
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Store() }
    }
    private func prepareStore(_ store: Store) throws -> WebDAVLocalWrite {
        let data = try JSONEncoder().encode(store)
        guard data.count <= WebDAVCompanion.byteLimit else { throw PlayerIssue("本机同步基线超过大小限制。") }
        return try WebDAVLocalWrite(url: location(), data: data, publish: {})
    }
    func sections(for target: WebDAVClient.Target, username: String) throws -> Sections {
        try read().servers[Self.serverKey(folder: target.folder, username: username)] ?? [:]
    }
    func prepareWrite(_ sections: Sections, for target: WebDAVClient.Target, username: String) throws -> WebDAVLocalWrite {
        var store = try read()
        store.servers[Self.serverKey(folder: target.folder, username: username)] = sections
        return try prepareStore(store)
    }
    /// 保存配置时尚未解析远端目录，同时清理单层与可能沿用的旧双层键，避免下次同步误用旧删除基线。
    func prepareClearingDisabledSections(for configuration: WebDAVConfiguration, keeping: Set<String>) throws -> WebDAVLocalWrite {
        var store = try read()
        for folder in WebDAVClient.candidateFolders(for: configuration) {
            let key = Self.serverKey(folder: folder, username: configuration.username)
            store.servers[key] = (store.servers[key] ?? [:]).filter { keeping.contains($0.key) }
        }
        return try prepareStore(store)
    }
}

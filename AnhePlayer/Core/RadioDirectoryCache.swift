import CryptoKit
import Foundation

actor RadioDirectoryCache {
    static let shared = RadioDirectoryCache()
    static let freshness: TimeInterval = 15 * 60
    static let retention: TimeInterval = 7 * 24 * 60 * 60

    struct Snapshot: Codable, Sendable {
        let stations: [RadioStation]
        let nextOffset: Int?
        let savedAt: Date

        func isFresh(at now: Date = .now) -> Bool { (0..<RadioDirectoryCache.freshness).contains(now.timeIntervalSince(savedAt)) }
    }

    private let storageURL: URL?
    private let capacity: Int
    private static let byteLimit = 4 * 1024 * 1024
    private var entries: [String: Snapshot]?

    init(storageURL: URL? = nil, capacity: Int = 24) {
        self.storageURL = storageURL
        self.capacity = min(24, max(1, capacity))
    }

    func snapshot(for filter: RadioCatalog.Filter, offset: Int, at now: Date = .now) -> Snapshot? {
        guard let key = Self.key(filter, offset: offset), let saved = load()[key],
              saved.nextOffset.map({ $0 == offset + RadioCatalog.pageSize }) ?? true,
              (0...Self.retention).contains(now.timeIntervalSince(saved.savedAt)) else { return nil }
        return saved
    }

    func store(_ page: RadioCatalog.Page, for filter: RadioCatalog.Filter, offset: Int, at now: Date = .now) {
        guard let key = Self.key(filter, offset: offset) else { return }
        var updated = load().filter { (0...Self.retention).contains(now.timeIntervalSince($0.value.savedAt)) }
        if page.canCache {
            // 只保留解析后的展示字段；不保存检索词原文、直播 URL 或原始响应。
            updated[key] = Snapshot(stations: page.stations, nextOffset: page.nextOffset, savedAt: now)
        } else {
            updated[key] = nil
        }
        let retained = updated.sorted { $0.value.savedAt == $1.value.savedAt ? $0.key < $1.key : $0.value.savedAt > $1.value.savedAt }
            .prefix(capacity)
        updated = Dictionary(uniqueKeysWithValues: retained.map { ($0.key, $0.value) })
        entries = updated
        guard let data = try? JSONEncoder().encode(updated), data.count <= Self.byteLimit, let url = location() else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { }
    }

    private func load() -> [String: Snapshot] {
        if let entries { return entries }
        let read: [String: Snapshot]
        if let url = location(), let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           (1...Self.byteLimit).contains(size), let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: Snapshot].self, from: data), decoded.count <= 24 {
            read = decoded.filter { entry in
                let stations = entry.value.stations
                return stations.count <= RadioCatalog.pageSize && Set(stations.map(\.id)).count == stations.count
            }
        } else { read = [:] }
        entries = read
        return read
    }

    private func location() -> URL? {
        storageURL ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RadioDirectory-v1.json")
    }

    private static func key(_ filter: RadioCatalog.Filter, offset: Int) -> String? {
        guard let query = try? RadioCatalog.searchQuery(filter, offset: offset) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(query) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

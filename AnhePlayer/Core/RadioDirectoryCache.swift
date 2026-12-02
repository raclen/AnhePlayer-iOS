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

    func snapshot(for filter: RadioCatalog.Filter, offset: Int, order: RadioCatalog.Order = .popular, at now: Date = .now) -> Snapshot? {
        guard let key = Self.key(filter, offset: offset, order: order), let saved = load()[key],
              saved.nextOffset.map({ $0 == offset + RadioCatalog.pageSize }) ?? true,
              (0...Self.retention).contains(now.timeIntervalSince(saved.savedAt)) else { return nil }
        return saved
    }

    func store(_ page: RadioCatalog.Page, for filter: RadioCatalog.Filter, offset: Int,
               order: RadioCatalog.Order = .popular, at now: Date = .now) {
        guard let key = Self.key(filter, offset: offset, order: order) else { return }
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

    private static func key(_ filter: RadioCatalog.Filter, offset: Int, order: RadioCatalog.Order) -> String? {
        guard let query = try? RadioCatalog.searchQuery(filter, offset: offset, order: order) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(query) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct RadioDirectoryBrowsing {
    struct Request: Equatable {
        let filter: RadioCatalog.Filter
        var order: RadioCatalog.Order = .popular
        var offset = 0
        var append = false
    }

    private struct LoadedPage {
        let request: Request
        let stations: [RadioStation]
        let nextOffset: Int?
        let cachedAt: Date?
    }

    private var pages: [LoadedPage] = []
    private(set) var stations: [RadioStation] = []
    var filter: RadioCatalog.Filter? { pages.first?.request.filter }
    var cachedAt: Date? { pages.compactMap(\.cachedAt).min() }
    var nextPage: Request? {
        guard let last = pages.last, let next = last.nextOffset else { return nil }
        // 随机首批没有稳定游标，后续从热门目录的起点补齐。
        return .init(filter: last.request.filter, offset: last.request.order == .random ? 0 : next, append: true)
    }

    func candidateIndex(lastID: UUID?) -> Int {
        stations.firstIndex { $0.id == lastID } ?? 0
    }

    mutating func apply(_ result: [RadioStation], nextOffset: Int?, for request: Request, cachedAt: Date? = nil) {
        let loaded = LoadedPage(request: request, stations: result, nextOffset: nextOffset, cachedAt: cachedAt)
        if !request.append { pages = [loaded] }
        else if filter != request.filter { return }
        else if let index = pages.firstIndex(where: { $0.request == request }) { pages[index] = loaded }
        else { pages.append(loaded) }
        var seen = Set<UUID>()
        stations = pages.flatMap(\.stations).filter { seen.insert($0.id).inserted }
    }
}

struct RadioPlaybackRecovery {
    enum Action: Equatable {
        case step(Int)
        case reconnect(attempt: Int, delay: UInt64)
    }

    // 仅在同一次手动换台中跳过坏台；正常起播、断流和重连不会换台。
    private var step = 0
    private var remainingSteps = 0
    private var attempts = 0
    private static let delays: [UInt64] = [1_500, 3_000, 6_000, 10_000, 15_000]
    static let reconnectLimit = delays.count

    mutating func beginStep(_ direction: Int, remaining: Int) {
        self = Self()
        step = direction
        remainingSteps = min(4, max(0, remaining))
    }

    mutating func next(canStep: Bool, canReconnect: Bool) -> Action? {
        if canStep, remainingSteps > 0 {
            remainingSteps -= 1
            return .step(step)
        }
        guard canReconnect, attempts < Self.delays.count else { return nil }
        let delay = Self.delays[attempts]
        attempts += 1
        return .reconnect(attempt: attempts, delay: delay)
    }

    var stepDirection: Int { step }
}

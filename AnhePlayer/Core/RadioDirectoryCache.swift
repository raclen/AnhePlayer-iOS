import Foundation

actor RadioDirectoryCache {
    static let shared = RadioDirectoryCache()
    static let freshness: TimeInterval = 15 * 60
    static let retention: TimeInterval = 7 * 24 * 60 * 60
    private static let byteLimit = 4 * 1024 * 1024

    struct Snapshot: Codable, Sendable {
        let stations: [RadioStation]
        let savedAt: Date
        func isFresh(at now: Date = .now) -> Bool { (0..<RadioDirectoryCache.freshness).contains(now.timeIntervalSince(savedAt)) }
    }

    private let storageURL: URL?
    private var entries: [Int: Snapshot]?

    init(storageURL: URL? = nil) { self.storageURL = storageURL }

    func snapshot(for category: RadioCatalog.Category?, at now: Date = .now) -> Snapshot? {
        guard let saved = load()[category?.rawValue ?? 0], (0...Self.retention).contains(now.timeIntervalSince(saved.savedAt)) else { return nil }
        return saved
    }

    func store(_ directory: RadioCatalog.Directory, for category: RadioCatalog.Category?, at now: Date = .now) {
        let key = category?.rawValue ?? 0
        var updated = load().filter { (0...Self.retention).contains(now.timeIntervalSince($0.value.savedAt)) }
        guard directory.canCache || updated[key] != nil else { return }
        // 目录请求只按分类；地区和检索词在内存筛选，不保存直播地址或原始响应。
        updated[key] = directory.canCache ? .init(stations: directory.stations, savedAt: now) : nil
        entries = updated
        let url = location()
        guard let url, let data = try? JSONEncoder().encode(updated), data.count <= Self.byteLimit else {
            if let url { try? FileManager.default.removeItem(at: url) }
            return
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            if !directory.canCache { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func load() -> [Int: Snapshot] {
        if let entries { return entries }
        var read: [Int: Snapshot] = [:]
        if let url = location(), let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           (1...Self.byteLimit).contains(size), let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([Int: Snapshot].self, from: data), decoded.count <= 14 {
            read = decoded.filter { key, snapshot in
                let stations = snapshot.stations
                return (key == 0 || RadioCatalog.Category(rawValue: key) != nil) && stations.count <= RadioCatalog.directoryLimit &&
                    stations.allSatisfy({ !$0.isGlobal && $0.canPlay }) && Set(stations.map(\.id)).count == stations.count
            }
        }
        entries = read
        return read
    }

    private func location() -> URL? {
        storageURL ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("DomesticRadioDirectory-v1.json")
    }
}

// 全球目录只做有界内存缓存，不将检索原文、原始响应或直播 URL 写到磁盘。
actor GlobalRadioDirectoryCache {
    static let shared = GlobalRadioDirectoryCache()
    struct Snapshot: Sendable {
        let page: RadioBrowser.Page
        let savedAt: Date
        func isFresh(at now: Date = .now) -> Bool { (0..<RadioDirectoryCache.freshness).contains(now.timeIntervalSince(savedAt)) }
    }
    private struct Key: Hashable { let filter: RadioBrowser.Filter; let offset: Int }
    private var entries: [Key: Snapshot] = [:]

    func snapshot(for filter: RadioBrowser.Filter, offset: Int = 0, at now: Date = .now) -> Snapshot? {
        guard let saved = entries[Key(filter: filter.normalized, offset: offset)],
              (0...RadioDirectoryCache.retention).contains(now.timeIntervalSince(saved.savedAt)) else { return nil }
        return saved
    }

    func store(_ page: RadioBrowser.Page, for filter: RadioBrowser.Filter, offset: Int = 0, at now: Date = .now) {
        let key = Key(filter: filter.normalized, offset: offset)
        entries = entries.filter { (0...RadioDirectoryCache.retention).contains(now.timeIntervalSince($0.value.savedAt)) }
        guard page.canCache else { entries[key] = nil; return }
        entries[key] = .init(page: page, savedAt: now)
        while entries.count > 24, let oldest = entries.min(by: { $0.value.savedAt < $1.value.savedAt })?.key { entries[oldest] = nil }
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

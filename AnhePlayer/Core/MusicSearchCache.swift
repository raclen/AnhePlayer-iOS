import Foundation

actor MusicSearchCache {
    typealias Loader = @Sendable (MusicPlatform, String, Int) async throws -> CatalogPage

    static let shared = MusicSearchCache { source, query, offset in
        try await source.loadSearchPage(query, offset: offset)
    }

    private struct Key: Equatable {
        let source: MusicPlatform
        // Swift String 相等会折叠 Unicode 规范等价形式，按实际发送的 UTF-8 区分查询。
        let keyword: Data
        let offset: Int
    }

    private struct Entry {
        let key: Key
        let page: CatalogPage
        let storedAt: TimeInterval
    }

    private let now: @Sendable () -> TimeInterval
    private let load: Loader
    private var entries: [Entry] = []
    private static let lifetime: TimeInterval = 300
    private static let capacity = 20

    init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, load: @escaping Loader) {
        self.now = now
        self.load = load
    }

    func search(_ query: String, source: MusicPlatform, offset: Int) async throws -> CatalogPage {
        try Task.checkCancellation()
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw PlayerIssue("请输入歌名或歌手。") }
        let key = Key(source: source, keyword: Data(keyword.utf8), offset: offset)
        prune(at: now())
        if let index = entries.firstIndex(where: { $0.key == key }) {
            try Task.checkCancellation()
            let entry = entries.remove(at: index)
            entries.append(entry)
            return entry.page
        }

        do {
            // 各调用独立等待网络；同键并发成功时保留先写入的缓存。
            let page = try await load(source, keyword, offset)
            let finishedAt = now()
            prune(at: finishedAt)
            try Task.checkCancellation()
            if !entries.contains(where: { $0.key == key }) {
                entries.append(Entry(key: key, page: page, storedAt: finishedAt))
                if entries.count > Self.capacity { entries.removeFirst() }
            }
            return page
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw PlayerIssue("\(source.title)搜索暂不可用，请稍后重试。")
        }
    }

    private func prune(at time: TimeInterval) {
        entries.removeAll { !(0..<Self.lifetime).contains(time - $0.storedAt) }
    }
}

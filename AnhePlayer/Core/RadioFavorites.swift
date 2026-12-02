import Combine
import Foundation

@MainActor
final class RadioFavorites: ObservableObject {
    @Published private(set) var stations: [RadioStation] = []
    @Published private(set) var problem: String?
    @Published private(set) var refreshProblem: String?
    @Published private(set) var isRefreshing = false
    private let storageURL: URL?
    private var loaded = false
    private var refreshID: UUID?
    nonisolated static let limit = 500

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        do { try readIfNeeded() }
        catch { problem = "无法读取电台收藏，原数据未更改。" }
    }

    func contains(_ id: UUID) -> Bool { stations.contains { $0.id == id } }

    func backupStations() throws -> [RadioStation] {
        try readIfNeeded()
        return stations
    }

    func prepareBackupWrite(_ values: [RadioStation]) throws -> WebDAVLocalWrite? {
        try readIfNeeded()
        guard values.count <= Self.limit else { throw PlayerIssue("最多收藏 500 个电台。") }
        guard values != stations else { return nil }
        return try WebDAVLocalWrite(url: location(), data: JSONEncoder().encode(values)) {
            self.stations = values; self.problem = nil
        }
    }

    func toggle(_ station: RadioStation) {
        do {
            try readIfNeeded()
            var updated = stations
            if let index = updated.firstIndex(where: { $0.id == station.id }) { updated.remove(at: index) }
            else {
                guard updated.count < Self.limit else { throw PlayerIssue("最多收藏 500 个电台。") }
                updated.append(station)
            }
            try store(updated)
        } catch { problem = (error as? PlayerIssue)?.message ?? "无法保存电台收藏，原数据未更改。" }
    }

    func refreshMetadata(fetch: @MainActor ([UUID]) async throws -> [RadioStation] = { try await RadioCatalog.favoriteMetadata($0) }) async {
        let request = UUID()
        refreshID = request; refreshProblem = nil; isRefreshing = true
        defer {
            if refreshID == request { refreshID = nil; isRefreshing = false }
        }
        do {
            try readIfNeeded()
            let original = Dictionary(uniqueKeysWithValues: stations.map { ($0.id, $0) })
            let ids = Array(original.keys)
            guard !ids.isEmpty else { return }
            let values = try await fetch(ids)
            guard refreshID == request, !Task.isCancelled else { return }
            let requested = Set(ids)
            let updated = Dictionary(values.filter { requested.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // 以写入时的收藏列表为准，不恢复请求期间取消的收藏，也不覆盖并发更新。
            let merged = stations.map { station in original[station.id] == station ? updated[station.id] ?? station : station }
            if merged != stations { try store(merged) }
            if stations.contains(where: { requested.contains($0.id) && updated[$0.id] == nil }) {
                refreshProblem = "部分收藏电台暂时无法更新，已保留原信息。"
            }
        } catch {
            guard refreshID == request, !Task.isCancelled else { return }
            refreshProblem = "收藏更新失败，已保留原信息，请联网后重试。"
        }
    }

    private func store(_ updated: [RadioStation]) throws {
        try JSONEncoder().encode(updated).write(to: location(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        stations = updated; problem = nil
    }

    private func location() throws -> URL {
        if let storageURL { return storageURL }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("radio-favorites.json")
    }

    private func readIfNeeded() throws {
        guard !loaded else { return }
        do {
            let decoded = try JSONDecoder().decode([RadioStation].self, from: Data(contentsOf: location()))
            guard decoded.count <= Self.limit, Set(decoded.map(\.id)).count == decoded.count else { throw CocoaError(.fileReadCorruptFile) }
            stations = decoded
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { }
        loaded = true
    }
}

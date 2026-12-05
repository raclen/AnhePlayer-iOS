import Combine
import Foundation

@MainActor
final class RadioFavorites: ObservableObject {
    @Published private(set) var stations: [RadioStation] = []
    @Published private(set) var problem: String?
    private var legacy: [RadioStation] = []
    private var domestic: [RadioStation] = []
    private let storageURL: URL?
    private var loadedLegacy = false
    private var loadedDomestic = false
    nonisolated static let limit = 500

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        do { try readIfNeeded(domestic: false) }
        catch { problem = "无法读取旧电台收藏，原数据未更改。" }
        do { try readIfNeeded(domestic: true) }
        catch { problem = "无法读取国内电台收藏，原数据未更改。" }
    }

    func contains(_ id: UUID) -> Bool { stations.contains { $0.id == id } }

    func backupStations() throws -> [RadioStation] {
        try readIfNeeded(domestic: false)
        return legacy
    }

    func prepareBackupWrite(_ values: [RadioStation]) throws -> WebDAVLocalWrite? {
        try readIfNeeded(domestic: false)
        guard values.count <= Self.limit, values.allSatisfy({ $0.domesticID == nil }) else { throw PlayerIssue("旧电台收藏格式无效或超过 500 台。") }
        guard values != legacy else { return nil }
        return try WebDAVLocalWrite(url: location(domestic: false), data: JSONEncoder().encode(values)) {
            self.legacy = values; self.publish(); self.problem = nil
        }
    }

    func toggle(_ station: RadioStation) {
        let isDomestic = station.domesticID != nil
        guard !isDomestic || station.canPlay else { return }
        do {
            try readIfNeeded(domestic: isDomestic)
            var updated = isDomestic ? domestic : legacy
            if let index = updated.firstIndex(where: { $0.id == station.id }) { updated.remove(at: index) }
            else {
                guard updated.count < Self.limit else { throw PlayerIssue("此收藏最多保存 500 个电台。") }
                updated.append(station)
            }
            try JSONEncoder().encode(updated).write(to: location(domestic: isDomestic), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if isDomestic { domestic = updated } else { legacy = updated }
            publish(); problem = nil
        } catch { problem = (error as? PlayerIssue)?.message ?? "无法保存电台收藏，原数据未更改。" }
    }

    private func publish() { stations = domestic + legacy }

    private func location(domestic: Bool) throws -> URL {
        if let storageURL {
            return domestic ? storageURL.appendingPathExtension("domestic") : storageURL
        }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(domestic ? "domestic-radio-favorites.json" : "radio-favorites.json")
    }

    private func readIfNeeded(domestic isDomestic: Bool) throws {
        guard !(isDomestic ? loadedDomestic : loadedLegacy) else { return }
        do {
            let decoded = try JSONDecoder().decode([RadioStation].self, from: Data(contentsOf: location(domestic: isDomestic)))
            guard decoded.count <= Self.limit, Set(decoded.map(\.id)).count == decoded.count,
                  decoded.allSatisfy({ isDomestic ? $0.canPlay : $0.domesticID == nil }) else { throw CocoaError(.fileReadCorruptFile) }
            if isDomestic { domestic = decoded } else { legacy = decoded }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { }
        if isDomestic { loadedDomestic = true } else { loadedLegacy = true }
        publish()
    }
}

struct RadioRecentEntry: Codable, Identifiable, Equatable {
    var id: UUID { station.id }
    let station: RadioStation
    let playedAt: Date
}

enum RadioRecentHistory {
    private static let limit = 20

    static func restore(_ data: Data?) -> [RadioRecentEntry] {
        guard let data, data.count <= 128 * 1024, let decoded = try? JSONDecoder().decode([RadioRecentEntry].self, from: data) else { return [] }
        var seen = Set<UUID>()
        return Array(decoded.sorted { $0.playedAt > $1.playedAt }
            .filter { $0.station.canPlay && seen.insert($0.id).inserted }.prefix(limit))
    }

    static func record(_ station: RadioStation, in history: [RadioRecentEntry], at date: Date = .now) -> [RadioRecentEntry] {
        guard station.canPlay else { return history }
        return Array(([RadioRecentEntry(station: station, playedAt: date)] + history.filter { $0.id != station.id }).prefix(limit))
    }
}

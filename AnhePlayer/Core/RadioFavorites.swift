import Combine
import Foundation

@MainActor
final class RadioFavorites: ObservableObject {
    @Published private(set) var stations: [RadioStation] = []
    @Published private(set) var problem: String?
    private var legacy: [RadioStation] = []
    private var domestic: [RadioStation] = []
    private struct GlobalState: Codable {
        var stations: [RadioStation] = []
        var hiddenLegacyIDs: [UUID] = []
    }
    private var global = GlobalState()
    private let storageURL: URL?
    private var loadedLegacy = false
    private var loadedDomestic = false
    private var loadedGlobal = false
    nonisolated static let limit = 500

    var domesticStations: [RadioStation] { domestic }
    var globalStations: [RadioStation] {
        var seen = Set<UUID>()
        let hidden = Set(global.hiddenLegacyIDs)
        return (global.stations + legacy.filter { !hidden.contains($0.id) }).filter { seen.insert($0.id).inserted }
    }
    func stations(for mode: RadioDirectoryMode) -> [RadioStation] { mode == .global ? globalStations : domesticStations }

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        do { try readIfNeeded(domestic: false) }
        catch { problem = "无法读取旧电台收藏，原数据未更改。" }
        do { try readIfNeeded(domestic: true) }
        catch { problem = "无法读取国内电台收藏，原数据未更改。" }
        do { try readGlobalIfNeeded() }
        catch { problem = "无法读取全球电台收藏，原数据未更改。" }
    }

    func contains(_ id: UUID) -> Bool { stations.contains { $0.id == id } }
    func contains(_ id: UUID, global: Bool) -> Bool { (global ? globalStations : domestic).contains { $0.id == id } }

    func backupStations() throws -> [RadioStation] {
        try readIfNeeded(domestic: false)
        return legacy
    }

    func companionStations() throws -> [RadioStation] {
        try readIfNeeded(domestic: true)
        return domestic
    }

    func prepareCompanionWrite(_ values: [RadioStation]) throws -> WebDAVLocalWrite? {
        try readIfNeeded(domestic: true)
        guard values.count <= Self.limit, Set(values.map(\.id)).count == values.count,
              values.allSatisfy({ $0.domesticID != nil && $0.canPlay }) else {
            throw PlayerIssue("国内电台同步数据格式无效或超过 500 台。")
        }
        guard values != domestic else { return nil }
        return try WebDAVLocalWrite(url: location(domestic: true), data: JSONEncoder().encode(values)) {
            self.domestic = values; self.publish(); self.problem = nil
        }
    }

    func prepareBackupWrite(_ values: [RadioStation]) throws -> WebDAVLocalWrite? {
        try readIfNeeded(domestic: false)
        guard values.count <= Self.limit, values.allSatisfy({ $0.isGlobal }) else { throw PlayerIssue("旧电台收藏格式无效或超过 500 台。") }
        guard values != legacy else { return nil }
        return try WebDAVLocalWrite(url: location(domestic: false), data: JSONEncoder().encode(values)) {
            self.legacy = values; self.publish(); self.problem = nil
        }
    }

    func toggle(_ station: RadioStation) {
        if station.isGlobal { toggleGlobal(station); return }
        guard station.domesticID != nil, station.canPlay else { return }
        do {
            try readIfNeeded(domestic: true)
            var updated = domestic
            if let index = updated.firstIndex(where: { $0.id == station.id }) { updated.remove(at: index) }
            else {
                guard updated.count < Self.limit else { throw PlayerIssue("此收藏最多保存 500 个电台。") }
                updated.append(station)
            }
            try JSONEncoder().encode(updated).write(to: location(domestic: true), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            domestic = updated
            publish(); problem = nil
        } catch { problem = (error as? PlayerIssue)?.message ?? "无法保存电台收藏，原数据未更改。" }
    }

    private func toggleGlobal(_ station: RadioStation) {
        do {
            // 原文件读取失败时拒绝覆写；旧 WebDAV 文件只由原同步入口修改。
            try readIfNeeded(domestic: false)
            try readGlobalIfNeeded()
            var updated = global
            let saved = globalStations.contains { $0.id == station.id }
            updated.stations.removeAll { $0.id == station.id }
            updated.hiddenLegacyIDs.removeAll { $0 == station.id }
            if saved {
                if legacy.contains(where: { $0.id == station.id }) { updated.hiddenLegacyIDs.append(station.id) }
                guard updated.hiddenLegacyIDs.count <= Self.limit else { throw PlayerIssue("全球电台本机取消收藏记录已达上限。") }
            } else {
                guard globalStations.count < Self.limit else { throw PlayerIssue("全球收藏最多保存 500 个电台。") }
                var metadata = station
                metadata.origin = RadioStation.globalOrigin
                updated.stations.append(metadata)
            }
            try JSONEncoder().encode(updated).write(to: globalLocation(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            global = updated; publish(); problem = nil
        } catch { problem = (error as? PlayerIssue)?.message ?? "无法保存全球电台收藏，原数据未更改。" }
    }

    private func publish() { stations = domestic + globalStations }

    private func globalLocation() throws -> URL {
        if let storageURL { return storageURL.appendingPathExtension("global") }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("global-radio-favorites.json")
    }

    private func readGlobalIfNeeded() throws {
        guard !loadedGlobal else { return }
        do {
            let data = try Data(contentsOf: globalLocation())
            guard data.count <= 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
            let decoded = try JSONDecoder().decode(GlobalState.self, from: data)
            guard decoded.stations.count <= Self.limit, decoded.hiddenLegacyIDs.count <= Self.limit,
                  Set(decoded.stations.map(\.id)).count == decoded.stations.count,
                  Set(decoded.hiddenLegacyIDs).count == decoded.hiddenLegacyIDs.count,
                  decoded.stations.allSatisfy(\.isGlobal),
                  Set(decoded.stations.map(\.id)).isDisjoint(with: Set(decoded.hiddenLegacyIDs)) else { throw CocoaError(.fileReadCorruptFile) }
            global = decoded
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { }
        loadedGlobal = true
        publish()
    }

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
                  decoded.allSatisfy({ isDomestic ? $0.domesticID != nil && $0.canPlay : $0.isGlobal }) else { throw CocoaError(.fileReadCorruptFile) }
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

    init(station: RadioStation, playedAt: Date) {
        self.station = station
        self.playedAt = playedAt
    }
}

enum RadioRecentHistory {
    static let limit = 10

    static func restore(_ data: Data?, global: Bool = false) -> [RadioRecentEntry] {
        guard let data, data.count <= 128 * 1024, let decoded = try? JSONDecoder().decode([RadioRecentEntry].self, from: data) else { return [] }
        var seen = Set<UUID>()
        return Array(decoded.sorted { $0.playedAt > $1.playedAt }
            .filter { $0.station.isGlobal == global && $0.station.canPlay && seen.insert($0.id).inserted }.prefix(limit))
    }

    static func record(_ station: RadioStation, in history: [RadioRecentEntry], at date: Date = .now) -> [RadioRecentEntry] {
        guard station.canPlay else { return history }
        return Array(([RadioRecentEntry(station: station, playedAt: date)] + history.filter {
            $0.station.isGlobal == station.isGlobal && $0.id != station.id
        }).prefix(limit))
    }
}

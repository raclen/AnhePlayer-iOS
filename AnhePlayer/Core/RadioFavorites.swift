import Combine
import Foundation

@MainActor
final class RadioFavorites: ObservableObject {
    @Published private(set) var stations: [RadioStation] = []
    @Published private(set) var problem: String?
    private let storageURL: URL?
    private var loaded = false
    private static let limit = 500

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        do { try readIfNeeded() }
        catch { problem = "无法读取电台收藏，原数据未更改。" }
    }

    func contains(_ id: UUID) -> Bool { stations.contains { $0.id == id } }

    func toggle(_ station: RadioStation) {
        do {
            try readIfNeeded()
            var updated = stations
            if let index = updated.firstIndex(where: { $0.id == station.id }) { updated.remove(at: index) }
            else {
                guard updated.count < Self.limit else { throw PlayerIssue("最多收藏 500 个电台。") }
                updated.append(station)
            }
            try JSONEncoder().encode(updated).write(to: location(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            stations = updated; problem = nil
        } catch { problem = (error as? PlayerIssue)?.message ?? "无法保存电台收藏，原数据未更改。" }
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

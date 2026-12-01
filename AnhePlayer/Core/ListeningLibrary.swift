import Combine
import Foundation

@MainActor
final class ListeningLibrary: ObservableObject {
    struct RecentTrack: Codable, Identifiable {
        let track: Track
        let playedAt: Date
        var id: String { track.id }
    }

    private struct Contents: Codable {
        var favorites: [Track] = []
        var recent: [RecentTrack] = []
    }

    @Published private var contents = Contents()
    @Published private(set) var problem: String?
    var favorites: [Track] { contents.favorites }
    var recent: [RecentTrack] { contents.recent }
    private let storageURL: URL?
    private var loaded = false

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        do { try readIfNeeded() }
        catch { problem = "无法读取本机音乐库，原数据未更改。" }
    }

    private func location() throws -> URL {
        if let storageURL { return storageURL }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("listening-library.json")
    }

    private func readIfNeeded() throws {
        guard !loaded else { return }
        let url = try location()
        do { contents = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { }
        loaded = true
    }

    private func save(_ edit: (inout Contents) -> Void) {
        do {
            try readIfNeeded()
            var updated = contents
            edit(&updated)
            try JSONEncoder().encode(updated).write(to: location(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            contents = updated; problem = nil
        } catch { problem = "无法保存本机音乐库，原数据未更改。" }
    }

    func isFavorite(_ track: Track) -> Bool { favorites.contains { $0.id == track.id } }

    func toggleFavorite(_ track: Track) {
        guard track.source != "demo" else { return }
        save {
            if let index = $0.favorites.firstIndex(where: { $0.id == track.id }) { $0.favorites.remove(at: index) }
            else { $0.favorites.insert(track, at: 0) }
        }
    }

    func recordPlayback(_ track: Track, at date: Date = Date()) {
        guard track.source != "demo" else { return }
        save {
            $0.recent.removeAll { $0.id == track.id }
            $0.recent.insert(RecentTrack(track: track, playedAt: date), at: 0)
            if $0.recent.count > 100 { $0.recent.removeLast($0.recent.count - 100) }
        }
    }

    func removeRecent(_ track: Track) { save { $0.recent.removeAll { $0.id == track.id } } }
    func clearRecent() { save { $0.recent.removeAll() } }
}

import Combine
import Foundation

@MainActor
final class ListeningLibrary: ObservableObject {
    struct RecentTrack: Codable, Identifiable {
        let track: Track
        let playedAt: Date
        var id: String { track.id }
    }

    struct QueueSnapshot: Codable, Equatable {
        let tracks: [Track]
        let index: Int
        let seconds: Double
        var mode: PlaybackMode? = nil
        var shuffledPositions: [Int]? = nil
        var offlineOnly: Bool? = nil

        var isValid: Bool {
            seconds.isFinite && seconds >= 0 && seconds <= Double(Int32.max)
                && (tracks.isEmpty ? index == 0 && seconds == 0 : tracks.indices.contains(index))
                && !tracks.contains(where: \.isRadio)
        }
    }

    private struct Contents: Codable {
        var favorites: [Track] = []
        var recent: [RecentTrack] = []
        var queue: QueueSnapshot?
    }

    @Published private var contents = Contents()
    @Published private(set) var problem: String?
    var favorites: [Track] { contents.favorites }
    var recent: [RecentTrack] { contents.recent }
    var queue: QueueSnapshot? { contents.queue.flatMap { $0.isValid ? $0 : nil } }
    var backupFavoriteChanges: AnyPublisher<[Track], Never> {
        $contents.map(\.favorites).removeDuplicates().dropFirst().eraseToAnyPublisher()
    }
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

    @discardableResult private func save(_ edit: (inout Contents) -> Void) -> Bool {
        do {
            try readIfNeeded()
            var updated = contents
            edit(&updated)
            try JSONEncoder().encode(updated).write(to: location(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            contents = updated; problem = nil
            return true
        } catch {
            let message = "无法保存本机音乐库，原数据未更改。"
            if problem != message { problem = message }
            return false
        }
    }

    func isFavorite(_ track: Track) -> Bool { favorites.contains { $0.id == track.id } }

    func toggleFavorite(_ track: Track) {
        guard track.source != "demo", !track.isRadio else { return }
        save {
            if let index = $0.favorites.firstIndex(where: { $0.id == track.id }) { $0.favorites.remove(at: index) }
            else { $0.favorites.insert(track, at: 0) }
        }
    }

    @discardableResult func setFavorite(_ tracks: [Track], to favorite: Bool) -> Bool {
        var seen = Set<String>()
        let chosen = tracks.filter { $0.source != "demo" && !$0.isRadio && seen.insert($0.id).inserted }
        guard !chosen.isEmpty else { return false }
        let chosenIDs = Set(chosen.map(\.id))
        return save {
            if favorite {
                let existing = Set($0.favorites.map(\.id))
                $0.favorites.insert(contentsOf: chosen.filter { !existing.contains($0.id) }, at: 0)
            } else {
                $0.favorites.removeAll { chosenIDs.contains($0.id) }
            }
        }
    }

    func recordPlayback(_ track: Track, at date: Date = Date()) {
        guard track.source != "demo", !track.isRadio else { return }
        save {
            $0.recent.removeAll { $0.id == track.id }
            $0.recent.insert(RecentTrack(track: track, playedAt: date), at: 0)
            if $0.recent.count > 100 { $0.recent.removeLast($0.recent.count - 100) }
        }
    }

    func removeRecent(_ track: Track) { removeRecent([track.id]) }

    @discardableResult func removeRecent(_ ids: Set<String>) -> Bool {
        guard !ids.isEmpty else { return false }
        return save { $0.recent.removeAll { ids.contains($0.id) } }
    }

    func clearRecent() { save { $0.recent.removeAll() } }

    @discardableResult func storeQueue(_ snapshot: QueueSnapshot) -> Bool {
        guard snapshot.isValid else { return false }
        return save { $0.queue = snapshot }
    }

    func backupFavorites() throws -> [Track] {
        try readIfNeeded()
        return favorites
    }

    func prepareBackupWrite(_ values: [Track]) throws -> WebDAVLocalWrite? {
        try readIfNeeded()
        guard values != favorites else { return nil }
        var updated = contents
        updated.favorites = values
        return try WebDAVLocalWrite(url: location(), data: JSONEncoder().encode(updated)) {
            self.contents = updated; self.problem = nil
        }
    }
}

import Combine
import Foundation

struct PlaylistImportPreview {
    let title: String
    let tracks: [Track]
    let total: Int
}

@MainActor
final class LocalPlaylists: ObservableObject {
    struct Playlist: Codable, Identifiable, Equatable {
        let id: UUID
        var name: String
        var tracks: [Track] = []
        var webDAVID: String? = nil
        var backupID: String { webDAVID ?? id.uuidString.lowercased() }
    }

    @Published private(set) var lists: [Playlist] = []
    @Published private(set) var problem: String?
    private let storageURL: URL?
    private var loaded = false

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        do { try readIfNeeded() }
        catch { problem = "无法读取本地歌单；原数据未更改。" }
    }

    private func location() throws -> URL {
        if let storageURL { return storageURL }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("local-playlists.json")
    }

    private func readIfNeeded() throws {
        guard !loaded else { return }
        do {
            let decoded = try JSONDecoder().decode([Playlist].self, from: Data(contentsOf: location()))
            guard Set(decoded.map(\.id)).count == decoded.count else { throw CocoaError(.fileReadCorruptFile) }
            lists = decoded
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { }
        loaded = true
    }

    @discardableResult private func edit(_ change: (inout [Playlist]) throws -> Void) -> Bool {
        do {
            try readIfNeeded()
            var updated = lists
            try change(&updated)
            if updated != lists {
                try JSONEncoder().encode(updated).write(to: location(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                lists = updated
            }
            problem = nil
            return true
        } catch {
            problem = (error as? PlayerIssue)?.message ?? "无法保存本地歌单；原数据未更改。"
            return false
        }
    }

    private static func title(_ input: String) throws -> String {
        let title = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80, !title.contains(where: \.isNewline) else {
            throw PlayerIssue("请输入 1 至 80 字的歌单名称。")
        }
        return title
    }

    @discardableResult func create(_ name: String, with track: Track? = nil) -> Bool {
        create(name, tracks: track.map { [$0] } ?? [])
    }

    @discardableResult func create(_ name: String, tracks: [Track]) -> Bool {
        edit {
            var seen = Set<String>()
            $0.append(Playlist(id: UUID(), name: try Self.title(name), tracks: tracks.filter { seen.insert($0.id).inserted }))
        }
    }

    @discardableResult func rename(_ id: UUID, to name: String) -> Bool {
        edit {
            guard let index = $0.firstIndex(where: { $0.id == id }) else { throw PlayerIssue("找不到该歌单。") }
            $0[index].name = try Self.title(name)
        }
    }

    @discardableResult func add(_ track: Track, to id: UUID) -> Bool {
        add([track], to: id)
    }

    @discardableResult func add(_ tracks: [Track], to id: UUID) -> Bool {
        edit {
            guard let index = $0.firstIndex(where: { $0.id == id }) else { throw PlayerIssue("找不到该歌单。") }
            var seen = Set($0[index].tracks.map(\.id))
            $0[index].tracks.append(contentsOf: tracks.filter { seen.insert($0.id).inserted })
        }
    }

    func removeTrack(_ trackID: String, from id: UUID) {
        edit {
            guard let index = $0.firstIndex(where: { $0.id == id }) else { return }
            $0[index].tracks.removeAll { $0.id == trackID }
        }
    }

    func moveTracks(in id: UUID, from offsets: IndexSet, to destination: Int) {
        edit {
            guard let index = $0.firstIndex(where: { $0.id == id }),
                  let updated = ListOrdering.moving($0[index].tracks, from: offsets, to: destination) else { return }
            $0[index].tracks = updated
        }
    }

    func remove(_ id: UUID) { edit { $0.removeAll { $0.id == id } } }

    func backupPlaylists() throws -> [Playlist] {
        try readIfNeeded()
        return lists
    }

    func prepareBackupWrite(_ values: [Playlist]) throws -> WebDAVLocalWrite? {
        try readIfNeeded()
        guard values != lists else { return nil }
        return try WebDAVLocalWrite(url: location(), data: JSONEncoder().encode(values)) {
            self.lists = values; self.problem = nil
        }
    }
}

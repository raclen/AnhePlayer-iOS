import Combine
import Foundation

struct PlaylistImportPreview {
    let title: String
    let tracks: [Track]
    let total: Int
}

/// 公开在线歌单收藏。与本地歌曲歌单、WebDAV 备份完全分离，只保存可重新读取目录所需的公开元数据。
struct OnlinePlaylistFavorite: Codable, Identifiable, Equatable {
    let platform: MusicPlatform
    let sourceID: String
    var title: String
    var creator: String
    var songCount: Int?
    var artwork: String?
    // 旧收藏缺失此字段时按 0 导出，不在每次同步时生成新时间导致反复冲突。
    var bookmarkedAt: Int64? = nil

    var id: String { "\(platform.rawValue)_\(sourceID)" }
    var artworkURL: URL? {
        guard let artwork, artwork.utf8.count <= 2048, let url = URL(string: artwork),
              url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }
    var item: PlaylistSearch.Item {
        .init(platform: platform, sourceID: sourceID, title: title, creator: creator, songCount: songCount)
    }
}

@MainActor
final class OnlinePlaylistFavorites: ObservableObject {
    nonisolated static let limit = 500
    @Published private(set) var items: [OnlinePlaylistFavorite] = []
    @Published private(set) var problem: String?
    private let storageURL: URL?
    private var loaded = false

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        do { try readIfNeeded() }
        catch { problem = "无法读取收藏的在线歌单；原数据未更改。" }
    }

    private func location() throws -> URL {
        if let storageURL { return storageURL }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("online-playlist-favorites.json")
    }

    private func readIfNeeded() throws {
        guard !loaded else { return }
        do {
            let decoded = try JSONDecoder().decode([OnlinePlaylistFavorite].self, from: Data(contentsOf: location()))
            guard decoded.count <= Self.limit, Set(decoded.map(\.id)).count == decoded.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            items = decoded
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { }
        loaded = true
    }

    private func edit(_ change: (inout [OnlinePlaylistFavorite]) throws -> Void) -> Bool {
        do {
            try readIfNeeded()
            var updated = items
            try change(&updated)
            if updated != items {
                try JSONEncoder().encode(updated).write(to: location(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                items = updated
            }
            problem = nil
            return true
        } catch {
            problem = "无法保存在线歌单收藏；原数据未更改。"
            return false
        }
    }

    func contains(_ item: PlaylistSearch.Item) -> Bool {
        items.contains { $0.platform == item.platform && $0.sourceID == item.sourceID }
    }

    func companionFavorites() throws -> [OnlinePlaylistFavorite] {
        try readIfNeeded()
        return items
    }

    func prepareCompanionWrite(_ values: [OnlinePlaylistFavorite]) throws -> WebDAVLocalWrite? {
        try readIfNeeded()
        guard values.count <= Self.limit, Set(values.map(\.id)).count == values.count else {
            throw PlayerIssue("在线歌单同步数据格式无效或超过 500 张。")
        }
        guard values != items else { return nil }
        return try WebDAVLocalWrite(url: location(), data: JSONEncoder().encode(values)) {
            self.items = values; self.problem = nil
        }
    }

    @discardableResult
    func toggle(_ item: PlaylistSearch.Item, artwork: String? = nil) -> Bool {
        let artwork = artwork.flatMap { value -> String? in
            guard value.utf8.count <= 2048, let url = URL(string: value), url.scheme?.lowercased() == "https" else { return nil }
            return value
        }
        if contains(item) {
            return edit { $0.removeAll { $0.id == item.id } }
        }
        return edit {
            guard $0.count < Self.limit else { throw PlayerIssue("收藏的在线歌单最多保存 500 个。") }
            $0.append(.init(platform: item.platform, sourceID: item.sourceID, title: item.title,
                            creator: item.creator, songCount: item.songCount, artwork: artwork,
                            bookmarkedAt: WebDAVCompanion.milliseconds()))
        }
    }

    @discardableResult
    func remove(_ item: OnlinePlaylistFavorite) -> Bool {
        edit { $0.removeAll { $0.id == item.id } }
    }
}

struct PlaylistTrackBrowsing {
    enum Order: CaseIterable, Hashable {
        case original, titleAscending, titleDescending, artistAscending, artistDescending
    }

    let order: Order
    private let words: [String]

    init(query: String, order: Order) {
        self.order = order
        words = query.split(whereSeparator: \.isWhitespace).map { String($0) }
    }

    var isFiltering: Bool { !words.isEmpty }
    var allowsManualReorder: Bool { !isFiltering && order == .original }

    func visibleTracks(in tracks: [Track]) -> [Track] {
        let matches = isFiltering ? tracks.filter { track in
            words.allSatisfy { track.title.localizedStandardContains($0) || track.artist.localizedStandardContains($0) }
        } : tracks

        let key: KeyPath<Track, String>
        let ascending: Bool
        switch order {
        case .original: return matches
        case .titleAscending: key = \.title; ascending = true
        case .titleDescending: key = \.title; ascending = false
        case .artistAscending: key = \.artist; ascending = true
        case .artistDescending: key = \.artist; ascending = false
        }
        return matches.enumerated().sorted { first, second in
            let comparison = first.element[keyPath: key].localizedStandardCompare(second.element[keyPath: key])
            if comparison == .orderedSame { return first.offset < second.offset }
            return comparison == (ascending ? .orderedAscending : .orderedDescending)
        }.map(\.element)
    }
}

// 选择跟随歌曲身份；调用方始终传入完整来源列表，不能用搜索结果裁掉隐藏选项。
struct TrackSelection {
    private(set) var ids: Set<String> = []

    func tracks(in tracks: [Track]) -> [Track] { tracks.filter { ids.contains($0.id) } }

    mutating func toggle(_ id: String) {
        if !ids.insert(id).inserted { ids.remove(id) }
    }

    mutating func toggleVisible(_ visibleIDs: Set<String>) {
        if visibleIDs.isSubset(of: ids) { ids.subtract(visibleIDs) }
        else { ids.formUnion(visibleIDs) }
    }

    mutating func retain(_ tracks: [Track]) {
        if !ids.isEmpty { ids.formIntersection(tracks.map(\.id)) }
    }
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

    func clearProblem() { problem = nil }

    static func isValidName(_ input: String) -> Bool {
        (try? title(input)) != nil
    }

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
        removeTracks([trackID], from: id)
    }

    @discardableResult func removeTracks(_ trackIDs: Set<String>, from id: UUID) -> Bool {
        edit {
            guard let index = $0.firstIndex(where: { $0.id == id }) else { throw PlayerIssue("找不到该歌单。") }
            $0[index].tracks.removeAll { trackIDs.contains($0.id) }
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

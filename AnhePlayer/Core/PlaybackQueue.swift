import Foundation

struct PlaybackQueueEntry: Identifiable, Equatable {
    let id: UUID
    let track: Track

    init(id: UUID = UUID(), track: Track) {
        self.id = id
        self.track = track
    }
}

struct PlaybackQueueBrowsing {
    private let words: [String]

    init(query: String) {
        words = query.split(whereSeparator: \.isWhitespace).map { String($0) }
    }

    var isFiltering: Bool { !words.isEmpty }

    func visibleEntries(in entries: [PlaybackQueueEntry]) -> [PlaybackQueueEntry] {
        guard isFiltering else { return entries }
        return entries.filter { entry in
            words.allSatisfy { entry.track.title.localizedStandardContains($0) || entry.track.artist.localizedStandardContains($0) }
        }
    }
}

struct PlaybackQueueSelection {
    private(set) var ids: Set<UUID> = []

    mutating func toggle(_ id: UUID) {
        if !ids.insert(id).inserted { ids.remove(id) }
    }

    mutating func toggleVisible(_ visibleIDs: Set<UUID>) {
        if visibleIDs.isSubset(of: ids) { ids.subtract(visibleIDs) }
        else { ids.formUnion(visibleIDs) }
    }

    mutating func retain(_ entries: [PlaybackQueueEntry]) {
        if !ids.isEmpty { ids.formIntersection(entries.map(\.id)) }
    }
}

struct PlaybackQueueRemoval {
    let entries: [PlaybackQueueEntry]
    let currentID: UUID?
    let shouldAutoplay: Bool

    init?(entries: [PlaybackQueueEntry], currentID: UUID, removing: Set<UUID>, order: PlaybackOrder) {
        let ids = entries.map(\.id)
        let originalIDs = Set(ids)
        guard originalIDs.count == ids.count, originalIDs.contains(currentID),
              !originalIDs.isDisjoint(with: removing) else { return nil }
        let traversal = order.traversal(in: ids)
        guard traversal.count == ids.count, Set(traversal) == originalIDs,
              let position = traversal.firstIndex(of: currentID) else { return nil }
        let remaining = entries.filter { !removing.contains($0.id) }
        self.entries = remaining
        if !removing.contains(currentID) {
            self.currentID = currentID
            shouldAutoplay = true
            return
        }
        let remainingIDs = Set(remaining.map(\.id))
        var following = Array(traversal.dropFirst(position + 1))
        if order.mode == .repeatAll || order.mode == .shuffle {
            following.append(contentsOf: traversal.prefix(position))
        }
        // 跳过整组被移除的条目；顺序模式走到末尾时仅停留在最后一个剩余项，不自动重播。
        let successor = following.first { remainingIDs.contains($0) }
        self.currentID = successor ?? remaining.last?.id
        shouldAutoplay = successor != nil
    }
}

struct PlaybackQueueSearchInsertion {
    let entries: [PlaybackQueueEntry]
    let targetIndex: Int
    let targetID: UUID
    let insertedNextID: UUID?
    let replacedExisting: Bool

    // 搜索单曲插播：队列已有同曲则跳到该项并补齐缺失信息，否则插到当前播放项之后。
    static func plan(track: Track, in entries: [PlaybackQueueEntry], currentIndex: Int) -> Self {
        if let existingIndex = entries.firstIndex(where: { $0.track.id == track.id }) {
            var updated = entries
            let existing = entries[existingIndex]
            let merged = Self.mergeMetadata(existing: existing.track, incoming: track)
            if merged != existing.track {
                updated[existingIndex] = PlaybackQueueEntry(id: existing.id, track: merged)
            }
            return Self(entries: updated, targetIndex: existingIndex, targetID: existing.id,
                        insertedNextID: nil, replacedExisting: true)
        }
        let newEntry = PlaybackQueueEntry(track: track)
        guard !entries.isEmpty else {
            return Self(entries: [newEntry], targetIndex: 0, targetID: newEntry.id,
                        insertedNextID: nil, replacedExisting: false)
        }
        let safeCurrent = entries.indices.contains(currentIndex) ? currentIndex : entries.count - 1
        let insertAt = min(safeCurrent + 1, entries.count)
        var updated = entries
        updated.insert(newEntry, at: insertAt)
        return Self(entries: updated, targetIndex: insertAt, targetID: newEntry.id,
                    insertedNextID: newEntry.id, replacedExisting: false)
    }

    private static func mergeMetadata(existing: Track, incoming: Track) -> Track {
        guard existing.sourceData == nil, let incomingData = incoming.sourceData else { return existing }
        return Track(source: existing.source, sourceId: existing.sourceId,
                     title: existing.title.isEmpty ? incoming.title : existing.title,
                     artist: existing.artist.isEmpty ? incoming.artist : existing.artist,
                     seconds: existing.seconds > 0 ? existing.seconds : incoming.seconds,
                     sourceData: incomingData, backupOrigin: existing.backupOrigin)
    }
}

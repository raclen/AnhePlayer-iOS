import Foundation

enum ListOrdering {
    static func moving<Element>(_ rows: [Element], from offsets: IndexSet, to destination: Int) -> [Element]? {
        guard !offsets.isEmpty, (0...rows.count).contains(destination),
              offsets.allSatisfy({ rows.indices.contains($0) }) else { return nil }
        let moving = offsets.map { rows[$0] }
        var remaining = rows.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        // SwiftUI 的目标位置来自移动前的列表，需要扣掉原先在其前方的移动项。
        let insertion = destination - offsets.filter { $0 < destination }.count
        remaining.insert(contentsOf: moving, at: insertion)
        return remaining
    }
}

enum PlaybackMode: String, CaseIterable, Codable, Hashable {
    case sequential, repeatAll, repeatOne, shuffle

    var title: String {
        switch self {
        case .sequential: return "顺序播放"
        case .repeatAll: return "列表循环"
        case .repeatOne: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }

    var symbol: String {
        switch self {
        case .sequential: return "arrow.right"
        case .repeatAll: return "repeat"
        case .repeatOne: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }
}

struct PlaybackOrder {
    let mode: PlaybackMode
    private var shuffled: [UUID] = []

    init(_ mode: PlaybackMode = .sequential, ids: [UUID] = [], current: UUID? = nil, savedOrder: [Int]? = nil) {
        self.mode = mode
        guard mode == .shuffle else { return }
        if let savedOrder, savedOrder.count == ids.count, Set(savedOrder).count == ids.count,
           savedOrder.allSatisfy({ ids.indices.contains($0) }) {
            shuffled = savedOrder.map { ids[$0] }
        } else {
            shuffled = ids.filter { $0 != current }.shuffled()
            if let current, ids.contains(current) { shuffled.insert(current, at: 0) }
        }
    }

    func traversal(in ids: [UUID]) -> [UUID] { mode == .shuffle ? shuffled : ids }

    mutating func reconcile(with ids: [UUID], current: UUID, playNext: [UUID] = []) {
        guard mode == .shuffle else { return }
        let valid = Set(ids)
        shuffled.removeAll { !valid.contains($0) }
        let existing = Set(shuffled)
        shuffled.append(contentsOf: ids.filter { !existing.contains($0) })
        var seen = Set<UUID>()
        let next = playNext.filter { $0 != current && valid.contains($0) && seen.insert($0).inserted }
        if !next.isEmpty {
            let nextIDs = Set(next)
            shuffled.removeAll { nextIDs.contains($0) }
            if let anchor = shuffled.firstIndex(of: current) { shuffled.insert(contentsOf: next, at: anchor + 1) }
            else { shuffled.append(contentsOf: next) }
        }
    }

    func savedOrder(in ids: [UUID]) -> [Int]? {
        guard mode == .shuffle else { return nil }
        let positions = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
        return shuffled.compactMap { positions[$0] }
    }

    func next(after current: UUID, in ids: [UUID]) -> UUID? {
        if mode == .repeatOne { return ids.contains(current) ? current : nil }
        return adjacent(to: current, direction: 1, in: ids, automatic: true)
    }

    func skip(_ direction: Int, from current: UUID, in ids: [UUID]) -> UUID? {
        guard ids.count > 1 else { return nil }
        return adjacent(to: current, direction: direction, in: ids, automatic: false)
    }

    private func adjacent(to current: UUID, direction: Int, in ids: [UUID], automatic: Bool) -> UUID? {
        guard direction == -1 || direction == 1 else { return nil }
        let order = traversal(in: ids)
        guard let index = order.firstIndex(of: current) else { return nil }
        let target = index + direction
        if order.indices.contains(target) { return order[target] }
        guard mode == .repeatAll || mode == .shuffle, automatic || order.count > 1 else { return nil }
        return direction > 0 ? order.first : order.last
    }
}

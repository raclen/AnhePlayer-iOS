import Foundation

// 与普通在线曲目的原身份分离，替代曲目及 URL 仅存在当前原生播放窗口的内存中。
struct OnlinePlaybackRoute: Sendable {
    let track: Track
    let url: URL
    let upgradedToHTTPS: Bool
}

enum OnlinePlaybackMatch {
    private struct Title {
        let full: String
        let base: String
        let versions: Set<Int>
    }

    private static let separators = #"[\s,、/;&+|·:：~—–.!?。…-]+$"#
    private static let bracket = #"\(([^()]*)\)$|\[([^\[\]]*)\]$|【([^【】]*)】$"#
    private static let versions: [(String, String)] = [
        ("live|concert", "演唱会|现场"), ("a\\s*capp?ella", "清唱|无伴奏"),
        ("instrumental", "伴奏"), ("karaoke", "卡拉ok"), ("", "纯音乐"),
        ("dj", ""), ("remix", "混音"), ("cover", "翻唱"), ("clip|snippet", "片段|节选"),
        ("preview|trial", "试听"), ("ringtone", "铃声"), ("acoustic|unplugged", "不插电"),
        ("demo", "小样"), ("remaster(?:ed)?", "重制"), ("re[ -]?record(?:ed|ing)?", "重录"),
        ("radio\\s+edit", "电台剪辑"), ("extended(?:\\s+mix)?", "加长"),
        ("sped\\s+up|speed\\s+up|speedup", "加速"), ("slowed(?:\\s+down)?", "慢速|降速")
    ]
    private static let markers: [NSRegularExpression] = versions.map { english, chinese in
        let word = #"(?<![\p{Latin}\p{N}\p{M}])(?:"# + english + #")(?![\p{Latin}\p{N}\p{M}])"#
        let pattern = english.isEmpty ? chinese : (chinese.isEmpty ? word : word + "|" + chinese)
        return try! NSRegularExpression(pattern: "(?:" + pattern + #")(?:\s*(?:版本|版|version|ver\.?))?$"#)
    }
    private static let unknownArtists: Set<String> = [
        "unknown", "unknownartist", "unknownartists", "未知", "未知歌手", "未知艺人",
        "群星", "variousartists", "佚名", "不详", "na", "null", "none"
    ]

    static func eligible(_ track: Track) -> Bool {
        guard MusicPlatform(rawValue: track.source) != nil,
              let info = track.sourceData, info.source == track.source else { return false }
        return ![track.sourceId, info.id, info.songmid, info.meta.songId].contains { $0.hasPrefix("kgc_") }
    }

    static func normalize(_ raw: String) -> String {
        let width = raw.precomposedStringWithCompatibilityMapping
        let simplified = width.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? width
        return simplified.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func compact(_ raw: String) -> String {
        normalize(raw).unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    static func artistTokens(_ raw: String) -> [String] {
        let text = normalize(raw)
        guard !unknownArtists.contains(compact(text)) else { return [] }
        let separated = text.replacingOccurrences(of: #"[/,、&;|+]|\s+(?:feat\.?|ft\.?|featuring)\s+"#,
                                                  with: "\n", options: .regularExpression)
        return separated.components(separatedBy: "\n").compactMap { name in
            let token = name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
                .map(String.init).joined().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty || unknownArtists.contains(compact(token)) ? nil : token
        }
    }

    private static func strip(_ text: String) -> String {
        text.replacingOccurrences(of: separators, with: "", options: .regularExpression)
    }

    private static func peel(_ text: String) -> (String, Set<Int>) {
        var prefix = strip(text), tags = Set<Int>()
        while !prefix.isEmpty {
            let range = NSRange(prefix.startIndex..., in: prefix)
            let matches = markers.enumerated().compactMap { index, marker -> (Int, NSRange)? in
                marker.firstMatch(in: prefix, range: range).map { (index, $0.range) }
            }
            guard let match = matches.min(by: { $0.1.location < $1.1.location }),
                  let swiftRange = Range(match.1, in: prefix) else { break }
            tags.insert(match.0); prefix = strip(String(prefix[..<swiftRange.lowerBound]))
        }
        return (prefix, tags)
    }

    private static func title(_ raw: String) -> Title {
        let normalized = normalize(raw)
        var base = strip(normalized), tags = Set<Int>()
        let brackets = try! NSRegularExpression(pattern: bracket)
        while !base.isEmpty {
            if let match = brackets.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)),
               let range = Range(match.range, in: base) {
                let content = (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: base) }
                    .map { String(base[$0]) }.first ?? ""
                let (prefix, suffixes) = peel(content)
                // 地点、年份、未知副标题不能被顺手删掉。
                guard prefix.isEmpty, !suffixes.isEmpty else { break }
                base = strip(String(base[..<range.lowerBound])); tags.formUnion(suffixes)
            } else {
                let (prefix, suffixes) = peel(base)
                guard !suffixes.isEmpty, !compact(prefix).isEmpty else { break }
                base = prefix; tags.formUnion(suffixes)
            }
        }
        return Title(full: compact(normalized), base: compact(base), versions: tags)
    }

    static func candidates(_ tracks: [Track], for original: Track, platform: MusicPlatform) -> [Track] {
        let target = title(original.title), artists = artistTokens(original.artist)
        guard !target.base.isEmpty else { return [] }
        var seen = Set<String>()
        return tracks.filter { track in
            guard track.source == platform.rawValue, eligible(track), !track.sourceId.isEmpty,
                  track.sourceData?.meta.songId.isEmpty == false else { return false }
            let candidate = title(track.title), difference = abs(Double(original.seconds) - Double(track.seconds))
            let known = original.seconds > 0 && track.seconds > 0
            guard target.base == candidate.base, target.versions == candidate.versions,
                  !known || difference <= 5 else { return false }
            if artists.isEmpty {
                guard known, target.full == candidate.full else { return false }
            } else if Set(artists) != Set(artistTokens(track.artist)) { return false }
            return seen.insert(track.id).inserted
        }.sorted { lhs, rhs in
            func score(_ track: Track) -> [Double] {
                [normalize(track.title) == normalize(original.title) ? 0 : (title(track.title).full == target.full ? 1 : 2),
                 artistTokens(track.artist) == artists ? 0 : 1,
                 compact(track.sourceData?.meta.albumName ?? "") == compact(original.sourceData?.meta.albumName ?? "") ? 0 : 1,
                 original.seconds > 0 && track.seconds > 0 ? abs(Double(original.seconds) - Double(track.seconds)) : .greatestFiniteMagnitude,
                 Double(tracks.firstIndex(of: track) ?? 0)]
            }
            return score(lhs).lexicographicallyPrecedes(score(rhs))
        }.prefix(2).map { $0 }
    }
}

@MainActor
final class OnlinePlaybackRecovery {
    typealias Search = @MainActor (String, MusicPlatform) async throws -> [Track]
    typealias Resolve = @MainActor (Track, TimeInterval) async throws -> OnlinePlaybackRoute
    typealias Stage = @MainActor (MusicPlatform, PlaybackLogStatus, PlaybackLogFailure?) -> Void
    static let totalLimit: TimeInterval = 30
    static let startupLimit: TimeInterval = 8
    static let stableLimit: TimeInterval = 30
    let entryID: UUID
    let original: Track
    private(set) var deadline: TimeInterval
    private(set) var attemptedPlatforms = Set<MusicPlatform>()
    private(set) var canBeginNewCycle = false
    private var excludedPlatforms = Set<MusicPlatform>()
    private var activePlatform: MusicPlatform?
    private var pending: [Track] = []
    private var stableSince: TimeInterval?
    private var lastStableSample: TimeInterval?
    private let search: Search
    private let resolve: Resolve
    private let now: @MainActor () -> TimeInterval
    private let stage: Stage
    private var busy = false

    init(entryID: UUID, original: Track, now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         search: @escaping Search, resolve: @escaping Resolve, stage: @escaping Stage = { _, _, _ in }) {
        self.entryID = entryID; self.original = original; self.now = now
        self.search = search; self.resolve = resolve; self.stage = stage
        deadline = now() + Self.totalLimit
        if let platform = MusicPlatform(rawValue: original.source) { excludedPlatforms.insert(platform) }
    }

    var remaining: TimeInterval { max(0, deadline - now()) }

    // 稳定起播只授予下一轮资格，不让正常收听提前消耗下一次失败的恢复预算。
    func observe(advancing: Bool, platform: MusicPlatform? = nil) {
        let time = now()
        guard advancing else { stableSince = nil; lastStableSample = nil; return }
        if let platform { activePlatform = platform }
        guard !canBeginNewCycle else { return }
        if let previous = lastStableSample, time - previous > 2 { stableSince = nil }
        if stableSince == nil { stableSince = time }
        lastStableSample = time
        if let since = stableSince, time - since >= Self.stableLimit {
            canBeginNewCycle = true; stableSince = nil
        }
    }

    // 由当前归属核验后的失败调用；新周期仍排除原平台及刚刚失效的成功平台。
    func beginFailure() {
        guard canBeginNewCycle else { return }
        canBeginNewCycle = false; attemptedPlatforms.removeAll(); pending = []
        excludedPlatforms.removeAll()
        if let platform = MusicPlatform(rawValue: original.source) { excludedPlatforms.insert(platform) }
        if let activePlatform { excludedPlatforms.insert(activePlatform) }
        stableSince = nil; lastStableSample = nil; deadline = now() + Self.totalLimit
    }

    func next() async throws -> OnlinePlaybackRoute? {
        try Task.checkCancellation()
        beginFailure()
        guard OnlinePlaybackMatch.eligible(original), remaining > 0 else { return nil }
        // 取消的传输可能仍在清理。等待其释放与搜索共用原预算，busy 不是“没有候选”。
        let waitingUntil = ProcessInfo.processInfo.systemUptime + remaining
        while busy {
            try Task.checkCancellation()
            guard remaining > 0, ProcessInfo.processInfo.systemUptime < waitingUntil else { throw Timeout() }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try Task.checkCancellation()
        guard remaining > 0 else { return nil }
        busy = true
        defer { busy = false }
        observe(advancing: false)
        while remaining > 0 {
            try Task.checkCancellation()
            if !pending.isEmpty {
                let candidate = pending.removeFirst()
                guard let platform = MusicPlatform(rawValue: candidate.source) else { continue }
                stage(platform, .resolving, nil)
                do {
                    let limit = min(4.5, remaining)
                    let route = try await Self.timed(limit) { try await self.resolve(candidate, limit) }
                    try Task.checkCancellation()
                    guard remaining > 0 else { return nil }
                    guard route.track == candidate, route.url.scheme?.lowercased() == "https" else {
                        stage(platform, .failed, .resolve); continue
                    }
                    stage(platform, .loading, nil)
                    return route
                } catch is CancellationError { throw CancellationError() }
                catch { try Task.checkCancellation(); stage(platform, .failed, .resolve) }
                continue
            }
            let platforms: [MusicPlatform] = [.kugou, .qq, .kuwo, .netease, .qishui]
            guard attemptedPlatforms.count < 3,
                  let platform = platforms.first(where: { !excludedPlatforms.contains($0) && !attemptedPlatforms.contains($0) }) else { return nil }
            attemptedPlatforms.insert(platform)
            stage(platform, .searching, nil)
            do {
                let keyword = ([original.title.trimmingCharacters(in: .whitespacesAndNewlines)] + OnlinePlaybackMatch.artistTokens(original.artist)).joined(separator: " ")
                let tracks = try await Self.timed(min(3.5, remaining)) { try await self.search(keyword, platform) }
                try Task.checkCancellation()
                guard remaining > 0 else { return nil }
                pending = OnlinePlaybackMatch.candidates(tracks, for: original, platform: platform)
                if pending.isEmpty { stage(platform, .noMatch, nil) }
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation(); stage(platform, .failed, .search) }
        }
        return nil
    }

    private struct Timeout: Error {}
    private static func timed<T: Sendable>(_ seconds: TimeInterval,
                                          _ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        guard seconds > 0 else { throw Timeout() }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw Timeout()
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw CancellationError() }
            return value
        }
    }
}

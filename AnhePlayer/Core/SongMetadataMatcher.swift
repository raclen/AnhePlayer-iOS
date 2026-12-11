import Foundation

actor SongMetadataMatcher {
    enum Kind: String, Hashable, Sendable {
        case lyrics = "歌词", artwork = "封面"

        var preferenceKey: String { self == .lyrics ? "auto-match-lyrics" : "auto-match-artwork" }
    }

    enum Material: Sendable {
        case lyrics(SongLyrics)
        case artwork(Data)
    }

    struct Query: Sendable {
        let title, artist: String

        init(title: String, artist: String) {
            self.title = Self.clean(title, limit: 96)
            self.artist = Self.clean(artist, limit: 64)
        }

        private static func clean(_ text: String, limit: Int) -> String {
            String(text.prefix(limit)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        var keyword: String { artist.isEmpty ? title : "\(title) \(artist)" }
    }

    struct Candidate: Identifiable, Sendable {
        let track: Track
        let score: Int
        let distance: Int?
        let strict: Bool
        var id: String { track.id }
    }

    static let shared = SongMetadataMatcher()
    static let platforms: [MusicPlatform] = [.qq, .netease, .kugou, .kuwo]
    private static let transport = SongPresentationTransport(session: Web.session(allowsRedirects: false, resourceTimeout: 8))
    private static let locale = Locale(identifier: "en_US_POSIX")
    private static let formatMarkers = ["现场", "演唱会", "现场版", "伴奏", "纯音乐", "翻唱", "重制", "加速", "降调", "不插电"]
    private static let editionWords = try! NSRegularExpression(pattern: #"\b(?:live|instrumental|karaoke|cover|remix|dj|demo|acoustic|unplugged|re[- ]?recorded|sped[ -]up|slowed)\b"#)
    private static let editionSuffix = try! NSRegularExpression(pattern: #"(?i)\s*(?:\(([^()]*)\)|\[([^\[\]]*)\]|\s[-–—]\s([^\r\n]*))\s*$"#)

    typealias Search = @Sendable (MusicPlatform, String) async throws -> [Track]
    typealias Fetch = @Sendable (Track, Kind) async throws -> Material?
    private struct CacheEntry {
        let tracks: [Track]
        let expires: Date
    }

    private let search: Search
    private let fetch: Fetch
    private let offlineFetch: Fetch
    private var cache: [String: CacheEntry] = [:]

    init(search: @escaping Search = { try await SongMetadataMatcher.publicSearch($0, query: $1) },
         fetch: @escaping Fetch = { try await SongMetadataMatcher.publicMaterial($0, kind: $1) },
         offlineFetch: @escaping Fetch = { try await SongMetadataMatcher.publicMaterial($0, kind: $1, using: .offline) }) {
        self.search = search; self.fetch = fetch; self.offlineFetch = offlineFetch
    }

    nonisolated static func supports(_ track: Track) -> Bool {
        track.isLocal || MusicPlatform(rawValue: track.source) != nil
    }

    nonisolated static func queries(for track: Track) -> [Query] {
        let original = Query(title: track.title, artist: track.artist)
        guard !original.title.isEmpty, artists(original.artist).isEmpty, track.isLocal else { return [original] }
        for divider in [" - ", " – ", " — ", "－", "-"] {
            let parts = original.title.components(separatedBy: divider).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts.contains(where: { $0.isEmpty || isEdition($0) }) else { continue }
            return [Query(title: parts[1], artist: parts[0]), Query(title: parts[0], artist: parts[1])]
        }
        return [Query(title: original.title, artist: "")]
    }

    func candidates(for track: Track, query: Query, refresh: Bool = false) async throws -> [Candidate] {
        guard Self.supports(track), !query.title.isEmpty else { return [] }
        let found = try await lookup(query.keyword, refresh: refresh)
        return Self.rank(found, for: track, query: query)
    }

    func automatic(for track: Track, kind: Kind) async throws -> Material? {
        guard Self.supports(track), track.seconds > 0 else { return nil }
        let queries = Self.queries(for: track).filter { !Self.artists($0.artist).isEmpty }
        guard let query = queries.first else { return nil }
        // 正反拆出的词组相同，只搜索一次；两种解释同时成立时不自动决定。
        let found = try await lookup(query.keyword, refresh: false)
        let alternatives = queries.map { Self.rank(found, for: track, query: $0) }.filter { $0.contains(where: \.strict) }
        guard alternatives.count == 1, let ranked = alternatives.first else { return nil }
        let album = Self.key(track.sourceData?.meta.albumName ?? "")
        let eligible = ranked.filter { candidate in
            let other = Self.key(candidate.track.sourceData?.meta.albumName ?? "")
            return kind == .lyrics || album.isEmpty || other.isEmpty || album == other
        }
        let choices = Self.unambiguous(eligible)
        for candidate in choices.prefix(3) {
            try Task.checkCancellation()
            if let result = try? await fetch(candidate.track, kind) {
                try Task.checkCancellation()
                return result
            }
        }
        try Task.checkCancellation()
        return nil
    }

    func material(for candidate: Candidate, kind: Kind) async throws -> Material? {
        try Task.checkCancellation()
        guard Self.platforms.contains(where: { $0.rawValue == candidate.track.source }) else { return nil }
        let result = try await fetch(candidate.track, kind)
        try Task.checkCancellation()
        return result
    }

    func materialForOfflineStorage(for candidate: Candidate, kind: Kind) async throws -> Material? {
        try Task.checkCancellation()
        guard Self.platforms.contains(where: { $0.rawValue == candidate.track.source }) else { return nil }
        // 不复用预览 fetch、在线请求缓存、请求地址或响应原文。
        guard let material = try await offlineFetch(candidate.track, kind) else { return nil }
        try Task.checkCancellation()
        switch (kind, material) {
        case (.lyrics, .lyrics), (.artwork, .artwork): return material
        default: return nil
        }
    }

    private func lookup(_ keyword: String, refresh: Bool) async throws -> [Track] {
        try Task.checkCancellation()
        let now = Date.now
        if !refresh, let saved = cache[keyword], saved.expires > now { return saved.tracks }
        let search = search
        let tracks = await withTaskGroup(of: [Track].self, returning: [Track].self) { group in
            for platform in Self.platforms {
                group.addTask {
                    guard let values = try? await search(platform, keyword), !Task.isCancelled else { return [] }
                    return Array(values.prefix(15)).filter { $0.source == platform.rawValue }
                }
            }
            var found: [Track] = []
            for await page in group { found.append(contentsOf: page) }
            return found
        }
        try Task.checkCancellation()
        // 只短暂保留脱离响应的目录曲目，不缓存歌词/封面字节、失败原因或请求日志。
        cache = cache.filter { $0.value.expires > now }
        if cache.count >= 24, let earliest = cache.min(by: { $0.value.expires < $1.value.expires })?.key { cache[earliest] = nil }
        cache[keyword] = CacheEntry(tracks: tracks, expires: .now.addingTimeInterval(tracks.isEmpty ? 30 : 180))
        return tracks
    }

    nonisolated static func rank(_ tracks: [Track], for target: Track, query: Query) -> [Candidate] {
        let expected = titleParts(query.title)
        let expectedArtists = artists(query.artist)
        let targetEdition = expected.edition.isEmpty ? edition(in: target.sourceData?.meta.albumName ?? "") : expected.edition
        guard !expected.base.isEmpty else { return [] }
        var seen = Set<String>()
        return tracks.compactMap { track -> Candidate? in
            guard track.id != target.id, platforms.contains(where: { $0.rawValue == track.source }), seen.insert(track.id).inserted else { return nil }
            let title = titleParts(track.title)
            let exact = title.base == expected.base
            guard exact || (expected.base.count >= 2 && (title.base.contains(expected.base) || (title.base.count >= 2 && expected.base.contains(title.base)))) else { return nil }
            let singers = artists(track.artist)
            let agree = !expectedArtists.isEmpty && expectedArtists == singers
            let overlap = !expectedArtists.isDisjoint(with: singers)
            let candidateEdition = title.edition.isEmpty ? edition(in: track.sourceData?.meta.albumName ?? "") : title.edition
            let sameEdition = expected.edition == title.edition && targetEdition == candidateEdition
            let distance = (1...Int(Int32.max)).contains(target.seconds) && (1...Int(Int32.max)).contains(track.seconds)
                ? abs(target.seconds - track.seconds) : nil
            let tolerance = min(6, max(2, target.seconds / 50))
            let strict = exact && agree && sameEdition && (distance.map { $0 <= tolerance } ?? false)
            let score = (exact ? 48 : 22) + (agree ? 32 : (overlap ? 12 : 0)) + (sameEdition ? 10 : 0)
                + (distance.map { max(0, 16 - $0) } ?? 0)
            return Candidate(track: track, score: score, distance: distance, strict: strict)
        }.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            let rankA = platforms.firstIndex(where: { $0.rawValue == a.track.source }) ?? .max
            let rankB = platforms.firstIndex(where: { $0.rawValue == b.track.source }) ?? .max
            return rankA == rankB ? a.id < b.id : rankA < rankB
        }
    }

    nonisolated static func unambiguous(_ ranked: [Candidate]) -> [Candidate] {
        let exact = ranked.filter(\.strict)
        // 同平台多个不同 ID 和几乎相同的时长无法判定；交给手动选择。
        return exact.filter { winner in
            let alternatives = exact.filter { $0.track.source == winner.track.source }
            guard alternatives.first?.id == winner.id else { return false }
            if let other = alternatives.dropFirst().first { return winner.score - other.score >= 3 }
            return true
        }
    }

    private nonisolated static func folded(_ text: String) -> String {
        String(text.prefix(512)).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
    }

    private nonisolated static func key(_ text: String) -> String {
        var key = ""
        key.unicodeScalars.append(contentsOf: folded(text).unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        return key
    }

    private nonisolated static func artists(_ text: String) -> Set<String> {
        let split = folded(text).replacingOccurrences(of: #"\s+(?:feat\.?|ft\.?|with|and)\s+|[/、,&;，；]"#, with: "|", options: .regularExpression)
        return Set(split.components(separatedBy: "|").map(key).filter { !["", "未知", "未知歌手", "佚名", "unknown", "unknownartist", "variousartists"].contains($0) })
    }

    private nonisolated static func isEdition(_ text: String) -> Bool {
        let value = folded(text)
        return formatMarkers.contains { value.contains($0) }
            || editionWords.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }

    private nonisolated static func edition(in album: String) -> String { isEdition(album) ? key(album) : "" }

    private nonisolated static func titleParts(_ raw: String) -> (base: String, edition: String) {
        var title = folded(raw), suffixes: [String] = []
        for _ in 0..<3 {
            guard let match = editionSuffix.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
                  let whole = Range(match.range, in: title),
                  let field = (1...3).compactMap({ Range(match.range(at: $0), in: title) }).first,
                  isEdition(String(title[field])) else { break }
            suffixes.insert(key(String(title[field])), at: 0)
            title.removeSubrange(whole)
        }
        return (key(title), suffixes.joined(separator: "/"))
    }

    private static func publicSearch(_ platform: MusicPlatform, query: String) async throws -> [Track] {
        let request: URLRequest
        switch platform {
        case .netease: request = try NeteaseCatalog.request(for: query)
        case .qq: request = try QQCatalog.request(for: query, offset: 0)
        case .kuwo, .kugou: request = try KugouKuwoCatalog.request(for: query, platform: platform, offset: 0)
        case .qishui: return []
        }
        let data = try await transport.read(request, failure: "目录暂不可用。")
        switch platform {
        case .netease: return try NeteaseCatalog.parse(data).tracks
        case .qq: return try QQCatalog.parse(data, offset: 0).tracks
        case .kuwo, .kugou: return try KugouKuwoCatalog.parse(data, platform: platform, offset: 0).tracks
        case .qishui: return []
        }
    }

    private static func publicMaterial(_ track: Track, kind: Kind, using transport: SongPresentationTransport = SongMetadataMatcher.transport) async throws -> Material? {
        switch kind {
        case .lyrics: return try await SongLyrics.load(for: track, using: transport).map { .lyrics($0) }
        case .artwork:
            guard let image = try await SongArtwork.load(for: track, using: transport),
                  let thumbnail = SongArtworkImage.jpegThumbnail(image) else { return nil }
            return .artwork(thumbnail)
        }
    }
}

import Foundation
import ImageIO

struct OfflineSongPresentation: Sendable {
    struct Update {
        let hasLyrics, hasArtwork, changed: Bool
    }

    let directory: URL
    private let lyricsName: String
    private let artworkName: String
    private static let lyricsLimit = 512 * 1024
    private static let artworkLimit = 2 * 1024 * 1024

    init(directory: URL, matched: Bool = false) {
        self.directory = directory
        lyricsName = matched ? "matched-lyrics.json" : "lyrics.json"
        artworkName = matched ? "matched-cover.jpg" : "cover.jpg"
    }

    func lyrics() -> SongLyrics? {
        guard let data = read(lyricsName, limit: Self.lyricsLimit),
              let lyrics = try? JSONDecoder().decode(SongLyrics.self, from: data), Self.validLyrics(lyrics) else { return nil }
        return lyrics
    }

    func artwork() -> Data? {
        guard let data = read(artworkName, limit: Self.artworkLimit), SongArtworkImage.source(data, maxDimension: 640) != nil else { return nil }
        return data
    }

    func fill(for track: Track, using transport: SongPresentationTransport, existingArtwork: Data? = nil) async throws -> Update {
        try Task.checkCancellation()
        let oldLyrics = lyrics() != nil, oldArtwork = artwork() != nil
        let transport = SongPresentationTransport(session: transport.session, forOfflineStorage: true)
        async let newLyrics: SongLyrics? = oldLyrics ? nil : (try? await SongLyrics.load(for: track, using: transport))
        @Sendable func artworkCandidate() async -> Data? {
            if oldArtwork { return nil }
            if let existingArtwork { return existingArtwork }
            return try? await SongArtwork.load(for: track, using: transport)
        }
        async let newArtwork = artworkCandidate()
        let (fetchedLyrics, fetchedArtwork) = await (newLyrics, newArtwork)
        let cover = fetchedArtwork.flatMap(SongArtworkImage.jpegThumbnail)
        try Task.checkCancellation()
        // 资料彼此独立；坏数据和写入错误都不能使已保存的音频失效。
        var lyricsSaved = false, artworkSaved = false
        if let fetchedLyrics, Self.validLyrics(fetchedLyrics), let data = try? JSONEncoder().encode(fetchedLyrics) {
            lyricsSaved = write(data, as: lyricsName, limit: Self.lyricsLimit)
        }
        if let cover { artworkSaved = write(cover, as: artworkName, limit: Self.artworkLimit) }
        return Update(hasLyrics: oldLyrics || lyricsSaved, hasArtwork: oldArtwork || artworkSaved, changed: lyricsSaved || artworkSaved)
    }

    // 调用方必须先经 offline 传输复取，禁止把在线预览字节直接交给持久化入口。
    func saveMissing(_ material: SongMetadataMatcher.Material) -> Bool {
        switch material {
        case .lyrics(let lyrics):
            guard Self.validLyrics(lyrics), let data = try? JSONEncoder().encode(lyrics) else { return false }
            return write(data, as: lyricsName, limit: Self.lyricsLimit, preservingExisting: true)
        case .artwork(let data):
            guard let thumbnail = SongArtworkImage.jpegThumbnail(data) else { return false }
            return write(thumbnail, as: artworkName, limit: Self.artworkLimit, preservingExisting: true)
        }
    }

    private func read(_ name: String, limit: Int) -> Data? {
        let url = directory.appendingPathComponent(name)
        guard let folder = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              folder.isDirectory == true, folder.isSymbolicLink != true,
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, (1...limit).contains(size),
              let reader = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? reader.close() }
        guard let data = try? reader.read(upToCount: limit + 1), data.count == size else { return nil }
        return data
    }

    private func write(_ data: Data, as name: String, limit: Int, preservingExisting: Bool = false) -> Bool {
        let url = directory.appendingPathComponent(name)
        guard (1...limit).contains(data.count),
              let info = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink != true,
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return false }
        do {
            if preservingExisting {
                let stage = directory.appendingPathComponent(".presentation-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: stage) }
                try data.write(to: stage, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                // moveItem 拒绝已有目标，避免保存期间新导入/并发保存的资料被覆盖。
                try FileManager.default.moveItem(at: stage, to: url)
            } else {
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            return true
        } catch { return false }
    }

    private static func validLyrics(_ lyrics: SongLyrics) -> Bool {
        switch lyrics {
        case .plain(let text): return !text.isEmpty && !text.contains("\0")
        case .timed(let lines):
            guard lines.count <= 4096 else { return false }
            var previous = 0.0
            for line in lines {
                guard line.seconds.isFinite, (previous...Double(Int32.max)).contains(line.seconds),
                      !line.text.isEmpty, !line.text.contains("\0") else { return false }
                previous = line.seconds
            }
            return !lines.isEmpty
        }
    }
}

enum SongArtworkImage {
    static func source(_ data: Data, maxDimension: Int) -> CGImageSource? {
        guard (1...(4 * 1024 * 1024)).contains(data.count),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, let type = CGImageSourceGetType(source),
              ["public.jpeg", "public.png", "org.webmproject.webp", "public.heic"].contains(type as String),
              CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...maxDimension).contains(width), (1...maxDimension).contains(height) else { return nil }
        return source
    }

    static func thumbnail(_ data: Data) -> CGImage? {
        guard let source = Self.source(data, maxDimension: 4096) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640, kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    static func jpegThumbnail(_ data: Data) -> Data? {
        guard let image = thumbnail(data) else { return nil }
        let output = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(output as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(writer) ? output as Data : nil
    }
}

struct PlaybackSongPresentation: Sendable {
    struct LyricsResult {
        let lyrics: SongLyrics?
        let isOffline: Bool
    }

    let local: LocalMusicFiles
    let downloads: OfflineDownloadFiles
    let matcher: SongMetadataMatcher

    init(local: LocalMusicFiles, downloads: OfflineDownloadFiles, matcher: SongMetadataMatcher = .shared) {
        self.local = local; self.downloads = downloads; self.matcher = matcher
    }

    func lyrics(for track: Track, offlineOnly: Bool, using transport: SongPresentationTransport = .online,
                autoMatch: Bool = false, selected: SongLyrics? = nil) async throws -> LyricsResult {
        if track.isLocal, let embedded = try await local.lyrics(for: track) {
            return LyricsResult(lyrics: embedded, isOffline: true)
        }
        if let saved = downloads.presentation(for: track) { return LyricsResult(lyrics: saved.lyrics(), isOffline: true) }
        if offlineOnly { return LyricsResult(lyrics: nil, isOffline: true) }
        if let selected { return LyricsResult(lyrics: selected, isOffline: false) }
        var originalError: Error?
        if SongLyrics.isAvailable(for: track) {
            do {
                if let original = try await SongLyrics.load(for: track, using: transport) {
                    return LyricsResult(lyrics: original, isOffline: false)
                }
            } catch { try Task.checkCancellation(); originalError = error }
        }
        if autoMatch, case .lyrics(let lyrics)? = try await matcher.automatic(for: track, kind: .lyrics) {
            return LyricsResult(lyrics: lyrics, isOffline: false)
        }
        if let originalError { throw originalError }
        return LyricsResult(lyrics: nil, isOffline: false)
    }

    func artwork(for track: Track, offlineOnly: Bool, using transport: SongPresentationTransport = .online,
                 autoMatch: Bool = false, selected: Data? = nil) async throws -> Data? {
        if track.isLocal, let valid = try await local.artwork(for: track) { return valid }
        if let saved = downloads.presentation(for: track) { return saved.artwork() }
        if offlineOnly { return nil }
        if let selected { return selected }
        var originalError: Error?
        if !track.isLocal {
            do {
                if let original = try await SongArtwork.load(for: track, using: transport),
                   SongArtworkImage.source(original, maxDimension: 4096) != nil { return original }
            } catch { try Task.checkCancellation(); originalError = error }
        }
        if autoMatch, case .artwork(let image)? = try await matcher.automatic(for: track, kind: .artwork) { return image }
        if let originalError { throw originalError }
        return nil
    }

    func systemArtwork(for track: Track, allowsNetwork: Bool,
                       using transport: SongPresentationTransport = .nowPlayingArtwork) async -> CGImage? {
        guard !track.isRadio, !Task.isCancelled else { return nil }
        // 复用本地优先及原平台读图规则，不使用音源地址、手选候选或跨平台匹配。
        let data = try? await artwork(for: track, offlineOnly: !allowsNetwork, using: transport)
        guard !Task.isCancelled, let data else { return nil }
        return SongArtworkImage.thumbnail(data)
    }
}

struct NowPlayingArtworkState<Artwork> {
    struct Request: Equatable, Sendable {
        let entryID: UUID
        let revision: UUID?
        let allowsNetwork: Bool
        fileprivate let id = UUID()
    }

    private(set) var request: Request?
    private(set) var artwork: Artwork?

    mutating func select(entryID: UUID?, revision: UUID? = nil,
                         onlineEligible: Bool = false, wantsPlay: Bool = false) -> Request? {
        let revision = entryID == nil ? nil : revision
        // 恢复未播放的队列时不查在线封面；已开始播放的同一条目暂停时保留封面。
        let allowsNetwork = entryID != nil && onlineEligible &&
            (wantsPlay || (request?.entryID == entryID && request?.allowsNetwork == true))
        guard request?.entryID != entryID || request?.revision != revision ||
              (request?.allowsNetwork ?? false) != allowsNetwork else { return nil }
        artwork = nil
        request = entryID.map { Request(entryID: $0, revision: revision, allowsNetwork: allowsNetwork) }
        return request
    }

    @discardableResult mutating func accept(_ artwork: Artwork?, for request: Request) -> Bool {
        // 返回到同一个队列条目时也会创建新请求，之前的读取结果不能复用。
        guard self.request == request else { return false }
        self.artwork = artwork
        return true
    }
}

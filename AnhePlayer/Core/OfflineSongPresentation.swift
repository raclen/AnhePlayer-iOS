import Foundation
import ImageIO

struct OfflineSongPresentation: Sendable {
    struct Update {
        let hasLyrics, hasArtwork, changed: Bool
    }

    let directory: URL
    private static let lyricsLimit = 512 * 1024
    private static let artworkLimit = 2 * 1024 * 1024

    func lyrics() -> SongLyrics? {
        guard let data = read("lyrics.json", limit: Self.lyricsLimit),
              let lyrics = try? JSONDecoder().decode(SongLyrics.self, from: data), Self.validLyrics(lyrics) else { return nil }
        return lyrics
    }

    func artwork() -> Data? {
        guard let data = read("cover.jpg", limit: Self.artworkLimit), SongArtworkImage.source(data, maxDimension: 640) != nil else { return nil }
        return data
    }

    func fill(for track: Track, using transport: SongPresentationTransport) async throws -> Update {
        try Task.checkCancellation()
        let oldLyrics = lyrics() != nil, oldArtwork = artwork() != nil
        let transport = SongPresentationTransport(session: transport.session, forOfflineStorage: true)
        async let newLyrics: SongLyrics? = oldLyrics ? nil : (try? await SongLyrics.load(for: track, using: transport))
        async let newArtwork: Data? = oldArtwork ? nil : (try? await SongArtwork.load(for: track, using: transport))
        let (fetchedLyrics, fetchedArtwork) = await (newLyrics, newArtwork)
        let cover = fetchedArtwork.flatMap(SongArtworkImage.jpegThumbnail)
        try Task.checkCancellation()
        // 资料彼此独立；坏数据和写入错误都不能使已保存的音频失效。
        var lyricsSaved = false, artworkSaved = false
        if let fetchedLyrics, Self.validLyrics(fetchedLyrics), let data = try? JSONEncoder().encode(fetchedLyrics) {
            lyricsSaved = write(data, as: "lyrics.json", limit: Self.lyricsLimit)
        }
        if let cover { artworkSaved = write(cover, as: "cover.jpg", limit: Self.artworkLimit) }
        return Update(hasLyrics: oldLyrics || lyricsSaved, hasArtwork: oldArtwork || artworkSaved, changed: lyricsSaved || artworkSaved)
    }

    private func read(_ name: String, limit: Int) -> Data? {
        let url = directory.appendingPathComponent(name)
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, (1...limit).contains(size),
              let reader = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? reader.close() }
        guard let data = try? reader.read(upToCount: limit + 1), (1...limit).contains(data.count) else { return nil }
        return data
    }

    private func write(_ data: Data, as name: String, limit: Int) -> Bool {
        let url = directory.appendingPathComponent(name)
        guard (1...limit).contains(data.count),
              let info = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink != true,
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return false }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }

    private static func validLyrics(_ lyrics: SongLyrics) -> Bool {
        switch lyrics {
        case .plain(let text): return !text.isEmpty && !text.contains("\0")
        case .timed(let lines):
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

    func systemArtwork(for track: Track) async -> CGImage? {
        // 系统封面不触发在线请求，也不读取音源返回的媒体地址。
        let data: Data?
        if track.isLocal { data = try? await local.artwork(for: track) }
        else { data = downloads.presentation(for: track)?.artwork() }
        guard !Task.isCancelled, let data else { return nil }
        return SongArtworkImage.thumbnail(data)
    }
}

struct NowPlayingArtworkState<Artwork> {
    struct Request: Equatable, Sendable {
        let entryID: UUID
        let revision: UUID?
        fileprivate let id = UUID()
    }

    private(set) var request: Request?
    private(set) var artwork: Artwork?

    mutating func select(entryID: UUID?, revision: UUID? = nil) -> Request? {
        let revision = entryID == nil ? nil : revision
        guard request?.entryID != entryID || request?.revision != revision else { return nil }
        artwork = nil
        request = entryID.map { Request(entryID: $0, revision: revision) }
        return request
    }

    @discardableResult mutating func accept(_ artwork: Artwork?, for request: Request) -> Bool {
        // 返回到同一个队列条目时也会创建新请求，之前的读取结果不能复用。
        guard self.request == request else { return false }
        self.artwork = artwork
        return true
    }
}

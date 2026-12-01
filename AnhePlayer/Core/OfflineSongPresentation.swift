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
        guard let data = read("cover.jpg", limit: Self.artworkLimit), Self.imageSource(data, maxDimension: 640) != nil else { return nil }
        return data
    }

    func fill(for track: Track, using transport: SongPresentationTransport) async throws -> Update {
        try Task.checkCancellation()
        let oldLyrics = lyrics() != nil, oldArtwork = artwork() != nil
        let transport = SongPresentationTransport(session: transport.session, forOfflineStorage: true)
        async let newLyrics: SongLyrics? = oldLyrics ? nil : (try? await SongLyrics.load(for: track, using: transport))
        async let newArtwork: Data? = oldArtwork ? nil : (try? await SongArtwork.load(for: track, using: transport))
        let (fetchedLyrics, fetchedArtwork) = await (newLyrics, newArtwork)
        let cover = fetchedArtwork.flatMap(Self.thumbnail)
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

    private static func imageSource(_ data: Data, maxDimension: Int) -> CGImageSource? {
        guard (1...artworkLimit).contains(data.count),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, let type = CGImageSourceGetType(source),
              ["public.jpeg", "public.png", "org.webmproject.webp", "public.heic"].contains(type as String),
              CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...maxDimension).contains(width), (1...maxDimension).contains(height) else { return nil }
        return source
    }

    private static func thumbnail(_ data: Data) -> Data? {
        guard let source = imageSource(data, maxDimension: 4096),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640, kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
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

    func lyrics(for track: Track, offlineOnly: Bool, using transport: SongPresentationTransport = .online) async throws -> LyricsResult {
        if track.isLocal { return LyricsResult(lyrics: try local.lyrics(for: track), isOffline: false) }
        if let saved = downloads.presentation(for: track) { return LyricsResult(lyrics: saved.lyrics(), isOffline: true) }
        if offlineOnly { return LyricsResult(lyrics: nil, isOffline: true) }
        return LyricsResult(lyrics: try await SongLyrics.load(for: track, using: transport), isOffline: false)
    }

    func artwork(for track: Track, offlineOnly: Bool, using transport: SongPresentationTransport = .online) async throws -> Data? {
        if track.isLocal { return try await local.artwork(for: track) }
        if let saved = downloads.presentation(for: track) { return saved.artwork() }
        if offlineOnly { return nil }
        return try await SongArtwork.load(for: track, using: transport)
    }
}

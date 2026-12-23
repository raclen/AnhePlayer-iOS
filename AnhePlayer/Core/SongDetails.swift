import AVFoundation
import Foundation

struct SongSearchIntent: Hashable {
    let query: String
    let platform: MusicPlatform
}

enum SongBrowseTarget: Hashable {
    case local(LocalSongGroup.ID)
    case search(SongSearchIntent)
}

struct SongDetails {
    let track: Track
    let localSong: LocalSong?

    init(track: Track, localSongs: [LocalSong]) {
        self.track = track
        localSong = track.isLocal ? localSongs.first { $0.id == track.sourceId } : nil
    }

    var title: String { Self.clean(localSong?.title ?? track.title) }
    var album: String { Self.clean(localSong?.album ?? track.sourceData?.meta.albumName ?? "") }
    var artist: String { Self.clean(localSong?.artist ?? track.artist) }
    var seconds: Int { localSong?.seconds ?? track.seconds }
    var sourceTitle: String {
        if track.isLocal { return "本地音乐" }
        if track.source == "demo" { return "离线试听" }
        return MusicPlatform(rawValue: track.source)?.title ?? "未知来源"
    }

    var artists: [String] {
        let names: [String]
        if track.isLocal {
            // 本地分类沿用完整标签，不把乐队名中的斜杠当成多人分隔符。
            names = [artist]
        } else if track.source == "qs", let values = track.sourceData?.qishui?.artists, !values.isEmpty {
            names = values.map(\.name)
        } else {
            names = artist.components(separatedBy: " / ")
        }
        var seen = Set<String>()
        return names.map(Self.clean).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    func artistTarget(_ name: String) -> SongBrowseTarget? {
        guard artists.contains(name) else { return nil }
        if let localSong { return .local(.init(kind: .artist, song: localSong)) }
        return searchTarget(name)
    }

    var albumTarget: SongBrowseTarget? {
        guard !album.isEmpty else { return nil }
        if let localSong { return .local(.init(kind: .album, song: localSong)) }
        return searchTarget(album)
    }

    private func searchTarget(_ query: String) -> SongBrowseTarget? {
        guard !query.isEmpty, let platform = MusicPlatform(rawValue: track.source) else { return nil }
        return .search(.init(query: query, platform: platform))
    }

    private static func clean(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct SongFileDetails: Sendable {
    let format: String
    let codec: String?
    let byteCount: Int64
    let bitrate: Int?
    let sampleRate: Double?
    let bitsPerSample: Int?
    let channelCount: UInt32?

    static func read(for track: Track, local: LocalMusicFiles, downloads: OfflineDownloadFiles) throws -> Self? {
        let url: URL
        if track.isLocal { url = try local.playbackAddress(for: track).url }
        else if let address = downloads.address(for: track) { url = address.url }
        else { return nil }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard url.isFileURL, values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0 else { throw PlayerIssue("这份音频副本不可用。") }
        let audio = try? AVAudioFile(forReading: url)
        let asbd = audio?.fileFormat.streamDescription.pointee
        let parsed = asbd.map { PlaybackAudioDetailsParser.parse(asbd: $0) }
        let seconds: Double = {
            if let audio, audio.fileFormat.sampleRate > 0, audio.length > 0 {
                return Double(audio.length) / audio.fileFormat.sampleRate
            }
            return track.seconds > 0 ? Double(track.seconds) : 0
        }()
        let estimatedBitrate: Int? = seconds > 0 ? Int((Double(size) * 8.0 / seconds).rounded()) : nil
        return Self(
            format: url.pathExtension.uppercased(),
            codec: parsed?.codec,
            byteCount: Int64(size),
            bitrate: parsed?.bitrate ?? estimatedBitrate,
            sampleRate: audio?.fileFormat.sampleRate ?? parsed?.sampleRate,
            bitsPerSample: parsed?.bitsPerSample,
            channelCount: audio?.fileFormat.channelCount
        )
    }
}

import AVFoundation
import Combine
import CryptoKit
import Foundation

struct LocalSong: Identifiable, Codable, Equatable {
    enum Format: String, Codable, CaseIterable { case mp3, m4a, flac }

    let id, title, artist, album: String
    let seconds: Int
    let format: Format
    var originalName: String? = nil
    var folderComponents: [String]? = nil

    var track: Track {
        .init(source: "local", sourceId: id, title: title, artist: artist, seconds: seconds, sourceData: nil)
    }

    static func matching(_ query: String, in songs: [Self]) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace).map { String($0) }
        guard !words.isEmpty else { return songs }
        return songs.filter { song in
            let fields = [song.title, song.artist, song.album]
            return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
        }
    }
}

struct LocalSongGroup: Identifiable {
    enum Kind: String, CaseIterable, Hashable {
        case folder = "文件夹", album = "专辑", artist = "歌手"
    }

    struct ID: Hashable {
        let kind: Kind
        let labels: [String]

        init(kind: Kind, song: LocalSong) {
            self.kind = kind
            switch kind {
            case .folder: labels = song.folderComponents ?? []
            case .album: labels = song.album.isEmpty ? [] : [song.album]
            case .artist: labels = song.artist.isEmpty ? [] : [song.artist]
            }
        }

        var title: String {
            if !labels.isEmpty { return labels.joined(separator: " / ") }
            switch kind {
            case .folder: return "未分文件夹"
            case .album: return "未知专辑"
            case .artist: return "未知歌手"
            }
        }

        func contains(_ song: LocalSong) -> Bool { self == ID(kind: kind, song: song) }
    }

    let id: ID
    let count: Int

    static func collect(_ songs: [LocalSong], by kind: Kind) -> [Self] {
        let counts = songs.reduce(into: [ID: Int]()) { $0[ID(kind: kind, song: $1), default: 0] += 1 }
        return counts.map { Self(id: $0.key, count: $0.value) }.sorted { first, second in
            if first.id.labels.isEmpty != second.id.labels.isEmpty { return !first.id.labels.isEmpty }
            let order = first.id.title.localizedStandardCompare(second.id.title)
            return order == .orderedSame ? first.id.labels.lexicographicallyPrecedes(second.id.labels) : order == .orderedAscending
        }
    }
}

struct LocalMusicFiles: Sendable {
    struct Rejection: Equatable {
        let name, reason: String
    }

    struct ImportReport {
        var added: [LocalSong] = []
        var duplicates = 0
        var lyricsAdded = 0
        var artworkAdded = 0
        var foldersAssigned = 0
        var rejected: [Rejection] = []
        var presentationChanged: Set<String> = []
    }

    private struct Input {
        let audio: URL
        var lyrics: URL? = nil
        var covers: [URL] = []
        var folderComponents: [String]? = nil
    }

    struct Scan {
        let songs: [LocalSong]
        let unavailable: Int
    }

    private let directory: URL?
    private let wmaConverter: any WmaConverting
    private static let maximumFileSize = 512 * 1024 * 1024
    private static let maximumLyricsSize = 512 * 1024
    private static let maximumCoverSize = 4 * 1024 * 1024
    private static let coverExtensions = ["jpg", "jpeg", "png", "webp", "heic"]
    private static let maximumRecordSize = 32 * 1024
    static let batchLimit = 100
    private static let missing = PlayerIssue("本地音频不可读或已移除。可重新导入相同文件后重试。")

    init(directory: URL? = nil, wmaConverter: any WmaConverting = NativeWmaConverter()) {
        self.directory = directory
        self.wmaConverter = wmaConverter
    }

    static func supportsInputExtension(_ ext: String) -> Bool {
        ext.lowercased() == "wma" || LocalSong.Format(rawValue: ext.lowercased()) != nil
    }

    func scan() throws -> Scan {
        let root = try musicDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        var songs: [LocalSong] = [], unavailable = 0
        for entry in files where Self.isID(entry.lastPathComponent) {
            try Task.checkCancellation()
            if let record = try? storedSong(at: entry, id: entry.lastPathComponent) { songs.append(record) }
            else { unavailable += 1 }
        }
        return Scan(songs: songs, unavailable: unavailable)
    }

    func importFiles(_ urls: [URL]) async throws -> ImportReport {
        try await importInputs(urls.map { Input(audio: $0) })
    }

    func importFolder(_ url: URL) async throws -> ImportReport {
        guard url.isFileURL else { throw PlayerIssue("请选择本地文件夹。") }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let (root, inputs) = try coordinated(url) { try discoverFolder($0, displayName: url.lastPathComponent) }
        guard !inputs.isEmpty else { throw PlayerIssue("文件夹内没有 MP3、M4A、FLAC 或 WMA 音频。") }
        return try await importInputs(inputs, within: root)
    }

    private func importInputs(_ inputs: [Input], within folder: URL? = nil) async throws -> ImportReport {
        guard inputs.count <= Self.batchLimit else { throw PlayerIssue("单次最多导入 \(Self.batchLimit) 首，请分批选择。") }
        let root = try musicDirectory()
        var report = ImportReport()
        for input in inputs {
            try Task.checkCancellation()
            let result: (song: LocalSong, added: Bool)
            do {
                result = try await importFile(input, to: root, within: folder)
            } catch is CancellationError { throw CancellationError() }
            catch {
                report.rejected.append(rejection(input.audio, error))
                continue
            }
            var song = result.song
            if song.folderComponents == nil, let labels = input.folderComponents {
                // 旧记录或单文件导入可以补分类；保留已记录的文件夹和内容 ID。
                var updated = song
                updated.folderComponents = labels
                do {
                    try Task.checkCancellation()
                    try writeSong(updated, in: root.appendingPathComponent(song.id, isDirectory: true))
                    song = updated
                    report.foldersAssigned += 1
                } catch is CancellationError { throw CancellationError() }
                catch { report.rejected.append(rejection(input.audio, PlayerIssue("未能补记文件夹，已有音频不变。"))) }
            }
            if result.added { report.added.append(song) }
            else { report.duplicates += 1 }
            if let lyrics = input.lyrics {
                do {
                    if try attachLyrics(lyrics, to: song, within: folder) {
                        report.lyricsAdded += 1; report.presentationChanged.insert(song.track.id)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { report.rejected.append(rejection(lyrics, error)) }
            }
            if let firstCover = input.covers.first, let folder {
                do {
                    if try await attachCover(input.covers, to: song, within: folder) {
                        report.artworkAdded += 1; report.presentationChanged.insert(song.track.id)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { report.rejected.append(rejection(firstCover, PlayerIssue("未能导入同目录封面；音频已保留。"))) }
            }
        }
        return report
    }

    private func rejection(_ url: URL, _ error: Error) -> Rejection {
        let name = Self.clean(url.lastPathComponent)
        return .init(name: name.isEmpty ? "未命名文件" : name,
                     reason: (error as? WmaConversionError)?.message ?? (error as? PlayerIssue)?.message ?? "无法读取或保存文件，请检查本机容量和文件访问权限。")
    }

    func playbackAddress(for track: Track) throws -> PlaybackAddress {
        guard track.isLocal, Self.isID(track.sourceId) else { throw Self.missing }
        let entry = try musicDirectory().appendingPathComponent(track.sourceId, isDirectory: true)
        let record = try storedSong(at: entry, id: track.sourceId)
        return PlaybackAddress(url: mediaURL(in: entry, format: record.format), upgradedToHTTPS: false)
    }

    static func asset(at url: URL) -> AVURLAsset {
        // 导入文件必须是独立音频，禁止容器引用其他本地文件或联网取流。
        let policy = AVAssetReferenceRestrictions.forbidAll.rawValue
        return AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: NSNumber(value: policy)])
    }

    func artwork(for track: Track) async throws -> Data? {
        let url = try playbackAddress(for: track).url
        if let embedded = try await embeddedArtwork(at: url) { return embedded }
        let file = url.deletingLastPathComponent().appendingPathComponent("cover.jpg", isDirectory: false)
        guard let data = try? readCover(file), SongArtworkImage.source(data, maxDimension: 640) != nil else { return nil }
        return data
    }

    private func embeddedArtwork(at url: URL) async throws -> Data? {
        let metadata = (try? await Self.asset(at: url).load(.commonMetadata)) ?? []
        try Task.checkCancellation()
        for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork) {
            let data = try? await item.load(.dataValue)
            try Task.checkCancellation()
            if let data, SongArtworkImage.source(data, maxDimension: 4096) != nil { return data }
        }
        return nil
    }

    func lyrics(for track: Track) async throws -> SongLyrics? {
        let audio = try playbackAddress(for: track).url
        if let lyrics = try await EmbeddedSongLyrics.load(at: audio, in: Self.asset(at: audio)) { return lyrics }
        let file = audio.deletingLastPathComponent().appendingPathComponent("lyrics.lrc", isDirectory: false)
        do { return try readLyrics(file).lyrics }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
    }

    private func attachCover(_ candidates: [URL], to song: LocalSong, within folder: URL) async throws -> Bool {
        let audio = try playbackAddress(for: song.track).url
        let target = audio.deletingLastPathComponent().appendingPathComponent("cover.jpg", isDirectory: false)
        if (try? FileManager.default.attributesOfItem(atPath: target.path)) != nil { return false }
        if try await embeddedArtwork(at: audio) != nil { return false }
        for candidate in candidates {
            try Task.checkCancellation()
            guard let data = try? coordinated(candidate, read: { try readCover($0, within: folder) }),
                  let thumbnail = SongArtworkImage.jpegThumbnail(data) else { continue }
            try Task.checkCancellation()
            try thumbnail.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        }
        try Task.checkCancellation()
        throw PlayerIssue("图片无效或无法读取。")
    }

    private func readCover(_ url: URL, within folder: URL? = nil) throws -> Data {
        try Self.checkContained(url, within: folder)
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, (1...Self.maximumCoverSize).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        guard let data = try reader.read(upToCount: Self.maximumCoverSize + 1), data.count == size else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    private func attachLyrics(_ source: URL, to song: LocalSong, within folder: URL?) throws -> Bool {
        let audio = try playbackAddress(for: song.track).url
        let file = audio.deletingLastPathComponent().appendingPathComponent("lyrics.lrc", isDirectory: false)
        // 已有歌词保留不覆盖；重复导入可为没有歌词的曲目补上歌词。
        if FileManager.default.fileExists(atPath: file.path) { return false }
        let text = try coordinated(source) { url in try readLyrics(url, within: folder).text }
        try Task.checkCancellation()
        try Data(text.utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
    }

    private func readLyrics(_ url: URL, within folder: URL? = nil) throws -> (text: String, lyrics: SongLyrics) {
        try Self.checkContained(url, within: folder)
        // 保留明确的文件不存在错误，便于区分没有歌词与读取出错。
        let info = try FileManager.default.attributesOfItem(atPath: url.path)
        guard info[.type] as? FileAttributeType == .typeRegular else { throw PlayerIssue("歌词必须是普通 LRC 文件。") }
        let invalid = PlayerIssue("LRC 为空、格式无效或超过 512 KiB。请使用 UTF-8 或带 BOM 的 UTF-16 文件。")
        if let size = info[.size] as? NSNumber, size.int64Value > Int64(Self.maximumLyricsSize) { throw invalid }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        guard let data = try reader.read(upToCount: Self.maximumLyricsSize + 1), data.count <= Self.maximumLyricsSize else { throw invalid }
        let isUTF16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        guard let text = String(data: data, encoding: isUTF16 ? .utf16 : .utf8), !text.contains("\0"),
              text.utf8.count <= Self.maximumLyricsSize, let lyrics = SongLyrics.parse(text) else { throw invalid }
        return (text, lyrics)
    }

    private func discoverFolder(_ folder: URL, displayName: String) throws -> (URL, [Input]) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
        let rootInfo = try folder.resourceValues(forKeys: keys)
        guard rootInfo.isDirectory == true, rootInfo.isSymbolicLink != true else { throw PlayerIssue("请选择文件夹，不支持链接。") }
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        func matchingKey(_ url: URL) -> String {
            let stem = url.deletingPathExtension().lastPathComponent
                .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            return url.deletingLastPathComponent().path + "/" + stem
        }
        var audio: [URL] = [], lyrics: [String: URL] = [:], artwork: [String: [URL]] = [:]
        var pending = [root], visited = 0
        // 显式逐层遍历，跳过一个链接不能连带跳过它的同级普通文件。
        while let current = pending.popLast() {
            try Task.checkCancellation()
            let contents = try FileManager.default.contentsOfDirectory(at: current, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            visited += contents.count
            guard visited <= 10_000 else { throw PlayerIssue("文件夹项目过多，请分批选择更小的文件夹。") }
            for url in contents {
                try Task.checkCancellation()
                let info = try url.resourceValues(forKeys: keys)
                if info.isSymbolicLink == true { continue }
                try Self.checkContained(url, within: root)
                if info.isDirectory == true, info.isPackage != true { pending.append(url); continue }
                guard info.isRegularFile == true else { continue }
                let ext = url.pathExtension.lowercased()
                if Self.supportsInputExtension(ext) {
                    audio.append(url)
                    guard audio.count <= Self.batchLimit else { throw PlayerIssue("文件夹超过 \(Self.batchLimit) 首，请分批导入。") }
                } else if ext == "lrc" {
                    let key = matchingKey(url)
                    if lyrics[key].map({ url.path < $0.path }) ?? true { lyrics[key] = url }
                } else if Self.coverExtensions.contains(ext) {
                    artwork[matchingKey(url), default: []].append(url)
                }
            }
        }
        let rootDepth = root.pathComponents.count
        let inputs = audio.sorted { $0.path < $1.path }.map { url in
            // 只保留所选目录名称和内部层级，不把原始路径拼回 URL。
            let relativeParents = url.standardizedFileURL.pathComponents.dropFirst(rootDepth).dropLast()
            let dir = url.deletingLastPathComponent().path
            let keys = [matchingKey(url), dir + "/cover", dir + "/folder"]
            var unique = Set<URL>()
            let covers = keys.flatMap { key in
                (artwork[key] ?? []).sorted { left, right in
                    let a = Self.coverExtensions.firstIndex(of: left.pathExtension.lowercased()) ?? 0
                    let b = Self.coverExtensions.firstIndex(of: right.pathExtension.lowercased()) ?? 0
                    return a == b ? left.path < right.path : a < b
                }.prefix(8)
            }.filter { unique.insert($0).inserted }
            return Input(audio: url, lyrics: lyrics[matchingKey(url)], covers: covers,
                         folderComponents: Self.folderLabels([displayName] + Array(relativeParents)))
        }
        return (root, inputs)
    }

    private static func folderLabels(_ components: [String]) -> [String]? {
        guard (1...32).contains(components.count) else { return nil }
        let labels = components.map(clean)
        guard labels.reduce(0, { $0 + $1.utf8.count }) <= 2048,
              labels.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\\") }) else { return nil }
        return labels
    }

    private static func checkContained(_ file: URL, within folder: URL?) throws {
        guard let folder else { return }
        let root = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        guard file.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root) else {
            throw PlayerIssue("已跳过所选文件夹外的文件。")
        }
    }

    func remove(_ song: LocalSong) throws {
        guard Self.isID(song.id) else { throw Self.missing }
        let entry = try musicDirectory().appendingPathComponent(song.id, isDirectory: true)
        _ = try storedSong(at: entry, id: song.id)
        // 只处理应用自己的目录，不保存、更不删除用户选择的原文件路径。
        try FileManager.default.removeItem(at: entry)
    }

    private func musicDirectory() throws -> URL {
        if let directory { return directory }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("LocalMusic", isDirectory: true)
    }

    private func importFile(_ input: Input, to root: URL, within folder: URL?) async throws -> (song: LocalSong, added: Bool) {
        let url = input.audio
        let ext = url.pathExtension.lowercased()
        let isWma = ext == "wma"
        let inputFormat: LocalSong.Format? = isWma ? .flac : LocalSong.Format(rawValue: ext)
        guard url.isFileURL, let format = inputFormat else {
            throw PlayerIssue("暂只支持 MP3、M4A、FLAC 和 WMA 文件。")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let stage = root.appendingPathComponent(".incoming-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        let media = mediaURL(in: stage, format: format)
        let copied = isWma ? stage.appendingPathComponent("source.wma") : media
        let id = try coordinated(url) { readableURL in
            try Self.checkContained(readableURL, within: folder)
            return try copyAndHash(readableURL, to: copied)
        }
        let entry = root.appendingPathComponent(id, isDirectory: true)
        var existing: LocalSong?
        if fm.fileExists(atPath: entry.path) {
            if let stored = try? storedSong(at: entry, id: id) { return (stored, false) }
            let blocked = PlayerIssue("曲库已有一份不可读的同内容副本，未覆盖原数据。")
            guard let indexed = try? songRecord(at: entry, id: id) else { throw blocked }
            guard indexed.format == format else { throw blocked }
            let destination = mediaURL(in: entry, format: indexed.format)
            do { _ = try fm.attributesOfItem(atPath: destination.path); throw blocked }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                existing = indexed
            }
        }
        if let indexed = existing, !isWma {
            try Task.checkCancellation()
            try fm.moveItem(at: media, to: mediaURL(in: entry, format: indexed.format))
            return (indexed, true)
        }
        if isWma {
            try Task.checkCancellation()
            do {
                try wmaConverter.convertToFLAC(copied, to: media, maxOutputBytes: Int64(Self.maximumFileSize)) {
                    withUnsafeCurrentTask { $0?.isCancelled ?? false }
                }
            } catch WmaConversionError.cancelled { throw CancellationError() }
            try Task.checkCancellation()
            #if os(iOS)
            try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: media.path)
            #endif
            try fm.removeItem(at: copied)
        }
        var song = try await inspect(media, id: id, format: format, nameHint: url.deletingPathExtension().lastPathComponent)
        if isWma { song.originalName = Self.clean(url.lastPathComponent) }
        if let indexed = existing {
            // 缺失副本的修复也须先转换并通过系统播放器校验。
            try Task.checkCancellation()
            try fm.moveItem(at: media, to: mediaURL(in: entry, format: indexed.format))
            return (indexed, true)
        }
        song.folderComponents = input.folderComponents
        try Task.checkCancellation()
        try writeSong(song, in: stage)
        // 同一个目录内原子移入；曲库不会看到只完成一半的音频或元数据。
        try fm.moveItem(at: stage, to: entry)
        return (song, true)
    }

    private func writeSong(_ song: LocalSong, in entry: URL) throws {
        let data = try JSONEncoder().encode(song)
        guard data.count <= Self.maximumRecordSize else { throw PlayerIssue("音频元数据过长，未保存。") }
        try data.write(to: entry.appendingPathComponent("song.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func coordinated<T>(_ url: URL, read: (URL) throws -> T) throws -> T {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?, result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
            result = Result { try read(readableURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    private func copyAndHash(_ input: URL, to output: URL) throws -> String {
        let fm = FileManager.default
        let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw PlayerIssue("请选择音频文件，不支持文件夹或链接。") }
        let tooLarge = PlayerIssue("单个文件不能超过 512 MiB。")
        if let size = values.fileSize, size > Self.maximumFileSize { throw tooLarge }
        guard fm.createFile(atPath: output.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: output.path)
        #endif
        let reader = try FileHandle(forReadingFrom: input)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }
        var hash = SHA256(), copied = 0
        while let bytes = try reader.read(upToCount: 256 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            copied += bytes.count
            guard copied <= Self.maximumFileSize else { throw tooLarge }
            hash.update(data: bytes)
            try writer.write(contentsOf: bytes)
        }
        guard copied > 0 else { throw PlayerIssue("文件为空。") }
        try writer.synchronize()
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func inspect(_ url: URL, id: String, format: LocalSong.Format, nameHint: String) async throws -> LocalSong {
        let asset = Self.asset(at: url)
        let invalid = PlayerIssue("文件损坏、受保护或不受系统播放器支持。")
        let seconds: Int
        do {
            let playable = try await asset.load(.isPlayable)
            let protected = try await asset.load(.hasProtectedContent)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            let duration = try await asset.load(.duration).seconds
            guard playable, !protected, !audioTracks.isEmpty, duration.isFinite, duration > 0, duration <= Double(Int32.max) else { throw invalid }
            seconds = max(1, Int(duration.rounded()))
        } catch {
            try Task.checkCancellation()
            throw invalid
        }
        let tags = (try? await asset.load(.commonMetadata)) ?? []
        let title = await Self.tag(.commonIdentifierTitle, in: tags)
        let artist = await Self.tag(.commonIdentifierArtist, in: tags)
        let album = await Self.tag(.commonIdentifierAlbumName, in: tags)
        let fallback = Self.clean(nameHint)
        return LocalSong(id: id, title: title.isEmpty ? (fallback.isEmpty ? "未命名音频" : fallback) : title,
                         artist: artist, album: album, seconds: seconds, format: format,
                         originalName: fallback.isEmpty ? nil : "\(fallback).\(format.rawValue)")
    }

    private static func tag(_ id: AVMetadataIdentifier, in items: [AVMetadataItem]) async -> String {
        for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id) {
            if let value = try? await item.load(.stringValue) {
                let text = clean(value)
                if !text.isEmpty { return text }
            }
        }
        return ""
    }

    private static func clean(_ text: String) -> String {
        String(text.prefix(256)).split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func isID(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func mediaURL(in entry: URL, format: LocalSong.Format) -> URL {
        entry.appendingPathComponent("audio.\(format.rawValue)", isDirectory: false)
    }

    private func storedSong(at entry: URL, id: String) throws -> LocalSong {
        let song = try songRecord(at: entry, id: id)
        guard let audio = try? mediaURL(in: entry, format: song.format).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              audio.isRegularFile == true, audio.isSymbolicLink != true, (audio.fileSize ?? 0) > 0 else { throw Self.missing }
        return song
    }

    private func songRecord(at entry: URL, id: String) throws -> LocalSong {
        let metadata = entry.appendingPathComponent("song.json", isDirectory: false)
        do {
            let folder = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let record = try metadata.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard folder.isDirectory == true, folder.isSymbolicLink != true, record.isRegularFile == true,
                  record.isSymbolicLink != true, let size = record.fileSize, (1...Self.maximumRecordSize).contains(size) else { throw Self.missing }
            let song = try JSONDecoder().decode(LocalSong.self, from: Data(contentsOf: metadata))
            guard song.id == id, !song.title.isEmpty, (1...Int(Int32.max)).contains(song.seconds) else { throw Self.missing }
            return song
        } catch { throw Self.missing }
    }
}

@MainActor
final class LocalMusic: ObservableObject {
    @Published private(set) var songs: [LocalSong] = []
    @Published private(set) var busy = false
    @Published private(set) var importing = false
    @Published private(set) var unavailable = 0
    @Published private(set) var problem: String?
    @Published private(set) var report: LocalMusicFiles.ImportReport?
    @Published private(set) var presentationVersions: [String: UUID] = [:]
    @Published private(set) var loaded = false
    let files: LocalMusicFiles
    private var importTask: Task<LocalMusicFiles.ImportReport, Error>?

    init(files: LocalMusicFiles = LocalMusicFiles()) { self.files = files }

    func reload(force: Bool = false) async {
        guard !busy, !loaded || force else { return }
        busy = true; defer { busy = false }
        await refresh()
    }

    func importFiles(_ urls: [URL], folder: Bool = false) async {
        guard !busy, !urls.isEmpty else { return }
        busy = true; defer { busy = false }
        importing = true; defer { importing = false }
        problem = nil; report = nil
        let files = files
        let task = Task.detached(priority: .userInitiated) {
            if folder { return try await files.importFolder(urls[0]) }
            return try await files.importFiles(urls)
        }
        importTask = task
        defer { importTask = nil }
        do {
            let imported = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            report = imported
            if !imported.presentationChanged.isEmpty {
                var updated = presentationVersions
                for id in imported.presentationChanged { updated[id] = UUID() }
                presentationVersions = updated
            }
            await refresh()
        } catch is CancellationError {
            await refresh()
            problem = "导入已取消，已完成的曲目保留。"
        } catch { problem = (error as? PlayerIssue)?.message ?? "无法导入音频，已有曲目未更改。" }
    }

    func cancelImport() { importTask?.cancel() }

    func remove(_ song: LocalSong) {
        guard !busy else { return }
        do {
            try files.remove(song)
            songs.removeAll { $0.id == song.id }; problem = nil; report = nil
            presentationVersions[song.track.id] = nil
        } catch { problem = "无法移除这份副本，原文件未更改。可刷新曲库后重试。" }
    }

    private func refresh() async {
        let files = files
        do {
            let scanned = try await Task.detached(priority: .utility) { try files.scan() }.value
            songs = scanned.songs.sorted { first, second in
                let comparison = first.title.localizedStandardCompare(second.title)
                return comparison == .orderedSame ? first.id < second.id : comparison == .orderedAscending
            }
            unavailable = scanned.unavailable; loaded = true; problem = nil
        } catch { problem = "无法读取本地曲库，原数据未更改。" }
    }
}

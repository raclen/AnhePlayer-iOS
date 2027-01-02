import AVFoundation
import AudioToolbox
import Combine
import CoreMedia
import CryptoKit
import Darwin
import Foundation

struct OfflineDownload: Codable, Identifiable {
    let track: Track
    let format: LocalSong.Format
    let byteCount: Int64
    let savedAt: Date
    var qualityResult: DownloadQualityResult? = nil
    var id: String { track.id }
}

struct OfflineDownloadFiles: Sendable {
    struct Item: Identifiable {
        let record: OfflineDownload
        let available: Bool
        let storedBytes: Int64
        var id: String { record.id }
    }

    struct Scan {
        var items: [Item] = []
        var unreadable = 0
    }

    struct Progress: Sendable, Equatable {
        let received: Int64
        let total: Int64?
    }

    struct Staged {
        fileprivate let directory: URL
        fileprivate let record: OfflineDownload
    }

    private static let maximumBytes: Int64 = 128 * 1024 * 1024
    private static let maximumRecordSize = 256 * 1024
    private static let stagePrefix = ".pending-"
    static let transport = Web.session(resourceTimeout: 300)
    private let directory: URL?
    private let byteLimit: Int64

    init(directory: URL? = nil, byteLimit: Int64? = nil) {
        self.directory = directory
        self.byteLimit = min(Self.maximumBytes, byteLimit ?? Self.maximumBytes)
    }

    static func canDownload(_ track: Track) -> Bool {
        storageKey(track) != nil && track.sourceData?.source == track.source
    }

    func address(for track: Track) -> PlaybackAddress? {
        guard let key = Self.storageKey(track), let root = try? root(), (try? directoryExists(root)) == true,
              let item = try? readItem(in: root.appendingPathComponent(key, isDirectory: true), key: key),
              item.available, item.record.id == track.id else { return nil }
        let file = media(in: root.appendingPathComponent(key, isDirectory: true), format: item.record.format)
        return PlaybackAddress(url: file, upgradedToHTTPS: false)
    }

    func presentation(for track: Track) -> OfflineSongPresentation? {
        address(for: track).map { OfflineSongPresentation(directory: $0.url.deletingLastPathComponent()) }
    }

    func scan(cleanAbandonedStages: Bool = false) throws -> Scan {
        let root = try root()
        guard try directoryExists(root) else { return Scan() }
        var result = Scan()
        for entry in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            try Task.checkCancellation()
            let key = entry.lastPathComponent
            if key.hasPrefix(Self.stagePrefix) {
                if cleanAbandonedStages, UUID(uuidString: String(key.dropFirst(Self.stagePrefix.count))) != nil,
                   (try? directoryExists(entry)) == true { try? FileManager.default.removeItem(at: entry) }
            } else if key.utf8.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) {
                if let item = try? readItem(in: entry, key: key) { result.items.append(item) }
                else { result.unreadable += 1 }
            }
        }
        result.items.sort {
            $0.record.savedAt == $1.record.savedAt ? $0.id < $1.id : $0.record.savedAt > $1.record.savedAt
        }
        return result
    }

    func stage(_ track: Track, from url: URL, using session: URLSession = OfflineDownloadFiles.transport,
               resolution: DownloadResolution? = nil,
               progress: @Sendable (Progress) async -> Void = { _ in }) async throws -> Staged {
        guard Self.canDownload(track), let key = Self.storageKey(track) else { throw PlayerIssue("此曲目不支持下载。") }
        guard Web.secureURL(url.absoluteString) != nil else { throw PlayerIssue("只支持 HTTPS 音频下载。") }
        try Task.checkCancellation()
        let root = try root()
        let fm = FileManager.default
        if try directoryExists(root) == false { try fm.createDirectory(at: root, withIntermediateDirectories: true) }
        #if os(iOS)
        var backupLocation = root
        var resource = URLResourceValues(); resource.isExcludedFromBackup = true
        try backupLocation.setResourceValues(resource)
        #endif
        guard !fm.fileExists(atPath: root.appendingPathComponent(key, isDirectory: true).path) else {
            throw PlayerIssue("已有离线记录。如副本不可用，请在「已下载」移除后重试。")
        }
        let stage = root.appendingPathComponent(Self.stagePrefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        var keep = false
        defer { if !keep { try? fm.removeItem(at: stage) } }
        let payload = stage.appendingPathComponent("payload")
        let sourceUrl = resolution?.address.url.absoluteString ?? url.absoluteString
        let cipher = resolution?.address.qmcCipher
        let encrypted = QmcFormatDetector.isQmcPath(sourceUrl)
        let (downloadFormat, downloadedCount) = try await transfer(url, to: payload, using: session,
                                                                   encryptedQMC: encrypted, progress: progress)
        var format = downloadFormat
        var count = downloadedCount
        if encrypted {
            let decrypted = stage.appendingPathComponent("payload.decrypted")
            let result = try QmcDownloadDecryptor.decryptFileIfNeeded(source: payload, destination: decrypted,
                                                                       sourceUrl: sourceUrl, explicitCipher: cipher)
            guard let mapped = LocalSong.Format(rawValue: result.detectedFormat) else { throw PlayerIssue("解密后的音频格式不受支持。") }
            try fm.removeItem(at: payload)
            try fm.moveItem(at: decrypted, to: payload)
            format = mapped; count = result.byteCount
        }
        let file = media(in: stage, format: format)
        try fm.moveItem(at: payload, to: file)
        let audio = try await Self.validateAudio(file, expectedSeconds: track.seconds, format: format)
        try Task.checkCancellation()
        let result = DownloadQualityResult(requestedQuality: resolution?.requestedQuality, attemptedQuality: resolution?.attemptedQuality,
                                           resolvedQuality: resolution?.resolvedQuality, audio: audio)
        let record = OfflineDownload(track: track, format: format, byteCount: count, savedAt: .now, qualityResult: result)
        let data = try JSONEncoder().encode(record)
        guard data.count <= Self.maximumRecordSize else { throw PlayerIssue("歌曲元数据过大，未保存。") }
        try data.write(to: stage.appendingPathComponent("song.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        keep = true
        return Staged(directory: stage, record: record)
    }

    func commit(_ staged: Staged) throws -> Item {
        try Task.checkCancellation()
        guard let key = Self.storageKey(staged.record.track) else { throw PlayerIssue("此曲目不支持下载。") }
        let destination = staged.directory.deletingLastPathComponent().appendingPathComponent(key, isDirectory: true)
        // 发布之前只有隐藏的暂存目录，播放器不会看到未完成的副本。
        try FileManager.default.moveItem(at: staged.directory, to: destination)
        return Item(record: staged.record, available: true, storedBytes: staged.record.byteCount)
    }

    func discard(_ staged: Staged) { try? FileManager.default.removeItem(at: staged.directory) }

    func remove(_ record: OfflineDownload) throws {
        guard let key = Self.storageKey(record.track) else { throw PlayerIssue("无法识别离线记录。") }
        let root = try root()
        guard try directoryExists(root) else { throw CocoaError(.fileNoSuchFile) }
        let entry = root.appendingPathComponent(key, isDirectory: true)
        guard try readItem(in: entry, key: key).record.id == record.id else { throw PlayerIssue("离线记录不匹配。") }
        try FileManager.default.removeItem(at: entry)
    }

    struct PresentationUpdate {
        let presentation: OfflineSongPresentation.Update
        let item: Item
        // nil 表示非 MP3；true 只来自实际 APIC 回读，绝不由 sidecar 推断。
        let mp3Embedded: Bool?
        var embeddingFailure: String? = nil
    }

    func fillPresentation(for track: Track, using transport: SongPresentationTransport) async throws -> PresentationUpdate {
        guard let key = Self.storageKey(track) else { throw PlayerIssue("无法识别离线记录。") }
        let entry = try root().appendingPathComponent(key, isDirectory: true)
        let original = try readItem(in: entry, key: key)
        guard original.available, original.id == track.id else { throw PlayerIssue("离线副本不可用。") }
        let saved = OfflineSongPresentation(directory: entry)
        let audio = media(in: entry, format: original.record.format)
        let embedded = original.record.format == .mp3 ? (try? MP3ArtworkWriter.artwork(at: audio)) : nil
        // 同曲已有内嵌图优先，缺少时才走原平台入口，不进行跨曲匹配。
        let presentation = try await saved.fill(for: original.record.track, using: transport, existingArtwork: embedded)
        if original.record.format != .mp3 {
            return PresentationUpdate(presentation: presentation, item: original, mp3Embedded: nil)
        }
        if embedded != nil { return PresentationUpdate(presentation: presentation, item: original, mp3Embedded: true) }
        guard let cover = saved.artwork() else {
            return PresentationUpdate(presentation: presentation, item: original, mp3Embedded: false)
        }
        do {
            let item = try await embedArtwork(cover, in: entry, key: key, original: original)
            return PresentationUpdate(presentation: presentation, item: item, mp3Embedded: true)
        } catch {
            try Task.checkCancellation()
            // 暂存失败不改原音频和大小记录，独立封面仍可离线查看。
            return PresentationUpdate(presentation: presentation, item: original, mp3Embedded: false,
                                      embeddingFailure: (error as? PlayerIssue)?.message ?? "MP3 安全暂存或原子替换未完成。")
        }
    }

    private func embedArtwork(_ cover: Data, in entry: URL, key: String, original: Item) async throws -> Item {
        let fm = FileManager.default
        let metadata = try Data(contentsOf: entry.appendingPathComponent("song.json"))
        // 复制之前拒绝符号链接及子目录，只处理应用自己保存的普通文件。
        for file in try fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) {
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
        }
        let stage = entry.deletingLastPathComponent().appendingPathComponent(Self.stagePrefix + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: stage) }
        try fm.copyItem(at: entry, to: stage)
        var audio = media(in: stage, format: .mp3)
        let output = stage.appendingPathComponent(".artwork-\(UUID().uuidString).mp3")
        let count = try MP3ArtworkWriter.prepare(at: audio, jpeg: cover, to: output)
        try fm.removeItem(at: audio); try fm.moveItem(at: output, to: audio)
        audio.removeAllCachedResourceValues()
        try await Self.validateAudio(audio, expectedSeconds: original.record.track.seconds)
        let record = OfflineDownload(track: original.record.track, format: .mp3, byteCount: count, savedAt: original.record.savedAt,
                                     qualityResult: original.record.qualityResult)
        let data = try JSONEncoder().encode(record)
        guard data.count <= Self.maximumRecordSize else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: stage.appendingPathComponent("song.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let updated = try readItem(in: stage, key: key)
        guard updated.available else { throw PlayerIssue("MP3 暂存大小记录校验未通过。") }
        guard try MP3ArtworkWriter.artwork(at: audio) == cover else { throw PlayerIssue("MP3 暂存 APIC 回读未通过。") }
        guard try readItem(in: entry, key: key).available,
              try Data(contentsOf: entry.appendingPathComponent("song.json")) == metadata else { throw PlayerIssue("MP3 原下载记录已变化，未替换。") }
        try Task.checkCancellation()
        // Apple 的同卷目录交换是单一原子操作：音频与 song.json 大小记录同时可见。
        // 交换后 stage 指向旧副本，由 defer 清理；失败时原目录完全不变。
        guard renamex_np(stage.path, entry.path, UInt32(RENAME_SWAP)) == 0 else {
            throw PlayerIssue("MP3 原子目录交换未完成。")
        }
        return updated
    }

    private func transfer(_ url: URL, to output: URL, using session: URLSession,
                          encryptedQMC: Bool = false,
                          progress: @Sendable (Progress) async -> Void) async throws -> (LocalSong.Format, Int64) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        let total = try expectedLength(response)
        return try await withTaskCancellationHandler {
            try await writeAudio(bytes, to: output, total: total, encryptedQMC: encryptedQMC, progress: progress)
        } onCancel: {
            bytes.task.cancel()
        }
    }

    private func writeAudio(_ bytes: URLSession.AsyncBytes, to output: URL, total: Int64?, encryptedQMC: Bool,
                            progress: @Sendable (Progress) async -> Void) async throws -> (LocalSong.Format, Int64) {
        await progress(Progress(received: 0, total: total))
        try Task.checkCancellation()

        let fm = FileManager.default
        guard fm.createFile(atPath: output.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: output.path)
        #endif
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }
        let chunk = 64 * 1024
        var buffer = Data(); buffer.reserveCapacity(chunk)
        var format: LocalSong.Format?, written: Int64 = 0, notified: Int64 = 0
        for try await byte in bytes {
            let count = written + Int64(buffer.count) + 1
            guard count <= byteLimit else { throw Self.tooLarge }
            if let total, count > total { throw Self.incomplete }
            buffer.append(byte)
            if !encryptedQMC, written == 0, buffer.count == 12 { format = try Self.detectFormat(buffer) }
            if buffer.count == chunk {
                try Task.checkCancellation()
                try writer.write(contentsOf: buffer)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if written - notified >= 256 * 1024 {
                    notified = written
                    await progress(Progress(received: written, total: total))
                }
            }
        }
        try Task.checkCancellation()
        let count = written + Int64(buffer.count)
        guard count > 0, total.map({ $0 == count }) ?? true else { throw Self.incomplete }
        if !encryptedQMC, format == nil { throw Self.invalidAudio }
        if !buffer.isEmpty { try writer.write(contentsOf: buffer) }
        try writer.synchronize()
        await progress(Progress(received: count, total: total ?? count))
        return (format ?? .mp3, count)
    }

    private static let tooLarge = PlayerIssue("单首歌曲的下载不能超过 128 MiB。")
    private static let incomplete = PlayerIssue("未收到完整音频，可重新下载。")
    private static let invalidAudio = PlayerIssue("只支持可离线播放的 MP3、M4A 或 FLAC；不支持直播、分段流或受保护音频。")

    private func expectedLength(_ response: URLResponse) throws -> Int64? {
        guard let http = response as? HTTPURLResponse,
              let url = http.url, Web.secureURL(url.absoluteString) != nil else { throw PlayerIssue("下载没有返回有效的 HTTPS 响应。") }
        if ExpiredAudioLink.canRefresh(httpStatus: http.statusCode) { throw ExpiredAudioLink() }
        guard http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Range") == nil else {
            throw PlayerIssue("服务器未提供完整音频（HTTP \(http.statusCode)）。")
        }
        let cacheControl = http.value(forHTTPHeaderField: "Cache-Control") ?? ""
        if cacheControl.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == "no-store" }) {
            throw PlayerIssue("服务器要求不保存这份音频。")
        }
        if let encoding = http.value(forHTTPHeaderField: "Content-Encoding"), encoding.lowercased() != "identity" {
            throw Self.invalidAudio
        }
        let count = http.expectedContentLength
        guard count <= byteLimit else { throw Self.tooLarge }
        guard count != 0 else { throw Self.incomplete }
        return count < 0 ? nil : count
    }

    private static func detectFormat(_ prefix: Data) throws -> LocalSong.Format {
        if prefix.starts(with: [0x66, 0x4c, 0x61, 0x43]) { return .flac }
        if prefix.starts(with: [0x49, 0x44, 0x33]) || (prefix[0] == 0xff && prefix[1] & 0xe0 == 0xe0) { return .mp3 }
        if prefix[4..<8].elementsEqual([0x66, 0x74, 0x79, 0x70]) { return .m4a }
        throw invalidAudio
    }

    @discardableResult private static func validateAudio(_ url: URL, expectedSeconds: Int,
                                                        format: LocalSong.Format = .mp3) async throws -> DownloadAudioProperties {
        let asset = LocalMusicFiles.asset(at: url)
        let seconds: Double
        let audio: [AVAssetTrack]
        do {
            let playable = try await asset.load(.isPlayable)
            let protected = try await asset.load(.hasProtectedContent)
            seconds = try await asset.load(.duration).seconds
            audio = try await asset.loadTracks(withMediaType: .audio)
            let video = try await asset.loadTracks(withMediaType: .video)
            guard playable, !protected, seconds.isFinite, seconds > 0, !audio.isEmpty, video.isEmpty else { throw invalidAudio }
        } catch {
            try Task.checkCancellation()
            throw invalidAudio
        }
        // 允许目录时长的舍入误差，不把明显短于整首歌的试听片段标成已下载。
        if expectedSeconds > 0, seconds < Double(expectedSeconds) - max(3, Double(expectedSeconds) * 0.05) {
            throw PlayerIssue("音频明显短于目录时长，可能只有试听片段，未保存。")
        }
        var properties = DownloadAudioProperties(format: format.rawValue,
                                                  lossless: format == .flac ? true : format == .mp3 ? false : nil)
        // 可选测量失败不阻断有效音频；不由请求档位、扩展名或文件大小推断码率/位深。
        if let track = audio.first {
            if let rate = try? await track.load(.estimatedDataRate), rate.isFinite, rate > 0, rate <= 100_000_000 {
                properties.bitRate = Int(rate.rounded())
            }
            if let descriptions = try? await track.load(.formatDescriptions), let description = descriptions.first,
               let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                if stream.mSampleRate.isFinite, (1...768_000).contains(stream.mSampleRate) {
                    properties.sampleRate = Int(stream.mSampleRate.rounded())
                }
                if (1...64).contains(stream.mBitsPerChannel) { properties.bitDepth = Int(stream.mBitsPerChannel) }
                if stream.mFormatID == kAudioFormatAppleLossless || stream.mFormatID == kAudioFormatFLAC {
                    properties.lossless = true
                } else if stream.mFormatID == kAudioFormatMPEG4AAC || stream.mFormatID == kAudioFormatMPEGLayer3 {
                    properties.lossless = false
                }
            }
        }
        try Task.checkCancellation()
        return properties
    }

    private static func storageKey(_ track: Track) -> String? {
        guard MusicPlatform(rawValue: track.source) != nil, !track.sourceId.isEmpty, track.sourceId.utf8.count <= 512 else { return nil }
        return SHA256.hash(data: Data(track.id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func root() throws -> URL {
        if let directory { return directory }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("OfflineDownloads", isDirectory: true)
    }

    private func directoryExists(_ url: URL) throws -> Bool {
        do {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        }
    }

    private func media(in entry: URL, format: LocalSong.Format) -> URL {
        entry.appendingPathComponent("audio.\(format.rawValue)", isDirectory: false)
    }

    private func readItem(in entry: URL, key: String) throws -> Item {
        guard try directoryExists(entry) else { throw CocoaError(.fileNoSuchFile) }
        let metadata = entry.appendingPathComponent("song.json")
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let info = try metadata.resourceValues(forKeys: keys)
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, (1...Self.maximumRecordSize).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
        let record = try JSONDecoder().decode(OfflineDownload.self, from: Data(contentsOf: metadata))
        guard Self.canDownload(record.track), Self.storageKey(record.track) == key,
              (1...Self.maximumBytes).contains(record.byteCount) else { throw CocoaError(.fileReadCorruptFile) }
        let audio = try? media(in: entry, format: record.format).resourceValues(forKeys: keys)
        let storedBytes = audio?.isRegularFile == true && audio?.isSymbolicLink != true ? Int64(audio?.fileSize ?? 0) : 0
        return Item(record: record, available: storedBytes == record.byteCount, storedBytes: storedBytes)
    }
}

struct OfflinePlaybackFiles: Sendable {
    let local: LocalMusicFiles
    let downloads: OfflineDownloadFiles

    func address(for track: Track) throws -> PlaybackAddress {
        if track.isLocal { return try local.playbackAddress(for: track) }
        guard let address = downloads.address(for: track) else { throw PlayerIssue("这首歌的离线副本已移除或不可用。") }
        return address
    }

    func availableTracks(in tracks: [Track]) -> [Track] {
        var available: [Track] = []
        for track in tracks {
            if Task.isCancelled { return [] }
            if (try? address(for: track)) != nil { available.append(track) }
        }
        return available
    }
}

@MainActor
final class OfflineDownloads: ObservableObject {
    struct Job {
        let id = UUID()
        let track: Track
        var progress: OfflineDownloadFiles.Progress?
        var savingPresentation = false
        var cancelling = false
        var requestedQuality: PlaybackQuality? = nil
    }
    struct Failure {
        let track: Track
        let message: String
        var requestedQuality: PlaybackQuality? = nil
    }
    struct Result {
        let track: Track
        let quality: DownloadQualityResult
    }

    @Published private(set) var items: [OfflineDownloadFiles.Item] = []
    @Published private(set) var job: Job?
    @Published private(set) var failure: Failure?
    @Published private(set) var selection: DownloadQualitySelection?
    @Published private(set) var result: Result?
    @Published private(set) var presentationMessage: String?
    @Published private(set) var presentationVersions: [String: UUID] = [:]
    @Published private(set) var loading = false
    @Published private(set) var storeProblem: String?
    @Published private(set) var unreadable = 0
    @Published private var loaded = false
    private var task: Task<Void, Never>?
    private var selectionLease: SourceLibrary.SourceLease?
    private var selectionPreference: PlaybackQuality?
    private var pendingSelectionHost: UUID?
    private let sources: SourceLibrary
    private let session: URLSession
    private let presentationTransport: SongPresentationTransport
    let files: OfflineDownloadFiles

    init(sources: SourceLibrary, files: OfflineDownloadFiles = OfflineDownloadFiles(),
         session: URLSession = OfflineDownloadFiles.transport, presentationTransport: SongPresentationTransport = .offline) {
        self.sources = sources
        self.files = files
        self.session = session
        self.presentationTransport = presentationTransport
    }

    func reload(force: Bool = false) async {
        guard !loading, task == nil, !loaded || force else { return }
        loading = true; defer { loading = false }
        let files = files
        do {
            let scan = try await Task.detached(priority: .utility) { try files.scan(cleanAbandonedStages: true) }.value
            items = scan.items; unreadable = scan.unreadable; loaded = true; storeProblem = nil
        } catch { storeProblem = "无法读取离线下载，已有数据未更改。" }
    }

    var canStart: Bool { loaded && !loading && job == nil }

    func item(for track: Track) -> OfflineDownloadFiles.Item? { items.first { $0.id == track.id } }

    // 新入口：只做已有元数据和脚本能力的计划；未知档位在同一任务里直接下载。
    @discardableResult func begin(_ track: Track, hostID: UUID? = nil) -> Bool {
        if failure?.track.id == track.id, let requested = failure?.requestedQuality {
            return start(track, quality: requested)
        }
        guard canStart, item(for: track) == nil, OfflineDownloadFiles.canDownload(track) else { return false }
        guard let lease = sources.reserveLease() else { return false }
        let active = Job(track: track), preference = sources.downloadQuality
        prepare(active)
        pendingSelectionHost = hostID
        task = Task { [weak self, sources = self.sources] in
            guard let self else { sources.release(lease); return }
            var awaitingSelection = false
            defer {
                if awaitingSelection { self.task = nil }
                else { self.finish(active.id, lease: lease) }
            }
            do {
                try Task.checkCancellation()
                let plan = try await self.sources.downloadPlan(for: track, preferredQuality: preference, lease: lease)
                try Task.checkCancellation()
                if plan.requiresSelection {
                    self.selectionLease = lease; self.selectionPreference = preference
                    self.selection = DownloadQualitySelection(id: active.id, track: track, plan: plan, hostID: hostID)
                    awaitingSelection = true
                } else {
                    self.pendingSelectionHost = nil
                    try await self.download(active, preference: preference, lease: lease)
                }
            } catch { self.report(error, for: active) }
        }
        return true
    }

    // 保留旧单曲入口；重试即使从旧按钮发起，也不会丢失上次明确选择。
    @discardableResult func start(_ track: Track, quality: PlaybackQuality? = nil) -> Bool {
        guard canStart, item(for: track) == nil, OfflineDownloadFiles.canDownload(track),
              let lease = sources.reserveLease() else { return false }
        let requested = quality ?? (failure?.track.id == track.id ? failure?.requestedQuality : nil)
        let active = Job(track: track, requestedQuality: requested), preference = sources.downloadQuality
        prepare(active)
        launch(active, preference: preference, lease: lease)
        return true
    }

    @discardableResult func start(_ selection: DownloadQualitySelection, quality: PlaybackQuality) -> Bool {
        guard self.selection?.id == selection.id, self.selection?.plan.contains(quality) == true,
              var active = job, active.id == selection.id, !active.cancelling,
              let lease = selectionLease, let preference = selectionPreference else { return false }
        active.requestedQuality = quality; job = active
        self.selection = nil; selectionLease = nil; selectionPreference = nil; pendingSelectionHost = nil
        launch(active, preference: preference, lease: lease)
        return true
    }

    @discardableResult func retry() -> Bool {
        guard let failure else { return false }
        return start(failure.track, quality: failure.requestedQuality)
    }

    func cancelSelection(_ id: UUID) {
        guard selection?.id == id, let lease = selectionLease else { return }
        selection = nil; selectionLease = nil; selectionPreference = nil; pendingSelectionHost = nil
        AppDiagnostics.shared.record(.downloads, .cancelled)
        finish(id, lease: lease)
    }

    func cancelSelectionPresentation(_ hostID: UUID) {
        guard pendingSelectionHost == hostID else { return }
        if let selection { cancelSelection(selection.id) }
        else if let job { cancel(job.id) }
    }

    private func prepare(_ active: Job) {
        job = active; failure = nil; result = nil; presentationMessage = nil; pendingSelectionHost = nil
        AppDiagnostics.shared.record(.downloads, .start)
    }

    private func finish(_ id: UUID, lease: SourceLibrary.SourceLease) {
        sources.release(lease)
        guard job?.id == id else { return }
        task = nil; job = nil; pendingSelectionHost = nil
    }

    private func launch(_ active: Job, preference: PlaybackQuality, lease: SourceLibrary.SourceLease) {
        task = Task { [weak self, sources = self.sources] in
            guard let self else { sources.release(lease); return }
            defer { self.finish(active.id, lease: lease) }
            do { try await self.download(active, preference: preference, lease: lease) }
            catch { self.report(error, for: active) }
        }
    }

    private func download(_ active: Job, preference: PlaybackQuality, lease: SourceLibrary.SourceLease) async throws {
        let staged = try await stageRefreshingOnce(active.track, quality: active.requestedQuality,
                                                   preference: preference, lease: lease, jobID: active.id)
        defer { files.discard(staged) }
        let item = try files.commit(staged)
        items.insert(item, at: 0)
        if let quality = item.record.qualityResult { result = Result(track: active.track, quality: quality) }
        AppDiagnostics.shared.record(.downloads, .success)
        job?.savingPresentation = true
        await savePresentation(for: active.track)
    }

    private func report(_ error: Error, for active: Job) {
        guard job?.id == active.id else { return }
        if Task.isCancelled { AppDiagnostics.shared.record(.downloads, .cancelled) }
        else {
            AppDiagnostics.shared.record(.downloads, .failure, reason: .classify(error))
            failure = Failure(track: active.track, message: (error as? PlayerIssue)?.message ?? "下载失败，请检查网络及设备剩余空间后重试。",
                              requestedQuality: active.requestedQuality)
        }
    }

    private func stageRefreshingOnce(_ track: Track, quality: PlaybackQuality?, preference: PlaybackQuality, lease: SourceLibrary.SourceLease,
                                     jobID: UUID) async throws -> OfflineDownloadFiles.Staged {
        var previous: DownloadResolution?
        for attempt in 0..<2 {
            try Task.checkCancellation()
            let resolution = try await sources.downloadResolution(for: track, requestedQuality: quality,
                                                                   preferredQuality: preference, lease: lease, refreshing: previous)
            try Task.checkCancellation()
            do {
                return try await files.stage(track, from: resolution.address.url, using: session, resolution: resolution) { [weak self] progress in
                    await self?.update(progress, for: jobID)
                }
            } catch is ExpiredAudioLink {
                try Task.checkCancellation()
                if attempt > 0 { throw PlayerIssue("下载地址已失效，请点击重试。") }
                // 保留同一个下载任务与音质；错误暂存文件已清理，重新取址仅一次。
                previous = resolution
            }
        }
        throw PlayerIssue("无法取得有效的音频下载地址。")
    }

    @discardableResult func fillPresentation(for track: Track) -> Bool {
        guard canStart, let item = item(for: track), item.available else { return false }
        let savedTrack = item.record.track
        job = Job(track: savedTrack, savingPresentation: true)
        presentationMessage = nil
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.task = nil; self.job = nil }
            await self.savePresentation(for: savedTrack, showResult: true)
        }
        return true
    }

    private func savePresentation(for track: Track, showResult: Bool = false) async {
        guard !Task.isCancelled, files.presentation(for: track) != nil else { return }
        do {
            let files = files, transport = presentationTransport
            let worker = Task.detached(priority: .utility) { try await files.fillPresentation(for: track, using: transport) }
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            let update = result.presentation
            let oldCount = item(for: track)?.record.byteCount
            if let index = items.firstIndex(where: { $0.id == track.id }) { items[index] = result.item }
            if update.changed || result.item.record.byteCount != oldCount {
                presentationVersions[track.id] = UUID()
            }
            if showResult && !Task.isCancelled {
                switch (update.hasLyrics, update.hasArtwork) {
                case (true, true): presentationMessage = "歌词和封面均可离线查看。"
                case (true, false): presentationMessage = "歌词已可离线查看，未能保存封面。"
                case (false, true): presentationMessage = "封面已可离线查看，未能保存歌词。"
                case (false, false): presentationMessage = "未能保存歌词或封面，可稍后重试。音频不受影响。"
                }
                if let embedded = result.mp3Embedded {
                    presentationMessage = (presentationMessage ?? "") + (embedded ? " MP3 内嵌封面已回读确认。" : " MP3 未内嵌封面，原音频和已有独立资料保留。")
                }
            }
        } catch { }
    }

    private func update(_ progress: OfflineDownloadFiles.Progress, for id: UUID) {
        guard job?.id == id, job?.cancelling == false else { return }
        job?.progress = progress
    }

    func cancel(_ id: UUID) {
        guard job?.id == id else { return }
        if selection?.id == id { cancelSelection(id); return }
        job?.cancelling = true
        task?.cancel()
    }

    func dismissFailure() { failure = nil }
    func dismissResult() { result = nil }

    func remove(_ item: OfflineDownloadFiles.Item) {
        guard !loading, job?.track.id != item.id else { return }
        do {
            try files.remove(item.record)
            items.removeAll { $0.id == item.id }; storeProblem = nil
            presentationMessage = nil
            presentationVersions[item.id] = nil
        } catch { storeProblem = "无法移除离线副本，请刷新后重试。" }
    }
}

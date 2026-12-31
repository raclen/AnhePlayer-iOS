import AnheZlib
import Foundation

enum LXPlaylistFile {
    private static let limit = 8 * 1024 * 1024
    private static let tooLarge = PlayerIssue("歌单文件或解压后内容超过 8 MiB，请在洛雪中分歌单导出。", code: .tooLarge)
    private static let tooManyEntries = PlayerIssue("文件超过 200 张歌单或 20,000 条曲目的上限，请分批导出。", code: .entryLimit)
    private static let invalid = PlayerIssue("无法识别洛雪歌单，请选择导出的歌单，而不是设置或完整备份。", code: .invalidPlaylist)
    private static let damaged = PlayerIssue("无法解压歌单文件，文件可能不完整或已损坏。", code: .badGzip)

    static func read(from url: URL) throws -> [PlaylistImportPreview] {
        guard url.isFileURL, ["lxmc", "json"].contains(url.pathExtension.lowercased()) else {
            throw PlayerIssue("请选择 .lxmc 或 .json 格式的洛雪歌单文件。", code: .wrongExtension)
        }
        try Task.checkCancellation()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            var coordinationError: NSError?
            var result: Result<Data, Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
                result = Result { try readBytes(at: readableURL) }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw CocoaError(.fileReadUnknown) }
            return try parse(result.get())
        } catch let issue as PlayerIssue { throw issue }
        catch is CancellationError { throw CancellationError() }
        catch {
            let code = DiagnosticCode.classify(error)
            throw PlayerIssue("无法读取歌单文件。若文件在云端，请先在「文件」中下载到本机。", code: code == .unknown ? .fileRead : code)
        }
    }

    private static func readBytes(at url: URL) throws -> Data {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw PlayerIssue("请选择歌单文件，而不是文件夹。", code: .notFile)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while data.count <= limit {
            try Task.checkCancellation()
            guard let bytes = try file.read(upToCount: min(64 * 1024, limit + 1 - data.count)), !bytes.isEmpty else { break }
            data.append(bytes)
        }
        return data
    }

    static func parse(_ input: Data) throws -> [PlaylistImportPreview] {
        guard input.count <= limit else { throw tooLarge }
        try Task.checkCancellation()
        var data = input.starts(with: [0x1f, 0x8b]) ? try gunzip(input) : input
        if data.starts(with: [0xef, 0xbb, 0xbf]) { data = data.dropFirst(3) }
        let file: Export
        do { file = try JSONDecoder().decode(Export.self, from: data) }
        catch let issue as PlayerIssue { throw issue }
        catch is CancellationError { throw CancellationError() }
        catch { throw invalid }
        guard !file.previews.isEmpty else { throw PlayerIssue("文件中没有可预览的歌单。", code: .emptyPlaylist) }
        return file.previews
    }

    private static func gunzip(_ input: Data) throws -> Data {
        var stream = z_stream()
        // 31 表示仅接收 gzip 包装，zlib 会校验每个成员的 CRC 与长度。
        guard inflateInit2_(&stream, 31, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw damaged }
        defer { inflateEnd(&stream) }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 32 * 1024)
        return try input.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            stream.next_in = UnsafeMutablePointer(mutating: bytes.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = UInt32(bytes.count)
            while true {
                try Task.checkCancellation()
                let before = stream.avail_in
                let (status, count) = buffer.withUnsafeMutableBufferPointer { chunk -> (Int32, Int) in
                    stream.next_out = chunk.baseAddress
                    stream.avail_out = UInt32(chunk.count)
                    let status = inflate(&stream, Z_NO_FLUSH)
                    let count = chunk.count - Int(stream.avail_out)
                    stream.next_out = nil
                    return (status, count)
                }
                guard data.count + count <= limit else { throw tooLarge }
                data.append(contentsOf: buffer.prefix(count))
                if status == Z_STREAM_END {
                    if stream.avail_in == 0 { return data }
                    let remaining = stream.avail_in, next = stream.next_in
                    guard inflateReset(&stream) == Z_OK else { throw damaged }
                    stream.avail_in = remaining; stream.next_in = next
                } else if status != Z_OK || (count == 0 && before == stream.avail_in) { throw damaged }
            }
        }
    }

    private struct Export: Decodable {
        let previews: [PlaylistImportPreview]
        private enum CodingKeys: String, CodingKey { case type, data }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let type = try values.decode(String.self, forKey: .type)
            let v2 = type.hasSuffix("_v2")
            var remaining = 20_000
            switch type {
            case "playListPart", "playListPart_v2":
                previews = [try Self.sheet(from: values.superDecoder(forKey: .data), index: 0, v2: v2, remaining: &remaining)]
            case "playList", "playList_v2":
                var sheets = try values.nestedUnkeyedContainer(forKey: .data), result: [PlaylistImportPreview] = []
                while !sheets.isAtEnd {
                    try Task.checkCancellation()
                    guard result.count < 200 else { throw tooManyEntries }
                    result.append(try Self.sheet(from: sheets.superDecoder(), index: result.count, v2: v2, remaining: &remaining))
                }
                previews = result
            default: throw invalid
            }
        }

        private enum SheetKey: String, CodingKey { case name, list }

        private static func sheet(from decoder: Decoder, index: Int, v2: Bool, remaining: inout Int) throws -> PlaylistImportPreview {
            let values = try decoder.container(keyedBy: SheetKey.self)
            let title = (try? values.decode(String.self, forKey: .name)) ?? ""
            let name = clean(title, max: 1024).split(whereSeparator: \.isNewline).joined(separator: " ")
            var list = try values.nestedUnkeyedContainer(forKey: .list)
            guard (list.count ?? 0) <= remaining else { throw tooManyEntries }
            var total = 0, seen = Set<String>(), tracks: [Track] = []
            // 不先生成整张原始曲目数组，避免低字节、高条目数的文件造成内存放大。
            while !list.isAtEnd {
                try Task.checkCancellation()
                guard remaining > 0 else { throw tooManyEntries }
                total += 1; remaining -= 1
                let entry = try list.superDecoder()
                if let track = (try? Row(from: entry))?.track(v2: v2), seen.insert(track.id).inserted { tracks.append(track) }
            }
            return .init(title: name.isEmpty ? "未命名歌单 \(index + 1)" : name, tracks: tracks, total: total)
        }
    }

    private struct Row: Decodable {
        let source, name: String
        let singer, interval: String?
        let legacy: Fields
        let meta: Fields?
        private enum CodingKeys: String, CodingKey { case source, name, singer, interval, meta }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            source = try values.decode(String.self, forKey: .source).trimmingCharacters(in: .whitespacesAndNewlines)
            name = try values.decode(String.self, forKey: .name)
            singer = try? values.decode(String.self, forKey: .singer)
            interval = try? values.decode(String.self, forKey: .interval)
            legacy = try Fields(from: decoder)
            meta = try? values.decode(Fields.self, forKey: .meta)
        }

        func track(v2: Bool) -> Track? {
            guard let platform = MusicPlatform(rawValue: source), platform != .qishui,
                  let fields = v2 ? meta : legacy else { return nil }
            let title = clean(name, max: 1024)
            guard !title.isEmpty else { return nil }
            let mid = v2 ? fields.songId : fields.songmid
            let id: String, songmid: String
            switch platform {
            case .netease:
                guard let value = digits(mid) else { return nil }
                id = value; songmid = value
            case .kuwo:
                let rid = mid.map { $0.hasPrefix("MUSIC_") ? String($0.dropFirst(6)) : $0 }
                guard let value = digits(rid) else { return nil }
                id = value; songmid = value
            case .qq:
                guard let value = mid, QQCatalog.validMID(value) else { return nil }
                id = value; songmid = value
            case .kugou:
                guard let value = fields.hash, KugouKuwoCatalog.isHash(value) else { return nil }
                id = value.lowercased(); songmid = digits(mid) ?? mid.flatMap { KugouKuwoCatalog.isHash($0) ? $0.lowercased() : nil } ?? id
            case .qishui: return nil
            }
            var extra = MusicInfo.LXFileFields()
            if platform == .qq {
                extra.numericSongID = digits(v2 ? fields.id : fields.songId)
                extra.strMediaMid = fields.strMediaMid.flatMap { QQCatalog.validMID($0) ? $0 : nil }
                extra.albumMid = fields.albumMid.flatMap { QQCatalog.validMID($0) ? $0 : nil }
            } else if platform == .kugou { extra.albumAudioId = digits(fields.albumAudioId) }
            let cover = safeCover(v2 ? fields.picUrl : fields.img, platform: platform, albumMid: extra.albumMid)
            let artist = clean(singer ?? "", max: 1024)
            let seconds = duration(interval)
            let (qualities, byType) = musicQualities(fields, v2: v2, platform: platform)
            let info = MusicInfo(id: "\(source)_\(id)", songmid: songmid, name: title, singer: artist, source: source,
                                 interval: seconds > 0 ? String(format: "%02d:%02d", seconds / 60, seconds % 60) : "00:00",
                                 musicId: platform == .netease ? id : nil,
                                 meta: .init(songId: songmid, albumName: clean(fields.albumName ?? "", max: 1024), albumId: digits(fields.albumId),
                                             qualitys: qualities, _qualitys: byType, picUrl: cover?.absoluteString),
                                 mid: platform == .qq ? id : nil, hash: platform == .kugou ? id : nil, lxFile: extra)
            return .init(source: source, sourceId: id, title: title, artist: artist, seconds: seconds, sourceData: info)
        }
    }

    private struct Fields: Decodable {
        let id, songId, songmid, hash, albumName, albumId, picUrl, img, strMediaMid, albumMid, albumAudioId: String?
        let types, qualitys: [QualityRow]
        let _types, _qualitys: [String: QualityRow]
        private enum CodingKeys: String, CodingKey {
            case id, songId, songmid, hash, albumName, albumId, picUrl, img, strMediaMid, albumMid, albumAudioId
            case types, qualitys, _types, _qualitys
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            func idValue(_ key: CodingKeys) -> String? { (try? values.decode(Identifier.self, forKey: key))?.value }
            func text(_ key: CodingKeys) -> String? { try? values.decode(String.self, forKey: key) }
            id = idValue(.id); songId = idValue(.songId); songmid = idValue(.songmid); hash = text(.hash)
            albumName = text(.albumName); albumId = idValue(.albumId); picUrl = text(.picUrl); img = text(.img)
            strMediaMid = text(.strMediaMid); albumMid = text(.albumMid); albumAudioId = idValue(.albumAudioId)
            types = (try? values.decode([QualityRow].self, forKey: .types)) ?? []
            qualitys = (try? values.decode([QualityRow].self, forKey: .qualitys)) ?? []
            _types = (try? values.decode([String: QualityRow].self, forKey: ._types)) ?? [:]
            _qualitys = (try? values.decode([String: QualityRow].self, forKey: ._qualitys)) ?? [:]
        }
    }

    private struct Identifier: Decodable {
        let value: String
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) { value = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            else { value = String(try container.decode(UInt64.self)) }
        }
    }

    private struct QualityRow: Decodable {
        let type, size, hash: String?
        private enum CodingKeys: String, CodingKey { case type, size, hash }
        init(from decoder: Decoder) throws {
            guard let values = try? decoder.container(keyedBy: CodingKeys.self) else {
                type = nil; size = nil; hash = nil; return
            }
            type = try? values.decode(String.self, forKey: .type)
            size = (try? values.decode(Identifier.self, forKey: .size))?.value
            hash = try? values.decode(String.self, forKey: .hash)
        }
    }

    private static func musicQualities(_ fields: Fields, v2: Bool, platform: MusicPlatform) -> ([MusicInfo.Quality], [String: MusicInfo.QualityInfo]) {
        let array = v2 ? fields.qualitys : fields.types, map = v2 ? fields._qualitys : fields._types
        let order = ["128k", "320k", "flac", "flac24bit"]
        var output: [String: MusicInfo.QualityInfo] = [:]
        func merge(_ row: QualityRow, type: String) {
            guard order.contains(type) else { return }
            let size = row.size.flatMap { $0.range(of: #"^[0-9][0-9. ]{0,24}(?:[KMG]i?B?|B)?$"#, options: [.regularExpression, .caseInsensitive]) != nil ? $0 : nil }
            let hash = platform == .kugou ? row.hash.flatMap { KugouKuwoCatalog.isHash($0) ? $0.lowercased() : nil } : nil
            let old = output[type]
            output[type] = .init(size: size ?? old?.size, hash: hash ?? old?.hash)
        }
        for entry in array { if let type = entry.type { merge(entry, type: type) } }
        for (type, entry) in map { merge(entry, type: type) }
        if output.isEmpty { output["128k"] = .init() }
        let qualities = order.compactMap { type in output[type].map { MusicInfo.Quality(type: type, size: $0.size, hash: $0.hash) } }
        return (qualities, output)
    }

    private static func safeCover(_ raw: String?, platform: MusicPlatform, albumMid: String?) -> URL? {
        if let raw, raw.utf8.count <= 1024,
           var parts = URLComponents(string: raw.replacingOccurrences(of: "{size}", with: "480")),
           let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
           parts.query == nil, parts.fragment == nil, parts.user == nil, parts.password == nil, parts.port == nil {
            parts.scheme = "https"
            if let text = parts.url?.absoluteString {
                switch platform {
                case .netease: return NeteasePresentation.coverURL(text)
                case .qq: if let url = QQCatalog.coverURL(text) { return url }
                case .kuwo, .kugou: return KugouKuwoCatalog.coverURL(text, platform: platform)
                case .qishui: return nil
                }
            }
        }
        return albumMid.flatMap { QQCatalog.coverURL("https://y.gtimg.cn/music/photo_new/T002R500x500M000\($0).jpg") }
    }

    private static func digits(_ text: String?) -> String? {
        guard let text, (1...32).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return text
    }

    private static func clean(_ text: String, max: Int) -> String {
        MusicText.display(String(text.prefix(max)))
    }

    private static func duration(_ interval: String?) -> Int {
        guard let interval, interval.utf8.count <= 20 else { return 0 }
        let parts = interval.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return 0 }
        let numbers = parts.compactMap { digits(String($0)).flatMap { Int($0) } }
        guard numbers.count == parts.count, let seconds = numbers.last, seconds < 60, numbers[0] <= 9999,
              numbers.count == 2 || numbers[1] < 60 else { return 0 }
        return numbers.reduce(0) { $0 * 60 + $1 }
    }
}

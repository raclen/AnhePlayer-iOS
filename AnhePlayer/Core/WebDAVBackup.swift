import Foundation
import CoreFoundation

struct WebDAVBackup {
    typealias Row = [String: Any]
    static let favoritesID = "favorite"
    static let radioID = "__radio_favorite__"
    static let radioPlatform = "radio-browser"
    static let byteLimit = 16 * 1024 * 1024
    private static let invalid = PlayerIssue("云端备份不是有效的 AnhePlayer v1 备份，未修改数据。")
    private static let tooLarge = PlayerIssue("备份超过 16 MiB、500 张歌单或 50,000 条记录的限制。")

    struct Sheet {
        let id, title: String
        var rows: [Row]
        var isSpecial: Bool { id == WebDAVBackup.favoritesID || id == WebDAVBackup.radioID }
    }

    struct Preview {
        let date: Date?
        let playlists, songs, favorites, stations, skipped: Int
        var canReplace: Bool { playlists + favorites + stations > 0 && skipped == 0 }
    }

    let date: Date?
    var sheets: [Sheet]

    static func decode(_ input: Data) throws -> WebDAVBackup {
        guard input.count <= byteLimit else { throw tooLarge }
        let data = input.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(input.dropFirst(3)) : input
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Row,
              root["version"] == nil || identifier(root["version"]) == "1",
              let list = root["musicSheets"] as? [Row] else { throw invalid }
        guard list.count <= 500 else { throw tooLarge }
        var used = Set<String>(), remaining = 50_000
        let sheets = try list.map { sheet -> Sheet in
            guard let id = safeKey(sheet["id"]), used.insert(id.lowercased()).inserted,
                  let title = sheet["title"] as? String, let rows = sheet["musicList"] as? [Row] else { throw invalid }
            remaining -= rows.count
            guard remaining >= 0 else { throw tooLarge }
            let folded = id.lowercased()
            return Sheet(id: [favoritesID, radioID].contains(folded) ? folded : id, title: title, rows: rows)
        }
        let time = identifier(root["createdAt"]).flatMap(Int64.init)
        let date = time.flatMap { $0 > 0 && $0 < 10_000_000_000_000 ? Date(timeIntervalSince1970: Double($0) / 1000) : nil }
        return .init(date: date, sheets: sheets)
    }

    func encode() throws -> Data {
        guard sheets.count <= 500, sheets.reduce(0, { $0 + $1.rows.count }) <= 50_000 else { throw Self.tooLarge }
        let data = try JSONSerialization.data(withJSONObject: [
            "version": 1, "createdAt": Int64((date ?? .now).timeIntervalSince1970 * 1000),
            "musicSheets": sheets.map { ["id": $0.id, "title": $0.title, "musicList": $0.rows] }
        ], options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= Self.byteLimit else { throw Self.tooLarge }
        return data
    }

    // 远端优先保留原 ID、顺序及其他端专有条目。本机补充缺失项，不传播删除。
    func merging(_ local: WebDAVBackup) -> (document: WebDAVBackup, hasChanges: Bool) {
        var combined = self, matched = Set<Int>(), changed = false
        let localIDs = Set(local.sheets.map { $0.id.lowercased() })
        for sheet in local.sheets {
            let idMatch = combined.sheets.firstIndex { $0.id.caseInsensitiveCompare(sheet.id) == .orderedSame }
            let index = idMatch ?? combined.sheets.indices.first {
                !sheet.isSpecial && !combined.sheets[$0].isSpecial && !matched.contains($0)
                    && !localIDs.contains(combined.sheets[$0].id.lowercased())
                    && Self.playlistName(combined.sheets[$0].title) == Self.playlistName(sheet.title)
            }
            if let index {
                matched.insert(index)
                var seen = Set(combined.sheets[index].rows.compactMap(Self.rowKey))
                let extra = sheet.rows.filter { Self.rowKey($0).map { seen.insert($0).inserted } ?? false }
                if !extra.isEmpty { combined.sheets[index].rows.append(contentsOf: extra); changed = true }
            } else {
                matched.insert(combined.sheets.count)
                combined.sheets.append(sheet)
                changed = true
            }
        }
        return (Self(date: changed ? .now : date, sheets: combined.sheets), changed)
    }

    var preview: Preview {
        var playlists = 0, songs = 0, favorites = 0, stations = 0, skipped = 0
        for sheet in sheets {
            if sheet.id == Self.radioID {
                let count = sheet.rows.compactMap(Self.station).count
                stations += count; skipped += sheet.rows.count - count
            } else {
                let count = sheet.rows.compactMap(Self.track).count
                if sheet.id == Self.favoritesID { favorites += count }
                else if count > 0 || sheet.rows.isEmpty { playlists += 1; songs += count }
                skipped += sheet.rows.count - count
            }
        }
        return .init(date: date, playlists: playlists, songs: songs, favorites: favorites, stations: stations, skipped: skipped)
    }

    static func rowKey(_ row: Row) -> String? {
        if let (platform, id, _) = origin(row), !text(row["title"] ?? row["name"], limit: 500).isEmpty {
            return "\(platform.rawValue)\u{0}\(id)"
        }
        if let station = station(row) { return "\(radioPlatform)\u{0}\(station.id.uuidString.lowercased())" }
        return nil
    }

    static func playlistName(_ raw: String) -> String {
        let name = text(raw, limit: 80).split(whereSeparator: \.isNewline).joined(separator: " ")
        return name.isEmpty ? "未命名歌单" : name
    }

    static func track(_ row: Row) -> Track? {
        guard let (platform, id, original) = origin(row) else { return nil }
        let source = platform.rawValue
        let title = text(row["title"] ?? row["name"], limit: 500)
        guard !title.isEmpty else { return nil }
        let singer = text(row["artist"] ?? row["singer"], limit: 500)
        let meta = row["meta"] as? Row ?? [:]
        let seconds = duration(row)
        let songmid = platform == .kugou ? (digits(row["songmid"] ?? meta["songId"]) ?? id) : id
        let cover = coverURL(row["artwork"] ?? row["img"] ?? row["picUrl"] ?? meta["picUrl"], for: platform)
        var details = MusicInfo.LXFileFields()
        if platform == .qq {
            details.numericSongID = digits(row["songId"] ?? meta["numericSongID"])
            details.strMediaMid = qqID(row["strMediaMid"] ?? meta["strMediaMid"])
            details.albumMid = qqID(row["albumMid"] ?? meta["albumMid"])
        } else if platform == .kugou { details.albumAudioId = digits(row["albumAudioId"] ?? meta["albumAudioId"]) }
        let mappings = qualityMap(meta["_qualitys"] ?? row["_types"], list: meta["qualitys"] ?? row["types"], platform: platform)
        let info = MusicInfo(id: "\(source)_\(id)", songmid: songmid, name: title, singer: singer, source: source,
                             interval: String(format: "%02d:%02d", seconds / 60, seconds % 60),
                             musicId: platform == .netease ? id : nil,
                             meta: .init(songId: songmid, albumName: text(row["album"] ?? row["albumName"] ?? meta["albumName"], limit: 500),
                                         albumId: digits(row["albumId"] ?? meta["albumId"]),
                                         qualitys: mappings.keys.sorted().map { .init(type: $0, size: mappings[$0]?.size, hash: mappings[$0]?.hash) },
                                         _qualitys: mappings, picUrl: cover), mid: platform == .qq ? id : nil,
                             hash: platform == .kugou ? id : nil,
                             qishui: platform == .qishui ? .init(artists: [], duration: seconds > 0 ? Double(seconds) : nil) : nil,
                             lxFile: details)
        return .init(source: source, sourceId: id, title: title, artist: singer, seconds: seconds, sourceData: info,
                     backupOrigin: original.platform == source && original.id == id ? nil : original)
    }

    static func row(for track: Track) -> Row? {
        guard let platform = MusicPlatform(rawValue: track.source), let id = trackID(track.sourceId, for: platform) else { return nil }
        let info = track.sourceData
        var row: Row = ["platform": track.source, "id": id, "title": track.title, "artist": track.artist,
                        "duration": track.seconds, "album": info?.meta.albumName ?? "", "songmid": info?.songmid ?? id]
        if let original = track.backupOrigin,
           let restored = origin(["platform": original.platform, "id": original.id, "source": track.source]),
           restored.0 == platform, restored.1 == id {
            row["platform"] = original.platform; row["id"] = original.id
            if alias(original.platform) == nil { row["source"] = track.source }
        }
        row["artwork"] = coverURL(info?.meta.picUrl, for: platform)
        row["albumId"] = info?.meta.albumId
        row["hash"] = info?.hash; row["mid"] = info?.mid; row["musicId"] = info?.musicId
        row["songId"] = info?.lxFile?.numericSongID; row["strMediaMid"] = info?.lxFile?.strMediaMid
        row["albumMid"] = info?.lxFile?.albumMid; row["albumAudioId"] = info?.lxFile?.albumAudioId
        row["types"] = info?.meta.qualitys.map { entry -> Row in
            var item: Row = ["type": entry.type]; item["size"] = entry.size; item["hash"] = entry.hash; return item
        }
        row["_types"] = info?.meta._qualitys.mapValues { entry -> Row in
            var item: Row = [:]; item["size"] = entry.size; item["hash"] = entry.hash; return item
        }
        return row
    }

    static func station(_ row: Row) -> RadioStation? {
        guard identifier(row["platform"]) == radioPlatform, let value = identifier(row["id"]),
              let id = UUID(uuidString: value) else { return nil }
        let name = text(row["title"] ?? row["name"], limit: 200)
        guard !name.isEmpty else { return nil }
        let fields = row["radioBrowser"] as? Row ?? [:]
        return .init(id: id, name: name, country: text(fields["country"], limit: 80), language: text(fields["language"], limit: 80),
                     codec: text(fields["codec"], limit: 32), bitrate: min(10_000, digits(fields["bitrate"]).flatMap(Int.init) ?? 0))
    }

    static func row(for station: RadioStation) -> Row {
        let id = station.id.uuidString.lowercased()
        // 安卓 v1 导入要求有 HTTPS URL；用按 UUID 的公开目录播放列表，不保存上游直链。
        return ["platform": radioPlatform, "id": id, "title": station.name, "artist": station.subtitle,
                "url": "https://de1.api.radio-browser.info/m3u/stations/byuuid/\(id)",
                "radioBrowser": ["country": station.country, "language": station.language, "codec": station.codec, "bitrate": station.bitrate]]
    }

    private static func identifier(_ value: Any?) -> String? {
        if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.stringValue
    }

    private static func safeKey(_ value: Any?) -> String? {
        guard let key = identifier(value), (1...256).contains(key.utf8.count),
              !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return key
    }

    private static func digits(_ value: Any?) -> String? {
        guard let string = identifier(value), (1...32).contains(string.utf8.count),
              string.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return string
    }

    private static func qqID(_ value: Any?) -> String? {
        identifier(value).flatMap { QQCatalog.validMID($0) ? $0 : nil }
    }

    private static func excluded(_ value: String) -> Bool {
        let key = value.lowercased()
        return ["local", "本地", "本地音乐", radioPlatform, "kg_concept", "qsvip", "qq svip"].contains(key)
            || value.contains("概念")
    }

    private static func alias(_ value: String) -> String? {
        let key = value.lowercased()
        guard !excluded(key) else { return nil }
        if ["wy", "netease", "163", "网易音乐"].contains(key) || key.hasSuffix("-wy") || key.contains("网易云") || key.contains("小芸") { return "wy" }
        if ["tx", "qq", "yqq", "qqmusic", "tencent"].contains(key) || key.hasSuffix("-tx") || key.contains("qq音乐") || key.contains("qq 音乐") || key.contains("腾讯音乐") || key.contains("小秋") { return "tx" }
        if ["kg", "kugou"].contains(key) || key.hasSuffix("-kg") || key.contains("酷狗") || key.contains("小枸") { return "kg" }
        if ["kw", "kuwo"].contains(key) || key.hasSuffix("-kw") || key.contains("酷我") || key.contains("小蜗") { return "kw" }
        if ["qs", "qishui", "soda"].contains(key) || key.hasSuffix("-qs") || key.hasSuffix("-qishui") || key.contains("汽水") { return "qs" }
        if ["mg", "migu"].contains(key) || key.hasSuffix("-mg") || key.contains("咪咕") || key.contains("小蜜") { return "mg" }
        return nil
    }

    private static func origin(_ row: Row) -> (MusicPlatform, String, Track.BackupOrigin)? {
        guard let rawID = safeKey(row["id"]) else { return nil }
        let rawPlatform = identifier(row["platform"]) ?? "", source = identifier(row["source"]) ?? ""
        guard !excluded(rawPlatform), !excluded(source), rawPlatform.isEmpty || safeKey(rawPlatform) != nil else { return nil }
        let parts = rawID.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let prefix = parts.count == 2 ? String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        guard !excluded(prefix) else { return nil }
        let prefixCode = alias(prefix)
        let declared = [alias(rawPlatform), prefixCode, alias(source)].compactMap { $0 }
        let candidate = prefixCode != nil ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : rawID
        guard Set(declared).count == 1, let code = declared.first, let platform = MusicPlatform(rawValue: code),
              let id = trackID(candidate, for: platform) else { return nil }
        return (platform, id, .init(platform: rawPlatform.isEmpty ? (prefix.isEmpty ? code : prefix) : rawPlatform, id: rawID))
    }

    private static func trackID(_ id: String, for platform: MusicPlatform) -> String? {
        switch platform {
        case .netease, .qishui: return digits(id)
        case .kuwo: return digits(id.lowercased().hasPrefix("music_") ? String(id.dropFirst(6)) : id)
        case .kugou: return KugouKuwoCatalog.isHash(id) ? id.lowercased() : nil
        case .qq: return qqID(id)
        }
    }

    private static func text(_ value: Any?, limit: Int) -> String {
        MusicText.display(String(((value as? String) ?? "").prefix(limit)))
    }

    private static func duration(_ row: Row) -> Int {
        if let seconds = identifier(row["duration"]).flatMap(Double.init), seconds.isFinite, (0...604_800).contains(seconds) {
            return Int(seconds)
        }
        let parts = text(row["interval"], limit: 20).split(separator: ":", omittingEmptySubsequences: false)
        let values = parts.compactMap { Int($0) }.filter { (0...604_800).contains($0) }
        guard (2...3).contains(parts.count), parts.count == values.count, values.dropFirst().allSatisfy({ $0 < 60 }) else { return 0 }
        return min(604_800, values.reduce(0) { $0 * 60 + $1 })
    }

    private static func coverURL(_ value: Any?, for platform: MusicPlatform) -> String? {
        guard let raw = value as? String, raw.utf8.count <= 1024, var parts = URLComponents(string: raw),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), parts.user == nil, parts.password == nil,
              parts.port == nil, parts.query == nil, parts.fragment == nil else { return nil }
        parts.scheme = "https"
        guard let url = parts.url else { return nil }
        switch platform {
        case .netease: return NeteasePresentation.coverURL(url.absoluteString)?.absoluteString
        case .qq: return QQCatalog.coverURL(url.absoluteString)?.absoluteString
        case .kuwo, .kugou: return KugouKuwoCatalog.coverURL(url.absoluteString, platform: platform)?.absoluteString
        case .qishui: return QishuiCatalog.coverURL(url.absoluteString)?.absoluteString
        }
    }

    private static func qualityMap(_ map: Any?, list: Any?, platform: MusicPlatform) -> [String: MusicInfo.QualityInfo] {
        let allowed = ["128k", "320k", "flac", "flac24bit"]
        var entries: [String: MusicInfo.QualityInfo] = [:]
        func insert(_ type: String, _ row: Row) {
            guard allowed.contains(type) else { return }
            let size = identifier(row["size"]).flatMap { value in
                value.range(of: #"^[0-9][0-9. ]{0,24}(?:[KMG]i?B?|B)?$"#, options: [.regularExpression, .caseInsensitive]) == nil ? nil : value
            }
            let hash = platform == .kugou ? identifier(row["hash"]).flatMap { KugouKuwoCatalog.isHash($0) ? $0.lowercased() : nil } : nil
            entries[type] = .init(size: size ?? entries[type]?.size, hash: hash ?? entries[type]?.hash)
        }
        for item in (list as? [Row] ?? []).prefix(16) { if let type = identifier(item["type"]) { insert(type, item) } }
        for type in allowed { if let item = (map as? [String: Row])?[type] { insert(type, item) } }
        return entries.isEmpty ? ["128k": .init()] : entries
    }
}

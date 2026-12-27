import Foundation

struct WebDAVLocalState: Equatable {
    var playlists: [LocalPlaylists.Playlist]
    var favorites: [Track]
    var stations: [RadioStation]

    func export() -> WebDAVBackup {
        var sheets: [WebDAVBackup.Sheet] = [
            .init(id: WebDAVBackup.favoritesID, title: "默认收藏", rows: favorites.compactMap(WebDAVBackup.row(for:)))
        ]
        if !stations.isEmpty {
            sheets.append(.init(id: WebDAVBackup.radioID, title: "电台收藏", rows: stations.map(WebDAVBackup.row(for:))))
        }
        for playlist in playlists {
            let rows = playlist.tracks.compactMap(WebDAVBackup.row(for:))
            // 仅有本机音频的歌单不能在其他设备播放，不导出成空歌单。
            if !playlist.tracks.isEmpty && rows.isEmpty { continue }
            sheets.append(.init(id: playlist.backupID, title: playlist.name, rows: rows))
        }
        return .init(date: .now, sheets: sheets)
    }

    func importing(_ data: WebDAVBackup, replacing: Bool) throws -> Self {
        var output = self, matched = Set<UUID>()
        let incomingIDs = Set(data.sheets.map { $0.id.lowercased() })
        if replacing { output.playlists = [] }
        for sheet in data.sheets {
            if sheet.id == WebDAVBackup.radioID {
                output.stations = Self.unique((replacing ? [] : stations) + sheet.rows.compactMap(WebDAVBackup.station), by: \.id)
                continue
            }
            let tracks = sheet.rows.compactMap(WebDAVBackup.track)
            if sheet.id == WebDAVBackup.favoritesID {
                let keep = replacing ? favorites.filter { WebDAVBackup.row(for: $0) == nil } : favorites
                output.favorites = Self.mergeTracks(keep, with: tracks)
                continue
            }
            if tracks.isEmpty && !sheet.rows.isEmpty { continue }
            let name = WebDAVBackup.playlistName(sheet.title)
            let found = playlists.first { !matched.contains($0.id) && $0.backupID.caseInsensitiveCompare(sheet.id) == .orderedSame }
                ?? playlists.first { !matched.contains($0.id) && $0.name == name
                    && !incomingIDs.contains($0.backupID.lowercased()) }
            var playlist = found ?? .init(id: UUID(), name: name)
            matched.insert(playlist.id)
            if replacing {
                playlist.name = name
                playlist.tracks = playlist.tracks.filter { WebDAVBackup.row(for: $0) == nil }
            }
            playlist.webDAVID = sheet.id == playlist.id.uuidString.lowercased() ? nil : sheet.id
            playlist.tracks = Self.mergeTracks(playlist.tracks, with: tracks)
            if let index = output.playlists.firstIndex(where: { $0.id == playlist.id }) { output.playlists[index] = playlist }
            else { output.playlists.append(playlist) }
        }
        if replacing {
            // 覆盖恢复不删除其他设备无法表示的本机曲目或所在歌单。
            for var playlist in playlists where !matched.contains(playlist.id) {
                playlist.tracks = playlist.tracks.filter { WebDAVBackup.row(for: $0) == nil }
                if !playlist.tracks.isEmpty { output.playlists.append(playlist) }
            }
        }
        guard output.stations.count <= RadioFavorites.limit else { throw PlayerIssue("合并结果超过 500 个电台收藏，未更改本机。") }
        return output
    }

    private static func mergeTracks(_ existing: [Track], with incoming: [Track]) -> [Track] {
        let remoteOrigins = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return unique(existing.map { track in
            guard let remote = remoteOrigins[track.id] else { return track }
            // 保留本机曲目的 source/sourceId 与已有完整元数据，只补齐缺失的 sourceData，并跟随远端原始字段。
            if track.sourceData == nil, let sourceData = remote.sourceData {
                return Track(source: track.source, sourceId: track.sourceId, title: track.title, artist: track.artist,
                             seconds: track.seconds, sourceData: sourceData, backupOrigin: remote.backupOrigin)
            }
            var updated = track
            updated.backupOrigin = remote.backupOrigin
            return updated
        } + incoming, by: \.id)
    }

    private static func unique<T, Key: Hashable>(_ values: [T], by key: KeyPath<T, Key>) -> [T] {
        var used = Set<Key>()
        return values.filter { used.insert($0[keyPath: key]).inserted }
    }
}

@MainActor
struct WebDAVLocalWrite {
    let url: URL
    let data: Data
    let original: Data?
    let publish: () -> Void
    let validate: () throws -> Void

    init(url: URL, data: Data, validate: @escaping () throws -> Void = {}, publish: @escaping () -> Void) throws {
        self.url = url; self.data = data; self.validate = validate; self.publish = publish
        do { original = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { original = nil }
    }

    static func apply(_ writes: [Self]) throws {
        // 所有分区先校验再写入，异步脚本验证期间的手动换源不能被旧快照覆盖。
        for record in writes { try record.validate() }
        var finished: [Self] = []
        do {
            for record in writes {
                try record.data.write(to: record.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                finished.append(record)
            }
        } catch {
            var rolledBack = true
            for record in finished.reversed() {
                do {
                    if let original = record.original {
                        try original.write(to: record.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    } else { try FileManager.default.removeItem(at: record.url) }
                } catch { rolledBack = false }
            }
            throw PlayerIssue(rolledBack ? "无法写入本机音乐库，未应用恢复。" : "恢复写入失败且部分文件无法回滚，请暂停同步并重启后检查本机数据。")
        }
        for record in writes { record.publish() }
    }
}

import SwiftUI
import UniformTypeIdentifiers

struct PlaylistsView: View {
    @EnvironmentObject private var playlists: LocalPlaylists
    @State private var showImport = false
    let open: (UUID) -> Void
    let create: () -> Void

    var body: some View {
        List {
            if let problem = playlists.problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            if playlists.lists.isEmpty {
                Label("还没有歌单", systemImage: "music.note.list").foregroundStyle(.secondary)
            }
            ForEach(playlists.lists) { playlist in
                Button { open(playlist.id) } label: {
                    HStack {
                        Label(playlist.name, systemImage: "music.note.list").foregroundStyle(.primary)
                        Spacer()
                        Text("\(playlist.tracks.count) 首").font(.caption).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
            }
        }
        .navigationTitle("我的歌单").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { showImport = true } label: { Label("导入歌单", systemImage: "square.and.arrow.down") }
                Button(action: create) { Label("新建歌单", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $showImport) { PlaylistImportView() }
    }
}

struct PlaylistImportView: View {
    private enum Input: String, CaseIterable, Identifiable {
        case link = "平台链接", file = "洛雪文件", m3u = "本地 M3U"
        var id: Self { self }
    }

    private enum OnlineItem {
        case playlist(PlaylistSearch.Item), chart(PublicCharts.Item)

        var title: String {
            switch self { case .playlist(let item): return item.title; case .chart(let item): return item.title }
        }
        var platform: MusicPlatform {
            switch self { case .playlist(let item): return item.platform; case .chart(let item): return item.platform }
        }
        var pageTitle: String {
            switch self { case .playlist: return "在线歌单"; case .chart: return "榜单详情" }
        }
        var collectionName: String {
            switch self { case .playlist: return "原歌单"; case .chart: return "原榜单" }
        }

        func load() async throws -> PlaylistImportPreview {
            switch self {
            case .playlist(let item): return try await PublicPlaylistImport.load(item)
            case .chart(let item): return try await PublicCharts.load(item)
            }
        }
    }

    @EnvironmentObject private var playlists: LocalPlaylists
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var localMusic: LocalMusic
    @Environment(\.dismiss) private var dismiss
    @State private var input: Input = .link
    @State private var address = ""
    @State private var name = ""
    @State private var idPlatform: PublicPlaylistImport.Platform = .netease
    @State private var target: UUID?
    @State private var previews: [PlaylistImportPreview] = []
    @State private var selectedSheet = 0
    @State private var showFilePicker = false
    @State private var request: Task<Void, Never>?
    @State private var problem: String?
    private let onlineItem: OnlineItem?
    private var preview: PlaylistImportPreview? { previews.indices.contains(selectedSheet) ? previews[selectedSheet] : nil }

    init(onlineItem: PlaylistSearch.Item? = nil) { self.onlineItem = onlineItem.map(OnlineItem.playlist) }
    init(chart: PublicCharts.Item) { self.onlineItem = .chart(chart) }

    var body: some View {
        NavigationStack {
            Form {
                if let onlineItem {
                    Section {
                        Text(onlineItem.title).font(.headline)
                        Text(onlineItem.platform.title).foregroundStyle(.secondary)
                        if problem != nil && preview == nil && request == nil {
                            Button("重试") { loadOnline(onlineItem) }
                        }
                    } footer: { Text("最多预览前 200 首。播放需要支持此平台的洛雪音源。") }
                } else {
                    Picker("导入方式", selection: $input) {
                        ForEach(Input.allCases) { mode in Text(mode.rawValue).tag(mode) }
                    }
                    .pickerStyle(.segmented)
                    inputSection
                }
                if previews.count > 1 {
                    Picker("选择歌单", selection: $selectedSheet) {
                        ForEach(previews.indices, id: \.self) { index in
                            let item = previews[index]
                            Text("\(index + 1). \(item.title)（\(item.tracks.count) 首）").tag(index)
                        }
                    }
                }
                if let preview {
                    Section("预览") {
                        if onlineItem?.title != preview.title { Text(preview.title).font(.headline) }
                        if preview.total > preview.tracks.count {
                            Text(summary(for: preview))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if preview.tracks.isEmpty {
                            Text("没有可预览或导入的曲目。").foregroundStyle(.secondary)
                        }
                        if onlineItem != nil {
                            Button { play(preview.tracks, at: 0) } label: {
                                Label("按顺序播放这 \(preview.tracks.count) 首", systemImage: "play.fill")
                            }
                            .disabled(preview.tracks.isEmpty)
                            ForEach(preview.tracks.indices, id: \.self) { index in
                                Button { play(preview.tracks, at: index) } label: { trackLabel(preview.tracks[index]) }
                            }
                        } else {
                            ForEach(preview.tracks.prefix(5)) { trackLabel($0) }
                        }
                    }
                    if !preview.tracks.isEmpty { destinationSection(preview) }
                }
                if request != nil { ProgressView("正在读取歌单…") }
                if let problem { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            }
            .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item]) { result in
                guard input != .link else { return }
                switch result {
                case .success(let url): loadFile(url)
                case .failure: problem = "无法访问所选文件，请从「文件」中重新选择。"
                }
            }
            .onChange(of: input) { _ in resetPreview() }
            .onChange(of: address) { _ in resetPreview() }
            .onChange(of: idPlatform) { _ in resetPreview() }
            .onChange(of: selectedSheet) { _ in if previews.count > 1 { resetTarget() } }
            .onDisappear { request?.cancel() }
            .task { if let onlineItem, preview == nil, request == nil, problem == nil { loadOnline(onlineItem) } }
            .navigationTitle(onlineItem?.pageTitle ?? "导入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }

    @ViewBuilder private var inputSection: some View {
        if input == .link {
            Section {
                TextField("歌单完整链接或 ID", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                if PublicPlaylistImport.isID(address.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    Picker("ID 所属平台", selection: $idPlatform) {
                        ForEach(PublicPlaylistImport.Platform.allCases) { platform in Text(platform.title).tag(platform) }
                    }
                }
                Button("读取歌单", action: loadLink)
                    .disabled(request != nil || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: { Text("支持网易云、QQ 音乐、酷我和酷狗公开歌单，不支持短链接。最多导入前 200 首，只保存曲目信息，不下载音频。") }
        } else if input == .file {
            Section {
                Button { showFilePicker = true } label: { Label("选择洛雪歌单文件", systemImage: "doc") }
                    .disabled(request != nil)
            } footer: { Text("支持导出的 .lxmc 和 .json（含 gzip），不支持设置或完整备份。文件及解压后内容均不能超过 8 MiB。") }
        } else {
            Section {
                Button { showFilePicker = true } label: { Label("选择 M3U 歌单文件", systemImage: "doc") }
                    .disabled(request != nil || localMusic.busy)
            } footer: { Text("请先把音频导入本地曲库。M3U 只匹配已导入歌曲，按原顺序预览；不会打开列表中的路径或网址。") }
        }
    }

    private func summary(for preview: PlaylistImportPreview) -> String {
        let skipped = preview.total - preview.tracks.count
        switch input {
        case .file: return "可导入 \(preview.tracks.count) 首，跳过 \(skipped) 条重复、无效或不支持的曲目。"
        case .m3u: return "已匹配 \(preview.tracks.count) 首，跳过 \(skipped) 条重复、未匹配或不支持的记录。"
        case .link: return "\(onlineItem?.collectionName ?? "原歌单") \(preview.total) 首，本次可导入 \(preview.tracks.count) 首。"
        }
    }

    private func destinationSection(_ preview: PlaylistImportPreview) -> some View {
        Section("导入到") {
            if !playlists.lists.isEmpty {
                Picker("目标歌单", selection: $target) {
                    Text("新建歌单").tag(nil as UUID?)
                    ForEach(playlists.lists) { playlist in Text(playlist.name).tag(Optional(playlist.id)) }
                }
            }
            if target == nil { TextField("本地歌单名称", text: $name) }
            let count = additionCount(preview)
            if count == 0 { Text("目标歌单已包含这些歌曲。").foregroundStyle(.secondary) }
            Button(target == nil ? "导入 \(count) 首" : "追加 \(count) 首") {
                let saved = target.map { playlists.add(preview.tracks, to: $0) }
                    ?? playlists.create(name, tracks: preview.tracks)
                if saved { dismiss() } else { problem = playlists.problem }
            }
            .disabled(count == 0)
        }
    }

    private func additionCount(_ preview: PlaylistImportPreview) -> Int {
        guard let target else { return preview.tracks.count }
        guard let playlist = playlists.lists.first(where: { $0.id == target }) else { return 0 }
        let existing = Set(playlist.tracks.map(\.id))
        return preview.tracks.lazy.filter { !existing.contains($0.id) }.count
    }

    private func resetPreview() {
        request?.cancel(); request = nil; previews = []; selectedSheet = 0; problem = nil
    }

    private func resetTarget() {
        name = String((preview?.title ?? "").prefix(80)); target = nil; problem = nil
    }

    private func loadLink() {
        let text = address, platform = idPlatform
        read(failure: "无法读取歌单，请检查网络后重试。") {
            [try await PublicPlaylistImport.load(text, idPlatform: platform)]
        }
    }

    private func loadOnline(_ item: OnlineItem) {
        read(failure: "无法读取\(item.pageTitle)，请检查网络后重试。") {
            [try await item.load()]
        }
    }

    private func play(_ tracks: [Track], at index: Int) {
        player.play(tracks, from: index)
        dismiss()
    }

    private func loadFile(_ url: URL) {
        let mode = input, files = localMusic.files
        read(failure: "无法读取所选歌单文件。") {
            let worker = Task.detached(priority: .userInitiated) {
                if mode == .m3u { return [try M3UPlaylistFile.read(from: url, music: files)] }
                return try LXPlaylistFile.read(from: url)
            }
            return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        }
    }

    private func read(failure: String, _ load: @escaping () async throws -> [PlaylistImportPreview]) {
        resetPreview()
        request = Task { @MainActor in
            do {
                let result = try await load()
                guard !Task.isCancelled else { return }
                previews = result; resetTarget()
            } catch {
                guard !Task.isCancelled else { return }
                problem = (error as? PlayerIssue)?.message ?? failure
            }
            request = nil
        }
    }
}

struct PlaylistDetailView: View {
    @EnvironmentObject private var playlists: LocalPlaylists
    @EnvironmentObject private var player: Player
    @State private var renamed = ""
    @State private var showRename = false
    @State private var showDelete = false
    let id: UUID
    let createPlaylist: (Track) -> Void
    let close: () -> Void

    private var playlist: LocalPlaylists.Playlist? { playlists.lists.first { $0.id == id } }

    var body: some View {
        List {
            if let problem = playlists.problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            if let playlist {
                let tracks = playlist.tracks
                if tracks.isEmpty {
                    Text("长按搜索结果里的歌曲，即可将它加入这个歌单。").foregroundStyle(.secondary)
                } else {
                    Button { player.play(tracks, from: 0) } label: { Label("按顺序播放", systemImage: "play.fill") }
                    PlaylistDownloadButton(tracks: tracks)
                    ForEach(tracks) { track in
                        Button {
                            if let position = tracks.firstIndex(where: { $0.id == track.id }) { player.play(tracks, from: position) }
                        } label: { trackLabel(track) }
                        .contextMenu { TrackActions(track: track, createPlaylist: createPlaylist) }
                        .swipeActions(allowsFullSwipe: false) {
                            Button(role: .destructive) { playlists.removeTrack(track.id, from: id) } label: {
                                Label("移除", systemImage: "trash")
                            }
                        }
                    }
                    .onMove { playlists.moveTracks(in: id, from: $0, to: $1) }
                }
            }
        }
        .navigationTitle(playlist?.name ?? "歌单").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let playlist {
                ToolbarItemGroup(placement: .primaryAction) {
                    if playlist.tracks.count > 1 { EditButton() }
                    Menu {
                        Button { renamed = playlist.name; showRename = true } label: { Label("重命名", systemImage: "pencil") }
                        Button(role: .destructive) { showDelete = true } label: { Label("删除歌单", systemImage: "trash") }
                    } label: { Label("歌单选项", systemImage: "ellipsis.circle") }
                }
            }
        }
        .alert("重命名歌单", isPresented: $showRename) {
            TextField("歌单名称", text: $renamed)
            Button("保存") { playlists.rename(id, to: renamed) }
            Button("取消", role: .cancel) { }
        }
        .confirmationDialog("删除歌单？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                playlists.remove(id)
                if playlist == nil { close() }
            }
            Button("取消", role: .cancel) { }
        } message: { Text("这不会删除收藏、播放历史或当前队列中的歌曲。") }
    }
}

private struct PlaylistDownloadButton: View {
    @EnvironmentObject private var downloads: OfflineDownloads
    @State private var confirmation: OfflineDownloads.Batch?
    let tracks: [Track]

    var body: some View {
        Button { confirmation = downloads.preview(tracks) } label: { Label("批量下载", systemImage: "arrow.down.circle") }
            .disabled(!downloads.canEnqueue)
            .confirmationDialog("批量下载歌曲", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                                titleVisibility: .visible, presenting: confirmation) { batch in
                if !batch.tracks.isEmpty {
                    Button("将 \(batch.tracks.count) 首加入下载队列") { downloads.enqueue(batch.tracks) }
                }
                Button(batch.tracks.isEmpty ? "关闭" : "取消", role: .cancel) { confirmation = nil }
            } message: { batch in
                Text(summary(batch))
            }
    }

    private func summary(_ batch: OfflineDownloads.Batch) -> String {
        let skipped = [(batch.saved, "已下载"), (batch.queued, "已在下载队列中"), (batch.unsupported, "不支持下载"),
                       (batch.unavailable, "副本不可用，请先移除"), (batch.duplicates, "重复"), (batch.overCapacity, "超出队列容量")]
            .compactMap { count, reason in count > 0 ? "\(reason) \(count) 首" : nil }
        let firstLine = batch.tracks.isEmpty ? "当前没有可加入下载队列的歌曲。" : "将按歌单顺序添加 \(batch.tracks.count) 首。请仅保存获准下载的音频。"
        return skipped.isEmpty ? firstLine : firstLine + "\n未加入：" + skipped.joined(separator: "、") + "。"
    }
}

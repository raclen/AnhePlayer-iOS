import SwiftUI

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

private struct PlaylistImportView: View {
    @EnvironmentObject private var playlists: LocalPlaylists
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    @State private var idPlatform: PublicPlaylistImport.Platform = .netease
    @State private var target: UUID?
    @State private var preview: PublicPlaylistImport.Preview?
    @State private var request: Task<Void, Never>?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("歌单完整链接或 ID", text: $address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if PublicPlaylistImport.isID(address.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        Picker("ID 所属平台", selection: $idPlatform) {
                            ForEach(PublicPlaylistImport.Platform.allCases) { platform in Text(platform.title).tag(platform) }
                        }
                    }
                    Button("读取歌单", action: load)
                        .disabled(request != nil || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if request != nil { ProgressView("正在读取歌单…") }
                    if preview == nil, let problem { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                } footer: { Text("支持网易云、QQ 音乐、酷我和酷狗公开歌单，不支持短链接。最多导入前 200 首，只保存曲目信息，不下载音频。") }
                if let preview {
                    Section("预览") {
                        if preview.total > preview.tracks.count {
                            Text("原歌单 \(preview.total) 首，本次可导入 \(preview.tracks.count) 首。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(preview.tracks.prefix(5)) { trackLabel($0) }
                    }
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
                        if let problem { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                    }
                }
            }
            .onChange(of: address) { _ in resetPreview() }
            .onChange(of: idPlatform) { _ in resetPreview() }
            .onChange(of: target) { _ in problem = nil }
            .onDisappear { request?.cancel() }
            .navigationTitle("导入公开歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }

    private func additionCount(_ preview: PublicPlaylistImport.Preview) -> Int {
        guard let target else { return preview.tracks.count }
        guard let playlist = playlists.lists.first(where: { $0.id == target }) else { return 0 }
        let existing = Set(playlist.tracks.map(\.id))
        return preview.tracks.lazy.filter { !existing.contains($0.id) }.count
    }

    private func resetPreview() {
        request?.cancel(); request = nil; preview = nil; problem = nil
    }

    private func load() {
        let input = address, platform = idPlatform
        preview = nil; problem = nil
        request = Task { @MainActor in
            do {
                let result = try await PublicPlaylistImport.load(input, idPlatform: platform)
                guard !Task.isCancelled else { return }
                name = String(result.title.prefix(80)); target = nil; preview = result
            } catch {
                guard !Task.isCancelled else { return }
                problem = (error as? PlayerIssue)?.message ?? "无法读取歌单，请检查网络后重试。"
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

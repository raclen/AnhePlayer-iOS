import SwiftUI

struct PlaylistsView: View {
    @EnvironmentObject private var playlists: LocalPlaylists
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
            ToolbarItem(placement: .primaryAction) {
                Button(action: create) { Label("新建歌单", systemImage: "plus") }
            }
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
                }
            }
        }
        .navigationTitle(playlist?.name ?? "歌单").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let playlist {
                ToolbarItem(placement: .primaryAction) {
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

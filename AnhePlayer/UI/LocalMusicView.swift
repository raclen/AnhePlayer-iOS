import SwiftUI
import UniformTypeIdentifiers

struct LocalMusicView: View {
    @EnvironmentObject private var library: LocalMusic
    @EnvironmentObject private var player: Player
    @StateObject private var selection = TrackSelectionState()
    @State private var query = ""
    @State private var grouping: LocalSongGroup.Kind?
    @State private var selectedGroup: LocalSongGroup.ID?
    @State private var showImporter = false
    @State private var choosingFolder = false
    @State private var pickerProblem: String?
    @State private var confirmRemove: LocalSong?
    let createPlaylist: (Track) -> Void

    private var tracks: [Track] { library.songs.map(\.track) }
    private var visibleSongs: [LocalSong] {
        let songs = LocalSong.matching(query, in: library.songs)
        guard let grouping else { return songs }
        guard let selectedGroup, selectedGroup.kind == grouping else { return [] }
        return songs.filter { selectedGroup.contains($0) }
    }

    var body: some View {
        let songs = LocalSong.matching(query, in: library.songs)
        List {
            Section {
                Button { choosingFolder = false; showImporter = true } label: { Label("从「文件」导入音频", systemImage: "waveform") }
                    .disabled(library.busy)
                Button { choosingFolder = true; showImporter = true } label: { Label("导入文件夹", systemImage: "folder.badge.plus") }
                    .disabled(library.busy)
                if library.busy { ProgressView("正在处理本地曲库…") }
                if let problem = pickerProblem ?? library.problem {
                    Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                }
                if library.unavailable > 0 {
                    Text("有 \(library.unavailable) 份应用副本不可读，已略过；未删除原数据。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } footer: { Text("支持 MP3、M4A、FLAC。导入文件夹时可带入同名 LRC、同名图片或 cover/folder 封面。原文件不变。") }

            if let report = library.report {
                Section("导入结果") {
                    Text("导入 \(report.added.count) 首 · 跳过重复 \(report.duplicates) 首 · 失败 \(report.rejected.count) 个")
                    if report.lyricsAdded > 0 { Text("关联歌词 \(report.lyricsAdded) 份").foregroundStyle(.secondary) }
                    if report.artworkAdded > 0 { Text("关联封面 \(report.artworkAdded) 份").foregroundStyle(.secondary) }
                    if report.foldersAssigned > 0 { Text("补记文件夹 \(report.foldersAssigned) 首").foregroundStyle(.secondary) }
                    ForEach(report.rejected.indices, id: \.self) { index in
                        let rejection = report.rejected[index]
                        VStack(alignment: .leading, spacing: 4) {
                            Text(rejection.name).lineLimit(2)
                            Text(rejection.reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("浏览方式") {
                Picker("浏览方式", selection: $grouping) {
                    Text("全部").tag(nil as LocalSongGroup.Kind?)
                    ForEach(LocalSongGroup.Kind.allCases, id: \.self) { kind in
                        Text(kind.rawValue).tag(Optional(kind))
                    }
                }
                .pickerStyle(.segmented)
            }
            if let status = selection.status {
                Text(status).font(.subheadline).foregroundStyle(.secondary)
            }
            if selection.isSelecting {
                TrackSelectionControls(selection: selection, tracks: tracks, visible: visibleSongs.map(\.track))
            }
            if let grouping {
                if let selectedGroup, selectedGroup.kind == grouping {
                    songsSection(songs.filter { selectedGroup.contains($0) }, title: selectedGroup.title)
                } else {
                    groupsSection(LocalSongGroup.collect(songs, by: grouping), kind: grouping)
                }
            } else {
                songsSection(songs, title: "本地歌曲")
            }
        }
        .navigationTitle("本地音乐")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "歌名、歌手或专辑")
        .trackSelection(selection, tracks: tracks)
        .onChange(of: grouping) { _ in selectedGroup = nil }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if selection.isSelecting {
                    Button("完成") { selection.end() }
                } else if !library.songs.isEmpty {
                    Button("多选") {
                        confirmRemove = nil
                        selection.begin()
                    }
                }
                Button {
                    pickerProblem = nil
                    Task { await library.reload(force: true) }
                } label: { Label("刷新曲库", systemImage: "arrow.clockwise") }
                .disabled(library.busy || selection.isEnqueuing)
            }
        }
        .task { await library.reload() }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: choosingFolder ? [.folder] : [.audio], allowsMultipleSelection: !choosingFolder) { result in
            switch result {
            case .success(let urls):
                pickerProblem = nil
                let folder = choosingFolder
                Task { await library.importFiles(urls, folder: folder) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { pickerProblem = "无法打开所选文件。" }
            }
        }
        .confirmationDialog("移除应用副本？", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
                            titleVisibility: .visible, presenting: confirmRemove) { song in
            if !player.containsInQueue(song.track) {
                Button("移除副本", role: .destructive) {
                    guard !player.containsInQueue(song.track) else { return }
                    library.remove(song)
                }
            }
            Button("关闭", role: .cancel) { confirmRemove = nil }
        } message: { song in
            if player.containsInQueue(song.track) { Text("请先从播放队列移除《\(song.title)》再删除副本。") }
            else { Text("不会删除原文件。歌单、收藏和历史里的条目会保留，重新导入同一文件后可再次播放。") }
        }
    }

    private func groupsSection(_ groups: [LocalSongGroup], kind: LocalSongGroup.Kind) -> some View {
        Section("\(kind.rawValue)（\(groups.count) 组）") {
            if groups.isEmpty && !library.busy { emptyMessage(inGroup: false) }
            ForEach(groups) { group in
                Button { selectedGroup = group.id } label: {
                    HStack {
                        Text(group.id.title).foregroundStyle(.primary).lineLimit(2)
                        Spacer()
                        Text("\(group.count) 首").font(.caption).foregroundStyle(.secondary)
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }
            }
        }
    }

    private func songsSection(_ songs: [LocalSong], title: String) -> some View {
        Section("\(title)（\(songs.count) 首）") {
            if let grouping, selectedGroup?.kind == grouping {
                Button { selectedGroup = nil } label: { Label("返回\(grouping.rawValue)列表", systemImage: "chevron.backward") }
            }
            if songs.isEmpty && !library.busy { emptyMessage(inGroup: grouping != nil) }
            if !songs.isEmpty {
                if !selection.isSelecting {
                    Button { player.play(songs.map(\.track), from: 0) } label: { Label("按顺序播放", systemImage: "play.fill") }
                }
                ForEach(songs) { song in
                    let track = song.track
                    if selection.isSelecting {
                        TrackSelectionRow(track: track, album: song.album, selected: selection.ids.contains(track.id)) {
                            selection.toggle(track.id)
                        }
                        .disabled(selection.isEnqueuing)
                    } else {
                        SongListRow(track: track, album: song.album, createPlaylist: createPlaylist,
                                    removeCopy: { confirmRemove = song }, canRemoveCopy: !library.busy) {
                            if let index = songs.firstIndex(where: { $0.id == song.id }) { player.play(songs.map(\.track), from: index) }
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            Button(role: .destructive) { confirmRemove = song } label: { Label("移除副本", systemImage: "trash") }
                                .disabled(library.busy)
                        }
                    }
                }
            }
        }
    }

    private func emptyMessage(inGroup: Bool) -> some View {
        let hasQuery = query.contains { !$0.isWhitespace }
        return Text(hasQuery ? "没有匹配的本地歌曲。" : (inGroup ? "此分类暂无歌曲。" : "还没有本地歌曲。"))
            .foregroundStyle(.secondary)
    }
}

func localSongLabel(_ song: LocalSong) -> some View {
    trackLabel(song.track, album: song.album)
}

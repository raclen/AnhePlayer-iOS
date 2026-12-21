import SwiftUI

struct SongPage: Identifiable, Hashable {
    enum Content {
        case details(Track), browse(SongBrowseTarget), playlist(UUID)
    }

    let id = UUID()
    let content: Content
    init(_ content: Content) { self.content = content }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private struct OpenSongPageKey: EnvironmentKey {
    static let defaultValue: ((SongPage) -> Void)? = nil
}

extension EnvironmentValues {
    var openSongPage: ((SongPage) -> Void)? {
        get { self[OpenSongPageKey.self] }
        set { self[OpenSongPageKey.self] = newValue }
    }
}

extension View {
    func songBrowsing() -> some View {
        modifier(SongBrowserPresenter())
    }
}

private struct SongBrowserPresenter: ViewModifier {
    @State private var page: SongPage?

    func body(content: Content) -> some View {
        content
            .environment(\.openSongPage, { page = $0 })
            .sheet(item: $page) { SongBrowserSheet(page: $0) }
    }
}

private struct SongBrowserSheet: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var localMusic: LocalMusic
    @EnvironmentObject private var playlists: LocalPlaylists
    @Environment(\.dismiss) private var dismiss
    @State private var path: [SongPage] = []
    @State private var showPlayer = false
    @State private var playlistName = ""
    @State private var playlistTrack: Track?
    @State private var showCreatePlaylist = false
    let page: SongPage

    var body: some View {
        NavigationStack(path: $path) {
            content(for: page)
                .navigationDestination(for: SongPage.self) { content(for: $0) }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } } }
        }
        .environment(\.openSongPage, { path.append($0) })
        .tint(AnheTheme.accent)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let track = player.current, !player.isRadio {
                PlayerBar(track: track) { showPlayer = true }
            }
        }
        .fullScreenCover(isPresented: $showPlayer) { NowPlayingView() }
        .alert("新建歌单", isPresented: $showCreatePlaylist) {
            TextField("歌单名称", text: $playlistName)
            Button("创建") { playlists.create(playlistName, with: playlistTrack); playlistTrack = nil }
            Button("取消", role: .cancel) { playlistTrack = nil }
        }
        .task { await localMusic.reload() }
        .downloadQualitySheet()
    }

    private func createPlaylist(_ track: Track) {
        playlistName = ""; playlistTrack = track; showCreatePlaylist = true
    }

    @ViewBuilder private func content(for page: SongPage) -> some View {
        switch page.content {
        case .details(let track): SongDetailsView(track: track, createPlaylist: createPlaylist)
        case .browse(.local(let group)): LocalSongGroupView(group: group, createPlaylist: createPlaylist)
        case .browse(.search(let intent)):
            MusicSearchView(createPlaylist: createPlaylist, openPlaylist: { path.append(SongPage(.playlist($0))) }, initialSearch: intent)
        case .playlist(let id):
            PlaylistDetailView(id: id, createPlaylist: createPlaylist, close: {
                if path.isEmpty { dismiss() } else { path.removeLast() }
            })
        }
    }
}

struct SongBrowseActions: View {
    @EnvironmentObject private var library: LocalMusic
    @Environment(\.openSongPage) private var open
    let track: Track

    var body: some View {
        if let open, !track.isRadio {
            let details = SongDetails(track: track, localSongs: library.songs)
            let artists = details.artists.filter { details.artistTarget($0) != nil }
            if artists.count == 1, let target = details.artistTarget(artists[0]) {
                Button { open(SongPage(.browse(target))) } label: { Label("查看歌手", systemImage: "person") }
            } else if !artists.isEmpty {
                Menu {
                    ForEach(artists, id: \.self) { name in
                        if let target = details.artistTarget(name) {
                            Button(name) { open(SongPage(.browse(target))) }
                        }
                    }
                } label: { Label("查看歌手", systemImage: "person") }
            }
            if let target = details.albumTarget {
                Button { open(SongPage(.browse(target))) } label: { Label("查看专辑", systemImage: "opticaldisc") }
            }
            Button { open(SongPage(.details(track))) } label: { Label("详情", systemImage: "info.circle") }
        }
    }
}

struct SongListRow: View {
    @EnvironmentObject private var player: Player
    let track: Track
    var album: String? = nil
    let createPlaylist: (Track) -> Void
    var removeCopy: (() -> Void)? = nil
    var canRemoveCopy = true
    let play: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: play) {
                HStack(spacing: 6) {
                    trackLabel(track, album: album)
                    if player.current?.id == track.id {
                        Image(systemName: player.wantsPlay ? "speaker.wave.2.fill" : "pause.fill")
                            .font(.caption.weight(.semibold)).foregroundStyle(AnheTheme.accent)
                            .accessibilityLabel(player.wantsPlay ? "正在播放" : "已暂停")
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.borderless)
            Menu { actions } label: {
                Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("\(track.title)的更多操作")
        }
        .contextMenu { actions }
        .frame(minHeight: AppLayout.rowHeight)
        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 8))
    }

    @ViewBuilder private var actions: some View {
        TrackActions(track: track, createPlaylist: createPlaylist)
        if let removeCopy {
            Button(role: .destructive, action: removeCopy) { Label("移除应用副本", systemImage: "trash") }
                .disabled(!canRemoveCopy)
        }
    }
}

private struct SongDetailsView: View {
    @EnvironmentObject private var library: LocalMusic
    @EnvironmentObject private var downloads: OfflineDownloads
    @EnvironmentObject private var listening: ListeningLibrary
    @EnvironmentObject private var player: Player
    @Environment(\.openSongPage) private var open
    @State private var fileDetails: SongFileDetails?
    @State private var fileChecked = false
    let track: Track
    let createPlaylist: (Track) -> Void

    var body: some View {
        let details = SongDetails(track: track, localSongs: library.songs)
        List {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    TrackThumbnail(track: track, edge: 76, radius: 14)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(details.title).font(AnheTypography.title).accessibilityAddTraits(.isHeader)
                        Text(details.artist.isEmpty ? "未知歌手" : details.artist).font(.subheadline).foregroundStyle(.secondary)
                        Text(details.sourceTitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.padding(.vertical, 6)
                HStack {
                    Button { player.play([track], from: 0) } label: {
                        Text("播放").frame(minWidth: 64, alignment: .center)
                    }
                    .buttonStyle(AnheButtonStyle(kind: .primary))
                    Spacer()
                    if track.source != "demo" {
                        Button { listening.toggleFavorite(track) } label: {
                            Image(systemName: listening.isFavorite(track) ? "heart.fill" : "heart")
                                .frame(minWidth: 44, minHeight: 44)
                        }.buttonStyle(AnheIconButtonStyle())
                            .accessibilityLabel(listening.isFavorite(track) ? "取消收藏" : "收藏歌曲")
                    }
                    Menu { TrackActions(track: track, createPlaylist: createPlaylist) } label: {
                        Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("歌曲的更多操作")
                }
            }
            Section("歌曲信息") {
                detailRow("歌名", details.title)
                if details.artists.isEmpty { detailRow("歌手", "未知歌手") }
                ForEach(details.artists, id: \.self) { name in
                    browseRow("歌手", name, target: details.artistTarget(name))
                }
                browseRow("专辑", details.album.isEmpty ? "未知专辑" : details.album, target: details.albumTarget)
                detailRow("来源", details.sourceTitle)
                detailRow("时长", details.seconds > 0 ? clockText(Double(details.seconds)) : "未知")
                if let song = details.localSong {
                    if let genre = song.genre, !genre.isEmpty { detailRow("流派", genre) }
                    if let year = song.year { detailRow("年份", String(year)) }
                    if let number = song.trackNumber { detailRow("轨号", String(number)) }
                    if let number = song.discNumber { detailRow("碟号", String(number)) }
                }
                detailRow("媒体 ID", track.id)
            }
            Section("音频副本") {
                if let fileDetails {
                    detailRow("格式", fileDetails.format)
                    detailRow("文件大小", ByteCountFormatter.string(fromByteCount: fileDetails.byteCount, countStyle: .file))
                    if let rate = fileDetails.sampleRate, rate.isFinite, rate > 0 {
                        detailRow("采样率", "\(rate.formatted(.number.precision(.fractionLength(0...2)))) Hz")
                    }
                    if let channels = fileDetails.channelCount, channels > 0 { detailRow("声道", "\(channels)") }
                } else if !fileChecked {
                    ProgressView("正在读取音频信息…")
                } else {
                    Text(track.isLocal ? "这份本地音频副本不可用。" : "没有可读取的离线副本。")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .anheSettingsListStyle()
        .navigationTitle("歌曲详情").navigationBarTitleDisplayMode(.inline)
        .task(id: downloads.item(for: track)?.available) { await readFileDetails() }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).foregroundStyle(.primary).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
    }

    @ViewBuilder private func browseRow(_ label: String, _ value: String, target: SongBrowseTarget?) -> some View {
        if let target, let open {
            Button { open(SongPage(.browse(target))) } label: {
                HStack {
                    detailRow(label, value)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
        } else {
            detailRow(label, value)
        }
    }

    @MainActor private func readFileDetails() async {
        fileChecked = false; fileDetails = nil
        let track = track, local = library.files, downloads = downloads.files
        let result = await Task.detached(priority: .utility) { try? SongFileDetails.read(for: track, local: local, downloads: downloads) }.value
        guard !Task.isCancelled else { return }
        fileDetails = result; fileChecked = true
    }
}

private struct LocalSongGroupView: View {
    @EnvironmentObject private var library: LocalMusic
    @EnvironmentObject private var player: Player
    @State private var query = ""
    let group: LocalSongGroup.ID
    let createPlaylist: (Track) -> Void

    var body: some View {
        let songs = library.songs.filter { group.contains($0) }
        let visible = LocalSong.matching(query, in: songs)
        List {
            Section {
                HStack(spacing: 14) {
                    if let first = songs.first { TrackThumbnail(track: first.track, edge: 76, radius: 14) }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(group.title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                        Text("本地\(group.kind.rawValue) · \(songs.count) 首").font(.subheadline).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 6)
                if !songs.isEmpty {
                    Button { player.play(songs.map(\.track), from: 0) } label: { Label("播放全部", systemImage: "play.fill") }
                }
                if let problem = library.problem { Text(problem).foregroundStyle(.secondary) }
            }
            Section("歌曲 · \(visible.count) 首") {
                if visible.isEmpty {
                    Text(query.contains { !$0.isWhitespace } ? "没有匹配的歌曲。" : "暂无可用的本地歌曲。")
                        .foregroundStyle(.secondary)
                }
                ForEach(visible) { song in
                    SongListRow(track: song.track, album: song.album, createPlaylist: createPlaylist) {
                        if let index = songs.firstIndex(where: { $0.id == song.id }) { player.play(songs.map(\.track), from: index) }
                    }
                }
            }
        }
        .anheLibraryListStyle()
        .navigationTitle(group.kind.rawValue).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "歌名、歌手或专辑")
    }
}

import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum ListeningCollection: Hashable {
    case favorites, recent

    var title: String { self == .favorites ? "我的收藏" : "最近播放" }
    var symbol: String { self == .favorites ? "heart.fill" : "clock" }
}

struct LibraryView: View {
    private enum Destination: Hashable { case sources, charts, popularPlaylists, radio, localMusic, downloads, collection(ListeningCollection), playlists, playlist(UUID) }
    private enum SearchKind: String, CaseIterable, Identifiable {
        case songs = "歌曲", playlists = "歌单"
        var id: Self { self }
    }

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var sources: SourceLibrary
    @EnvironmentObject private var playlists: LocalPlaylists
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("search-platform") private var platform: MusicPlatform = .netease
    @State private var searchKind: SearchKind = .songs
    @State private var query = ""
    @State private var rows: [Track] = []
    @State private var playlistRows: [PlaylistSearch.Item] = []
    @State private var selectedPlaylist: PlaylistSearch.Item?
    @State private var message: String?
    @State private var searching = false
    @State private var nextOffset: Int?
    @State private var failedOffset: Int?
    @State private var request: Task<Void, Never>?
    @State private var path: [Destination] = []
    @State private var incomingSource: URL?
    @State private var showNowPlaying = false
    @State private var showCreatePlaylist = false
    @State private var playlistName = ""
    @State private var newPlaylistTrack: Track?
    @Namespace private var playerTransition
    @FocusState private var editing: Bool
    private var searchingPlaylists: Bool { searchKind == .playlists && PlaylistSearch.supports(platform) }
    private var searchText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    Picker("在线平台", selection: $platform) {
                        ForEach(MusicPlatform.allCases, id: \.self) { platform in
                            Text(platform.title).tag(platform)
                        }
                    }
                    .pickerStyle(.menu)
                    if PlaylistSearch.supports(platform) {
                        Picker("搜索内容", selection: $searchKind) {
                            ForEach(SearchKind.allCases) { kind in Text(kind.rawValue).tag(kind) }
                        }
                        .pickerStyle(.segmented)
                    }
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(searchingPlaylists ? "歌单关键词" : "歌名、歌手或专辑", text: $query)
                            .focused($editing).submitLabel(.search).onSubmit(search)
                        Button("搜索", action: search).buttonStyle(.borderless)
                            .disabled(searchText.isEmpty || searching)
                    }
                } header: {
                    Text("搜索")
                } footer: {
                    if !searchingPlaylists { Text("输入时查找本地歌曲，点「搜索」查询所选在线平台。") }
                }
                if !searchText.isEmpty {
                    if !searchingPlaylists {
                        LocalSongSearchResults(query: searchText, play: playSearchResults, createPlaylist: { createPlaylist($0) })
                    }
                    onlineResults
                }
                Section("在线发现") {
                    NavigationLink(value: Destination.charts) { Label("排行榜", systemImage: "chart.bar") }
                    NavigationLink(value: Destination.popularPlaylists) { Label("热门歌单", systemImage: "music.note.list") }
                    NavigationLink(value: Destination.radio) { Label("在线电台", systemImage: "radio") }
                }
                Section("我的音乐") {
                    NavigationLink(value: Destination.localMusic) { Label("本地音乐", systemImage: "folder") }
                    NavigationLink(value: Destination.downloads) { OfflineDownloadsLinkLabel() }
                    NavigationLink(value: Destination.collection(.favorites)) {
                        Label(ListeningCollection.favorites.title, systemImage: ListeningCollection.favorites.symbol)
                    }
                    NavigationLink(value: Destination.collection(.recent)) {
                        Label(ListeningCollection.recent.title, systemImage: ListeningCollection.recent.symbol)
                    }
                    NavigationLink(value: Destination.playlists) { Label("我的歌单", systemImage: "music.note.list") }
                    if let problem = playlists.problem {
                        Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    }
                }
                Section("音源") {
                    NavigationLink(value: Destination.sources) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("洛雪音源", systemImage: "waveform.path.ecg")
                            Text(sources.activity?.rawValue ?? sources.name ?? "未启用 · 在线播放前请先导入")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Button { editing = false; player.play(Track.samples, from: 0) } label: {
                        Label("连播《晨光》和《暮色》", systemImage: "headphones")
                    }
                } header: { Text("离线试听") } footer: { Text("两段各 12 秒，无需网络或音源。开始播放后即可锁屏试听切歌。") }
            }
            .navigationTitle("AnhePlayer")
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .sources: SourcesView(incomingSource: $incomingSource)
                case .charts: ChartsView().safeAreaInset(edge: .bottom, spacing: 0) { playerInset }
                case .popularPlaylists: PopularPlaylistsView().safeAreaInset(edge: .bottom, spacing: 0) { playerInset }
                case .radio: RadioView().safeAreaInset(edge: .bottom, spacing: 0) { playerInset }
                case .localMusic:
                    LocalMusicView(createPlaylist: { createPlaylist($0) }).safeAreaInset(edge: .bottom, spacing: 0) { playerInset }
                case .downloads:
                    OfflineDownloadsView(createPlaylist: { createPlaylist($0) }).safeAreaInset(edge: .bottom, spacing: 0) { playerInset }
                case .collection(let collection):
                    ListeningCollectionView(collection: collection, createPlaylist: { createPlaylist($0) })
                        .safeAreaInset(edge: .bottom, spacing: 0) { playerInset }
                case .playlists:
                    PlaylistsView(open: { path.append(.playlist($0)) }, create: { createPlaylist(nil) })
                        .safeAreaInset(edge: .bottom, spacing: 0) { playerInset }
                case .playlist(let id):
                    PlaylistDetailView(id: id, createPlaylist: { createPlaylist($0) }, close: { _ = path.popLast() })
                        .safeAreaInset(edge: .bottom, spacing: 0) { playerInset }
                }
            }
            .onChange(of: query) { _ in resetSearch() }
            .onChange(of: platform) { _ in search() }
            .onChange(of: searchKind) { _ in search() }
            .safeAreaInset(edge: .bottom, spacing: 0) { playerInset }
        }
        .sheet(isPresented: $showNowPlaying) {
            nowPlaying
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $selectedPlaylist) { item in PlaylistImportView(onlineItem: item) }
        .alert("新建歌单", isPresented: $showCreatePlaylist) {
            TextField("歌单名称", text: $playlistName)
            Button("创建") { playlists.create(playlistName, with: newPlaylistTrack); newPlaylistTrack = nil }
            Button("取消", role: .cancel) { newPlaylistTrack = nil }
        } message: {
            if let track = newPlaylistTrack { Text("创建后将加入《\(track.title)》。") }
        }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            editing = false
            showNowPlaying = false
            if SourceScript.accepts(url) {
                incomingSource = url
            } else {
                incomingSource = nil
                sources.reportFailure("请选择 .js 格式的洛雪音源。")
            }
            if path.last != .sources { path = [.sources] }
        }
    }

    @ViewBuilder private var onlineResults: some View {
        if searching || !rows.isEmpty || !playlistRows.isEmpty || message != nil || nextOffset != nil {
            Section(searchingPlaylists ? "在线歌单" : "在线歌曲") {
                if searchingPlaylists {
                    ForEach(playlistRows) { item in
                        Button { editing = false; selectedPlaylist = item } label: { OnlinePlaylistRow(item: item) }
                    }
                } else if !rows.isEmpty {
                    Button { playSearchResults(rows, from: 0) } label: { Label("播放这 \(rows.count) 首在线歌曲", systemImage: "play.fill") }
                    ForEach(rows) { track in
                        Button { if let i = rows.firstIndex(of: track) { playSearchResults(rows, from: i) } } label: { trackLabel(track) }
                            .contextMenu { TrackActions(track: track, createPlaylist: { createPlaylist($0) }) }
                    }
                }
                if searching { ProgressView(rows.isEmpty && playlistRows.isEmpty ? "正在搜索线上目录…" : "正在加载更多…") }
                if let message { Text(message).foregroundStyle(.secondary) }
                if let failedOffset {
                    Button { loadPage(at: failedOffset) } label: { Label("重试在线搜索", systemImage: "arrow.clockwise") }
                } else if let nextOffset {
                    Button { loadPage(at: nextOffset) } label: { Label(searchingPlaylists ? "加载更多歌单" : "加载更多歌曲", systemImage: "arrow.down.circle") }
                        .disabled(searching)
                }
            }
        }
    }

    private func playSearchResults(_ tracks: [Track], from index: Int) {
        editing = false
        player.play(tracks, from: index)
    }

    private func createPlaylist(_ track: Track?) {
        editing = false; playlistName = ""; newPlaylistTrack = track; showCreatePlaylist = true
    }

    @ViewBuilder private var playerInset: some View {
        if let track = player.current { miniPlayer(track).padding(.horizontal, 14).padding(.vertical, 6) }
    }

    @ViewBuilder private func miniPlayer(_ track: Track) -> some View {
        let bar = PlayerBar(track: track) { editing = false; showNowPlaying = true }
        if #available(iOS 18.0, *), !reduceMotion {
            bar.matchedTransitionSource(id: "mini-player", in: playerTransition)
        } else {
            bar
        }
    }

    @ViewBuilder private var nowPlaying: some View {
        if #available(iOS 18.0, *), !reduceMotion {
            NowPlayingView().navigationTransition(.zoom(sourceID: "mini-player", in: playerTransition))
        } else {
            NowPlayingView()
        }
    }

    private func search() {
        editing = false
        resetSearch()
        loadPage(at: 0)
    }

    private func resetSearch() {
        request?.cancel(); request = nil; rows = []; playlistRows = []; searching = false
        message = nil; nextOffset = nil; failedOffset = nil
    }

    private func loadPage(at offset: Int) {
        let text = searchText
        guard !text.isEmpty, !searching else { return }
        let selectedPlatform = platform, playlistsOnly = searchingPlaylists
        let isCurrent: () -> Bool = {
            !Task.isCancelled && selectedPlatform == platform && playlistsOnly == searchingPlaylists &&
            text == searchText
        }
        editing = false; searching = true; message = nil; failedOffset = nil
        request = Task { @MainActor in
            do {
                if playlistsOnly {
                    let result = try await PlaylistSearch.search(text, platform: selectedPlatform, offset: offset)
                    guard isCurrent() else { return }
                    var seen = Set(playlistRows.map(\.id))
                    playlistRows.append(contentsOf: result.items.filter { seen.insert($0.id).inserted })
                    nextOffset = result.nextOffset
                    if playlistRows.isEmpty && nextOffset == nil { message = "没有找到匹配的歌单。" }
                } else {
                    let result = try await selectedPlatform.search(text, offset: offset)
                    guard isCurrent() else { return }
                    var seen = Set(rows.map(\.id))
                    rows.append(contentsOf: result.tracks.filter { seen.insert($0.id).inserted })
                    nextOffset = result.nextOffset
                    if rows.isEmpty && nextOffset == nil { message = "没有找到匹配的歌曲。" }
                }
            } catch {
                guard isCurrent() else { return }
                message = (error as? PlayerIssue)?.message ?? "网络请求失败，请检查连接后重试。"
                failedOffset = offset
            }
            searching = false; request = nil
        }
    }

}

private struct LocalSongSearchResults: View {
    @EnvironmentObject private var library: LocalMusic
    let query: String
    let play: ([Track], Int) -> Void
    let createPlaylist: (Track) -> Void

    var body: some View {
        let songs = LocalSong.matching(query, in: library.songs)
        Section("本地歌曲（\(songs.count) 首）") {
            if !songs.isEmpty {
                Button { play(songs.map(\.track), 0) } label: { Label("播放这 \(songs.count) 首本地歌曲", systemImage: "play.fill") }
                ForEach(songs) { song in
                    Button {
                        if let index = songs.firstIndex(where: { $0.id == song.id }) { play(songs.map(\.track), index) }
                    } label: { localSongLabel(song) }
                    .contextMenu { TrackActions(track: song.track, createPlaylist: createPlaylist) }
                }
            } else if library.loaded {
                Text("没有匹配的本地歌曲。").foregroundStyle(.secondary)
            } else if let problem = library.problem, !library.busy {
                Text(problem).foregroundStyle(.secondary)
                Button { Task { await library.reload() } } label: { Label("重试读取曲库", systemImage: "arrow.clockwise") }
            } else {
                ProgressView("正在读取本地曲库…")
            }
        }
    }
}

struct OnlinePlaylistRow: View {
    let item: PlaylistSearch.Item

    var body: some View {
        let description = [item.creator, item.songCount.map { "\($0) 首" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(spacing: 12) {
            Image(systemName: "music.note.list").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).foregroundStyle(.primary).lineLimit(2)
                if !description.isEmpty { Text(description).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }.contentShape(Rectangle())
    }
}

func trackLabel(_ track: Track) -> some View {
    HStack {
        VStack(alignment: .leading, spacing: 3) {
            Text(track.title).foregroundStyle(.primary).lineLimit(2)
            Text(track.artist.isEmpty ? "未知歌手" : track.artist).font(.caption).foregroundStyle(.secondary)
        }
        Spacer(); Text(track.isRadio ? "直播" : clockText(Double(track.seconds))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }.contentShape(Rectangle())
}

struct TrackActions: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var listening: ListeningLibrary
    @EnvironmentObject private var playlists: LocalPlaylists
    @EnvironmentObject private var downloads: OfflineDownloads
    let track: Track
    let createPlaylist: (Track) -> Void

    var body: some View {
        let canEnqueue = player.canEnqueue(track)
        Button { player.enqueue(track, next: true) } label: { Label("接下来播放", systemImage: "text.insert") }
            .disabled(!canEnqueue)
        Button { player.enqueue(track, next: false) } label: { Label("加入播放队列", systemImage: "text.badge.plus") }
            .disabled(!canEnqueue)
        if OfflineDownloadFiles.canDownload(track) {
            if let item = downloads.item(for: track) {
                Button {} label: { Label(item.available ? "已下载" : "副本不可用，请到「已下载」处理", systemImage: item.available ? "checkmark.circle" : "exclamationmark.circle") }
                    .disabled(true)
            } else if let job = downloads.job, job.track.id == track.id {
                Button { downloads.cancel(job.id) } label: { Label(job.cancelling ? "正在取消…" : "取消下载", systemImage: "xmark.circle") }
                    .disabled(job.cancelling)
            } else {
                let title = downloads.job != nil ? "请等当前歌曲下载结束" : (downloads.failure?.track.id == track.id ? "重新下载" : "下载歌曲")
                Button { downloads.start(track) } label: { Label(title, systemImage: "arrow.down.circle") }
                    .disabled(!downloads.canStart)
            }
        }
        if track.source != "demo" {
            let favorite = listening.isFavorite(track)
            Button { listening.toggleFavorite(track) } label: {
                Label(favorite ? "取消收藏" : "收藏歌曲", systemImage: favorite ? "heart.slash" : "heart")
            }
            Menu {
                Button { createPlaylist(track) } label: { Label("新建歌单", systemImage: "plus") }
                ForEach(playlists.lists) { playlist in
                    Button(playlist.name) { playlists.add(track, to: playlist.id) }
                        .disabled(playlist.tracks.contains { $0.id == track.id })
                }
            } label: { Label("加入歌单", systemImage: "music.note.list") }
        }
    }
}

private struct ListeningCollectionView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var listening: ListeningLibrary
    @EnvironmentObject private var playlists: LocalPlaylists
    @State private var confirmClear = false
    let collection: ListeningCollection
    let createPlaylist: (Track) -> Void

    private var tracks: [Track] { collection == .favorites ? listening.favorites : listening.recent.map(\.track) }

    var body: some View {
        let items = tracks
        List {
            if let problem = listening.problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            if let problem = playlists.problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            if items.isEmpty {
                Label(collection == .favorites ? "还没有收藏的歌曲" : "还没有播放记录", systemImage: collection.symbol)
                    .foregroundStyle(.secondary)
            } else {
                Button { player.play(items, from: 0) } label: { Label("按顺序播放", systemImage: "play.fill") }
                ForEach(items) { track in
                    Button {
                        if let position = items.firstIndex(where: { $0.id == track.id }) { player.play(items, from: position) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            trackLabel(track)
                            if collection == .recent, let entry = listening.recent.first(where: { $0.id == track.id }) {
                                Text(entry.playedAt, format: .dateTime.month().day().hour().minute())
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .contextMenu { TrackActions(track: track, createPlaylist: createPlaylist) }
                    .swipeActions(allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            if collection == .favorites { listening.toggleFavorite(track) }
                            else { listening.removeRecent(track) }
                        } label: { Label(collection == .favorites ? "取消收藏" : "移除记录", systemImage: "trash") }
                    }
                }
            }
        }
        .navigationTitle(collection.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if collection == .recent, !items.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button { confirmClear = true } label: { Label("清空最近播放", systemImage: "trash") }
                }
            }
        }
        .confirmationDialog("清空最近播放？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { listening.clearRecent() }
            Button("取消", role: .cancel) { }
        } message: { Text("这不会移除收藏或改变当前播放队列。") }
    }
}

struct QueueView: View {
    @EnvironmentObject private var player: Player
    var body: some View {
        List {
            if player.queue.isEmpty { Text("播放队列为空").foregroundStyle(.secondary) }
            if player.offlineOnly {
                Label("此队列只使用离线音频，不会转为在线取流。", systemImage: "wifi.slash")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(player.visibleQueue) { entry in
                let isCurrent = player.currentEntry?.id == entry.id
                Button { player.selectQueueEntry(entry.id) } label: {
                    HStack {
                        Image(systemName: isCurrent ? "speaker.wave.2.fill" : "music.note").frame(width: 24)
                        trackLabel(entry.track)
                    }
                }
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .swipeActions(allowsFullSwipe: false) {
                    if !player.isRadio {
                        Button(role: .destructive) { player.removeFromQueue(entry.id) } label: {
                            Label("移除", systemImage: "trash")
                        }
                    }
                }
            }
            .onMove(perform: player.moveQueueEntries)
            if player.mode == .shuffle, !player.queue.isEmpty {
                Text("当前显示随机播放顺序，编辑不会改变原来的顺序。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(player.isRadio ? "电台队列" : "播放队列").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !player.isRadio {
                    PlaybackModeMenu()
                    if player.queue.count > 1 { EditButton() }
                }
            }
        }
    }
}

private struct SourcesView: View {
    @EnvironmentObject var sources: SourceLibrary
    @Binding var incomingSource: URL?
    @State private var choosing = false
    @State private var showLinkPrompt = false
    @State private var linkAddress = ""
    @State private var confirmRemove = false
    @State private var pendingRemoval: SourceLibrary.SourceSummary?
    var body: some View {
        Form {
            Section("当前音源") {
                Text(sources.name ?? "未启用")
                if let activity = sources.activity { ProgressView(activity.rawValue) }
                if let feedback = sources.feedback {
                    switch feedback {
                    case .imported: Label("音源已导入并启用", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .switched: Label("已切换音源", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failure(let message): Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    }
                }
            }
            if let incomingSource {
                Section {
                    Label(incomingSource.lastPathComponent, systemImage: "doc.text")
                    Button("导入并验证") { importFile(incomingSource) }
                    Button("忽略") { self.incomingSource = nil }
                } header: { Text("收到音源文件") } footer: { Text("只有确认后才会执行脚本。请确认文件来自你信任的来源。") }
                    .disabled(sources.busy)
            }
            if !sources.savedSources.isEmpty {
                Section {
                    ForEach(sources.savedSources) { source in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(source.name)
                                if !source.version.isEmpty { Text(source.version).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if sources.activeID == source.id {
                                Label("使用中", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                            } else {
                                Button("切换") { Task { await sources.select(source.id) } }.buttonStyle(.borderless)
                            }
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingRemoval = source; confirmRemove = true
                            } label: { Label("移除", systemImage: "trash") }
                        }
                    }
                } header: { Text("已导入音源") } footer: { Text("一次只启用一个音源。向左滑动可移除；移除当前音源后，可手动切换到其他音源。") }
                    .disabled(sources.busy)
            }
            Section {
                Button {
                    choosing = true
                } label: {
                    Label("从「文件」导入 .js", systemImage: "folder")
                }
                Button {
                    showLinkPrompt = true
                } label: {
                    Label("从链接导入", systemImage: "link")
                }
            } footer: { Text("最多保存 8 个音源，每个脚本需为不超过 2 MB 的 UTF-8 文本。只导入信任的脚本；验证成功后才会启用。播放需当前音源支持所选平台。") }
                .disabled(sources.busy || sources.unreadableStore)
            Section {
                Picker("默认播放音质", selection: Binding(get: { sources.preferredQuality }, set: { sources.setPreferredQuality($0) })) {
                    ForEach(PlaybackQuality.allCases) { quality in Text(quality.title).tag(quality) }
                }
            } footer: { Text("取流时优先使用所选音质，再匹配曲目和音源都支持的音质。不会重播当前歌曲；已预载的歌曲仍使用原音质。") }
            if sources.unreadableStore {
                Section {
                    Button("清除损坏的音源数据", role: .destructive) { pendingRemoval = nil; confirmRemove = true }
                }
            }
            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
               let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                Text("AnhePlayer \(version) (\(build))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("洛雪音源")
        .sheet(isPresented: $choosing) {
            SourceFilePicker { url in
                choosing = false
                if let url { importFile(url) }
            }
        }
        .alert("从链接导入", isPresented: $showLinkPrompt) {
            TextField("https://", text: $linkAddress)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("下载并验证", action: importLink)
            Button("取消", role: .cancel) { linkAddress = "" }
        } message: {
            Text("粘贴可信音源脚本的 HTTPS 直链（如 GitHub Raw）。确认后会下载并执行脚本。")
        }
        .confirmationDialog(pendingRemoval == nil ? "清除损坏的音源数据？" : "移除这个音源？", isPresented: $confirmRemove, titleVisibility: .visible) {
            if let pendingRemoval {
                Button("移除", role: .destructive) { sources.remove(pendingRemoval.id) }
            } else {
                Button("清除", role: .destructive) { sources.resetUnreadableStore() }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text(pendingRemoval?.name ?? "清除后需要重新导入音源。")
        }
    }

    private func importFile(_ url: URL) {
        incomingSource = nil
        Task { await sources.importFile(url) }
    }

    private func importLink() {
        let address = linkAddress
        Task {
            await sources.importLink(address)
            if case .imported? = sources.feedback { linkAddress = "" }
        }
    }
}

private struct SourceFilePicker: UIViewControllerRepresentable {
    let onSelection: (URL?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // 由系统复制所选文档到 App；不依赖原文件的访问权限持续到异步验证阶段。
        // 文件提供方可把 .js 标记为文本或其他类型，由导入逻辑统一检查扩展名。
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) { }

    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onSelection: (URL?) -> Void
        init(onSelection: @escaping (URL?) -> Void) { self.onSelection = onSelection }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onSelection(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onSelection(nil) }
    }
}

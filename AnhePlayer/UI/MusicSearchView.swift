import SwiftUI

struct MusicSearchView: View {
    private enum Kind: String, CaseIterable { case songs = "歌曲", playlists = "歌单" }

    private struct Criteria: Equatable {
        let query: String
        let platform: MusicPlatform
        let kind: Kind
    }

    private struct Request: Equatable {
        let criteria: Criteria
        let offset: Int
        let id = UUID()
    }

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: LocalMusic
    @EnvironmentObject private var playlists: LocalPlaylists
    @AppStorage("search-platform") private var platform: MusicPlatform = .netease
    @AppStorage("music-search-history") private var historyData = Data()
    @State private var kind = Kind.songs
    @State private var draft = ""
    @State private var request: Request?
    @State private var completed: Request?
    @State private var tracks: [Track] = []
    @State private var playlistRows: [PlaylistSearch.Item] = []
    @State private var nextOffset: Int?
    @State private var problem: String?
    @State private var preview: PlaylistSearch.Item?
    @FocusState private var editing: Bool
    let createPlaylist: (Track) -> Void
    let openPlaylist: (UUID) -> Void

    private var query: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var criteria: Criteria { Criteria(query: query, platform: platform, kind: kind) }
    private var isSupported: Bool { kind == .songs || PlaylistSearch.supports(platform) }
    private var history: [String] { (try? JSONDecoder().decode([String].self, from: historyData)) ?? [] }

    var body: some View {
        let activeRequest = request
        VStack(spacing: 0) {
            controls
            Divider()
            List {
                if query.isEmpty {
                    historySection
                } else {
                    if kind == .songs { localSongs }
                    else { localPlaylists }
                    onlineResults
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("搜索音乐")
        .navigationBarTitleDisplayMode(.inline)
        .task { if query.isEmpty { editing = true } }
        .task(id: activeRequest) {
            if let activeRequest { await load(activeRequest) }
        }
        .onChange(of: query) { text in
            if request?.criteria.query != text { reset() }
        }
        .onChange(of: platform) { _ in changeScope() }
        .onChange(of: kind) { _ in changeScope() }
        .sheet(item: $preview) { PlaylistImportView(onlineItem: $0) }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(kind == .songs ? "歌名、歌手或专辑" : "歌单名称", text: $draft)
                    .focused($editing).submitLabel(.search).onSubmit { submit() }
                if !draft.isEmpty {
                    Button {
                        draft = ""; reset(); editing = true
                    } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("清空搜索词")
                }
                Button("搜索") { submit() }
                    .buttonStyle(.borderedProminent)
                    .disabled(query.isEmpty)
            }
            Picker("搜索内容", selection: $kind) {
                ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MusicPlatform.allCases, id: \.self) { option in
                        Button { platform = option } label: {
                            Text(option.title).lineLimit(1).fixedSize()
                                .font(.subheadline.weight(platform == option ? .semibold : .regular))
                                .foregroundStyle(platform == option ? Color.accentColor : Color.primary)
                                .padding(.horizontal, 12).frame(minHeight: 40)
                                .background(platform == option ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(platform == option ? .isSelected : [])
                    }
                }
            }.accessibilityLabel("在线平台")
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.background)
    }

    @ViewBuilder private var historySection: some View {
        if history.isEmpty {
            Label("输入关键词开始搜索", systemImage: "magnifyingglass").foregroundStyle(.secondary)
        } else {
            Section {
                ForEach(history, id: \.self) { value in
                    Button { draft = value; submit() } label: { Label(value, systemImage: "clock") }
                }
            } header: {
                HStack {
                    Text("最近搜索")
                    Spacer()
                    Button("清除") { historyData = Data() }.buttonStyle(.borderless)
                        .accessibilityLabel("清除最近搜索")
                }
            }
        }
    }

    @ViewBuilder private var localSongs: some View {
        let matches = LocalSong.matching(query, in: library.songs)
        let results = matches.map(\.track)
        if !matches.isEmpty {
            Section("本地歌曲（\(matches.count) 首）") {
                Button { play(results, from: 0) } label: { Label("播放本地结果", systemImage: "play.fill") }
                ForEach(matches) { song in
                    songRow(song.track, in: results) { localSongLabel(song) }
                }
            }
        } else if let problem = library.problem, !library.loaded, !library.busy {
            Section("本地曲库") {
                Text(problem).foregroundStyle(.secondary)
                Button("重试读取曲库") { Task { await library.reload() } }
            }
        } else if !library.loaded {
            Section("本地曲库") { ProgressView("正在读取本地曲库…") }
        }
    }

    @ViewBuilder private var localPlaylists: some View {
        let matches = playlists.lists.filter { $0.name.localizedStandardContains(query) }
        if !matches.isEmpty {
            Section("我的歌单") {
                ForEach(matches) { list in
                    Button {
                        editing = false; openPlaylist(list.id)
                    } label: {
                        HStack {
                            Label(list.name, systemImage: "music.note.list").foregroundStyle(.primary)
                            Spacer()
                            Text("\(list.tracks.count) 首").font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var onlineResults: some View {
        Section("\(platform.title) · \(kind.rawValue)") {
            if !isSupported {
                Text("\(platform.title)不支持在线歌单搜索，可切换平台。").foregroundStyle(.secondary)
            } else if let request, request.criteria == criteria {
                if kind == .songs, !tracks.isEmpty {
                    Button { play(tracks, from: 0) } label: { Label("播放在线结果", systemImage: "play.fill") }
                    ForEach(tracks) { track in songRow(track, in: tracks) { trackLabel(track) } }
                } else if kind == .playlists {
                    ForEach(playlistRows) { item in
                        Button { editing = false; preview = item } label: { OnlinePlaylistRow(item: item) }
                    }
                }
                if completed != request {
                    ProgressView(request.offset == 0 ? "正在搜索…" : "正在加载更多…")
                } else if let problem {
                    Text(problem).foregroundStyle(.secondary)
                    Button { loadPage(request.offset) } label: { Label("重试", systemImage: "arrow.clockwise") }
                } else if let nextOffset {
                    Button { loadPage(nextOffset) } label: { Label("加载更多", systemImage: "arrow.down.circle") }
                } else if tracks.isEmpty && playlistRows.isEmpty {
                    Text("没有找到匹配的在线\(kind.rawValue)。").foregroundStyle(.secondary)
                }
            } else {
                Text("点「搜索」查询在线目录。").foregroundStyle(.secondary)
            }
        }
    }

    private func songRow<Title: View>(_ track: Track, in results: [Track], @ViewBuilder title: () -> Title) -> some View {
        let current = player.current?.id == track.id
        return HStack(spacing: 8) {
            Button {
                editing = false
                if current { player.toggle() }
                else if let index = results.firstIndex(where: { $0.id == track.id }) { play(results, from: index) }
            } label: {
                HStack {
                    if current { Image(systemName: player.wantsPlay ? "speaker.wave.2.fill" : "pause.fill").foregroundStyle(Color.accentColor) }
                    title()
                }.contentShape(Rectangle())
            }.buttonStyle(.borderless)
            Menu {
                TrackActions(track: track) { editing = false; createPlaylist($0) }
            } label: {
                Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
            }.accessibilityLabel("\(track.title)的更多操作")
        }
        .contextMenu { TrackActions(track: track) { editing = false; createPlaylist($0) } }
    }

    private func play(_ results: [Track], from index: Int) {
        editing = false; player.play(results, from: index)
    }

    private func submit(recordHistory: Bool = true) {
        editing = false
        reset()
        guard !query.isEmpty else { return }
        if recordHistory {
            let value = String(query.prefix(160))
            let updated = [value] + history.filter { $0.localizedCaseInsensitiveCompare(value) != .orderedSame }
            historyData = (try? JSONEncoder().encode(Array(updated.prefix(12)))) ?? Data()
        }
        // 不支持在线歌单的平台也记录本次提交，切换到支持的平台后会直接查同一个词。
        loadPage(0)
    }

    private func changeScope() {
        if let request, request.criteria.query == query, request.criteria != criteria { submit(recordHistory: false) }
    }

    private func reset() {
        request = nil; completed = nil; tracks = []; playlistRows = []; nextOffset = nil; problem = nil
    }

    private func loadPage(_ offset: Int) {
        request = Request(criteria: criteria, offset: offset); problem = nil
    }

    private func isCurrent(_ target: Request) -> Bool {
        !Task.isCancelled && request == target && criteria == target.criteria
    }

    @MainActor private func load(_ target: Request) async {
        guard completed != target, isCurrent(target), isSupported else { return }
        let (query, platform, offset) = (target.criteria.query, target.criteria.platform, target.offset)
        do {
            if target.criteria.kind == .songs {
                let page = try await platform.search(query, offset: offset)
                guard isCurrent(target) else { return }
                var seen = Set(tracks.map(\.id))
                tracks.append(contentsOf: page.tracks.filter { seen.insert($0.id).inserted })
                nextOffset = page.nextOffset
            } else {
                let page = try await PlaylistSearch.search(query, platform: platform, offset: offset)
                guard isCurrent(target) else { return }
                var seen = Set(playlistRows.map(\.id))
                playlistRows.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
                nextOffset = page.nextOffset
            }
        } catch {
            guard isCurrent(target) else { return }
            problem = (error as? PlayerIssue)?.message ?? "网络请求失败，请检查连接后重试。"
        }
        completed = target
    }
}

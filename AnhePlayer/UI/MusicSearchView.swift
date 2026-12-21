import SwiftUI

struct MusicSearchView: View {
    private enum Kind: String, CaseIterable { case songs = "歌曲", playlists = "歌单", artists = "歌手" }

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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("search-platform") private var preferredPlatform: MusicPlatform = .netease
    @AppStorage("music-search-history") private var historyData = Data()
    @State private var kind = Kind.songs
    @State private var draft = ""
    @State private var request: Request?
    @State private var completed: Request?
    @State private var tracks: [Track] = []
    @State private var playlistRows: [PlaylistSearch.Item] = []
    @State private var artistRows: [ArtistSearch.Item] = []
    @State private var nextOffset: Int?
    @State private var problem: String?
    @State private var preview: PlaylistSearch.Item?
    @State private var artistPreview: ArtistSearch.Item?
    @State private var scopedPlatform: MusicPlatform?
    @State private var appliedInitialSearch = false
    @FocusState private var editing: Bool
    let createPlaylist: (Track) -> Void
    let openPlaylist: (UUID) -> Void
    var initialSearch: SongSearchIntent? = nil

    private var platform: MusicPlatform { scopedPlatform ?? preferredPlatform }
    private var query: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var criteria: Criteria { Criteria(query: query, platform: platform, kind: kind) }
    private var isSupported: Bool { kind != .playlists || PlaylistSearch.supports(platform) }
    private var searchPrompt: String {
        switch kind { case .songs: return "歌名、歌手或专辑"; case .playlists: return "歌单名称"; case .artists: return "歌手名称" }
    }
    private var history: [String] { (try? JSONDecoder().decode([String].self, from: historyData)) ?? [] }

    var body: some View {
        let activeRequest = request
        List {
            controls
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(AnheTheme.paper)
            if query.isEmpty {
                historySection
            } else {
                if kind == .songs { localSongs }
                else if kind == .playlists { localPlaylists }
                onlineResults
            }
        }
        .anheLibraryListStyle()
        .scrollDismissesKeyboard(.interactively)
        .background(AnheTheme.paper.ignoresSafeArea())
        .anheAutoPagination(enabled: onlineCanAutoPage, scope: activeRequest?.id, load: loadMore)
        .navigationTitle("搜索音乐")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let initialSearch, !appliedInitialSearch {
                appliedInitialSearch = true
                scopedPlatform = initialSearch.platform
                draft = initialSearch.query
                submit(recordHistory: false)
            } else if initialSearch == nil && query.isEmpty { editing = true }
        }
        .task(id: activeRequest) {
            if let activeRequest { await load(activeRequest) }
        }
        .onChange(of: query) { text in
            if request?.criteria.query != text { reset() }
        }
        .onChange(of: platform) { _ in changeScope() }
        .onChange(of: kind) { _ in changeScope() }
        .sheet(item: $preview) { PlaylistImportView(onlineItem: $0).anheSheetStyle() }
        .sheet(item: $artistPreview) { OnlineArtistView(artist: $0).anheSheetStyle() }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: AppLayout.subPadding) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    searchField
                    submitButton
                }
            } else {
                HStack(spacing: 8) { searchField; submitButton }
            }
            AnheSegmentedPicker(options: Kind.allCases, selection: $kind, title: { $0.rawValue })
                .accessibilityLabel("搜索内容")
            PublicPlatformBar(platforms: MusicPlatform.allCases, selection: Binding(get: { platform }, set: { option in
                if initialSearch != nil { scopedPlatform = option } else { preferredPlatform = option }
            }))
        }
        .padding(.horizontal, AnheTheme.contentInset).padding(.vertical, AppLayout.subPadding)
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(searchPrompt, text: $draft)
                .focused($editing).submitLabel(.search).onSubmit { submit() }
                .frame(minHeight: 44)
            if !draft.isEmpty {
                Button {
                    draft = ""; reset(); editing = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AnheIconButtonStyle()).accessibilityLabel("清空搜索词")
            }
        }
        .padding(.leading, 14).padding(.trailing, draft.isEmpty ? 12 : 1)
        .frame(minHeight: 48)
        .anheCardSurface(radius: AnheShape.medium)
    }

    private var submitButton: some View {
        Button { submit() } label: {
            Text("搜索").fixedSize()
        }
        .buttonStyle(AnheButtonStyle(kind: .primary))
        .disabled(query.isEmpty)
    }

    @ViewBuilder private var historySection: some View {
        let entries = history
        if !entries.isEmpty {
            Section {
                ForEach(entries, id: \.self) { value in
                    Button { draft = value; submit() } label: {
                        Label(value, systemImage: "clock").foregroundStyle(.primary)
                            .frame(minHeight: 44)
                    }
                    .listRowBackground(AnheTheme.paper)
                }
            } header: {
                HStack {
                    Text("最近搜索").font(AnheTypography.section).foregroundStyle(AnheTheme.text)
                    Spacer()
                    Button("清除") { historyData = Data() }.buttonStyle(AnheButtonStyle(kind: .plain))
                        .frame(minHeight: AppLayout.controlHeight)
                        .accessibilityLabel("清除最近搜索")
                }
            }
        }
    }

    @ViewBuilder private var localSongs: some View {
        let matches = LocalSong.matching(query, in: library.songs)
        let results = matches.map(\.track)
        if !matches.isEmpty {
            Section("本地 · 歌曲（\(matches.count) 首）") {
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
            Section("本地 · 我的歌单") {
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
                    ForEach(tracks) { track in songRow(track, in: tracks) { trackLabel(track, catalogArtwork: true) } }
                } else if kind == .playlists {
                    ForEach(playlistRows) { item in
                        Button { editing = false; preview = item } label: { OnlinePlaylistRow(item: item) }
                    }
                } else if kind == .artists {
                    ForEach(artistRows) { item in
                        Button { editing = false; artistPreview = item } label: { OnlineArtistRow(item: item) }
                    }
                }
                if completed != request {
                    ProgressView(request.offset == 0 ? "正在搜索…" : "正在加载更多…")
                } else if let problem {
                    Text(problem).foregroundStyle(.secondary)
                    Button { loadPage(request.offset) } label: { Label("重试", systemImage: "arrow.clockwise") }
                } else if let nextOffset {
                    Button { loadPage(nextOffset) } label: { Label("加载更多", systemImage: "arrow.down.circle") }
                        .anhePaginationMarker()
                } else if tracks.isEmpty && playlistRows.isEmpty && artistRows.isEmpty {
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
                    title()
                    if current {
                        Image(systemName: player.wantsPlay ? "speaker.wave.2.fill" : "pause.fill")
                            .font(.caption.weight(.semibold)).foregroundStyle(AnheTheme.accent)
                            .accessibilityLabel(player.wantsPlay ? "正在播放" : "已暂停")
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.borderless)
            Menu {
                TrackActions(track: track) { editing = false; createPlaylist($0) }
            } label: {
                Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
            }.buttonStyle(AnheIconButtonStyle()).accessibilityLabel("\(track.title)的更多操作")
        }
        .contextMenu { TrackActions(track: track) { editing = false; createPlaylist($0) } }
        .listRowBackground(AnheTheme.paper)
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
        request = nil; completed = nil; tracks = []; playlistRows = []; artistRows = []; nextOffset = nil; problem = nil
    }

    private func loadPage(_ offset: Int) {
        request = Request(criteria: criteria, offset: offset); problem = nil
    }

    private var onlineCanAutoPage: Bool {
        request != nil && request?.criteria == criteria && request == completed && problem == nil && nextOffset != nil
            && (!tracks.isEmpty || !playlistRows.isEmpty || !artistRows.isEmpty)
    }

    private func loadMore() {
        guard onlineCanAutoPage, let nextOffset else { return }
        loadPage(nextOffset)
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
            } else if target.criteria.kind == .playlists {
                let page = try await PlaylistSearch.search(query, platform: platform, offset: offset)
                guard isCurrent(target) else { return }
                var seen = Set(playlistRows.map(\.id))
                playlistRows.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
                nextOffset = page.nextOffset
            } else {
                let page = try await ArtistSearch.search(query, platform: platform, offset: offset)
                guard isCurrent(target) else { return }
                var seen = Set(artistRows.map(\.id))
                artistRows.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
                nextOffset = page.nextOffset
            }
            let count: Int
            switch target.criteria.kind { case .songs: count = tracks.count; case .playlists: count = playlistRows.count; case .artists: count = artistRows.count }
            AppDiagnostics.shared.record(.search, .pageLoaded, count: count)
        } catch {
            guard isCurrent(target) else { return }
            AppDiagnostics.shared.record(.search, .pageFailed)
            problem = (error as? PlayerIssue)?.message ?? "网络请求失败，请检查连接后重试。"
        }
        completed = target
    }
}

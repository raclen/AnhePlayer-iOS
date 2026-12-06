import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum ListeningCollection: Hashable {
    case favorites, recent

    var title: String { self == .favorites ? "我的收藏" : "最近播放" }
    var symbol: String { self == .favorites ? "heart.fill" : "clock" }
}

struct LibraryView: View {
    private enum Destination: Hashable {
        case home, search, sources, playbackSettings, presentation, backup, diagnostics, about, charts, popularPlaylists, radio, radioList(RadioBrowseRoute), localMusic, downloads, collection(ListeningCollection), playlists, playlist(UUID)

        var label: (title: String, icon: String) {
            switch self {
            case .home: return ("首页", "house")
            case .search: return ("搜索音乐", "magnifyingglass")
            case .sources: return ("洛雪音源", "waveform.path.ecg")
            case .playbackSettings: return ("播放设置", "slider.horizontal.3")
            case .presentation: return ("歌词与封面", "text.quote")
            case .backup: return ("备份与同步", "externaldrive.badge.icloud")
            case .diagnostics: return ("日志与错误排查", "waveform.path.ecg.rectangle")
            case .about: return ("关于", "info.circle")
            case .charts: return ("排行榜", "chart.bar")
            case .popularPlaylists: return ("热门歌单", "music.note.list")
            case .radio: return ("在线电台", "radio")
            case .radioList(let route): return (route.title, "radio")
            case .localMusic: return ("本地音乐", "folder")
            case .downloads: return ("已下载", "arrow.down.circle")
            case .collection(let collection): return (collection.title, collection.symbol)
            case .playlists, .playlist(_): return ("我的歌单", "music.note.list")
            }
        }

        var diagnosticArea: AppDiagnostics.Area {
            switch self {
            case .home: return .home
            case .search: return .search
            case .sources: return .source
            case .backup: return .backup
            case .playbackSettings, .presentation, .diagnostics, .about: return .settings
            case .charts, .popularPlaylists: return .discovery
            case .radio, .radioList: return .radio
            case .downloads: return .downloads
            case .localMusic, .collection, .playlists, .playlist: return .library
            }
        }

        var isRadioPage: Bool {
            switch self {
            case .radio, .radioList: return true
            default: return false
            }
        }
    }

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var sources: SourceLibrary
    @EnvironmentObject private var playlists: LocalPlaylists
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var path: [Destination] = []
    @State private var drawerOpen = false
    @AccessibilityFocusState private var drawerHeadingFocused: Bool
    @State private var incomingSource: URL?
    @State private var showNowPlaying = false
    @State private var showCreatePlaylist = false
    @State private var playlistName = ""
    @State private var newPlaylistTrack: Track?
    @Namespace private var playerTransition

    var body: some View {
        ZStack(alignment: .leading) {
            NavigationStack(path: $path) {
                home
                    .navigationTitle("AnhePlayer")
                    .navigationBarTitleDisplayMode(.large)
                    .toolbar { drawerToolbar(for: nil) }
                    .navigationDestination(for: Destination.self) { destination in
                        page(for: destination)
                            .onAppear { AppDiagnostics.shared.record(destination.diagnosticArea, .page) }
                            .toolbar { drawerToolbar(for: destination) }
                            .safeAreaInset(edge: .bottom, spacing: 0) { playerInset(showingRadio: destination.isRadioPage) }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { playerInset(showingRadio: false) }
            }
            .tint(AnheTheme.accent)
            .allowsHitTesting(!drawerOpen)
            .accessibilityHidden(drawerOpen)

            drawerOverlay
        }
        .sheet(isPresented: $showNowPlaying) {
            nowPlaying
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .alert("新建歌单", isPresented: $showCreatePlaylist) {
            TextField("歌单名称", text: $playlistName)
            Button("创建") { playlists.create(playlistName, with: newPlaylistTrack); newPlaylistTrack = nil }
            Button("取消", role: .cancel) { newPlaylistTrack = nil }
        } message: {
            if let track = newPlaylistTrack { Text("创建后将加入《\(track.title)》。") }
        }
        .onChange(of: path) { destinations in
            // App 内离开电台才停播；进入列表、锁屏或切到后台不走这里的退出分支。
            if destinations.last?.isRadioPage != true { player.leaveRadio() }
        }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            setDrawerOpen(false)
            showNowPlaying = false
            if SourceScript.accepts(url) {
                incomingSource = url
            } else {
                incomingSource = nil
                sources.reportFailure("请选择 .js 格式的洛雪音源。")
            }
            if path.last != .sources { path = [.sources] }
        }
        .songBrowsing()
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                homeSearch
                discovery
                HomeRecentShortcut()
                VStack(alignment: .leading, spacing: 10) {
                    AnheSectionTitle(title: "我的音乐")
                    VStack(spacing: 0) {
                        shortcut(.localMusic)
                        Divider().padding(.leading, 52)
                        NavigationLink(value: Destination.downloads) {
                            homeRow { OfflineDownloadsLinkLabel() }
                        }
                        Divider().padding(.leading, 52)
                        shortcut(.collection(.favorites))
                        Divider().padding(.leading, 52)
                        shortcut(.playlists)
                    }
                    .padding(.horizontal, 12)
                    .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: 20))
                    if let problem = playlists.problem {
                        Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    AnheSectionTitle(title: "设置")
                    VStack(spacing: 0) {
                        shortcut(.sources, detail: sources.activity?.rawValue ?? sources.name ?? "未启用 · 在线播放前请先导入")
                        Divider().padding(.leading, 52)
                        shortcut(.playbackSettings)
                        Divider().padding(.leading, 52)
                        shortcut(.presentation)
                        Divider().padding(.leading, 52)
                        shortcut(.backup)
                        Divider().padding(.leading, 52)
                        shortcut(.diagnostics)
                        Divider().padding(.leading, 52)
                        shortcut(.about)
                    }
                    .padding(.horizontal, 12)
                    .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: 20))
                }
            }
            .padding(.horizontal, AnheTheme.contentInset)
            .padding(.top, 8).padding(.bottom, 20)
        }
        .background(AnheTheme.paper.ignoresSafeArea())
        .buttonStyle(.plain)
    }

    private var homeSearch: some View {
        NavigationLink(value: Destination.search) {
            HStack(spacing: 11) {
                Image(systemName: "magnifyingglass").foregroundStyle(AnheTheme.accent).accessibilityHidden(true)
                Text("搜索歌曲、歌手或歌单").foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 15).padding(.vertical, 10)
            .frame(minHeight: 48)
            .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: 15))
        }
        .accessibilityLabel("搜索音乐")
    }

    private var discovery: some View {
        let count = dynamicTypeSize >= .xxLarge ? 1 : 2
        return VStack(alignment: .leading, spacing: 12) {
            AnheSectionTitle(title: "发现音乐")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: count), spacing: 12) {
                featureLink(.charts, "DiscoveryCharts", detail: "各平台热门曲目")
                featureLink(.popularPlaylists, "DiscoveryPlaylists", detail: "按风格浏览歌单")
                featureLink(.radio, "DiscoveryRadio", detail: "收听在线直播")
                Button { player.play(Track.samples, from: 0) } label: {
                    HomeFeatureCard(title: "离线试听", detail: "两段随附音乐", symbol: "headphones", artwork: "DiscoveryOffline")
                }
                .accessibilityHint("连播晨光和暮色，无需网络或音源")
            }
        }
    }

    private func featureLink(_ destination: Destination, _ artwork: String, detail: String) -> some View {
        NavigationLink(value: destination) {
            HomeFeatureCard(title: destination.label.title, detail: detail, symbol: destination.label.icon, artwork: artwork)
        }
    }

    private func shortcut(_ destination: Destination, detail: String? = nil) -> some View {
        NavigationLink(value: destination) {
            homeRow {
                LibraryEntryLabel(title: destination.label.title, symbol: destination.label.icon, detail: detail)
            }
        }
    }

    private func homeRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            content()
            Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                .foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .padding(.horizontal, 4).padding(.vertical, 6)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
    }

    private struct HomeRecentShortcut: View {
        @EnvironmentObject private var listening: ListeningLibrary

        var body: some View {
            let destination = Destination.collection(.recent)
            VStack(alignment: .leading, spacing: 10) {
                NavigationLink(value: destination) {
                    AnheSectionTitle(title: destination.label.title, linked: true)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                if listening.recent.isEmpty {
                    Text("听过的歌曲会出现在这里。")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: 16))
                } else {
                    ForEach(listening.recent.prefix(3)) { item in
                        NavigationLink(value: destination) { trackLabel(item.track) }
                            .accessibilityHint("查看播放记录，不改变当前播放")
                        Divider()
                    }
                }
            }
        }
    }

    @ViewBuilder private func page(for destination: Destination) -> some View {
        switch destination {
        case .home: home
        case .search: MusicSearchView(createPlaylist: { createPlaylist($0) }, openPlaylist: { path.append(.playlist($0)) })
        case .sources: SourcesView(incomingSource: $incomingSource)
        case .playbackSettings: PlaybackSettingsView()
        case .presentation: SongPresentationSettings()
        case .backup: WebDAVSettingsView()
        case .diagnostics: DiagnosticsView()
        case .about: AboutView()
        case .charts: ChartsView()
        case .popularPlaylists: PopularPlaylistsView()
        case .radio:
            RadioView(open: { route in
                if path.last == .radio { path.append(.radioList(route)) }
            }, exit: {
                guard path.last == .radio else { return }
                player.leaveRadio()
                _ = path.popLast()
            })
        case .radioList(let route): RadioListView(route: route)
        case .localMusic: LocalMusicView(createPlaylist: { createPlaylist($0) })
        case .downloads: OfflineDownloadsView(createPlaylist: { createPlaylist($0) })
        case .collection(let collection): ListeningCollectionView(collection: collection, createPlaylist: { createPlaylist($0) })
        case .playlists: PlaylistsView(open: { path.append(.playlist($0)) }, create: { createPlaylist(nil) })
        case .playlist(let id): PlaylistDetailView(id: id, createPlaylist: { createPlaylist($0) }, close: { _ = path.popLast() })
        }
    }

    @ToolbarContentBuilder private func drawerToolbar(for destination: Destination?) -> some ToolbarContent {
        if path.last == destination, destination?.isRadioPage != true {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    setDrawerOpen(true)
                } label: { Label("打开侧边菜单", systemImage: "sidebar.left").labelStyle(.iconOnly) }
                    .tint(AnheTheme.accent)
            }
        }
    }

    private var drawerOverlay: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                if drawerOpen {
                    Color.black.opacity(0.42).ignoresSafeArea()
                        .onTapGesture { setDrawerOpen(false) }
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    drawerPanel
                        .frame(width: min(dynamicTypeSize.isAccessibilitySize ? 380 : 340,
                                          geometry.size.width * (dynamicTypeSize.isAccessibilitySize ? 0.92 : 0.84)))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background {
                            AnheTheme.paper.ignoresSafeArea(edges: [.vertical, .leading])
                        }
                        .shadow(color: .black.opacity(0.18), radius: 16, x: 6)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading))
                        .zIndex(1)
                }
            }
        }
        .allowsHitTesting(drawerOpen)
        .zIndex(1)
    }

    private var drawerPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "waveform")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AnheTheme.accent)
                        .frame(width: 34, height: 34)
                        .background(AnheTheme.accentSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)
                }
                Text("AnhePlayer").font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($drawerHeadingFocused)
                Spacer(minLength: 4)
                Button { setDrawerOpen(false) } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("关闭侧边菜单")
                .keyboardShortcut(.cancelAction)
            }
            .padding(.leading, 20).padding(.trailing, 8)
            .padding(.vertical, 6)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    drawerGroup("导航", [.home, .search])
                    drawerGroup("在线发现", [.charts, .popularPlaylists, .radio])
                    drawerGroup("我的音乐", [.localMusic, .downloads, .collection(.favorites), .collection(.recent), .playlists])
                    drawerGroup("设置", [.sources, .playbackSettings, .presentation, .backup, .diagnostics, .about])
                }.padding(12)
            }
        }
        .accessibilityAction(.escape) { setDrawerOpen(false) }
        .onAppear { drawerHeadingFocused = true }
    }

    private func drawerGroup(_ title: String, _ destinations: [Destination]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.leading, 12).accessibilityAddTraits(.isHeader)
            ForEach(destinations, id: \.self) { destination in
                let selected = activeDrawerDestination == destination
                Button { selectFromDrawer(destination) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: destination.label.icon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(selected ? AnheTheme.accent : Color.primary)
                            .frame(width: 32, height: 32)
                            .background(selected ? Color.clear : AnheTheme.panel, in: RoundedRectangle(cornerRadius: 9))
                            .accessibilityHidden(true)
                        Text(destination.label.title)
                        Spacer(minLength: 4)
                        if selected {
                            Image(systemName: "checkmark").font(.footnote.weight(.semibold)).accessibilityHidden(true)
                        }
                    }
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(selected ? AnheTheme.accent : Color.primary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .frame(minHeight: 44)
                    .background(selected ? AnheTheme.accentSurface : Color.clear,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var activeDrawerDestination: Destination {
        if case .playlist(_)? = path.last { return .playlists }
        return path.last ?? .home
    }

    private func setDrawerOpen(_ open: Bool) {
        guard drawerOpen != open else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { drawerOpen = open }
    }

    private func selectFromDrawer(_ destination: Destination) {
        setDrawerOpen(false)
        let nextPath: [Destination] = destination == .home ? [] : [destination]
        // 顶层功能以首页为共同返回点，不累积横向切换产生的历史栈。
        if path != nextPath { path = nextPath }
    }

    private func createPlaylist(_ track: Track?) {
        playlistName = ""; newPlaylistTrack = track; showCreatePlaylist = true
    }

    @ViewBuilder private func playerInset(showingRadio: Bool) -> some View {
        if showingRadio {
            if let station = player.currentRadioStation {
                RadioMiniBar(station: station) { showNowPlaying = true }.padding(.horizontal, 12).padding(.vertical, 6)
            }
        } else if let track = player.current {
            miniPlayer(track).padding(.horizontal, 12).padding(.vertical, 6)
        }
    }

    @ViewBuilder private func miniPlayer(_ track: Track) -> some View {
        let bar = PlayerBar(track: track) { showNowPlaying = true }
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

}

private struct PlaybackSettingsView: View {
    @EnvironmentObject private var player: Player
    @AppStorage(Player.radioReconnectKey) private var radioReconnect = true
    @State private var showMixingError = false

    var body: some View {
        List {
            Section {
                Toggle("允许与其他应用同时播放", isOn: Binding(
                    get: { player.allowsAudioMixing },
                    set: { enabled in
                        do { try player.setAudioMixing(enabled) }
                        catch { showMixingError = true }
                    }
                ))
            } footer: {
                Text("开启后，歌曲和电台可以与其他应用同时出声。锁屏仍可收听，但 AnhePlayer 的播放卡片可能不显示，耳机按键由系统分配。")
            }
            Section {
                Toggle("电台掉线与卡顿自动重连", isOn: $radioReconnect)
            } header: {
                Text("在线电台")
            } footer: {
                Text("只尝试恢复正在收听的频道，不会自动改播其他频道。")
            }
        }
        .anheLibraryListStyle()
        .navigationTitle("播放设置")
        .navigationBarTitleDisplayMode(.inline)
        .tint(AnheTheme.accent)
        .alert("未能更改播放设置", isPresented: $showMixingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("系统暂时无法切换音频模式，已保留原设置。请稍后重试。")
        }
    }
}

private struct HomeFeatureCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var contrast
    let title, detail, symbol, artwork: String

    var body: some View {
        Group {
            if dynamicTypeSize >= .xxLarge {
                content.frame(minHeight: 150)
            } else {
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .overlay { content }
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            GeometryReader { geometry in
                Image(artwork).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0.24), location: 0),
                                       .init(color: .black.opacity(contrast == .increased ? 0.60 : 0.20), location: 0.42),
                                       .init(color: .black.opacity(0.86), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 32, height: 32)
                .background(.black.opacity(0.47), in: Circle())
                .accessibilityHidden(true)
            Spacer(minLength: 4)
            Text(title).font(.title3.weight(.bold)).lineLimit(dynamicTypeSize >= .xxLarge ? nil : 2)
            Text(detail).font(.footnote).foregroundStyle(.white.opacity(0.88))
                .lineLimit(dynamicTypeSize >= .xxLarge ? nil : 1)
        }
        .foregroundStyle(.white)
        .padding(13).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

struct OnlinePlaylistRow: View {
    let item: PlaylistSearch.Item

    var body: some View {
        let description = [item.creator, item.songCount.map { "\($0) 首" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(spacing: 12) {
            Image(systemName: "music.note.list")
                .font(.body.weight(.semibold))
                .foregroundStyle(AnheTheme.accent)
                .frame(width: 46, height: 46)
                .background(AnheTheme.accentSurface, in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                if !description.isEmpty { Text(description).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }.contentShape(Rectangle())
    }
}

func trackLabel(_ track: Track, album: String? = nil, catalogArtwork: Bool = false) -> some View {
    let artist = track.artist.isEmpty ? "未知歌手" : track.artist
    let albumName = album ?? track.sourceData?.meta.albumName ?? ""
    return HStack(spacing: 11) {
        TrackThumbnail(track: track, catalogArtwork: catalogArtwork)
        VStack(alignment: .leading, spacing: 3) {
            Text(track.title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
            Text(albumName.isEmpty ? artist : "\(artist) · \(albumName)")
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        }
        Spacer(minLength: 2)
        if track.isRadio || track.seconds > 0 {
            Text(track.isRadio ? "直播" : clockText(Double(track.seconds)))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
    .frame(minHeight: 54)
    .contentShape(Rectangle())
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
        Divider()
        SongBrowseActions(track: track)
    }
}

private struct ListeningCollectionView: View {
    private enum Removal {
        case all, selected(Set<String>)

        var title: String {
            switch self {
            case .all: return "清空最近播放？"
            case .selected: return "移除所选播放记录？"
            }
        }
    }

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var listening: ListeningLibrary
    @EnvironmentObject private var playlists: LocalPlaylists
    @StateObject private var selection = TrackSelectionState()
    @State private var query = ""
    @State private var removal: Removal?
    let collection: ListeningCollection
    let createPlaylist: (Track) -> Void

    private var tracks: [Track] { collection == .favorites ? listening.favorites : listening.recent.map(\.track) }

    var body: some View {
        let items = tracks
        let visible = PlaylistTrackBrowsing(query: query, order: .original).visibleTracks(in: items)
        List {
            if let problem = listening.problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            if let problem = playlists.problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            if let status = selection.status { Text(status).font(.subheadline).foregroundStyle(.secondary) }
            if selection.isSelecting {
                TrackSelectionControls(selection: selection, tracks: items, visible: visible,
                                       removalTitle: collection == .recent ? "移除播放记录" : nil,
                                       remove: collection == .recent ? { removal = .selected($0) } : nil)
            }
            if items.isEmpty {
                Label(collection == .favorites ? "还没有收藏的歌曲" : "还没有播放记录", systemImage: collection.symbol)
                    .foregroundStyle(.secondary)
            } else {
                if !selection.isSelecting && query.allSatisfy(\.isWhitespace) {
                    Button { player.play(items, from: 0) } label: { Label("按顺序播放", systemImage: "play.fill") }
                }
                if visible.isEmpty {
                    LibraryEntryLabel(title: "没有匹配的歌曲", symbol: "magnifyingglass")
                }
                ForEach(visible) { track in
                    VStack(alignment: .leading, spacing: 4) {
                        if selection.isSelecting {
                            TrackSelectionRow(track: track, selected: selection.ids.contains(track.id)) { selection.toggle(track.id) }
                                .disabled(selection.isEnqueuing)
                        } else {
                            SongListRow(track: track, createPlaylist: createPlaylist) {
                                if let position = items.firstIndex(where: { $0.id == track.id }) { player.play(items, from: position) }
                            }
                        }
                        if collection == .recent, let entry = listening.recent.first(where: { $0.id == track.id }) {
                            Text(entry.playedAt, format: .dateTime.month().day().hour().minute())
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        if !selection.isSelecting {
                            Button(role: .destructive) {
                                if collection == .favorites { listening.toggleFavorite(track) }
                                else { listening.removeRecent(track) }
                            } label: { Label(collection == .favorites ? "取消收藏" : "移除记录", systemImage: "trash") }
                        }
                    }
                }
            }
        }
        .anheLibraryListStyle()
        .navigationTitle(collection.title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索歌名或歌手")
        .trackSelection(selection, tracks: items)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if selection.isSelecting {
                    Button("完成") { selection.end() }
                } else if !items.isEmpty {
                    Button("多选") { selection.begin() }
                    if collection == .recent {
                        Button { removal = .all } label: { Label("清空最近播放", systemImage: "trash") }
                    }
                }
            }
        }
        .confirmationDialog(removal?.title ?? "确认移除", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { target in
            switch target {
            case .all:
                Button("清空", role: .destructive) { listening.clearRecent() }
            case .selected(let ids):
                Button("移除记录", role: .destructive) { removeSelection(ids) }
            }
            Button("取消", role: .cancel) { }
        } message: { _ in Text("只移除播放记录，不会删除音频或改变收藏、歌单和当前播放队列。") }
    }

    private func removeSelection(_ ids: Set<String>) {
        guard collection == .recent else { return }
        let count = listening.recent.filter { ids.contains($0.id) }.count
        guard count > 0, listening.removeRecent(ids) else { return }
        selection.status = "已移除 \(count) 首歌曲的播放记录。"
        selection.end()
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
                Picker("下载音质", selection: Binding(get: { sources.downloadQuality }, set: { sources.setDownloadQuality($0) })) {
                    ForEach(PlaybackQuality.allCases) { quality in Text(quality.title).tag(quality) }
                }
            } header: { Text("音质") }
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

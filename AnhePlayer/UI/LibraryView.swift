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
        case settings, search, sources, playbackSettings, audioEffects, presentation, extensions, radioSettings, backup, diagnostics, about
        case charts, popularPlaylists, netease, qq, radio, radioList(RadioBrowseRoute), localMusic, downloads, collection(ListeningCollection), playlists, playlist(UUID)

        var label: (title: String, icon: String) {
            switch self {
            case .settings: return ("设置", "gearshape")
            case .search: return ("搜索音乐", "magnifyingglass")
            case .sources: return ("洛雪音源", "waveform.path.ecg")
            case .playbackSettings: return ("播放设置", "slider.horizontal.3")
            case .audioEffects: return ("音效", "slider.vertical.3")
            case .presentation: return ("歌词与封面", "text.quote")
            case .extensions: return ("扩展功能", "switch.2")
            case .radioSettings: return ("电台设置", "radio")
            case .backup: return ("备份与同步", "externaldrive.badge.icloud")
            case .diagnostics: return ("日志与错误排查", "waveform.path.ecg.rectangle")
            case .about: return ("关于", "info.circle")
            case .charts: return ("排行榜", "chart.bar")
            case .popularPlaylists: return ("热门歌单", "music.note.list")
            case .netease: return ("网易云推荐", "waveform")
            case .qq: return ("QQ 音乐", "music.note")
            case .radio: return ("电台", "radio")
            case .radioList(let route): return (route.title, "radio")
            case .localMusic: return ("本地音乐", "folder")
            case .downloads: return ("下载管理", "arrow.down.circle")
            case .collection(let collection): return (collection.title, collection.symbol)
            case .playlists, .playlist(_): return ("歌单", "music.note.list")
            }
        }

        var diagnosticArea: AppDiagnostics.Area {
            switch self {
            case .search: return .search
            case .sources: return .source
            case .backup: return .backup
            case .settings, .playbackSettings, .audioEffects, .presentation, .extensions, .radioSettings, .diagnostics, .about: return .settings
            case .charts, .popularPlaylists, .netease, .qq: return .discovery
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

        var isRootModule: Bool {
            switch self {
            case .settings, .about, .charts, .popularPlaylists, .netease, .qq, .radio, .localMusic, .downloads, .collection(.recent), .playlists: return true
            default: return false
            }
        }
    }

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var sources: SourceLibrary
    @EnvironmentObject private var playlists: LocalPlaylists
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [Destination] = []
    @State private var rootDestination: Destination
    @StateObject private var drawer = PushDrawerState()
    @SceneStorage("drawer-online-expanded") private var onlineExpanded = true
    @SceneStorage("drawer-local-expanded") private var localExpanded = true
    @AccessibilityFocusState private var drawerHeadingFocused: Bool
    @State private var incomingSource: URL?
    @State private var showNowPlaying = false
    @State private var showCreatePlaylist = false
    @State private var playlistName = ""
    @State private var newPlaylistTrack: Track?
    @Namespace private var playerTransition

    init() {
        let selected = AppStartPage(rawValue: UserDefaults.standard.string(forKey: AppStartPage.preferenceKey) ?? "") ?? .localMusic
        let page: AppStartPage = selected.isVisible(in: .standard) ? selected : .localMusic
        let destination: Destination
        switch page {
        case .localMusic: destination = .localMusic
        case .playlists: destination = .playlists
        case .charts: destination = .charts
        case .popularPlaylists: destination = .popularPlaylists
        case .netease: destination = .netease
        case .qq: destination = .qq
        case .radio: destination = .radio
        }
        _rootDestination = State(initialValue: destination)
    }

    private var activeDestination: Destination { path.last ?? rootDestination }

    var body: some View {
        GeometryReader { geometry in
            // 宽度对齐安卓；极窄窗口仍保留关闭操作的命中区。
            let width = min(AppLayout.drawerWidth(for: geometry.size.width), max(0, geometry.size.width - AppLayout.controlHeight))
            let distance = width * drawer.progress
            ZStack(alignment: .leading) {
                if drawer.visible { pushedDrawer(width: width, distance: distance) }
                NavigationStack(path: $path) {
                    page(for: rootDestination)
                        .toolbar { drawerToolbar(for: nil) }
                        .navigationDestination(for: Destination.self) { destination in
                            page(for: destination)
                                .navigationBarBackButtonHidden(destination.isRootModule)
                                .onAppear { AppDiagnostics.shared.record(destination.diagnosticArea, .page) }
                                .toolbar { drawerToolbar(for: destination) }
                                .safeAreaInset(edge: .bottom, spacing: 0) { playerInset(showingRadio: destination.isRadioPage) }
                        }
                        .safeAreaInset(edge: .bottom, spacing: 0) { playerInset(showingRadio: rootDestination.isRadioPage) }
                }
                .anheNavigationStyle()
                .tint(AnheTheme.accent)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .allowsHitTesting(!drawer.visible)
                .accessibilityHidden(drawer.visible)
                .overlay {
                    if drawer.visible {
                        Color.black.opacity((colorScheme == .dark ? 0.30 : 0.08) * Double(drawer.progress))
                            .ignoresSafeArea(edges: .vertical)
                            .contentShape(Rectangle())
                            .onTapGesture { setDrawerOpen(false) }
                            .accessibilityLabel("关闭侧边菜单")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { setDrawerOpen(false) }
                    }
                }
                // 整个主页面（含标题栏和迷你播放器）平移，和抽屉共用同一展开距离。
                .offset(x: distance)

            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            .mask { Rectangle().ignoresSafeArea(edges: .vertical) }
            .background(AnheTheme.paper.ignoresSafeArea())
            // 监听容器而非透明边缘拦截层，让边缘纵向滚动仍交给原列表。
            .simultaneousGesture(drawerDrag(width: width))
            .transaction { transaction in if reduceMotion { transaction.animation = nil } }
        }
        .fullScreenCover(isPresented: $showNowPlaying) {
            nowPlaying
        }
        .sheet(item: Binding(
            get: { showNowPlaying ? nil : sources.pendingUpdateQueue.first },
            set: { next in
                if next == nil, let first = sources.pendingUpdateQueue.first {
                    sources.dismissUpdatePrompt(first.id)
                }
            }
        )) { alert in
            SourceUpdateAlertSheet(
                alert: alert,
                remainingCount: max(0, sources.pendingUpdateQueue.count - 1)
            ) {
                sources.dismissUpdatePrompt(alert.sourceID)
            }
            .environmentObject(sources)
        }
        .alert("新建歌单", isPresented: $showCreatePlaylist) {
            TextField("歌单名称", text: $playlistName)
            Button("创建") { playlists.create(playlistName, with: newPlaylistTrack); newPlaylistTrack = nil }
            Button("取消", role: .cancel) { newPlaylistTrack = nil }
        } message: {
            if let track = newPlaylistTrack { Text("创建后将加入《\(track.title)》。") }
        }
        .onChange(of: activeDestination) { destination in
            if drawer.visible { setDrawerOpen(false) }
            // App 内离开电台才停播；进入列表、锁屏或切到后台不走这里的退出分支。
            if !destination.isRadioPage { player.leaveRadio() }
            switch activeDrawerDestination {
            case .charts, .popularPlaylists, .netease, .qq, .radio: onlineExpanded = true
            case .localMusic, .downloads, .collection(.recent): localExpanded = true
            default: break
            }
        }
        .onChange(of: availableStartPages) { choices in
            if !choices.contains(startupPage) { startupPage = .localMusic }
        }
        .onChange(of: showNowPlaying) { showing in if showing { setDrawerOpen(false) } }
        .onChange(of: scenePhase) { phase in if phase != .active { drawer.stop() } }
        .onDisappear { drawer.stop() }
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
            if activeDestination != .sources { path = [.sources] }
        }
        .songBrowsing()
        .downloadQualitySheet()
    }

    @AppStorage(AppStartPage.preferenceKey) private var startupPage: AppStartPage = .localMusic
    @AppStorage(AppStartPage.neteaseVisibilityKey) private var showNetease = true
    @AppStorage(AppStartPage.qqVisibilityKey) private var showQQ = false
    @AppStorage(AppStartPage.radioVisibilityKey) private var showRadio = true

    private var availableStartPages: [AppStartPage] {
        AppStartPage.allCases.filter { page in
            switch page {
            case .netease: return showNetease
            case .qq: return showQQ
            case .radio: return showRadio
            default: return true
            }
        }
    }

    private var onlineDrawerDestinations: [Destination] {
        var entries: [Destination] = [.charts, .popularPlaylists]
        if showNetease { entries.append(.netease) }
        if showQQ { entries.append(.qq) }
        if showRadio { entries.append(.radio) }
        return entries
    }

    private var settings: some View {
        List {
            Section("音源") {
                shortcut(.sources, detail: sources.activity?.rawValue ?? sources.name ?? "未启用")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section("播放与显示") {
                shortcut(.playbackSettings)
                shortcut(.audioEffects)
                shortcut(.presentation)
                shortcut(.radioSettings)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section("通用") {
                Picker("启动页面", selection: $startupPage) {
                    ForEach(availableStartPages) { page in Text(page.title).tag(page) }
                }
                shortcut(.extensions)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section("数据与诊断") {
                shortcut(.backup)
                shortcut(.diagnostics)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section {
                Button { player.play(Track.samples, from: 0) } label: {
                    LibraryEntryLabel(title: "播放随附音乐", symbol: "headphones", detail: "无需网络或音源")
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
            } header: {
                Text("离线试听")
            } footer: {
                Text("会用随附音乐替换当前播放队列，无需导入音源。")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
        .anheSettingsListStyle()
        .font(AnheTypography.main)
        .foregroundStyle(AnheTheme.text)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var extensionSettings: some View {
        List {
            Section {
                Toggle("网易云推荐", isOn: $showNetease)
                Toggle("QQ 音乐", isOn: $showQQ)
                Toggle("电台", isOn: $showRadio)
            } header: {
                Text("侧边菜单")
            } footer: {
                Text("隐藏入口不会退出账号或清除数据。隐藏启动页后，下次打开会进入本地音乐。")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section("汽水音乐") {
                Text("可在搜索中找歌。暂未确认向第三方 iOS 播放器开放的个人歌单授权，本应用不提供账号登录。")
                    .font(AnheTypography.sub)
                    .foregroundStyle(AnheTheme.subText)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
        .anheSettingsListStyle()
        .font(AnheTypography.main)
        .foregroundStyle(AnheTheme.text)
        .navigationTitle("扩展功能")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func shortcut(_ destination: Destination, detail: String? = nil) -> some View {
        NavigationLink(value: destination) {
            LibraryEntryLabel(title: destination.label.title, symbol: destination.label.icon, detail: detail)
        }
    }

    @ViewBuilder private func page(for destination: Destination) -> some View {
        switch destination {
        case .settings: settings
        case .search: MusicSearchView(createPlaylist: { createPlaylist($0) }, openPlaylist: { path.append(.playlist($0)) })
        case .sources: SourcesView(incomingSource: $incomingSource)
        case .playbackSettings: PlaybackSettingsView()
        case .audioEffects: AudioEffectsView(effects: player.effects)
        case .presentation: SongPresentationSettings()
        case .extensions: extensionSettings
        case .radioSettings: RadioDirectorySettingsView()
        case .backup: WebDAVSettingsView()
        case .diagnostics: DiagnosticsView()
        case .about: AboutView()
        case .charts: ChartsView()
        case .popularPlaylists: PopularPlaylistsView()
        case .netease: NeteaseRecommendationsView(createPlaylist: { createPlaylist($0) })
        case .qq: QQMusicView()
        case .radio:
            RadioView(open: { route in
                if activeDestination == .radio { path.append(.radioList(route)) }
            }, exit: {
                guard activeDestination == .radio else { return }
                player.leaveRadio()
                if path.isEmpty { rootDestination = .localMusic }
                else { _ = path.popLast() }
            })
        case .radioList(let route): RadioListView(route: route)
        case .localMusic:
            LocalMusicView(createPlaylist: { createPlaylist($0) },
                           openFavorites: { path.append(.collection(.favorites)) }, openDownloads: { path.append(.downloads) })
        case .downloads: OfflineDownloadsView(createPlaylist: { createPlaylist($0) })
        case .collection(let collection): ListeningCollectionView(collection: collection, createPlaylist: { createPlaylist($0) })
        case .playlists:
            PlaylistsView(open: { path.append(.playlist($0)) }, create: { createPlaylist(nil) },
                          openFavorites: { path.append(.collection(.favorites)) })
        case .playlist(let id): PlaylistDetailView(id: id, createPlaylist: { createPlaylist($0) }, close: { _ = path.popLast() })
        }
    }

    @ToolbarContentBuilder private func drawerToolbar(for destination: Destination?) -> some ToolbarContent {
        if path.last == destination, !activeDestination.isRadioPage, activeDestination.isRootModule {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    setDrawerOpen(true)
                } label: { Label("打开侧边菜单", systemImage: "line.3.horizontal").labelStyle(.iconOnly) }
                    .buttonStyle(AnheIconButtonStyle())
                    .tint(AnheTheme.accent)
            }
            if activeDestination != .search && activeDestination != .settings && activeDestination != .about {
                ToolbarItem(placement: .primaryAction) {
                    Button { path.append(.search) } label: {
                        Label("搜索音乐", systemImage: "magnifyingglass").labelStyle(.iconOnly)
                    }
                    .buttonStyle(AnheIconButtonStyle())
                }
            }
        }
    }

    private func pushedDrawer(width: CGFloat, distance: CGFloat) -> some View {
        drawerPanel
            .frame(width: width)
            .frame(maxHeight: .infinity, alignment: .top)
            .background { AnheTheme.paper.ignoresSafeArea(edges: [.vertical, .leading]) }
            .overlay(alignment: .trailing) {
                Rectangle().fill(AnheTheme.stroke).frame(width: 0.5).allowsHitTesting(false)
            }
            .offset(x: distance - width)
            .allowsHitTesting(drawer.visible)
            .accessibilityHidden(!drawer.targetOpen)
    }

    private var drawerGesturesEnabled: Bool {
        !showNowPlaying && !showCreatePlaylist && !activeDestination.isRadioPage
            && activeDestination.isRootModule && sources.pendingUpdateQueue.isEmpty
    }

    private func drawerDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard drawerGesturesEnabled else { return }
                let opening = !drawer.visible
                guard !opening || value.startLocation.x <= 44 else { return }
                drawer.drag(value, width: width, opening: opening)
            }
            .onEnded { value in
                drawer.endDrag(value, width: width, reduceMotion: reduceMotion)
            }
    }

    private var drawerPanel: some View {
        VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("AnhePlayer").font(AnheTypography.section.weight(.bold))
                        .foregroundStyle(AnheTheme.text)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($drawerHeadingFocused)
                    Spacer(minLength: 0)
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                        .font(.caption2.monospacedDigit()).foregroundStyle(AnheTheme.subText)
                        .padding(5).background(AnheTheme.paper, in: RoundedRectangle(cornerRadius: 6))
                    Button { setDrawerOpen(false) } label: {
                        Label("关闭侧边菜单", systemImage: "xmark").labelStyle(.iconOnly)
                    }
                    .buttonStyle(AnheIconButtonStyle())
                    .foregroundStyle(AnheTheme.subText)
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
            ScrollView {
              VStack(alignment: .leading, spacing: 10) {
                drawerGroup("在线", expanded: $onlineExpanded, destinations: onlineDrawerDestinations)
                drawerGroup("本地", expanded: $localExpanded, destinations: [.localMusic, .downloads, .collection(.recent)])
                drawerItem(.playlists).padding(.vertical, 4).anheCardSurface()
              }
              .padding(.horizontal, 14).padding(.bottom, 12)
            }
            // iOS 不提供强退应用的假入口；设置/关于与安卓一样固定在底部，列表单独滚动。
            HStack(spacing: 0) {
                drawerItem(.settings).frame(maxWidth: .infinity)
                Rectangle().fill(AnheTheme.stroke).frame(width: 0.5, height: 24)
                drawerItem(.about).frame(maxWidth: .infinity)
            }.padding(.vertical, 4).anheCardSurface().padding(.horizontal, 14).padding(.bottom, 12)
        }
        .accessibilityAction(.escape) { setDrawerOpen(false) }
        .onAppear { drawerHeadingFocused = drawer.targetOpen }
        .onChange(of: drawer.targetOpen) { open in drawerHeadingFocused = open }
    }

    private func drawerGroup(_ title: String, expanded: Binding<Bool>, destinations: [Destination]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { expanded.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text(title).font(AnheTypography.section)
                    Spacer()
                    Image(systemName: "chevron.down").rotationEffect(.degrees(expanded.wrappedValue ? 0 : -90))
                        .font(AnheTypography.sub).accessibilityHidden(true)
                }
                .foregroundStyle(AnheTheme.subText)
                .padding(.horizontal, 8).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(AnheButtonStyle(kind: .plain))
            .accessibilityValue(expanded.wrappedValue ? "已展开" : "已折叠")
            .accessibilityAddTraits(.isHeader)
            if expanded.wrappedValue {
                VStack(spacing: 0) {
                    ForEach(destinations, id: \.self) { drawerItem($0, nested: true) }
                }
                .padding(.vertical, 4)
                .anheCardSurface()
            }
        }
    }

    private func drawerItem(_ destination: Destination, nested: Bool = false) -> some View {
        let selected = activeDrawerDestination == destination
        return Button { selectFromDrawer(destination) } label: {
            HStack(spacing: 12) {
                Image(systemName: destination.label.icon).font(AnheTypography.main)
                    .frame(width: 24).accessibilityHidden(true)
                Text(destination.label.title).font(AnheTypography.main.weight(selected ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? AnheTheme.accent : AnheTheme.text)
            .padding(.leading, nested ? 20 : 16).padding(.trailing, 16).padding(.vertical, 8)
            .frame(minHeight: AppLayout.drawerRowHeight)
            .background(selected ? AnheTheme.accentSurface : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? AnheTheme.accent.opacity(0.35) : Color.clear, lineWidth: 0.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(AnheButtonStyle(kind: .plain))
        .padding(.horizontal, 8).padding(.vertical, 2)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var activeDrawerDestination: Destination {
        switch activeDestination {
        case .playlist, .collection(.favorites): return .playlists
        case .sources, .playbackSettings, .audioEffects, .presentation, .extensions, .radioSettings, .backup, .diagnostics: return .settings
        case .radioList: return .radio
        default: return activeDestination
        }
    }

    private func setDrawerOpen(_ open: Bool) {
        if open {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        drawer.setOpen(open, reduceMotion: reduceMotion)
    }

    private func selectFromDrawer(_ destination: Destination) {
        setDrawerOpen(false)
        showNowPlaying = false
        let nextPath: [Destination] = destination == rootDestination ? [] : [destination]
        if path != nextPath { path = nextPath }
    }

    private func createPlaylist(_ track: Track?) {
        playlistName = ""; newPlaylistTrack = track; showCreatePlaylist = true
    }

    @ViewBuilder private func playerInset(showingRadio: Bool) -> some View {
        if showingRadio {
            if let station = player.currentRadioStation {
                RadioMiniBar(station: station) { showNowPlaying = true }
            }
        } else if let track = player.current {
            miniPlayer(track)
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

struct PlaybackSettingsView: View {
    @EnvironmentObject private var player: Player
    @AppStorage(Player.radioReconnectKey) private var radioReconnect = true
    @AppStorage(LyricsFontSize.preferenceKey) private var lyricsFontSize = LyricsFontSize.defaultValue
    @AppStorage(LyricsLineSpacing.preferenceKey) private var lyricsLineSpacing = LyricsLineSpacing.defaultValue
    @ScaledMetric(relativeTo: .title2) private var lyricSampleSize: CGFloat = 22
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
            } header: {
                Text("音频会话")
            } footer: {
                Text("开启后，歌曲和电台可以与其他应用同时出声。锁屏仍可收听，但 AnhePlayer 的播放卡片可能不显示，耳机按键由系统分配。")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section("歌词显示") {
                LyricsFontSizeControl(size: $lyricsFontSize)
                LyricsLineSpacingControl(spacing: $lyricsLineSpacing)
                Text("歌词排版预览\n跟随歌声，慢慢相伴")
                    .font(.system(size: lyricSampleSize * CGFloat(LyricsFontSize.clamped(lyricsFontSize)) / CGFloat(LyricsFontSize.defaultValue)))
                    .lineSpacing(CGFloat(LyricsLineSpacing.clamped(lyricsLineSpacing)))
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section {
                Toggle("电台掉线与卡顿自动重连", isOn: $radioReconnect)
            } header: {
                Text("在线电台")
            } footer: {
                Text("只尝试恢复正在收听的频道，不会自动改播其他频道。")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
        .anheSettingsListStyle()
        .font(AnheTypography.main)
        .foregroundStyle(AnheTheme.text)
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
    .frame(minHeight: AppLayout.thumbnail)
    .contentShape(Rectangle())
}

struct TrackActions: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var listening: ListeningLibrary
    @EnvironmentObject private var playlists: LocalPlaylists
    @EnvironmentObject private var downloads: OfflineDownloads
    @Environment(\.downloadQualityHost) private var downloadHost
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
                Button { downloads.begin(track, hostID: downloadHost) } label: { Label(title, systemImage: "arrow.down.circle") }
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
                        .buttonStyle(AnheButtonStyle(kind: .plain))
                } else if !items.isEmpty {
                    Menu {
                        Button("多选") { selection.begin() }
                        if collection == .recent {
                            Button { removal = .all } label: { Label("清空最近播放", systemImage: "trash") }
                        }
                    } label: {
                        Label("更多操作", systemImage: "ellipsis").labelStyle(.iconOnly)
                    }
                    .buttonStyle(AnheIconButtonStyle())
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
    @State private var replaceTargetID: UUID?
    @State private var inspectingUpdateAlert: SourceLibrary.UpdateAlert?
    @State private var showLinkPrompt = false
    @State private var linkAddress = ""
    @State private var confirmRemove = false
    @State private var pendingRemoval: SourceLibrary.SourceSummary?
    var body: some View {
        List {
            Section("当前音源") {
                Text(sources.name ?? "未启用")
                if let activity = sources.activity { ProgressView(activity.rawValue) }
                if let feedback = sources.feedback {
                    switch feedback {
                    case .imported: Label("音源已导入并启用", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .replaced: Label("音源已替换为新版本", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .switched: Label("已切换音源", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failure(let message): Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            if let incomingSource {
                Section {
                    Label(incomingSource.lastPathComponent, systemImage: "doc.text")
                    Button { importFile(incomingSource) } label: {
                        Label("导入并验证", systemImage: "checkmark.shield")
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AnheButtonStyle(kind: .plain))
                    Button { self.incomingSource = nil } label: {
                        Text("忽略").frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AnheButtonStyle(kind: .plain))
                } header: { Text("收到音源文件") } footer: { Text("只有确认后才会执行脚本。请确认文件来自你信任的来源。") }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .disabled(sources.busy)
            }
            if !sources.savedSources.isEmpty {
                Section {
                    ForEach(sources.savedSources) { source in
                        HStack(spacing: 10) {
                            Button {
                                guard sources.activeID != source.id else { return }
                                Task { await sources.select(source.id) }
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(source.name).font(AnheTypography.main).foregroundStyle(AnheTheme.text)
                                        if !source.version.isEmpty {
                                            Text(source.version).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    if sources.activeID == source.id {
                                        Label("使用中", systemImage: "checkmark.circle.fill").font(AnheTypography.sub).foregroundStyle(.green)
                                    } else {
                                        Text("切换").font(AnheTypography.sub).foregroundStyle(AnheTheme.accent)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(AnheButtonStyle(kind: .plain))
                            .accessibilityAddTraits(sources.activeID == source.id ? .isSelected : [])

                            if let alert = sources.updateAlerts[source.id] {
                                Button {
                                    inspectingUpdateAlert = alert
                                } label: {
                                    Label("更新", systemImage: "arrow.up.circle.fill")
                                        .font(AnheTypography.sub)
                                        .foregroundStyle(AnheTheme.accent)
                                }
                                .buttonStyle(AnheButtonStyle(kind: .plain))
                            }

                            Button {
                                replaceTargetID = source.id
                            } label: {
                                Text("替换")
                                    .font(AnheTypography.sub)
                                    .foregroundStyle(AnheTheme.subText)
                            }
                            .buttonStyle(AnheButtonStyle(kind: .plain))
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingRemoval = source; confirmRemove = true
                            } label: { Label("移除", systemImage: "trash") }
                        }
                    }
                } header: { Text("已导入音源") } footer: { Text("一次只启用一个音源。向左滑动可移除；移除当前音源后，可手动切换到其他音源。") }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .disabled(sources.busy)
            }
            Section {
                Button {
                    choosing = true
                } label: {
                    Label("从「文件」导入 .js", systemImage: "folder")
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
                Button {
                    showLinkPrompt = true
                } label: {
                    Label("从链接导入", systemImage: "link")
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
            } header: { Text("导入音源") } footer: { Text("最多保存 20 个音源，每个脚本需为不超过 2 MB 的 UTF-8 文本。只导入信任的脚本；验证成功后才会启用。播放需当前音源支持所选平台。") }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .disabled(sources.busy || sources.unreadableStore)
            Section {
                Picker("默认播放音质", selection: Binding(get: { sources.preferredQuality }, set: { sources.setPreferredQuality($0) })) {
                    ForEach(PlaybackQuality.allCases) { quality in Text(quality.title).tag(quality) }
                }
                Picker("下载音质", selection: Binding(get: { sources.downloadQuality }, set: { sources.setDownloadQuality($0) })) {
                    ForEach(PlaybackQuality.allCases) { quality in Text(quality.title).tag(quality) }
                }
            } header: { Text("音质偏好") } footer: {
                Text("仅在新的播放取流或下载任务开始时应用，不会改变正在播放的歌曲或进行中的下载。")
                if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                   let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                    Text("AnhePlayer \(version) (\(build))").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            if sources.unreadableStore {
                Section {
                    Button(role: .destructive) { pendingRemoval = nil; confirmRemove = true } label: {
                        Text("清除损坏的音源数据")
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AnheButtonStyle(kind: .plain))
                } header: {
                    Text("数据修复")
                } footer: {
                    Text("原文件会保留到你确认清除；清除后需重新导入音源。")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
        }
        .anheSettingsListStyle()
        .font(AnheTypography.main)
        .foregroundStyle(AnheTheme.text)
        .navigationTitle("洛雪音源")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $choosing) {
            SourceFilePicker { url in
                choosing = false
                if let url { importFile(url) }
            }
        }
        .sheet(item: Binding(
            get: { replaceTargetID.map { IdentifiableUUID(id: $0) } },
            set: { if $0 == nil { replaceTargetID = nil } }
        )) { target in
            SourceFilePicker { url in
                let targetID = target.id
                replaceTargetID = nil
                if let url {
                    Task { _ = await sources.replaceFile(url, targetID: targetID) }
                }
            }
        }
        .sheet(item: $inspectingUpdateAlert) { alert in
            SourceUpdateAlertSheet(alert: alert) {
                inspectingUpdateAlert = nil
            }
            .environmentObject(sources)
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

private struct IdentifiableUUID: Identifiable {
    let id: UUID
}

private struct SourceUpdateAlertSheet: View {
    @EnvironmentObject private var sources: SourceLibrary
    @Environment(\.openURL) private var openURL
    let alert: SourceLibrary.UpdateAlert
    var remainingCount: Int = 0
    let onDismiss: () -> Void

    @State private var choosingFile = false
    @State private var replacing = false
    @State private var dismissChecked = false
    @State private var copiedLink = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if !alert.currentVersion.isEmpty || remainingCount > 0 {
                        let parts = [
                            alert.currentVersion.isEmpty ? nil : "当前版本 \(alert.currentVersion)",
                            remainingCount > 0 ? "还有 \(remainingCount) 个音源待查看" : nil
                        ].compactMap { $0 }
                        Text(parts.joined(separator: " · "))
                            .font(AnheTypography.sub)
                            .foregroundStyle(AnheTheme.subText)
                    }
                    Text(alert.log)
                        .font(AnheTypography.main)
                        .foregroundStyle(AnheTheme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("「\(alert.sourceName)」发现新版本")
                }

                if let url = alert.updateURL {
                    Section {
                        Text(url.absoluteString)
                            .font(AnheTypography.sub)
                            .foregroundStyle(AnheTheme.accent)
                            .textSelection(.enabled)
                        Button {
                            openURL(url)
                        } label: {
                            Label("前往下载", systemImage: "safari")
                                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(AnheButtonStyle(kind: .plain))
                        Button {
                            UIPasteboard.general.string = url.absoluteString
                            copiedLink = true
                        } label: {
                            Label(copiedLink ? "已复制下载链接" : "复制下载链接", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(AnheButtonStyle(kind: .plain))
                    } header: {
                        Text("下载地址")
                    } footer: {
                        Text("在浏览器下载最新版 .js 脚本后，点击下方「选择文件替换」即可原位更新。")
                    }
                }

                Section {
                    Button {
                        choosingFile = true
                    } label: {
                        HStack {
                            Label("选择文件替换", systemImage: "folder")
                            Spacer()
                            if replacing { ProgressView() }
                        }
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(AnheButtonStyle(kind: .plain))
                    .disabled(replacing)

                    Toggle("不再提示此次更新", isOn: Binding(
                        get: { dismissChecked },
                        set: { next in
                            dismissChecked = next
                            sources.setUpdateAlertDismissed(alert, dismissed: next)
                        }
                    ))
                    .disabled(replacing)
                } footer: {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.red)
                    } else if alert.updateURL == nil {
                        Text("请自行获取最新版 .js 脚本后，选择本地文件完成原位替换。")
                    }
                }
            }
            .anheSettingsListStyle()
            .navigationTitle("音源更新提示")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onDismiss).disabled(replacing)
                }
            }
            .onAppear {
                dismissChecked = sources.isUpdateAlertDismissed(alert)
                copiedLink = false
                errorMessage = nil
            }
            .onChange(of: alert.id) { _ in
                dismissChecked = sources.isUpdateAlertDismissed(alert)
                copiedLink = false
                errorMessage = nil
            }
            .sheet(isPresented: $choosingFile) {
                SourceFilePicker { url in
                    choosingFile = false
                    guard let url else { return }
                    replacing = true
                    errorMessage = nil
                    Task {
                        let result = await sources.replaceFile(url, targetID: alert.sourceID)
                        replacing = false
                        switch result {
                        case .success:
                            onDismiss()
                        case .failure(let issue):
                            errorMessage = issue.message
                        }
                    }
                }
            }
        }
    }
}

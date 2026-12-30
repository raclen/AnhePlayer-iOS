import SwiftUI
import UIKit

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
        let hasMiniPlayer = player.current != nil && !player.isRadio
        ZStack(alignment: .bottom) {
            NavigationStack(path: $path) {
                content(for: page)
                    .navigationDestination(for: SongPage.self) {
                        content(for: $0)
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                miniPlayerSpacer(active: hasMiniPlayer)
                            }
                    }
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } } }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        miniPlayerSpacer(active: hasMiniPlayer)
                    }
            }
            .anheNavigationStyle()
            .environment(\.openSongPage, { path.append($0) })
            .tint(AnheTheme.accent)

            if let track = player.current, !player.isRadio {
                ZStack(alignment: .bottom) {
                    Color.clear.allowsHitTesting(false)
                    PlayerBar(track: track) {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        showPlayer = true
                    }
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
            }
        }
        .anheSheetStyle(detents: [.large])
        .fullScreenCover(isPresented: $showPlayer) { NowPlayingView() }
        .alert("新建歌单", isPresented: $showCreatePlaylist) {
            TextField("歌单名称", text: $playlistName)
            Button("创建") { playlists.create(playlistName, with: playlistTrack); playlistTrack = nil }
                .disabled(!LocalPlaylists.isValidName(playlistName))
            Button("取消", role: .cancel) { playlistTrack = nil }
        }
        .task { await localMusic.reload() }
        .downloadQualitySheet()
    }

    @ViewBuilder private func miniPlayerSpacer(active: Bool) -> some View {
        if active {
            Color.clear
                .frame(height: AppLayout.miniPlayerHeight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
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
    var qualityBadge: LocalSong.QualityBadge? = nil
    var catalogArtwork = false
    let createPlaylist: (Track) -> Void
    var removeCopy: (() -> Void)? = nil
    var canRemoveCopy = true
    let play: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: play) {
                HStack(spacing: 6) {
                    trackLabel(track, album: album, catalogArtwork: catalogArtwork, qualityBadge: qualityBadge)
                    if player.current?.id == track.id {
                        Image(systemName: player.wantsPlay ? "speaker.wave.2.fill" : "pause.fill")
                            .font(.caption.weight(.semibold)).foregroundStyle(AnheTheme.accent)
                            .accessibilityLabel(player.wantsPlay ? "正在播放" : "已暂停")
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.borderless)
            Menu { actions } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(AnheTheme.subText)
                    .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                    .contentShape(Rectangle())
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
                    TrackThumbnail(track: track, edge: 76, radius: AnheShape.small, catalogArtwork: !player.offlineOnly)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(details.title).font(AnheTypography.title).foregroundStyle(AnheTheme.text)
                            .accessibilityAddTraits(.isHeader)
                        Text(details.artist.isEmpty ? "未知歌手" : details.artist).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        AnheBadge(text: details.sourceTitle, foreground: AnheTheme.subText, background: AnheTheme.subtleSurface)
                    }
                    Spacer(minLength: 0)
                }.padding(.vertical, 6)
                HStack(spacing: 10) {
                    Button { player.play([track], from: 0) } label: {
                        Label("播放", systemImage: "play.fill").frame(minWidth: 72, alignment: .center)
                    }
                    .buttonStyle(AnheButtonStyle(kind: .primary, compact: true))
                    Spacer()
                    if track.source != "demo" {
                        let isFav = listening.isFavorite(track)
                        Button { listening.toggleFavorite(track) } label: {
                            Image(systemName: isFav ? "heart.fill" : "heart")
                                .foregroundStyle(isFav ? AnheTheme.accent : AnheTheme.subText)
                                .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                        }.buttonStyle(AnheIconButtonStyle())
                            .accessibilityLabel(isFav ? "取消收藏" : "收藏歌曲")
                    }
                    Menu { TrackActions(track: track, createPlaylist: createPlaylist) } label: {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(AnheTheme.subText)
                            .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                    }
                    .buttonStyle(AnheIconButtonStyle())
                    .accessibilityLabel("歌曲的更多操作")
                }
            }
            .anheSettingsRowInsets()
            Section {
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
            } header: {
                AnheItemOuterTitle("歌曲信息")
            }
            .anheSettingsRowInsets()
            Section {
                let liveStream: AudioStreamDetails? = {
                    guard fileDetails == nil, !player.isRadio,
                          let current = player.currentAudioDetails,
                          current.trackID == track.id,
                          current.entryID == player.currentEntry?.id else { return nil }
                    return current.details
                }()
                if let fileDetails {
                    detailRow("格式", fileDetails.format)
                    if let codec = fileDetails.codec, codec != fileDetails.format { detailRow("编码", codec) }
                    if let bitrate = fileDetails.bitrate, bitrate > 0 {
                        detailRow("码率", "\(max(1, Int((Double(bitrate) / 1000.0).rounded()))) kbps")
                    }
                    detailRow("文件大小", ByteCountFormatter.string(fromByteCount: fileDetails.byteCount, countStyle: .file))
                    if let rate = fileDetails.sampleRate, rate.isFinite, rate > 0 {
                        detailRow("采样率", "\(rate.formatted(.number.precision(.fractionLength(0...2)))) Hz")
                    }
                    if let bits = fileDetails.bitsPerSample, bits > 0 { detailRow("位深", "\(bits) bit") }
                    if let channels = fileDetails.channelCount, channels > 0 { detailRow("声道", "\(channels)") }
                } else if let liveStream {
                    detailRow("编码", liveStream.codec ?? "未知")
                    if let mime = liveStream.mimeType { detailRow("MIME 类型", mime) }
                    detailRow("码率", liveStream.bitrateText ?? "未知")
                    detailRow("采样率", liveStream.sampleRateText ?? "未知")
                    if let bits = liveStream.bitsPerSampleText { detailRow("位深", bits) }
                    detailRow("声道", liveStream.channelText ?? "未知")
                    detailRow("音频大小", liveStream.sizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "未知")
                } else if !fileChecked {
                    HStack(spacing: 10) {
                        ProgressView().tint(AnheTheme.accent)
                        Text("正在读取音频信息…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    }
                    .frame(minHeight: AppLayout.controlHeight)
                } else {
                    Text(track.isLocal ? "这份本地音频副本不可用。" : "没有可读取的离线副本；正在播放在线歌曲时可查看实时音频流参数。")
                        .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
            } header: {
                AnheItemOuterTitle(fileDetails == nil && player.currentAudioDetails?.trackID == track.id && player.currentAudioDetails?.entryID == player.currentEntry?.id ? "实时音频流" : "音频副本")
            }
            .anheSettingsRowInsets()
        }
        .anheSettingsListStyle()
        .navigationTitle("歌曲详情").navigationBarTitleDisplayMode(.inline)
        .task(id: downloads.item(for: track)?.available) { await readFileDetails() }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
            Text(value).font(AnheTypography.main).foregroundStyle(AnheTheme.text).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
    }

    @ViewBuilder private func browseRow(_ label: String, _ value: String, target: SongBrowseTarget?) -> some View {
        if let target, let open {
            Button { open(SongPage(.browse(target))) } label: {
                HStack {
                    detailRow(label, value)
                    Image(systemName: "chevron.right").font(AnheTypography.sub.weight(.semibold)).foregroundStyle(AnheTheme.subText.opacity(0.6))
                }.contentShape(Rectangle())
            }
            .buttonStyle(AnheButtonStyle(kind: .plain))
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
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 14) {
                        if let first = songs.first { TrackThumbnail(track: first.track, edge: 76, radius: AnheShape.small) }
                        VStack(alignment: .leading, spacing: 5) {
                            Text(group.title).font(AnheTypography.title).foregroundStyle(AnheTheme.text).accessibilityAddTraits(.isHeader)
                            Text("本地\(group.kind.rawValue) · \(songs.count) 首").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                        Spacer(minLength: 0)
                    }
                    if !songs.isEmpty {
                        Button { player.play(songs.map(\.track), from: 0) } label: {
                            Label("播放全部", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AnheButtonStyle(kind: .secondary))
                    }
                }
                .padding(14)
                .anheCardSurface(radius: AnheShape.small)
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
                if let problem = library.problem {
                    AnheItemInfo(tone: .error, text: problem)
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
            }
            Section {
                if visible.isEmpty {
                    AnheStateCard(
                        symbol: query.contains { !$0.isWhitespace } ? "magnifyingglass" : "music.note",
                        title: query.contains { !$0.isWhitespace } ? "没有匹配的歌曲" : "暂无可用的本地歌曲",
                        actionTitle: query.contains { !$0.isWhitespace } ? "清除搜索" : nil,
                        action: query.contains { !$0.isWhitespace } ? { query = "" } : nil
                    )
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
                }
                ForEach(visible) { song in
                    SongListRow(track: song.track, album: song.album, qualityBadge: song.audioQualityBadge,
                                createPlaylist: createPlaylist) {
                        if let index = songs.firstIndex(where: { $0.id == song.id }) { player.play(songs.map(\.track), from: index) }
                    }
                }
            } header: {
                AnheItemOuterTitle("歌曲 · \(visible.count) 首")
            }
        }
        .anheLibraryListStyle()
        .navigationTitle(group.kind.rawValue).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "歌名、歌手或专辑")
    }
}

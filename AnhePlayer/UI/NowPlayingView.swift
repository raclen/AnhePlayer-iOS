import SwiftUI
import UIKit

struct PlayerBar: View {
    @EnvironmentObject private var player: Player
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let track: Track
    let open: () -> Void

    var body: some View {
        PlaybackCoverReader(track: track, entryID: player.currentEntry?.id) { cover, _ in
            bar(cover?.image)
        }
    }

    private func bar(_ image: UIImage?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                Button(action: open) {
                    HStack(spacing: 10) {
                        PlaybackArtwork(track: track, image: image, cornerRadius: 10)
                            .frame(width: 42, height: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.headline).lineLimit(1)
                            Text(playbackSubtitle(track)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("展开正在播放页面")
                if !dynamicTypeSize.isAccessibilitySize {
                    PlayerControl(symbol: "backward.fill", label: track.isRadio ? "上一个电台" : "上一首", emphasis: .compact) {
                        player.skip(-1)
                    }.disabled(!player.canGoBack)
                }
                PlayerControl(symbol: player.wantsPlay ? "pause.fill" : "play.fill", label: player.wantsPlay ? "暂停" : "播放或重试",
                              emphasis: .compact, action: player.toggle)
                PlayerControl(symbol: "forward.fill", label: track.isRadio ? "下一个电台" : "下一首", emphasis: .compact) { player.skip(1) }
                    .disabled(!player.canGoForward)
            }
            .buttonStyle(.plain)
            if let error = player.problem {
                Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .anheFloatingSurface(radius: 29)
    }

    private func playbackSubtitle(_ track: Track) -> String {
        if player.loading { return track.isRadio ? "正在连接电台…" : "正在准备播放…" }
        if track.isRadio { return "直播 · \(track.artist)" }
        if player.finished { return "队列已播完" }
        return track.artist.isEmpty ? "未知歌手" : track.artist
    }
}

struct NowPlayingView: View {
    private struct MatchRequest: Identifiable {
        let id = UUID()
        let entryID: UUID
        let track: Track
        let kind: SongMetadataMatcher.Kind
    }

    private struct Chosen<Value> {
        let entryID: UUID
        let value: Value
        let revision = UUID()
    }

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var listening: ListeningLibrary
    @EnvironmentObject private var favorites: RadioFavorites
    @EnvironmentObject private var downloads: OfflineDownloads
    @EnvironmentObject private var playlists: LocalPlaylists
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(SongMetadataMatcher.Kind.lyrics.preferenceKey) private var autoLyrics = false
    @AppStorage(SongMetadataMatcher.Kind.artwork.preferenceKey) private var autoArtwork = false
    @State private var showLyrics = false
    @State private var matchRequest: MatchRequest?
    @State private var lyricsChoice: Chosen<SongLyrics>?
    @State private var artworkChoice: Chosen<Data>?
    @State private var playlistName = ""
    @State private var playlistTrack: Track?
    @State private var showCreatePlaylist = false

    private var canMatch: Bool {
        guard !player.offlineOnly, let track = player.current, SongMetadataMatcher.supports(track) else { return false }
        return downloads.item(for: track)?.available != true
    }

    var body: some View {
        NavigationStack {
            GeometryReader { area in
                if let entry = player.currentEntry {
                    playbackPage(entry, in: area.size)
                } else {
                    ZStack {
                        AnheTheme.playerBase.ignoresSafeArea()
                        VStack {
                            playerHeader
                            Spacer()
                            Label("暂无正在播放的歌曲", systemImage: "music.note")
                                .foregroundStyle(.secondary)
                            Spacer()
                        }.padding(.horizontal, 24)
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .tint(.white)
        .accessibilityAction(.escape) { dismiss() }
        .sheet(item: $matchRequest) { request in
            SongMatchPicker(track: request.track, kind: request.kind) { material in
                guard canMatch, player.currentEntry?.id == request.entryID else { return }
                switch material {
                case .lyrics(let value): lyricsChoice = Chosen(entryID: request.entryID, value: value)
                case .artwork(let value): artworkChoice = Chosen(entryID: request.entryID, value: value)
                }
            }
        }
        .onChange(of: player.currentEntry?.id) { _ in clearMatch() }
        .onChange(of: canMatch) { enabled in if !enabled { clearMatch() } }
        .songBrowsing()
        .alert("新建歌单", isPresented: $showCreatePlaylist) {
            TextField("歌单名称", text: $playlistName)
            Button("创建") { playlists.create(playlistName, with: playlistTrack); playlistTrack = nil }
            Button("取消", role: .cancel) { playlistTrack = nil }
        }
    }

    private func clearMatch() {
        matchRequest = nil; lyricsChoice = nil; artworkChoice = nil
    }

    private func openMatch(_ kind: SongMetadataMatcher.Kind, _ entry: Player.QueueEntry) {
        guard canMatch, player.currentEntry?.id == entry.id else { return }
        matchRequest = MatchRequest(entryID: entry.id, track: entry.track, kind: kind)
    }

    private func playbackPage(_ entry: Player.QueueEntry, in size: CGSize) -> some View {
        let track = entry.track
        let supportsLyrics = SongMetadataMatcher.supports(track)
        let lyricsVisible = showLyrics && supportsLyrics
        let lyricsSelection = canMatch && lyricsChoice?.entryID == entry.id ? lyricsChoice : nil
        let coverSelection = canMatch && artworkChoice?.entryID == entry.id ? artworkChoice : nil
        let heroEdge = max(1, min(430, size.width - 48, max(140, size.height * 0.46)))
        return PlaybackCoverReader(track: track, entryID: entry.id, allowsNetwork: !player.offlineOnly,
                                    extractsTint: true, active: !lyricsVisible, autoMatch: autoArtwork && canMatch,
                                    selected: coverSelection?.value, selectionVersion: coverSelection?.revision) { cover, resolved in
            ScrollView {
                VStack(spacing: 15) {
                    playerHeader
                    if lyricsVisible {
                        trackDetails(track, image: cover?.image, showsThumbnail: true, canFindArtwork: false, entry: entry)
                        PlaybackLyrics(track: track, entryID: entry.id, offlineOnly: player.offlineOnly,
                                       autoMatch: autoLyrics && canMatch, selected: lyricsSelection?.value,
                                       selectionVersion: lyricsSelection?.revision,
                                       openMatch: canMatch ? { openMatch(.lyrics, entry) } : nil)
                            .id(entry.id)
                            .frame(height: max(230, heroEdge))
                    } else {
                        PlaybackArtwork(track: track, image: cover?.image, cornerRadius: 16)
                            .frame(width: heroEdge, height: heroEdge)
                            .shadow(color: .black.opacity(0.36), radius: 22, y: 12)
                        trackDetails(track, image: nil, showsThumbnail: false, canFindArtwork: resolved && cover == nil && canMatch, entry: entry)
                    }
                    if track.isRadio {
                        Label("电台直播", systemImage: "dot.radiowaves.left.and.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.white.opacity(0.14), in: Capsule())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        PlaybackTimeline(entryID: entry.id).id(entry.id)
                    }
                    transport
                    playbackOptions(supportsLyrics: supportsLyrics, lyricsVisible: lyricsVisible)
                    if let error = player.problem {
                        Label(error, systemImage: "exclamationmark.circle").font(.callout)
                            .foregroundStyle(AnheTheme.color(0xFFBCC6))
                    }
                    if let error = track.isRadio ? favorites.problem : listening.problem {
                        Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 430)
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .background { PlaybackAtmosphere(cover: cover, track: track) }
        }
    }

    private var playerHeader: some View {
        ZStack(alignment: .leading) {
            Text("正在播放").font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.78))
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 52)
                .accessibilityAddTraits(.isHeader)
            PlayerControl(symbol: "chevron.down", label: "收起播放器", emphasis: .compact) { dismiss() }
        }
        .buttonStyle(.plain)
    }

    private func trackDetails(_ track: Track, image: UIImage?, showsThumbnail: Bool, canFindArtwork: Bool, entry: Player.QueueEntry) -> some View {
        let thumb = showsThumbnail && !dynamicTypeSize.isAccessibilitySize
        return HStack(alignment: .center, spacing: 10) {
            if thumb {
                PlaybackArtwork(track: track, image: image, cornerRadius: 10)
                    .frame(width: 52, height: 52)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    trackTitle(track).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    trackActions(track, canFindArtwork: canFindArtwork, entry: entry)
                }
                VStack(alignment: .leading, spacing: 2) {
                    trackTitle(track)
                    trackActions(track, canFindArtwork: canFindArtwork, entry: entry)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func trackActions(_ track: Track, canFindArtwork: Bool, entry: Player.QueueEntry) -> some View {
        HStack(spacing: 0) {
            if track.isRadio, let station = player.currentRadioStation {
                let favorite = favorites.contains(station.id)
                PlayerControl(symbol: favorite ? "star.fill" : "star", label: favorite ? "取消收藏电台" : "收藏电台",
                              emphasis: .compact, highlighted: favorite) {
                    favorites.toggle(station)
                }
            } else if !track.isRadio && track.source != "demo" {
                let favorite = listening.isFavorite(track)
                PlayerControl(symbol: favorite ? "heart.fill" : "heart", label: favorite ? "取消收藏" : "收藏歌曲",
                              emphasis: .compact, highlighted: favorite) { listening.toggleFavorite(track) }
            }
            if canFindArtwork {
                PlayerControl(symbol: "magnifyingglass", label: "查找封面", emphasis: .compact) {
                    openMatch(.artwork, entry)
                }
            }
            if !track.isRadio {
                Menu {
                    TrackActions(track: track) { selected in
                        playlistName = ""; playlistTrack = selected; showCreatePlaylist = true
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("歌曲的更多操作")
            }
        }
        .buttonStyle(.plain)
    }

    private func trackTitle(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(track.title).font(.title2.weight(.bold)).lineLimit(2).accessibilityAddTraits(.isHeader)
            Text(track.artist.isEmpty ? "未知歌手" : track.artist).font(.subheadline).foregroundStyle(.white.opacity(0.76)).lineLimit(2)
            if player.loading {
                ProgressView(track.isRadio ? "正在连接电台…" : "正在准备播放…").font(.caption)
            } else if player.finished {
                Text("队列已播完").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var transport: some View {
        HStack(spacing: 0) {
            PlayerControl(symbol: "backward.fill", label: player.isRadio ? "上一个电台" : "上一首") { player.skip(-1) }
                .disabled(!player.canGoBack)
                .frame(maxWidth: .infinity)
            PlayerControl(symbol: player.wantsPlay ? "pause.fill" : "play.fill", label: player.wantsPlay ? "暂停" : "播放或重试",
                          emphasis: .featured, action: player.toggle)
                .frame(maxWidth: .infinity)
            PlayerControl(symbol: "forward.fill", label: player.isRadio ? "下一个电台" : "下一首") { player.skip(1) }
                .disabled(!player.canGoForward)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    private func playbackOptions(supportsLyrics: Bool, lyricsVisible: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { optionButtons(supportsLyrics: supportsLyrics, lyricsVisible: lyricsVisible) }
                .fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 4) { optionButtons(supportsLyrics: supportsLyrics, lyricsVisible: lyricsVisible) }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5).padding(.vertical, 3)
        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 17))
    }

    @ViewBuilder private func optionButtons(supportsLyrics: Bool, lyricsVisible: Bool) -> some View {
        if !player.isRadio { PlaybackModeMenu(iconOnly: true) }
        if supportsLyrics {
            PlayerControl(symbol: lyricsVisible ? "quote.bubble.fill" : "quote.bubble", label: lyricsVisible ? "显示封面" : "显示歌词",
                          emphasis: .compact, highlighted: lyricsVisible) { showLyrics.toggle() }
                .accessibilityAddTraits(lyricsVisible ? .isSelected : [])
        }
        NavigationLink {
            QueueView().toolbar(.visible, for: .navigationBar)
        } label: {
            Image(systemName: "list.bullet").font(.body.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.simultaneousGesture(TapGesture().onEnded {
            AppDiagnostics.shared.record(.player, .queueOpen, count: player.queue.count, index: player.index)
        }).accessibilityLabel(player.isRadio ? "电台队列" : "播放队列")
        SleepTimerMenu()
        if player.isRadio {
            Button {
                player.leaveRadio()
                if player.current == nil { dismiss() }
            } label: {
                Label(player.hasMusicToRestore ? "返回音乐队列" : "退出电台", systemImage: "arrow.uturn.backward")
                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
        }
    }
}

struct PlaybackModeMenu: View {
    @EnvironmentObject private var player: Player
    var iconOnly = false

    var body: some View {
        Menu {
            Picker("播放模式", selection: Binding(get: { player.mode }, set: { player.setMode($0) })) {
                ForEach(PlaybackMode.allCases, id: \.self) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }
        } label: {
            if iconOnly {
                Image(systemName: player.mode.symbol).font(.body.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            } else {
                Label(player.mode.title, systemImage: player.mode.symbol)
            }
        }
        .accessibilityLabel("播放模式")
        .accessibilityValue(player.mode.title)
    }
}

private struct SleepTimerMenu: View {
    @EnvironmentObject private var player: Player
    private let minutes = [1, 10, 15, 30, 45, 60, 90]

    var body: some View {
        Menu {
            if !player.isRadio {
                Button { player.sleepAfterCurrentTrack() } label: { Label("播完当前歌曲", systemImage: "music.note") }
                    .disabled(!player.canSleepAfterTrack)
            }
            ForEach(minutes, id: \.self) { value in
                Button("\(value) 分钟后暂停") { player.sleep(afterMinutes: value) }
            }
            if player.sleepTimer != nil {
                Divider()
                Button("取消定时", role: .destructive, action: player.cancelSleepTimer)
            }
        } label: {
            Group {
                switch player.sleepTimer {
                case .countdown(let deadline):
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Label("定时 · \(clockText(max(0, deadline.timeIntervalSince(context.date))))", systemImage: "moon.fill")
                            .monospacedDigit()
                    }
                case .endOfTrack:
                    Label("播完本曲暂停", systemImage: "moon.fill")
                case nil:
                    Label("定时", systemImage: "moon.zzz")
                }
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 8)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityHint("打开睡眠定时菜单")
    }
}

private struct PlaybackTimeline: View {
    @EnvironmentObject private var player: Player
    let entryID: UUID
    @State private var dragging = false
    @State private var draft: Double?

    private var position: Double { min(max(0, draft ?? player.elapsed), player.duration) }

    var body: some View {
        VStack(spacing: 7) {
            if player.duration > 0 {
                Slider(value: Binding(get: { position }, set: { value in
                    if dragging { draft = value }
                    else { player.seek(to: value, entryID: entryID) }
                }), in: 0...player.duration, onEditingChanged: { editing in
                    dragging = editing
                    if editing { draft = player.elapsed }
                    else if let target = draft { draft = nil; player.seek(to: target, entryID: entryID) }
                })
                .tint(.white)
                .disabled(!player.canSeek)
                .accessibilityLabel("播放进度")
                .accessibilityValue(clockText(position))
            }
            HStack {
                Text(clockText(player.duration > 0 ? position : player.elapsed))
                Spacer()
                    .accessibilityLabel("已播放 \(clockText(player.duration > 0 ? position : player.elapsed))")
                if player.duration > 0 {
                    let remaining = clockText(player.duration - position)
                    Text("−\(remaining)").accessibilityLabel("剩余 \(remaining)")
                } else {
                    Text("--:--").accessibilityHidden(true)
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.76))
        }
        .onChange(of: player.canSeek) { available in
            if !available { dragging = false; draft = nil }
        }
    }
}

private struct PlayerControl: View {
    enum Emphasis {
        case plain, compact, featured

        var size: CGFloat {
            switch self {
            case .featured: return 68
            case .plain: return 54
            case .compact: return 44
            }
        }

        var symbolSize: CGFloat {
            switch self {
            case .featured: return 38
            case .plain: return 28
            case .compact: return 17
            }
        }
    }

    @Environment(\.isEnabled) private var isEnabled
    let symbol: String
    let label: String
    var emphasis: Emphasis = .plain
    var highlighted = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: emphasis.symbolSize, weight: .semibold))
                .foregroundStyle(highlighted ? AnheTheme.accent : Color.primary)
                .frame(width: emphasis.size, height: emphasis.size)
                .background(highlighted ? Color.white.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 13))
                .contentShape(Rectangle())
        }
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}

private struct PlaybackPresentationKey: Equatable {
    let trackID: String
    let offlineOnly, downloaded: Bool
    let version: UUID?
    var retry = 0
    var autoMatch = false
    var selection: UUID? = nil
}

private struct PlaybackCover {
    let image: UIImage
    let tint: Color?
}

private struct PlaybackCoverReader<Content: View>: View {
    private struct Request: Equatable {
        let entryID: UUID?
        let presentation: PlaybackPresentationKey
        let catalogURL: URL?
    }

    private struct Result {
        let request: Request
        let cover: PlaybackCover?
    }

    @EnvironmentObject private var localMusic: LocalMusic
    @EnvironmentObject private var downloads: OfflineDownloads
    let track: Track
    let entryID: UUID?
    var allowsNetwork = false
    var catalogArtwork = false
    var extractsTint = false
    var active = true
    var autoMatch = false
    var selected: Data? = nil
    var selectionVersion: UUID? = nil
    @ViewBuilder var content: (PlaybackCover?, Bool) -> Content
    @State private var result: Result?

    var body: some View {
        let key = PlaybackPresentationKey(trackID: track.id, offlineOnly: !allowsNetwork,
                                          downloaded: downloads.item(for: track)?.available == true,
                                          version: track.isLocal ? localMusic.presentationVersions[track.id] : downloads.presentationVersions[track.id],
                                          autoMatch: autoMatch, selection: selectionVersion)
        let url = catalogArtwork && !key.downloaded ? Self.catalogURL(for: track) : nil
        let request = Request(entryID: entryID, presentation: key, catalogURL: url)
        let loaded = result?.request == request ? result : nil
        // 先按请求匹配封面和底色，避免快速切歌时闪现上一首。
        content(loaded?.cover, loaded != nil)
            .task(id: active ? request : nil) {
                guard active, !Task.isCancelled, result?.request != request else { return }
                result = nil
                // 迷你栏只使用本地或已下载封面；歌词页不主动补取封面。
                guard !track.isRadio else { return }
                let data: Data?
                if track.isLocal || key.downloaded || allowsNetwork {
                    let presentation = PlaybackSongPresentation(local: localMusic.files, downloads: downloads.files)
                    data = try? await presentation.artwork(for: track, offlineOnly: key.offlineOnly, autoMatch: autoMatch, selected: selected)
                } else if let url = request.catalogURL {
                    // 搜索行只读当前目录携带的封面，不额外查询歌曲资料或跨平台匹配。
                    data = try? await CatalogThumbnail.transport.read(URLRequest(url: url, timeoutInterval: 12), image: true,
                                                                       failure: "无法读取目录封面。")
                } else {
                    return
                }
                guard !Task.isCancelled else { return }
                let cover = data.flatMap { SongArtworkImage.thumbnail($0) }.map { value in
                    let image = UIImage(cgImage: value)
                    return PlaybackCover(image: image, tint: extractsTint ? PlayerPalette.sampleTint(from: image) : nil)
                }
                result = Result(request: request, cover: cover)
            }
    }

    private static func catalogURL(for track: Track) -> URL? {
        guard let platform = MusicPlatform(rawValue: track.source), let raw = track.sourceData?.meta.picUrl else { return nil }
        switch platform {
        case .netease: return NeteasePresentation.coverURL(raw)
        case .qq: return QQCatalog.coverURL(raw)
        case .kuwo, .kugou: return KugouKuwoCatalog.coverURL(raw, platform: platform)
        case .qishui: return QishuiCatalog.coverURL(raw)
        }
    }
}

private enum CatalogThumbnail {
    static let transport = SongPresentationTransport(session: Web.session(allowsRedirects: false, resourceTimeout: 12))
}

struct TrackThumbnail: View {
    let track: Track
    var edge: CGFloat = 46
    var radius: CGFloat = 9
    var catalogArtwork = false

    var body: some View {
        PlaybackCoverReader(track: track, entryID: nil, catalogArtwork: catalogArtwork) { cover, _ in
            PlaybackArtwork(track: track, image: cover?.image, cornerRadius: radius)
                .frame(width: edge, height: edge)
        }
    }
}

private struct PlaybackArtwork: View {
    let track: Track
    let image: UIImage?
    let cornerRadius: CGFloat

    var body: some View {
        GeometryReader { area in
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: area.size.width, height: area.size.height)
            } else {
                let edge = min(area.size.width, area.size.height)
                ZStack {
                    LinearGradient(colors: PlayerPalette.colors(for: track),
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    ForEach(0..<3) { ring in
                        let diameter = edge * (0.46 + 0.20 * CGFloat(ring))
                        Circle().strokeBorder(.white.opacity(0.13), lineWidth: 1)
                            .frame(width: diameter, height: diameter)
                            .offset(x: edge * 0.15, y: -edge * 0.10)
                    }
                    Image(systemName: placeholderSymbol)
                        .font(.system(size: max(16, edge * 0.20), weight: .medium))
                        .foregroundStyle(.white)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }

    private var placeholderSymbol: String {
        if track.isRadio { return "radio" }
        if track.source != "demo" { return "music.note" }
        return track.sourceId == "dawn" ? "sun.horizon.fill" : "moon.stars.fill"
    }
}

private struct PlaybackAtmosphere: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let cover: PlaybackCover?
    let track: Track

    var body: some View {
        ZStack {
            AnheTheme.playerBase
            if !reduceTransparency, contrast == .standard {
                GeometryReader { area in
                    if let image = cover?.image {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: area.size.width, height: area.size.height)
                            .clipped()
                            .scaleEffect(1.15)
                            .blur(radius: 50)
                            .frame(width: area.size.width, height: area.size.height)
                            .clipped()
                    }
                }
                let tint = cover?.tint ?? PlayerPalette.colors(for: track).first ?? AnheTheme.accent
                RadialGradient(colors: [tint.opacity(0.80), .clear], center: .topTrailing, startRadius: 4, endRadius: 580)
                LinearGradient(colors: [.black.opacity(0.60), AnheTheme.playerBase.opacity(0.90)], startPoint: .top, endPoint: .bottom)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

private struct PlaybackLyrics: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var localMusic: LocalMusic
    @EnvironmentObject private var downloads: OfflineDownloads
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    let track: Track
    let entryID: UUID
    let offlineOnly: Bool
    let autoMatch: Bool
    let selected: SongLyrics?
    let selectionVersion: UUID?
    let openMatch: (() -> Void)?
    @State private var lyrics: SongLyrics?
    @State private var loading = true
    @State private var failed = false
    @State private var offlineLyrics = false
    @State private var retry = 0

    var body: some View {
        let key = PlaybackPresentationKey(trackID: track.id, offlineOnly: offlineOnly,
                                          downloaded: downloads.item(for: track)?.available == true,
                                          version: track.isLocal ? localMusic.presentationVersions[track.id] : downloads.presentationVersions[track.id],
                                          retry: retry, autoMatch: autoMatch, selection: selectionVersion)
        Group {
            if loading { ProgressView("正在加载歌词…") }
            else if failed {
                VStack(spacing: 10) {
                    Text("暂时无法加载歌词").foregroundStyle(.secondary)
                    Button("重试") { loading = true; retry += 1 }
                    if let openMatch { Button("查找歌词", action: openMatch) }
                }
                .tint(AnheTheme.accent)
            } else if let lyrics {
                switch lyrics {
                case .timed(let lines): syncedLines(lines, active: lyrics.activeIndex(at: player.elapsed))
                case .plain(let text):
                    ScrollView {
                        Text(text).font(.title2.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Label(offlineLyrics ? "暂无离线歌词" : "暂无歌词", systemImage: "quote.bubble").foregroundStyle(.secondary)
                    if let openMatch { Button("查找歌词", action: openMatch).tint(AnheTheme.accent) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: key) {
            guard !Task.isCancelled else { return }
            loading = true; lyrics = nil; failed = false
            do {
                let presentation = PlaybackSongPresentation(local: localMusic.files, downloads: downloads.files)
                let result = try await presentation.lyrics(for: track, offlineOnly: offlineOnly, autoMatch: autoMatch, selected: selected)
                guard !Task.isCancelled else { return }
                lyrics = result.lyrics; offlineLyrics = result.isOffline; loading = false
            } catch {
                guard !Task.isCancelled else { return }
                failed = true; loading = false
            }
        }
    }

    private func syncedLines(_ lines: [SongLyrics.Line], active: Int?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(lines.indices, id: \.self) { position in
                        Button { player.seek(to: lines[position].seconds, entryID: entryID) } label: {
                            Text(lines[position].text)
                                .font(.title2.weight(position == active ? .bold : .semibold))
                                .foregroundStyle(.white.opacity(position == active ? 1 : (contrast == .increased ? 0.86 : 0.56)))
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!player.canSeek)
                        .accessibilityAddTraits(position == active ? .isSelected : [])
                        .id(position)
                    }
                }
                .padding(.vertical, 10)
            }
            .onAppear { if let active { proxy.scrollTo(active, anchor: .center) } }
            .onChange(of: active) { position in
                guard let position else { proxy.scrollTo(0, anchor: .top); return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo(position, anchor: .center) }
            }
        }
    }
}

private enum PlayerPalette {
    private static let shades: [[Color]] = [
        [AnheTheme.color(0xA24963), AnheTheme.color(0x352039)],
        [AnheTheme.color(0x5858A5), AnheTheme.color(0x252545)],
        [AnheTheme.color(0x34857D), AnheTheme.color(0x193441)],
        [AnheTheme.color(0x9D5D3F), AnheTheme.color(0x3E242A)]
    ]

    static func colors(for track: Track) -> [Color] {
        if track.isRadio { return shades[3] }
        if track.source == "demo" { return track.sourceId == "dawn" ? shades[2] : shades[0] }
        let index = track.id.utf8.reduce(0) { ($0 &* 31) &+ Int($1) } & (shades.count - 1)
        return shades[index]
    }

    static func sampleTint(from image: UIImage) -> Color? {
        guard let source = image.cgImage, max(source.width, source.height) <= 640,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let side = 12
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        return pixels.withUnsafeMutableBytes { bytes in
            let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            guard let sample = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                         bytesPerRow: side * 4, space: space, bitmapInfo: format) else { return nil }
            sample.interpolationQuality = .medium
            sample.draw(source, in: CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))
            var red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0
            for index in stride(from: 0, to: bytes.count, by: 4) {
                red += Double(bytes[index]); green += Double(bytes[index + 1]); blue += Double(bytes[index + 2])
                alpha += Double(bytes[index + 3])
            }
            // 采样值是预乘 RGBA；剔除近乎透明及灰度的图，固定遮罩负责保证控件可读性。
            guard alpha > Double(side * side * 255) * 0.1 else { return nil }
            red /= alpha; green /= alpha; blue /= alpha
            guard max(red, green, blue) - min(red, green, blue) >= 0.06 else { return nil }
            let gray = red * 0.2126 + green * 0.7152 + blue * 0.0722
            return Color(.sRGB, red: (red + gray) / 2, green: (green + gray) / 2, blue: (blue + gray) / 2, opacity: 1)
        }
    }
}

func clockText(_ seconds: Double) -> String {
    let value = Int(max(0, seconds))
    return String(format: "%d:%02d", value / 60, value % 60)
}

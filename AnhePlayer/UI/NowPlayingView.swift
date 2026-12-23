import SwiftUI
import UIKit

enum LyricsFontSize {
    static let preferenceKey = "player-lyrics-font-size"
    static let defaultValue = 22
    static let range = 14...44

    static func clamped(_ value: Int) -> Int { min(range.upperBound, max(range.lowerBound, value)) }
}

enum LyricsLineSpacing {
    static let preferenceKey = "player-lyrics-line-spacing"
    static let defaultValue = 8
    static let range = 2...24
    static func clamped(_ value: Int) -> Int { min(range.upperBound, max(range.lowerBound, value)) }
}

struct LyricsLineSpacingControl: View {
    @Binding var spacing: Int

    var body: some View {
        let current = LyricsLineSpacing.clamped(spacing)
        HStack(spacing: 8) {
            Text("歌词行距")
                .font(AnheTypography.sub.weight(.medium))
                .foregroundStyle(AnheTheme.text)
            Spacer(minLength: 4)
            step(-2, symbol: "minus", label: "减小歌词行距", current: current)
            Text("\(current)")
                .font(AnheTypography.sub.weight(.semibold).monospacedDigit())
                .foregroundStyle(AnheTheme.text)
                .frame(minWidth: 32)
                .multilineTextAlignment(.center)
                .accessibilityLabel("歌词行距 \(current)")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: spacing = LyricsLineSpacing.clamped(current + 2)
                    case .decrement: spacing = LyricsLineSpacing.clamped(current - 2)
                    @unknown default: break
                    }
                }
            step(2, symbol: "plus", label: "增大歌词行距", current: current)
        }
        .frame(minHeight: AppLayout.controlHeight)
    }

    private func step(_ amount: Int, symbol: String, label: String, current: Int) -> some View {
        let next = LyricsLineSpacing.clamped(current + amount)
        return Button { spacing = next } label: {
            Image(systemName: symbol).font(.subheadline.weight(.semibold))
                .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(AnheIconButtonStyle()).accessibilityLabel(label).disabled(next == current)
    }
}

struct LyricsFontSizeControl: View {
    @Binding var size: Int

    var body: some View {
        let current = LyricsFontSize.clamped(size)
        HStack(spacing: 8) {
            Text("歌词字号")
                .font(AnheTypography.sub.weight(.medium))
                .foregroundStyle(AnheTheme.text)
            Spacer(minLength: 4)
            step(-2, symbol: "minus", label: "减小歌词字号", current: current)
            Text("\(current)")
                .font(AnheTypography.sub.weight(.semibold).monospacedDigit())
                .foregroundStyle(AnheTheme.text)
                .frame(minWidth: 32)
                .multilineTextAlignment(.center)
                .accessibilityLabel("歌词字号 \(current) 点")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: size = LyricsFontSize.clamped(current + 2)
                    case .decrement: size = LyricsFontSize.clamped(current - 2)
                    @unknown default: break
                    }
                }
            step(2, symbol: "plus", label: "增大歌词字号", current: current)
        }
        .frame(minHeight: AppLayout.controlHeight)
    }

    private func step(_ amount: Int, symbol: String, label: String, current: Int) -> some View {
        let next = LyricsFontSize.clamped(current + amount)
        return Button { size = next } label: {
            Image(systemName: symbol).font(.subheadline.weight(.semibold))
                .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(AnheIconButtonStyle()).accessibilityLabel(label).disabled(next == current)
    }
}

struct PlayerBar: View {
    @EnvironmentObject private var player: Player
    let track: Track
    let open: () -> Void

    var body: some View {
        PlaybackCoverReader(track: track, entryID: player.currentEntry?.id) { cover, _ in
            bar(cover?.image)
        }
    }

    private func bar(_ image: UIImage?) -> some View {
        GeometryReader { area in
            HStack(spacing: 4) {
                Button(action: open) {
                    HStack(spacing: 10) {
                        PlaybackArtwork(track: track, image: image, cornerRadius: AnheShape.thumb)
                            .frame(width: AppLayout.thumbnail, height: AppLayout.thumbnail)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title).font(AnheTypography.main.weight(.semibold))
                                .foregroundStyle(AnheTheme.text).lineLimit(1)
                            Text(player.problem ?? playbackSubtitle(track)).font(AnheTypography.sub)
                                .foregroundStyle(player.problem == nil ? AnheTheme.subText : AnheTheme.danger).lineLimit(1)
                        }
                    }
                    .padding(.leading, 8).padding(.trailing, 4)
                    .frame(maxWidth: .infinity, minHeight: AppLayout.miniPlayerHeight, alignment: .leading)
                    .contentShape(RoundedRectangle(cornerRadius: AnheShape.medium, style: .continuous))
                }
                .buttonStyle(PlaybackContentButtonStyle())
                .accessibilityHint("展开正在播放页面")
                // 展开手势只属于封面和文字区域，不让播放按钮同时触发展开。
                .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
                    if value.translation.height < -40, abs(value.translation.height) > abs(value.translation.width) { open() }
                })
                if area.size.width >= 560 {
                    PlayerControl(symbol: "backward.end.fill", label: "上一首", emphasis: .compact) { player.skip(-1) }
                        .disabled(!player.canGoBack)
                }
                PlayerControl(symbol: player.finished ? "arrow.counterclockwise" : player.wantsPlay ? "pause.fill" : "play.fill",
                              label: player.wantsPlay ? "暂停" : "播放或重试", emphasis: .compact, highlighted: true, action: player.toggle)
                PlayerControl(symbol: "forward.end.fill", label: track.isRadio ? "下一个电台" : "下一首", emphasis: .compact) { player.skip(1) }
                    .disabled(!player.canGoForward)
            }
            .padding(.trailing, 8)
            .overlay(alignment: .bottomLeading) {
                if !track.isRadio, player.duration > 0 {
                    ZStack(alignment: .leading) {
                        Rectangle().fill(AnheTheme.trackInactive)
                            .frame(width: area.size.width, height: 2.5)
                        Capsule().fill(AnheTheme.accent)
                            .frame(width: min(area.size.width, max(0, area.size.width * min(1, max(0, player.elapsed / player.duration)))), height: 2.5)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
        .frame(height: AppLayout.miniPlayerHeight)
        .clipShape(RoundedRectangle(cornerRadius: AnheShape.medium, style: .continuous))
        .anheFloatingSurface(radius: AnheShape.medium)
        .padding(.horizontal, 12)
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
    @EnvironmentObject private var localMusic: LocalMusic
    @EnvironmentObject private var playlists: LocalPlaylists
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SongMetadataMatcher.Kind.lyrics.preferenceKey) private var autoLyrics = false
    @AppStorage(SongMetadataMatcher.Kind.artwork.preferenceKey) private var autoArtwork = false
    @AppStorage("player-show-lyrics") private var showLyrics = false
    @AppStorage(LyricsFontSize.preferenceKey) private var lyricsFontSize = LyricsFontSize.defaultValue
    @AppStorage(LyricsLineSpacing.preferenceKey) private var lyricsLineSpacing = LyricsLineSpacing.defaultValue
    @StateObject private var lyricsState = PlaybackLyricsState()
    @ScaledMetric(relativeTo: .title2) private var fullLyricsBaseSize: CGFloat = 22
    @ScaledMetric(relativeTo: .subheadline) private var previewLyricsBaseSize: CGFloat = 18
    @State private var draftPosition: Double?
    @State private var showQueue = false
    @State private var showAudioEffects = false
    @State private var showPlaybackLog = false
    @State private var matchRequest: MatchRequest?
    @State private var lyricsChoice: Chosen<SongLyrics>?
    @State private var artworkChoice: Chosen<Data>?
    @State private var playlistName = ""
    @State private var playlistTrack: Track?
    @State private var showCreatePlaylist = false
    @State private var removeLocalCopy: Track?

    private var lyricsScale: CGFloat {
        CGFloat(LyricsFontSize.clamped(lyricsFontSize)) / CGFloat(LyricsFontSize.defaultValue)
    }

    private var previewLyricsSize: CGFloat { previewLyricsBaseSize * lyricsScale }
    private var previewHeight: CGFloat { max(54, ceil(previewLyricsSize * 1.28) * 3 + CGFloat(LyricsLineSpacing.clamped(lyricsLineSpacing)) * 2) }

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
        .sheet(isPresented: $showPlaybackLog) {
            NavigationStack {
                PlaybackLogView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { PlayerSheetCloseButton { showPlaybackLog = false } } }
            }
            .preferredColorScheme(.dark)
            .environment(\.colorScheme, .dark)
            .tint(AnheTheme.accent)
            .anheSheetStyle(detents: [.medium, .large])
        }
        .sheet(item: $matchRequest) { request in
            SongMatchPicker(track: request.track, kind: request.kind) { material in
                guard canMatch, player.currentEntry?.id == request.entryID else { return }
                switch material {
                case .lyrics(let value): lyricsChoice = Chosen(entryID: request.entryID, value: value)
                case .artwork(let value): artworkChoice = Chosen(entryID: request.entryID, value: value)
                }
            }
            .preferredColorScheme(.dark)
            .environment(\.colorScheme, .dark)
            .tint(AnheTheme.accent)
            .anheSheetStyle(detents: [.medium, .large])
        }
        .onChange(of: player.currentEntry?.id) { _ in clearMatch() }
        .onChange(of: canMatch) { enabled in if !enabled { clearMatch() } }
        .songBrowsing()
        .downloadQualitySheet()
        .alert("新建歌单", isPresented: $showCreatePlaylist) {
            TextField("歌单名称", text: $playlistName)
            Button("创建") { playlists.create(playlistName, with: playlistTrack); playlistTrack = nil }
            Button("取消", role: .cancel) { playlistTrack = nil }
        }
        .confirmationDialog("移除应用副本？", isPresented: Binding(
            get: { removeLocalCopy != nil }, set: { if !$0 { removeLocalCopy = nil } }
        ), titleVisibility: .visible, presenting: removeLocalCopy) { track in
            Button("移除副本", role: .destructive) { localMusic.removeCopies([track], player: player) }
            Button("取消", role: .cancel) {}
        } message: { track in
            Text("仅移除《\(track.title)》的应用副本和队列项，不删除「文件」里的原件，也保留收藏、歌单和历史记录。")
        }
    }

    private func clearMatch() {
        matchRequest = nil; lyricsChoice = nil; artworkChoice = nil; draftPosition = nil
    }

    private func openMatch(_ kind: SongMetadataMatcher.Kind, _ entry: Player.QueueEntry) {
        guard canMatch, player.currentEntry?.id == entry.id else { return }
        matchRequest = MatchRequest(entryID: entry.id, track: entry.track, kind: kind)
    }

    private func playbackPage(_ entry: Player.QueueEntry, in size: CGSize) -> some View {
        let track = entry.track
        let supportsLyrics = SongMetadataMatcher.supports(track)
        let lyricsSelection = canMatch && lyricsChoice?.entryID == entry.id ? lyricsChoice : nil
        let coverSelection = canMatch && artworkChoice?.entryID == entry.id ? artworkChoice : nil
        let key = PlaybackLyricsRequest(entryID: entry.id, presentation: PlaybackPresentationKey(
            trackID: track.id, offlineOnly: player.offlineOnly,
            downloaded: downloads.item(for: track)?.available == true,
            version: track.isLocal ? localMusic.presentationVersions[track.id] : downloads.presentationVersions[track.id],
            retry: lyricsState.retry, autoMatch: autoLyrics && canMatch, selection: lyricsSelection?.revision))
        return PlaybackCoverReader(track: track, entryID: entry.id, allowsNetwork: !player.offlineOnly,
                                   extractsTint: true, active: !showLyrics || !supportsLyrics, autoMatch: autoArtwork && canMatch,
                                   selected: coverSelection?.value, selectionVersion: coverSelection?.revision) { cover, resolved in
            ViewThatFits(in: .vertical) {
                playerLayout(entry, size: size, cover: cover, resolved: resolved, supportsLyrics: supportsLyrics)
                ScrollView {
                    let height = max(size.height, max(720, previewHeight + 470))
                    playerLayout(entry, size: CGSize(width: size.width, height: height),
                                 cover: cover, resolved: resolved, supportsLyrics: supportsLyrics)
                        .frame(minHeight: height)
                }
            }
            .background { PlaybackAtmosphere(cover: cover, track: track) }
        }
        .task(id: key) {
            guard supportsLyrics else { lyricsState.clear(); return }
            let presentation = PlaybackSongPresentation(local: localMusic.files, downloads: downloads.files)
            await lyricsState.load(track: track, entryID: entry.id, presentation: presentation,
                                   offlineOnly: player.offlineOnly, autoMatch: autoLyrics && canMatch, selected: lyricsSelection?.value)
            guard !Task.isCancelled, lyricsState.entryID == entry.id, let loaded = lyricsState.lyrics else { return }
            player.setBluetoothLyrics(loaded, for: entry.id)
        }
        .sheet(isPresented: $showQueue) {
            NavigationStack {
                QueueView()
            }
            // iOS 16 的弹窗需独立同步原生容器与 SwiftUI 外观，避免白字落在浅色列表上。
            .preferredColorScheme(.dark)
            .environment(\.colorScheme, .dark)
            .tint(AnheTheme.accent)
            .anheSheetStyle(detents: [.medium, .large])
        }
        .sheet(isPresented: $showAudioEffects) {
            NavigationStack {
                AudioEffectsView(effects: player.effects)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { PlayerSheetCloseButton { showAudioEffects = false } } }
            }
            .preferredColorScheme(.dark)
            .environment(\.colorScheme, .dark)
            .tint(AnheTheme.accent)
            .anheSheetStyle(detents: [.medium, .large])
        }
    }

    private func playerLayout(_ entry: Player.QueueEntry, size: CGSize, cover: PlaybackCover?, resolved: Bool, supportsLyrics: Bool) -> some View {
        let compact = size.height < 650
        let headerTop = compact ? 12.0 : AppLayout.playerHeaderTop
        let reserved = headerTop + 64 + AppLayout.progressHeight + 72 + 15 + AppLayout.toolbarHeight + 10
        let pageHeight = max(150, size.height - reserved)
        let shownPreviewHeight = min(previewHeight, max(54, pageHeight * 0.54))
        let shownPreviewSize = min(previewLyricsSize, max(14, floor((shownPreviewHeight - CGFloat(LyricsLineSpacing.clamped(lyricsLineSpacing)) * 2) / (3 * 1.28))))
        let coverEdge = max(1, min(size.width - AppLayout.playerInset * 2, pageHeight - shownPreviewHeight - AppLayout.coverGap))
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                PlayerSongHeading(track: entry.track)
                favoriteButton(entry.track)
            }
            .frame(minHeight: 64)
            .padding(.leading, AppLayout.playerInset).padding(.trailing, 16)
            .padding(.top, headerTop)
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
                if value.translation.height > 60, value.translation.height > abs(value.translation.width) { dismiss() }
            })
            TabView(selection: Binding(get: { showLyrics && supportsLyrics }, set: { showLyrics = $0 })) {
                VStack(spacing: AppLayout.coverGap) {
                    Button { if supportsLyrics { showLyrics = true } } label: {
                        PlaybackArtwork(track: entry.track, image: cover?.image, cornerRadius: AnheShape.medium)
                            .frame(width: coverEdge, height: coverEdge)
                    }
                    .buttonStyle(PlaybackContentButtonStyle(dimsWhenDisabled: false))
                    .disabled(!supportsLyrics)
                    .accessibilityLabel(supportsLyrics ? "封面，轻点查看歌词" : "播放封面")
                    if supportsLyrics {
                        Button { showLyrics = true } label: {
                            PlaybackLyrics(entryID: entry.id, state: lyricsState, preview: true,
                                            position: draftPosition ?? player.elapsed, textSize: shownPreviewSize, openMatch: nil)
                                .frame(width: max(coverEdge, size.width - AppLayout.playerInset * 2), height: shownPreviewHeight)
                        }.buttonStyle(PlaybackContentButtonStyle()).accessibilityLabel("歌词预览，轻点查看完整歌词")
                    } else {
                        Text(entry.track.isRadio ? "电台直播" : "暂无歌词")
                            .font(.subheadline).foregroundStyle(.secondary).frame(height: shownPreviewHeight)
                    }
                }
                .padding(.top, max(0, (pageHeight - coverEdge - AppLayout.coverGap - shownPreviewHeight) * 0.67))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .simultaneousGesture(DragGesture(minimumDistance: 25).onEnded { value in
                    if value.translation.height > 80, value.translation.height > abs(value.translation.width) { dismiss() }
                })
                .tag(false)
                if supportsLyrics {
                    VStack(spacing: 8) {
                        PlaybackLyrics(entryID: entry.id, state: lyricsState, position: draftPosition ?? player.elapsed,
                                       textSize: fullLyricsBaseSize * lyricsScale,
                                       openMatch: canMatch ? { openMatch(.lyrics, entry) } : nil)
                            .id(entry.id)
                        VStack(spacing: 2) {
                            HStack(spacing: 4) {
                                if canMatch, lyricsState.lyrics != nil {
                                    Button { openMatch(.lyrics, entry) } label: {
                                        Image(systemName: "magnifyingglass")
                                            .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                                    }
                                    .buttonStyle(AnheIconButtonStyle())
                                    .accessibilityLabel("查找其他歌词")
                                }
                                LyricsFontSizeControl(size: $lyricsFontSize)
                            }
                            LyricsLineSpacingControl(spacing: $lyricsLineSpacing)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous))
                    }
                    .padding(.horizontal, AppLayout.playerInset)
                    .tag(true)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: pageHeight)
            if entry.track.isRadio {
                Label(player.problem ?? "正在收听直播", systemImage: "dot.radiowaves.left.and.right")
                    .font(AnheTypography.sub.weight(.medium))
                    .foregroundStyle(player.problem == nil ? Color.white : AnheTheme.danger)
                    .frame(height: AppLayout.progressHeight).padding(.horizontal, AppLayout.playerInset)
            } else {
                PlaybackTimeline(entryID: entry.id, draft: $draftPosition)
                    .id(entry.id)
                    .frame(height: AppLayout.progressHeight).padding(.horizontal, AppLayout.playerInset)
            }
            transport.frame(height: 72)
            Spacer().frame(height: 15)
            playbackOptions(entry, canFindArtwork: resolved && cover == nil && canMatch)
                .frame(height: AppLayout.toolbarHeight).padding(.horizontal, 17)
            Spacer().frame(height: 10)
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) {
            if let problem = player.problem ?? (entry.track.isRadio ? favorites.problem : (entry.track.isLocal ? localMusic.problem ?? listening.problem : listening.problem)) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(problem)
                        .font(AnheTypography.sub)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(AnheTheme.danger)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(AnheTheme.dangerSurface, in: RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous)
                        .stroke(AnheTheme.danger.opacity(0.28), lineWidth: 0.5)
                }
                .padding(.horizontal, AppLayout.playerInset).padding(.bottom, 58)
            }
        }
    }

    private var playerHeader: some View {
        Button { dismiss() } label: {
            Image(systemName: "chevron.down").frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
        }
        .buttonStyle(AnheIconButtonStyle()).accessibilityLabel("收起播放器")
    }

    @ViewBuilder private func favoriteButton(_ track: Track) -> some View {
        if track.isRadio, let station = player.currentRadioStation {
            let favorite = favorites.contains(station.id, global: station.isGlobal)
            PlayerControl(symbol: favorite ? "star.fill" : "star", label: favorite ? "取消收藏电台" : "收藏电台",
                          emphasis: .header, highlighted: favorite) { favorites.toggle(station) }
        } else {
            let favorite = listening.isFavorite(track)
            PlayerControl(symbol: favorite ? "heart.fill" : "heart", label: favorite ? "取消收藏" : "收藏歌曲",
                          emphasis: .header, highlighted: favorite) { listening.toggleFavorite(track) }
                .disabled(track.source == "demo")
        }
    }

    private var transport: some View {
        HStack(spacing: 20) {
            PlayerControl(symbol: "backward.end.fill", label: player.isRadio ? "上一个电台" : "上一首") { player.skip(-1) }
                .disabled(!player.canGoBack)
            PlayerControl(symbol: player.finished ? "arrow.counterclockwise" : player.wantsPlay ? "pause.fill" : "play.fill",
                          label: player.wantsPlay ? "暂停" : "播放或重试", emphasis: .featured, action: player.toggle)
            PlayerControl(symbol: "forward.end.fill", label: player.isRadio ? "下一个电台" : "下一首") { player.skip(1) }
                .disabled(!player.canGoForward)
        }
        .frame(maxWidth: .infinity)
    }

    private func playbackOptions(_ entry: Player.QueueEntry, canFindArtwork: Bool) -> some View {
        HStack(spacing: 0) {
            if !player.isRadio {
                Button {
                    let modes = PlaybackMode.allCases
                    if let index = modes.firstIndex(of: player.mode) { player.setMode(modes[(index + 1) % modes.count]) }
                } label: { Image(systemName: player.mode.symbol).frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight) }
                    .buttonStyle(AnheIconButtonStyle())
                    .accessibilityLabel("播放模式：\(player.mode.title)，轻点切换").frame(maxWidth: .infinity)
            } else {
                Button {
                    player.leaveRadio()
                    if player.current == nil { dismiss() }
                } label: { Image(systemName: "arrow.uturn.backward").frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight) }
                    .buttonStyle(AnheIconButtonStyle())
                    .accessibilityLabel("返回音乐队列").frame(maxWidth: .infinity)
            }
            SleepTimerMenu().frame(maxWidth: .infinity)
            Button { showAudioEffects = true } label: {
                Image(systemName: "slider.vertical.3").frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
            }.buttonStyle(AnheIconButtonStyle()).accessibilityLabel("音效").frame(maxWidth: .infinity)
            Button {
                AppDiagnostics.shared.record(.player, .queueOpen, count: player.queue.count, index: player.index)
                showQueue = true
            } label: { Image(systemName: "list.bullet").frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight) }
                .buttonStyle(AnheIconButtonStyle())
                .accessibilityLabel(player.isRadio ? "电台队列" : "播放队列").frame(maxWidth: .infinity)
            Menu {
                if !entry.track.isRadio {
                    TrackActions(track: entry.track) { track in
                        playlistName = ""; playlistTrack = track; showCreatePlaylist = true
                    }
                    Button(showLyrics ? "显示封面" : "显示歌词") { showLyrics.toggle() }
                        .disabled(!SongMetadataMatcher.supports(entry.track))
                    Menu("歌词行距") {
                        ForEach(Array(stride(from: 2, through: 24, by: 2)), id: \.self) { spacing in
                            Button { lyricsLineSpacing = spacing } label: {
                                if LyricsLineSpacing.clamped(lyricsLineSpacing) == spacing { Label("\(spacing)", systemImage: "checkmark") }
                                else { Text("\(spacing)") }
                            }
                        }
                    }
                    Button { showPlaybackLog = true } label: { Label("播放日志", systemImage: "point.3.connected.trianglepath.dotted") }
                    if canFindArtwork { Button("查找封面") { openMatch(.artwork, entry) } }
                    if entry.track.isLocal, localMusic.songs.contains(where: { $0.track.id == entry.track.id }) {
                        Button(role: .destructive) { removeLocalCopy = entry.track } label: {
                            Label("移除应用副本", systemImage: "trash")
                        }.disabled(localMusic.busy)
                    }
                }
                Divider()
                Button("收起播放器") { dismiss() }
            } label: { Image(systemName: "ellipsis").frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight) }
                .buttonStyle(AnheIconButtonStyle())
                .accessibilityLabel("更多操作").frame(maxWidth: .infinity)
        }
    }

}

private struct PlayerSongHeading: View {
    @EnvironmentObject private var localMusic: LocalMusic
    @EnvironmentObject private var player: Player
    @Environment(\.openSongPage) private var open
    let track: Track

    var body: some View {
        let details = SongDetails(track: track, localSongs: localMusic.songs)
        VStack(alignment: .leading, spacing: 3) {
            Button {
                if let target = details.albumTarget { open?(SongPage(.browse(target))) }
            } label: {
                Text(details.title).font(AnheTypography.title).lineLimit(1).foregroundStyle(AnheTheme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(PlaybackContentButtonStyle()).disabled(details.albumTarget == nil)
            if details.artists.count > 1 {
                Menu {
                    ForEach(details.artists, id: \.self) { name in
                        if let target = details.artistTarget(name) { Button(name) { open?(SongPage(.browse(target))) } }
                    }
                    } label: { artistLabel(details.artist) }
                    .buttonStyle(PlaybackContentButtonStyle())
            } else {
                Button {
                    if let name = details.artists.first, let target = details.artistTarget(name) { open?(SongPage(.browse(target))) }
                } label: { artistLabel(details.artist) }
                    .buttonStyle(PlaybackContentButtonStyle())
                    .disabled(details.artists.first.flatMap { details.artistTarget($0) } == nil)
            }
            if player.loading { Text(track.isRadio ? "正在连接电台…" : "正在准备播放…").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func artistLabel(_ artist: String) -> some View {
        Text(artist.isEmpty ? "未知歌手" : artist).font(AnheTypography.sub).lineLimit(1)
            .foregroundStyle(AnheTheme.subText).frame(maxWidth: .infinity, alignment: .leading)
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
        .buttonStyle(AnheIconButtonStyle())
        .accessibilityLabel("播放模式")
        .accessibilityValue(player.mode.title)
    }
}

private struct SleepTimerMenu: View {
    @EnvironmentObject private var player: Player
    @State private var showChoices = false
    private let minutes = [1, 10, 15, 30, 45, 60, 90]

    var body: some View {
        Button {
            if player.sleepTimer != nil { player.cancelSleepTimer() }
            else { showChoices = true }
        } label: {
            Image(systemName: player.sleepTimer == nil ? "timer" : "timer.circle.fill")
                .foregroundStyle(player.sleepTimer == nil ? Color.primary : AnheTheme.accent)
                .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
        }
        .buttonStyle(AnheIconButtonStyle())
        .accessibilityLabel(player.sleepTimer == nil ? "睡眠定时" : "取消睡眠定时")
        .confirmationDialog("睡眠定时", isPresented: $showChoices, titleVisibility: .visible) { choices }
        .contextMenu { choices }
    }

    @ViewBuilder private var choices: some View {
        if !player.isRadio {
            Button { player.sleepAfterCurrentTrack() } label: { Label("播完当前歌曲", systemImage: "music.note") }
                .disabled(!player.canSleepAfterTrack)
        }
        ForEach(minutes, id: \.self) { value in
            Button("\(value) 分钟后暂停") { player.sleep(afterMinutes: value) }
        }
        if player.sleepTimer != nil { Button("取消定时", role: .destructive, action: player.cancelSleepTimer) }
    }
}

private struct PlaybackTimeline: View {
    @EnvironmentObject private var player: Player
    let entryID: UUID
    @State private var dragging = false
    @Binding var draft: Double?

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
                    Text(clockText(player.duration)).accessibilityLabel("总时长 \(clockText(player.duration))")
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

// 文字、封面和列表行保留自己的布局，只共享按压反馈，避免胶囊内边距改变固定高度。
struct PlaybackContentButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    var pressedScale: CGFloat = 0.985
    var dimsWhenDisabled = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!isEnabled && dimsWhenDisabled ? 0.4 : (configuration.isPressed ? 0.68 : 1))
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct PlayerSheetCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
        }
        .buttonStyle(AnheIconButtonStyle())
        .accessibilityLabel("关闭")
    }
}

private struct PlayerControl: View {
    enum Emphasis {
        case plain, compact, header, featured

        var size: CGFloat {
            switch self {
            case .featured: return 64
            case .plain: return 56
            case .compact, .header: return AppLayout.controlHeight
            }
        }

        var symbolSize: CGFloat {
            switch self {
            case .featured: return 28
            case .plain, .compact, .header: return 20
            }
        }
    }

    let symbol: String
    let label: String
    var emphasis: Emphasis = .plain
    var highlighted = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: emphasis.symbolSize, weight: .semibold))
                .foregroundStyle(emphasis == .featured ? AnheTheme.onAccent : (highlighted ? AnheTheme.accent : AnheTheme.text))
                .frame(width: emphasis.size, height: emphasis.size)
                .background(emphasis == .featured ? AnheTheme.accent : (highlighted ? AnheTheme.accentSurface : Color.clear), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(AnheIconButtonStyle())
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
                    // 搜索和在线队列只读当前目录携带的封面，不额外查询歌曲资料或跨平台匹配。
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
    var edge: CGFloat = AppLayout.thumbnail
    var radius: CGFloat = AnheShape.thumb
    var catalogArtwork = false

    var body: some View {
        PlaybackCoverReader(track: track, entryID: nil, catalogArtwork: catalogArtwork) { cover, _ in
            PlaybackArtwork(track: track, image: cover?.image, cornerRadius: radius)
                .frame(width: edge, height: edge)
        }
    }
}

private struct PlaybackArtwork: View {
    @Environment(\.displayScale) private var displayScale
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
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1 / max(displayScale, 1))
        }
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

@MainActor
private final class PlaybackLyricsState: ObservableObject {
    @Published private(set) var entryID: UUID?
    @Published private(set) var lyrics: SongLyrics?
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    @Published private(set) var offlineLyrics = false
    @Published var retry = 0

    func clear() { entryID = nil; lyrics = nil; loading = false; failed = false }

    func load(track: Track, entryID: UUID, presentation: PlaybackSongPresentation,
              offlineOnly: Bool, autoMatch: Bool, selected: SongLyrics?) async {
        guard !Task.isCancelled else { return }
        self.entryID = entryID
        lyrics = nil; loading = true; failed = false
        do {
            let result = try await presentation.lyrics(for: track, offlineOnly: offlineOnly, autoMatch: autoMatch, selected: selected)
            guard !Task.isCancelled, self.entryID == entryID else { return }
            lyrics = result.lyrics; offlineLyrics = result.isOffline; loading = false
        } catch {
            guard !Task.isCancelled, self.entryID == entryID else { return }
            failed = true; loading = false
        }
    }
}

private struct PlaybackLyricsRequest: Equatable {
    let entryID: UUID
    let presentation: PlaybackPresentationKey
}

private struct PlaybackLyrics: View {
    @EnvironmentObject private var player: Player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(LyricsLineSpacing.preferenceKey) private var lyricsLineSpacing = LyricsLineSpacing.defaultValue
    let entryID: UUID
    @ObservedObject var state: PlaybackLyricsState
    var preview = false
    let position: Double
    let textSize: CGFloat
    let openMatch: (() -> Void)?
    private var lineHeight: CGFloat { ceil(textSize * 1.28) }
    private var lineSpacing: CGFloat { CGFloat(LyricsLineSpacing.clamped(lyricsLineSpacing)) }

    var body: some View {
        Group {
            if preview {
                previewLines
            } else if state.loading || state.entryID != entryID {
                ProgressView("正在加载歌词…")
            } else if state.failed {
                VStack(spacing: 10) {
                    Text("暂时无法加载歌词").foregroundStyle(.secondary)
                    Button("重试") { state.retry += 1 }.buttonStyle(AnheButtonStyle(kind: .primary))
                    if let openMatch { Button("查找歌词", action: openMatch).buttonStyle(AnheButtonStyle(kind: .secondary)) }
                }.tint(AnheTheme.accent)
            } else if let lyrics = state.lyrics {
                switch lyrics {
                case .timed(let lines): syncedLines(lines, active: lyrics.activeIndex(at: position))
                case .plain(let text):
                    ScrollView {
                        Text(text).font(.system(size: textSize, weight: .semibold)).lineSpacing(lineSpacing)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 16)
                    }
                    .mask(lyricsEdgeFade)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(AnheTheme.subText)
                        .accessibilityHidden(true)
                    Text(state.offlineLyrics ? "暂无离线歌词" : "暂无歌词")
                        .font(AnheTypography.main)
                        .foregroundStyle(AnheTheme.subText)
                    if let openMatch { Button("查找歌词", action: openMatch).buttonStyle(AnheButtonStyle(kind: .secondary)) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var lyricsEdgeFade: some View {
        if contrast == .increased {
            Color.white
        } else {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .white, location: 0.08),
                    .init(color: .white, location: 0.92),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    @ViewBuilder private var previewLines: some View {
        if state.entryID != entryID || state.loading {
            Text("正在加载歌词…").font(.subheadline).foregroundStyle(.secondary)
        } else if let lyrics = state.lyrics {
            switch lyrics {
            case .timed(let lines):
                let active = lyrics.activeIndex(at: position) ?? 0
                GeometryReader { geometry in
                  VStack(spacing: min(lineSpacing, max(0, (geometry.size.height - lineHeight * 3) / 2))) {
                    ForEach(-1...1, id: \.self) { offset in
                        let index = active + offset
                        Text(lines.indices.contains(index) ? lines[index].text : " ")
                            .font(.system(size: textSize, weight: offset == 0 ? .semibold : .regular))
                            .foregroundStyle(.white.opacity(offset == 0 ? 1 : (contrast == .increased ? 0.86 : 0.55)))
                            .lineLimit(1).frame(height: lineHeight)
                    }
                  }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .plain(let text):
                Text(text.split(whereSeparator: \.isNewline).prefix(3).joined(separator: "\n"))
                    .font(.system(size: textSize)).lineSpacing(lineSpacing).lineLimit(3).multilineTextAlignment(.center)
            }
        } else {
            Text(state.failed ? "歌词暂不可用，轻点查看" : "暂无歌词，轻点查看")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func syncedLines(_ lines: [SongLyrics.Line], active: Int?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: lineSpacing) {
                    ForEach(lines.indices, id: \.self) { position in
                        Button { player.seek(to: lines[position].seconds, entryID: entryID) } label: {
                            Text(lines[position].text)
                                .font(.system(size: textSize, weight: position == active ? .bold : .semibold))
                                .foregroundStyle(.white.opacity(position == active ? 1 : (contrast == .increased ? 0.86 : 0.56)))
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PlaybackContentButtonStyle(pressedScale: 1))
                        .disabled(!player.canSeek)
                        .accessibilityAddTraits(position == active ? .isSelected : [])
                        .id(position)
                    }
                }
                .padding(.vertical, 16)
            }
            .mask(lyricsEdgeFade)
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

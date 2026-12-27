import SwiftUI
import UIKit

enum ImmersivePlayerSetting {
    static let preferenceKey = "player-immersive-layout"
    static let defaultValue = true
}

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
        PlaybackCoverReader(track: track, entryID: player.currentEntry?.id,
                            catalogArtwork: !player.offlineOnly) { cover, _ in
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
    @AppStorage(ImmersivePlayerSetting.preferenceKey) private var immersivePlayer = ImmersivePlayerSetting.defaultValue
    @AppStorage(LyricsFontSize.preferenceKey) private var lyricsFontSize = LyricsFontSize.defaultValue
    @AppStorage(LyricsLineSpacing.preferenceKey) private var lyricsLineSpacing = LyricsLineSpacing.defaultValue
    @StateObject private var lyricsState = PlaybackLyricsState()
    @ScaledMetric(relativeTo: .title2) private var fullLyricsBaseSize: CGFloat = 22
    @ScaledMetric(relativeTo: .subheadline) private var previewLyricsBaseSize: CGFloat = 18
    @State private var draftPosition: Double?
    @State private var showQueue = false
    @State private var showAudioEffects = false
    @State private var showPlaybackLog = false
    @State private var showLyricsSettings = false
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
                            HStack {
                                dismissButton
                                Spacer()
                            }
                            Spacer()
                            Label("暂无正在播放的歌曲", systemImage: "music.note")
                                .foregroundStyle(.secondary)
                            Spacer()
                        }.padding(.horizontal, 16)
                    }
                }
            }
            // 播放页自身无输入控件，忽略键盘安全区，避免从搜索页进入或上层弹窗收起第三方键盘时高度卡死。
            .ignoresSafeArea(.keyboard)
            .toolbar(.hidden, for: .navigationBar)
        }
        .ignoresSafeArea(.keyboard)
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
        .sheet(isPresented: $showLyricsSettings) {
            NavigationStack {
                LyricsAdjustmentSheet(
                    fontSize: $lyricsFontSize,
                    lineSpacing: $lyricsLineSpacing,
                    canFindLyrics: canMatch && player.currentEntry != nil,
                    onFindLyrics: {
                        showLyricsSettings = false
                        if let entry = player.currentEntry {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                openMatch(.lyrics, entry)
                            }
                        }
                    }
                )
                .toolbar { ToolbarItem(placement: .confirmationAction) { PlayerSheetCloseButton { showLyricsSettings = false } } }
            }
            .preferredColorScheme(.dark)
            .environment(\.colorScheme, .dark)
            .tint(AnheTheme.accent)
            .anheSheetStyle(detents: [.height(300), .medium])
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
        .onAppear { updateIdleTimer() }
        .onChange(of: showLyrics) { _ in updateIdleTimer() }
        .onChange(of: player.currentEntry?.id) { _ in updateIdleTimer() }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .songBrowsing()
        .downloadQualitySheet()
        .alert("新建歌单", isPresented: $showCreatePlaylist) {
            TextField("歌单名称", text: $playlistName)
            Button("创建") { playlists.create(playlistName, with: playlistTrack); playlistTrack = nil }
                .disabled(!LocalPlaylists.isValidName(playlistName))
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

    private func updateIdleTimer() {
        let supports = player.current.map(SongMetadataMatcher.supports) ?? false
        UIApplication.shared.isIdleTimerDisabled = showLyrics && supports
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
                                   extractsTint: true, active: true, autoMatch: autoArtwork && canMatch,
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
            .background {
                PlaybackAtmosphere(cover: cover, track: track, immersive: immersivePlayer, showLyrics: showLyrics && supportsLyrics)
            }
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
        let immersive = immersivePlayer
        let horizontalInset: CGFloat = immersive ? 28 : AppLayout.playerInset
        let progressHeight: CGFloat = immersive ? 50 : AppLayout.progressHeight
        let toolbarHeight: CGFloat = immersive ? 46 : AppLayout.toolbarHeight
        let palette = cover?.palette ?? PlayerPalette.fallbackPalette(for: entry.track)

        let headerTop: CGFloat = immersive ? (compact ? 6 : 10) : (compact ? 12 : AppLayout.playerHeaderTop)
        let headerHeight: CGFloat = 62
        let bottomReserved = progressHeight + (immersive ? 10 : 0) + 72 + (immersive ? 16 : 15) + toolbarHeight + (immersive ? 12 : 10)
        let pageHeight = max(180, size.height - bottomReserved - (immersive ? 0 : (headerTop + headerHeight)))

        let shownPreviewHeight = min(previewHeight, max(54, pageHeight * 0.54))
        let shownPreviewSize = min(previewLyricsSize, max(14, floor((shownPreviewHeight - CGFloat(LyricsLineSpacing.clamped(lyricsLineSpacing)) * 2) / (3 * 1.28))))
        let coverEdge = max(1, min(size.width - AppLayout.playerInset * 2, pageHeight - shownPreviewHeight - AppLayout.coverGap))

        return VStack(spacing: 0) {
            if immersive {
                ZStack(alignment: .top) {
                    TabView(selection: Binding(get: { showLyrics && supportsLyrics }, set: { showLyrics = $0 })) {
                        immersiveCoverPage(
                            entry,
                            size: CGSize(width: size.width, height: pageHeight),
                            cover: cover,
                            supportsLyrics: supportsLyrics,
                            headerBottom: headerTop + headerHeight + 6,
                            horizontalInset: horizontalInset
                        )
                        .tag(false)
                        if supportsLyrics {
                            lyricsPage(entry, topPadding: headerTop + headerHeight + 8, horizontalInset: horizontalInset)
                                .tag(true)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .frame(height: pageHeight)
                    .simultaneousGesture(coverEdgeDismissGesture(enabled: !(showLyrics && supportsLyrics)))

                    // 顶部信息区悬浮在封面之上，使封面上缘可在标题下方自然淡出，无生硬裁切线
                    HStack(spacing: 6) {
                        dismissButton
                        PlayerSongHeading(track: entry.track, immersive: true)
                        favoriteButton(entry.track)
                    }
                    .frame(minHeight: headerHeight)
                    .padding(.horizontal, 16)
                    .padding(.top, headerTop)
                    .padding(.bottom, 6)
                    .background(
                        LinearGradient(
                            stops: [
                                .init(color: palette.top.opacity(0.40), location: 0),
                                .init(color: palette.top.opacity(0.14), location: 0.68),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
                        if value.translation.height > 60, value.translation.height > abs(value.translation.width) { dismiss() }
                    })
                }
                .frame(height: pageHeight)
            } else {
                HStack(spacing: 6) {
                    dismissButton
                    PlayerSongHeading(track: entry.track, immersive: false)
                    favoriteButton(entry.track)
                }
                .frame(minHeight: headerHeight)
                .padding(.horizontal, 16)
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
                        lyricsPage(entry, topPadding: 0, horizontalInset: AppLayout.playerInset)
                            .tag(true)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: pageHeight)
                .simultaneousGesture(coverEdgeDismissGesture(enabled: !(showLyrics && supportsLyrics)))
            }
            if entry.track.isRadio {
                Label(player.problem ?? "正在收听直播", systemImage: "dot.radiowaves.left.and.right")
                    .font(AnheTypography.sub.weight(.medium))
                    .foregroundStyle(player.problem == nil ? Color.white : AnheTheme.danger)
                    .frame(height: progressHeight).padding(.horizontal, horizontalInset)
            } else {
                PlaybackTimeline(entryID: entry.id, draft: $draftPosition)
                    .id(entry.id)
                    .frame(height: progressHeight).padding(.horizontal, horizontalInset)
            }
            if immersive { Spacer().frame(height: 10) }
            transport(immersive: immersive).frame(height: 72)
            Spacer().frame(height: immersive ? 16 : 15)
            playbackOptions(entry, canFindArtwork: resolved && cover == nil && canMatch, supportsLyrics: supportsLyrics, immersive: immersive)
                .frame(height: toolbarHeight).padding(.horizontal, immersive ? 16 : 17)
            Spacer().frame(height: immersive ? 12 : 10)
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
                .padding(.horizontal, horizontalInset).padding(.bottom, 58)
            }
        }
    }

    private func immersiveCoverPage(
        _ entry: Player.QueueEntry,
        size: CGSize,
        cover: PlaybackCover?,
        supportsLyrics: Bool,
        headerBottom: CGFloat,
        horizontalInset: CGFloat
    ) -> some View {
        let previewBlockHeight: CGFloat = 50
        let topAnchor = max(26, headerBottom - 22)
        let bottomPadding: CGFloat = 12
        let overlap: CGFloat = 28
        let availableHeight = max(160, size.height - topAnchor - bottomPadding)
        let coverHeight = min(size.width * 1.08, max(120, availableHeight - previewBlockHeight + overlap))
        let groupHeight = coverHeight + previewBlockHeight - overlap
        let extraSpace = max(0, availableHeight - groupHeight)
        let coverTop = topAnchor + extraSpace * 0.34
        let lyricsTop = coverTop + coverHeight - overlap
        let topFadeFraction = min(112, max(48, coverHeight * 0.24)) / max(coverHeight, 1)
        let bottomFadeFraction = min(192, max(88, coverHeight * 0.40)) / max(coverHeight, 1)

        return ZStack(alignment: .topLeading) {
            Button { if supportsLyrics { showLyrics = true } } label: {
                ImmersiveCoverArtwork(track: entry.track, image: cover?.image)
                    .frame(width: size.width, height: coverHeight)
                    .clipped()
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .white, location: min(0.45, topFadeFraction)),
                                .init(color: .white, location: max(0.55, 1 - bottomFadeFraction)),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
            }
            .buttonStyle(PlaybackContentButtonStyle(pressedScale: 1, dimsWhenDisabled: false))
            .disabled(!supportsLyrics)
            .accessibilityLabel(supportsLyrics ? "封面，轻点查看歌词" : "播放封面")
            .offset(y: coverTop)

            if supportsLyrics {
                Button { showLyrics = true } label: {
                    PlaybackLyrics(
                        entryID: entry.id,
                        state: lyricsState,
                        preview: true,
                        immersivePreview: true,
                        position: draftPosition ?? player.elapsed,
                        textSize: 15,
                        openMatch: nil
                    )
                    .frame(width: max(1, size.width - horizontalInset * 2), height: previewBlockHeight, alignment: .leading)
                }
                .buttonStyle(PlaybackContentButtonStyle(pressedScale: 0.99))
                .accessibilityLabel("歌词预览，轻点查看完整歌词")
                .padding(.horizontal, horizontalInset)
                .offset(y: lyricsTop)
            } else {
                Text(entry.track.isRadio ? "电台直播" : "暂无歌词")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.62))
                    .frame(width: max(1, size.width - horizontalInset * 2), height: previewBlockHeight, alignment: .leading)
                    .padding(.horizontal, horizontalInset)
                    .offset(y: lyricsTop)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .simultaneousGesture(DragGesture(minimumDistance: 25).onEnded { value in
            if value.translation.height > 80, value.translation.height > abs(value.translation.width) { dismiss() }
        })
    }

    private func lyricsPage(_ entry: Player.QueueEntry, topPadding: CGFloat, horizontalInset: CGFloat) -> some View {
        VStack(spacing: 4) {
            PlaybackLyrics(entryID: entry.id, state: lyricsState, position: draftPosition ?? player.elapsed,
                           textSize: fullLyricsBaseSize * lyricsScale,
                           openMatch: canMatch ? { openMatch(.lyrics, entry) } : nil)
                .id(entry.id)
            HStack {
                Button { showLyricsSettings = true } label: {
                    HStack(spacing: 6) {
                        Text("词")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .overlay {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(.white.opacity(0.55), lineWidth: 1)
                            }
                        Text(lyricsBadgeTitle)
                            .font(.system(size: 13))
                    }
                    .foregroundStyle(.white.opacity(0.65))
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlaybackContentButtonStyle(pressedScale: 0.97))
                .accessibilityLabel("歌词设置，当前字号 \(LyricsFontSize.clamped(lyricsFontSize))，行距 \(LyricsLineSpacing.clamped(lyricsLineSpacing))")
                Spacer()
            }
        }
        .padding(.top, topPadding)
        .padding(.horizontal, horizontalInset)
    }

    private var lyricsBadgeTitle: String {
        if lyricsState.offlineLyrics { return "离线歌词 · 调整" }
        return lyricsState.lyrics != nil ? "歌词显示" : "歌词"
    }

    private var dismissButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(AnheTheme.text)
                .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
                .contentShape(Circle())
        }
        .buttonStyle(AnheIconButtonStyle())
        .accessibilityLabel("收起播放器")
    }

    // 封面页从左边缘 44pt 内右滑即可收起，单手操作顺手且不与歌词页右滑返回封面冲突。
    private func coverEdgeDismissGesture(enabled: Bool) -> some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                guard enabled,
                      value.startLocation.x <= 44,
                      value.translation.width > 24,
                      value.translation.width > abs(value.translation.height),
                      value.translation.width > 60 || value.predictedEndTranslation.width > 120
                else { return }
                dismiss()
            }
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

    private func transport(immersive: Bool) -> some View {
        HStack(spacing: immersive ? 26 : 20) {
            PlayerControl(symbol: "backward.end.fill", label: player.isRadio ? "上一个电台" : "上一首", emphasis: .transportSide) { player.skip(-1) }
                .disabled(!player.canGoBack)
            PlayerControl(symbol: player.finished ? "arrow.counterclockwise" : player.wantsPlay ? "pause.fill" : "play.fill",
                          label: player.wantsPlay ? "暂停" : "播放或重试", emphasis: .transportMain, action: player.toggle)
            PlayerControl(symbol: "forward.end.fill", label: player.isRadio ? "下一个电台" : "下一首", emphasis: .transportSide) { player.skip(1) }
                .disabled(!player.canGoForward)
        }
        .frame(maxWidth: .infinity)
    }

    private func playbackOptions(_ entry: Player.QueueEntry, canFindArtwork: Bool, supportsLyrics: Bool, immersive: Bool) -> some View {
        let iconSize: CGFloat = immersive ? 20 : 21
        return HStack(spacing: 0) {
            if !player.isRadio {
                Button {
                    let modes = PlaybackMode.allCases
                    if let index = modes.firstIndex(of: player.mode) { player.setMode(modes[(index + 1) % modes.count]) }
                } label: {
                    Image(systemName: player.mode.symbol)
                        .font(.system(size: iconSize, weight: .medium))
                        .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
                }
                .buttonStyle(AnheIconButtonStyle())
                .accessibilityLabel("播放模式：\(player.mode.title)，轻点切换").frame(maxWidth: .infinity)
            } else {
                Button {
                    player.leaveRadio()
                    if player.current == nil { dismiss() }
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: iconSize, weight: .medium))
                        .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
                }
                .buttonStyle(AnheIconButtonStyle())
                .accessibilityLabel("返回音乐队列").frame(maxWidth: .infinity)
            }
            SleepTimerMenu(iconSize: iconSize).frame(maxWidth: .infinity)
            Button { showAudioEffects = true } label: {
                Image(systemName: "slider.vertical.3")
                    .font(.system(size: iconSize, weight: .medium))
                    .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
            }.buttonStyle(AnheIconButtonStyle()).accessibilityLabel("音效").frame(maxWidth: .infinity)
            Button {
                AppDiagnostics.shared.record(.player, .queueOpen, count: player.queue.count, index: player.index)
                showQueue = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: iconSize, weight: .medium))
                    .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
            }
            .buttonStyle(AnheIconButtonStyle())
            .accessibilityLabel(player.isRadio ? "电台队列" : "播放队列").frame(maxWidth: .infinity)
            Menu {
                if !entry.track.isRadio {
                    TrackActions(track: entry.track) { track in
                        playlistName = ""; playlistTrack = track; showCreatePlaylist = true
                    }
                    Button {
                        showLyrics.toggle()
                    } label: {
                        Label(showLyrics ? "显示封面" : "显示歌词", systemImage: showLyrics ? "photo" : "quote.bubble")
                    }
                    .disabled(!supportsLyrics)
                    if supportsLyrics {
                        Button {
                            showLyricsSettings = true
                        } label: {
                            Label("歌词字号与行距（\(LyricsFontSize.clamped(lyricsFontSize)) / \(LyricsLineSpacing.clamped(lyricsLineSpacing))）",
                                  systemImage: "textformat.size")
                        }
                        if canMatch {
                            Button { openMatch(.lyrics, entry) } label: {
                                Label("查找歌词", systemImage: "magnifyingglass")
                            }
                        }
                    }
                    Button { showPlaybackLog = true } label: { Label("播放日志", systemImage: "point.3.connected.trianglepath.dotted") }
                    if canFindArtwork {
                        Button { openMatch(.artwork, entry) } label: {
                            Label("查找封面", systemImage: "photo.badge.plus")
                        }
                    }
                    if entry.track.isLocal, localMusic.songs.contains(where: { $0.track.id == entry.track.id }) {
                        Button(role: .destructive) { removeLocalCopy = entry.track } label: {
                            Label("移除应用副本", systemImage: "trash")
                        }.disabled(localMusic.busy)
                    }
                }
                Divider()
                Button {
                    immersivePlayer.toggle()
                } label: {
                    Label(immersivePlayer ? "切换为经典封面" : "开启沉浸式封面", systemImage: "sparkles.rectangle.stack")
                }
                Button("收起播放器") { dismiss() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: iconSize, weight: .medium))
                    .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
            }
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
    var immersive = true

    var body: some View {
        let details = SongDetails(track: track, localSongs: localMusic.songs)
        VStack(alignment: .leading, spacing: 3) {
            Button {
                if let target = details.albumTarget { open?(SongPage(.browse(target))) }
            } label: {
                Text(details.title)
                    .font(.system(size: immersive ? 21 : 22, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white)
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
        Text(artist.isEmpty ? "未知歌手" : artist)
            .font(.system(size: 14))
            .lineLimit(1)
            .foregroundStyle(.white.opacity(immersive ? 0.68 : 0.60))
            .frame(maxWidth: .infinity, alignment: .leading)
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
    var iconSize: CGFloat = 20
    private let minutes = [1, 10, 15, 30, 45, 60, 90]

    var body: some View {
        Button {
            if player.sleepTimer != nil { player.cancelSleepTimer() }
            else { showChoices = true }
        } label: {
            Image(systemName: player.sleepTimer == nil ? "timer" : "timer.circle.fill")
                .font(.system(size: iconSize, weight: .medium))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entryID: UUID
    @State private var dragging = false
    @Binding var draft: Double?

    private var position: Double { min(max(0, draft ?? player.elapsed), max(player.duration, 0)) }
    private var ratio: CGFloat {
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, position / player.duration)))
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { area in
                let width = max(area.size.width, 1)
                let thumbDiameter: CGFloat = dragging ? 11 : 8
                let trackHeight: CGFloat = 3
                let thumbOffset = min(max(0, width * ratio - thumbDiameter / 2), max(0, width - thumbDiameter))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: trackHeight)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(0, width * ratio), height: trackHeight)
                    if player.duration > 0 {
                        Circle()
                            .fill(Color.white)
                            .frame(width: thumbDiameter, height: thumbDiameter)
                            .offset(x: thumbOffset)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: dragging)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard player.canSeek, player.duration > 0 else { return }
                            dragging = true
                            let clamped = min(max(0, value.location.x / width), 1)
                            draft = Double(clamped) * player.duration
                        }
                        .onEnded { value in
                            guard player.canSeek, player.duration > 0 else {
                                dragging = false; draft = nil; return
                            }
                            let clamped = min(max(0, value.location.x / width), 1)
                            let target = Double(clamped) * player.duration
                            dragging = false
                            draft = nil
                            player.seek(to: target, entryID: entryID)
                        }
                )
            }
            .frame(height: 28)
            .accessibilityElement()
            .accessibilityLabel("播放进度")
            .accessibilityValue(clockText(position))
            .accessibilityAdjustableAction { direction in
                guard player.canSeek, player.duration > 0 else { return }
                let step = max(5, player.duration * 0.05)
                switch direction {
                case .increment: player.seek(to: min(player.duration, position + step), entryID: entryID)
                case .decrement: player.seek(to: max(0, position - step), entryID: entryID)
                @unknown default: break
                }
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
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(.white.opacity(0.62))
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
        case plain, compact, header, featured, transportSide, transportMain

        var size: CGFloat {
            switch self {
            case .featured: return 64
            case .transportMain: return 72
            case .plain: return 56
            case .transportSide: return 54
            case .compact, .header: return AppLayout.controlHeight
            }
        }

        var symbolSize: CGFloat {
            switch self {
            case .featured: return 28
            case .transportMain: return 38
            case .transportSide: return 26
            case .plain, .compact: return 20
            case .header: return 22
            }
        }
    }

    let symbol: String
    let label: String
    var emphasis: Emphasis = .plain
    var highlighted = false
    let action: () -> Void

    var body: some View {
        let fg: Color = {
            if emphasis == .featured { return AnheTheme.onAccent }
            if emphasis == .transportMain || emphasis == .transportSide { return .white }
            return highlighted ? AnheTheme.accent : AnheTheme.text
        }()
        let bg: Color = {
            if emphasis == .featured { return AnheTheme.accent }
            if emphasis == .transportMain || emphasis == .transportSide { return .clear }
            return highlighted ? AnheTheme.accentSurface : .clear
        }()
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: emphasis.symbolSize, weight: .semibold))
                .foregroundStyle(fg)
                .frame(width: emphasis.size, height: emphasis.size)
                .background(bg, in: Circle())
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

private struct CoverVisualPalette: Equatable {
    let top: Color
    let middle: Color
    let bottom: Color

    static let defaultValue = CoverVisualPalette(
        top: AnheTheme.color(0x282A33),
        middle: AnheTheme.color(0x20222A),
        bottom: AnheTheme.color(0x17181E)
    )
}

private struct PlaybackCover {
    let image: UIImage
    let tint: Color?
    let palette: CoverVisualPalette?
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
                // 未开启目录封面或联网读取时，只使用本地或已下载封面；不发起跨平台匹配。
                guard !track.isRadio else { return }
                let data: Data?
                if track.isLocal || key.downloaded || allowsNetwork {
                    let presentation = PlaybackSongPresentation(local: localMusic.files, downloads: downloads.files)
                    data = try? await presentation.artwork(for: track, offlineOnly: key.offlineOnly, autoMatch: autoMatch, selected: selected)
                } else if let url = request.catalogURL {
                    // 搜索、在线队列和迷你栏只读当前目录携带的封面，不额外查询歌曲资料或跨平台匹配。
                    data = try? await CatalogThumbnail.transport.read(URLRequest(url: url, timeoutInterval: 12), image: true,
                                                                       failure: "无法读取目录封面。")
                } else {
                    return
                }
                guard !Task.isCancelled else { return }
                let cover = data.flatMap { SongArtworkImage.thumbnail($0) }.map { value in
                    let image = UIImage(cgImage: value)
                    return PlaybackCover(
                        image: image,
                        tint: extractsTint ? PlayerPalette.sampleTint(from: image) : nil,
                        palette: extractsTint ? PlayerPalette.samplePalette(from: image) : nil
                    )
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

private struct ImmersiveCoverArtwork: View {
    let track: Track
    let image: UIImage?

    var body: some View {
        GeometryReader { area in
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: area.size.width, height: area.size.height)
                    .clipped()
            } else {
                let edge = min(area.size.width, area.size.height)
                ZStack {
                    LinearGradient(
                        colors: PlayerPalette.colors(for: track),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    ForEach(0..<3) { ring in
                        let diameter = edge * (0.46 + 0.20 * CGFloat(ring))
                        Circle().strokeBorder(.white.opacity(0.11), lineWidth: 1)
                            .frame(width: diameter, height: diameter)
                            .offset(x: edge * 0.12, y: -edge * 0.08)
                    }
                    Image(systemName: placeholderSymbol)
                        .font(.system(size: max(22, edge * 0.16), weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    let cover: PlaybackCover?
    let track: Track
    var immersive = true
    var showLyrics = false

    var body: some View {
        let palette = cover?.palette ?? PlayerPalette.fallbackPalette(for: track)
        ZStack {
            if immersive {
                palette.bottom
            } else {
                AnheTheme.playerBase
            }
            if !reduceTransparency, contrast == .standard {
                if immersive {
                    LinearGradient(
                        stops: [
                            .init(color: palette.top, location: 0.00),
                            .init(color: palette.middle, location: 0.46),
                            .init(color: palette.bottom, location: 0.86),
                            .init(color: Color.black.opacity(0.92), location: 1.00)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.65), value: palette)

                    GeometryReader { area in
                        if let image = cover?.image {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: area.size.width, height: area.size.height)
                                .clipped()
                                .scaleEffect(1.18)
                                .blur(radius: 68)
                                .opacity(showLyrics ? 0.18 : 0.24)
                                .frame(width: area.size.width, height: area.size.height)
                                .clipped()
                        }
                    }

                    if showLyrics {
                        Color.black.opacity(0.16)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: showLyrics)
                    }
                } else {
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
    var immersivePreview = false
    let position: Double
    let textSize: CGFloat
    let openMatch: (() -> Void)?
    private var lineHeight: CGFloat { ceil(textSize * 1.28) }
    private var lineSpacing: CGFloat { CGFloat(LyricsLineSpacing.clamped(lyricsLineSpacing)) }

    var body: some View {
        Group {
            if preview {
                if immersivePreview {
                    immersivePreviewLines
                } else {
                    previewLines
                }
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

    @ViewBuilder private var immersivePreviewLines: some View {
        let inactiveOpacity = contrast == .increased ? 0.84 : 0.50
        if state.entryID != entryID || state.loading {
            VStack(alignment: .leading, spacing: 2) {
                Text("正在加载歌词…")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(inactiveOpacity))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(" ")
                    .font(.system(size: 14))
            }
        } else if let lyrics = state.lyrics {
            switch lyrics {
            case .timed(let lines):
                let active = lyrics.activeIndex(at: position)
                let firstText: String = {
                    if let active, lines.indices.contains(active) { return lines[active].text }
                    return lines.first?.text ?? ""
                }()
                let secondText: String = {
                    if let active, lines.indices.contains(active + 1) { return lines[active + 1].text }
                    if active == nil, lines.indices.contains(1) { return lines[1].text }
                    return ""
                }()
                let firstActive = active != nil
                VStack(alignment: .leading, spacing: 2) {
                    immersivePreviewRow(firstText, highlighted: firstActive, inactiveOpacity: inactiveOpacity)
                    immersivePreviewRow(secondText, highlighted: false, inactiveOpacity: inactiveOpacity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: active)
            case .plain(let text):
                let parts = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                VStack(alignment: .leading, spacing: 2) {
                    immersivePreviewRow(parts.first ?? "", highlighted: false, inactiveOpacity: inactiveOpacity)
                    immersivePreviewRow(parts.dropFirst().first ?? "", highlighted: false, inactiveOpacity: inactiveOpacity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.failed ? "歌词暂不可用，轻点查看" : "暂无歌词")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(inactiveOpacity))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(" ")
                    .font(.system(size: 14))
            }
        }
    }

    private func immersivePreviewRow(_ text: String, highlighted: Bool, inactiveOpacity: Double) -> some View {
        Text(text.isEmpty ? " " : text)
            .font(.system(size: highlighted ? 15 : 14, weight: highlighted ? .semibold : .regular))
            .foregroundStyle(.white.opacity(highlighted ? 1 : inactiveOpacity))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
            .mask {
                if contrast == .increased {
                    Color.white
                } else {
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0),
                            .init(color: .white, location: 0.88),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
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

    static func fallbackPalette(for track: Track) -> CoverVisualPalette {
        let base = colors(for: track)
        guard base.count >= 2 else { return .defaultValue }
        return CoverVisualPalette(top: base[0].opacity(0.65), middle: base[1], bottom: AnheTheme.color(0x17181E))
    }

    static func samplePalette(from image: UIImage) -> CoverVisualPalette? {
        guard let source = image.cgImage, max(source.width, source.height) <= 640,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        return pixels.withUnsafeMutableBytes { bytes in
            let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            guard let sample = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                         bytesPerRow: side * 4, space: space, bitmapInfo: format) else { return nil }
            sample.interpolationQuality = .medium
            sample.draw(source, in: CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))

            func bandColor(yStart: Int, yEnd: Int, minLuma: Double, maxLuma: Double) -> Color? {
                var r = 0.0, g = 0.0, b = 0.0, a = 0.0
                for y in yStart..<yEnd {
                    for x in 1..<(side - 1) {
                        let offset = (y * side + x) * 4
                        r += Double(bytes[offset])
                        g += Double(bytes[offset + 1])
                        b += Double(bytes[offset + 2])
                        a += Double(bytes[offset + 3])
                    }
                }
                let count = Double((yEnd - yStart) * (side - 2))
                guard a > count * 255 * 0.1 else { return nil }
                var red = r / a, green = g / a, blue = b / a
                // 保持原始色相，压低过曝亮度、提亮纯黑死区，保证深色沉浸页白字清晰可读
                let luma = red * 0.2126 + green * 0.7152 + blue * 0.0722
                if luma > maxLuma, luma > 0.001 {
                    let scale = maxLuma / luma
                    red *= scale; green *= scale; blue *= scale
                } else if luma < minLuma {
                    let boost = minLuma - luma
                    red = min(1, red + boost); green = min(1, green + boost); blue = min(1, blue + boost)
                }
                return Color(.sRGB, red: red, green: green, blue: blue, opacity: 1)
            }

            let top = bandColor(yStart: 1, yEnd: 6, minLuma: 0.14, maxLuma: 0.34)
            let mid = bandColor(yStart: 8, yEnd: 16, minLuma: 0.11, maxLuma: 0.28)
            let bottom = bandColor(yStart: 18, yEnd: 23, minLuma: 0.09, maxLuma: 0.22)
            guard top != nil || mid != nil || bottom != nil else { return nil }
            let resolvedMid = mid ?? top ?? bottom ?? CoverVisualPalette.defaultValue.middle
            return CoverVisualPalette(
                top: top ?? resolvedMid,
                middle: resolvedMid,
                bottom: bottom ?? resolvedMid
            )
        }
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

private struct LyricsAdjustmentSheet: View {
    @Binding var fontSize: Int
    @Binding var lineSpacing: Int
    let canFindLyrics: Bool
    let onFindLyrics: () -> Void

    var body: some View {
        List {
            Section {
                LyricsFontSizeControl(size: $fontSize)
                LyricsLineSpacingControl(spacing: $lineSpacing)
            } header: {
                AnheItemOuterTitle("歌词排版")
            }
            .anheSettingsRowInsets()

            Section {
                if canFindLyrics {
                    Button(action: onFindLyrics) {
                        LibraryEntryLabel(title: "查找其他歌词", symbol: "magnifyingglass")
                    }
                    .buttonStyle(AnheButtonStyle(kind: .plain))
                }
                Button {
                    fontSize = LyricsFontSize.defaultValue
                    lineSpacing = LyricsLineSpacing.defaultValue
                } label: {
                    LibraryEntryLabel(title: "恢复默认字号与行距", symbol: "arrow.counterclockwise")
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
                .disabled(
                    LyricsFontSize.clamped(fontSize) == LyricsFontSize.defaultValue &&
                    LyricsLineSpacing.clamped(lineSpacing) == LyricsLineSpacing.defaultValue
                )
            }
            .anheSettingsRowInsets()
        }
        .anheSettingsListStyle()
        .navigationTitle("歌词显示")
        .navigationBarTitleDisplayMode(.inline)
    }
}

func clockText(_ seconds: Double) -> String {
    let value = Int(max(0, seconds))
    return String(format: "%d:%02d", value / 60, value % 60)
}

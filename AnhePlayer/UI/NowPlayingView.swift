import SwiftUI
import UIKit

struct PlayerBar: View {
    @EnvironmentObject private var player: Player
    let track: Track
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Button(action: open) {
                    HStack(spacing: 10) {
                        PlaybackArtwork(track: track, symbolSize: 17, cornerRadius: 10)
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
                PlayerControl(symbol: player.wantsPlay ? "pause.fill" : "play.fill", label: player.wantsPlay ? "暂停" : "播放或重试", action: player.toggle)
                PlayerControl(symbol: "forward.end.fill", label: track.isRadio ? "下一个电台" : "下一首") { player.skip(1) }
                    .disabled(!player.canGoForward)
            }
            .buttonStyle(.plain)
            if let error = player.problem {
                Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .modifier(PlayerGlass(cornerRadius: 25))
    }

    private func playbackSubtitle(_ track: Track) -> String {
        if player.loading { return track.isRadio ? "正在连接电台…" : "正在准备播放…" }
        if track.isRadio { return "直播 · \(track.artist)" }
        if player.finished { return "队列已播完" }
        return track.artist.isEmpty ? "未知歌手" : track.artist
    }
}

struct NowPlayingView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var listening: ListeningLibrary
    @EnvironmentObject private var favorites: RadioFavorites
    @Environment(\.dismiss) private var dismiss
    @State private var showLyrics = false

    var body: some View {
        NavigationStack {
            GeometryReader { area in
                ScrollView {
                    if let entry = player.currentEntry {
                        let track = entry.track
                        let supportsLyrics = track.isLocal || SongLyrics.isAvailable(for: track) || (player.offlineOnly && !track.isRadio)
                        VStack(spacing: 24) {
                            if showLyrics, supportsLyrics {
                                PlaybackLyrics(track: track, entryID: entry.id, offlineOnly: player.offlineOnly).id(track.id)
                                    .frame(height: 300)
                            } else {
                                PlaybackArtwork(track: track, symbolSize: 72, cornerRadius: 28, loadCover: true, offlineOnly: player.offlineOnly)
                                    .id(track.id)
                                    .aspectRatio(1, contentMode: .fit)
                                    .frame(maxWidth: 312)
                                    .shadow(color: .black.opacity(0.17), radius: 18, y: 8)
                            }
                            trackDetails(track)
                            if track.isRadio {
                                Label("电台直播", systemImage: "dot.radiowaves.left.and.right").foregroundStyle(.secondary)
                            } else {
                                PlaybackTimeline(entryID: entry.id).id(entry.id)
                            }
                            transport
                            HStack {
                                if !track.isRadio { PlaybackModeMenu() }
                                if supportsLyrics {
                                    Button { showLyrics.toggle() } label: {
                                        Label(showLyrics ? "显示封面" : "显示歌词", systemImage: showLyrics ? "photo" : "quote.bubble")
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                            SleepTimerMenu().buttonStyle(.bordered)
                            if track.isRadio {
                                Button {
                                    player.leaveRadio()
                                    if player.current == nil { dismiss() }
                                } label: {
                                    Label(player.hasMusicToRestore ? "返回音乐队列" : "退出电台", systemImage: "arrow.uturn.backward")
                                }.buttonStyle(.bordered)
                            }
                            if let error = player.problem {
                                Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.red)
                            }
                            if let error = track.isRadio ? favorites.problem : listening.problem {
                                Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: 420)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity, minHeight: area.size.height)
                    }
                }
            }
            .background {
                LinearGradient(colors: [.accentColor.opacity(0.19), Color(uiColor: .systemBackground)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()
            }
            .navigationTitle("正在播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("收起播放器", systemImage: "chevron.down") }
                }
                ToolbarItem(placement: .automatic) {
                    if let track = player.current, track.isRadio, let id = UUID(uuidString: track.sourceId) {
                        let favorite = favorites.contains(id)
                        Button {
                            if let station = player.currentRadioStation { favorites.toggle(station) }
                        } label: {
                            Label(favorite ? "取消收藏电台" : "收藏电台", systemImage: favorite ? "star.fill" : "star")
                        }.disabled(player.currentRadioStation == nil)
                    } else if let track = player.current, track.source != "demo" {
                        let favorite = listening.isFavorite(track)
                        Button { listening.toggleFavorite(track) } label: {
                            Label(favorite ? "取消收藏" : "收藏歌曲", systemImage: favorite ? "heart.fill" : "heart")
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink { QueueView() } label: { Label(player.isRadio ? "电台队列" : "播放队列", systemImage: "list.bullet") }
                }
            }
        }
    }

    private func trackDetails(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(track.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(track.artist.isEmpty ? "未知歌手" : track.artist).foregroundStyle(.secondary)
            if player.loading {
                ProgressView(track.isRadio ? "正在连接电台…" : "正在准备播放…").font(.caption)
            } else if player.finished {
                Text("队列已播完").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var transport: some View {
        HStack(spacing: 20) {
            PlayerControl(symbol: "backward.end.fill", label: player.isRadio ? "上一个电台" : "上一首") { player.skip(-1) }
                .disabled(!player.canGoBack)
            PlayerControl(symbol: player.wantsPlay ? "pause.fill" : "play.fill", label: player.wantsPlay ? "暂停" : "播放或重试", prominent: true, action: player.toggle)
            PlayerControl(symbol: "forward.end.fill", label: player.isRadio ? "下一个电台" : "下一首") { player.skip(1) }
                .disabled(!player.canGoForward)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .modifier(PlayerGlass(cornerRadius: 42))
    }
}

struct PlaybackModeMenu: View {
    @EnvironmentObject private var player: Player

    var body: some View {
        Menu {
            Picker("播放模式", selection: Binding(get: { player.mode }, set: { player.setMode($0) })) {
                ForEach(PlaybackMode.allCases, id: \.self) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }
        } label: {
            Label(player.mode.title, systemImage: player.mode.symbol)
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
            switch player.sleepTimer {
            case .countdown(let deadline):
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label("定时 · \(clockText(max(0, deadline.timeIntervalSince(context.date))))", systemImage: "moon.fill")
                        .monospacedDigit()
                }
            case .endOfTrack:
                Label("播完本曲暂停", systemImage: "moon.fill")
            case nil:
                Label("睡眠定时", systemImage: "moon.zzz")
            }
        }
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
                .disabled(!player.canSeek)
                .accessibilityLabel("播放进度")
                .accessibilityValue(clockText(position))
            }
            HStack {
                Text(clockText(player.duration > 0 ? position : player.elapsed))
                Spacer()
                Text(player.duration > 0 ? clockText(player.duration) : "--:--")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .onChange(of: player.canSeek) { available in
            if !available { dragging = false; draft = nil }
        }
    }
}

private struct PlayerControl: View {
    @Environment(\.isEnabled) private var isEnabled
    let symbol: String
    let label: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 24 : 17, weight: .semibold))
                .frame(width: prominent ? 60 : 44, height: prominent ? 60 : 44)
                .background(prominent ? Color.primary.opacity(0.10) : Color.clear, in: Circle())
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
}

private struct PlaybackArtwork: View {
    @EnvironmentObject private var localMusic: LocalMusic
    @EnvironmentObject private var downloads: OfflineDownloads
    let track: Track
    let symbolSize: CGFloat
    let cornerRadius: CGFloat
    var loadCover = false
    var offlineOnly = false
    @State private var cover: UIImage?

    var body: some View {
        let dawn = track.source == "demo" && track.sourceId == "dawn"
        let dusk = track.source == "demo" && track.sourceId == "dusk"
        let colors: [Color] = dawn ? [.orange, .pink] : (dusk ? [.indigo, .purple] : [.blue, .indigo])
        let symbol = track.isRadio ? "radio" : (dawn ? "sun.horizon.fill" : (dusk ? "moon.stars.fill" : "music.note"))
        let key = PlaybackPresentationKey(trackID: track.id, offlineOnly: offlineOnly,
                                          downloaded: downloads.item(for: track)?.available == true, version: downloads.presentationVersions[track.id])
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                if let cover {
                    Color.clear.overlay {
                        Image(uiImage: cover).resizable().scaledToFill()
                    }
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: symbolSize, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
            .task(id: key) {
                guard !Task.isCancelled else { return }
                cover = nil
                guard loadCover || key.downloaded else { return }
                let presentation = PlaybackSongPresentation(local: localMusic.files, downloads: downloads.files)
                let data = try? await presentation.artwork(for: track, offlineOnly: offlineOnly || !loadCover)
                if let data, !Task.isCancelled { cover = UIImage(data: data) }
            }
    }
}

private struct PlaybackLyrics: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var localMusic: LocalMusic
    @EnvironmentObject private var downloads: OfflineDownloads
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let track: Track
    let entryID: UUID
    let offlineOnly: Bool
    @State private var lyrics: SongLyrics?
    @State private var loading = true
    @State private var failed = false
    @State private var offlineLyrics = false
    @State private var retry = 0

    var body: some View {
        let key = PlaybackPresentationKey(trackID: track.id, offlineOnly: offlineOnly,
                                          downloaded: downloads.item(for: track)?.available == true,
                                          version: downloads.presentationVersions[track.id], retry: retry)
        Group {
            if loading { ProgressView("正在加载歌词…") }
            else if failed {
                VStack(spacing: 10) {
                    Text("暂时无法加载歌词").foregroundStyle(.secondary)
                    Button("重试") { loading = true; retry += 1 }
                }
            } else if let lyrics {
                switch lyrics {
                case .timed(let lines): syncedLines(lines, active: lyrics.activeIndex(at: player.elapsed))
                case .plain(let text):
                    ScrollView { Text(text).frame(maxWidth: .infinity, alignment: .leading).padding(18) }
                }
            } else {
                Label(offlineLyrics ? "暂无离线歌词" : "暂无歌词", systemImage: "quote.bubble").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(PlayerGlass(cornerRadius: 24))
        .task(id: key) {
            guard !Task.isCancelled else { return }
            loading = true; lyrics = nil; failed = false
            do {
                let presentation = PlaybackSongPresentation(local: localMusic.files, downloads: downloads.files)
                let result = try await presentation.lyrics(for: track, offlineOnly: offlineOnly)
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
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { position in
                        Button { player.seek(to: lines[position].seconds, entryID: entryID) } label: {
                            Text(lines[position].text)
                                .font(position == active ? .headline : .body)
                                .foregroundStyle(position == active ? .primary : .secondary)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!player.canSeek)
                        .accessibilityAddTraits(position == active ? .isSelected : [])
                        .id(position)
                    }
                }
                .padding(.horizontal, 18)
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

private struct PlayerGlass: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            content.background(.regularMaterial, in: .rect(cornerRadius: cornerRadius))
        }
    }
}

func clockText(_ seconds: Double) -> String {
    let value = Int(max(0, seconds))
    return String(format: "%d:%02d", value / 60, value % 60)
}

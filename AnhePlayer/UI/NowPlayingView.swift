import SwiftUI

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
                PlayerControl(symbol: "forward.end.fill", label: "下一首") { player.skip(1) }
                    .disabled(!player.queue.indices.contains(player.index + 1))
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
        if player.loading { return "正在准备播放…" }
        if player.finished { return "队列已播完" }
        return track.artist.isEmpty ? "未知歌手" : track.artist
    }
}

struct NowPlayingView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var listening: ListeningLibrary
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GeometryReader { area in
                ScrollView {
                    if let entry = player.currentEntry {
                        let track = entry.track
                        VStack(spacing: 24) {
                            PlaybackArtwork(track: track, symbolSize: 72, cornerRadius: 28)
                                .aspectRatio(1, contentMode: .fit)
                                .frame(maxWidth: 312)
                                .shadow(color: .black.opacity(0.17), radius: 18, y: 8)
                            trackDetails(track)
                            PlaybackTimeline(entryID: entry.id).id(entry.id)
                            transport
                            if let error = player.problem {
                                Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.red)
                            }
                            if let error = listening.problem {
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
                    if let track = player.current, track.source != "demo" {
                        let favorite = listening.isFavorite(track)
                        Button { listening.toggleFavorite(track) } label: {
                            Label(favorite ? "取消收藏" : "收藏歌曲", systemImage: favorite ? "heart.fill" : "heart")
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink { QueueView() } label: { Label("播放队列", systemImage: "list.bullet") }
                }
            }
        }
    }

    private func trackDetails(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(track.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(track.artist.isEmpty ? "未知歌手" : track.artist).foregroundStyle(.secondary)
            if player.loading {
                ProgressView("正在准备播放…").font(.caption)
            } else if player.finished {
                Text("队列已播完").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var transport: some View {
        HStack(spacing: 20) {
            PlayerControl(symbol: "backward.end.fill", label: "上一首") { player.skip(-1) }
                .disabled(!player.queue.indices.contains(player.index - 1))
            PlayerControl(symbol: player.wantsPlay ? "pause.fill" : "play.fill", label: player.wantsPlay ? "暂停" : "播放或重试", prominent: true, action: player.toggle)
            PlayerControl(symbol: "forward.end.fill", label: "下一首") { player.skip(1) }
                .disabled(!player.queue.indices.contains(player.index + 1))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .modifier(PlayerGlass(cornerRadius: 42))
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

private struct PlaybackArtwork: View {
    let track: Track
    let symbolSize: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        let dawn = track.source == "demo" && track.sourceId == "dawn"
        let dusk = track.source == "demo" && track.sourceId == "dusk"
        let colors: [Color] = dawn ? [.orange, .pink] : (dusk ? [.indigo, .purple] : [.blue, .indigo])
        let symbol = dawn ? "sun.horizon.fill" : (dusk ? "moon.stars.fill" : "music.note")
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: symbolSize, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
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

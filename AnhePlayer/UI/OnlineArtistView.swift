import SwiftUI

struct OnlineArtistRow: View {
    let item: ArtistSearch.Item

    var body: some View {
        HStack(spacing: 12) {
            PublicCollectionArtwork(artwork: item.artwork, symbol: "person.fill", size: AppLayout.thumbnail)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(AnheTypography.main).foregroundStyle(AnheTheme.text).lineLimit(2)
                let summary = [item.songCount.map { "\($0) 首歌曲" }, item.albumCount.map { "\($0) 张专辑" }]
                    .compactMap { $0 }.joined(separator: " · ")
                if !summary.isEmpty { Text(summary).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText) }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                .foregroundStyle(AnheTheme.subText.opacity(0.6)).accessibilityHidden(true)
        }
        .frame(minHeight: AppLayout.rowHeight).contentShape(Rectangle())
    }
}

/// Sheet 内独立浏览歌手曲目，只对当前已加载的结果执行播放和批量操作。
struct OnlineArtistView: View {
    private struct Request: Equatable {
        let offset: Int
        let id = UUID()
    }

    let artist: ArtistSearch.Item
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var playlists: LocalPlaylists
    @Environment(\.dismiss) private var dismiss
    @StateObject private var selection = TrackSelectionState()
    @State private var request = Request(offset: 0)
    @State private var loading: Request?
    @State private var completed: Request?
    @State private var tracks: [Track] = []
    @State private var nextOffset: Int?
    @State private var failedOffset: Int?
    @State private var problem: String?
    @State private var newPlaylistTrack: Track?
    @State private var playlistName = ""
    @State private var showCreatePlaylist = false

    var body: some View {
        let current = request
        NavigationStack {
            List {
                PublicCollectionHeader(title: artist.name, subtitle: "\(artist.platform.title) · 歌手",
                                       artwork: artist.artwork, description: "只播放、入队或加入歌单当前已加载的歌曲。下载沿用歌曲菜单的逐首下载。",
                                       symbol: "person.fill") {
                    if !tracks.isEmpty && !selection.isSelecting {
                        Button { player.play(tracks, from: 0) } label: {
                            Label("播放已加载歌曲", systemImage: "play.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AnheButtonStyle(kind: .primary, compact: true))
                    }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: AnheTheme.contentInset, bottom: 6, trailing: AnheTheme.contentInset))
                .listRowSeparator(.hidden).listRowBackground(AnheTheme.paper)
                if let problem = playlists.problem {
                    AnheItemInfo(tone: .error, text: problem)
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
                if let status = selection.status {
                    AnheItemInfo(tone: .info, text: status)
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
                if selection.isSelecting { TrackSelectionControls(selection: selection, tracks: tracks, visible: tracks) }
                Section {
                    ForEach(tracks) { track in
                        if selection.isSelecting {
                            TrackSelectionRow(track: track, selected: selection.ids.contains(track.id), catalogArtwork: true) {
                                selection.toggle(track.id)
                            }
                                .disabled(selection.isEnqueuing)
                        } else { songRow(track) }
                    }
                    if loading != nil || completed != current {
                        HStack(spacing: 10) {
                            ProgressView().tint(AnheTheme.accent)
                            Text(current.offset == 0 ? "正在读取歌手曲目…" : "正在加载更多…")
                                .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                        .frame(minHeight: AppLayout.controlHeight)
                    } else if let problem {
                        VStack(alignment: .leading, spacing: 8) {
                            AnheItemInfo(tone: .warning, text: problem)
                            Button("重试") { loadPage(failedOffset ?? current.offset) }
                                .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                        }
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                    } else if let nextOffset {
                        AnhePaginationFooter(loading: false, error: nil, hasMore: true) { loadPage(nextOffset) }
                    } else if tracks.isEmpty {
                        AnheStateCard(symbol: "person.fill", title: "没有找到该歌手的公开曲目",
                                      actionTitle: "刷新", action: { loadPage(0) })
                            .listRowBackground(AnheTheme.paper)
                            .listRowSeparator(.hidden)
                    }
                } header: {
                    AnheItemOuterTitle("歌曲 · 已加载 \(tracks.count) 首")
                }
            }
            .anheLibraryListStyle()
            .anheAutoPagination(enabled: canAutoPage, scope: current.id, load: loadMore)
            .navigationTitle(artist.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { selection.end(); dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    if selection.isSelecting {
                        Button("完成") { selection.end() }
                    } else if !tracks.isEmpty {
                        Button { selection.begin() } label: { Label("多选", systemImage: "checkmark.circle") }
                    }
                    Button { loadPage(0) } label: { Label("刷新曲目", systemImage: "arrow.clockwise") }
                        .disabled(loading != nil || selection.isEnqueuing)
                }
            }
            .task(id: current) { await load(current) }
            .refreshable { await refreshFirstPage() }
            .trackSelection(selection, tracks: tracks)
            .onDisappear { selection.cancelPending() }
            .alert("新建歌单", isPresented: $showCreatePlaylist) {
                TextField("歌单名称", text: $playlistName)
                Button("创建") {
                    if let track = newPlaylistTrack, playlists.create(playlistName, tracks: [track]) {
                        selection.status = "已新建歌单并加入歌曲。"
                    }
                    newPlaylistTrack = nil
                }
                .disabled(!LocalPlaylists.isValidName(playlistName))
                Button("取消", role: .cancel) { newPlaylistTrack = nil }
            }
        }
        .anheNavigationStyle()
        .tint(AnheTheme.accent)
        .downloadQualitySheet()
    }

    private func songRow(_ track: Track) -> some View {
        HStack(spacing: 8) {
            Button {
                if player.current?.id == track.id { player.toggle() }
                else if let index = tracks.firstIndex(where: { $0.id == track.id }) { player.play(tracks, from: index) }
            } label: {
                HStack(spacing: 8) {
                    trackLabel(track, catalogArtwork: true)
                    if player.current?.id == track.id {
                        Image(systemName: player.wantsPlay ? "speaker.wave.2.fill" : "pause.fill")
                            .font(.caption.weight(.semibold)).foregroundStyle(AnheTheme.accent)
                            .accessibilityLabel(player.wantsPlay ? "正在播放" : "已暂停")
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.borderless)
            Menu { TrackActions(track: track, createPlaylist: createPlaylist) } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(AnheTheme.subText)
                    .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                    .contentShape(Rectangle())
            }.buttonStyle(AnheIconButtonStyle()).accessibilityLabel("\(track.title)的更多操作")
        }
        .frame(minHeight: AppLayout.rowHeight)
        .contextMenu { TrackActions(track: track, createPlaylist: createPlaylist) }
        .listRowBackground(AnheTheme.paper)
    }

    private func createPlaylist(_ track: Track) {
        newPlaylistTrack = track; playlistName = ""; showCreatePlaylist = true
    }

    private var canAutoPage: Bool {
        loading == nil && completed == request && problem == nil && nextOffset != nil && !tracks.isEmpty
    }

    private func loadPage(_ offset: Int) {
        problem = nil; failedOffset = nil; request = Request(offset: offset)
    }

    private func loadMore() {
        guard canAutoPage, let nextOffset else { return }
        loadPage(nextOffset)
    }

    @MainActor private func load(_ current: Request) async {
        guard !Task.isCancelled, current == request, completed != current, loading != current else { return }
        loading = current
        defer { if loading == current { loading = nil } }
        do {
            let page = try await ArtistSearch.tracks(for: artist, offset: current.offset)
            guard !Task.isCancelled, current == request else { return }
            if current.offset == 0 { tracks = [] }
            var seen = Set(tracks.map(\.id))
            tracks.append(contentsOf: page.tracks.filter { seen.insert($0.id).inserted })
            nextOffset = page.nextOffset; problem = nil; failedOffset = nil
        } catch {
            guard !Task.isCancelled, current == request else { return }
            problem = (error as? PlayerIssue)?.message ?? "无法读取歌手曲目，请检查连接后重试。"
            failedOffset = current.offset
        }
        completed = current
    }

    @MainActor private func refreshFirstPage() async {
        guard loading == nil, !selection.isEnqueuing else { return }
        let original = request
        loading = original
        defer { if loading == original { loading = nil } }
        do {
            let page = try await ArtistSearch.tracks(for: artist, offset: 0)
            guard !Task.isCancelled, original == request else { return }
            var seen = Set<String>()
            tracks = page.tracks.filter { seen.insert($0.id).inserted }
            nextOffset = page.nextOffset; problem = nil; failedOffset = nil
            request = Request(offset: 0); completed = request
        } catch {
            guard !Task.isCancelled, original == request else { return }
            problem = (error as? PlayerIssue)?.message ?? "刷新失败，已保留原列表，请稍后重试。"
            failedOffset = 0; completed = original
        }
    }
}

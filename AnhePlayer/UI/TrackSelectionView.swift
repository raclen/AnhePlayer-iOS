import SwiftUI

@MainActor
final class TrackSelectionState: ObservableObject {
    @Published private var selection = TrackSelection()
    @Published private(set) var isSelecting = false
    @Published private(set) var isEnqueuing = false
    @Published var showDestinations = false
    @Published var newPlaylistName = ""
    @Published var status: String?
    private var enqueueRequest: Task<Void, Never>?

    var ids: Set<String> { selection.ids }
    func tracks(in tracks: [Track]) -> [Track] { selection.tracks(in: tracks) }

    func begin() {
        cancelPending()
        selection = TrackSelection()
        status = nil
        isSelecting = true
    }

    func end() {
        cancelPending()
        showDestinations = false
        newPlaylistName = ""
        isSelecting = false
        selection = TrackSelection()
    }

    func toggle(_ id: String) {
        guard isSelecting, !isEnqueuing else { return }
        selection.toggle(id)
    }

    func toggleVisible(_ ids: Set<String>) {
        guard isSelecting, !isEnqueuing else { return }
        selection.toggleVisible(ids)
    }

    func retain(_ tracks: [Track]) {
        let previous = selection.ids
        selection.retain(tracks)
        if selection.ids != previous, isEnqueuing {
            cancelPending()
            status = "歌曲列表已变化，未加入所选歌曲，请重新选择。"
        }
        if tracks.isEmpty { end() }
    }

    func play(_ tracks: [Track], shuffled: Bool, player: Player) {
        let chosen = selection.tracks(in: tracks)
        guard !chosen.isEmpty, !isEnqueuing else { return }
        if shuffled { player.playShuffled(chosen) }
        else { player.play(chosen, from: 0) }
        end()
        status = shuffled ? "正在随机播放所选 \(chosen.count) 首歌曲。" : "已播放所选 \(chosen.count) 首歌曲。"
    }

    func enqueue(_ tracks: [Track], next: Bool = false, player: Player) {
        let chosen = selection.tracks(in: tracks)
        guard !chosen.isEmpty, !isEnqueuing, !player.isRadio else { return }
        status = nil
        isEnqueuing = true
        enqueueRequest = Task { @MainActor in
            let count = await player.enqueue(chosen, next: next)
            guard !Task.isCancelled else { return }
            enqueueRequest = nil
            isEnqueuing = false
            guard let count else {
                status = "播放队列已变化，未加入所选歌曲。"
                return
            }
            if count == 0 {
                status = "所选歌曲无法加入当前队列。"
            } else {
                let action = next ? "已设为接下来播放" : "已加入播放队列"
                status = count == chosen.count ? "\(action) \(count) 首。"
                    : "\(action) \(count) 首，跳过 \(chosen.count - count) 首不可用歌曲。"
                end()
            }
        }
    }

    func setFavorite(_ tracks: [Track], to favorite: Bool, listening: ListeningLibrary) {
        let chosen = selection.tracks(in: tracks).filter { $0.source != "demo" && !$0.isRadio }
        guard !chosen.isEmpty, !isEnqueuing else { return }
        guard listening.setFavorite(chosen, to: favorite) else {
            status = listening.problem ?? "无法更新所选歌曲的收藏。"
            return
        }
        status = favorite ? "所选歌曲已收藏。" : "已取消所选歌曲的收藏。"
    }

    func add(_ tracks: [Track], to destinationID: UUID, playlists: LocalPlaylists) {
        let chosen = selection.tracks(in: tracks)
        guard !chosen.isEmpty, !isEnqueuing,
              let destination = playlists.lists.first(where: { $0.id == destinationID }) else { return }
        let existing = Set(destination.tracks.map(\.id))
        let addedCount = chosen.filter { !existing.contains($0.id) }.count
        guard playlists.add(chosen, to: destinationID) else { return }
        status = addedCount == 0 ? "所选歌曲已在目标歌单中。"
            : "已加入 \(addedCount) 首，跳过 \(chosen.count - addedCount) 首重复歌曲。"
        end()
    }

    func createPlaylist(_ tracks: [Track], playlists: LocalPlaylists) {
        let chosen = selection.tracks(in: tracks)
        guard !chosen.isEmpty, !isEnqueuing, playlists.create(newPlaylistName, tracks: chosen) else { return }
        status = "已新建歌单并加入 \(chosen.count) 首歌曲。"
        end()
    }

    func cancelPending() {
        enqueueRequest?.cancel()
        enqueueRequest = nil
        isEnqueuing = false
    }
}

struct TrackSelectionRow: View {
    let track: Track
    var album: String? = nil
    let selected: Bool
    var catalogArtwork = false
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: AppLayout.itemIcon, weight: .regular))
                    .foregroundStyle(selected ? AnheTheme.accent : AnheTheme.subText)
                    .accessibilityHidden(true)
                trackLabel(track, album: album, catalogArtwork: catalogArtwork)
            }
            .frame(minHeight: AppLayout.thumbnail)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlaybackContentButtonStyle(pressedScale: 1))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct TrackSelectionControls: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var listening: ListeningLibrary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var selection: TrackSelectionState
    let tracks: [Track]
    let visible: [Track]
    var removalTitle: String? = nil
    var remove: ((Set<String>) -> Void)? = nil

    var body: some View {
        let visibleIDs = Set(visible.map(\.id))
        let allVisible = !visibleIDs.isEmpty && visibleIDs.isSubset(of: selection.ids)
        let chosen = selection.tracks(in: tracks)
        let hiddenCount = chosen.filter { !visibleIDs.contains($0.id) }.count
        let favorites = chosen.filter { $0.source != "demo" && !$0.isRadio }
        let favoriteIDs = Set(listening.favorites.map(\.id))
        let allFavorite = !favorites.isEmpty && favorites.allSatisfy { favoriteIDs.contains($0.id) }
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : (dynamicTypeSize >= .xxLarge ? 2 : 3)
        Section {
            HStack(spacing: 10) {
                Button { selection.toggleVisible(visibleIDs) } label: {
                    Label(allVisible ? "取消全选当前列表" : "全选当前列表", systemImage: allVisible ? "square" : "checkmark.square")
                }
                .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                .disabled(visibleIDs.isEmpty || selection.isEnqueuing)
                Spacer(minLength: 0)
                AnheBadge(text: "已选 \(chosen.count) 首")
            }
            .listRowBackground(AnheTheme.paper)
            .listRowSeparator(.hidden)
            if hiddenCount > 0 {
                AnheItemInfo(tone: .info, text: "其中 \(hiddenCount) 首不在当前显示列表中，批量操作仍会包含这些歌曲。")
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            if selection.isEnqueuing {
                HStack(spacing: 10) {
                    ProgressView().tint(AnheTheme.accent)
                    Text("正在检查离线歌曲…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                .frame(maxWidth: .infinity, minHeight: AppLayout.controlHeight)
                .anheCardSurface(radius: AnheShape.small)
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                    TrackBatchAction(title: "播放所选", symbol: "play.fill") { selection.play(tracks, shuffled: false, player: player) }
                    TrackBatchAction(title: "接下来播放", symbol: "text.insert") { selection.enqueue(tracks, next: true, player: player) }
                        .disabled(player.isRadio)
                    TrackBatchAction(title: "随机播放", symbol: "shuffle") { selection.play(tracks, shuffled: true, player: player) }
                    TrackBatchAction(title: "加入队列", symbol: "text.badge.plus") { selection.enqueue(tracks, player: player) }
                        .disabled(player.isRadio)
                    TrackBatchAction(title: "加入歌单", symbol: "music.note.list") {
                        selection.newPlaylistName = ""
                        selection.showDestinations = true
                    }
                    TrackBatchAction(title: allFavorite ? "取消所选收藏" : "收藏所选", symbol: allFavorite ? "heart.slash" : "heart") {
                        selection.setFavorite(tracks, to: !allFavorite, listening: listening)
                    }
                    .disabled(favorites.isEmpty)
                    if let removalTitle, let remove {
                        TrackBatchAction(title: removalTitle, symbol: "trash", destructive: true) { remove(selection.ids) }
                    }
                }
                .disabled(chosen.isEmpty)
                .padding(.vertical, 4)
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
            }
        } header: {
            AnheItemOuterTitle("批量操作 · 已选 \(chosen.count) 首")
        }
    }
}

private struct TrackSelectionDestinations: View {
    @EnvironmentObject private var playlists: LocalPlaylists
    @ObservedObject var selection: TrackSelectionState
    let tracks: [Track]
    let excludedPlaylist: UUID?

    var body: some View {
        let destinations = playlists.lists.filter { $0.id != excludedPlaylist }
        let emptySelection = selection.tracks(in: tracks).isEmpty
        NavigationStack {
            List {
                if let problem = playlists.problem {
                    Section {
                        AnheItemInfo(tone: .error, text: problem) { playlists.clearProblem() }
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                Section {
                    AnheItemEdit(title: "歌单名称", placeholder: "输入新歌单名称", text: $selection.newPlaylistName, symbol: "text.badge.plus")
                    Button { selection.createPlaylist(tracks, playlists: playlists) } label: {
                        Label("创建并加入所选歌曲", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AnheButtonStyle(kind: .primary))
                    .disabled(!LocalPlaylists.isValidName(selection.newPlaylistName) || emptySelection)
                } header: {
                    AnheItemOuterTitle("新建歌单")
                }
                .anheSettingsRowInsets()
                Section {
                    if destinations.isEmpty {
                        AnheItemRow(title: excludedPlaylist == nil ? "还没有歌单" : "没有其他歌单", symbol: "music.note.list")
                    }
                    ForEach(destinations) { destination in
                        Button { selection.add(tracks, to: destination.id, playlists: playlists) } label: {
                            AnheItemRow(title: destination.name, symbol: "music.note.list", value: "\(destination.tracks.count) 首")
                        }
                        .buttonStyle(AnheButtonStyle(kind: .plain))
                        .disabled(emptySelection)
                    }
                } header: {
                    AnheItemOuterTitle("已有歌单")
                }
                .anheSettingsRowInsets()
            }
            .anheSettingsListStyle()
            .navigationTitle("加入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .anheNavigationStyle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { selection.showDestinations = false } } }
        }
        .anheSheetStyle(detents: [.medium, .large])
        .tint(AnheTheme.accent)
    }
}

private struct TrackSelectionPresentation: ViewModifier {
    @ObservedObject var selection: TrackSelectionState
    let tracks: [Track]
    let excludedPlaylist: UUID?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $selection.showDestinations) {
                TrackSelectionDestinations(selection: selection, tracks: tracks, excludedPlaylist: excludedPlaylist)
            }
            .onAppear { selection.retain(tracks) }
            .onChange(of: tracks) { selection.retain($0) }
            .onDisappear { selection.cancelPending() }
    }
}

extension View {
    func trackSelection(_ selection: TrackSelectionState, tracks: [Track], excluding playlist: UUID? = nil) -> some View {
        modifier(TrackSelectionPresentation(selection: selection, tracks: tracks, excludedPlaylist: playlist))
    }
}

private struct TrackBatchAction: View {
    @Environment(\.isEnabled) private var isEnabled
    let title, symbol: String
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: AppLayout.itemIcon, weight: .medium))
                    .accessibilityHidden(true)
                Text(title)
                    .font(AnheTypography.sub.weight(.medium))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 74)
            .foregroundStyle(destructive ? AnheTheme.danger : AnheTheme.accent)
            .anheCardSurface(radius: AnheShape.small)
            .contentShape(RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous))
        }
        .buttonStyle(PlaybackContentButtonStyle(pressedScale: 0.97))
        .opacity(isEnabled ? 1 : 0.45)
    }
}

import SwiftUI
import UniformTypeIdentifiers

struct PlaylistsView: View {
    @EnvironmentObject private var playlists: LocalPlaylists
    @State private var showImport = false
    let open: (UUID) -> Void
    let create: () -> Void

    var body: some View {
        List {
            if let problem = playlists.problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            if playlists.lists.isEmpty {
                LibraryEntryLabel(title: "还没有歌单", symbol: "music.note.list", detail: "可以新建歌单，也可以导入已有歌单。")
            }
            ForEach(playlists.lists) { playlist in
                Button { open(playlist.id) } label: {
                    HStack(spacing: 8) {
                        LibraryEntryLabel(title: playlist.name, symbol: "music.note.list", detail: "\(playlist.tracks.count) 首")
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
            }
        }
        .anheLibraryListStyle()
        .navigationTitle("我的歌单").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { showImport = true } label: { Label("导入歌单", systemImage: "square.and.arrow.down") }
                Button(action: create) { Label("新建歌单", systemImage: "plus") }
            }
        }
        .tint(AnheTheme.accent)
        .sheet(isPresented: $showImport) { PlaylistImportView() }
    }
}

struct PlaylistImportView: View {
    private enum Input: String, CaseIterable, Identifiable {
        case link = "平台链接", file = "洛雪文件", m3u = "本地 M3U"
        var id: Self { self }
    }

    private enum OnlineItem {
        case playlist(PlaylistSearch.Item), chart(PublicCharts.Item)

        var title: String {
            switch self { case .playlist(let item): return item.title; case .chart(let item): return item.title }
        }
        var platform: MusicPlatform {
            switch self { case .playlist(let item): return item.platform; case .chart(let item): return item.platform }
        }
        var pageTitle: String {
            switch self { case .playlist: return "在线歌单"; case .chart: return "榜单详情" }
        }
        var collectionName: String {
            switch self { case .playlist: return "原歌单"; case .chart: return "原榜单" }
        }

        func browse(offset: Int) async throws -> OnlineCollectionPage {
            switch self {
            case .playlist(let item): return try await PublicPlaylistImport.browse(item, offset: offset)
            case .chart(let item): return try await PublicCharts.browse(item, offset: offset)
            }
        }
    }

    @EnvironmentObject private var playlists: LocalPlaylists
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var localMusic: LocalMusic
    @Environment(\.dismiss) private var dismiss
    @State private var input: Input = .link
    @State private var address = ""
    @State private var name = ""
    @State private var idPlatform: PublicPlaylistImport.Platform = .netease
    @State private var target: UUID?
    @State private var previews: [PlaylistImportPreview] = []
    @State private var selectedSheet = 0
    @State private var showFilePicker = false
    @State private var request: Task<Void, Never>?
    @State private var problem: String?
    @State private var pageProblem: String?
    @State private var nextOffset: Int?
    @State private var pageScope = 0
    private let onlineItem: OnlineItem?
    private var preview: PlaylistImportPreview? { previews.indices.contains(selectedSheet) ? previews[selectedSheet] : nil }

    init(onlineItem: PlaylistSearch.Item? = nil) { self.onlineItem = onlineItem.map(OnlineItem.playlist) }
    init(chart: PublicCharts.Item) { self.onlineItem = .chart(chart) }

    var body: some View {
        NavigationStack {
            Form {
                if let onlineItem {
                    Section {
                        PlaylistHero(title: onlineItem.title, subtitle: onlineItem.platform.title,
                                     symbol: onlineItem.pageTitle == "榜单详情" ? "chart.bar" : "music.note.list") {
                            if let preview, !preview.tracks.isEmpty {
                                PlaylistPlayButton { play(preview.tracks, at: 0) }
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        if problem != nil && preview == nil && request == nil {
                            Button("重试") { browse(onlineItem, offset: 0) }
                        }
                    }
                } else {
                    Picker("导入方式", selection: $input) {
                        ForEach(Input.allCases) { mode in Text(mode.rawValue).tag(mode) }
                    }
                    .pickerStyle(.segmented)
                    inputSection
                }
                if previews.count > 1 {
                    Picker("选择歌单", selection: $selectedSheet) {
                        ForEach(previews.indices, id: \.self) { index in
                            let item = previews[index]
                            Text("\(index + 1). \(item.title)（\(item.tracks.count) 首）").tag(index)
                        }
                    }
                }
                if let preview {
                    Section("预览") {
                        if onlineItem?.title != preview.title { Text(preview.title).font(.headline) }
                        if preview.total > preview.tracks.count {
                            Text(summary(for: preview))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if preview.tracks.isEmpty {
                            Text("没有可预览或导入的曲目。").foregroundStyle(.secondary)
                        }
                        if onlineItem != nil {
                            ForEach(preview.tracks.indices, id: \.self) { index in
                                Button { play(preview.tracks, at: index) } label: { trackLabel(preview.tracks[index]) }
                            }
                            if request == nil, let onlineItem, let nextOffset {
                                Button {
                                    browse(onlineItem, offset: nextOffset)
                                } label: {
                                    Label(pageProblem == nil ? "加载更多歌曲" : "重试加载更多", systemImage: "arrow.down.circle")
                                }.anhePaginationMarker()
                            }
                            if let pageProblem { Text(pageProblem).foregroundStyle(.secondary) }
                        } else {
                            ForEach(preview.tracks.prefix(5)) { trackLabel($0) }
                        }
                    }
                    if !preview.tracks.isEmpty { destinationSection(preview) }
                }
                if request != nil { ProgressView("正在读取歌单…") }
                if let problem { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            }
            .scrollContentBackground(.hidden)
            .background(AnheTheme.paper.ignoresSafeArea())
            .anheAutoPagination(enabled: canAutoPage, scope: pageScope, load: loadMore)
            .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item]) { result in
                guard input != .link else { return }
                switch result {
                case .success(let url): loadFile(url)
                case .failure: problem = "无法访问所选文件，请从「文件」中重新选择。"
                }
            }
            .onChange(of: input) { _ in resetPreview() }
            .onChange(of: address) { _ in resetPreview() }
            .onChange(of: idPlatform) { _ in resetPreview() }
            .onChange(of: selectedSheet) { _ in if previews.count > 1 { resetTarget() } }
            .onDisappear { request?.cancel(); request = nil }
            .task { if let onlineItem, preview == nil, request == nil, problem == nil { browse(onlineItem, offset: 0) } }
            .navigationTitle(onlineItem?.pageTitle ?? "导入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
        .tint(AnheTheme.accent)
    }

    private var canAutoPage: Bool {
        request == nil && nextOffset != nil && pageProblem == nil && preview?.tracks.isEmpty == false
    }

    private func loadMore() {
        guard canAutoPage, let onlineItem, let nextOffset else { return }
        browse(onlineItem, offset: nextOffset)
    }

    @ViewBuilder private var inputSection: some View {
        if input == .link {
            Section {
                TextField("歌单完整链接或 ID", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                if PublicPlaylistImport.isID(address.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    Picker("ID 所属平台", selection: $idPlatform) {
                        ForEach(PublicPlaylistImport.Platform.allCases) { platform in Text(platform.title).tag(platform) }
                    }
                }
                Button("读取歌单", action: loadLink)
                    .disabled(request != nil || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: { Text("支持网易云、QQ 音乐、酷我和酷狗公开歌单，不支持短链接。最多导入前 200 首，只保存曲目信息，不下载音频。") }
        } else if input == .file {
            Section {
                Button { showFilePicker = true } label: { Label("选择洛雪歌单文件", systemImage: "doc") }
                    .disabled(request != nil)
            } footer: { Text("支持导出的 .lxmc 和 .json（含 gzip），不支持设置或完整备份。文件及解压后内容均不能超过 8 MiB。") }
        } else {
            Section {
                Button { showFilePicker = true } label: { Label("选择 M3U 歌单文件", systemImage: "doc") }
                    .disabled(request != nil || localMusic.busy)
            } footer: { Text("请先把音频导入本地曲库。M3U 只匹配已导入歌曲，按原顺序预览；不会打开列表中的路径或网址。") }
        }
    }

    private func summary(for preview: PlaylistImportPreview) -> String {
        let skipped = preview.total - preview.tracks.count
        switch input {
        case .file: return "可导入 \(preview.tracks.count) 首，跳过 \(skipped) 条重复、无效或不支持的曲目。"
        case .m3u: return "已匹配 \(preview.tracks.count) 首，跳过 \(skipped) 条重复、未匹配或不支持的记录。"
        case .link:
            if let onlineItem { return "已加载 \(preview.tracks.count) 首 · \(onlineItem.collectionName) \(preview.total) 首" }
            return "原歌单 \(preview.total) 首，本次可导入 \(preview.tracks.count) 首。"
        }
    }

    private func destinationSection(_ preview: PlaylistImportPreview) -> some View {
        Section("导入到") {
            if !playlists.lists.isEmpty {
                Picker("目标歌单", selection: $target) {
                    Text("新建歌单").tag(nil as UUID?)
                    ForEach(playlists.lists) { playlist in Text(playlist.name).tag(Optional(playlist.id)) }
                }
            }
            if target == nil { TextField("本地歌单名称", text: $name) }
            let count = additionCount(preview)
            if count == 0 { Text("目标歌单已包含这些歌曲。").foregroundStyle(.secondary) }
            Button(target == nil ? "导入 \(count) 首" : "追加 \(count) 首") {
                let saved = target.map { playlists.add(preview.tracks, to: $0) }
                    ?? playlists.create(name, tracks: preview.tracks)
                if saved { dismiss() } else { problem = playlists.problem }
            }
            .disabled(count == 0)
        }
    }

    private func additionCount(_ preview: PlaylistImportPreview) -> Int {
        guard let target else { return preview.tracks.count }
        guard let playlist = playlists.lists.first(where: { $0.id == target }) else { return 0 }
        let existing = Set(playlist.tracks.map(\.id))
        return preview.tracks.lazy.filter { !existing.contains($0.id) }.count
    }

    private func resetPreview() {
        request?.cancel(); request = nil; previews = []; selectedSheet = 0; problem = nil
        nextOffset = nil; pageProblem = nil; pageScope &+= 1
    }

    private func resetTarget() {
        name = String((preview?.title ?? "").prefix(80)); target = nil; problem = nil
    }

    private func loadLink() {
        let text = address, platform = idPlatform
        read(failure: "无法读取歌单，请检查网络后重试。") {
            [try await PublicPlaylistImport.load(text, idPlatform: platform)]
        }
    }

    private func browse(_ item: OnlineItem, offset: Int) {
        guard request == nil, offset == 0 || offset == nextOffset else { return }
        pageScope &+= 1
        pageProblem = nil; problem = nil
        request = Task { @MainActor in
            do {
                let page = try await item.browse(offset: offset)
                guard !Task.isCancelled else { return }
                let previous = offset == 0 ? [] : (preview?.tracks ?? [])
                var seen = Set(previous.map(\.id))
                let songs = previous + page.tracks.filter { seen.insert($0.id).inserted }
                previews = [.init(title: preview?.title ?? page.title, tracks: songs, total: max(songs.count, page.total))]
                nextOffset = page.nextOffset
                if offset == 0 || previous.isEmpty && name.isEmpty { resetTarget() }
                AppDiagnostics.shared.record(.discovery, .pageLoaded, count: songs.count)
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? PlayerIssue)?.message ?? "无法读取\(item.pageTitle)，请检查网络后重试。"
                if offset == 0 { problem = message }
                else { pageProblem = message }
                AppDiagnostics.shared.record(.discovery, .pageFailed)
            }
            request = nil
        }
    }

    private func play(_ tracks: [Track], at index: Int) {
        player.play(tracks, from: index)
        dismiss()
    }

    private func loadFile(_ url: URL) {
        let mode = input, files = localMusic.files
        read(failure: "无法读取所选歌单文件。") {
            let worker = Task.detached(priority: .userInitiated) {
                if mode == .m3u { return [try M3UPlaylistFile.read(from: url, music: files)] }
                return try LXPlaylistFile.read(from: url)
            }
            return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        }
    }

    private func read(failure: String, _ load: @escaping () async throws -> [PlaylistImportPreview]) {
        resetPreview()
        request = Task { @MainActor in
            do {
                let result = try await load()
                guard !Task.isCancelled else { return }
                previews = result; resetTarget()
            } catch {
                guard !Task.isCancelled else { return }
                problem = (error as? PlayerIssue)?.message ?? failure
            }
            request = nil
        }
    }
}

struct PlaylistDetailView: View {
    private enum Removal {
        case playlist, tracks(Set<String>)

        var title: String {
            switch self {
            case .playlist: return "删除歌单？"
            case .tracks: return "从当前歌单移除所选歌曲？"
            }
        }
    }

    @EnvironmentObject private var playlists: LocalPlaylists
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var listening: ListeningLibrary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""
    @State private var sortOrder: PlaylistTrackBrowsing.Order = .original
    @State private var editMode: EditMode = .inactive
    @State private var isSelecting = false
    @State private var selection = PlaylistTrackSelection()
    @State private var showDestinations = false
    @State private var newPlaylistName = ""
    @State private var removal: Removal?
    @State private var enqueueRequest: Task<Void, Never>?
    @State private var batchStatus: String?
    @State private var renamed = ""
    @State private var showRename = false
    @State private var offlineRequest: Task<Void, Never>?
    @State private var showOfflineEmpty = false
    let id: UUID
    let createPlaylist: (Track) -> Void
    let close: () -> Void

    private var playlist: LocalPlaylists.Playlist? { playlists.lists.first { $0.id == id } }
    private var browsing: PlaylistTrackBrowsing { .init(query: query, order: sortOrder) }
    private var canEditOrder: Bool { !isSelecting && (playlist?.tracks.count ?? 0) > 1 && browsing.allowsManualReorder }
    private var selectedTracks: [Track] { selection.tracks(in: playlist?.tracks ?? []) }

    var body: some View {
        List {
            if let problem = playlists.problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            if let batchStatus { Text(batchStatus).font(.subheadline).foregroundStyle(.secondary) }
            if let playlist {
                let tracks = playlist.tracks
                if !isSelecting && (!browsing.isFiltering || tracks.isEmpty) {
                    playlistHero(name: playlist.name, tracks: tracks)
                }
                if tracks.isEmpty {
                    LibraryEntryLabel(title: "歌单里还没有歌曲", symbol: "music.note.list",
                                      detail: "长按搜索结果里的歌曲，即可将它加入这个歌单。")
                } else {
                    trackSection(tracks)
                }
            }
        }
        .environment(\.editMode, $editMode)
        .anheLibraryListStyle()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索歌名或歌手")
        .navigationTitle(playlist?.name ?? "歌单").navigationBarTitleDisplayMode(.inline)
        .toolbar { detailToolbar }
        .tint(AnheTheme.accent)
        .alert("重命名歌单", isPresented: $showRename) {
            TextField("歌单名称", text: $renamed)
            Button("保存") { playlists.rename(id, to: renamed) }
            Button("取消", role: .cancel) { }
        }
        .alert("没有离线可用歌曲", isPresented: $showOfflineEmpty) {
            Button("知道了", role: .cancel) { }
        } message: { Text("可先导入本地音频，或长按在线曲目逐首下载。当前播放未改变。") }
        .confirmationDialog(removal?.title ?? "确认移除", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { target in
            switch target {
            case .playlist:
                Button("删除", role: .destructive) {
                    playlists.remove(id)
                    if playlist == nil { close() }
                }
            case .tracks(let ids):
                Button("移除", role: .destructive) { removeSelection(ids) }
            }
            Button("取消", role: .cancel) { }
        } message: { _ in Text("不会删除音频、收藏、播放历史或在播队列中的歌曲。") }
        .sheet(isPresented: $showDestinations) { batchDestinations }
        .onDisappear { cancelOfflineRequest(); cancelEnqueueRequest() }
        .onChange(of: playlist?.tracks) { tracks in
            cancelOfflineRequest()
            selection.retain(tracks ?? [])
            if tracks?.isEmpty != false { endSelection() }
        }
        .onChange(of: canEditOrder) { if !$0 { editMode = .inactive } }
    }

    @ToolbarContentBuilder private var detailToolbar: some ToolbarContent {
        if let playlist {
            ToolbarItemGroup(placement: .primaryAction) {
                if isSelecting {
                    Button("完成", action: endSelection)
                } else if canEditOrder {
                    Button(editMode.isEditing ? "完成" : "编辑") {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    }
                }
                if !playlist.tracks.isEmpty { sortMenu }
                if !isSelecting {
                    Menu {
                        if !playlist.tracks.isEmpty && !editMode.isEditing {
                            Button(action: beginSelection) { Label("多选", systemImage: "checkmark.circle") }
                        }
                        Button { renamed = playlist.name; showRename = true } label: { Label("重命名", systemImage: "pencil") }
                        Button(role: .destructive) { removal = .playlist } label: { Label("删除歌单", systemImage: "trash") }
                    } label: { Label("歌单选项", systemImage: "ellipsis.circle") }
                }
            }
        }
    }

    private func playlistHero(name: String, tracks: [Track]) -> some View {
        PlaylistHero(title: name, subtitle: "我的歌单 · \(tracks.count) 首",
                     symbol: "music.note.list", firstTrack: tracks.first) {
            if !tracks.isEmpty {
                PlaylistPlayButton { player.play(tracks, from: 0) }
                Button { playOffline(tracks) } label: {
                    if offlineRequest == nil {
                        Label("只播放离线可用歌曲", systemImage: "wifi.slash")
                            .font(.subheadline.weight(.semibold))
                    } else {
                        ProgressView("正在检查离线歌曲…")
                    }
                }
                .buttonStyle(.borderless)
                .tint(.white)
                .frame(minHeight: 44)
                .disabled(offlineRequest != nil)
            }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private func trackSection(_ tracks: [Track]) -> some View {
        let browsing = self.browsing
        let visible = browsing.visibleTracks(in: tracks)
        let countLabel = browsing.isFiltering ? "搜索结果" : "歌曲"
        let moveDisabled = !canEditOrder
        if isSelecting { batchControls(visible) }
        Section("\(countLabel) · \(visible.count) 首") {
            if visible.isEmpty {
                LibraryEntryLabel(title: "没有匹配的歌曲", symbol: "magnifyingglass")
            }
            ForEach(visible) { track in
                if isSelecting {
                    selectionRow(track).moveDisabled(true)
                } else {
                    SongListRow(track: track, createPlaylist: createPlaylist) {
                        if let position = tracks.firstIndex(where: { $0.id == track.id }) { player.play(tracks, from: position) }
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        Button(role: .destructive) { playlists.removeTrack(track.id, from: id) } label: {
                            Label("移除", systemImage: "trash")
                        }
                    }
                    .moveDisabled(moveDisabled)
                }
            }
            .onMove { offsets, destination in
                // 拖动索引只适用于当前完整且未排序的快照。
                guard !moveDisabled, canEditOrder, playlist?.tracks == tracks else { return }
                playlists.moveTracks(in: id, from: offsets, to: destination)
            }
        }
    }

    private func selectionRow(_ track: Track) -> some View {
        let selected = selection.ids.contains(track.id)
        return Button { selection.toggle(track.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? AnheTheme.accent : Color.secondary)
                    .accessibilityHidden(true)
                trackLabel(track)
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(enqueueRequest != nil)
    }

    private func batchControls(_ visible: [Track]) -> some View {
        let visibleIDs = Set(visible.map(\.id))
        let allVisible = !visibleIDs.isEmpty && visibleIDs.isSubset(of: selection.ids)
        let selectedCount = selection.ids.count
        let favorites = selectedTracks.filter { $0.source != "demo" && !$0.isRadio }
        let favoriteIDs = Set(listening.favorites.map(\.id))
        let allFavorite = !favorites.isEmpty && favorites.allSatisfy { favoriteIDs.contains($0.id) }
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : (dynamicTypeSize >= .xxLarge ? 2 : 3)
        return Section("已选 \(selectedCount) 首") {
            Button {
                selection.toggleVisible(visibleIDs)
            } label: {
                Label(allVisible ? "取消全选当前列表" : "全选当前列表", systemImage: allVisible ? "square" : "checkmark.square")
            }
            .disabled(visibleIDs.isEmpty || enqueueRequest != nil)
            if enqueueRequest != nil {
                ProgressView("正在检查离线歌曲…")
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                    PlaylistBatchAction(title: "播放所选", symbol: "play.fill") { playSelection(shuffled: false) }
                    PlaylistBatchAction(title: "接下来播放", symbol: "text.insert") { enqueueSelection(next: true) }
                        .disabled(player.isRadio)
                    PlaylistBatchAction(title: "随机播放", symbol: "shuffle") { playSelection(shuffled: true) }
                    PlaylistBatchAction(title: "加入队列", symbol: "text.badge.plus") { enqueueSelection() }
                        .disabled(player.isRadio)
                    PlaylistBatchAction(title: "加入歌单", symbol: "music.note.list") {
                        newPlaylistName = ""; showDestinations = true
                    }
                    PlaylistBatchAction(title: allFavorite ? "取消所选收藏" : "收藏所选", symbol: allFavorite ? "heart.slash" : "heart") {
                        setSelectionFavorite(!allFavorite)
                    }
                    .disabled(favorites.isEmpty)
                    PlaylistBatchAction(title: "从歌单移除", symbol: "trash", destructive: true) { removal = .tracks(selection.ids) }
                }
                .disabled(selectedCount == 0)
                .padding(.vertical, 4)
            }
        }
    }

    private var batchDestinations: some View {
        let destinations = playlists.lists.filter { $0.id != id }
        return NavigationStack {
            List {
                if let problem = playlists.problem {
                    Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                }
                Section("新建歌单") {
                    TextField("歌单名称", text: $newPlaylistName)
                    Button(action: createFromSelection) { Label("创建并加入所选歌曲", systemImage: "plus") }
                        .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedTracks.isEmpty)
                }
                Section("已有歌单") {
                    if destinations.isEmpty {
                        LibraryEntryLabel(title: "没有其他歌单", symbol: "music.note.list")
                    }
                    ForEach(destinations) { destination in
                        Button {
                            addSelection(to: destination.id)
                        } label: {
                            LibraryEntryLabel(title: destination.name, symbol: "music.note.list", detail: "\(destination.tracks.count) 首")
                        }
                        .disabled(selectedTracks.isEmpty)
                    }
                }
            }
            .anheLibraryListStyle()
            .navigationTitle("加入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { showDestinations = false } } }
        }
        .tint(AnheTheme.accent)
    }

    private func beginSelection() {
        cancelOfflineRequest()
        editMode = .inactive
        selection = PlaylistTrackSelection()
        batchStatus = nil
        isSelecting = true
    }

    private func endSelection() {
        cancelEnqueueRequest()
        showDestinations = false
        removal = nil
        isSelecting = false
        selection = PlaylistTrackSelection()
    }

    private func addSelection(to destinationID: UUID) {
        let chosen = selectedTracks
        guard !chosen.isEmpty, destinationID != id,
              let destination = playlists.lists.first(where: { $0.id == destinationID }) else { return }
        let existing = Set(destination.tracks.map(\.id))
        let newTracks = chosen.filter { !existing.contains($0.id) }
        guard playlists.add(newTracks, to: destinationID) else { return }
        batchStatus = newTracks.isEmpty ? "所选歌曲已在目标歌单中。" : "已加入 \(newTracks.count) 首，跳过 \(chosen.count - newTracks.count) 首重复歌曲。"
        endSelection()
    }

    private func removeSelection(_ ids: Set<String>) {
        let count = playlist?.tracks.filter { ids.contains($0.id) }.count ?? 0
        guard count > 0, playlists.removeTracks(ids, from: id) else { return }
        batchStatus = "已从当前歌单移除 \(count) 首。"
        endSelection()
    }

    private func playSelection(shuffled: Bool) {
        let chosen = selectedTracks
        guard !chosen.isEmpty else { return }
        cancelOfflineRequest()
        if shuffled { player.playShuffled(chosen) }
        else { player.play(chosen, from: 0) }
        endSelection()
        batchStatus = shuffled ? "正在随机播放所选 \(chosen.count) 首歌曲。" : "已播放所选 \(chosen.count) 首歌曲。"
    }

    private func setSelectionFavorite(_ favorite: Bool) {
        let chosen = selectedTracks.filter { $0.source != "demo" && !$0.isRadio }
        guard !chosen.isEmpty else { return }
        guard listening.setFavorite(chosen, to: favorite) else {
            batchStatus = listening.problem ?? "无法更新所选歌曲的收藏。"
            return
        }
        batchStatus = favorite ? "所选歌曲已收藏。" : "已取消所选歌曲的收藏。"
    }

    private func createFromSelection() {
        let chosen = selectedTracks
        guard !chosen.isEmpty, playlists.create(newPlaylistName, tracks: chosen) else { return }
        batchStatus = "已新建歌单并加入 \(chosen.count) 首歌曲。"
        endSelection()
    }

    private func enqueueSelection(next: Bool = false) {
        let chosen = selectedTracks
        guard !chosen.isEmpty, enqueueRequest == nil else { return }
        batchStatus = nil
        enqueueRequest = Task { @MainActor in
            let count = await player.enqueue(chosen, next: next)
            guard !Task.isCancelled else { return }
            enqueueRequest = nil
            guard let count else {
                batchStatus = "播放队列已变化，未加入所选歌曲。"
                return
            }
            if count == 0 {
                batchStatus = "所选歌曲无法加入当前队列。"
            } else {
                let action = next ? "已设为接下来播放" : "已加入播放队列"
                batchStatus = count == chosen.count ? "\(action) \(count) 首。"
                    : "\(action) \(count) 首，跳过 \(chosen.count - count) 首不可用歌曲。"
                endSelection()
            }
        }
    }

    private func cancelEnqueueRequest() {
        enqueueRequest?.cancel(); enqueueRequest = nil
    }

    private var sortMenu: some View {
        Menu {
            Picker("歌曲排序", selection: $sortOrder) {
                ForEach(PlaylistTrackBrowsing.Order.allCases, id: \.self) { order in
                    Text(sortTitle(order)).tag(order)
                }
            }
        } label: {
            Label("歌曲排序", systemImage: "arrow.up.arrow.down")
        }
        .accessibilityValue(Text(sortTitle(sortOrder)))
    }

    private func sortTitle(_ order: PlaylistTrackBrowsing.Order) -> String {
        switch order {
        case .original: return "原顺序"
        case .titleAscending: return "歌名升序"
        case .titleDescending: return "歌名降序"
        case .artistAscending: return "歌手升序"
        case .artistDescending: return "歌手降序"
        }
    }

    private func playOffline(_ tracks: [Track]) {
        offlineRequest = Task { @MainActor in
            let count = await player.playOffline(tracks)
            guard !Task.isCancelled else { return }
            offlineRequest = nil
            if count == 0 { showOfflineEmpty = true }
        }
    }

    private func cancelOfflineRequest() {
        offlineRequest?.cancel(); offlineRequest = nil
    }
}

private struct PlaylistBatchAction: View {
    @Environment(\.isEnabled) private var isEnabled
    let title, symbol: String
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.title3).accessibilityHidden(true)
                Text(title).font(.subheadline).multilineTextAlignment(.center)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 76)
            .foregroundStyle(destructive ? Color.red : AnheTheme.accent)
            .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: 13))
            .contentShape(RoundedRectangle(cornerRadius: 13))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

private struct PlaylistHero<Actions: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let title, subtitle, symbol: String
    var firstTrack: Track? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            if let firstTrack, firstTrack.isLocal {
                TrackThumbnail(track: firstTrack, edge: 153, radius: 14)
            } else {
                Image("DiscoveryPlaylists").resizable().scaledToFill()
                    .frame(width: 153, height: 153)
                    .overlay { Color.black.opacity(0.16) }
                    .overlay {
                        Image(systemName: symbol).font(.system(size: 37, weight: .semibold))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
            }
            VStack(spacing: 5) {
                Text(title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.82))
            }
            .multilineTextAlignment(.center)
            actions()
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                AnheTheme.playerBase
                if !reduceTransparency, contrast == .standard {
                    LinearGradient(colors: [AnheTheme.color(0x3E3B77), AnheTheme.playerBase],
                                   startPoint: .topTrailing, endPoint: .bottomLeading)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 23))
    }
}

private struct PlaylistPlayButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("按顺序播放", systemImage: "play.fill")
                .font(.headline).foregroundStyle(.black)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .frame(minHeight: 48)
                .frame(maxWidth: 244)
                .background(.white, in: Capsule())
        }
        .buttonStyle(.borderless)
    }
}

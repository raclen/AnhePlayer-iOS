import SwiftUI
import UniformTypeIdentifiers

struct PlaylistsView: View {
    private enum Sheet: Identifiable {
        case importPlaylist
        case favorite(OnlinePlaylistFavorite)

        var id: String {
            switch self {
            case .importPlaylist: return "import"
            case .favorite(let item): return "favorite:\(item.id)"
            }
        }
    }

    @EnvironmentObject private var playlists: LocalPlaylists
    @EnvironmentObject private var onlineFavorites: OnlinePlaylistFavorites
    @State private var sheet: Sheet?
    @State private var removal: OnlinePlaylistFavorite?
    @State private var removedTitle = ""
    let open: (UUID) -> Void
    let create: () -> Void
    var openFavorites: (() -> Void)? = nil

    var body: some View {
        List {
            if let openFavorites {
                Button(action: openFavorites) {
                    HStack(spacing: 8) {
                        LibraryEntryLabel(title: "我的收藏", symbol: "heart.fill")
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            .foregroundStyle(AnheTheme.subText.opacity(0.6)).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
            }
            if let problem = playlists.problem {
                AnheItemInfo(tone: .error, text: problem) { playlists.clearProblem() }
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            if let problem = onlineFavorites.problem {
                AnheItemInfo(tone: .error, text: problem)
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            if !onlineFavorites.items.isEmpty {
                Section {
                    ForEach(onlineFavorites.items) { item in
                        Button { sheet = .favorite(item) } label: {
                            HStack(spacing: 12) {
                                PublicCollectionArtwork(artwork: item.artworkURL, symbol: "music.note.list", size: AppLayout.thumbnail)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).font(AnheTypography.main).foregroundStyle(AnheTheme.text).lineLimit(2)
                                    let detail = [item.platform.title, item.songCount.map { "\($0) 首" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                                    if !detail.isEmpty {
                                        Text(detail).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                                    .foregroundStyle(AnheTheme.subText.opacity(0.6)).accessibilityHidden(true)
                            }
                            .frame(minHeight: AppLayout.rowHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(AnheButtonStyle(kind: .plain))
                        .accessibilityLabel("打开在线歌单：\(item.title)")
                        .contextMenu {
                            Button(role: .destructive) { removal = item } label: {
                                Label("取消收藏", systemImage: "star.slash")
                            }
                        }
                    }
                } header: {
                    AnheItemOuterTitle("收藏的在线歌单")
                }
            }
            Section {
                if playlists.lists.isEmpty {
                    AnheStateCard(symbol: "music.note.list", title: "还没有本地歌单",
                                  message: "可以新建歌单，或从平台链接、洛雪文件与 M3U 导入。",
                                  actionTitle: "新建歌单", action: create)
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
                ForEach(playlists.lists) { playlist in
                    Button { open(playlist.id) } label: {
                        HStack(spacing: 8) {
                            LibraryEntryLabel(title: playlist.name, symbol: "music.note.list", detail: "\(playlist.tracks.count) 首")
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                                .foregroundStyle(AnheTheme.subText.opacity(0.6))
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(AnheButtonStyle(kind: .plain))
                }
            } header: {
                if !onlineFavorites.items.isEmpty {
                    AnheItemOuterTitle("本地歌单")
                }
            }
        }
        .anheLibraryListStyle()
        .navigationTitle("歌单").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { sheet = .importPlaylist } label: { Label("导入歌单", systemImage: "square.and.arrow.down") }
                Button(action: create) { Label("新建歌单", systemImage: "plus") }
            }
        }
        .tint(AnheTheme.accent)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .importPlaylist:
                PlaylistImportView().anheSheetStyle()
            case .favorite(let favorite):
                PlaylistImportView(onlineItem: favorite.item,
                                   metadata: .init(artwork: favorite.artworkURL)).anheSheetStyle()
            }
        }
        .confirmationDialog("取消收藏这个在线歌单？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible) {
            Button("取消收藏", role: .destructive) {
                if let removal { _ = onlineFavorites.remove(removal) }
                removal = nil
            }
            Button("保留", role: .cancel) { removal = nil }
        } message: {
            Text("只会删除“\(removedTitle)”的本机收藏入口，不改动本地歌单、WebDAV 或原平台歌单。")
        }
        .onChange(of: removal) { value in if let value { removedTitle = value.title } }
        .onDisappear { playlists.clearProblem() }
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
        var artwork: URL? {
            switch self { case .playlist: return nil; case .chart(let item): return item.artwork }
        }
        var description: String {
            switch self { case .playlist: return ""; case .chart(let item): return item.description }
        }
        var isChart: Bool {
            switch self { case .chart: return true; case .playlist: return false }
        }
        var item: PlaylistSearch.Item? {
            switch self { case .playlist(let item): return item; case .chart: return nil }
        }

        func browse(offset: Int) async throws -> OnlineCollectionPage {
            switch self {
            case .playlist(let item): return try await PublicPlaylistImport.browse(item, offset: offset)
            case .chart(let item): return try await PublicCharts.browse(item, offset: offset)
            }
        }
    }

    @EnvironmentObject private var playlists: LocalPlaylists
    @EnvironmentObject private var onlineFavorites: OnlinePlaylistFavorites
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var localMusic: LocalMusic
    @Environment(\.dismiss) private var dismiss
    @State private var input: Input = .link
    @State private var address = ""
    @State private var name = ""
    @State private var idPlatform: PublicPlaylistImport.Platform = .netease
    @State private var target: UUID?
    @State private var previews: [PlaylistImportPreview] = []
    @State private var previewHasCatalogArtwork = false
    @State private var selectedSheet = 0
    @State private var filePicker: Input?
    @State private var pickerTrace: AppDiagnostics.Trace?
    @State private var previewTrace: AppDiagnostics.Trace?
    @State private var request: Task<Void, Never>?
    @State private var problem: String?
    @State private var pageProblem: String?
    @State private var nextOffset: Int?
    @State private var pageScope = 0
    @State private var metadata = PublicCollectionMetadata()
    @State private var failedOffset: Int?
    private let onlineItem: OnlineItem?
    private var preview: PlaylistImportPreview? { previews.indices.contains(selectedSheet) ? previews[selectedSheet] : nil }

    init(onlineItem: PlaylistSearch.Item? = nil, metadata: PublicCollectionMetadata = .init()) {
        self.onlineItem = onlineItem.map(OnlineItem.playlist)
        _metadata = State(initialValue: metadata)
    }
    init(chart: PublicCharts.Item) { self.onlineItem = .chart(chart) }

    var body: some View {
        NavigationStack {
            Form {
                if let onlineItem {
                    Section {
                        PublicCollectionHeader(title: preview?.title ?? onlineItem.title,
                                               subtitle: "\(onlineItem.platform.title)" + (preview.map { " · 已加载 \($0.tracks.count) / \($0.total) 首" } ?? ""),
                                               artwork: metadata.artwork ?? onlineItem.artwork,
                                               description: metadata.description.isEmpty ? onlineItem.description : metadata.description,
                                               symbol: onlineItem.isChart ? "chart.bar" : "music.note.list") {
                            HStack(spacing: 10) {
                                if let preview, !preview.tracks.isEmpty {
                                    Button { play(preview.tracks, at: 0) } label: {
                                        Label("按顺序播放", systemImage: "play.fill")
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(AnheButtonStyle(kind: .primary, compact: true))
                                }
                                if !onlineItem.isChart {
                                    let starred = onlineItem.item.map { onlineFavorites.contains($0) } ?? false
                                    Button {
                                        if let item = onlineItem.item {
                                            _ = onlineFavorites.toggle(item, artwork: (metadata.artwork ?? onlineItem.artwork)?.absoluteString)
                                        }
                                    } label: {
                                        Label(starred ? "已收藏" : "收藏歌单", systemImage: starred ? "star.fill" : "star")
                                    }
                                    .buttonStyle(AnheButtonStyle(kind: starred ? .secondary : .subtle, compact: true))
                                    .accessibilityLabel(starred ? "取消收藏歌单" : "收藏歌单")
                                }
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        if problem != nil && preview == nil && request == nil {
                            Button("重试") { browse(onlineItem, offset: 0) }
                                .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                        }
                    }
                } else {
                    AnheSegmentedPicker(options: Input.allCases, selection: $input, title: { $0.rawValue })
                        .accessibilityLabel("导入方式")
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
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
                    Section {
                        if onlineItem?.title != preview.title {
                            Text(preview.title).font(AnheTypography.main.weight(.semibold)).foregroundStyle(AnheTheme.text)
                        }
                        if preview.total > preview.tracks.count {
                            Text(summary(for: preview))
                                .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                        if preview.tracks.isEmpty {
                            Text("没有可预览或导入的曲目。").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                        if onlineItem != nil {
                            ForEach(preview.tracks.indices, id: \.self) { index in
                                let song = preview.tracks[index]
                                Button { play(preview.tracks, at: index) } label: {
                                    HStack(spacing: 8) {
                                        if onlineItem?.isChart == true {
                                            Text(metadata.ranks[song.id].map(String.init) ?? "—")
                                                .font(AnheTypography.sub.monospacedDigit().weight((metadata.ranks[song.id] ?? Int.max) <= 3 ? .bold : .regular))
                                                .foregroundStyle((metadata.ranks[song.id] ?? Int.max) <= 3 ? AnheTheme.accent : AnheTheme.subText)
                                                .frame(minWidth: 28)
                                                .accessibilityLabel(metadata.ranks[song.id].map { "第 \($0) 名" } ?? "名次未知")
                                        }
                                        trackLabel(song, catalogArtwork: true)
                                        Text(song.seconds > 0 ? String(format: "%d:%02d", song.seconds / 60, song.seconds % 60) : "—")
                                            .font(AnheTypography.badge.monospacedDigit()).foregroundStyle(AnheTheme.subText)
                                            .accessibilityLabel(song.seconds > 0 ? "时长 \(song.seconds / 60) 分 \(song.seconds % 60) 秒" : "时长未知")
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(AnheButtonStyle(kind: .plain))
                            }
                            if request == nil, let onlineItem, let retryOffset = failedOffset ?? nextOffset {
                                AnhePaginationFooter(
                                    loading: false,
                                    error: pageProblem,
                                    hasMore: true,
                                    loadMore: { browse(onlineItem, offset: retryOffset) }
                                )
                            } else if let pageProblem {
                                AnheItemInfo(tone: .warning, text: pageProblem, rounded: false)
                            }
                        } else {
                            // 从本地文件导入时，预览不访问文件携带的图片地址。
                            ForEach(preview.tracks.prefix(5)) { trackLabel($0, catalogArtwork: input == .link && previewHasCatalogArtwork) }
                        }
                    } header: {
                        AnheItemOuterTitle("预览")
                    }
                    .anheSettingsRowInsets()
                    if !preview.tracks.isEmpty { destinationSection(preview) }
                }
                if request != nil {
                    HStack(spacing: 10) {
                        ProgressView().tint(AnheTheme.accent)
                        Text("正在读取歌单…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    }
                    .frame(minHeight: AppLayout.controlHeight)
                }
                if let problem {
                    AnheItemInfo(tone: .error, text: problem, rounded: false)
                }
            }
            .anheSettingsListStyle()
            .anheAutoPagination(enabled: canAutoPage, scope: pageScope, load: loadMore)
            .refreshable {
                guard let onlineItem else { return }
                request?.cancel(); request = nil
                browse(onlineItem, offset: 0)
                await request?.value
            }
            .onChange(of: input) { _ in resetPreview() }
            .onChange(of: address) { _ in resetPreview() }
            .onChange(of: idPlatform) { _ in resetPreview() }
            .onChange(of: selectedSheet) { _ in if previews.count > 1 { resetTarget() } }
            .onAppear { if onlineItem == nil { AppDiagnostics.shared.record(.playlistImport, .page) } }
            .onDisappear { request?.cancel(); request = nil }
            .task { if let onlineItem, preview == nil, request == nil, problem == nil { browse(onlineItem, offset: 0) } }
            .navigationTitle(onlineItem?.pageTitle ?? "导入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(AnheIconButtonStyle()).accessibilityLabel("关闭歌单导入")
                }
            }
        }
        .anheNavigationStyle()
        .tint(AnheTheme.accent)
        .sheet(item: $filePicker, onDismiss: {
            AppDiagnostics.shared.record(.playlistImport, .filePickerClosed, trace: pickerTrace)
            pickerTrace = nil
        }) { mode in
            let trace = pickerTrace
            SingleFileImportPicker(contentTypes: fileTypes(for: mode)) { url in
                filePicker = nil
                guard let url else {
                    AppDiagnostics.shared.record(.playlistImport, .pickerCancelled, trace: trace)
                    return
                }
                guard input == mode else { return }
                let type = AppDiagnostics.FileType(rawValue: url.pathExtension.lowercased()) ?? .other
                AppDiagnostics.shared.record(.playlistImport, .filesSelected, count: 1, trace: trace, fileType: type)
                loadFile(url, trace: trace)
            }
            .onAppear { AppDiagnostics.shared.record(.playlistImport, .pickerShown, trace: trace) }
        }
    }

    private var canAutoPage: Bool {
        request == nil && nextOffset != nil && failedOffset == nil && pageProblem == nil && preview?.tracks.isEmpty == false
    }

    private func loadMore() {
        guard canAutoPage, let onlineItem, let nextOffset else { return }
        browse(onlineItem, offset: nextOffset)
    }

    @ViewBuilder private var inputSection: some View {
        if input == .link {
            Section {
                AnheItemEdit(title: "链接或 ID", placeholder: "歌单完整链接或 ID", text: $address, symbol: "link")
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                if PublicPlaylistImport.isID(address.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    Picker("ID 所属平台", selection: $idPlatform) {
                        ForEach(PublicPlaylistImport.Platform.allCases) { platform in Text(platform.title).tag(platform) }
                    }
                }
                Button(action: loadLink) {
                    Text("读取歌单").frame(maxWidth: .infinity)
                }
                .buttonStyle(AnheButtonStyle(kind: .primary))
                .disabled(request != nil || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                AnheItemOuterTip("支持网易云、QQ 音乐、酷我和酷狗公开歌单，不支持短链接。最多导入前 200 首，只保存曲目信息，不下载音频。")
            }
            .anheSettingsRowInsets()
        } else if input == .file {
            Section {
                Button(action: chooseFile) {
                    Label("选择洛雪歌单文件", systemImage: "doc").frame(maxWidth: .infinity)
                }
                .buttonStyle(AnheButtonStyle(kind: .primary))
                .disabled(request != nil || pickerTrace != nil)
            } footer: {
                AnheItemOuterTip("支持导出的 .lxmc 和 .json（含 gzip），不支持设置或完整备份。文件及解压后内容均不能超过 8 MiB。若文件无法选取，请先存到「我的 iPhone」再试。")
            }
            .anheSettingsRowInsets()
        } else {
            Section {
                Button(action: chooseFile) {
                    Label("选择 M3U 歌单文件", systemImage: "doc").frame(maxWidth: .infinity)
                }
                .buttonStyle(AnheButtonStyle(kind: .primary))
                .disabled(request != nil || pickerTrace != nil || localMusic.busy)
            } footer: {
                AnheItemOuterTip("请先把音频导入本地曲库。M3U 只匹配已导入歌曲，按原顺序预览；不会打开列表中的路径或网址。")
            }
            .anheSettingsRowInsets()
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
        Section {
            if !playlists.lists.isEmpty {
                Picker("目标歌单", selection: $target) {
                    Text("新建歌单").tag(nil as UUID?)
                    ForEach(playlists.lists) { playlist in Text(playlist.name).tag(Optional(playlist.id)) }
                }
            }
            if target == nil {
                AnheItemEdit(title: "本地歌单名称", placeholder: "输入歌单名称", text: $name, symbol: "music.note.list")
            }
            let count = additionCount(preview)
            if count == 0 {
                AnheItemInfo(tone: .info, text: "目标歌单已包含这些歌曲。", rounded: false)
            }
            Button {
                let saved = target.map { playlists.add(preview.tracks, to: $0) }
                    ?? playlists.create(name, tracks: preview.tracks)
                AppDiagnostics.shared.record(.playlistImport, saved ? .importSaved : .importFailed,
                                             count: count, trace: previewTrace, reason: saved ? nil : .saveFailed)
                if saved { dismiss() } else { problem = playlists.problem }
            } label: {
                Text(target == nil ? "导入 \(count) 首" : "追加 \(count) 首")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(AnheButtonStyle(kind: .primary))
            .disabled(count == 0 || (target == nil && !LocalPlaylists.isValidName(name)))
        } header: {
            AnheItemOuterTitle("导入到")
        }
        .anheSettingsRowInsets()
    }

    private func additionCount(_ preview: PlaylistImportPreview) -> Int {
        guard let target else { return preview.tracks.count }
        guard let playlist = playlists.lists.first(where: { $0.id == target }) else { return 0 }
        let existing = Set(playlist.tracks.map(\.id))
        return preview.tracks.lazy.filter { !existing.contains($0.id) }.count
    }

    private func resetPreview() {
        request?.cancel(); request = nil; previews = []; selectedSheet = 0; problem = nil
        previewTrace = nil
        previewHasCatalogArtwork = false
        nextOffset = nil; pageProblem = nil; pageScope &+= 1
        metadata = .init(); failedOffset = nil
    }

    private func resetTarget() {
        name = String((preview?.title ?? "").prefix(80)); target = nil; problem = nil
    }

    private func loadLink() {
        let text = address, platform = idPlatform
        read(failure: "无法读取歌单，请检查网络后重试。", trace: AppDiagnostics.shared.newTrace(.link), catalogArtwork: true) {
            [try await PublicPlaylistImport.load(text, idPlatform: platform)]
        }
    }

    private func browse(_ item: OnlineItem, offset: Int) {
        guard request == nil, offset == 0 || offset == nextOffset || offset == failedOffset else { return }
        pageScope &+= 1
        let scope = pageScope
        pageProblem = nil; problem = nil
        request = Task { @MainActor in
            do {
                let page = try await item.browse(offset: offset)
                guard !Task.isCancelled, scope == pageScope else { return }
                let previous = offset == 0 ? [] : (preview?.tracks ?? [])
                var seen = Set(previous.map(\.id))
                let songs = previous + page.tracks.filter { seen.insert($0.id).inserted }
                previews = [.init(title: offset == 0 ? page.title : (preview?.title ?? page.title), tracks: songs, total: max(songs.count, page.total))]
                if offset == 0 {
                    let old = metadata
                    metadata = page.metadata
                    if metadata.artwork == nil { metadata.artwork = old.artwork }
                    if metadata.description.isEmpty { metadata.description = old.description }
                }
                else {
                    if metadata.artwork == nil { metadata.artwork = page.metadata.artwork }
                    if metadata.description.isEmpty { metadata.description = page.metadata.description }
                    metadata.ranks.merge(page.metadata.ranks, uniquingKeysWith: { first, _ in first })
                }
                nextOffset = page.nextOffset
                failedOffset = nil
                if name.isEmpty { resetTarget() }
                AppDiagnostics.shared.record(.discovery, .pageLoaded, count: songs.count)
            } catch {
                guard !Task.isCancelled, scope == pageScope else { return }
                let message = (error as? PlayerIssue)?.message ?? "无法读取\(item.pageTitle)，请检查网络后重试。"
                failedOffset = offset
                if preview == nil { problem = message } else { pageProblem = message }
                AppDiagnostics.shared.record(.discovery, .pageFailed, reason: .classify(error))
            }
            request = nil
        }
    }

    private func play(_ tracks: [Track], at index: Int) {
        player.play(tracks, from: index)
        dismiss()
    }

    private func chooseFile() {
        // 选择回调先于关闭动画完成，等 onDismiss 记录完旧操作再允许下次选择。
        guard input != .link, filePicker == nil, pickerTrace == nil, request == nil else { return }
        pickerTrace = AppDiagnostics.shared.newTrace(input == .file ? .lx : .m3u)
        AppDiagnostics.shared.record(.playlistImport, .chooseFiles, trace: pickerTrace)
        filePicker = input
    }

    private func fileTypes(for mode: Input) -> [UTType] {
        guard mode == .file else { return [.item] }
        // 部分提供方只报告通用数据或压缩文件类型，仍在读取时校验扩展名和内容。
        return [UTType(importedAs: "cc.loc.anheplayer.lxmc", conformingTo: .data), .json, .data]
    }

    private func loadFile(_ url: URL, trace: AppDiagnostics.Trace?) {
        let mode = input, files = localMusic.files
        read(failure: "无法读取所选歌单文件。", trace: trace) {
            let worker = Task.detached(priority: .userInitiated) {
                if mode == .m3u { return [try M3UPlaylistFile.read(from: url, music: files)] }
                return try LXPlaylistFile.read(from: url)
            }
            return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        }
    }

    private func read(failure: String, trace: AppDiagnostics.Trace?, catalogArtwork: Bool = false,
                      _ load: @escaping () async throws -> [PlaylistImportPreview]) {
        resetPreview()
        AppDiagnostics.shared.record(.playlistImport, .previewStarted, trace: trace)
        request = Task { @MainActor in
            defer {
                if Task.isCancelled { AppDiagnostics.shared.record(.playlistImport, .cancelled, trace: trace) }
            }
            do {
                let result = try await load()
                guard !Task.isCancelled else { return }
                previewTrace = trace
                previewHasCatalogArtwork = catalogArtwork
                previews = result; resetTarget()
                AppDiagnostics.shared.record(.playlistImport, .previewReady, count: result.count, trace: trace,
                                             tracks: result.reduce(0) { $0 + $1.tracks.count })
            } catch {
                guard !Task.isCancelled else { return }
                problem = (error as? PlayerIssue)?.message ?? failure
                AppDiagnostics.shared.record(.playlistImport, .previewFailed, trace: trace, reason: .classify(error))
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
    @State private var query = ""
    @State private var sortOrder: PlaylistTrackBrowsing.Order = .original
    @State private var editMode: EditMode = .inactive
    @StateObject private var selection = TrackSelectionState()
    @State private var removal: Removal?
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
    private var isSelecting: Bool { selection.isSelecting }

    var body: some View {
        List {
            if let problem = playlists.problem {
                AnheItemInfo(tone: .error, text: problem) { playlists.clearProblem() }
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            if let status = selection.status {
                AnheItemInfo(tone: .info, text: status)
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            if let playlist {
                let tracks = playlist.tracks
                if !isSelecting && (!browsing.isFiltering || tracks.isEmpty) {
                    playlistHero(name: playlist.name, tracks: tracks)
                }
                if tracks.isEmpty {
                    AnheStateCard(symbol: "music.note.list", title: "歌单里还没有歌曲",
                                  message: "长按搜索结果或曲库里的歌曲，即可将它加入这个歌单。")
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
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
                .disabled(!LocalPlaylists.isValidName(renamed))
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
        .trackSelection(selection, tracks: playlist?.tracks ?? [], excluding: id)
        .onDisappear { cancelOfflineRequest(); playlists.clearProblem() }
        .onChange(of: playlist?.tracks) { tracks in
            cancelOfflineRequest()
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
        if isSelecting {
            TrackSelectionControls(selection: selection, tracks: tracks, visible: visible, removalTitle: "从歌单移除") {
                removal = .tracks($0)
            }
        }
        Section {
            if visible.isEmpty {
                AnheStateCard(symbol: "magnifyingglass", title: "没有匹配的歌曲",
                              actionTitle: "清除搜索", action: { query = "" })
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            ForEach(visible) { track in
                if isSelecting {
                    TrackSelectionRow(track: track, selected: selection.ids.contains(track.id), catalogArtwork: !player.offlineOnly) {
                        selection.toggle(track.id)
                    }
                        .disabled(selection.isEnqueuing)
                        .moveDisabled(true)
                } else {
                    SongListRow(track: track, catalogArtwork: !player.offlineOnly, createPlaylist: createPlaylist) {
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
        } header: {
            AnheItemOuterTitle("\(countLabel) · \(visible.count) 首")
        }
    }

    private func beginSelection() {
        cancelOfflineRequest()
        editMode = .inactive
        selection.begin()
    }

    private func endSelection() {
        removal = nil
        selection.end()
    }

    private func removeSelection(_ ids: Set<String>) {
        let count = playlist?.tracks.filter { ids.contains($0.id) }.count ?? 0
        guard count > 0, playlists.removeTracks(ids, from: id) else { return }
        selection.status = "已从当前歌单移除 \(count) 首。"
        endSelection()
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
        .clipShape(RoundedRectangle(cornerRadius: AnheShape.medium, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AnheShape.medium, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
        }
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

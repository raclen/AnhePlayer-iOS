import SwiftUI

struct PopularPlaylistsView: View {
    private struct Filter: Equatable {
        var platform: MusicPlatform = .kugou
        var category: PopularPlaylists.Category?
    }
    private struct Request: Equatable {
        let filter: Filter
        let offset: Int
        let revision: Int
    }
    private struct CategoryRequest: Equatable {
        let platform: MusicPlatform
        let revision: Int
    }

    @AppStorage(PopularPlaylistFilterHistory.storageKey) private var filterHistoryData = Data()
    @State private var filter = Filter()
    @State private var offset = 0
    @State private var revision = 0
    @State private var categoryRevision = 0
    @State private var items: [PlaylistSearch.Item] = []
    @State private var metadata: [String: PublicCollectionMetadata] = [:]
    @State private var nextOffset: Int?
    @State private var completed: Request?
    @State private var error: String?
    @State private var groups: [PopularPlaylists.Group] = []
    @State private var categoriesCompleted: CategoryRequest?
    @State private var categoriesFailed = false
    @State private var selectedPlaylist: PlaylistSearch.Item?
    @State private var loading: Request?
    @State private var failedOffset: Int?

    private var filterHistory: [PopularPlaylists.Category] {
        PopularPlaylistFilterHistory.restore(from: filterHistoryData, platform: filter.platform)
    }

    private var request: Request { .init(filter: filter, offset: offset, revision: revision) }
    private var categoryRequest: CategoryRequest { .init(platform: filter.platform, revision: categoryRevision) }

    var body: some View {
        let current = request, categoryLoad = categoryRequest
        List {
            PublicPlatformBar(platforms: PopularPlaylists.platforms,
                              selection: Binding(get: { filter.platform }, set: { selectPlatform($0) }))
                .listRowSeparator(.hidden).listRowBackground(AnheTheme.paper)
            categorySection(categoryLoad)
            Section {
                ForEach(items) { item in
                    Button { selectedPlaylist = item } label: { PublicPlaylistRow(item: item, artwork: metadata[item.id]?.artwork) }
                        .buttonStyle(AnheButtonStyle(kind: .plain))
                }
                if completed != current || loading != nil {
                    HStack(spacing: 10) {
                        ProgressView().tint(AnheTheme.accent)
                        Text(items.isEmpty ? "正在读取热门歌单…" : current.offset == 0 ? "正在刷新…" : "正在加载更多…")
                            .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    }
                    .frame(minHeight: AppLayout.controlHeight)
                } else if let error {
                    VStack(alignment: .leading, spacing: 8) {
                        AnheItemInfo(tone: .warning, text: error)
                        Button("重试") { offset = failedOffset ?? offset; revision &+= 1 }
                            .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                    }
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
                } else if let nextOffset {
                    AnhePaginationFooter(loading: false, error: nil, hasMore: true) { offset = nextOffset }
                } else if items.isEmpty {
                    AnheStateCard(symbol: "music.note.list", title: "当前分类暂无热门歌单",
                                  message: "可以切换其他分类或平台看看。",
                                  actionTitle: "刷新", action: { offset = 0; revision &+= 1 })
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
            } header: {
                AnheItemOuterTitle("\(filter.platform.title)热门歌单")
            }
        }
        .anheLibraryListStyle()
        .anheAutoPagination(enabled: canAutoPage, scope: current) {
            if canAutoPage, let nextOffset { offset = nextOffset }
        }
        .navigationTitle("热门歌单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { offset = 0; revision &+= 1 } label: { Label("刷新热门歌单", systemImage: "arrow.clockwise") }
                    .disabled(loading != nil)
            }
        }
        .task(id: current) { await load(current) }
        .refreshable { await refreshFirstPage() }
        .task(id: categoryLoad) { await loadCategories(categoryLoad) }
        .sheet(item: $selectedPlaylist) { item in
            PlaylistImportView(onlineItem: item, metadata: metadata[item.id] ?? .init()).anheSheetStyle()
        }
    }

    private var canAutoPage: Bool { loading == nil && completed == request && error == nil && nextOffset != nil && !items.isEmpty }

    private func categorySection(_ current: CategoryRequest) -> some View {
        Section {
            Menu {
                Button { selectCategory(nil) } label: {
                    if filter.category == nil { Label("全部分类", systemImage: "checkmark") }
                    else { Text("全部分类") }
                }
                if !filterHistory.isEmpty {
                    Menu("筛选历史") {
                        ForEach(filterHistory) { category in
                            Button { selectCategory(category) } label: {
                                if filter.category == category { Label(category.title, systemImage: "checkmark") }
                                else { Text(category.title) }
                            }
                        }
                        Divider()
                        Button("清空历史", role: .destructive) { clearFilterHistory() }
                    }
                }
                if categoriesCompleted == current {
                    ForEach(groups) { group in
                        Menu(group.title) {
                            ForEach(group.categories) { category in
                                Button { selectCategory(category) } label: {
                                    if filter.category == category { Label(category.title, systemImage: "checkmark") }
                                    else { Text(category.title) }
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .foregroundStyle(AnheTheme.accent)
                    Text(filter.category?.title ?? "全部分类")
                        .font(AnheTypography.main.weight(.medium))
                        .foregroundStyle(AnheTheme.text)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AnheTheme.subText.opacity(0.7))
                }
                .frame(minHeight: AppLayout.controlHeight)
            }
            if !filterHistory.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("筛选历史", systemImage: "clock")
                            .font(AnheTypography.sub)
                            .foregroundStyle(AnheTheme.subText)
                        Spacer()
                        Button("清空") { clearFilterHistory() }
                            .font(AnheTypography.sub)
                            .foregroundStyle(AnheTheme.accent)
                            .frame(minHeight: AppLayout.controlHeight)
                            .buttonStyle(AnheButtonStyle(kind: .plain))
                            .accessibilityLabel("清空筛选历史")
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(filterHistory) { category in
                                let isSelected = filter.category == category
                                Button { selectCategory(category) } label: {
                                    Text(category.title)
                                        .font(AnheTypography.sub.weight(isSelected ? .semibold : .regular))
                                        .lineLimit(1).fixedSize()
                                        .foregroundStyle(isSelected ? AnheTheme.accent : AnheTheme.text)
                                        .padding(.horizontal, 12)
                                        .frame(minHeight: 36)
                                        .background(isSelected ? AnheTheme.accentSurface : AnheTheme.subtleSurface, in: Capsule())
                                        .overlay(
                                            Capsule()
                                                .strokeBorder(isSelected ? AnheTheme.accent.opacity(0.45) : AnheTheme.stroke, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(AnheButtonStyle(kind: .plain))
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            if categoriesCompleted != current {
                HStack(spacing: 10) {
                    ProgressView().tint(AnheTheme.accent)
                    Text("正在读取分类…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                .frame(minHeight: AppLayout.controlHeight)
            } else if categoriesFailed {
                VStack(alignment: .leading, spacing: 8) {
                    AnheItemInfo(tone: .warning, text: "分类暂不可用，仍可浏览全部歌单。")
                    Button("重试分类") { categoryRevision &+= 1 }
                        .buttonStyle(AnheButtonStyle(kind: .subtle, compact: true))
                }
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
            }
        } header: {
            AnheItemOuterTitle("分类")
        }
    }

    private func selectPlatform(_ platform: MusicPlatform) {
        guard platform != filter.platform else { return }
        groups = []; categoriesCompleted = nil; categoriesFailed = false
        updateFilter(.init(platform: platform, category: nil))
    }

    private func selectCategory(_ category: PopularPlaylists.Category?) {
        if let category {
            filterHistoryData = PopularPlaylistFilterHistory.record(category, in: filterHistoryData)
        }
        guard category != filter.category else { return }
        updateFilter(.init(platform: filter.platform, category: category))
    }

    private func clearFilterHistory() {
        filterHistoryData = PopularPlaylistFilterHistory.clear(platform: filter.platform, in: filterHistoryData)
    }

    private func updateFilter(_ newFilter: Filter) {
        filter = newFilter; offset = 0; revision &+= 1
        items = []; metadata = [:]; nextOffset = nil; error = nil; failedOffset = nil
    }

    @MainActor private func load(_ current: Request) async {
        guard completed != current, loading != current else { return }
        loading = current
        defer { if loading == current { loading = nil } }
        do {
            let page = try await PopularPlaylists.list(current.filter.platform, category: current.filter.category, offset: current.offset)
            guard !Task.isCancelled, current == request else { return }
            if current.offset == 0 { items = []; metadata = [:] }
            var seen = Set(items.map(\.id))
            items.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
            metadata.merge(page.metadata, uniquingKeysWith: { first, _ in first })
            nextOffset = page.nextOffset; error = nil; failedOffset = nil
        } catch {
            guard !Task.isCancelled, current == request else { return }
            self.error = (error as? PlayerIssue)?.message ?? "无法读取热门歌单，请检查网络后重试。"
            failedOffset = current.offset
        }
        completed = current
    }

    @MainActor private func refreshFirstPage() async {
        guard loading == nil else { return }
        let original = request
        loading = original
        defer { if loading == original { loading = nil } }
        do {
            let page = try await PopularPlaylists.list(original.filter.platform, category: original.filter.category, offset: 0)
            guard !Task.isCancelled, original == request else { return }
            items = page.items; metadata = page.metadata; nextOffset = page.nextOffset; error = nil; failedOffset = nil
            // 首屏成功才重置页码；随后 task 看到 completed，不会再次请求。
            offset = 0; completed = request
        } catch {
            guard !Task.isCancelled, original == request else { return }
            self.error = (error as? PlayerIssue)?.message ?? "刷新失败，已保留原列表，请稍后重试。"
            failedOffset = 0; completed = original
        }
    }

    @MainActor private func loadCategories(_ current: CategoryRequest) async {
        guard categoriesCompleted != current else { return }
        do {
            let result = try await PopularPlaylists.categories(current.platform)
            guard !Task.isCancelled, current == categoryRequest else { return }
            groups = result; categoriesFailed = false
        } catch {
            guard !Task.isCancelled, current == categoryRequest else { return }
            categoriesFailed = true
        }
        categoriesCompleted = current
    }
}

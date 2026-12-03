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

    @State private var filter = Filter()
    @State private var offset = 0
    @State private var revision = 0
    @State private var categoryRevision = 0
    @State private var items: [PlaylistSearch.Item] = []
    @State private var nextOffset: Int?
    @State private var completed: Request?
    @State private var error: String?
    @State private var groups: [PopularPlaylists.Group] = []
    @State private var categoriesCompleted: CategoryRequest?
    @State private var categoriesFailed = false
    @State private var selectedPlaylist: PlaylistSearch.Item?

    private var request: Request { .init(filter: filter, offset: offset, revision: revision) }
    private var categoryRequest: CategoryRequest { .init(platform: filter.platform, revision: categoryRevision) }

    var body: some View {
        let current = request, categoryLoad = categoryRequest
        List {
            Picker("歌单平台", selection: Binding(get: { filter.platform }, set: { selectPlatform($0) })) {
                ForEach(PopularPlaylists.platforms, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            categorySection(categoryLoad)
            Section("\(filter.platform.title)热门歌单") {
                ForEach(items) { item in
                    Button { selectedPlaylist = item } label: { OnlinePlaylistRow(item: item) }
                }
                if completed != current {
                    ProgressView(items.isEmpty ? "正在读取热门歌单…" : "正在加载更多…")
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") { revision &+= 1 }
                } else if let nextOffset {
                    Button { offset = nextOffset } label: { Label("加载更多歌单", systemImage: "arrow.down.circle") }
                        .anhePaginationMarker()
                } else if items.isEmpty {
                    Text("当前分类暂无热门歌单。").foregroundStyle(.secondary)
                }
            }
        }
        .anheAutoPagination(enabled: canAutoPage, scope: current) {
            if canAutoPage, let nextOffset { offset = nextOffset }
        }
        .navigationTitle("热门歌单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { updateFilter(filter) } label: { Label("刷新热门歌单", systemImage: "arrow.clockwise") }
                    .disabled(completed != current)
            }
        }
        .task(id: current) { await load(current) }
        .task(id: categoryLoad) { await loadCategories(categoryLoad) }
        .sheet(item: $selectedPlaylist) { item in PlaylistImportView(onlineItem: item) }
    }

    private var canAutoPage: Bool { completed == request && error == nil && nextOffset != nil && !items.isEmpty }

    private func categorySection(_ current: CategoryRequest) -> some View {
        Section("分类") {
            Menu {
                Button { selectCategory(nil) } label: {
                    if filter.category == nil { Label("全部分类", systemImage: "checkmark") }
                    else { Text("全部分类") }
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
                Label(filter.category?.title ?? "全部分类", systemImage: "line.3.horizontal.decrease.circle")
            }
            if categoriesCompleted != current {
                ProgressView("正在读取分类…")
            } else if categoriesFailed {
                Text("分类暂不可用，仍可浏览全部歌单。").font(.caption).foregroundStyle(.secondary)
                Button("重试分类") { categoryRevision &+= 1 }
            }
        }
    }

    private func selectPlatform(_ platform: MusicPlatform) {
        guard platform != filter.platform else { return }
        groups = []; categoriesCompleted = nil; categoriesFailed = false
        updateFilter(.init(platform: platform, category: nil))
    }

    private func selectCategory(_ category: PopularPlaylists.Category?) {
        guard category != filter.category else { return }
        updateFilter(.init(platform: filter.platform, category: category))
    }

    private func updateFilter(_ newFilter: Filter) {
        filter = newFilter; offset = 0; revision &+= 1
        items = []; nextOffset = nil; error = nil
    }

    @MainActor private func load(_ current: Request) async {
        guard completed != current else { return }
        do {
            let page = try await PopularPlaylists.list(current.filter.platform, category: current.filter.category, offset: current.offset)
            guard !Task.isCancelled, current == request else { return }
            var seen = Set(items.map(\.id))
            items.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
            nextOffset = page.nextOffset; error = nil
        } catch {
            guard !Task.isCancelled, current == request else { return }
            self.error = (error as? PlayerIssue)?.message ?? "无法读取热门歌单，请检查网络后重试。"
        }
        completed = current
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

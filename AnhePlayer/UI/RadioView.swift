import SwiftUI

struct RadioBrowseRoute: Hashable {
    var category: RadioCatalog.Category? = nil
    var region = RadioCatalog.nationwide
    var query = ""
    var favorites = false
    var recent = false
    var mode: RadioDirectoryMode = .domestic

    var title: String {
        if recent { return mode == .global ? "全球最近播放" : "国内最近播放" }
        if mode == .global { return favorites ? "全球电台收藏" : "全球电台" }
        if favorites { return "国内电台收藏" }
        if let category { return category.title }
        if region == RadioCatalog.networkRegion { return "全部网络台" }
        return region == RadioCatalog.nationwide ? "全部电台" : "\(region)电台"
    }

    var isNetworkDirectory: Bool { region == RadioCatalog.networkRegion }
    var usesOnlineDirectory: Bool {
        mode == .domestic && !favorites && !recent && !isNetworkDirectory && region != "央广" && RadioCatalog.usesOnlineDirectory(category)
    }
}

struct RadioView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var favorites: RadioFavorites
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var searching: Bool
    @State private var query = ""
    @State private var region = RadioCatalog.nationwide
    @State private var showRegions = false
    @State private var confirmClearRecent = false
    @AppStorage(RadioDirectoryMode.preferenceKey) private var modeKey = RadioDirectoryMode.domestic.rawValue
    let open: (RadioBrowseRoute) -> Void
    let exit: () -> Void

    private let colors: [UInt32] = [0x70384F, 0x356261, 0x56436D, 0x80563D]
    private var mode: RadioDirectoryMode { RadioDirectoryMode(rawValue: modeKey) ?? .domestic }
    private var recent: [RadioRecentEntry] { mode == .global ? player.recentGlobalRadio : player.recentRadio }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                AnheSegmentedPicker(options: RadioDirectoryMode.allCases.map(\.rawValue), selection: $modeKey,
                                    title: { RadioDirectoryMode(rawValue: $0)?.title ?? $0 })
                    .accessibilityLabel("电台目录")
                searchRow
                if !recent.isEmpty { recentSection }
                if mode == .domestic {
                    featuredSection
                    categorySection
                } else {
                    globalSection
                }
                if let problem = favorites.problem {
                    AnheItemInfo(tone: .error, text: problem)
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, AnheTheme.contentInset)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(AnheTheme.paper.ignoresSafeArea())
        .navigationTitle("在线电台")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(action: exit) { Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44) }
                    .buttonStyle(AnheIconButtonStyle()).accessibilityLabel("退出电台")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { show(.init(favorites: true, mode: mode)) } label: { Label("收藏", systemImage: "star") }
                    .accessibilityLabel("电台收藏")
            }
        }
        .sheet(isPresented: $showRegions) { regionPicker.anheSheetStyle() }
    }

    private var searchRow: some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) :
            AnyLayout(HStackLayout(spacing: 8))
        return layout {
            HStack(spacing: 4) {
                Button(action: search) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(AnheTheme.subText)
                        .frame(width: AppLayout.controlHeight, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AnheIconButtonStyle()).accessibilityLabel("搜索电台")
                TextField("搜索电台名称", text: $query)
                    .font(AnheTypography.main).foregroundStyle(AnheTheme.text)
                    .focused($searching).submitLabel(.search).onSubmit(search)
                    .onChange(of: query) { value in if value.count > 120 { query = String(value.prefix(120)) } }
            }
            .padding(.trailing, 12)
            .frame(minHeight: 48)
            .anheCardSurface(radius: AnheShape.medium)
            if mode == .domestic { Button { searching = false; showRegions = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "location").foregroundStyle(AnheTheme.accent).accessibilityHidden(true)
                    Text(region).font(AnheTypography.main.weight(.semibold)).foregroundStyle(AnheTheme.text)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(AnheTheme.subText).accessibilityHidden(true)
                }
                .padding(.horizontal, 12).frame(minHeight: 48)
                .anheCardSurface(radius: AnheShape.medium)
            }
            .buttonStyle(AnheButtonStyle(kind: .plain))
            .accessibilityLabel("切换地区，当前\(region)")
            }
        }
    }

    private var globalSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                RadioGlobalFilters()
            }
            .padding(.horizontal, AppLayout.padding)
            .frame(minHeight: AppLayout.settingRowHeight)
            .anheCardSurface(radius: AnheShape.small)
            Button { show(.init(mode: .global)) } label: {
                Label("浏览全球电台", systemImage: "globe").frame(maxWidth: .infinity)
            }.buttonStyle(AnheButtonStyle(kind: .primary))
            AnheItemInfo(tone: .info, text: "全球目录包含中国电台。搜索只按所选国家与台名；收藏与最近播放按目录独立；不支持 HTTPS 的直播流会标为不可播放。")
        }
    }

    private var recentSection: some View {
        let history = Array(recent.prefix(4))
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                sectionTitle("最近播放")
                Spacer()
                Button { show(.init(recent: true, mode: mode)) } label: {
                    Text("查看全部").font(AnheTypography.sub.weight(.medium)).foregroundStyle(AnheTheme.accent)
                        .frame(minHeight: AppLayout.controlHeight)
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
            }
            LazyVGrid(columns: columns(dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
                ForEach(history) { entry in
                    Button { player.playRadio(history.map(\.station), at: entry.id, origin: .directory) } label: {
                        HStack(spacing: 8) {
                            radioBadge(36)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.station.name).font(AnheTypography.main.weight(.semibold)).foregroundStyle(AnheTheme.text).lineLimit(2)
                                Text(recentTime(entry.playedAt)).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10).frame(minHeight: 62)
                        .anheCardSurface(radius: AnheShape.small)
                    }.buttonStyle(AnheButtonStyle(kind: .plain))
                        .contextMenu {
                            Button(role: .destructive) { player.removeRecentRadio(entry.id, global: entry.station.isGlobal) } label: {
                                Label("移除记录", systemImage: "trash")
                            }
                        }
                }
            }
            if !recent.isEmpty {
                Button("清空最近播放", role: .destructive) { confirmClearRecent = true }
                    .font(AnheTypography.sub).foregroundStyle(AnheTheme.danger)
                    .frame(minHeight: AppLayout.controlHeight)
                    .buttonStyle(AnheButtonStyle(kind: .plain))
            }
        }
        .confirmationDialog("清空最近播放？", isPresented: $confirmClearRecent, titleVisibility: .visible) {
            Button("清空", role: .destructive) { player.clearRecentRadio(global: mode == .global) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清除当前\(mode.title)的最近播放，不影响收藏、播放队列和另一目录。")
        }
    }

    private var featuredSection: some View {
        let featured = Array(RadioCatalog.networkStations().prefix(4))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("网络电台")
                Spacer()
                Button { show(.init(region: RadioCatalog.networkRegion)) } label: {
                    HStack(spacing: 4) { Text("全部"); Image(systemName: "chevron.forward").font(.caption) }
                        .frame(minHeight: 44)
                }.buttonStyle(.plain).foregroundStyle(AnheTheme.accent)
                    .accessibilityLabel("全部网络台")
            }
            if featured.isEmpty {
                Text("暂无网络台").font(.subheadline).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: columns(dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
                    ForEach(Array(featured.enumerated()), id: \.element.id) { index, station in
                        featuredCard(station, index: index, candidates: featured)
                    }
                }
            }
        }
    }

    private func featuredCard(_ station: RadioStation, index: Int, candidates: [RadioStation]) -> some View {
        Button { player.playRadio(candidates, at: station.id, origin: .directory) } label: {
            VStack(alignment: .leading, spacing: 9) {
                Image(systemName: index == 1 ? "music.note" : "radio")
                    .font(.subheadline.weight(.medium))
                    .frame(width: 30, height: 30)
                    .background(.black.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                let title = station.domesticID == "qtfm:15318569" ? "亚洲粤语台" : station.name
                Text(title).font(.headline).lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
            }
            .padding(.leading, 12).padding(.trailing, 7).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
            .foregroundStyle(.white)
            .background {
                ZStack {
                    AnheTheme.color(colors[index])
                    Canvas { context, size in
                        let x = size.width * 0.88, y = size.height * 0.18
                        for radius in stride(from: CGFloat(26), through: 102, by: 19) {
                            let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                            context.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.10)), lineWidth: 1)
                        }
                    }.accessibilityHidden(true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous))
        }
        .buttonStyle(AnheButtonStyle(kind: .plain))
        .accessibilityHint("收听电台")
        .overlay(alignment: .topTrailing) { RadioFavoriteButton(station: station, tint: .white).padding(.trailing, 2) }
    }

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("分类")
            LazyVGrid(columns: columns(dynamicTypeSize.isAccessibilitySize ? 2 : 4), spacing: 8) {
                ForEach(RadioCatalog.Category.allCases, id: \.self) { category in
                    Button { show(.init(category: category, region: region)) } label: {
                        VStack(spacing: 5) {
                            Image(systemName: category.symbol).font(.title3).foregroundStyle(AnheTheme.accent)
                                .accessibilityHidden(true)
                            Text(category.title).font(AnheTypography.sub.weight(.semibold)).foregroundStyle(AnheTheme.text).multilineTextAlignment(.center)
                        }
                        .padding(.vertical, 8).padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .anheCardSurface(radius: AnheShape.small)
                    }.buttonStyle(AnheButtonStyle(kind: .plain))
                }
            }
        }
    }

    private var regionPicker: some View {
        NavigationStack {
            List(RadioCatalog.regions, id: \.self) { selected in
                Button {
                    region = selected
                    showRegions = false
                    show(.init(region: selected))
                } label: {
                    HStack {
                        Text(selected).font(AnheTypography.main).foregroundStyle(AnheTheme.text)
                        Spacer()
                        if selected == region { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(AnheTheme.accent) }
                    }.frame(minHeight: AppLayout.controlHeight).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(selected == region ? .isSelected : [])
            }
            .anheLibraryListStyle()
            .navigationTitle("选择地区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { showRegions = false } } }
        }
        .anheNavigationStyle()
        .tint(AnheTheme.accent)
    }

    private func columns(_ count: Int) -> [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 8), count: count) }
    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(AnheTypography.title).foregroundStyle(AnheTheme.text).accessibilityAddTraits(.isHeader)
    }
    private func show(_ route: RadioBrowseRoute) { searching = false; open(route) }
    private func search() { show(.init(region: region, query: query.trimmingCharacters(in: .whitespacesAndNewlines), mode: mode)) }

    private func recentTime(_ date: Date) -> String {
        let minutes = max(0, Int(Date.now.timeIntervalSince(date) / 60))
        if minutes == 0 { return "刚刚" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        if Calendar.current.isDateInToday(date) { return "\(minutes / 60) 小时前" }
        return date.formatted(.dateTime.month().day())
    }
}

struct RadioListView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var favorites: RadioFavorites
    let route: RadioBrowseRoute
    @State private var query: String
    @State private var directory: [RadioStation] = []
    @State private var loading: Bool
    @State private var cached = false
    @State private var failed = false
    @State private var reload = 0
    @State private var confirmClearRecent = false

    init(route: RadioBrowseRoute) {
        self.route = route
        _query = State(initialValue: route.query)
        _loading = State(initialValue: route.usesOnlineDirectory)
    }

    var body: some View {
        Group {
            if route.recent { recentList }
            else if route.mode == .global { GlobalRadioListView(route: route) }
            else { domesticBody }
        }
    }

    private var domesticBody: some View {
        let candidates = route.favorites ? favorites.domesticStations : route.isNetworkDirectory ? RadioCatalog.networkStations(category: route.category) :
            RadioCatalog.list(category: route.category, online: directory)
        let stations = RadioCatalog.filter(candidates, region: route.region, query: query)
        return List {
            if !route.favorites {
                HStack(spacing: 8) {
                    AnheBadge(text: "地区：\(route.region)")
                    Spacer()
                }
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
            }
            if loading {
                HStack(spacing: 10) {
                    ProgressView().tint(AnheTheme.accent)
                    Text("正在加载国内电台…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                .frame(minHeight: AppLayout.controlHeight)
            }
            if failed {
                VStack(alignment: .leading, spacing: 8) {
                    AnheItemInfo(tone: .warning, text: stations.isEmpty ? "电台目录加载失败" : "目录更新失败，仍可查看已有电台")
                    Button("重试") { reload += 1 }
                        .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                }
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
            } else if cached {
                AnheItemInfo(tone: .info, text: "已显示缓存目录 · 直播需要联网")
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            if route.favorites, let problem = favorites.problem {
                AnheItemInfo(tone: .error, text: problem)
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            if stations.isEmpty && !loading && !failed {
                AnheStateCard(symbol: route.favorites ? "star" : "radio", title: emptyMessage)
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            ForEach(stations) { station in
                stationRow(station, candidates: stations)
            }
        }
        .anheLibraryListStyle()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索电台名称")
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if route.usesOnlineDirectory {
                ToolbarItem(placement: .primaryAction) {
                    Button { reload += 1 } label: { Label("刷新电台", systemImage: "arrow.clockwise") }.disabled(loading)
                }
            }
        }
        .task(id: reload) { await load(force: reload != 0) }
    }

    private var recentList: some View {
        let entries = route.mode == .global ? player.recentGlobalRadio : player.recentRadio
        return List {
            if entries.isEmpty {
                AnheStateCard(symbol: "clock", title: "还没有最近播放的电台")
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            ForEach(entries) { entry in
                HStack(spacing: 8) {
                    Button { player.playRadio(entries.map(\.station), at: entry.id, origin: .directory) } label: {
                        HStack(spacing: 10) {
                            radioBadge(38, symbol: route.mode == .global ? "globe" : "radio")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.station.name).font(AnheTypography.main.weight(.semibold)).foregroundStyle(AnheTheme.text)
                                Text(entry.playedAt, style: .relative).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                            }
                            Spacer(minLength: 0)
                        }.frame(minHeight: AppLayout.controlHeight).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Button(role: .destructive) { player.removeRecentRadio(entry.id, global: route.mode == .global) } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(AnheTheme.danger)
                            .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
                            .contentShape(Rectangle())
                    }.buttonStyle(AnheIconButtonStyle()).accessibilityLabel("移除记录")
                }.frame(minHeight: AppLayout.rowHeight)
            }
        }.anheLibraryListStyle().navigationTitle(route.title).toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("清空", role: .destructive) { confirmClearRecent = true }
                    .disabled(entries.isEmpty)
            }
        }
        .confirmationDialog("清空\(route.title)？", isPresented: $confirmClearRecent, titleVisibility: .visible) {
            Button("清空", role: .destructive) { player.clearRecentRadio(global: route.mode == .global) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清除当前目录的最近播放，不影响收藏、播放队列和另一目录。")
        }
    }

    private var emptyMessage: String {
        if route.favorites && query.isEmpty { return "还没有收藏电台" }
        if route.category == .bilingual && query.isEmpty { return "暂未收录可用的双语电台" }
        return "没有找到符合条件的电台"
    }

    private func stationRow(_ station: RadioStation, candidates: [RadioStation]) -> some View {
        HStack(spacing: 6) {
            Button {
                player.playRadio(candidates, at: station.id, origin: route.favorites ? .favorites : .directory)
            } label: {
                HStack(spacing: 10) {
                    radioBadge(38, symbol: player.currentRadioStation?.id == station.id ? "play.fill" : "radio")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(station.name).font(AnheTypography.main.weight(.semibold)).foregroundStyle(AnheTheme.text).lineLimit(3)
                        if !station.canPlay || !station.country.isEmpty {
                            Text(station.canPlay ? station.country : "旧收藏 · 当前不可收听")
                                .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                    }
                    Spacer(minLength: 0)
                }.frame(minHeight: AppLayout.rowHeight).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!station.canPlay)
            RadioFavoriteButton(station: station, tint: AnheTheme.accent)
        }
    }

    @MainActor private func load(force: Bool) async {
        guard route.usesOnlineDirectory else { return }
        loading = true; failed = false
        let cache = RadioDirectoryCache.shared
        if let snapshot = await cache.snapshot(for: route.category) {
            guard !Task.isCancelled else { return }
            if directory.isEmpty { directory = snapshot.stations; cached = true }
            if !force && snapshot.isFresh() { directory = snapshot.stations; cached = true; loading = false; return }
        }
        do {
            let result = try await RadioCatalog.directory(route.category)
            try Task.checkCancellation()
            await cache.store(result, for: route.category)
            guard !Task.isCancelled else { return }
            directory = result.stations; cached = false; loading = false
        } catch {
            guard !Task.isCancelled else { return }
            failed = true; loading = false
        }
    }
}

struct RadioDirectorySettingsView: View {
    @AppStorage(RadioDirectoryMode.preferenceKey) private var modeKey = RadioDirectoryMode.domestic.rawValue
    private var mode: RadioDirectoryMode { RadioDirectoryMode(rawValue: modeKey) ?? .domestic }

    var body: some View {
        Form {
            Section {
                Picker("目录模式", selection: $modeKey) {
                    ForEach(RadioDirectoryMode.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .anheSettingsRowInsets()
            } header: {
                AnheItemOuterTitle("电台目录")
            } footer: {
                AnheItemOuterTip("仅改变浏览目录；切换模式不会停止当前电台，也不会替换切台队列。")
            }
            if mode == .global {
                Section {
                    RadioGlobalFilters()
                        .anheSettingsRowInsets()
                } header: {
                    AnheItemOuterTitle("全球目录筛选")
                } footer: {
                    AnheItemOuterTip("全球目录包含中国电台。仅播放有效 HTTPS 流，不提供明文回退；收藏和最近播放与国内目录独立。")
                }
            }
        }
        .anheSettingsListStyle()
        .navigationTitle("电台设置")
        .navigationBarTitleDisplayMode(.inline)
        .tint(AnheTheme.accent)
    }
}

private struct RadioGlobalFilters: View {
    @AppStorage(RadioBrowser.countryKey) private var country = "CN"

    var body: some View {
        Picker("国家和地区", selection: $country) {
            ForEach(RadioBrowser.countries, id: \.code) { Text($0.title).tag($0.code) }
            if !RadioBrowser.countries.contains(where: { $0.code == country }) { Text(country).tag(country) }
        }
    }
}

private struct GlobalRadioListView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var favorites: RadioFavorites
    @AppStorage(RadioBrowser.countryKey) private var country = "CN"
    let route: RadioBrowseRoute
    @State private var query: String
    @State private var directory: [RadioStation] = []
    @State private var deduplicationState = RadioStationDeduplicator.State()
    @State private var loadedFilter: RadioBrowser.Filter?
    @State private var loading = false
    @State private var loadingMore = false
    @State private var failed = false
    @State private var failedMore = false
    @State private var cached = false
    @State private var nextOffset: Int?
    @State private var reload = 0
    @State private var moreID: UUID?
    @State private var tailVisible = false
    @State private var showFilters = false

    private struct Request: Equatable { let filter: RadioBrowser.Filter; let reload: Int }
    private var filter: RadioBrowser.Filter {
        RadioBrowser.Filter(country: country, name: query).normalized
    }
    private var stations: [RadioStation] {
        if !route.favorites { return directory }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return favorites.globalStations.filter { term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) }
    }

    init(route: RadioBrowseRoute) {
        self.route = route
        _query = State(initialValue: route.query)
    }

    var body: some View {
        List {
            if !route.favorites {
                AnheItemInfo(tone: .info, text: "全球目录 · 仅支持 HTTPS 直播")
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
                if loading {
                    HStack(spacing: 10) {
                        ProgressView().tint(AnheTheme.accent)
                        Text("正在加载全球电台…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    }
                    .frame(minHeight: AppLayout.controlHeight)
                }
                if failed {
                    VStack(alignment: .leading, spacing: 8) {
                        AnheItemInfo(tone: .warning, text: directory.isEmpty ? "全球目录加载失败" : "更新失败，仍可查看已有电台")
                        Button("重试") { reload += 1 }
                            .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                    }
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
                } else if cached {
                    AnheItemInfo(tone: .info, text: "已显示内存缓存 · 直播需要联网")
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
            }
            if let problem = favorites.problem {
                AnheItemInfo(tone: .error, text: problem)
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            ForEach(stations) { station in stationRow(station) }
            if stations.isEmpty && !loading && !failed {
                AnheStateCard(symbol: route.favorites ? "star" : "globe",
                              title: route.favorites ? "还没有符合条件的全球收藏" : "没有找到符合条件的全球电台")
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            if !route.favorites, nextOffset != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if loadingMore {
                        HStack(spacing: 10) {
                            ProgressView().tint(AnheTheme.accent)
                            Text("正在加载下一页…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                        .frame(minHeight: AppLayout.controlHeight)
                    } else {
                        if failedMore {
                            AnheItemInfo(tone: .warning, text: "下一页加载失败，已有电台未更改")
                        }
                        Button(failedMore ? "重试下一页" : "加载更多") { requestMore() }
                            .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                            .disabled(loading)
                    }
                }
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
                .onAppear { tailVisible = true }
                .onDisappear { tailVisible = false }
            }
        }
        .anheLibraryListStyle()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索全球电台名称")
        .onChange(of: query) { value in if value.count > 120 { query = String(value.prefix(120)) } }
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !route.favorites {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { showFilters = true } label: { Label("全球筛选", systemImage: "line.3.horizontal.decrease.circle") }
                    Button { reload += 1 } label: { Label("刷新全球电台", systemImage: "arrow.clockwise") }.disabled(loading || loadingMore)
                }
            }
        }
        .sheet(isPresented: $showFilters) {
            NavigationStack {
                Form { RadioGlobalFilters().anheSettingsRowInsets() }
                    .anheSettingsListStyle()
                    .navigationTitle("全球电台筛选").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showFilters = false } } }
            }
            .anheNavigationStyle()
            .tint(AnheTheme.accent)
            .anheSheetStyle()
        }
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            // 只有用户向列表末尾拖动才消费一次自动翻页；出现尾部和请求完成不触发请求。
            if tailVisible && value.translation.height < -40 && !failedMore { requestMore() }
        })
        .task(id: Request(filter: filter, reload: reload)) { await load(force: reload != 0) }
        .task(id: moreID) { if let token = moreID { await loadMore(token: token) } }
    }

    private func stationRow(_ station: RadioStation) -> some View {
        HStack(spacing: 6) {
            Button { player.playRadio(stations, at: station.id, origin: route.favorites ? .favorites : .directory) } label: {
                HStack(spacing: 10) {
                    radioBadge(38, symbol: player.currentRadioStation?.id == station.id ? "play.fill" : "globe")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(station.name).font(AnheTypography.main.weight(.semibold)).foregroundStyle(AnheTheme.text).lineLimit(3)
                        Text(station.subtitle).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText).lineLimit(2)
                        if !station.canPlay {
                            Text("不可播放 · 无可用 HTTPS 直播流").font(AnheTypography.sub).foregroundStyle(AnheTheme.warning)
                        }
                    }
                    Spacer(minLength: 0)
                }.frame(minHeight: AppLayout.rowHeight).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!station.canPlay)
            RadioFavoriteButton(station: station, tint: AnheTheme.accent)
        }
    }

    @MainActor private func load(force: Bool) async {
        guard !route.favorites else { return }
        let requested = filter
        let changed = loadedFilter != requested
        moreID = nil; loadingMore = false; failedMore = false
        if changed { directory = []; deduplicationState = .init(); nextOffset = nil; cached = false }
        loadedFilter = requested; loading = true; failed = false
        do {
            if changed { try await Task.sleep(for: .milliseconds(300)) }
            try Task.checkCancellation()
            let cache = GlobalRadioDirectoryCache.shared
            if let snapshot = await cache.snapshot(for: requested) {
                try Task.checkCancellation()
                guard loadedFilter == requested, filter == requested else { return }
                directory = snapshot.page.stations; deduplicationState = snapshot.page.deduplicationState
                nextOffset = snapshot.page.nextOffset; cached = true
                if !force && snapshot.isFresh() { loading = false; return }
            }
            let page = try await RadioBrowser.search(requested)
            try Task.checkCancellation()
            await cache.store(page, for: requested)
            try Task.checkCancellation()
            guard loadedFilter == requested, filter == requested else { return }
            directory = page.stations
            deduplicationState = page.deduplicationState
            nextOffset = page.nextOffset; cached = false; loading = false
        } catch {
            guard !Task.isCancelled, loadedFilter == requested, filter == requested else { return }
            loading = false; failed = true
        }
    }

    private func requestMore() {
        guard !route.favorites, !loading, !loadingMore, !failed, nextOffset != nil, loadedFilter == filter else { return }
        loadingMore = true; moreID = UUID()
    }

    @MainActor private func loadMore(token: UUID) async {
        guard !route.favorites, let offset = nextOffset, let requested = loadedFilter, requested == filter else { return }
        failedMore = false
        do {
            let cache = GlobalRadioDirectoryCache.shared
            let page = try await RadioBrowser.search(requested, offset: offset)
            try Task.checkCancellation()
            await cache.store(page, for: requested, offset: offset)
            try Task.checkCancellation()
            guard moreID == token, loadedFilter == requested, filter == requested, nextOffset == offset else { return }
            // 翻页按上游原始 offset 推进，去重只影响展示，不改变下一页游标。
            let result = RadioStationDeduplicator.deduplicate(page.candidates, continuing: deduplicationState)
            directory += result.stations
            deduplicationState = result.state
            nextOffset = page.nextOffset; loadingMore = false
        } catch {
            guard !Task.isCancelled, moreID == token, loadedFilter == requested, filter == requested else { return }
            loadingMore = false; failedMore = true
        }
    }
}

struct RadioMiniBar: View {
    @EnvironmentObject private var player: Player
    let station: RadioStation
    let open: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: open) {
                HStack(spacing: 10) {
                    radioBadge(AppLayout.thumbnail, symbol: station.isGlobal ? "globe" : "radio")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(station.name).font(AnheTypography.main.weight(.semibold))
                            .foregroundStyle(AnheTheme.text).lineLimit(1)
                        Text(status).font(AnheTypography.sub)
                            .foregroundStyle(statusColor).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 8).padding(.trailing, 4)
                .frame(maxWidth: .infinity, minHeight: AppLayout.miniPlayerHeight, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: AnheShape.medium, style: .continuous))
            }
            .buttonStyle(AnheButtonStyle(kind: .plain))
            .accessibilityHint("展开正在播放页面")
            Button(action: player.toggle) {
                Image(systemName: player.problem != nil ? "arrow.clockwise" : player.wantsPlay ? "pause.fill" : "play.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AnheTheme.accent)
                    .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
                    .background(AnheTheme.accentSurface, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(AnheIconButtonStyle())
            .accessibilityLabel(player.problem != nil ? "重试播放" : player.wantsPlay ? "暂停电台" : "播放电台")
        }
        .padding(.trailing, 8)
        .frame(height: AppLayout.miniPlayerHeight)
        .clipShape(RoundedRectangle(cornerRadius: AnheShape.medium, style: .continuous))
        .anheFloatingSurface(radius: AnheShape.medium)
        .padding(.horizontal, 12)
    }

    private var status: String {
        if let problem = player.problem { return problem }
        if player.loading { return player.radioRecoveryMessage ?? "正在连接…" }
        return player.wantsPlay ? "● 直播中" : "已暂停"
    }

    private var statusColor: Color {
        if player.problem != nil { return AnheTheme.danger }
        return player.wantsPlay ? AnheTheme.accent : AnheTheme.subText
    }
}

private struct RadioFavoriteButton: View {
    @EnvironmentObject private var favorites: RadioFavorites
    let station: RadioStation
    let tint: Color

    var body: some View {
        let saved = favorites.contains(station.id, global: station.isGlobal)
        Button { favorites.toggle(station) } label: {
            Image(systemName: saved ? "star.fill" : "star")
                .font(.body.weight(.medium)).foregroundStyle(tint)
                .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight).contentShape(Rectangle())
        }.buttonStyle(AnheIconButtonStyle())
            .accessibilityLabel(saved ? "取消收藏\(station.name)" : "收藏\(station.name)")
    }
}

private func radioBadge(_ size: CGFloat, symbol: String = "radio") -> some View {
    Image(systemName: symbol).font(.body.weight(.medium)).foregroundStyle(AnheTheme.accent)
        .frame(width: size, height: size)
        .background(AnheTheme.accentSurface, in: RoundedRectangle(cornerRadius: AnheShape.thumb, style: .continuous))
        .accessibilityHidden(true)
}

private extension RadioCatalog.Category {
    var symbol: String {
        switch self {
        case .music: return "music.note"
        case .traffic: return "car"
        case .economy: return "chart.line.uptrend.xyaxis"
        case .arts: return "theatermasks"
        case .city: return "building.2"
        case .sports: return "basketball"
        case .bilingual: return "character.bubble"
        case .general: return "square.grid.2x2"
        case .life: return "house"
        case .travel: return "suitcase"
        case .folk: return "mic"
        case .dialect: return "ellipsis.bubble"
        case .news: return "newspaper"
        }
    }
}

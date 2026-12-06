import SwiftUI

struct RadioBrowseRoute: Hashable {
    var category: RadioCatalog.Category? = nil
    var region = RadioCatalog.nationwide
    var query = ""
    var favorites = false

    var title: String {
        if favorites { return "电台收藏" }
        if let category { return category.title }
        if region == RadioCatalog.networkRegion { return "全部网络台" }
        return region == RadioCatalog.nationwide ? "全部电台" : "\(region)电台"
    }

    var isNetworkDirectory: Bool { region == RadioCatalog.networkRegion }
    var usesOnlineDirectory: Bool {
        !favorites && !isNetworkDirectory && region != "央广" && RadioCatalog.usesOnlineDirectory(category)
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
    let open: (RadioBrowseRoute) -> Void
    let exit: () -> Void

    private let colors: [UInt32] = [0x70384F, 0x356261, 0x56436D, 0x80563D]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                searchRow
                if !player.recentRadio.isEmpty { recentSection }
                featuredSection
                categorySection
                if let problem = favorites.problem { Text(problem).font(.footnote).foregroundStyle(.red) }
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
                    .accessibilityLabel("退出电台")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { show(.init(favorites: true)) } label: { Label("收藏", systemImage: "star") }
                    .accessibilityLabel("电台收藏")
            }
        }
        .sheet(isPresented: $showRegions) { regionPicker }
    }

    private var searchRow: some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) :
            AnyLayout(HStackLayout(spacing: 8))
        return layout {
            HStack(spacing: 6) {
                Button(action: search) { Image(systemName: "magnifyingglass").frame(width: 40, height: 46) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("搜索电台")
                TextField("搜索电台名称", text: $query).focused($searching).submitLabel(.search).onSubmit(search)
                    .onChange(of: query) { value in if value.count > 120 { query = String(value.prefix(120)) } }
            }
            .padding(.trailing, 10)
            .frame(minHeight: 48)
            .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: 15))
            Button { searching = false; showRegions = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "location").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(region).font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .padding(.horizontal, 10).frame(minHeight: 48)
                .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: 15))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换地区，当前\(region)")
        }
    }

    private var recentSection: some View {
        let history = Array(player.recentRadio.prefix(2))
        return VStack(alignment: .leading, spacing: 9) {
            sectionTitle("最近播放")
            LazyVGrid(columns: columns(dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
                ForEach(history) { entry in
                    Button { player.playRadio(history.map(\.station), at: entry.id, origin: .directory) } label: {
                        HStack(spacing: 7) {
                            radioBadge(36)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.station.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text(recentTime(entry.playedAt)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8).frame(minHeight: 62)
                        .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: 15))
                    }.buttonStyle(.plain)
                }
            }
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
            .clipShape(RoundedRectangle(cornerRadius: 15))
            .contentShape(RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(.plain)
        .accessibilityHint("收听电台")
        .overlay(alignment: .topTrailing) { RadioFavoriteButton(station: station, tint: .white).padding(.trailing, 2) }
    }

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("分类")
            LazyVGrid(columns: columns(dynamicTypeSize.isAccessibilitySize ? 2 : 4), spacing: 8) {
                ForEach(RadioCatalog.Category.allCases, id: \.self) { category in
                    Button { show(.init(category: category, region: region)) } label: {
                        VStack(spacing: 4) {
                            Image(systemName: category.symbol).font(.title3).foregroundStyle(AnheTheme.accent)
                                .accessibilityHidden(true)
                            Text(category.title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                        }
                        .padding(.vertical, 7).padding(.horizontal, 2)
                        .frame(maxWidth: .infinity, minHeight: 63)
                        .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: 13))
                    }.buttonStyle(.plain)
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
                        Text(selected).foregroundStyle(Color.primary)
                        Spacer()
                        if selected == region { Image(systemName: "checkmark").foregroundStyle(AnheTheme.accent) }
                    }.frame(minHeight: 32).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(selected == region ? .isSelected : [])
            }
            .anheLibraryListStyle()
            .navigationTitle("选择地区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { showRegions = false } } }
        }
        .tint(AnheTheme.accent)
    }

    private func columns(_ count: Int) -> [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 8), count: count) }
    private func sectionTitle(_ title: String) -> some View { Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader) }
    private func show(_ route: RadioBrowseRoute) { searching = false; open(route) }
    private func search() { show(.init(region: region, query: query.trimmingCharacters(in: .whitespacesAndNewlines))) }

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

    init(route: RadioBrowseRoute) {
        self.route = route
        _query = State(initialValue: route.query)
        _loading = State(initialValue: route.usesOnlineDirectory)
    }

    var body: some View {
        let candidates = route.favorites ? favorites.stations : route.isNetworkDirectory ? RadioCatalog.networkStations(category: route.category) :
            RadioCatalog.list(category: route.category, online: directory)
        let stations = RadioCatalog.filter(candidates, region: route.region, query: query)
        List {
            if !route.favorites { Text("地区：\(route.region)").font(.footnote).foregroundStyle(.secondary) }
            if loading { ProgressView("正在加载国内电台…") }
            if failed {
                VStack(alignment: .leading, spacing: 8) {
                    Text(stations.isEmpty ? "电台目录加载失败" : "目录更新失败，仍可查看已有电台")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("重试") { reload += 1 }
                }
            } else if cached {
                Text("已显示缓存目录 · 直播需要联网").font(.footnote).foregroundStyle(.secondary)
            }
            if route.favorites, let problem = favorites.problem { Text(problem).font(.footnote).foregroundStyle(.red) }
            if stations.isEmpty && !loading && !failed {
                Text(emptyMessage).foregroundStyle(.secondary)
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
                HStack(spacing: 9) {
                    radioBadge(35, symbol: player.currentRadioStation?.id == station.id ? "play.fill" : "radio")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(station.name).font(.body.weight(.semibold)).lineLimit(3)
                        if !station.canPlay || !station.country.isEmpty {
                            Text(station.canPlay ? station.country : "旧收藏 · 当前不可收听")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }.frame(minHeight: 44).contentShape(Rectangle())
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

struct RadioMiniBar: View {
    @EnvironmentObject private var player: Player
    let station: RadioStation
    let open: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Button(action: open) {
                HStack(spacing: 9) {
                    radioBadge(AppLayout.thumbnail)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(station.name).font(.headline).lineLimit(1)
                        Text(status).font(.caption).foregroundStyle(AnheTheme.accent).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("展开正在播放页面")
            Button(action: player.toggle) {
                Image(systemName: player.problem != nil ? "arrow.clockwise" : player.wantsPlay ? "pause.fill" : "play.fill")
                    .font(.body.weight(.semibold)).frame(width: 44, height: 44)
            }.buttonStyle(.plain)
                .accessibilityLabel(player.problem != nil ? "重试播放" : player.wantsPlay ? "暂停电台" : "播放电台")
        }
        .padding(.horizontal, 6)
        .frame(minHeight: AppLayout.miniPlayerHeight)
        .background(AnheTheme.dock)
    }

    private var status: String {
        if let problem = player.problem { return problem }
        if player.loading { return player.radioRecoveryMessage ?? "正在连接…" }
        return player.wantsPlay ? "● 直播中" : "已暂停"
    }
}

private struct RadioFavoriteButton: View {
    @EnvironmentObject private var favorites: RadioFavorites
    let station: RadioStation
    let tint: Color

    var body: some View {
        let saved = favorites.contains(station.id)
        Button { favorites.toggle(station) } label: {
            Image(systemName: saved ? "star.fill" : "star")
                .font(.body.weight(.medium)).foregroundStyle(tint)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(saved ? "取消收藏\(station.name)" : "收藏\(station.name)")
    }
}

private func radioBadge(_ size: CGFloat, symbol: String = "radio") -> some View {
    Image(systemName: symbol).font(.body.weight(.medium)).foregroundStyle(AnheTheme.accent)
        .frame(width: size, height: size)
        .background(AnheTheme.accentSurface, in: RoundedRectangle(cornerRadius: 9))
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

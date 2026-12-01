import SwiftUI

struct RadioView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var favorites: RadioFavorites
    @AppStorage("radio-country") private var country = "CN"
    @AppStorage("radio-language") private var language = "chinese"
    @AppStorage("radio-bitrate") private var bitrate = RadioCatalog.Bitrate.all
    @State private var query = ""
    @State private var submitted = ""
    @State private var offset = 0
    @State private var revision = 0
    @State private var bypassCache = false
    @State private var pages: [Int: [RadioStation]] = [:]
    @State private var cachedDates: [Int: Date] = [:]
    @State private var nextOffset: Int?
    @State private var completed: Request?
    @State private var problem: String?
    @State private var showFavorites = false
    @FocusState private var editing: Bool

    private struct Request: Equatable {
        let filter: RadioCatalog.Filter
        let offset, revision: Int
        let bypassCache: Bool
    }

    private var request: Request {
        .init(filter: .init(country: country, language: language, bitrate: bitrate, name: submitted), offset: offset, revision: revision,
              bypassCache: bypassCache)
    }

    private var stations: [RadioStation] {
        var seen = Set<UUID>()
        return pages.keys.sorted().flatMap { pages[$0] ?? [] }.filter { seen.insert($0.id).inserted }
    }

    private static let countries = ["", "CN", "HK", "TW", "JP", "KR", "US", "GB", "DE", "FR", "CA", "AU", "RU", "SG", "MY", "TH"]
    private static let languages = [("", "全部语言"), ("chinese", "中文"), ("cantonese", "粤语"), ("english", "英语"),
                                    ("japanese", "日语"), ("korean", "韩语"), ("spanish", "西班牙语"), ("french", "法语"),
                                    ("german", "德语"), ("russian", "俄语"), ("arabic", "阿拉伯语"), ("thai", "泰语")]

    var body: some View {
        let current = request
        let stations = self.stations
        List {
            Section {
                HStack {
                    TextField("按电台名称搜索", text: $query)
                        .focused($editing).submitLabel(.search).onSubmit(search)
                    Button("搜索", action: search).buttonStyle(.borderless)
                }
                Picker("国家和地区", selection: Binding(get: { country }, set: { if $0 != country { country = $0; reset() } })) {
                    ForEach(Self.countries, id: \.self) { code in
                        Text(code.isEmpty ? "全部国家和地区" : (Locale(identifier: "zh_CN").localizedString(forRegionCode: code) ?? code)).tag(code)
                    }
                }
                Picker("语言", selection: Binding(get: { language }, set: { if $0 != language { language = $0; reset() } })) {
                    ForEach(Self.languages.indices, id: \.self) { index in
                        let (id, label) = Self.languages[index]
                        Text(label).tag(id)
                    }
                }
                Picker("码率", selection: Binding(get: { bitrate }, set: { if $0 != bitrate { bitrate = $0; reset() } })) {
                    ForEach(RadioCatalog.Bitrate.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } footer: { Text("电台来自 Radio Browser，无需洛雪音源；仅显示目录中有 HTTPS 直播地址的电台。") }

            if let issue = favorites.problem { Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
            Section("电台目录") {
                if let oldest = cachedDates.values.min() {
                    Label {
                        Text("含缓存频道 · \(oldest, format: .dateTime.month().day().hour().minute())")
                    } icon: { Image(systemName: "clock") }
                    .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(stations) { station in
                    RadioStationRow(station: station) {
                        editing = false
                        player.playRadio(stations, at: station.id, fromFavorites: false)
                    }
                }
                if completed != current {
                    ProgressView(current.offset == 0 ? (pages.isEmpty ? "正在读取电台…" : "正在更新电台目录…") : "正在加载更多电台…")
                } else {
                    if let problem {
                        Text(problem).foregroundStyle(.secondary)
                        if !pages.isEmpty { Text("已保留当前目录，直播仍需要网络。").font(.caption).foregroundStyle(.secondary) }
                        Button("重试") { loadPage(current.offset, bypassCache: true) }
                    } else if stations.isEmpty {
                        Text("当前条件下没有可收听的电台。").foregroundStyle(.secondary)
                    }
                    if let nextOffset, problem == nil || (pages[current.offset] != nil && nextOffset > current.offset) {
                        Button { loadPage(nextOffset) } label: { Label("加载更多电台", systemImage: "arrow.down.circle") }
                    }
                }
            }
        }
        .navigationTitle("在线电台")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { showFavorites = true } label: { Label("电台收藏", systemImage: "star") }
                Button { loadPage(0, bypassCache: true) } label: { Label("刷新电台", systemImage: "arrow.clockwise") }
                    .disabled(completed != current)
            }
        }
        .task(id: current) { await load(current) }
        .sheet(isPresented: $showFavorites) { RadioFavoritesView() }
    }

    private func search() {
        editing = false
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if submitted == value, !pages.isEmpty { loadPage(0, bypassCache: true) }
        else { submitted = value; reset() }
    }

    private func reset() {
        pages = [:]; cachedDates = [:]; nextOffset = nil
        loadPage(0)
    }

    private func loadPage(_ offset: Int, bypassCache: Bool = false) {
        self.offset = offset; self.bypassCache = bypassCache; revision &+= 1; problem = nil
    }

    private func apply(_ stations: [RadioStation], next: Int?, at offset: Int, cachedAt: Date? = nil) {
        pages[offset] = stations
        cachedDates[offset] = cachedAt
        nextOffset = next
    }

    @MainActor private func load(_ current: Request) async {
        guard completed != current else { return }
        let cache = RadioDirectoryCache.shared
        let cached = await cache.snapshot(for: current.filter, offset: current.offset)
        guard !Task.isCancelled, current == request else { return }
        if let cached, pages[current.offset] == nil {
            apply(cached.stations, next: cached.nextOffset, at: current.offset, cachedAt: cached.savedAt)
        }
        if !current.bypassCache, cached?.isFresh() == true { completed = current; return }
        do {
            let page = try await RadioCatalog.search(current.filter, offset: current.offset)
            guard !Task.isCancelled, current == request else { return }
            if current.offset == 0 { pages = [:]; cachedDates = [:] }
            apply(page.stations, next: page.nextOffset, at: current.offset)
            problem = nil; completed = current
            await cache.store(page, for: current.filter, offset: current.offset)
        } catch {
            guard !Task.isCancelled, current == request else { return }
            problem = (error as? PlayerIssue)?.message ?? "无法读取电台，请检查网络后重试。"
            completed = current
        }
    }
}

private struct RadioFavoritesView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var favorites: RadioFavorites
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let issue = favorites.problem { Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
                if favorites.stations.isEmpty { Text("还没有收藏的电台。").foregroundStyle(.secondary) }
                ForEach(favorites.stations) { station in
                    RadioStationRow(station: station) {
                        player.playRadio(favorites.stations, at: station.id, fromFavorites: true)
                        dismiss()
                    }
                }
            }
            .navigationTitle("电台收藏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}

private struct RadioStationRow: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var favorites: RadioFavorites
    let station: RadioStation
    let play: () -> Void

    var body: some View {
        let selected = player.current?.id == station.track.id
        let saved = favorites.contains(station.id)
        HStack(spacing: 8) {
            Button(action: play) {
                HStack(spacing: 10) {
                    Image(systemName: selected ? "speaker.wave.2.fill" : "radio").frame(width: 24).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(station.name).foregroundStyle(.primary).lineLimit(2)
                        Text(station.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button { favorites.toggle(station) } label: {
                Image(systemName: saved ? "star.fill" : "star").frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(saved ? "取消收藏\(station.name)" : "收藏\(station.name)")
        }
    }
}

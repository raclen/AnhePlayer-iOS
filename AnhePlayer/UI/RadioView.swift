import SwiftUI
import UIKit

struct RadioView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var favorites: RadioFavorites
    @Environment(\.dynamicTypeSize) private var dynamicType
    @AppStorage("radio-country") private var country = "CN"
    @AppStorage("radio-language") private var language = "chinese"
    @AppStorage("radio-bitrate") private var bitrate = RadioCatalog.Bitrate.all
    @State private var query = ""
    @State private var browsing = RadioDirectoryBrowsing()
    @State private var command: Load?
    @State private var completed: Load?
    @State private var failure: String?
    @State private var panel: Panel?

    private enum Panel: String, Identifiable {
        case directory, favorites, settings
        var id: Self { self }
    }

    private struct Load: Equatable {
        let page: RadioDirectoryBrowsing.Request
        var force = false
        var token: UUID?
    }

    private var filter: RadioCatalog.Filter {
        RadioCatalog.Filter(country: country, language: language, bitrate: bitrate, name: query).normalized
    }
    private var request: Load { command.flatMap { $0.page.filter == filter ? $0 : nil } ?? .init(page: .init(filter: filter)) }
    private var stations: [RadioStation] { browsing.filter == filter ? browsing.stations : [] }
    private var loading: Bool { completed != request }
    private var updating: Bool { loading && !request.page.append }
    private var directoryError: String? { loading ? nil : failure }
    private var hasDirectory: Bool { browsing.filter == filter }
    private var nextPage: RadioDirectoryBrowsing.Request? {
        guard hasDirectory, let next = browsing.nextPage else { return nil }
        return directoryError != nil && next == request.page ? nil : next
    }
    private var count: Int { player.isRadio ? player.queue.count : stations.count }
    private var position: Int { player.isRadio ? player.index : browsing.candidateIndex(lastID: player.lastRadioID) }
    private var station: RadioStation? {
        if player.isRadio { return player.currentRadioStation }
        let index = position
        return stations.indices.contains(index) ? stations[index] : nil
    }

    var body: some View {
        let current = request
        GeometryReader { geometry in
            ScrollView {
                if geometry.size.width >= 600, geometry.size.width > geometry.size.height, !dynamicType.isAccessibilitySize {
                    HStack(spacing: 24) {
                        stationCard(compact: true).frame(maxWidth: .infinity)
                        controls.frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: 900)
                    .padding(.horizontal, AnheTheme.contentInset)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                } else {
                    VStack(spacing: 20) {
                        stationCard()
                        controls
                    }
                    .frame(maxWidth: 480)
                    .padding(.horizontal, AnheTheme.contentInset)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(AnheTheme.paper)
        .navigationTitle("在线电台")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { panel = .favorites } label: { Label("收藏电台", systemImage: "star") }
                Button { refresh(.random) } label: { Label("随机刷新电台", systemImage: "arrow.clockwise") }
                    .disabled(loading)
                Button { panel = .settings } label: { Label("电台设置", systemImage: "gearshape") }
            }
        }
        .sheet(item: $panel) { item in
            NavigationStack {
                if item == .settings {
                    RadioSettingsView(showClose: true)
                } else {
                    stationBrowser(initialMode: item == .favorites ? .favorites : .directory)
                }
            }
            .tint(AnheTheme.accent)
            .presentationDragIndicator(.visible)
        }
        .onChange(of: filter) { value in
            if command?.page.filter != value { command = nil }
        }
        .task(id: current) { await load(current) }
    }

    private var playbackStatus: (title: String, symbol: String, color: Color) {
        if player.isRadio {
            if player.problem != nil { return ("连接失败", "exclamationmark.circle.fill", .red) }
            if player.loading { return ("连接中", "clock", AnheTheme.accent) }
            if player.wantsPlay { return ("直播中", "dot.radiowaves.left.and.right", .green) }
            return ("已暂停", "pause.circle", .secondary)
        }
        if updating && !hasDirectory { return ("目录加载中", "clock", .secondary) }
        return ("就绪", "radio", .secondary)
    }

    private func stationCard(compact: Bool = false) -> some View {
        let status = playbackStatus
        return VStack(spacing: compact ? 9 : 14) {
            HStack(spacing: 8) {
                Label(status.title, systemImage: status.symbol)
                    .foregroundStyle(status.color)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(position + 1) / \(count)")
                        .monospacedDigit().foregroundStyle(.secondary)
                        .accessibilityLabel("第 \(position + 1) 台，共 \(count) 台")
                }
            }
            .font(.subheadline.weight(.semibold))

            Image(systemName: "radio")
                .font(.system(size: compact ? 32 : 46, weight: .medium))
                .foregroundStyle(AnheTheme.accent)
                .frame(width: compact ? 64 : 88, height: compact ? 64 : 88)
                .background(AnheTheme.accentSurface, in: RoundedRectangle(cornerRadius: compact ? 16 : 22))
                .accessibilityHidden(true)

            Text(station?.name ?? (updating ? "正在读取电台…" : "暂无可收听的电台"))
                .font((compact ? Font.title3 : Font.title2).weight(.bold))
                .multilineTextAlignment(.center)
                .lineLimit(dynamicType.isAccessibilitySize ? nil : 3)
                .accessibilityAddTraits(.isHeader)
            if let station {
                if !station.location.isEmpty {
                    Text(station.location).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if !station.format.isEmpty {
                    Text(station.format).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(AnheTheme.paper, in: Capsule())
                }
            } else if !updating && directoryError == nil {
                Text("试试在筛选设置中放宽地区、语言或码率限制。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if player.isRadio, let message = player.radioRecoveryMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if player.isRadio, let problem = player.problem {
                Text(problem).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                Button("重试连接", action: player.resume).buttonStyle(.borderless)
                    .frame(minHeight: 44)
            }
            if let directoryStatus {
                directoryStatus.font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if let directoryError {
                if !hasDirectory { Text(directoryError).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center) }
                Button("重试目录", action: retry).buttonStyle(.borderless)
                    .frame(minHeight: 44)
            }
            if let problem = favorites.problem {
                Text(problem).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
            }
        }
        .padding(compact ? 14 : 18)
        .frame(maxWidth: .infinity)
        .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var controls: some View {
        VStack(spacing: 12) {
            RadioTuningDial(index: position, count: count) { direction in step(direction, wraps: false) }
            HStack(spacing: 0) {
                let saved = station.map { favorites.contains($0.id) } ?? false
                control(saved ? "取消收藏当前台" : "收藏当前台", symbol: saved ? "star.fill" : "star", accent: saved) {
                    if let station { favorites.toggle(station) }
                }.disabled(station == nil)
                control("上一台", symbol: "backward.end.fill") { step(-1) }.disabled(count < 2)
                playButton
                control("下一台", symbol: "forward.end.fill") { step(1) }.disabled(count < 2)
                control("电台列表", symbol: "list.bullet", accent: true) { panel = .directory }
            }
            .frame(maxWidth: 400)
            if player.isRadio {
                Button {
                    player.leaveRadio()
                } label: {
                    Label(player.hasMusicToRestore ? "返回音乐队列" : "退出电台", systemImage: "arrow.uturn.backward")
                        .font(.subheadline).frame(minHeight: 44)
                }.buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func control(_ title: String, symbol: String, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(accent ? AnheTheme.accent : Color.primary)
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
    }

    private var playButton: some View {
        let active = player.isRadio && player.wantsPlay
        let connecting = player.isRadio && player.loading
        return Button(action: togglePlayback) {
            ZStack {
                Circle().fill(AnheTheme.accentSurface)
                if connecting {
                    ProgressView().tint(AnheTheme.accent)
                } else {
                    Image(systemName: active ? "pause.fill" : "play.fill")
                        .font(.system(size: 27, weight: .semibold)).foregroundStyle(AnheTheme.accent)
                }
            }
            .frame(width: 62, height: 62)
        }
        .buttonStyle(.borderless)
        .disabled(station == nil)
        .accessibilityLabel(player.isRadio && player.problem != nil ? "重试连接" : active ? "暂停电台" : "播放电台")
    }

    private func stationBrowser(initialMode: RadioStationBrowser.Mode) -> some View {
        RadioStationBrowser(initialMode: initialMode, query: $query, directory: stations,
                            loading: loading, appending: request.page.append, hasDirectory: hasDirectory,
                            hasMore: nextPage != nil, status: directoryStatus, error: directoryError,
                            refresh: { refresh(.popular) }, retry: retry, loadMore: loadMore) { item, mode in
            if mode == .favorites { player.playRadio(favorites.stations, at: item.id, origin: .favorites) }
            else { player.playRadio(stations, at: item.id, origin: .directory(filter)) }
            panel = nil
        }
    }

    private var directoryStatus: Text? {
        if directoryError != nil && hasDirectory { return Text("更新失败，已保留目录 · 直播需联网") }
        if updating && hasDirectory { return Text("正在更新电台目录…") }
        if hasDirectory, let date = browsing.cachedAt {
            return Text("含缓存频道 · \(date, format: .dateTime.month().day().hour().minute())")
        }
        return nil
    }

    private func togglePlayback() {
        if player.isRadio { player.toggle() }
        else if let station { player.playRadio(stations, at: station.id, origin: .directory(filter)) }
    }

    private func step(_ direction: Int, wraps: Bool = true) {
        guard count > 1 else { return }
        let target = position + direction
        if !wraps, !(0..<count).contains(target) { return }
        UISelectionFeedbackGenerator().selectionChanged()
        if player.isRadio { player.skip(direction) }
        else {
            let list = stations
            let selected = (target + list.count) % list.count
            player.playRadio(list, at: list[selected].id, origin: .directory(filter), step: direction)
        }
    }

    private func refresh(_ order: RadioCatalog.Order) {
        guard !loading else { return }
        command = .init(page: .init(filter: filter, order: order), force: true, token: UUID())
    }

    private func retry() {
        guard !loading else { return }
        command = .init(page: request.page, force: true, token: UUID())
    }

    private func loadMore() {
        guard !loading, let nextPage else { return }
        command = .init(page: nextPage, token: UUID())
    }

    @MainActor private func load(_ current: Load) async {
        guard current == request, completed != current else { return }
        let page = current.page
        if browsing.filter != page.filter {
            browsing = RadioDirectoryBrowsing(); completed = nil
        }
        do {
            if current.token == nil && !page.filter.name.isEmpty { try await Task.sleep(nanoseconds: 350_000_000) }
            guard !Task.isCancelled, current == request else { return }
            let cache = RadioDirectoryCache.shared
            let snapshot = await cache.snapshot(for: page.filter, offset: page.offset, order: page.order)
            guard !Task.isCancelled, current == request else { return }
            if let snapshot, !current.force && snapshot.isFresh() {
                accept(snapshot.stations, next: snapshot.nextOffset, for: page, cachedAt: snapshot.savedAt)
                failure = nil; completed = current; return
            }
            if let snapshot, !hasDirectory || (page.append && !current.force) {
                accept(snapshot.stations, next: snapshot.nextOffset, for: page, cachedAt: snapshot.savedAt)
            }
            let result = try await RadioCatalog.search(page.filter, offset: page.offset, order: page.order)
            guard !Task.isCancelled, current == request else { return }
            accept(result.stations, next: result.nextOffset, for: page)
            failure = nil; completed = current
            await cache.store(result, for: page.filter, offset: page.offset, order: page.order)
        } catch {
            guard !Task.isCancelled, current == request else { return }
            failure = page.append ? "更多电台加载失败，请检查网络后重试。" : (error as? PlayerIssue)?.message ?? "无法读取电台，请检查网络后重试。"
            completed = current
        }
    }

    private func accept(_ stations: [RadioStation], next: Int?, for page: RadioDirectoryBrowsing.Request, cachedAt: Date? = nil) {
        browsing.apply(stations, nextOffset: next, for: page, cachedAt: cachedAt)
        if page.append { player.appendRadioStations(stations, for: page.filter) }
    }
}

private struct RadioTuningDial: View {
    let index, count: Int
    let step: (Int) -> Void
    @State private var lastShift = 0

    var body: some View {
        VStack(spacing: 6) {
            Canvas { context, size in
                let center = size.width / 2
                let ticks = Int(center / 13)
                for tick in (-ticks)...ticks {
                    let x = center + CGFloat(tick) * 13
                    let height: CGFloat = tick == 0 ? 26 : ((tick + index) % 5 == 0 ? 18 : 9)
                    var mark = Path()
                    mark.move(to: CGPoint(x: x, y: (size.height - height) / 2))
                    mark.addLine(to: CGPoint(x: x, y: (size.height + height) / 2))
                    context.stroke(mark, with: .color(tick == 0 && count > 0 ? AnheTheme.accent : .secondary.opacity(0.55)),
                                   style: StrokeStyle(lineWidth: tick == 0 ? 2.5 : 1.25, lineCap: .round))
                }
            }
            .frame(height: 44)
            .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 18)
                .onChanged { value in
                    guard count > 1, abs(value.translation.width) > abs(value.translation.height) else { return }
                    let shift = Int(value.translation.width / 36)
                    guard shift != lastShift else { return }
                    step(shift > lastShift ? -1 : 1)
                    lastShift = shift
                }
                .onEnded { _ in lastShift = 0 })
            Text(count > 1 ? "左右拨动调频" : "调频标尺").font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("调频标尺")
        .accessibilityValue(count > 0 ? "第 \(index + 1) 台，共 \(count) 台" : "无电台")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }
}

private struct RadioStationBrowser: View {
    enum Mode: Hashable { case directory, favorites }

    @EnvironmentObject private var favorites: RadioFavorites
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode
    @State private var favoriteQuery = ""
    @State private var favoriteRevision = 0
    @State private var tail: CGFloat?
    @State private var wantsNextPage = false
    @FocusState private var editing: Bool
    @Binding var query: String
    let directory: [RadioStation]
    let loading, appending, hasDirectory, hasMore: Bool
    let status: Text?
    let error: String?
    let refresh, retry, loadMore: () -> Void
    let select: (RadioStation, Mode) -> Void

    init(initialMode: Mode, query: Binding<String>, directory: [RadioStation], loading: Bool, appending: Bool,
         hasDirectory: Bool, hasMore: Bool, status: Text?, error: String?, refresh: @escaping () -> Void,
         retry: @escaping () -> Void, loadMore: @escaping () -> Void, select: @escaping (RadioStation, Mode) -> Void) {
        _mode = State(initialValue: initialMode); _query = query; self.directory = directory
        self.loading = loading; self.appending = appending; self.hasDirectory = hasDirectory; self.hasMore = hasMore
        self.status = status; self.error = error; self.refresh = refresh; self.retry = retry; self.loadMore = loadMore
        self.select = select
    }

    private var isFavoriteMode: Bool { mode == .favorites }
    private var activeQuery: Binding<String> { isFavoriteMode ? $favoriteQuery : $query }
    private var visible: [RadioStation] {
        guard isFavoriteMode else { return directory }
        let search = favoriteQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return search.isEmpty ? favorites.stations : favorites.stations.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }
    private var autoPaging: Bool { !isFavoriteMode && !directory.isEmpty && !loading && hasMore && error == nil }
    private var title: String {
        isFavoriteMode ? "收藏电台" : (query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "电台列表" : "搜索结果")
    }

    var body: some View {
        let favoriteRequest: Int? = isFavoriteMode ? favoriteRevision : nil
        GeometryReader { geometry in
            List {
                Section {
                    Picker("电台列表范围", selection: $mode) {
                        Text("全部").tag(Mode.directory)
                        Text("收藏（\(favorites.stations.count)）").tag(Mode.favorites)
                    }.pickerStyle(.segmented)
                    HStack {
                        Image(systemName: "magnifyingglass").accessibilityHidden(true).foregroundStyle(.secondary)
                        TextField(isFavoriteMode ? "搜索收藏电台" : "搜索电台名称", text: activeQuery)
                            .focused($editing).submitLabel(.search).onSubmit { editing = false }
                            .autocorrectionDisabled()
                        if !activeQuery.wrappedValue.isEmpty {
                            Button { activeQuery.wrappedValue = "" } label: {
                                Image(systemName: "xmark.circle.fill").frame(minWidth: 44, minHeight: 44)
                            }.buttonStyle(.borderless).accessibilityLabel("清空搜索")
                        }
                    }
                } footer: {
                    if isFavoriteMode { Text("收藏不受目录筛选限制") }
                    else { status ?? Text("按当前筛选搜索 · 已加载 \(directory.count) 个") }
                }
                Section {
                    if isFavoriteMode { favoriteStatus }
                    else if loading && !hasDirectory { ProgressView("正在读取电台…") }
                    if visible.isEmpty { emptyStatus }
                    ForEach(visible) { item in
                        RadioStationRow(station: item) { editing = false; select(item, mode) }
                    }
                    if !isFavoriteMode { pagination }
                } header: {
                    if isFavoriteMode { Text("\(visible.count) 个电台") }
                    else { Text("已加载 \(directory.count) 个") }
                }
            }
            .anheLibraryListStyle()
            .coordinateSpace(name: "radio-browser-list")
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture(minimumDistance: 15).onEnded { gesture in
                wantsNextPage = autoPaging && gesture.translation.height < -15 && abs(gesture.translation.height) > abs(gesture.translation.width)
                considerNextPage(at: tail, viewport: geometry.size.height)
            })
            .onPreferenceChange(RadioBrowseTail.self) { value in
                tail = value
                considerNextPage(at: value, viewport: geometry.size.height)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    editing = false
                    if isFavoriteMode { favoriteRevision &+= 1 } else { refresh() }
                } label: { Label("刷新", systemImage: "arrow.clockwise") }
                .disabled(isFavoriteMode ? favorites.isRefreshing : loading)
                if !isFavoriteMode {
                    NavigationLink { RadioSettingsView() } label: { Label("筛选设置", systemImage: "line.3.horizontal.decrease.circle") }
                }
            }
        }
        .onChange(of: mode) { _ in editing = false; wantsNextPage = false }
        .onChange(of: query) { _ in wantsNextPage = false }
        .onChange(of: loading) { _ in wantsNextPage = false }
        .task(id: favoriteRequest) {
            if favoriteRequest != nil { await favorites.refreshMetadata() }
        }
    }

    @ViewBuilder private var favoriteStatus: some View {
        if favorites.isRefreshing { ProgressView("正在刷新收藏…") }
        if let issue = favorites.problem { Text(issue).foregroundStyle(.red).font(.caption) }
        if let issue = favorites.refreshProblem, !favorites.isRefreshing {
            Text(issue).foregroundStyle(.red).font(.caption)
            Button("重试更新收藏") { favoriteRevision &+= 1 }
        }
    }

    @ViewBuilder private var emptyStatus: some View {
        if isFavoriteMode {
            Text(favorites.stations.isEmpty ? "还没有收藏电台，点电台右侧的星星即可收藏。" : "没有匹配的收藏电台，试试更换名称或清空搜索。")
                .foregroundStyle(.secondary)
        } else if !loading && error == nil {
            Text(hasMore ? "当前批次暂无可用电台，可继续加载。" : "没有匹配电台，试试更换名称或调整筛选设置。")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var pagination: some View {
        if loading && appending { ProgressView("正在加载更多电台…") }
        if let error {
            Text(error).font(.caption).foregroundStyle(.red)
            Button("重试", action: retry)
        }
        if !loading && hasMore {
            Button(action: loadMore) { Label("加载更多电台", systemImage: "arrow.down.circle") }
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: RadioBrowseTail.self, value: geometry.frame(in: .named("radio-browser-list")).minY)
                    }
                }
        } else if !loading && error == nil && !directory.isEmpty {
            Text("已加载全部匹配电台").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func considerNextPage(at position: CGFloat?, viewport: CGFloat) {
        // 必须发生用户向下浏览，且触到列表尾部；首屏出现、切换标签或分页完成不续触发。
        guard wantsNextPage, autoPaging, let position, position >= 0, position < viewport else { return }
        wantsNextPage = false
        loadMore()
    }
}

private struct RadioBrowseTail: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

private struct RadioSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("radio-country") private var country = "CN"
    @AppStorage("radio-language") private var language = "chinese"
    @AppStorage("radio-bitrate") private var bitrate = RadioCatalog.Bitrate.all
    @AppStorage(Player.radioReconnectKey) private var autoReconnect = true
    var showClose = false

    private static let countries = ["", "CN", "HK", "TW", "JP", "KR", "US", "GB", "DE", "FR", "CA", "AU", "RU", "SG", "MY", "TH"]
    private static let languages = [("", "全部语言"), ("chinese", "中文"), ("cantonese", "粤语"), ("english", "英语"),
                                    ("japanese", "日语"), ("korean", "韩语"), ("spanish", "西班牙语"), ("french", "法语"),
                                    ("german", "德语"), ("russian", "俄语"), ("arabic", "阿拉伯语"), ("thai", "泰语")]

    var body: some View {
        Form {
            Section {
                Picker("国家和地区", selection: $country) {
                    ForEach(Self.countries, id: \.self) { code in
                        Text(code.isEmpty ? "全部国家和地区" : (Locale(identifier: "zh_CN").localizedString(forRegionCode: code) ?? code)).tag(code)
                    }
                }
                Picker("广播语言", selection: $language) {
                    ForEach(Self.languages.indices, id: \.self) { index in
                        let (id, title) = Self.languages[index]
                        Text(title).tag(id)
                    }
                }
                Picker("码率过滤", selection: $bitrate) {
                    ForEach(RadioCatalog.Bitrate.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Button("重置电台筛选") { country = "CN"; language = "chinese"; bitrate = .all }
            } header: { Text("电台筛选偏好") } footer: { Text("筛选仅影响目录，不改变正在收听的电台、队列或收藏。") }
            Section {
                Toggle("掉线与卡顿自动重连", isOn: $autoReconnect)
            } header: { Text("播放稳定性") } footer: { Text("直播断开或缓冲超时时尝试重连当前台。暂停、退出电台或换台会取消之前的连接。") }
            Section {
                Text("电台来自 Radio Browser，无需洛雪音源。iOS 仅播放 HTTPS 直播流。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(AnheTheme.paper)
        .navigationTitle("电台设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showClose { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}

private struct RadioStationRow: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var favorites: RadioFavorites
    let station: RadioStation
    let select: () -> Void

    var body: some View {
        let selected = player.currentRadioStation?.id == station.id
        let saved = favorites.contains(station.id)
        HStack(spacing: 8) {
            Button(action: select) {
                HStack(spacing: 10) {
                    Image(systemName: selected && player.wantsPlay && !player.loading ? "speaker.wave.2.fill" : "radio")
                        .frame(width: 26).foregroundStyle(selected ? AnheTheme.accent : Color.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(station.name).fontWeight(selected ? .semibold : .regular).foregroundStyle(.primary).lineLimit(2)
                        Text(station.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button { favorites.toggle(station) } label: {
                Image(systemName: saved ? "star.fill" : "star").frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(saved ? "取消收藏\(station.name)" : "收藏\(station.name)")
        }
        .listRowBackground(selected ? AnheTheme.accentSurface : nil)
    }
}

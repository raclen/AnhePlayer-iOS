import SwiftUI
import WebKit

// 父页面只需 QQMusicView()；账号由本页面管理，不增加任何全局 environment。
@MainActor
struct QQMusicView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var playlists: LocalPlaylists
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var account = QQMusicAccount()
    @State private var tab: QQMusicTab = .recommendations
    @State private var showLogin = false
    @State private var showLogout = false
    @State private var revision = 0
    @State private var createName = "QQ 音乐推荐"
    @State private var showCreate = false
    @State private var notice: String?

    private struct Request: Equatable {
        let tab: QQMusicTab
        let revision: Int
        let session: UUID
        let active: Bool
        let login: Bool
    }
    private var request: Request {
        .init(tab: tab, revision: revision, session: account.sessionID, active: scenePhase == .active, login: showLogin)
    }

    var body: some View {
        List {
            accountSection
            if let problem = account.problem {
                Section {
                    AnheItemInfo(tone: .warning, text: problem)
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
            }
            if account.profile != nil {
                Section {
                    AnheSegmentedPicker(options: QQMusicTab.allCases, selection: $tab, title: { $0.rawValue })
                        .accessibilityLabel("账号内容")
                }
                .listRowSeparator(.hidden).listRowBackground(AnheTheme.paper)
                contentSection
            }
            if let notice {
                Section {
                    AnheItemInfo(tone: .info, text: notice)
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
            }
            Section {
                AnheItemInfo(tone: .info,
                             text: "账号仅用于读取本人授权的推荐与歌单。播放继续使用支持 QQ 音乐的洛雪音源，授权不会交给音源脚本。",
                             detail: "此 iOS 官方网页登录接入尚待真机验收；官方页面、回调或权限不支持时，会明确提示，不能保证一定登录成功。")
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
        }
        .anheLibraryListStyle()
        .navigationTitle("QQ 音乐").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { revision &+= 1 } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .disabled(account.profile == nil || account.loading || showLogin)
            }
        }
        .task(id: request) {
            let current = request
            guard current.active, !current.login else { return }
            await account.restore()
            guard !Task.isCancelled, request == current else { return }
            await account.load(current.tab, force: current.revision > 0)
        }
        .onChange(of: tab) { _ in account.selectTab(); notice = nil }
        .onChange(of: scenePhase) { phase in if phase != .active { account.cancelWork() } }
        .onDisappear { account.cancelWork() }
        .sheet(isPresented: $showLogin, onDismiss: { account.cancelLogin() }) {
            QQMusicLoginView(account: account).anheSheetStyle()
        }
        .confirmationDialog("退出 QQ 音乐账号？", isPresented: $showLogout, titleVisibility: .visible) {
            Button("退出并移除本机授权", role: .destructive) { account.logout(); notice = nil }
            Button("取消", role: .cancel) { }
        } message: {
            Text("清除本机授权与内存中的账号内容，在途请求作废。已保存的本地歌单和正在播放的队列不受影响。")
        }
        .alert("保存已加载的推荐", isPresented: $showCreate) {
            TextField("歌单名称", text: $createName)
            Button("保存") {
                guard let tracks = account.recommendations, !tracks.isEmpty else { return }
                notice = playlists.create(createName, tracks: tracks) ? "已保存到本地歌单。" : playlists.problem
            }
            .disabled(!LocalPlaylists.isValidName(createName))
            Button("取消", role: .cancel) { }
        } message: { Text("只保存当前已加载的普通 QQ 曲目，不保存账号资料或授权。") }
    }

    private var accountSection: some View {
        Section {
            if let profile = account.profile {
                HStack {
                    Label {
                        Text(profile.nickname).font(AnheTypography.main.weight(.semibold)).foregroundStyle(AnheTheme.text).lineLimit(1)
                    } icon: {
                        Image(systemName: "person.crop.circle").foregroundStyle(AnheTheme.accent)
                    }
                    .privacySensitive()
                    Spacer()
                    Menu {
                        Button("切换账号") { openLogin() }
                        Button("退出账号", role: .destructive) { showLogout = true }
                    } label: {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(AnheTheme.subText)
                            .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AnheIconButtonStyle())
                    .accessibilityLabel("QQ 音乐账号管理")
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "music.note")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(AnheTheme.accent)
                            .frame(width: 38, height: 38)
                            .background(AnheTheme.accentSurface, in: RoundedRectangle(cornerRadius: AnheShape.thumb, style: .continuous))
                            .accessibilityHidden(true)
                        Text("QQ 音乐账号专区").font(AnheTypography.title).foregroundStyle(AnheTheme.text)
                    }
                    Text("在官方网页中自行选择普通登录或扫码，并完成本人授权。仅核验成功后保存本机钥匙串。")
                        .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    if account.verifying {
                        HStack(spacing: 10) {
                            ProgressView().tint(AnheTheme.accent)
                            Text("正在核验已保存的账号…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                        .frame(minHeight: AppLayout.controlHeight)
                    }
                    Button("打开官方登录网页") { openLogin() }
                        .buttonStyle(AnheButtonStyle(kind: .primary))
                        .disabled(account.verifying)
                    if account.hasSavedLogin {
                        Button("重新核验本机授权") {
                            Task { await account.restore(force: true) }
                        }
                        .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                        .disabled(account.verifying)
                        Button("移除本机授权", role: .destructive) { showLogout = true }
                            .font(AnheTypography.sub).foregroundStyle(AnheTheme.danger)
                            .frame(minHeight: AppLayout.controlHeight)
                            .buttonStyle(AnheButtonStyle(kind: .plain))
                    }
                }
                .padding(AppLayout.padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .anheCardSurface(radius: AnheShape.small)
                .listRowInsets(EdgeInsets(top: 6, leading: AnheTheme.contentInset, bottom: 6, trailing: AnheTheme.contentInset))
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
            }
        }
    }

    @ViewBuilder private var contentSection: some View {
        Section {
            if tab == .recommendations {
                if let tracks = account.recommendations {
                    if tracks.isEmpty {
                        AnheStateCard(symbol: "music.note", title: "官方暂未返回猜你喜欢曲目",
                                      message: "可稍后刷新，不会用游客推荐替代。",
                                      actionTitle: "刷新", action: { revision &+= 1 })
                            .listRowBackground(AnheTheme.paper)
                            .listRowSeparator(.hidden)
                    } else {
                        HStack(spacing: 10) {
                            Button { player.play(tracks, from: 0) } label: {
                                Label("全部播放", systemImage: "play.fill").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(AnheButtonStyle(kind: .primary, compact: true))
                            Menu {
                                Button("新建本地歌单") { createName = "QQ 音乐推荐"; showCreate = true }
                                ForEach(playlists.lists) { list in
                                    Button("添加到 \(list.name)") {
                                        notice = playlists.add(tracks, to: list.id) ? "已添加到本地歌单。" : playlists.problem
                                    }
                                }
                            } label: {
                                Label("保存", systemImage: "plus")
                                    .font(AnheTypography.main.weight(.semibold))
                                    .foregroundStyle(AnheTheme.accent)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 38)
                                    .background(AnheTheme.accentSurface, in: Capsule())
                            }
                        }
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            QQMusicTrackRow(track: track, play: { player.play(tracks, from: index) })
                        }
                    }
                }
            } else {
                ForEach(account.playlists) { playlist in
                    NavigationLink {
                        QQMusicPlaylistView(account: account, playlist: playlist, session: account.sessionID)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "music.note.list").font(.title3).foregroundStyle(AnheTheme.accent)
                                .frame(width: AppLayout.thumbnail, height: AppLayout.thumbnail)
                                .background(AnheTheme.accentSurface, in: RoundedRectangle(cornerRadius: AnheShape.thumb, style: .continuous))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(playlist.title).font(AnheTypography.main).foregroundStyle(AnheTheme.text).lineLimit(2)
                                let meta = [playlist.creator.isEmpty ? nil : playlist.creator, playlist.songCount.map { "\($0) 首" }]
                                    .compactMap { $0 }.joined(separator: " · ")
                                if !meta.isEmpty { Text(meta).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText).lineLimit(1) }
                            }
                        }.frame(minHeight: AppLayout.rowHeight)
                    }
                }
                if !account.loading && account.playlists.isEmpty && account.contentProblem == nil {
                    AnheStateCard(symbol: "music.note.list", title: "尚无已加载的歌单")
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
                if account.nextPlaylistOffset != nil {
                    Button("加载更多") { Task { await account.load(tab, more: true) } }
                        .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                        .disabled(account.loading)
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
            }
            if account.loading {
                HStack(spacing: 10) {
                    ProgressView().tint(AnheTheme.accent)
                    Text("正在读取官方账号内容…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                .frame(minHeight: AppLayout.controlHeight)
            }
            if let error = account.contentProblem {
                VStack(alignment: .leading, spacing: 8) {
                    AnheItemInfo(tone: .warning, text: error)
                    Button("重试") { revision &+= 1 }
                        .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                }
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
            }
        } header: {
            AnheItemOuterTitle(tab.rawValue)
        }
    }
    private func openLogin() { account.beginLogin(); notice = nil; showLogin = true }
}

@MainActor
private struct QQMusicPlaylistView: View {
    @ObservedObject var account: QQMusicAccount
    let playlist: QQMusicPlaylist
    @State private var session: UUID
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var playlists: LocalPlaylists
    @Environment(\.scenePhase) private var scenePhase
    @State private var tracks: [Track] = []
    @State private var nextOffset: Int? = 0
    @State private var loading = false
    @State private var problem: String?
    @State private var notice: String?
    @State private var revision = 0
    @State private var requestID = UUID()
    @State private var visible = true
    @State private var moreTask: Task<Void, Never>?
    @State private var showCreate = false
    @State private var name = ""

    init(account: QQMusicAccount, playlist: QQMusicPlaylist, session: UUID) {
        _account = ObservedObject(wrappedValue: account)
        self.playlist = playlist
        // 导航目的页首次打开时绑定账号；父视图重绘不能把旧详情偷偷绑定到新账号。
        _session = State(initialValue: session)
    }

    var body: some View {
        List {
            if account.sessionID != session {
                AnheItemInfo(tone: .warning, text: "账号会话已变化，请返回重新打开歌单。")
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("只读取当前账号获准访问的内容；播放、保存只使用当前已加载的 \(tracks.count) 首曲目。")
                            .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        HStack(spacing: 10) {
                            Button { player.play(tracks, from: 0) } label: {
                                Label("播放已加载", systemImage: "play.fill").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(AnheButtonStyle(kind: .primary, compact: true))
                            Menu {
                                Button("新建本地歌单") { name = String(playlist.title.prefix(80)); showCreate = true }
                                ForEach(playlists.lists) { list in
                                    Button("添加到 \(list.name)") {
                                        notice = playlists.add(tracks, to: list.id) ? "已添加到本地歌单。" : playlists.problem
                                    }
                                }
                            } label: {
                                Label("保存", systemImage: "plus")
                                    .font(AnheTypography.main.weight(.semibold))
                                    .foregroundStyle(AnheTheme.accent)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 38)
                                    .background(AnheTheme.accentSurface, in: Capsule())
                            }
                        }.disabled(tracks.isEmpty)
                    }
                    .padding(AppLayout.padding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .anheCardSurface(radius: AnheShape.small)
                    .listRowInsets(EdgeInsets(top: 6, leading: AnheTheme.contentInset, bottom: 6, trailing: AnheTheme.contentInset))
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
                }
                Section {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        QQMusicTrackRow(track: track, play: { player.play(tracks, from: index) })
                    }
                    if loading {
                        HStack(spacing: 10) {
                            ProgressView().tint(AnheTheme.accent)
                            Text("正在读取歌单…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                        .frame(minHeight: AppLayout.controlHeight)
                    }
                    if let problem {
                        AnheItemInfo(tone: .warning, text: problem)
                            .listRowBackground(AnheTheme.paper)
                            .listRowSeparator(.hidden)
                    }
                    if nextOffset != nil {
                        Button(problem == nil ? "加载更多" : "重试当前页") {
                            moreTask?.cancel(); moreTask = Task { await loadPage() }
                        }
                        .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                        .disabled(loading)
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                    } else if !loading && tracks.isEmpty {
                        AnheStateCard(symbol: "music.note", title: "该歌单暂无可读取曲目")
                            .listRowBackground(AnheTheme.paper)
                            .listRowSeparator(.hidden)
                    }
                    if let notice {
                        AnheItemInfo(tone: .info, text: notice)
                            .listRowBackground(AnheTheme.paper)
                            .listRowSeparator(.hidden)
                    }
                } header: {
                    AnheItemOuterTitle("歌曲")
                }
            }
        }
        .anheLibraryListStyle().navigationTitle(playlist.title).navigationBarTitleDisplayMode(.inline)
        .task(id: revision) { if nextOffset == 0 && tracks.isEmpty { await loadPage() } }
        .onAppear { visible = true }
        .onChange(of: account.sessionID) { _ in cancel(); tracks = []; nextOffset = nil; notice = nil }
        .onChange(of: scenePhase) { phase in
            if phase != .active { cancel() }
            else if nextOffset == 0 && tracks.isEmpty { revision &+= 1 }
        }
        .onDisappear { visible = false; cancel() }
        .alert("保存已加载的歌曲", isPresented: $showCreate) {
            TextField("歌单名称", text: $name)
            Button("保存") {
                guard session == account.sessionID else { return }
                notice = playlists.create(name, tracks: tracks) ? "已保存到本地歌单。" : playlists.problem
            }
            .disabled(!LocalPlaylists.isValidName(name))
            Button("取消", role: .cancel) { }
        } message: { Text("不自动补齐未加载的页，不保存账号授权。") }
    }
    private func cancel() { requestID = UUID(); moreTask?.cancel(); moreTask = nil; loading = false }
    private func loadPage() async {
        guard visible, !loading, scenePhase == .active, session == account.sessionID, let offset = nextOffset else { return }
        let request = UUID(); requestID = request; loading = true; problem = nil
        defer { if request == requestID { loading = false } }
        do {
            let page = try await account.detail(playlist.id, offset: offset, session: session)
            guard visible, !Task.isCancelled, requestID == request, account.sessionID == session, scenePhase == .active else { return }
            var seen = Set(tracks.map(\.id))
            tracks.append(contentsOf: page.tracks.filter { seen.insert($0.id).inserted })
            nextOffset = page.nextOffset
        } catch {
            guard !Task.isCancelled, requestID == request, account.sessionID == session else { return }
            problem = QQMusicAccountError.message(error)
        }
    }
}

@MainActor
private struct QQMusicTrackRow: View {
    let track: Track
    let play: () -> Void
    @EnvironmentObject private var playlists: LocalPlaylists
    @State private var problem: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button(action: play) { trackLabel(track, catalogArtwork: true) }.buttonStyle(.plain)
                Menu {
                    ForEach(playlists.lists) { list in
                        Button("添加到 \(list.name)") {
                            if !playlists.add(track, to: list.id) { problem = playlists.problem }
                        }
                    }
                    if playlists.lists.isEmpty { Text("请先新建本地歌单") }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(AnheTheme.subText)
                        .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AnheIconButtonStyle())
                .accessibilityLabel("\(track.title)的歌单操作")
            }
            if let problem { Text(problem).font(AnheTypography.sub).foregroundStyle(AnheTheme.danger) }
        }.frame(minHeight: AppLayout.rowHeight)
    }
}

@MainActor
private struct QQMusicLoginView: View {
    @ObservedObject var account: QQMusicAccount
    @StateObject private var session = QQMusicWebSession()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("请在下面的官方网页自行选择普通登录或扫码，并亲自同意授权。")
                        .font(AnheTypography.main).foregroundStyle(AnheTheme.text)
                    Text("所有二维码与回调留在同一临时网页会话。安禾不自动同意、不转交票据、不读取其他域的凭据。")
                        .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    if let problem = session.problem {
                        AnheItemInfo(tone: .warning, text: problem)
                    }
                    HStack(spacing: 10) {
                        Button("我已授权，验证账号") { session.verify(account: account) { dismiss() } }
                            .buttonStyle(AnheButtonStyle(kind: .primary, compact: true))
                            .disabled(session.verifying || session.loading || session.pageFailed || !session.active)
                        Button("重新登录") { session.restart(account: account) }
                            .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                            .disabled(session.verifying)
                    }
                    if session.verifying {
                        HStack(spacing: 8) {
                            ProgressView().tint(AnheTheme.accent)
                            Text("正在核验当前本人账号…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                    }
                }
                .padding(AppLayout.padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AnheTheme.panel)
                Rectangle().fill(AnheTheme.stroke).frame(height: 0.5)
                if session.loading { ProgressView().progressViewStyle(.linear).tint(AnheTheme.accent).frame(maxWidth: .infinity) }
                if let webView = session.webView {
                    QQMusicWebPane(webView: webView).privacySensitive()
                } else {
                    AnheStateCard(symbol: "globe", title: "官方登录网页已关闭", message: "请重新打开登录。")
                        .padding(AppLayout.padding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(AnheTheme.paper)
                }
            }
            .navigationTitle("QQ 音乐官方授权").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { session.close(account: account); dismiss() } } }
            .onAppear { session.setActive(scenePhase == .active, account: account) }
            .onChange(of: scenePhase) { session.setActive($0 == .active, account: account) }
            .onDisappear { session.close(account: account) }
        }
        .anheNavigationStyle()
        .tint(AnheTheme.accent)
    }
}

@MainActor
private struct QQMusicWebPane: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) { }
}

@MainActor
private final class QQMusicWebSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published private(set) var webView: WKWebView?
    @Published private(set) var loading = true
    @Published private(set) var verifying = false
    @Published private(set) var pageFailed = false
    @Published private(set) var problem: String?
    @Published private(set) var active = true
    private var generation = UUID()
    private var navigationID = UUID()
    private var verificationTask: Task<Void, Never>?
    private weak var verifyingAccount: QQMusicAccount?

    override init() { super.init(); makeWebView() }
    private func makeWebView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self; view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        webView = view; loading = true; pageFailed = false; problem = nil
        // 不伪造客户端 UA，不注入脚本，不接 JS bridge，不从官方页提取票据或二维码。
        view.load(URLRequest(url: QQMusicOfficial.entry, cachePolicy: .reloadIgnoringLocalCacheData))
    }
    private func invalidate() {
        generation = UUID(); verificationTask?.cancel(); verificationTask = nil
        verifyingAccount?.cancelLogin(); verifyingAccount = nil; verifying = false
    }
    func setActive(_ value: Bool, account: QQMusicAccount) {
        active = value
        if !value { invalidate(); account.cancelLogin() }
    }
    func close(account: QQMusicAccount) {
        invalidate(); account.cancelLogin(); active = false
        webView?.stopLoading(); webView?.navigationDelegate = nil; webView?.uiDelegate = nil
        // 释放唯一的非持久 dataStore，不调用全局 Cookie 存储或清理其他专区。
        webView = nil
    }
    func restart(account: QQMusicAccount) {
        close(account: account); active = true; navigationID = UUID(); makeWebView()
    }
    private func candidates(in view: WKWebView) async -> [QQMusicCredential] {
        await withCheckedContinuation { continuation in
            view.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: QQMusicCredential.candidates(cookies: cookies))
            }
        }
    }
    func verify(account: QQMusicAccount, success: @escaping @MainActor () -> Void) {
        guard active, !verifying, !loading, !pageFailed, let view = webView else { return }
        invalidate(); verifying = true; verifyingAccount = account; problem = nil
        let attempt = generation, navigation = navigationID
        verificationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == attempt { self.verifying = false; self.verificationTask = nil; self.verifyingAccount = nil }
            }
            var lastError: Error = QQMusicAccountError.missingSession
            let deadline = Date().addingTimeInterval(45)
            // 官方回调落盘有过渡状态，最多四轮重读；不重复请求回调、不无限轮询。
            for round in 0..<4 {
                guard self.isCurrent(view, attempt: attempt, navigation: navigation) else { return }
                if Date() >= deadline { break }
                let snapshots = await self.candidates(in: view)
                guard self.isCurrent(view, attempt: attempt, navigation: navigation) else { return }
                for candidate in snapshots.prefix(2) {
                    do {
                        try await account.login(candidate) { [weak self] in
                            guard let self, Date() < deadline, self.isCurrent(view, attempt: attempt, navigation: navigation) else { return false }
                            let latest = await self.candidates(in: view)
                            return Date() < deadline && self.isCurrent(view, attempt: attempt, navigation: navigation) && latest.contains(candidate)
                        }
                        guard self.isCurrent(view, attempt: attempt, navigation: navigation) else { return }
                        success(); return
                    } catch {
                        guard !Task.isCancelled, self.isCurrent(view, attempt: attempt, navigation: navigation) else { return }
                        lastError = error
                        if Date() >= deadline { self.problem = "账号核验等待超时，请重试验证；本次未保存授权。"; return }
                        if case QQMusicAccountError.identity = error { self.problem = QQMusicAccountError.message(error); return }
                        if case QQMusicAccountError.keychain = error { self.problem = QQMusicAccountError.message(error); return }
                        if !(error is QQMusicAccountError) { self.problem = QQMusicAccountError.message(error); return }
                    }
                }
                if round < 3 {
                    do { try await Task.sleep(nanoseconds: 1_200_000_000) } catch { return }
                }
            }
            guard self.isCurrent(view, attempt: attempt, navigation: navigation) else { return }
            self.problem = QQMusicAccountError.message(lastError)
        }
    }
    private func isCurrent(_ view: WKWebView, attempt: UUID, navigation: UUID) -> Bool {
        !Task.isCancelled && active && !loading && !pageFailed && generation == attempt && navigationID == navigation &&
            webView === view && QQMusicOfficial.allowsNavigation(view.url)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard self.webView === webView, QQMusicOfficial.allowsNavigation(navigationAction.request.url),
              !navigationAction.shouldPerformDownload else {
            if self.webView === webView {
                if navigationAction.targetFrame?.isMainFrame != false { invalidate(); loading = false; pageFailed = true }
                problem = "已阻止非允许的官方 HTTPS 跳转。如官方要求外部客户端或其他来源，本页无法完成该方式，请在官网选择其他登录方式。"
            }
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard self.webView === webView, QQMusicOfficial.allowsNavigation(navigationResponse.response.url), navigationResponse.canShowMIMEType else {
            decisionHandler(.cancel); return
        }
        if let response = navigationResponse.response as? HTTPURLResponse, !(200..<400).contains(response.statusCode) {
            if navigationResponse.isForMainFrame { invalidate(); pageFailed = true }
            problem = "官方登录网页暂不可用，请稍后重新登录。"
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard self.webView === webView else { return }
        navigationID = UUID(); invalidate(); loading = true; pageFailed = false
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard self.webView === webView else { return }
        loading = false
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(webView) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(webView) }
    private func failed(_ view: WKWebView) {
        guard webView === view else { return }
        invalidate(); loading = false; pageFailed = true; problem = "官方网页加载失败，请检查网络后重新登录；本次没有确认登录成功。"
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed(webView) }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // 用户点击的官方新窗口仍在这一 WKWebView 内继续，不把回调交给 Safari 或其他客户端。
        guard self.webView === webView, active, QQMusicOfficial.allowsNavigation(navigationAction.request.url) else { return nil }
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
}

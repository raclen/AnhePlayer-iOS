import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

struct NeteaseRecommendationsView: View {
    @EnvironmentObject private var account: NeteaseAccount
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var sources: SourceLibrary
    @State private var tab: NeteaseRecommendationTab = .radar
    @State private var revision = 0
    @State private var refreshHandled = 0
    @State private var showLogin = false
    @State private var showLogout = false
    @State private var myPlaylistsSession: MyPlaylistsSession?
    let createPlaylist: (Track) -> Void

    private struct MyPlaylistsSession: Identifiable { let id: UUID }

    private struct Request: Equatable {
        let tab: NeteaseRecommendationTab
        let revision: Int
        let session: UUID
    }
    private var request: Request { .init(tab: tab, revision: revision, session: account.sessionID) }

    var body: some View {
        List {
            if account.profile != nil { tabs }
            accountSection
            if let problem = account.problem {
                Section {
                    AnheItemInfo(tone: .warning, text: problem)
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
            }
            if account.profile != nil { recommendationSection }
        }
        .anheLibraryListStyle()
        .navigationTitle("网易云推荐").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { revision &+= 1 } label: { Label("刷新推荐", systemImage: "arrow.clockwise") }
                    .disabled(account.profile == nil || account.loading != nil)
            }
        }
        .task { await account.restore() }
        .task(id: request) {
            let current = request
            await account.load(current.tab, force: current.revision > refreshHandled)
            if !Task.isCancelled, request == current { refreshHandled = current.revision }
        }
        .sheet(isPresented: $showLogin) { NeteaseLoginView().environmentObject(account).anheSheetStyle() }
        .sheet(item: $myPlaylistsSession) { session in
            NeteaseMyPlaylistsView(session: session.id, createPlaylist: createPlaylist).environmentObject(account)
                .downloadQualitySheet()
                .anheSheetStyle()
        }
        .confirmationDialog("退出网易云账号？", isPresented: $showLogout, titleVisibility: .visible) {
            Button("退出并移除本机授权", role: .destructive) { account.logout() }
            Button("取消", role: .cancel) { }
        } message: { Text("将清除本机账号授权、内存推荐和账号歌单，已保存的本地歌单与正在播放的队列不受影响。") }
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(NeteaseRecommendationTab.allCases) { option in
                Button { tab = option } label: {
                    VStack(spacing: 5) {
                        Image(systemName: option == .radar ? "dot.radiowaves.left.and.right" : option == .daily ? "flame" : "waveform")
                            .font(.system(size: 18, weight: tab == option ? .semibold : .regular)).accessibilityHidden(true)
                        Text(option.title).font(AnheTypography.sub.weight(tab == option ? .semibold : .regular))
                    }
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .foregroundStyle(tab == option ? AnheTheme.accent : AnheTheme.subText)
                    .background(tab == option ? AnheTheme.accentSurface : Color.clear,
                                in: RoundedRectangle(cornerRadius: AnheShape.small - 4, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(AnheButtonStyle(kind: .plain)).accessibilityAddTraits(tab == option ? .isSelected : [])
            }
        }
        .padding(4)
        .anheCardSurface(radius: AnheShape.small)
        .listRowInsets(EdgeInsets(top: 8, leading: AnheTheme.contentInset, bottom: 8, trailing: AnheTheme.contentInset))
        .listRowSeparator(.hidden).listRowBackground(AnheTheme.paper)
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
                        Button("切换账号") { showLogin = true }
                        Button("退出账号", role: .destructive) { showLogout = true }
                    } label: {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(AnheTheme.subText)
                            .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AnheIconButtonStyle())
                    .accessibilityLabel("网易云账号管理")
                }
                Button { myPlaylistsSession = .init(id: account.sessionID) } label: {
                    HStack(spacing: 8) {
                        LibraryEntryLabel(title: "我的歌单 · 创建与收藏", symbol: "music.note.list")
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            .foregroundStyle(AnheTheme.subText.opacity(0.6))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
            } else if account.verifying {
                HStack(spacing: 10) {
                    ProgressView().tint(AnheTheme.accent)
                    Text("正在验证网易云账号…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                .frame(minHeight: AppLayout.controlHeight)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "waveform")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(AnheTheme.accent)
                            .frame(width: 38, height: 38)
                            .background(AnheTheme.accentSurface, in: RoundedRectangle(cornerRadius: AnheShape.thumb, style: .continuous))
                            .accessibilityHidden(true)
                        Text("网易云音乐专属推荐").font(AnheTypography.title).foregroundStyle(AnheTheme.text)
                    }
                    Text("登录后查看我的歌单、私人雷达、每日推荐与私人漫游。账号只用于读取账号内容，播放仍需要支持网易云的洛雪音源。")
                        .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    Button(account.expired ? "重新授权网易云账号" : "登录网易云音乐") { showLogin = true }
                        .buttonStyle(AnheButtonStyle(kind: .primary))
                    if account.hasSavedLogin && !account.expired {
                        Button("重新验证已保存的账号") { revision &+= 1; Task { await account.restore(force: true) } }
                            .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                    }
                    if account.hasSavedLogin {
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

    private var recommendationSection: some View {
        Section {
            if let collection = account.collections[tab] {
                collectionHeader(collection)
                    .listRowInsets(EdgeInsets(top: 6, leading: AnheTheme.contentInset, bottom: 6, trailing: AnheTheme.contentInset))
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
                if collection.tracks.isEmpty {
                    AnheStateCard(symbol: "waveform", title: "暂无推荐曲目",
                                  message: "可点击刷新重试。", actionTitle: "刷新", action: { revision &+= 1 })
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
                ForEach(Array(collection.tracks.enumerated()), id: \.element.id) { index, track in
                    HStack(spacing: 8) {
                        Button { player.play(collection.tracks, from: index) } label: { trackLabel(track, catalogArtwork: true) }
                            .buttonStyle(.plain)
                        Menu { TrackActions(track: track, createPlaylist: createPlaylist) } label: {
                            Image(systemName: "ellipsis")
                                .foregroundStyle(AnheTheme.subText)
                                .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(AnheIconButtonStyle())
                        .accessibilityLabel("\(track.title)的操作")
                    }
                    .frame(minHeight: AppLayout.rowHeight)
                    .contextMenu { TrackActions(track: track, createPlaylist: createPlaylist) }
                }
            }
            if account.loading == tab {
                HStack(spacing: 10) {
                    ProgressView().tint(AnheTheme.accent)
                    Text("正在加载\(tab.title)…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                .frame(minHeight: AppLayout.controlHeight)
            }
            if let message = account.errors[tab] {
                VStack(alignment: .leading, spacing: 8) {
                    AnheItemInfo(tone: .warning, text: message)
                    Button("重试") { revision &+= 1 }
                        .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                }
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
            }
            if sources.name == nil {
                AnheItemInfo(tone: .info, text: "请在设置中启用支持网易云的洛雪音源后播放。")
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
        }
    }

    private func collectionHeader(_ collection: NeteaseRecommendationsAPI.Collection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if let first = collection.tracks.first {
                    TrackThumbnail(track: first, edge: 64, radius: AnheShape.small, catalogArtwork: true).accessibilityHidden(true)
                } else {
                    Image(systemName: "waveform").font(.system(size: 28, weight: .medium)).foregroundStyle(AnheTheme.accent)
                        .frame(width: 64, height: 64)
                        .background(AnheTheme.accentSurface, in: RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(collection.title).font(AnheTypography.title).foregroundStyle(AnheTheme.text)
                    AnheBadge(text: "精选收录 \(collection.tracks.count) 首")
                }
            }
            Text(collection.detail).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
            HStack(spacing: 10) {
                Button { player.play(collection.tracks, from: 0) } label: {
                    Label("全部播放", systemImage: "play.fill").frame(maxWidth: .infinity)
                }.buttonStyle(AnheButtonStyle(kind: .primary, compact: true))
                Button { player.playShuffled(collection.tracks) } label: {
                    Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
                }.buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
            }
            .disabled(collection.tracks.isEmpty)
        }
        .padding(AppLayout.padding).frame(maxWidth: .infinity, alignment: .leading)
        .anheCardSurface(radius: AnheShape.small)
    }
}

private struct NeteaseMyPlaylistsView: View {
    @EnvironmentObject private var account: NeteaseAccount
    @Environment(\.dismiss) private var dismiss
    @State private var revision = 0
    @State private var force = false
    @State private var allRemaining = false
    let session: UUID
    let createPlaylist: (Track) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    AnheItemInfo(tone: .info,
                                 text: "已载入 \(account.myPlaylists.count) 个歌单\(account.myPlaylistsLoaded && account.myPlaylistsNextOffset == nil ? " · 已全部载入" : "")",
                                 detail: "仅查看当前已验证账号创建和收藏的歌单。私有歌单不使用公开链接兜底，也不会向公开链接传递授权；浏览不会改变正在播放的队列。")
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
                if account.sessionID == session, account.profile != nil {
                    playlistSection("我创建的歌单", createdByMe: true)
                    playlistSection("我收藏的歌单", createdByMe: false)
                    Section {
                        if account.myPlaylistsLoading {
                            HStack(spacing: 10) {
                                ProgressView().tint(AnheTheme.accent)
                                Text("正在读取我的歌单…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                            }
                            .frame(minHeight: AppLayout.controlHeight)
                        }
                        if let error = account.myPlaylistsError {
                            VStack(alignment: .leading, spacing: 8) {
                                AnheItemInfo(tone: .warning, text: error)
                                Button("重试本次读取") { revision &+= 1 }
                                    .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                            }
                            .listRowBackground(AnheTheme.paper)
                            .listRowSeparator(.hidden)
                        } else if account.myPlaylistsNextOffset != nil {
                            HStack(spacing: 10) {
                                Button("加载更多歌单") { request(force: false, allRemaining: false) }
                                    .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                                Button("载入全部剩余") { request(force: false, allRemaining: true) }
                                    .buttonStyle(AnheButtonStyle(kind: .subtle, compact: true))
                            }
                            .listRowBackground(AnheTheme.paper)
                            .listRowSeparator(.hidden)
                        }
                        if account.myPlaylistsLoaded && account.myPlaylists.isEmpty {
                            AnheStateCard(symbol: "music.note.list", title: "当前账号暂无创建或收藏的歌单")
                                .listRowBackground(AnheTheme.paper)
                                .listRowSeparator(.hidden)
                        }
                    }.disabled(account.myPlaylistsLoading)
                } else {
                    AnheItemInfo(tone: .warning, text: "账号会话已改变，请关闭后重新进入我的歌单。")
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
            }
            .anheLibraryListStyle().privacySensitive()
            .navigationTitle("我的网易云歌单").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { request(force: true, allRemaining: false) } label: { Label("刷新我的歌单", systemImage: "arrow.clockwise") }
                        .disabled(account.myPlaylistsLoading || account.sessionID != session || account.profile == nil)
                }
            }
            .task(id: revision) {
                guard account.sessionID == session, revision > 0 || !account.myPlaylistsLoaded else { return }
                await account.loadMyPlaylists(force: force, allRemaining: allRemaining)
            }
            .onChange(of: account.sessionID) { _ in dismiss() }
        }
        .anheNavigationStyle()
        .tint(AnheTheme.accent)
    }

    private func request(force: Bool, allRemaining: Bool) {
        self.force = force; self.allRemaining = allRemaining; revision &+= 1
    }

    private func playlistSection(_ title: String, createdByMe: Bool) -> some View {
        Section {
            ForEach(account.myPlaylists.filter { $0.createdByMe == createdByMe }) { item in
                NavigationLink {
                    NeteaseMyPlaylistDetailView(item: item, session: session, version: account.myPlaylistsVersion, createPlaylist: createPlaylist)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: createdByMe ? "music.note.list" : "bookmark")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(AnheTheme.accent)
                            .frame(width: AppLayout.thumbnail, height: AppLayout.thumbnail)
                            .background(AnheTheme.accentSurface, in: RoundedRectangle(cornerRadius: AnheShape.thumb, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(AnheTypography.main).foregroundStyle(AnheTheme.text).lineLimit(2)
                            Text([item.songCount.map { "\($0) 首" }, item.creator.isEmpty ? nil : item.creator].compactMap { $0 }.joined(separator: " · "))
                                .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText).lineLimit(1)
                        }
                    }.frame(minHeight: AppLayout.rowHeight)
                }
            }
        } header: {
            AnheItemOuterTitle(title)
        }
    }
}

private struct NeteaseMyPlaylistDetailView: View {
    @EnvironmentObject private var account: NeteaseAccount
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var sources: SourceLibrary
    @State private var revision = 0
    @State private var force = false
    @State private var allRemaining = false
    let item: NeteaseRecommendationsAPI.MyPlaylist
    let session, version: UUID
    let createPlaylist: (Track) -> Void
    private var validSession: Bool {
        account.sessionID == session && account.myPlaylistsVersion == version && account.profile != nil
    }

    var body: some View {
        List {
            if validSession {
                if let loaded = account.myPlaylist, loaded.detail.id == item.id {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(loaded.detail.title).font(AnheTypography.title).foregroundStyle(AnheTheme.text)
                            AnheBadge(text: "已载入 \(loaded.tracks.count) 首 · 已读取 \(loaded.nextOffset ?? loaded.detail.songIDs.count)/\(loaded.detail.songIDs.count) 个歌曲位置")
                            Text("播放仅使用当前已载入的歌曲；授权不交给洛雪音源或公开链接。")
                                .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                            HStack(spacing: 10) {
                                Button { player.play(loaded.tracks, from: 0) } label: {
                                    Label("播放已载入", systemImage: "play.fill").frame(maxWidth: .infinity)
                                }.buttonStyle(AnheButtonStyle(kind: .primary, compact: true))
                                Button { player.playShuffled(loaded.tracks) } label: {
                                    Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
                                }.buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                            }.disabled(loaded.tracks.isEmpty)
                        }
                        .padding(AppLayout.padding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .anheCardSurface(radius: AnheShape.small)
                        .listRowInsets(EdgeInsets(top: 6, leading: AnheTheme.contentInset, bottom: 6, trailing: AnheTheme.contentInset))
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                    }
                    Section {
                        ForEach(Array(loaded.tracks.enumerated()), id: \.element.id) { index, track in
                            HStack(spacing: 8) {
                                Button { player.play(loaded.tracks, from: index) } label: { trackLabel(track, catalogArtwork: true) }
                                    .buttonStyle(.plain)
                                Menu { TrackActions(track: track, createPlaylist: createPlaylist) } label: {
                                    Image(systemName: "ellipsis")
                                        .foregroundStyle(AnheTheme.subText)
                                        .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(AnheIconButtonStyle())
                                .accessibilityLabel("\(track.title)的操作")
                            }.frame(minHeight: AppLayout.rowHeight)
                                .contextMenu { TrackActions(track: track, createPlaylist: createPlaylist) }
                        }
                        if loaded.detail.songIDs.isEmpty {
                            AnheStateCard(symbol: "music.note", title: "这个歌单暂无歌曲")
                                .listRowBackground(AnheTheme.paper)
                                .listRowSeparator(.hidden)
                        }
                    } header: {
                        AnheItemOuterTitle("歌曲")
                    }
                }
                Section {
                    if account.myPlaylistLoading {
                        HStack(spacing: 10) {
                            ProgressView().tint(AnheTheme.accent)
                            Text("正在读取歌单歌曲…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                        .frame(minHeight: AppLayout.controlHeight)
                    }
                    if let error = account.myPlaylistError {
                        VStack(alignment: .leading, spacing: 8) {
                            AnheItemInfo(tone: .warning, text: error)
                            Button("重试本次读取") { revision &+= 1 }
                                .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                        }
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                    } else if account.myPlaylist?.detail.id == item.id, account.myPlaylist?.nextOffset != nil {
                        HStack(spacing: 10) {
                            Button("加载更多歌曲") { request(force: false, allRemaining: false) }
                                .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                            Button("载入全部剩余") { request(force: false, allRemaining: true) }
                                .buttonStyle(AnheButtonStyle(kind: .subtle, compact: true))
                        }
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                    }
                    if sources.name == nil {
                        AnheItemInfo(tone: .info, text: "播放需要启用支持网易云的洛雪音源。")
                            .listRowBackground(AnheTheme.paper)
                            .listRowSeparator(.hidden)
                    }
                }.disabled(account.myPlaylistLoading)
            } else {
                AnheItemInfo(tone: .warning, text: "账号或歌单列表已改变，请返回我的歌单重新打开。旧会话内容已不可用。")
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
        }
        .anheLibraryListStyle().privacySensitive()
        .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { request(force: true, allRemaining: false) } label: { Label("刷新歌单", systemImage: "arrow.clockwise") }
                    .disabled(!validSession || account.myPlaylistLoading)
            }
        }
        .task(id: revision) {
            guard validSession else { return }
            await account.loadMyPlaylist(item.id, session: session, version: version, force: force, allRemaining: allRemaining)
        }
        .onDisappear { account.closeMyPlaylist() }
    }

    private func request(force: Bool, allRemaining: Bool) {
        self.force = force; self.allRemaining = allRemaining; revision &+= 1
    }
}

private struct NeteaseLoginView: View {
    private enum Mode: String, CaseIterable { case qr = "扫码授权", web = "官方网页", cookie = "Cookie 登录" }
    private struct Request: Equatable { let mode: Mode; let revision: Int; let active: Bool }
    @EnvironmentObject private var account: NeteaseAccount
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var mode: Mode = .qr
    @State private var revision = 0
    @State private var qrImage: UIImage?
    @State private var qrURL: URL?
    @State private var qrStatus = "正在生成登录二维码…"
    @State private var generatingQR = true
    @State private var cookie = ""
    @State private var problem: String?
    @State private var loginTask: Task<Void, Never>?
    @State private var submitting = false
    private var request: Request { .init(mode: mode, revision: revision, active: scenePhase == .active) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                AnheSegmentedPicker(options: Mode.allCases, selection: $mode, title: { $0.rawValue })
                    .accessibilityLabel("授权方式")
                    .disabled(submitting)
                    .padding(.horizontal, AnheTheme.contentInset).padding(.vertical, 8)
                if mode == .web {
                    NeteaseOfficialLoginPane(authorized: { dismiss() })
                } else {
                    List {
                        if mode == .qr { qrSection } else { cookieSection }
                        if let problem {
                            Section {
                                AnheItemInfo(tone: .error, text: problem)
                                    .listRowBackground(AnheTheme.paper)
                                    .listRowSeparator(.hidden)
                            }
                        }
                        Section {
                            AnheItemInfo(tone: .info,
                                         text: "仅向网易云官方 HTTPS 接口发送授权；授权只存本机钥匙串，不会加入备份、诊断信息或交给音源脚本。")
                                .listRowBackground(AnheTheme.paper)
                                .listRowSeparator(.hidden)
                        }
                    }
                    .anheLibraryListStyle()
                }
            }
            .background(AnheTheme.paper.ignoresSafeArea())
            .navigationTitle("登录网易云音乐").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task(id: request) { if request.mode == .qr && request.active { await pollQR() } }
            .onChange(of: mode) { _ in problem = nil; cookie = "" }
            .onDisappear { loginTask?.cancel(); account.cancelLogin(); cookie = ""; qrURL = nil; qrImage = nil }
        }
        .anheNavigationStyle()
        .tint(AnheTheme.accent)
    }

    private var qrSection: some View {
        Section {
            VStack(spacing: 14) {
                if let qrImage {
                    Image(uiImage: qrImage).interpolation(.none).resizable().scaledToFit()
                        .frame(maxWidth: 232, maxHeight: 232).padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous).strokeBorder(AnheTheme.stroke, lineWidth: 1))
                        .accessibilityLabel("网易云登录二维码").privacySensitive()
                } else if generatingQR { ProgressView().tint(AnheTheme.accent).frame(height: 160) }
                else { Image(systemName: "qrcode").font(.system(size: 64)).foregroundStyle(AnheTheme.subText).frame(height: 160) }
                Text(qrStatus).font(AnheTypography.main.weight(.medium)).foregroundStyle(AnheTheme.text).multilineTextAlignment(.center)
                Text("使用网易云音乐扫描二维码并确认。也可保存截图后从相册识别，或切换官方网页与 Cookie 登录。")
                    .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText).multilineTextAlignment(.center)
                if let qrURL {
                    Link("打开网易云授权页", destination: qrURL)
                        .font(AnheTypography.main.weight(.semibold))
                        .foregroundStyle(AnheTheme.accent)
                        .frame(minHeight: AppLayout.controlHeight)
                }
                Button("刷新二维码") { revision &+= 1 }
                    .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                    .disabled(account.verifying)
            }
            .frame(maxWidth: .infinity).padding(AppLayout.padding)
            .anheCardSurface(radius: AnheShape.small)
            .listRowInsets(EdgeInsets(top: 6, leading: AnheTheme.contentInset, bottom: 6, trailing: AnheTheme.contentInset))
            .listRowBackground(AnheTheme.paper)
            .listRowSeparator(.hidden)
        }
    }

    private var cookieSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                AnheItemEdit(title: "Cookie", placeholder: "粘贴包含 MUSIC_U 的 Cookie", text: $cookie, symbol: "key.horizontal", secure: true)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .privacySensitive()
                    .disabled(submitting)
                if submitting {
                    HStack(spacing: 10) {
                        ProgressView().tint(AnheTheme.accent)
                        Text("正在验证账号…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    }
                    .frame(minHeight: AppLayout.controlHeight)
                }
                Button("验证并登录") { submitCookie() }
                    .buttonStyle(AnheButtonStyle(kind: .primary))
                    .disabled(cookie.isEmpty || submitting)
            }
            .listRowBackground(AnheTheme.paper)
            .listRowSeparator(.hidden)
        } footer: {
            AnheItemOuterTip("只使用本人账号的授权。Cookie 等同登录凭据，请勿发送给他人；取消后会清空输入。")
        }
    }

    @MainActor private func submitCookie() {
        guard !submitting else { return }
        problem = nil
        do {
            let candidate = try NeteaseCredential(cookie)
            cookie = ""; submitting = true
            loginTask = Task { @MainActor in
                defer { submitting = false; loginTask = nil }
                do { try await account.login(candidate); try Task.checkCancellation(); dismiss() }
                catch { if !Task.isCancelled { problem = safeMessage(error) } }
            }
        } catch { problem = safeMessage(error) }
    }

    @MainActor private func pollQR() async {
        generatingQR = true; qrImage = nil; qrURL = nil; problem = nil; qrStatus = "正在生成登录二维码…"
        do {
            let key = try await account.api.qrKey()
            try Task.checkCancellation()
            var parts = URLComponents(string: "https://music.163.com/login")!
            parts.queryItems = [.init(name: "codekey", value: key)]
            guard let url = parts.url, let image = Self.qrImage(url.absoluteString) else { throw PlayerIssue("二维码生成失败，请重试。") }
            generatingQR = false; qrURL = url; qrImage = image; qrStatus = "请使用网易云音乐扫码"
            let deadline = Date().addingTimeInterval(180)
            var failures = 0
            while Date() < deadline {
                try await Task.sleep(nanoseconds: 2_500_000_000)
                let status: NeteaseRecommendationsAPI.QRStatus
                do {
                    status = try await account.api.checkQR(key)
                } catch {
                    try Task.checkCancellation(); failures += 1
                    if failures >= 3 { throw error }
                    qrStatus = "网络暂时不稳定，正在重试…"
                    continue
                }
                try Task.checkCancellation(); failures = 0
                switch status {
                case .waiting: qrStatus = "等待扫码…"
                case .scanned: qrStatus = "已扫码，请在网易云音乐中确认授权。"
                case .expired: qrStatus = "二维码已过期，请刷新。"; qrImage = nil; qrURL = nil; return
                case .authorized(let candidate):
                    qrStatus = "正在验证账号…"
                    try await account.login(candidate); try Task.checkCancellation(); dismiss(); return
                }
            }
            qrStatus = "扫码已超时，请刷新。"; qrImage = nil; qrURL = nil
        } catch {
            guard !Task.isCancelled else { return }
            generatingQR = false; qrStatus = "暂时无法完成扫码授权"; problem = safeMessage(error); qrImage = nil; qrURL = nil
        }
    }

    private func safeMessage(_ error: Error) -> String {
        (error as? PlayerIssue)?.message ?? (error as? NeteaseAccountError)?.errorDescription ?? "网易云授权失败，请检查网络后重试。"
    }

    private static func qrImage(_ content: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8); filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

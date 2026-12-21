import SwiftUI

struct WebDAVSettingsView: View {
    private enum Confirmation {
        case replace, clear, scripts
        var title: String {
            switch self {
            case .replace: return "覆盖本机可同步内容？"
            case .clear: return "清除本机 WebDAV 配置？"
            case .scripts: return "开启音源脚本原文同步？"
            }
        }
        var explanation: String {
            switch self {
            case .replace: return "仅替换预览中存在且已开启的分区；显式空扩展分区会清空对应收藏。缺失分区保持本机不变。不会删除音频或中断播放；恢复脚本须验证且不会自动启用。"
            case .clear: return "将删除本机钥匙串中的连接设置并关闭自动同步，不会删除云端备份。"
            case .scripts: return "音源 JavaScript 会原文上传到你的 WebDAV，可能包含脚本作者写入的私有令牌。请确认服务器可信、脚本可分享；应用账号登录态和当前选中音源不会上传。恢复后验证脚本，但不会自动启用。"
            }
        }
    }

    @EnvironmentObject private var sync: WebDAVSync
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var autoSync = false
    @State private var content = WebDAVContentOptions()
    @State private var confirmation: Confirmation?

    private var editingSavedConfiguration: Bool {
        guard let saved = sync.configuration else { return false }
        return saved.server.absoluteString == address && saved.username == username && password.isEmpty
            && saved.autoSync == autoSync && content == sync.content
    }

    var body: some View {
        List {
            connection
            contentSelection
            operations
            if let preview = sync.preview { restorePreview(preview) }
            if sync.operation != nil || sync.message != nil || sync.problem != nil || sync.lastSync != nil { status }
        }
        .anheSettingsListStyle()
        .navigationTitle("备份与同步")
        .navigationBarTitleDisplayMode(.inline)
        .tint(AnheTheme.accent)
        .onAppear(perform: loadDraft)
        .onDisappear { password = ""; sync.discardPreview() }
        .confirmationDialog(confirmation?.title ?? "确认操作", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { choice in
            switch choice {
            case .replace: Button("覆盖恢复", role: .destructive) { sync.restore(replacing: true) }
            case .clear: Button("清除本机配置", role: .destructive) { if sync.clearConfiguration() { loadDraft() } }
            case .scripts: Button("我已了解，开启原文同步") { content.lxSources = true }
            }
            Button("取消", role: .cancel) { }
        } message: { choice in Text(choice.explanation) }
    }

    private var connection: some View {
        Section {
            TextField("HTTPS WebDAV 目录地址", text: $address)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("用户名", text: $username)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField(sync.configuration == nil ? "密码或应用密码" : "密码（留空保留已保存的密码）", text: $password)
            Toggle("前台自动同步", isOn: $autoSync)
            Button { sync.test(address: address, username: username, password: password) } label: {
                Label("测试连接", systemImage: "checkmark.circle")
            }
            Button {
                if sync.save(address: address, username: username, password: password, autoSync: autoSync, content: content) { loadDraft() }
            } label: { Label("保存配置", systemImage: "key") }
            .disabled(editingSavedConfiguration)
            if sync.configuration != nil {
                Button("清除本机配置", role: .destructive) { confirmation = .clear }
            }
        } header: {
            Text("WebDAV 连接")
        } footer: {
            Text("填写服务端目录而非 JSON 文件地址。只支持 HTTPS；连接配置保存在本机钥匙串。自动同步需主动开启并保存，只在 App 前台启动。")
        }
        .disabled(sync.operation != nil || sync.preview != nil)
    }

    private var contentSelection: some View {
        Section {
            Toggle("歌曲歌单与歌曲收藏", isOn: $content.songs)
            Toggle("国内／网络电台收藏", isOn: $content.domesticRadio)
            Toggle("公开在线歌单收藏", isOn: $content.onlinePlaylists)
            Toggle("洛雪音源脚本原文", isOn: Binding(
                get: { content.lxSources },
                set: { enabled in
                    if enabled { confirmation = .scripts } else { content.lxSources = false }
                }
            ))
            if content.lxSources {
                Text("脚本原文会上传，可能包含私有令牌；恢复须验证且不会自动启用。")
                    .font(.footnote).foregroundStyle(.orange)
            }
        } header: { Text("同步内容 · 仅本机设置") } footer: {
            Text("修改后请保存配置。关闭不会删除云端副本，重新开启先取并集。在线歌单只同步公开路由和展示信息，不同步曲目明细或账号歌单。")
        }
        .disabled(sync.operation != nil || sync.preview != nil)
    }

    private var operations: some View {
        Section {
            Button { sync.backup() } label: { Label("备份到 WebDAV", systemImage: "icloud.and.arrow.up") }
            Button { sync.loadPreview() } label: { Label("读取恢复预览", systemImage: "icloud.and.arrow.down") }
            Button { sync.synchronize() } label: {
                LibraryEntryLabel(title: "立即同步", symbol: "arrow.triangle.2.circlepath", emphasized: true)
            }
            .listRowBackground(AnheTheme.accentSurface)
        } header: {
            Text("备份与同步")
        } footer: {
            if !editingSavedConfiguration { Text("请先保存当前连接配置。") }
            else { Text("旧歌曲备份仍取并集，不传播删除。扩展收藏首次取并集，后续传播删除；删除与修改冲突保留仍存在的内容并计数。仅操作已开启内容；不包含音频、历史、队列或账号登录态。") }
        }
        .disabled(!editingSavedConfiguration || sync.operation != nil || sync.preview != nil)
    }

    private func restorePreview(_ preview: WebDAVRestorePreview) -> some View {
        Section("恢复预览") {
            if let date = preview.date { LabeledContent("备份时间") { Text(date, format: .dateTime.year().month().day().hour().minute()) } }
            LabeledContent("歌单", value: "\(preview.playlists) 张 · \(preview.songs) 首")
            LabeledContent("歌曲收藏", value: "\(preview.favorites) 首")
            LabeledContent("旧全球电台收藏", value: "\(preview.stations) 个")
            companionCounts(preview.companion)
            if preview.skipped > 0 {
                Text("有 \(preview.skipped) 条记录不受支持或格式不完整。追加时不导入，云端扩展未知条目仍保留；为避免误删，不允许覆盖恢复。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("追加恢复 · 保留本机内容") { sync.restore(replacing: false) }
            if preview.canReplace {
                Button("覆盖恢复…", role: .destructive) { confirmation = .replace }
            }
            Button("关闭预览") { sync.discardPreview() }
        }
        .disabled(sync.operation != nil)
    }

    @ViewBuilder private func companionCounts(_ summary: WebDAVCompanionSummary) -> some View {
        if summary.sections.contains(.domesticRadio) {
            LabeledContent("国内／网络电台", value: "\(summary.domesticRadio) 个")
        }
        if summary.sections.contains(.onlinePlaylists) {
            LabeledContent("公开在线歌单", value: "\(summary.onlinePlaylists) 张")
        }
        if summary.sections.contains(.lxSources) {
            LabeledContent("音源脚本", value: "\(summary.lxSources) 个 · 恢复后不自动启用")
        }
        if summary.conflicts > 0 {
            Text("\(summary.conflicts) 处冲突保留了仍存在的内容；双方不同修改优先保留本机版本。")
                .font(.footnote).foregroundStyle(.orange)
        }
        if summary.skipped > 0 {
            LabeledContent("保留的未知扩展条目", value: "\(summary.skipped) 条")
        }
    }

    private var status: some View {
        Section("操作状态") {
            if let operation = sync.operation { ProgressView(operation) }
            if let message = sync.message { Label(message, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
            if let problem = sync.problem { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            if let summary = sync.companionSummary { companionCounts(summary) }
            if let date = sync.lastSync { LabeledContent("本次会话最近同步") { Text(date, format: .dateTime.month().day().hour().minute()) } }
        }
    }

    private func loadDraft() {
        address = sync.configuration?.server.absoluteString ?? ""
        username = sync.configuration?.username ?? ""
        autoSync = sync.configuration?.autoSync ?? false
        content = sync.content
        password = ""
    }
}

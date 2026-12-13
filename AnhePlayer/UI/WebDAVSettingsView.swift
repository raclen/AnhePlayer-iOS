import SwiftUI

struct WebDAVSettingsView: View {
    private enum Confirmation {
        case replace, clear
        var title: String { self == .replace ? "覆盖本机可同步内容？" : "清除本机 WebDAV 配置？" }
        var explanation: String {
            self == .replace
                ? "会按备份替换可恢复的本机歌单和收藏。不会删除本地音频、下载文件或中断当前播放。"
                : "将删除本机钥匙串中的连接设置并关闭自动同步，不会删除云端备份。"
        }
    }

    @EnvironmentObject private var sync: WebDAVSync
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var autoSync = false
    @State private var confirmation: Confirmation?

    private var editingSavedConfiguration: Bool {
        guard let saved = sync.configuration else { return false }
        return saved.server.absoluteString == address && saved.username == username && password.isEmpty && saved.autoSync == autoSync
    }

    var body: some View {
        List {
            connection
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
                if sync.save(address: address, username: username, password: password, autoSync: autoSync) { loadDraft() }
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
            else { Text("同步歌单、歌曲收藏和电台收藏。合并同步不传播删除；仍在另一端的条目可能被加回。不包含本地音频、下载文件、历史、队列或音源脚本。") }
        }
        .disabled(!editingSavedConfiguration || sync.operation != nil || sync.preview != nil)
    }

    private func restorePreview(_ preview: WebDAVBackup.Preview) -> some View {
        Section("恢复预览") {
            if let date = preview.date { LabeledContent("备份时间") { Text(date, format: .dateTime.year().month().day().hour().minute()) } }
            LabeledContent("歌单", value: "\(preview.playlists) 张 · \(preview.songs) 首")
            LabeledContent("歌曲收藏", value: "\(preview.favorites) 首")
            LabeledContent("电台收藏", value: "\(preview.stations) 个")
            if preview.skipped > 0 {
                Text("有 \(preview.skipped) 条记录不受支持或格式不完整，追加时会跳过；为避免误删，不允许覆盖恢复。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("追加恢复 · 保留本机内容") { sync.restore(replacing: false) }
            if preview.canReplace {
                Button("覆盖恢复…", role: .destructive) { confirmation = .replace }
            }
            Button("关闭预览") { sync.discardPreview() }
        }
    }

    private var status: some View {
        Section("操作状态") {
            if let operation = sync.operation { ProgressView(operation) }
            if let message = sync.message { Label(message, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
            if let problem = sync.problem { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            if let date = sync.lastSync { LabeledContent("本次会话最近同步") { Text(date, format: .dateTime.month().day().hour().minute()) } }
        }
    }

    private func loadDraft() {
        address = sync.configuration?.server.absoluteString ?? ""
        username = sync.configuration?.username ?? ""
        autoSync = sync.configuration?.autoSync ?? false
        password = ""
    }
}

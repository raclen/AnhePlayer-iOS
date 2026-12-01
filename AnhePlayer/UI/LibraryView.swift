import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var sources: SourceLibrary
    @State private var query = ""
    @State private var rows: [Track] = []
    @State private var message: String?
    @State private var searching = false
    @State private var request: Task<Void, Never>?
    @State private var showQueue = false
    @FocusState private var editing: Bool

    var body: some View {
        NavigationStack {
            List {
                Section("在线搜索 · 网易云") {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("歌名或歌手", text: $query).focused($editing).submitLabel(.search).onSubmit(search)
                        Button("搜索", action: search).buttonStyle(.borderless)
                            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searching)
                    }
                    if searching { ProgressView("正在搜索…") }
                    if let message { Text(message).foregroundStyle(.secondary) }
                    if !rows.isEmpty {
                        Button { player.play(rows, from: 0) } label: { Label("按顺序播放这 \(rows.count) 首", systemImage: "play.fill") }
                        ForEach(rows) { track in
                            Button { if let i = rows.firstIndex(of: track) { player.play(rows, from: i) } } label: { trackLabel(track) }
                        }
                    }
                }
                Section("音源") {
                    NavigationLink { SourcesView() } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("洛雪音源", systemImage: "waveform.path.ecg")
                            Text(sources.name ?? (sources.busy ? "正在初始化…" : "未启用 · 在线播放前请先导入"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Button { editing = false; player.play(Track.samples, from: 0) } label: {
                        Label("连播《晨光》和《暮色》", systemImage: "headphones")
                    }
                } header: { Text("离线试听") } footer: { Text("两段各 12 秒，无需网络或音源。开始播放后即可锁屏试听切歌。") }
            }
            .navigationTitle("AnhePlayer")
            .onChange(of: query) { _ in request?.cancel(); rows = []; searching = false; message = nil }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if player.current != nil { PlayerBar { showQueue = true } }
            }
            .sheet(isPresented: $showQueue) { QueueView() }
        }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        editing = false; request?.cancel(); searching = true; rows = []; message = nil
        request = Task { @MainActor in
            do {
                let result = try await NeteaseCatalog.search(text)
                guard !Task.isCancelled else { return }
                rows = result; message = result.isEmpty ? "没有找到匹配的歌曲。" : nil
            } catch {
                guard !Task.isCancelled else { return }
                message = (error as? PlayerIssue)?.message ?? "网络请求失败，请检查连接后重试。"
            }
            searching = false
        }
    }
}

private func trackLabel(_ track: Track) -> some View {
    HStack {
        VStack(alignment: .leading, spacing: 3) {
            Text(track.title).foregroundStyle(.primary).lineLimit(2)
            Text(track.artist.isEmpty ? "未知歌手" : track.artist).font(.caption).foregroundStyle(.secondary)
        }
        Spacer(); Text(clockText(Double(track.seconds))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }.contentShape(Rectangle())
}

private func clockText(_ value: Double) -> String {
    let n = Int(max(0, value)); return String(format: "%d:%02d", n / 60, n % 60)
}

private struct PlayerBar: View {
    @EnvironmentObject var player: Player
    let open: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = player.problem { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button(action: open) {
                    HStack {
                        Image(systemName: "music.note.list")
                        VStack(alignment: .leading) {
                            Text(player.current?.title ?? "").font(.headline).lineLimit(1)
                            Text(player.loading ? "正在准备播放…" : (player.finished ? "队列已播完" : "\(player.index + 1) / \(player.tracks.count) · \(clockText(player.elapsed))"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.buttonStyle(.plain).accessibilityHint("打开播放队列")
                Spacer()
                Button(action: player.toggle) { Image(systemName: player.wantsPlay ? "pause.fill" : "play.fill").frame(minWidth: 44, minHeight: 44) }
                    .accessibilityLabel(player.wantsPlay ? "暂停" : "播放或重试")
                Button { player.skip(1) } label: { Image(systemName: "forward.end.fill").frame(minWidth: 44, minHeight: 44) }
                    .disabled(!player.tracks.indices.contains(player.index + 1)).accessibilityLabel("下一首")
            }
        }.padding(.horizontal).padding(.vertical, 6).background(.regularMaterial)
    }
}

private struct QueueView: View {
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(player.tracks.indices, id: \.self) { index in
                Button { player.play(player.tracks, from: index) } label: {
                    HStack {
                        Image(systemName: index == player.index ? "speaker.wave.2.fill" : "music.note").frame(width: 24)
                        trackLabel(player.tracks[index])
                    }
                }
            }
            .navigationTitle("播放队列").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
    }
}

private struct SourcesView: View {
    @EnvironmentObject var sources: SourceLibrary
    @State private var choosing = false
    @State private var confirmRemove = false
    var body: some View {
        Form {
            Section("当前音源") {
                Text(sources.name ?? "未启用")
                if sources.busy { ProgressView("正在验证音源…") }
                if let notice = sources.notice { Text(notice).foregroundStyle(.red) }
            }
            Section {
                Button(sources.name == nil ? "从‘文件’导入 .js" : "替换音源 .js") { choosing = true }
                if sources.hasSavedScript { Button("移除音源", role: .destructive) { confirmRemove = true } }
            } footer: { Text("只导入信任的脚本。脚本能联网并收到待播放歌曲的信息。首版支持网易云（wy）musicUrl 和 HTTPS；新脚本初始化失败不会覆盖原设置。") }
            .disabled(sources.busy)
        }
        .navigationTitle("洛雪音源")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [UTType(filenameExtension: "js") ?? .javaScript]) { result in
            switch result {
            case .success(let url): Task { await sources.importFile(url) }
            case .failure(let error): if (error as NSError).code != NSUserCancelledError { sources.notice = "无法打开所选文件。" }
            }
        }
        .confirmationDialog("移除本机保存的脚本？", isPresented: $confirmRemove) { Button("移除", role: .destructive) { sources.remove() } }
    }
}

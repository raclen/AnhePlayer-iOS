import SwiftUI

struct OfflineDownloadsLinkLabel: View {
    @EnvironmentObject private var downloads: OfflineDownloads

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("已下载", systemImage: "arrow.down.circle")
            if let job = downloads.job {
                Text(job.cancelling ? "正在取消…" : "正在下载《\(job.track.title)》")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else if !downloads.waiting.isEmpty {
                Text("\(downloads.waiting.count) 首等待下载").font(.caption).foregroundStyle(.secondary)
            } else if !downloads.failures.isEmpty {
                Text("\(downloads.failures.count) 首下载失败，可查看原因并重试").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct OfflineDownloadsView: View {
    @EnvironmentObject private var downloads: OfflineDownloads
    @EnvironmentObject private var player: Player
    @State private var confirmRemove: OfflineDownloadFiles.Item?
    let createPlaylist: (Track) -> Void

    var body: some View {
        let items = downloads.items
        let tracks = items.filter(\.available).map(\.record.track)
        let bytes = items.reduce(Int64(0)) { $0 + $1.storedBytes }
        List {
            if let job = downloads.job { activeDownload(job) }
            if !downloads.waiting.isEmpty { waitingDownloads }
            if !downloads.failures.isEmpty { failedDownloads }
            Section {
                if downloads.loading { ProgressView("正在读取离线副本…") }
                if let problem = downloads.storeProblem { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
                if downloads.unreadable > 0 {
                    Text("有 \(downloads.unreadable) 条离线记录无法读取，原数据未更改。").font(.caption).foregroundStyle(.secondary)
                }
                if items.isEmpty && !downloads.loading { Text("还没有下载的歌曲。").foregroundStyle(.secondary) }
                if !tracks.isEmpty {
                    Button { player.play(tracks, from: 0) } label: { Label("播放全部可用副本", systemImage: "play.fill") }
                }
                ForEach(items) { item in
                    if item.available {
                        Button {
                            if let index = tracks.firstIndex(where: { $0.id == item.id }) { player.play(tracks, from: index) }
                        } label: { downloadRow(item) }
                        .contextMenu {
                            TrackActions(track: item.record.track, createPlaylist: createPlaylist)
                            removeButton(item)
                        }
                        .swipeActions(allowsFullSwipe: false) { removeButton(item) }
                    } else {
                        downloadRow(item).swipeActions(allowsFullSwipe: false) { removeButton(item) }
                    }
                }
            } header: {
                Text("\(tracks.count) 首可用 · 音频占用 \(sizeLabel(bytes))")
            } footer: {
                Text("长按在线歌曲可下载，也可在歌单中批量加入。请仅保存获准下载的音频；队列按顺序逐首下载，不支持后台续传。")
            }
        }
        .navigationTitle("已下载")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await downloads.reload(force: true) } } label: { Label("刷新离线下载", systemImage: "arrow.clockwise") }
                    .disabled(downloads.loading || downloads.job != nil || !downloads.waiting.isEmpty)
            }
        }
        .task { await downloads.reload() }
        .confirmationDialog("移除离线副本？", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
                            titleVisibility: .visible, presenting: confirmRemove) { item in
            if !item.available || !player.containsInQueue(item.record.track) {
                Button("移除副本", role: .destructive) {
                    if !item.available || !player.containsInQueue(item.record.track) { downloads.remove(item) }
                }
            }
            Button("关闭", role: .cancel) { confirmRemove = nil }
        } message: { item in
            if item.available && player.containsInQueue(item.record.track) { Text("请先从播放队列移除这首歌曲，避免中断播放。") }
            else { Text("只移除离线副本，原收藏、歌单和历史记录都会保留。") }
        }
    }

    private func activeDownload(_ job: OfflineDownloads.Job) -> some View {
        Section("下载进度") {
            Text(job.track.title).lineLimit(2)
            if job.cancelling { ProgressView("正在取消…") }
            else if let progress = job.progress {
                if let total = progress.total {
                    if progress.received < total {
                        ProgressView(value: Double(progress.received), total: Double(total)) {
                            Text("\(sizeLabel(progress.received)) / \(sizeLabel(total))")
                        }
                    } else { ProgressView("正在校验音频…") }
                } else { ProgressView("已接收 \(sizeLabel(progress.received))") }
            } else { ProgressView("正在从音源获取地址…") }
            Button("取消下载", role: .cancel) { downloads.cancel(job.id) }.disabled(job.cancelling)
        }
    }

    private var waitingDownloads: some View {
        Section {
            ForEach(downloads.waiting) { track in
                HStack(spacing: 16) {
                    trackLabel(track)
                    Button { downloads.removeWaiting(track.id) } label: {
                        Image(systemName: "xmark.circle").accessibilityLabel("移出下载队列")
                    }.buttonStyle(.borderless)
                }
            }
        } header: {
            Text("等待下载（\(downloads.waiting.count) 首）")
        } footer: {
            Text("按添加顺序逐首下载；离开 App 后不会启动下一首。")
        }
    }

    private var failedDownloads: some View {
        Section("下载失败（\(downloads.failures.count) 首）") {
            ForEach(downloads.failures) { failure in
                VStack(alignment: .leading, spacing: 6) {
                    trackLabel(failure.track)
                    Text(failure.message).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 20) {
                        Button { downloads.enqueue([failure.track]) } label: { Label("重试", systemImage: "arrow.clockwise") }
                            .disabled(!downloads.canEnqueue || downloads.remainingCapacity == 0)
                        Button("清除提示") { downloads.dismissFailure(failure.id) }
                    }.buttonStyle(.borderless)
                }
            }
        }
    }

    private func downloadRow(_ item: OfflineDownloadFiles.Item) -> some View {
        let record = item.record
        let platform = MusicPlatform(rawValue: record.track.source)?.title ?? "在线歌曲"
        return VStack(alignment: .leading, spacing: 4) {
            trackLabel(record.track)
            Text(item.available ? "\(platform) · \(record.format.rawValue.uppercased()) · \(sizeLabel(record.byteCount))" : "副本不可用，请移除后重新下载")
                .font(.caption2).foregroundStyle(.secondary)
        }.contentShape(Rectangle())
    }

    private func removeButton(_ item: OfflineDownloadFiles.Item) -> some View {
        Button(role: .destructive) { confirmRemove = item } label: { Label("移除离线副本", systemImage: "trash") }
            .disabled(downloads.loading)
    }

    private func sizeLabel(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

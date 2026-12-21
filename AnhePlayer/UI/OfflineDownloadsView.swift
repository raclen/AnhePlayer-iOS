import SwiftUI

struct OfflineDownloadsLinkLabel: View {
    @EnvironmentObject private var downloads: OfflineDownloads

    var body: some View {
        LibraryEntryLabel(title: "已下载", symbol: "arrow.down.circle", detail: detail)
    }

    private var detail: String? {
        if let job = downloads.job {
            if job.cancelling { return "正在取消…" }
            return job.savingPresentation ? "正在保存《\(job.track.title)》的资料" : "正在下载《\(job.track.title)》"
        }
        return downloads.failure == nil ? nil : "有一首下载失败，可查看原因并重试"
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
            if let failure = downloads.failure {
                Section("下载失败") {
                    trackLabel(failure.track)
                    Text(failure.message).font(.caption).foregroundStyle(.secondary)
                    Button { downloads.retry() } label: { Label("重新下载", systemImage: "arrow.clockwise") }
                        .disabled(!downloads.canStart)
                    Button("关闭提示", role: .cancel) { downloads.dismissFailure() }
                }
            }
            if let message = downloads.presentationMessage {
                Section("离线歌词与封面") {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let result = downloads.result {
                Section("音频下载完成") {
                    Text(result.track.title).font(.headline)
                    DownloadQualityResultView(result: result.quality)
                    Button("关闭提示") { downloads.dismissResult() }
                }
            }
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
                        HStack(spacing: 6) {
                            Button {
                                if let index = tracks.firstIndex(where: { $0.id == item.id }) { player.play(tracks, from: index) }
                            } label: { downloadRow(item) }
                                .buttonStyle(.borderless)
                            Menu {
                                TrackActions(track: item.record.track, createPlaylist: createPlaylist)
                                Button { downloads.fillPresentation(for: item.record.track) } label: {
                                    Label("补齐歌词和封面", systemImage: "arrow.down.doc")
                                }.disabled(!downloads.canStart)
                                removeButton(item)
                            } label: {
                                Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
                            }.accessibilityLabel("\(item.record.track.title)的更多操作")
                        }
                        .contextMenu {
                            TrackActions(track: item.record.track, createPlaylist: createPlaylist)
                            Button { downloads.fillPresentation(for: item.record.track) } label: {
                                Label("补齐歌词和封面", systemImage: "arrow.down.doc")
                            }.disabled(!downloads.canStart)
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
                Text("每次只下载一首。长按已下载的歌曲可补齐歌词和封面，不会重新下载音频。请仅保存获准下载的内容。")
            }
        }
        .navigationTitle("下载管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await downloads.reload(force: true) } } label: { Label("刷新离线下载", systemImage: "arrow.clockwise") }
                    .disabled(downloads.loading || downloads.job != nil)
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
            else { Text("会移除离线音频及附带的歌词和封面，原收藏、歌单和历史记录都会保留。") }
        }
    }

    private func activeDownload(_ job: OfflineDownloads.Job) -> some View {
        Section(job.savingPresentation ? "离线资料" : "下载进度") {
            Text(job.track.title).lineLimit(2)
            if job.cancelling { ProgressView("正在取消…") }
            else if job.savingPresentation { ProgressView("音频已保存，正在获取歌词和封面…") }
            else if let progress = job.progress {
                if let total = progress.total {
                    if progress.received < total {
                        ProgressView(value: Double(progress.received), total: Double(total)) {
                            Text("\(sizeLabel(progress.received)) / \(sizeLabel(total))")
                        }
                    } else { ProgressView("正在校验音频…") }
                } else { ProgressView("已接收 \(sizeLabel(progress.received))") }
            } else { ProgressView("正在从音源获取地址…") }
            Button(job.savingPresentation ? "停止获取资料" : "取消下载", role: .cancel) { downloads.cancel(job.id) }.disabled(job.cancelling)
        }
    }

    private func downloadRow(_ item: OfflineDownloadFiles.Item) -> some View {
        let record = item.record
        let platform = MusicPlatform(rawValue: record.track.source)?.title ?? "在线歌曲"
        return VStack(alignment: .leading, spacing: 4) {
            trackLabel(record.track)
            Text(item.available ? "\(platform) · \(record.format.rawValue.uppercased()) · \(sizeLabel(record.byteCount))" : "副本不可用，请移除后重新下载")
                .font(.caption2).foregroundStyle(.secondary)
            if let quality = record.qualityResult { DownloadQualityResultView(result: quality) }
        }.contentShape(Rectangle())
    }

    private func removeButton(_ item: OfflineDownloadFiles.Item) -> some View {
        Button(role: .destructive) { confirmRemove = item } label: { Label("移除离线副本", systemImage: "trash") }
            .disabled(downloads.loading || downloads.job?.track.id == item.id)
    }

    private func sizeLabel(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

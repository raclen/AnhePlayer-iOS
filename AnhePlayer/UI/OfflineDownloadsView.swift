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
                Section {
                    trackLabel(failure.track)
                    AnheItemInfo(tone: .error, text: failure.message, rounded: false)
                    HStack(spacing: 10) {
                        Button { downloads.retry() } label: {
                            Label("重新下载", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AnheButtonStyle(kind: .primary, compact: true))
                        .disabled(!downloads.canStart)
                        Button("关闭提示", role: .cancel) { downloads.dismissFailure() }
                            .buttonStyle(AnheButtonStyle(kind: .subtle, compact: true))
                    }
                } header: {
                    AnheItemOuterTitle("下载失败")
                }
            }
            if let message = downloads.presentationMessage {
                Section {
                    AnheItemInfo(tone: .info, text: message, rounded: false)
                } header: {
                    AnheItemOuterTitle("离线歌词与封面")
                }
            }
            if let result = downloads.result {
                Section {
                    Text(result.track.title).font(AnheTypography.main.weight(.semibold)).foregroundStyle(AnheTheme.text)
                    DownloadQualityResultView(result: result.quality)
                    Button("关闭提示") { downloads.dismissResult() }
                        .buttonStyle(AnheButtonStyle(kind: .subtle, compact: true))
                } header: {
                    AnheItemOuterTitle("音频下载完成")
                }
            }
            Section {
                if downloads.loading {
                    HStack(spacing: 10) {
                        ProgressView().tint(AnheTheme.accent)
                        Text("正在读取离线副本…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    }
                    .frame(minHeight: AppLayout.controlHeight)
                }
                if let problem = downloads.storeProblem {
                    AnheItemInfo(tone: .warning, text: problem)
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
                if downloads.unreadable > 0 {
                    AnheItemInfo(tone: .warning, text: "有 \(downloads.unreadable) 条离线记录无法读取，原数据未更改。")
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
                if items.isEmpty && !downloads.loading {
                    AnheStateCard(symbol: "arrow.down.circle", title: "还没有下载的歌曲",
                                  message: "在歌曲更多操作中选择「下载歌曲」，即可将离线副本保存在本机。")
                        .listRowBackground(AnheTheme.paper)
                        .listRowSeparator(.hidden)
                }
                if !tracks.isEmpty {
                    Button { player.play(tracks, from: 0) } label: {
                        Label("播放全部可用副本", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AnheButtonStyle(kind: .secondary))
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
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
                                Image(systemName: "ellipsis")
                                    .foregroundStyle(AnheTheme.subText)
                                    .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                                    .contentShape(Rectangle())
                            }.accessibilityLabel("\(item.record.track.title)的更多操作")
                        }
                        .frame(minHeight: AppLayout.rowHeight)
                        .contextMenu {
                            TrackActions(track: item.record.track, createPlaylist: createPlaylist)
                            Button { downloads.fillPresentation(for: item.record.track) } label: {
                                Label("补齐歌词和封面", systemImage: "arrow.down.doc")
                            }.disabled(!downloads.canStart)
                            removeButton(item)
                        }
                        .swipeActions(allowsFullSwipe: false) { removeButton(item) }
                    } else {
                        downloadRow(item)
                            .frame(minHeight: AppLayout.rowHeight)
                            .swipeActions(allowsFullSwipe: false) { removeButton(item) }
                    }
                }
            } header: {
                AnheItemOuterTitle("\(tracks.count) 首可用 · 音频占用 \(sizeLabel(bytes))")
            } footer: {
                AnheItemOuterTip("每次只下载一首。长按已下载的歌曲可补齐歌词和封面，不会重新下载音频。请仅保存获准下载的内容。")
            }
        }
        .anheLibraryListStyle()
        .navigationTitle("下载管理")
        .navigationBarTitleDisplayMode(.inline)
        .tint(AnheTheme.accent)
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
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(job.track.title).font(AnheTypography.main.weight(.semibold)).foregroundStyle(AnheTheme.text).lineLimit(2)
                if job.cancelling {
                    HStack(spacing: 8) { ProgressView().tint(AnheTheme.accent); Text("正在取消…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText) }
                } else if job.savingPresentation {
                    HStack(spacing: 8) { ProgressView().tint(AnheTheme.accent); Text("音频已保存，正在获取歌词和封面…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText) }
                } else if let progress = job.progress {
                    if let total = progress.total {
                        if progress.received < total {
                            ProgressView(value: Double(progress.received), total: Double(total)) {
                                Text("\(sizeLabel(progress.received)) / \(sizeLabel(total))")
                                    .font(AnheTypography.sub.monospacedDigit()).foregroundStyle(AnheTheme.subText)
                            }
                            .tint(AnheTheme.accent)
                        } else {
                            HStack(spacing: 8) { ProgressView().tint(AnheTheme.accent); Text("正在校验音频…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText) }
                        }
                    } else {
                        HStack(spacing: 8) { ProgressView().tint(AnheTheme.accent); Text("已接收 \(sizeLabel(progress.received))").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText) }
                    }
                } else {
                    HStack(spacing: 8) { ProgressView().tint(AnheTheme.accent); Text("正在从音源获取地址…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText) }
                }
                Button(job.savingPresentation ? "停止获取资料" : "取消下载", role: .cancel) { downloads.cancel(job.id) }
                    .buttonStyle(AnheButtonStyle(kind: .subtle, compact: true))
                    .disabled(job.cancelling)
            }
            .padding(14)
            .anheCardSurface(radius: AnheShape.small)
            .listRowBackground(AnheTheme.paper)
            .listRowSeparator(.hidden)
        } header: {
            AnheItemOuterTitle(job.savingPresentation ? "离线资料" : "下载进度")
        }
    }

    private func downloadRow(_ item: OfflineDownloadFiles.Item) -> some View {
        let record = item.record
        let platform = MusicPlatform(rawValue: record.track.source)?.title ?? "在线歌曲"
        return VStack(alignment: .leading, spacing: 4) {
            trackLabel(record.track)
            Text(item.available ? "\(platform) · \(record.format.rawValue.uppercased()) · \(sizeLabel(record.byteCount))" : "副本不可用，请移除后重新下载")
                .font(AnheTypography.badge)
                .foregroundStyle(item.available ? AnheTheme.subText : AnheTheme.warning)
            if let quality = record.qualityResult { DownloadQualityResultView(result: quality) }
        }.padding(.vertical, 4).contentShape(Rectangle())
    }

    private func removeButton(_ item: OfflineDownloadFiles.Item) -> some View {
        Button(role: .destructive) { confirmRemove = item } label: { Label("移除离线副本", systemImage: "trash") }
            .disabled(downloads.loading || downloads.job?.track.id == item.id)
    }

    private func sizeLabel(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

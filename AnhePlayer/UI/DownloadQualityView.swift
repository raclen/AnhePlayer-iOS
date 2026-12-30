import SwiftUI

private struct DownloadQualityHostKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension EnvironmentValues {
    var downloadQualityHost: UUID? {
        get { self[DownloadQualityHostKey.self] }
        set { self[DownloadQualityHostKey.self] = newValue }
    }
}

struct DownloadQualityView: View {
    @EnvironmentObject private var downloads: OfflineDownloads
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    let selection: DownloadQualitySelection

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        TrackThumbnail(track: selection.track, catalogArtwork: !player.offlineOnly)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(selection.track.title).font(AnheTypography.main.weight(.semibold))
                                .foregroundStyle(AnheTheme.text).lineLimit(2)
                            Text(selection.track.artist.isEmpty ? "未知歌手" : selection.track.artist)
                                .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                }
                .anheSettingsRowInsets()
                Section {
                    ForEach(selection.plan.options) { option in
                        Button {
                            guard let quality = PlaybackQuality(rawValue: option.quality),
                                  downloads.start(selection, quality: quality) else { return }
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(option.title).font(AnheTypography.main.weight(.medium))
                                        .foregroundStyle(AnheTheme.text)
                                    if let size = option.sizeLabel {
                                        Text("目录大小：\(size)").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: AppLayout.itemIcon, weight: .medium))
                                    .foregroundStyle(AnheTheme.accent)
                            }
                            .frame(minHeight: AppLayout.controlHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(AnheButtonStyle(kind: .plain))
                        .disabled(downloads.selection?.id != selection.id)
                        .accessibilityLabel("下载\(option.title)" + (option.sizeLabel.map { "，目录大小\($0)" } ?? ""))
                    }
                } header: {
                    AnheItemOuterTitle("选择下载音质")
                } footer: {
                    AnheItemOuterTip("只显示歌曲与当前音源共同声明的档位。目录大小仅供参考；音源可能返回不同编码，下载完成后以音源报告与文件实测信息为准。每次只下载一首，不影响播放音质。")
                }
                .anheSettingsRowInsets()
            }
            .anheSettingsListStyle()
            .navigationTitle("下载歌曲")
            .navigationBarTitleDisplayMode(.inline)
            .anheNavigationStyle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { downloads.cancelSelection(selection.id); dismiss() }
                }
            }
            .tint(AnheTheme.accent)
        }
        .anheSheetStyle(detents: [.medium, .large])
    }
}

// 在稳定的页面根节点挂一次，不要在每个 Menu/TrackActions 内各挂一个 Sheet。
private struct DownloadQualitySheetModifier: ViewModifier {
    @EnvironmentObject private var downloads: OfflineDownloads
    @State private var hostID = UUID()

    func body(content: Content) -> some View {
        content.environment(\.downloadQualityHost, hostID)
        // 清理绑定到具体 Sheet 的任务 ID，旧弹层的迟到关闭不能取消同一 host 的新任务。
        .sheet(item: Binding(get: { downloads.selection?.hostID == hostID ? downloads.selection : nil }, set: { _ in })) { selection in
            DownloadQualityView(selection: selection).environmentObject(downloads)
                .onDisappear { downloads.cancelSelection(selection.id) }
        }
        .onDisappear { downloads.cancelSelectionPresentation(hostID) }
        .overlay(alignment: .bottom) {
            if let result = downloads.result {
                ZStack(alignment: .bottom) {
                    Color.clear.allowsHitTesting(false)
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(AnheTheme.success)
                            .padding(.top, 2)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("音频已保存 · \(result.track.title)").font(AnheTypography.sub.weight(.semibold))
                                .foregroundStyle(AnheTheme.text).lineLimit(1)
                            Text(result.quality.audio.summary).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText).lineLimit(2)
                            if let warning = result.quality.warning {
                                Text(warning).font(AnheTypography.badge).foregroundStyle(AnheTheme.warning).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                        Button { downloads.dismissResult() } label: {
                            Image(systemName: "xmark").frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                        }.buttonStyle(AnheIconButtonStyle()).accessibilityLabel("关闭下载结果")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .anheFloatingSurface(radius: AnheShape.medium)
                    .frame(maxWidth: 420).padding(.horizontal, 16).padding(.bottom, 76)
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
            }
        }
    }
}

extension View {
    func downloadQualitySheet() -> some View { modifier(DownloadQualitySheetModifier()) }
}

struct DownloadQualityResultView: View {
    let result: DownloadQualityResult

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(result.audio.summary).font(AnheTypography.sub).foregroundStyle(AnheTheme.text)
            if let requested = result.requestedQuality.flatMap(PlaybackQuality.init(rawValue:)) {
                Text("请求档位：\(requested.title)").font(AnheTypography.badge).foregroundStyle(AnheTheme.subText)
            } else { Text("目录档位未知，未手选音质").font(AnheTypography.badge).foregroundStyle(AnheTheme.subText) }
            if let resolved = result.resolvedQuality.flatMap(PlaybackQuality.init(rawValue:)) {
                Text("音源报告：\(resolved.title)").font(AnheTypography.badge).foregroundStyle(AnheTheme.subText)
            } else { Text("音源未报告实际档位；请以文件实测信息为准。").font(AnheTypography.badge).foregroundStyle(AnheTheme.subText) }
            if let warning = result.warning {
                AnheItemInfo(tone: .warning, text: warning, rounded: false)
            }
        }
    }
}

import SwiftUI

struct PlaybackLogView: View {
    @EnvironmentObject private var player: Player

    var body: some View {
        let log = player.playbackLog
        List {
            Section {
                if let platform = log.currentPlatform {
                    HStack(spacing: 10) {
                        Image(systemName: player.isActuallyPlaying ? "waveform" : "pause.circle")
                            .font(.system(size: AppLayout.itemIcon, weight: .semibold))
                            .foregroundStyle(AnheTheme.accent)
                            .accessibilityHidden(true)
                        Text(player.isActuallyPlaying ? "当前播放：\(platform.title)" : "已确认播放平台：\(platform.title)")
                            .font(AnheTypography.main.weight(.semibold))
                            .foregroundStyle(AnheTheme.text)
                        Spacer(minLength: 0)
                        AnheBadge(text: player.isActuallyPlaying ? "播放中" : "已就绪",
                                  foreground: AnheTheme.accent, background: AnheTheme.accentSurface)
                    }
                    .frame(minHeight: AppLayout.controlHeight)
                } else {
                    AnheItemRow(title: "尚未确认起播", symbol: "clock")
                }
                LabeledContent("歌曲原平台", value: log.originalPlatform.title)
                if let track = player.current {
                    LabeledContent("曲目", value: track.title)
                }
            }
            .anheSettingsRowInsets()
            Section {
                if log.steps.isEmpty {
                    Text("本次尚未开始播放，平台尝试记录会在这里实时显示。")
                        .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                ForEach(Array(log.steps.enumerated()), id: \.offset) { _, step in
                    HStack(alignment: .top, spacing: 12) {
                        if [.searching, .resolving, .loading].contains(step.status) {
                            ProgressView().tint(AnheTheme.accent).padding(.top, 3).accessibilityLabel("正在尝试")
                        } else {
                            Image(systemName: symbol(step.status))
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(tint(step.status)).padding(.top, 2)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text((step.sourceName.map { "\($0) · " } ?? "") + step.platform.title)
                                .font(AnheTypography.main.weight(.semibold))
                                .foregroundStyle(AnheTheme.text)
                            Text(statusTitle(step.status))
                                .font(AnheTypography.sub).foregroundStyle(tint(step.status))
                            if !step.failures.isEmpty {
                                Text("曾失败：" + step.failures.map(failureTitle).joined(separator: "、"))
                                    .font(AnheTypography.badge).foregroundStyle(AnheTheme.danger)
                            }
                        }
                    }.padding(.vertical, 4)
                }
            } header: {
                AnheItemOuterTitle("本次平台尝试")
            }
            .anheSettingsRowInsets()
            Section {
                AnheItemInfo(tone: .info,
                             text: "仅记录当前曲目的播放过程，不展示播放地址或账号信息。获取地址成功不代表已经起播。",
                             rounded: false)
                if let save = log.defaultSave {
                    AnheItemInfo(
                        tone: save == .saved ? .success : .error,
                        text: save == .saved ? "成功起播后已保存为默认音源。" : "默认音源保存失败，已保留当前播放。",
                        rounded: false
                    )
                }
            }
            .anheSettingsRowInsets()
        }
        .anheSettingsListStyle()
        .navigationTitle("播放日志")
        .navigationBarTitleDisplayMode(.inline)
        .anheNavigationStyle()
    }

    private func statusTitle(_ status: PlaybackLogStatus) -> String {
        switch status {
        case .searching: return "正在搜索同曲"
        case .resolving: return "正在获取播放地址"
        case .loading: return "正在连接，等待起播"
        case .playing: return player.isActuallyPlaying ? "正在播放" : player.loading ? "正在缓冲" : "已暂停"
        case .paused: return "已暂停"
        case .failed: return "失败"
        case .noMatch: return "未找到同曲匹配"
        case .cancelled: return "本次尝试已中断"
        }
    }

    private func failureTitle(_ failure: PlaybackLogFailure) -> String {
        switch failure {
        case .initialize: return "音源初始化失败"
        case .search: return "搜索失败"
        case .resolve: return "获取播放地址失败"
        case .media: return "音频加载或播放失败"
        case .startupTimeout: return "起播超时"
        case .stallTimeout: return "播放停滞超时"
        }
    }

    private func tint(_ status: PlaybackLogStatus) -> Color {
        if status == .failed { return AnheTheme.danger }
        if status == .playing || status == .paused { return AnheTheme.accent }
        return AnheTheme.subText
    }

    private func symbol(_ status: PlaybackLogStatus) -> String {
        if status == .failed { return "exclamationmark.circle" }
        if status == .playing || status == .paused { return "checkmark.circle" }
        return "circle"
    }
}

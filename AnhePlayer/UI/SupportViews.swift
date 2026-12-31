import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum InstalledApp {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
}

struct DiagnosticsView: View {
    @ObservedObject private var diagnostics = AppDiagnostics.shared
    @State private var copied = false
    @State private var onlyIssues = false

    private var visibleEntries: [AppDiagnostics.Entry] {
        diagnostics.entries.reversed().filter { !onlyIssues || $0.level == .warning || $0.level == .error }
    }

    var body: some View {
        List {
            Section {
                LabeledContent("应用版本", value: "\(InstalledApp.version) (\(InstalledApp.build))")
                LabeledContent("系统版本", value: UIDevice.current.systemVersion)
            } header: {
                AnheItemOuterTitle("应用与系统")
            }
            .anheSettingsRowInsets()
            Section {
                Button {
                    let report = diagnostics.report(version: InstalledApp.version, build: InstalledApp.build,
                                                    system: ProcessInfo.processInfo.operatingSystemVersion)
                    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: report]],
                                                  options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
                    copied = true
                } label: {
                    LibraryEntryLabel(title: copied ? "已复制完整日志" : "复制完整日志",
                                      symbol: copied ? "checkmark" : "doc.on.doc",
                                      emphasized: copied)
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
                if !diagnostics.entries.isEmpty {
                    Button(role: .destructive) { diagnostics.clear(); copied = false } label: {
                        LibraryEntryLabel(title: "清空本次记录", symbol: "trash", destructive: true)
                    }
                    .buttonStyle(AnheButtonStyle(kind: .plain))
                }
            } header: {
                AnheItemOuterTitle("诊断操作")
            } footer: {
                AnheItemOuterTip("复制本次运行保留的全部日志，按时间从早到晚排列，不受下方筛选影响。仅在本机剪贴板保留 10 分钟，不自动上传。")
            }
            .anheSettingsRowInsets()
            Section {
                Toggle("仅看警告和错误", isOn: $onlyIssues)
                let rows = visibleEntries
                if rows.isEmpty {
                    Text(onlyIssues ? "暂无警告或错误" : "暂无记录").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                ForEach(rows) { entry in
                    Text(entry.line).font(.system(.caption, design: .monospaced))
                        .foregroundStyle(entry.level == .error ? AnheTheme.danger : entry.level == .warning ? AnheTheme.warning : AnheTheme.text)
                        .textSelection(.enabled)
                }
            } header: {
                AnheItemOuterTitle("本次运行 · 最近 \(diagnostics.entries.count) 条")
            } footer: {
                AnheItemOuterTip("最新记录在上，最多保留 \(diagnostics.capacity) 条。D 调试、I 信息、W 警告、E 错误。不含搜索词、歌曲标识、路径、网络地址或凭据，不是系统崩溃报告。")
            }
            .anheSettingsRowInsets()
        }
        .anheSettingsListStyle()
        .font(AnheTypography.main)
        .foregroundStyle(AnheTheme.text)
        .navigationTitle("日志与错误排查")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AboutView: View {
    @State private var checkID: UUID?
    @State private var status: String?

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "music.note")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(AnheTheme.accent)
                        .frame(width: 52, height: 52)
                        .background(AnheTheme.accentSurface, in: RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AnhePlayer")
                            .font(AnheTypography.title)
                            .foregroundStyle(AnheTheme.text)
                        HStack(spacing: 6) {
                            AnheBadge(text: "v\(InstalledApp.version)")
                            AnheBadge(text: "Build \(InstalledApp.build)", foreground: AnheTheme.subText, background: AnheTheme.subtleSurface)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
            } footer: {
                AnheItemOuterTip("版本与构建号来自当前安装包。")
            }
            .anheSettingsRowInsets()
            Section {
                Button { status = nil; checkID = UUID() } label: {
                    LibraryEntryLabel(title: "检查更新", symbol: "arrow.clockwise")
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
                .disabled(checkID != nil)
                if checkID != nil {
                    HStack(spacing: 10) {
                        ProgressView().tint(AnheTheme.accent)
                        Text("正在检查…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    }
                    .frame(minHeight: AppLayout.controlHeight)
                }
                if let status {
                    AnheItemInfo(tone: status.contains("发现新版") ? .success : .info, text: status, rounded: false)
                }
                Link(destination: AppRelease.website) {
                    LibraryEntryLabel(title: "发布记录", symbol: "arrow.up.right.square")
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
            } header: {
                AnheItemOuterTitle("更新")
            } footer: {
                AnheItemOuterTip("只在你手动检查时读取正式发布。IPA 需自行签名侧载，不会自动检查、安装或签名。")
            }
            .anheSettingsRowInsets()
            Section {
                Link(destination: URL(string: "https://github.com/raclen/AnhePlayer-iOS")!) {
                    LibraryEntryLabel(title: "源代码与许可证", symbol: "chevron.left.forwardslash.chevron.right")
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
            } header: {
                AnheItemOuterTitle("项目")
            } footer: {
                AnheItemOuterTip("将打开独立 iOS 项目的 GitHub 页面。")
            }
            .anheSettingsRowInsets()
        }
        .anheSettingsListStyle()
        .font(AnheTypography.main)
        .foregroundStyle(AnheTheme.text)
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: checkID) {
            guard let id = checkID else { return }
            defer { if checkID == id { checkID = nil } }
            do {
                let latest = try await AppRelease.latest()
                guard !Task.isCancelled, checkID == id else { return }
                status = AppRelease.isNewer(latest, than: InstalledApp.version)
                    ? "发现新版 \(latest) · IPA 需自行签名侧载。" : "最新正式发布：\(latest)"
            } catch {
                guard !Task.isCancelled, checkID == id else { return }
                status = "暂时无法检查更新，请稍后重试。"
            }
        }
    }
}

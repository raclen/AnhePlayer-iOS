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

    var body: some View {
        List {
            Section("应用与系统") {
                LabeledContent("应用版本", value: "\(InstalledApp.version) (\(InstalledApp.build))")
                LabeledContent("系统版本", value: UIDevice.current.systemVersion)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section {
                Button {
                    let report = diagnostics.report(version: InstalledApp.version, build: InstalledApp.build,
                                                    system: ProcessInfo.processInfo.operatingSystemVersion)
                    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: report]],
                                                  options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
                    copied = true
                } label: {
                    LibraryEntryLabel(title: copied ? "已复制诊断信息" : "复制诊断信息",
                                      symbol: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
                if !diagnostics.entries.isEmpty {
                    Button(role: .destructive) { diagnostics.clear(); copied = false } label: {
                        LibraryEntryLabel(title: "清空本次记录", symbol: "trash")
                    }
                    .buttonStyle(AnheButtonStyle(kind: .plain))
                }
            } header: {
                Text("诊断操作")
            } footer: {
                Text("仅在你点击时复制，不会自动上传。剪贴板仅限本机使用，10 分钟后过期。清空只影响本次进程记录。")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section {
                if diagnostics.entries.isEmpty {
                    Text("暂无记录").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                ForEach(diagnostics.entries.reversed()) { entry in
                    Text(entry.line).font(AnheTypography.sub.monospacedDigit()).textSelection(.enabled)
                }
            } header: {
                Text("本次运行记录")
            } footer: {
                Text("仅记录脱敏操作轨迹，不包含搜索词、歌曲标识、路径、网络地址或凭据；这些记录不是系统崩溃报告。")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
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
                LabeledContent("版本", value: InstalledApp.version)
                LabeledContent("构建", value: InstalledApp.build)
            } header: {
                Text("AnhePlayer")
            } footer: {
                Text("版本与构建号来自当前安装包。")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section {
                Button { status = nil; checkID = UUID() } label: {
                    LibraryEntryLabel(title: "检查更新", symbol: "arrow.clockwise")
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
                .disabled(checkID != nil)
                if checkID != nil { ProgressView("正在检查…") }
                if let status { Text(status).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText) }
                Link(destination: AppRelease.website) {
                    LibraryEntryLabel(title: "发布记录", symbol: "arrow.up.right.square")
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
            } header: {
                Text("更新")
            } footer: {
                Text("只在你手动检查时读取正式发布。IPA 需自行签名侧载，不会自动检查、安装或签名。")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            Section {
                Link(destination: URL(string: "https://github.com/raclen/AnhePlayer-iOS")!) {
                    LibraryEntryLabel(title: "源代码与许可证", symbol: "chevron.left.forwardslash.chevron.right")
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
            } header: {
                Text("项目")
            } footer: {
                Text("将打开独立 iOS 项目的 GitHub 页面。")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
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

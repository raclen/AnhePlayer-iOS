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
            Section {
                LabeledContent("应用版本", value: "\(InstalledApp.version) (\(InstalledApp.build))")
                LabeledContent("系统版本", value: UIDevice.current.systemVersion)
                Button {
                    let report = diagnostics.report(version: InstalledApp.version, build: InstalledApp.build,
                                                    system: ProcessInfo.processInfo.operatingSystemVersion)
                    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: report]],
                                                  options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
                    copied = true
                } label: { Label(copied ? "已复制诊断信息" : "复制诊断信息", systemImage: copied ? "checkmark" : "doc.on.doc") }
                if !diagnostics.entries.isEmpty {
                    Button(role: .destructive) { diagnostics.clear(); copied = false } label: {
                        Label("清空本次记录", systemImage: "trash")
                    }
                }
            }
            Section("本次运行记录") {
                if diagnostics.entries.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
                ForEach(diagnostics.entries.reversed()) { entry in
                    Text(entry.line).font(.footnote.monospacedDigit()).textSelection(.enabled)
                }
            }
        }
        .anheLibraryListStyle()
        .navigationTitle("日志与错误排查")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AboutView: View {
    @State private var checkID: UUID?
    @State private var status: String?

    var body: some View {
        List {
            Section("AnhePlayer") {
                LabeledContent("版本", value: InstalledApp.version)
                LabeledContent("构建", value: InstalledApp.build)
            }
            Section("更新") {
                Button { status = nil; checkID = UUID() } label: {
                    Label("检查更新", systemImage: "arrow.clockwise")
                }.disabled(checkID != nil)
                if checkID != nil { ProgressView("正在检查…") }
                if let status { Text(status).foregroundStyle(.secondary) }
                Link(destination: AppRelease.website) { Label("发布记录", systemImage: "arrow.up.right.square") }
            }
            Section("项目") {
                Link(destination: URL(string: "https://github.com/raclen/AnhePlayer-iOS")!) {
                    Label("源代码与许可证", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }
        }
        .anheLibraryListStyle()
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

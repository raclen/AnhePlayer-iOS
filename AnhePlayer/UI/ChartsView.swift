import SwiftUI
import UIKit

struct ChartsView: View {
    private struct Request: Equatable {
        let platform: MusicPlatform
        let revision: Int
    }
    private enum Result {
        case success([PublicCharts.Item])
        case failure(String)
    }

    @State private var platform: MusicPlatform = .kugou
    @State private var revision = 0
    @State private var loadedFor: Request?
    @State private var result: Result?
    @State private var displayedPlatform: MusicPlatform?
    @State private var loading: Request?
    @State private var problem: String?
    @State private var selection: PublicCharts.Item?
    private var request: Request { .init(platform: platform, revision: revision) }

    var body: some View {
        let current = request
        List {
            PublicPlatformBar(platforms: PublicCharts.platforms, selection: $platform)
                .listRowSeparator(.hidden).listRowBackground(AnheTheme.paper)
            Section {
                if displayedPlatform == platform {
                    switch result {
                    case .success(let items):
                        if items.isEmpty {
                            AnheStateCard(symbol: "chart.bar", title: "暂无排行榜",
                                          message: "当前平台暂未返回榜单，可以稍后刷新。",
                                          actionTitle: "刷新", action: refresh)
                                .listRowBackground(AnheTheme.paper)
                                .listRowSeparator(.hidden)
                        }
                        ForEach(items) { item in
                            Button { selection = item } label: { ChartRow(item: item) }
                                .buttonStyle(AnheButtonStyle(kind: .plain))
                        }
                    case .failure(let message):
                        AnheStateCard(symbol: "wifi.exclamationmark", title: "排行榜加载失败",
                                      message: message, actionTitle: "重试", action: refresh)
                            .listRowBackground(AnheTheme.paper)
                            .listRowSeparator(.hidden)
                    case nil: EmptyView()
                    }
                }
                if loadedFor != current || loading == current {
                    HStack(spacing: 10) {
                        ProgressView().tint(AnheTheme.accent)
                        Text("正在读取排行榜…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    }
                    .frame(minHeight: AppLayout.controlHeight)
                }
                if let problem, displayedPlatform == platform {
                    VStack(alignment: .leading, spacing: 8) {
                        AnheItemInfo(tone: .warning, text: problem)
                        Button("重试", action: refresh)
                            .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                    }
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
                }
            } header: {
                AnheItemOuterTitle("\(platform.title)榜单")
            }
        }
        .anheLibraryListStyle()
        .navigationTitle("排行榜")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: refresh) { Label("刷新排行榜", systemImage: "arrow.clockwise") }
                    .disabled(loading == current)
            }
        }
        .task(id: current) { await load(current) }
        .refreshable { await load(request, force: true) }
        .sheet(item: $selection) { item in PlaylistImportView(chart: item).anheSheetStyle() }
    }

    private func refresh() { revision &+= 1 }

    @MainActor private func load(_ current: Request, force: Bool = false) async {
        guard loading != current, force || loadedFor != current else { return }
        loading = current
        defer { if loading == current { loading = nil } }
        do {
            let items = try await PublicCharts.list(current.platform)
            guard !Task.isCancelled, current == request else { return }
            result = .success(items); displayedPlatform = current.platform; problem = nil
        } catch {
            guard !Task.isCancelled, current == request else { return }
            let message = (error as? PlayerIssue)?.message ?? "排行榜加载失败，请检查网络后重试。"
            if displayedPlatform == current.platform, case .success = result { problem = message }
            else { result = .failure(message); displayedPlatform = current.platform; problem = nil }
        }
        loadedFor = current
    }
}

private struct ChartRow: View {
    let item: PublicCharts.Item
    @State private var image: UIImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AnheShape.thumb, style: .continuous)
        HStack(spacing: 12) {
            Group {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
                else {
                    shape.fill(AnheTheme.subtleSurface)
                        .overlay { Image(systemName: "chart.bar").foregroundStyle(AnheTheme.accent) }
                }
            }
            .frame(width: AppLayout.thumbnail, height: AppLayout.thumbnail)
            .clipShape(shape)
            .overlay { shape.strokeBorder(AnheTheme.stroke, lineWidth: 1 / max(displayScale, 1)) }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(AnheTypography.main).foregroundStyle(AnheTheme.text).lineLimit(2)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                .foregroundStyle(AnheTheme.subText.opacity(0.6)).accessibilityHidden(true)
        }
        .frame(minHeight: AppLayout.rowHeight)
        .contentShape(Rectangle())
        .task(id: item.artwork) {
            image = nil
            guard let data = try? await PublicCharts.artwork(for: item), !Task.isCancelled else { return }
            image = UIImage(data: data)
        }
    }
}

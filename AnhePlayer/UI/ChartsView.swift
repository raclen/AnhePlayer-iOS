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
            Section("\(platform.title)榜单") {
                if displayedPlatform == platform {
                    switch result {
                    case .success(let items):
                        if items.isEmpty { Text("暂无排行榜，可以稍后刷新。").foregroundStyle(.secondary) }
                        ForEach(items) { item in Button { selection = item } label: { ChartRow(item: item) } }
                    case .failure(let message):
                        Text(message).foregroundStyle(.secondary)
                        Button("重试", action: refresh)
                    case nil: EmptyView()
                    }
                }
                if loadedFor != current || loading == current { ProgressView("正在读取排行榜…") }
                if let problem, displayedPlatform == platform {
                    Text(problem).foregroundStyle(.secondary)
                    Button("重试", action: refresh)
                }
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

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
                else {
                    RoundedRectangle(cornerRadius: AnheShape.small).fill(AnheTheme.panel)
                        .overlay { Image(systemName: "chart.bar").foregroundStyle(.secondary) }
                }
            }
            .frame(width: AppLayout.thumbnail, height: AppLayout.thumbnail)
            .clipShape(RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).foregroundStyle(.primary).lineLimit(2)
                if !item.subtitle.isEmpty { Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .task(id: item.artwork) {
            image = nil
            guard let data = try? await PublicCharts.artwork(for: item), !Task.isCancelled else { return }
            image = UIImage(data: data)
        }
    }
}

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
    @State private var selection: PublicCharts.Item?
    private var request: Request { .init(platform: platform, revision: revision) }

    var body: some View {
        let current = request
        List {
            Picker("榜单平台", selection: $platform) {
                ForEach(PublicCharts.platforms, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Section("\(platform.title)榜单") {
                if loadedFor != current {
                    ProgressView("正在读取排行榜…")
                } else {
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
            }
        }
        .navigationTitle("排行榜")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: refresh) { Label("刷新排行榜", systemImage: "arrow.clockwise") }
                    .disabled(loadedFor != current)
            }
        }
        .task(id: current) { await load(current) }
        .sheet(item: $selection) { item in PlaylistImportView(chart: item) }
    }

    private func refresh() { revision &+= 1 }

    @MainActor private func load(_ current: Request) async {
        let next: Result
        do { next = .success(try await PublicCharts.list(current.platform)) }
        catch { next = .failure((error as? PlayerIssue)?.message ?? "排行榜加载失败，请检查网络后重试。") }
        guard !Task.isCancelled, current == request else { return }
        result = next; loadedFor = current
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
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                        .overlay { Image(systemName: "chart.bar").foregroundStyle(.secondary) }
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 8))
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

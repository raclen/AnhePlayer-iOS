import SwiftUI

struct QueueView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var focusedEntryID: UUID?
    @State private var query = ""
    @State private var isSelecting = false
    @State private var selection = PlaybackQueueSelection()
    @State private var editMode: EditMode = .inactive
    @State private var pendingRemoval: Set<UUID>?
    @State private var status: String?
    @State private var locateRequest = 0
    @State private var loggedDrag = false

    private var browsing: PlaybackQueueBrowsing { .init(query: query) }
    private var canReorder: Bool { !player.isRadio && !isSelecting && !browsing.isFiltering && player.queue.count > 1 }

    var body: some View {
        let entries = player.visibleQueue
        let visible = browsing.visibleEntries(in: entries)
        ScrollViewReader { proxy in
            List {
                if let status { Text(status).font(.subheadline).foregroundStyle(.secondary) }
                if entries.isEmpty { Text("播放队列为空").foregroundStyle(.secondary) }
                if player.offlineOnly {
                    Label("此队列只使用离线音频，不会转为在线取流。", systemImage: "wifi.slash")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if isSelecting { selectionControls(entries: entries, visible: visible) }
                if !entries.isEmpty {
                    Section("\(browsing.isFiltering ? "搜索结果" : "队列") · \(visible.count) 项") {
                        if visible.isEmpty {
                            Label("没有匹配的队列条目", systemImage: "magnifyingglass").foregroundStyle(.secondary)
                        }
                        ForEach(visible) { entry in
                            queueRow(entry)
                                .id(entry.id)
                                .moveDisabled(!canReorder)
                        }
                        .onMove { offsets, destination in
                            guard canReorder else { return }
                            player.moveQueueEntries(from: offsets, to: destination, expectedIDs: entries.map(\.id))
                        }
                    }
                }
                if player.mode == .shuffle, !entries.isEmpty, !player.isRadio {
                    Text("当前显示随机播放顺序，编辑不会改变原来的顺序。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if browsing.isFiltering, !player.isRadio {
                    Text("搜索只筛选展示；清除搜索后可调整队列顺序。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(AnheTheme.playerBase)
            .environment(\.editMode, $editMode)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索当前队列")
            .navigationTitle(player.isRadio ? "电台队列" : "播放队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { queueToolbar }
            .onAppear {
                AppDiagnostics.shared.record(.player, .queueRows, count: player.queue.count, index: player.index)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 16).onChanged { value in
                guard !loggedDrag, abs(value.translation.height) > abs(value.translation.width) else { return }
                loggedDrag = true
                AppDiagnostics.shared.record(.player, .queueDrag, count: player.queue.count, index: player.index)
            }.onEnded { _ in loggedDrag = false })
            .task(id: locateRequest) { await locateCurrent(using: proxy) }
            .onChange(of: entries) { updated in
                selection.retain(updated)
                if updated.isEmpty { endSelection() }
            }
            .onChange(of: canReorder) { if !$0 { editMode = .inactive } }
            .onChange(of: player.isRadio) { _ in
                query = ""
                status = nil
                editMode = .inactive
                endSelection()
            }
            .confirmationDialog("从播放队列移除所选项？", isPresented: Binding(
                get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
            ), titleVisibility: .visible, presenting: pendingRemoval) { ids in
                Button("移除所选项", role: .destructive) { removeSelection(ids) }
                Button("取消", role: .cancel) { }
            } message: { ids in
                if let currentID = player.currentEntry?.id, ids.contains(currentID) {
                    Text("包含当前播放项；移除后会按播放顺序切换到剩余项，或停止播放。不会删除音频、收藏或歌单。")
                } else {
                    Text("只从队列移除所选条目，不会删除音频、收藏或歌单，也不会重播当前项。")
                }
            }
        }
    }

    @ToolbarContentBuilder private var queueToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                query = ""
                editMode = .inactive
                locateRequest += 1
            } label: { Label("定位当前播放项", systemImage: "scope") }
                .disabled(player.currentEntry == nil)
            if !player.isRadio {
                if isSelecting {
                    Button("完成", action: endSelection)
                } else {
                    PlaybackModeMenu()
                    if editMode.isEditing {
                        Button("完成") { editMode = .inactive }
                    } else {
                        Menu {
                            Button {
                                selection = PlaybackQueueSelection()
                                status = nil
                                editMode = .inactive
                                isSelecting = true
                            } label: { Label("多选", systemImage: "checkmark.circle") }
                                .disabled(player.queue.isEmpty)
                            Button { editMode = .active } label: { Label("调整顺序", systemImage: "line.3.horizontal") }
                                .disabled(!canReorder)
                        } label: { Label("队列选项", systemImage: "ellipsis.circle") }
                    }
                }
            }
        }
    }

    private func queueRow(_ entry: PlaybackQueueEntry) -> some View {
        let isCurrent = player.currentEntry?.id == entry.id
        let isSelected = selection.ids.contains(entry.id)
        return Button {
            if isSelecting { selection.toggle(entry.id) }
            else { player.selectQueueEntry(entry.id) }
        } label: {
            HStack(spacing: 10) {
                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? AnheTheme.accent : Color.secondary)
                        .accessibilityHidden(true)
                }
                Image(systemName: isCurrent ? (player.wantsPlay ? "speaker.wave.2.fill" : "pause.fill") : "music.note")
                    .foregroundStyle(isCurrent ? AnheTheme.accent : Color.secondary)
                    .frame(width: 24)
                    .accessibilityLabel(isCurrent ? "当前播放项" : "队列条目")
                // 在线队列只读取原目录封面；纯离线队列仍只使用本地资料。
                trackLabel(entry.track, catalogArtwork: !player.offlineOnly)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(AnheTheme.panel)
        .accessibilityAddTraits((isSelecting ? isSelected : isCurrent) ? .isSelected : [])
        .accessibilityHint(isSelecting ? "双击切换此条目的选择状态" : (isCurrent ? "双击播放或暂停" : "双击播放此条目"))
        .accessibilityFocused($focusedEntryID, equals: entry.id)
        .swipeActions(allowsFullSwipe: false) {
            if !player.isRadio && !isSelecting {
                Button(role: .destructive) { player.removeFromQueue(entry.id) } label: { Label("移除", systemImage: "trash") }
            }
        }
    }

    private func selectionControls(entries: [PlaybackQueueEntry], visible: [PlaybackQueueEntry]) -> some View {
        let visibleIDs = Set(visible.map(\.id))
        let chosen = selection.ids.intersection(entries.map(\.id))
        let allVisible = !visibleIDs.isEmpty && visibleIDs.isSubset(of: chosen)
        let hiddenCount = chosen.subtracting(visibleIDs).count
        return Section("已选 \(chosen.count) 项") {
            Button { selection.toggleVisible(visibleIDs) } label: {
                Label(allVisible ? "取消全选当前列表" : "全选当前列表", systemImage: allVisible ? "square" : "checkmark.square")
            }
            .disabled(visibleIDs.isEmpty)
            if hiddenCount > 0 {
                Text("其中 \(hiddenCount) 项不在当前显示列表中，移除操作仍会包含这些条目。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button(role: .destructive) { pendingRemoval = chosen } label: { Label("移除所选项", systemImage: "trash") }
                .disabled(chosen.isEmpty)
        }
    }

    private func endSelection() {
        isSelecting = false
        selection = PlaybackQueueSelection()
        pendingRemoval = nil
    }

    private func removeSelection(_ ids: Set<UUID>) {
        let count = player.removeFromQueue(ids)
        if count > 0 {
            endSelection()
            status = "已从播放队列移除 \(count) 项。"
        } else {
            status = "队列已变化，没有移除任何条目。"
        }
    }

    @MainActor private func locateCurrent(using proxy: ScrollViewProxy) async {
        guard locateRequest > 0 else { return }
        // 清除筛选后等待列表提交新行，再定位；此操作不切歌，也不清除多选。
        await Task.yield()
        guard !Task.isCancelled, let id = player.currentEntry?.id else { return }
        if reduceMotion { proxy.scrollTo(id, anchor: .center) }
        else { withAnimation { proxy.scrollTo(id, anchor: .center) } }
        await Task.yield()
        guard !Task.isCancelled, player.currentEntry?.id == id else { return }
        focusedEntryID = id
    }
}

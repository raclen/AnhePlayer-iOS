import SwiftUI

struct QueueView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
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
    @State private var selectionBarHeight: CGFloat = 76

    private var browsing: PlaybackQueueBrowsing { .init(query: query) }
    private var canReorder: Bool { !player.isRadio && !isSelecting && !browsing.isFiltering && player.queue.count > 1 }

    var body: some View {
        let entries = player.visibleQueue
        let visible = browsing.visibleEntries(in: entries)
        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                List {
                    Section { queueSummary(entries: entries, visible: visible) }
                        .listRowBackground(AnheTheme.panel)
                    if let status {
                        Section {
                            AnheItemInfo(tone: .info, text: status)
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                        }
                    }
                    if entries.isEmpty { queueEmptyState(filtered: false) }
                    if player.offlineOnly {
                        Section {
                            AnheItemInfo(tone: .warning, text: "此队列只使用离线音频，不会转为在线取流。", symbol: "wifi.slash")
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                        }
                    }
                    if isSelecting { selectionHeader(entries: entries, visible: visible) }
                    if !entries.isEmpty {
                        Section {
                            if visible.isEmpty {
                                queueEmptyState(filtered: true)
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
                        } header: {
                            AnheItemOuterTitle("\(browsing.isFiltering ? "搜索结果" : "队列") · \(visible.count) 项")
                        } footer: {
                            if !player.isRadio, player.mode == .shuffle || browsing.isFiltering {
                                VStack(alignment: .leading, spacing: 4) {
                                    if player.mode == .shuffle {
                                        AnheItemOuterTip("当前显示随机播放顺序，编辑不会改变原来的顺序。")
                                    }
                                    if browsing.isFiltering {
                                        AnheItemOuterTip("搜索只筛选展示；清除搜索后可调整队列顺序。")
                                    }
                                }
                            }
                        }
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if isSelecting {
                        Color.clear
                            .frame(height: selectionBarHeight)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(AnheTheme.paper)
                .foregroundStyle(AnheTheme.text)
                .tint(AnheTheme.accent)
                .environment(\.defaultMinListRowHeight, AppLayout.rowHeight)
                .environment(\.editMode, $editMode)
                .scrollDismissesKeyboard(.interactively)

                if isSelecting {
                    // 多选浮条固定在底部安全区（仅忽略键盘安全区），避免队列搜索弹出/收起第三方键盘时悬空。
                    ZStack(alignment: .bottom) {
                        Color.clear.allowsHitTesting(false)
                        selectionFloatingBar(entries: entries, visible: visible)
                            .background {
                                GeometryReader { barProxy in
                                    Color.clear
                                        .onAppear { selectionBarHeight = max(barProxy.size.height, 1) }
                                        .onChange(of: barProxy.size.height) { selectionBarHeight = max($0, 1) }
                                }
                                .ignoresSafeArea(.keyboard)
                            }
                    }
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索当前队列")
            .navigationTitle(player.isRadio ? "电台队列" : "播放队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { queueToolbar }
            .toolbarBackground(AnheTheme.paper, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .accessibilityAction(.escape) { dismiss() }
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
        ToolbarItem(placement: .principal) {
            Text(player.isRadio ? "电台队列" : "播放队列")
                .font(AnheTypography.section).foregroundStyle(AnheTheme.text)
                .lineLimit(1).accessibilityAddTraits(.isHeader)
        }
        ToolbarItem(placement: .confirmationAction) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
            }
            .buttonStyle(AnheIconButtonStyle()).accessibilityLabel("关闭队列")
        }
    }

    private func queueSummary(entries: [PlaybackQueueEntry], visible: [PlaybackQueueEntry]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                queueSummaryCopy(entries: entries, visible: visible).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                queueActions
            }
            VStack(alignment: .leading, spacing: 12) {
                queueSummaryCopy(entries: entries, visible: visible)
                queueActions
            }
        }
        .padding(.vertical, 4)
    }

    private func queueSummaryCopy(entries: [PlaybackQueueEntry], visible: [PlaybackQueueEntry]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("共 \(entries.count) 项").font(AnheTypography.main.weight(.semibold))
                .foregroundStyle(AnheTheme.text)
            Text(browsing.isFiltering ? "筛选显示 \(visible.count) 项" : (player.isRadio ? "按切台顺序显示" : "按播放顺序显示"))
                .font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var queueActions: some View {
        HStack(spacing: 8) {
            Button {
                query = ""
                editMode = .inactive
                locateRequest += 1
            } label: {
                Image(systemName: "scope")
                    .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
            }
                .buttonStyle(AnheIconButtonStyle()).accessibilityLabel("定位当前播放项")
                .disabled(player.currentEntry == nil)
            if !player.isRadio {
                if isSelecting {
                    Button("完成", action: endSelection)
                        .buttonStyle(AnheButtonStyle(kind: .secondary))
                } else {
                    PlaybackModeMenu(iconOnly: true)
                    if editMode.isEditing {
                        Button("完成") { editMode = .inactive }
                            .buttonStyle(AnheButtonStyle(kind: .secondary))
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
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: AppLayout.controlHeight, height: AppLayout.controlHeight)
                        }
                        .buttonStyle(AnheIconButtonStyle()).accessibilityLabel("队列选项")
                    }
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func queueEmptyState(filtered: Bool) -> some View {
        AnheStateCard(
            symbol: filtered ? "magnifyingglass" : (player.isRadio ? "radio" : "music.note.list"),
            title: filtered ? "没有匹配的队列条目" : (player.isRadio ? "电台队列为空" : "播放队列为空"),
            message: filtered ? "试试歌曲或歌手名称，筛选不会改变播放顺序。" : "开始播放后，可在这里查看当前队列。",
            actionTitle: filtered ? "清除搜索" : nil,
            action: filtered ? { query = "" } : nil
        )
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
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
                        .foregroundStyle(isSelected ? AnheTheme.accent : AnheTheme.subText)
                        .accessibilityHidden(true)
                }
                Image(systemName: isCurrent ? (player.wantsPlay ? "speaker.wave.2.fill" : "pause.fill") : "music.note")
                    .foregroundStyle(isCurrent ? AnheTheme.accent : AnheTheme.subText)
                    .frame(width: 24)
                    .accessibilityLabel(isCurrent ? "当前播放项" : "队列条目")
                // 在线队列只读取原目录封面；纯离线队列仍只使用本地资料。
                trackLabel(entry.track, catalogArtwork: !player.offlineOnly)
            }
            .frame(minHeight: AppLayout.thumbnail).contentShape(Rectangle())
        }
        .buttonStyle(PlaybackContentButtonStyle(pressedScale: 1))
        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        .listRowBackground(isCurrent ? AnheTheme.accentSurface : AnheTheme.panel)
        .accessibilityAddTraits((isSelecting ? isSelected : isCurrent) ? .isSelected : [])
        .accessibilityHint(isSelecting ? "双击切换此条目的选择状态" : (isCurrent ? "双击播放或暂停" : "双击播放此条目"))
        .accessibilityFocused($focusedEntryID, equals: entry.id)
        .swipeActions(allowsFullSwipe: false) {
            if !player.isRadio && !isSelecting {
                Button(role: .destructive) { player.removeFromQueue(entry.id) } label: { Label("移除", systemImage: "trash") }
            }
        }
    }

    @ViewBuilder
    private func selectionHeader(entries: [PlaybackQueueEntry], visible: [PlaybackQueueEntry]) -> some View {
        let visibleIDs = Set(visible.map(\.id))
        let chosen = selection.ids.intersection(entries.map(\.id))
        let hiddenCount = chosen.subtracting(visibleIDs).count
        if hiddenCount > 0 {
            Section {
                AnheItemInfo(tone: .info, text: "其中 \(hiddenCount) 项不在当前显示列表中，移除操作仍会包含这些条目。")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
    }

    private func selectionFloatingBar(entries: [PlaybackQueueEntry], visible: [PlaybackQueueEntry]) -> some View {
        let visibleIDs = Set(visible.map(\.id))
        let chosen = selection.ids.intersection(entries.map(\.id))
        let allVisible = !visibleIDs.isEmpty && visibleIDs.isSubset(of: chosen)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Button { selection.toggleVisible(visibleIDs) } label: {
                    Label(allVisible ? "取消全选" : "全选", systemImage: allVisible ? "square" : "checkmark.square")
                }
                .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                .disabled(visibleIDs.isEmpty)
                Spacer(minLength: 4)
                Text("已选 \(chosen.count) 项")
                    .font(AnheTypography.sub.weight(.semibold).monospacedDigit())
                    .foregroundStyle(AnheTheme.subText)
                Button(role: .destructive) { pendingRemoval = chosen } label: {
                    Label("移除", systemImage: "trash")
                }
                .buttonStyle(AnheButtonStyle(kind: .primary, compact: true))
                .disabled(chosen.isEmpty)
            }
            VStack(spacing: 8) {
                HStack {
                    Text("已选 \(chosen.count) 项")
                        .font(AnheTypography.sub.weight(.semibold).monospacedDigit())
                        .foregroundStyle(AnheTheme.subText)
                    Spacer()
                }
                HStack(spacing: 10) {
                    Button { selection.toggleVisible(visibleIDs) } label: {
                        Label(allVisible ? "取消全选" : "全选", systemImage: allVisible ? "square" : "checkmark.square")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                    .disabled(visibleIDs.isEmpty)
                    Button(role: .destructive) { pendingRemoval = chosen } label: {
                        Label("移除所选项", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AnheButtonStyle(kind: .primary, compact: true))
                    .disabled(chosen.isEmpty)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .anheFloatingSurface(radius: AnheShape.medium)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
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

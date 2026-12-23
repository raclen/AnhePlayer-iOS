import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LocalMusicView: View {
    @EnvironmentObject private var library: LocalMusic
    @EnvironmentObject private var player: Player
    @StateObject private var selection = TrackSelectionState()
    @State private var query = ""
    @State private var grouping: LocalSongGroup.Kind?
    @State private var selectedGroup: LocalSongGroup.ID?
    @State private var showImporter = false
    @State private var choosingFolder = false
    @State private var choosingMultiple = false
    @State private var pickerClosed = true
    @State private var importResultReady = false
    @State private var pickerProblem: String?
    @State private var confirmRemove: [Track]?
    let createPlaylist: (Track) -> Void
    var openFavorites: (() -> Void)? = nil
    var openDownloads: (() -> Void)? = nil
    @State private var showReport = false

    private var tracks: [Track] { library.songs.map(\.track) }
    private var visibleSongs: [LocalSong] {
        let songs = LocalSong.matching(query, in: library.songs)
        guard let grouping else { return songs }
        guard let selectedGroup, selectedGroup.kind == grouping else { return [] }
        return songs.filter { selectedGroup.contains($0) }
    }

    var body: some View {
        let songs = LocalSong.matching(query, in: library.songs)
        List {
            if library.busy {
                HStack(spacing: 10) {
                    ProgressView().tint(AnheTheme.accent)
                    Text(library.importPhase?.rawValue ?? "正在处理本地曲库…")
                        .font(AnheTypography.sub).foregroundStyle(AnheTheme.text)
                    Spacer()
                    if library.importing {
                        Button("取消导入") { library.cancelImport() }
                            .buttonStyle(AnheButtonStyle(kind: .subtle, compact: true))
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .anheCardSurface(radius: AnheShape.small)
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
            }
            if let problem = pickerProblem ?? library.problem {
                AnheItemInfo(tone: .warning, text: problem)
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            if library.unavailable > 0 {
                AnheItemInfo(tone: .info, text: "有 \(library.unavailable) 份应用副本不可读，已略过；未删除原数据。")
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            HStack(spacing: 10) {
                Menu {
                    Picker("浏览方式", selection: $grouping) {
                        Text("全部歌曲").tag(nil as LocalSongGroup.Kind?)
                        ForEach(LocalSongGroup.Kind.allCases, id: \.self) { kind in Text(kind.rawValue).tag(Optional(kind)) }
                    }
                    if let openFavorites { Button("我的收藏", action: openFavorites) }
                    if let openDownloads { Button("已下载", action: openDownloads) }
                    Divider()
                    Button("按顺序播放") { player.play(visibleSongs.map(\.track), from: 0) }
                        .disabled(visibleSongs.isEmpty)
                } label: {
                    Label(grouping?.rawValue ?? "本地歌曲", systemImage: "line.3.horizontal.decrease")
                        .font(AnheTypography.main.weight(.medium))
                        .foregroundStyle(AnheTheme.accent)
                        .padding(.horizontal, 12)
                        .frame(minHeight: AppLayout.controlHeight)
                        .background(AnheTheme.accentSurface, in: Capsule())
                }
                Spacer()
                Text("\(songs.count) 首").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                Button { player.playShuffled(visibleSongs.map(\.track)) } label: {
                    Image(systemName: "shuffle").foregroundStyle(AnheTheme.text)
                        .frame(width: 48, height: 48)
                }
                .buttonStyle(AnheIconButtonStyle())
                .accessibilityLabel("随机播放当前列表")
                .disabled(visibleSongs.isEmpty || selection.isSelecting)
            }
            .frame(minHeight: AppLayout.rowHeight)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
            if let status = selection.status {
                AnheItemInfo(tone: .info, text: status)
                    .listRowBackground(AnheTheme.paper)
                    .listRowSeparator(.hidden)
            }
            if selection.isSelecting {
                TrackSelectionControls(selection: selection, tracks: tracks, visible: visibleSongs.map(\.track),
                                       removalTitle: "移除所选副本", remove: { ids in
                    // 按完整曲库顺序冻结确认快照，包括筛选后隐藏的已选项。
                    let chosen = tracks.filter { ids.contains($0.id) }
                    if !chosen.isEmpty { confirmRemove = chosen }
                })
                .disabled(library.busy)
            }
            if let grouping {
                if let selectedGroup, selectedGroup.kind == grouping {
                    songsSection(songs.filter { selectedGroup.contains($0) }, title: selectedGroup.title)
                } else {
                    groupsSection(LocalSongGroup.collect(songs, by: grouping), kind: grouping)
                }
            } else {
                songsSection(songs, title: "本地歌曲")
            }
        }
        .anheLibraryListStyle()
        .navigationTitle("本地音乐")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "歌名、歌手或专辑")
        .trackSelection(selection, tracks: tracks)
        .onChange(of: grouping) { _ in selectedGroup = nil }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if selection.isSelecting {
                    Button("完成") { selection.end() }
                } else {
                    Menu {
                        Button {
                            confirmRemove = nil
                            selection.begin()
                        } label: { Label("多选", systemImage: "checkmark.circle") }
                            .disabled(library.songs.isEmpty)
                        Button { presentImporter(folder: false) } label: { Label("导入音频", systemImage: "waveform") }
                        Button { presentImporter(folder: false, multiple: true) } label: { Label("批量导入音频", systemImage: "doc.on.doc") }
                        Button { presentImporter(folder: true) } label: { Label("导入文件夹", systemImage: "folder.badge.plus") }
                        Button {
                            pickerProblem = nil
                            Task { await library.reload(force: true) }
                        } label: { Label("刷新曲库", systemImage: "arrow.clockwise") }
                        if library.report != nil { Button("查看导入结果") { showReport = true } }
                    } label: { Label("本地音乐选项", systemImage: "ellipsis.circle") }
                    .disabled(library.busy || selection.isEnqueuing)
                }
            }
        }
        .task { await library.reload() }
        .sheet(isPresented: $showImporter, onDismiss: {
            pickerClosed = true
            AppDiagnostics.shared.record(.library, .filePickerClosed)
            presentImportResultIfReady()
        }) {
            LocalMusicFilePicker(importsFolder: choosingFolder, allowsMultipleSelection: choosingMultiple) { urls, access in
                let folder = choosingFolder
                showImporter = false
                if let urls, !urls.isEmpty {
                    AppDiagnostics.shared.record(.library, .filesSelected, count: urls.count)
                    importSelection(urls, folder: folder, access: access)
                } else {
                    AppDiagnostics.shared.record(.library, .cancelled)
                }
            }
        }
        .sheet(isPresented: $showReport) {
            NavigationStack {
                List {
                    if let report = library.report {
                        Section {
                            HStack(spacing: 8) {
                                AnheBadge(text: "导入 \(report.added.count) 首", foreground: AnheTheme.success, background: AnheTheme.successSurface)
                                AnheBadge(text: "重复 \(report.duplicates) 首", foreground: AnheTheme.subText, background: AnheTheme.subtleSurface)
                                if !report.rejected.isEmpty {
                                    AnheBadge(text: "失败 \(report.rejected.count) 个", foreground: AnheTheme.danger, background: AnheTheme.dangerSurface)
                                }
                            }
                            if report.lyricsAdded > 0 { LabeledContent("关联歌词", value: "\(report.lyricsAdded) 份") }
                            if report.artworkAdded > 0 { LabeledContent("关联封面", value: "\(report.artworkAdded) 份") }
                            if report.foldersAssigned > 0 { LabeledContent("补记文件夹", value: "\(report.foldersAssigned) 首") }
                            ForEach(report.rejected.indices, id: \.self) { index in
                                let rejection = report.rejected[index]
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(rejection.name).font(AnheTypography.main).foregroundStyle(AnheTheme.text).lineLimit(2)
                                    Text(rejection.reason).font(AnheTypography.sub).foregroundStyle(AnheTheme.danger)
                                }
                            }
                        } header: {
                            AnheItemOuterTitle("导入结果")
                        }
                        .anheSettingsRowInsets()
                    }
                    Section {
                        AnheItemInfo(tone: .info, text: "支持 MP3、M4A、FLAC、WMA；WMA 转换后保存为 FLAC。", rounded: false)
                    }
                    .anheSettingsRowInsets()
                }
                .anheSettingsListStyle()
                .navigationTitle("导入结果").navigationBarTitleDisplayMode(.inline)
                .anheNavigationStyle()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { showReport = false } } }
            }
            .anheSheetStyle(detents: [.medium, .large])
            .tint(AnheTheme.accent)
        }
        .confirmationDialog("移除应用副本？", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
                            titleVisibility: .visible, presenting: confirmRemove) { chosen in
            Button(chosen.count == 1 ? "移除副本" : "移除 \(chosen.count) 份副本", role: .destructive) {
                _ = library.removeCopies(chosen, player: player)
                confirmRemove = nil
            }
            .disabled(library.busy || selection.isEnqueuing)
            Button("关闭", role: .cancel) { confirmRemove = nil }
        } message: { chosen in
            Text("将删除 \(chosen.count) 份应用内音频及离线资料；成功删除项会从播放队列移除。不会删除原文件，歌单、收藏和历史引用保留，重新导入相同文件可恢复。")
        }
    }

    private func presentImporter(folder: Bool, multiple: Bool = false) {
        pickerProblem = nil; importResultReady = false
        choosingFolder = folder
        choosingMultiple = multiple && !folder
        pickerClosed = false
        AppDiagnostics.shared.record(.library, .chooseFiles)
        showImporter = true
    }

    private func importSelection(_ urls: [URL], folder: Bool, access: LocalMusicImportAccess?) {
        guard !library.busy else {
            pickerProblem = "当前正在处理曲库，请稍后再导入。"
            AppDiagnostics.shared.record(.library, .failure)
            return
        }
        // 文件交接不依赖 sheet.onDismiss；结果仍等选择窗关闭后展示。
        AppDiagnostics.shared.record(.library, .importFile, count: urls.count)
        Task {
            await library.importFiles(urls, folder: folder, access: access)
            if let report = library.report {
                AppDiagnostics.shared.record(.library, .success, count: report.added.count)
                if !report.rejected.isEmpty { AppDiagnostics.shared.record(.library, .failure, count: report.rejected.count) }
                importResultReady = true
                presentImportResultIfReady()
            } else {
                AppDiagnostics.shared.record(.library, .failure)
            }
        }
    }

    private func presentImportResultIfReady() {
        guard pickerClosed, importResultReady else { return }
        importResultReady = false
        showReport = true
    }

    private func groupsSection(_ groups: [LocalSongGroup], kind: LocalSongGroup.Kind) -> some View {
        Section {
            if groups.isEmpty && !library.busy { emptyMessage(inGroup: false) }
            ForEach(groups) { group in
                Button { selectedGroup = group.id } label: {
                    HStack(spacing: 10) {
                        Text(group.id.title).font(AnheTypography.main).foregroundStyle(AnheTheme.text).lineLimit(2)
                        Spacer()
                        Text("\(group.count) 首").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                            .foregroundStyle(AnheTheme.subText.opacity(0.6))
                    }
                    .frame(minHeight: AppLayout.settingRowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
            }
        } header: {
            AnheItemOuterTitle("\(kind.rawValue)（\(groups.count) 组）")
        }
    }

    private func songsSection(_ songs: [LocalSong], title: String) -> some View {
        Section {
            if let grouping, selectedGroup?.kind == grouping {
                Button { selectedGroup = nil } label: {
                    Label("返回\(grouping.rawValue)列表", systemImage: "chevron.backward")
                }
                .buttonStyle(AnheButtonStyle(kind: .subtle, compact: true))
                .listRowBackground(AnheTheme.paper)
                .listRowSeparator(.hidden)
            }
            if songs.isEmpty && !library.busy { emptyMessage(inGroup: grouping != nil) }
            if !songs.isEmpty {
                ForEach(songs) { song in
                    let track = song.track
                    if selection.isSelecting {
                        TrackSelectionRow(track: track, album: song.album, selected: selection.ids.contains(track.id)) {
                            selection.toggle(track.id)
                        }
                        .disabled(selection.isEnqueuing)
                    } else {
                        SongListRow(track: track, album: song.album, qualityBadge: song.audioQualityBadge,
                                    createPlaylist: createPlaylist,
                                    removeCopy: { confirmRemove = [track] }, canRemoveCopy: !library.busy) {
                            if let index = songs.firstIndex(where: { $0.id == song.id }) { player.play(songs.map(\.track), from: index) }
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            Button(role: .destructive) { confirmRemove = [track] } label: { Label("移除副本", systemImage: "trash") }
                                .disabled(library.busy)
                        }
                    }
                }
            }
        } header: {
            AnheItemOuterTitle("\(title)（\(songs.count) 首）")
        }
    }

    private func emptyMessage(inGroup: Bool) -> some View {
        let hasQuery = query.contains { !$0.isWhitespace }
        return AnheStateCard(
            symbol: hasQuery ? "magnifyingglass" : "music.note",
            title: hasQuery ? "没有匹配的本地歌曲" : (inGroup ? "此分类暂无歌曲" : "还没有本地歌曲"),
            message: library.songs.isEmpty && !hasQuery ? "支持导入 MP3、M4A、FLAC、WMA 音频或整个文件夹。" : nil,
            actionTitle: library.songs.isEmpty && !hasQuery ? "导入本地音频" : nil,
            action: library.songs.isEmpty && !hasQuery ? { presentImporter(folder: false) } : nil
        )
        .disabled(library.busy)
        .listRowBackground(AnheTheme.paper)
        .listRowSeparator(.hidden)
    }
}

private struct LocalMusicFilePicker: UIViewControllerRepresentable {
    let importsFolder: Bool
    let allowsMultipleSelection: Bool
    let onSelection: ([URL]?, LocalMusicImportAccess?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // 原位打开只取得访问权，不改原文件；应用后台做受控复制，避免大音频在确认前等待系统复制。
        // 文件提供方可能把 MP3/WMA 标记成普通数据；格式、大小及可播放性由 Core 继续严格校验。
        let contentTypes: [UTType] = importsFolder ? [.folder] : [.item]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: false)
        picker.allowsMultipleSelection = allowsMultipleSelection && !importsFolder
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onSelection = onSelection
    }

    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onSelection: ([URL]?, LocalMusicImportAccess?) -> Void
        private var completed = false

        init(onSelection: @escaping ([URL]?, LocalMusicImportAccess?) -> Void) { self.onSelection = onSelection }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }

        private func finish(_ urls: [URL]?) {
            guard !completed else { return }
            completed = true
            let access = urls.map { LocalMusicImportAccess($0) }
            onSelection(urls, access)
        }
    }
}

// Player 位于 UIKit 层；Core/*.swift 的原生协议 smoke 不依赖播放器实现。
extension LocalMusic {
    @discardableResult func removeCopies(_ tracks: [Track], player: Player) -> [Track] {
        let successTracks = removeCopyFiles(tracks)
        if !successTracks.isEmpty { player.removeLocalCopies(Set(successTracks.map(\.id))) }
        return successTracks
    }
}

func localSongLabel(_ song: LocalSong) -> some View {
    trackLabel(song.track, album: song.album, qualityBadge: song.audioQualityBadge)
}

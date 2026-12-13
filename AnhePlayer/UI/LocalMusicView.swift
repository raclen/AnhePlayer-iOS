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
    @State private var pendingImport: SelectedImport?
    @State private var pickerProblem: String?
    @State private var confirmRemove: [Track]?
    let createPlaylist: (Track) -> Void
    var openFavorites: (() -> Void)? = nil
    var openDownloads: (() -> Void)? = nil
    @State private var showReport = false

    private struct SelectedImport {
        let urls: [URL]
        let folder: Bool
    }

    private var audioInputTypes: [UTType] {
        let wma = UTType(importedAs: "cc.loc.anheplayer.wma", conformingTo: .audio)
        if let systemType = UTType(filenameExtension: "wma"), systemType != wma {
            return [.audio, wma, systemType]
        }
        return [.audio, wma]
    }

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
                HStack {
                    ProgressView("正在处理本地曲库…")
                    Spacer()
                    if library.importing { Button("取消导入") { library.cancelImport() } }
                }
            }
            if let problem = pickerProblem ?? library.problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            }
            if library.unavailable > 0 {
                Text("有 \(library.unavailable) 份应用副本不可读，已略过；未删除原数据。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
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
                } label: { Label(grouping?.rawValue ?? "本地歌曲", systemImage: "line.3.horizontal.decrease") }
                Spacer()
                Text("\(songs.count) 首").font(.subheadline).foregroundStyle(.secondary)
                Button { player.playShuffled(visibleSongs.map(\.track)) } label: {
                    Image(systemName: "shuffle").frame(width: 48, height: 48)
                }
                .accessibilityLabel("随机播放当前列表")
                .disabled(visibleSongs.isEmpty || selection.isSelecting)
            }
            .frame(minHeight: AppLayout.rowHeight)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
            if let status = selection.status {
                Text(status).font(.subheadline).foregroundStyle(.secondary)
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
        .sheet(isPresented: $showImporter, onDismiss: importSelection) {
            LocalMusicFilePicker(contentTypes: choosingFolder ? [.folder] : audioInputTypes, importsFolder: choosingFolder) { urls in
                if let urls, !urls.isEmpty {
                    pendingImport = SelectedImport(urls: urls, folder: choosingFolder)
                    AppDiagnostics.shared.record(.library, .filesSelected, count: urls.count)
                } else {
                    pendingImport = nil
                    AppDiagnostics.shared.record(.library, .cancelled)
                }
                showImporter = false
            }
        }
        .sheet(isPresented: $showReport) {
            NavigationStack {
                List {
                    if let report = library.report {
                        Section("导入结果") {
                            Text("导入 \(report.added.count) 首 · 跳过重复 \(report.duplicates) 首 · 失败 \(report.rejected.count) 个")
                            if report.lyricsAdded > 0 { Text("关联歌词 \(report.lyricsAdded) 份").foregroundStyle(.secondary) }
                            if report.artworkAdded > 0 { Text("关联封面 \(report.artworkAdded) 份").foregroundStyle(.secondary) }
                            if report.foldersAssigned > 0 { Text("补记文件夹 \(report.foldersAssigned) 首").foregroundStyle(.secondary) }
                            ForEach(report.rejected.indices, id: \.self) { index in
                                let rejection = report.rejected[index]
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(rejection.name).lineLimit(2)
                                    Text(rejection.reason).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    Text("支持 MP3、M4A、FLAC、WMA；WMA 转换后保存为 FLAC。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .anheLibraryListStyle()
                .navigationTitle("导入结果").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { showReport = false } } }
            }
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

    private func presentImporter(folder: Bool) {
        pickerProblem = nil; pendingImport = nil
        choosingFolder = folder
        AppDiagnostics.shared.record(.library, .chooseFiles)
        showImporter = true
    }

    private func importSelection() {
        guard let selected = pendingImport else { return }
        pendingImport = nil
        guard !library.busy else {
            pickerProblem = "当前正在处理曲库，请稍后再导入。"
            AppDiagnostics.shared.record(.library, .failure)
            return
        }
        // 等文件选择窗口完全关闭后再导入，避免确认与结果 sheet 争用展示时机。
        AppDiagnostics.shared.record(.library, .importFile, count: selected.urls.count)
        Task {
            await library.importFiles(selected.urls, folder: selected.folder)
            if let report = library.report {
                AppDiagnostics.shared.record(.library, .success, count: report.added.count)
                if !report.rejected.isEmpty { AppDiagnostics.shared.record(.library, .failure, count: report.rejected.count) }
                showReport = true
            } else {
                AppDiagnostics.shared.record(.library, .failure)
            }
        }
    }

    private func groupsSection(_ groups: [LocalSongGroup], kind: LocalSongGroup.Kind) -> some View {
        Section("\(kind.rawValue)（\(groups.count) 组）") {
            if groups.isEmpty && !library.busy { emptyMessage(inGroup: false) }
            ForEach(groups) { group in
                Button { selectedGroup = group.id } label: {
                    HStack {
                        Text(group.id.title).foregroundStyle(.primary).lineLimit(2)
                        Spacer()
                        Text("\(group.count) 首").font(.caption).foregroundStyle(.secondary)
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }
            }
        }
    }

    private func songsSection(_ songs: [LocalSong], title: String) -> some View {
        Section("\(title)（\(songs.count) 首）") {
            if let grouping, selectedGroup?.kind == grouping {
                Button { selectedGroup = nil } label: { Label("返回\(grouping.rawValue)列表", systemImage: "chevron.backward") }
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
                        SongListRow(track: track, album: song.album, createPlaylist: createPlaylist,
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
        }
    }

    private func emptyMessage(inGroup: Bool) -> some View {
        let hasQuery = query.contains { !$0.isWhitespace }
        return VStack(alignment: .leading, spacing: 12) {
            Text(hasQuery ? "没有匹配的本地歌曲。" : (inGroup ? "此分类暂无歌曲。" : "还没有本地歌曲。"))
                .foregroundStyle(.secondary)
            if library.songs.isEmpty && !hasQuery {
                Button { presentImporter(folder: false) } label: { Label("导入本地音频", systemImage: "folder.badge.plus") }
                    .disabled(library.busy)
            }
        }
    }
}

private struct LocalMusicFilePicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let importsFolder: Bool
    let onSelection: ([URL]?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // 单文件由系统复制到 App 后交付；文件夹保留授权目录，以读取同目录歌词和封面。
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: !importsFolder)
        picker.allowsMultipleSelection = !importsFolder
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onSelection = onSelection
    }

    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onSelection: ([URL]?) -> Void
        private var completed = false

        init(onSelection: @escaping ([URL]?) -> Void) { self.onSelection = onSelection }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }

        private func finish(_ urls: [URL]?) {
            guard !completed else { return }
            completed = true
            onSelection(urls)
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
    trackLabel(song.track, album: song.album)
}

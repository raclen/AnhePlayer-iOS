import SwiftUI
import UIKit

struct SongPresentationSettings: View {
    @AppStorage(SongMetadataMatcher.Kind.lyrics.preferenceKey) private var lyrics = false
    @AppStorage(SongMetadataMatcher.Kind.artwork.preferenceKey) private var artwork = false

    var body: some View {
        List {
            Section {
                Toggle("自动匹配歌词", isOn: $lyrics)
                Toggle("自动匹配封面", isOn: $artwork)
            } header: {
                AnheItemOuterTitle("公开目录匹配")
            } footer: {
                AnheItemOuterTip("仅在正在播放页缺少资料时，从 QQ 音乐、网易云、酷狗和酷我查询歌名、歌手。自动匹配默认关闭，不上传文件或路径，不覆盖本地资料。纯离线播放不查询。")
            }
            .anheSettingsRowInsets()
            Section {
                AnheItemInfo(tone: .info,
                             text: "自动匹配找不到可靠结果时，可在正在播放页点「查找歌词」或「查找封面」预览并选择。使用资料仅影响当前播放页；本地歌曲可另行确认保存到应用副本，保留内嵌与导入资料，服务禁止存储的资料不会保存。",
                             rounded: false)
            } header: {
                AnheItemOuterTitle("手动选择")
            }
            .anheSettingsRowInsets()
        }
        .anheSettingsListStyle()
        .navigationTitle("歌词与封面")
        .navigationBarTitleDisplayMode(.inline)
        .tint(AnheTheme.accent)
    }
}

struct SongMatchPicker: View {
    private struct Search: Identifiable {
        let id = UUID()
        let query: SongMetadataMatcher.Query
        let refresh: Bool
    }

    private struct Selection: Identifiable {
        let id = UUID()
        let candidate: SongMetadataMatcher.Candidate
    }

    let track: Track
    let kind: SongMetadataMatcher.Kind
    let apply: (SongMetadataMatcher.Material) -> Void
    @EnvironmentObject private var library: LocalMusic
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var search: Search?
    @State private var candidates: [SongMetadataMatcher.Candidate] = []
    @State private var selection: Selection?
    @State private var preview: SongMetadataMatcher.Material?
    @State private var searching = true
    @State private var loadingPreview = false
    @State private var problem: String?
    @State private var confirmSave = false
    @State private var saveRequest: Selection?
    @State private var saving = false
    @State private var saveStatus: String?

    init(track: Track, kind: SongMetadataMatcher.Kind, apply: @escaping (SongMetadataMatcher.Material) -> Void) {
        self.track = track; self.kind = kind; self.apply = apply
        let initial = SongMetadataMatcher.queries(for: track).first ?? .init(title: track.title, artist: track.artist)
        _title = State(initialValue: initial.title); _artist = State(initialValue: initial.artist)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    AnheItemEdit(title: "歌名", placeholder: "输入歌名", text: $title, symbol: "music.note")
                        .submitLabel(.search).onSubmit { beginSearch(refresh: true) }
                    AnheItemEdit(title: "歌手", placeholder: "歌手（可选）", text: $artist, symbol: "person")
                        .submitLabel(.search).onSubmit { beginSearch(refresh: true) }
                    Button { beginSearch(refresh: true) } label: {
                        Label("搜索公开目录", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AnheButtonStyle(kind: .primary))
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: {
                    AnheItemOuterTip("仅查询歌名和歌手；不会改变原歌曲、音源、队列或文件。")
                }
                .anheSettingsRowInsets()
                .disabled(saving)
                if let selection { previewSection(selection.candidate) }
                Section {
                    if searching {
                        HStack(spacing: 10) {
                            ProgressView().tint(AnheTheme.accent)
                            Text("正在搜索…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                        .frame(minHeight: AppLayout.controlHeight)
                    } else if candidates.isEmpty {
                        Text("没有找到候选，请修改歌名或歌手。").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                    }
                    ForEach(candidates) { candidate in
                        let isSelected = selection?.candidate.id == candidate.id
                        Button {
                            preview = nil; problem = nil; saveStatus = nil; loadingPreview = true
                            selection = Selection(candidate: candidate)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(candidate.track.title)
                                        .font(AnheTypography.main.weight(isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? AnheTheme.accent : AnheTheme.text)
                                    Text(detail(candidate.track)).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                                }
                                Spacer(minLength: 0)
                                if isSelected {
                                    Image(systemName: "checkmark").font(.subheadline.weight(.semibold))
                                        .foregroundStyle(AnheTheme.accent).accessibilityHidden(true)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: AppLayout.controlHeight, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(AnheButtonStyle(kind: .plain))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .disabled(saving)
                    }
                } header: {
                    AnheItemOuterTitle("候选版本")
                }
                .anheSettingsRowInsets()
            }
            .anheSettingsListStyle()
            .navigationTitle("查找\(kind.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .anheNavigationStyle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .tint(AnheTheme.accent)
        .onAppear { if search == nil { beginSearch(refresh: false) } }
        .task(id: search?.id) { if let search { await load(search) } }
        .task(id: selection?.id) { if let selection { await loadPreview(selection) } }
        .task(id: saveRequest?.id) { if let saveRequest { await save(saveRequest) } }
        .confirmationDialog("保存\(kind.rawValue)到应用副本？", isPresented: $confirmSave, titleVisibility: .visible) {
            Button("确认保存") {
                guard let selection, preview != nil, !saving else { return }
                saving = true; saveStatus = nil
                saveRequest = Selection(candidate: selection.candidate)
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("只为本地歌曲补齐缺失资料，不覆盖内嵌或导入的词与图，不修改原音频。将重新获取候选资料，服务禁止存储时不会保存。")
        }
    }

    private func previewSection(_ candidate: SongMetadataMatcher.Candidate) -> some View {
        Section {
            if loadingPreview {
                HStack(spacing: 10) {
                    ProgressView().tint(AnheTheme.accent)
                    Text("正在读取\(kind.rawValue)…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                .frame(minHeight: AppLayout.controlHeight)
            } else if let preview {
                previewBody(preview)
                Button { apply(preview); dismiss() } label: {
                    Text("使用这份\(kind.rawValue)").frame(maxWidth: .infinity)
                }
                .buttonStyle(AnheButtonStyle(kind: .primary))
                .disabled(saving)
                if track.isLocal {
                    if saving {
                        HStack(spacing: 10) {
                            ProgressView().tint(AnheTheme.accent)
                            Text("正在安全保存\(kind.rawValue)…").font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                        }
                        .frame(minHeight: AppLayout.controlHeight)
                    } else {
                        Button { confirmSave = true } label: {
                            Text("保存到应用副本").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AnheButtonStyle(kind: .secondary))
                        .disabled(library.busy)
                    }
                    if let saveStatus {
                        AnheItemInfo(tone: saveStatus.contains("失败") ? .error : .info, text: saveStatus, rounded: false)
                    }
                }
            } else if let problem {
                AnheItemInfo(tone: .warning, text: problem, rounded: false)
            }
        } header: {
            AnheItemOuterTitle("预览 · \(candidate.track.title)")
        }
        .anheSettingsRowInsets()
    }

    @ViewBuilder private func previewBody(_ result: SongMetadataMatcher.Material) -> some View {
        switch result {
        case .artwork(let bytes):
            if let image = UIImage(data: bytes) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 152, maxHeight: 152)
                    .clipShape(RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous))
                    .accessibilityLabel("封面预览")
            }
        case .lyrics(let lyrics):
            switch lyrics {
            case .timed(let lines):
                Text(lines.prefix(8).map(\.text).joined(separator: "\n"))
                    .font(AnheTypography.main).foregroundStyle(AnheTheme.text)
            case .plain(let text):
                Text(String(text.prefix(480)))
                    .font(AnheTypography.main).foregroundStyle(AnheTheme.text).lineLimit(8)
            }
        }
    }

    private func detail(_ candidate: Track) -> String {
        let platform = MusicPlatform(rawValue: candidate.source)?.title ?? ""
        let time = candidate.seconds > 0 ? clockText(Double(candidate.seconds)) : "时长未知"
        return [platform, candidate.artist, candidate.sourceData?.meta.albumName ?? "", time]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func beginSearch(refresh: Bool) {
        let query = SongMetadataMatcher.Query(title: title, artist: artist)
        guard !query.title.isEmpty else { searching = false; return }
        guard !saving else { return }
        selection = nil; preview = nil; problem = nil; saveStatus = nil; candidates = []; searching = true
        search = Search(query: query, refresh: refresh)
    }

    private func load(_ next: Search) async {
        let results = try? await SongMetadataMatcher.shared.candidates(for: track, query: next.query, refresh: next.refresh)
        guard !Task.isCancelled, search?.id == next.id else { return }
        candidates = Array((results ?? []).prefix(15)); searching = false
    }

    private func loadPreview(_ next: Selection) async {
        let result = try? await SongMetadataMatcher.shared.material(for: next.candidate, kind: kind)
        guard !Task.isCancelled, selection?.id == next.id else { return }
        preview = result; loadingPreview = false
        if result == nil { problem = "这个版本暂无可用\(kind.rawValue)，可以试试其他候选。" }
    }

    @MainActor private func save(_ request: Selection) async {
        do {
            let update = try await library.saveMatchedPresentation(for: track, candidate: request.candidate, kind: kind)
            guard !Task.isCancelled, saveRequest?.id == request.id else { return }
            saveStatus = update.changed ? "已保存，断网后仍可读取。" : "已有内嵌、导入或离线资料，未覆盖。"
        } catch {
            guard !Task.isCancelled, saveRequest?.id == request.id else { return }
            saveStatus = (error as? PlayerIssue)?.message ?? "保存失败，音频与已有资料未更改。"
        }
        saving = false; saveRequest = nil
    }
}

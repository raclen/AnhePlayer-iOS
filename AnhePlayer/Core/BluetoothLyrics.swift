import Foundation

/// 蓝牙 / 车机歌词在系统 "正在播放" 元数据中的显示位置。
enum BluetoothLyricsMode: String, CaseIterable, Identifiable, Sendable {
    /// 歌名栏显示歌词，歌手栏保留「歌名 - 歌手」（绝大多数车机兼容性最佳）。
    case title
    /// 歌名栏保留原歌名，歌手栏显示歌词，原歌手移至专辑栏。
    case artist

    var id: String { rawValue }

    var title: String {
        switch self {
        case .title: return "歌名栏（推荐）"
        case .artist: return "歌手栏"
        }
    }

    var hint: String {
        switch self {
        case .title: return "车机标题栏显示当前歌词，歌手栏保留「歌名 - 歌手」"
        case .artist: return "标题栏保留原歌名，歌手栏显示当前歌词，原歌手移至专辑栏"
        }
    }

    static func fromStoredValue(_ raw: String?) -> BluetoothLyricsMode {
        BluetoothLyricsMode(rawValue: (raw ?? "").lowercased()) ?? .title
    }
}

struct BluetoothLyricEntry: Equatable, Sendable {
    let start: Double
    let mainText: String
    let translationText: String?
}

/// 与 UI 无关的蓝牙歌词时间轴：清洗为单行、合并逐字行、按时间定位当前句。
struct BluetoothLyricsTimeline: Equatable, Sendable {
    /// 轻微提前量，抵消蓝牙 AVRCP 元数据推送与车机屏幕渲染延迟。
    static let defaultLookahead: Double = 0.15
    static let empty = BluetoothLyricsTimeline(entries: [])

    /// 合并逐字行时视为句子边界的标点。
    private static let characterLinePunctuation: Set<Character> = ["，", "。", "！", "？", "；", "：", "、", "…", ",", ".", "!", "?", ";", ":"]
    /// 相邻逐字行允许的最大间隔，超过则视为换句。
    private static let characterLineMaxGap: Double = 2.5

    let entries: [BluetoothLyricEntry]
    var isEmpty: Bool { entries.isEmpty }

    static func normalizeSingleLine(_ raw: String?) -> String {
        guard let raw else { return "" }
        let collapsed = raw.replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
        return collapsed
            .replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func from(_ lyrics: SongLyrics?) -> BluetoothLyricsTimeline {
        guard case .timed(let lines)? = lyrics, !lines.isEmpty else { return .empty }
        let merged = mergeCharacterLevelLines(lines)
        let indexed = merged.enumerated().map { (offset: $0.offset, line: $0.element) }
            .sorted {
                let lhs = max(0, $0.line.seconds), rhs = max(0, $1.line.seconds)
                return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
            }
        var deduped: [BluetoothLyricEntry] = []
        for (_, line) in indexed {
            let text = normalizeSingleLine(line.text)
            guard !text.isEmpty else { continue }
            let rawTranslation = line.translation.map(normalizeSingleLine)
            let translation = rawTranslation.flatMap { value in
                !value.isEmpty && value.lowercased() != text.lowercased() ? value : nil
            }
            let entry = BluetoothLyricEntry(start: max(0, line.seconds), mainText: text, translationText: translation)
            if let last = deduped.last, last.start == entry.start {
                deduped[deduped.count - 1] = entry
            } else {
                deduped.append(entry)
            }
        }
        return BluetoothLyricsTimeline(entries: deduped)
    }

    /// 将逐字 LRC（每字独立一行）合并为整句，避免短间隔高频刷新撑爆 AVRCP 通道。
    private static func mergeCharacterLevelLines(_ lines: [SongLyrics.Line]) -> [SongLyrics.Line] {
        func isCharacterLine(_ text: String) -> Bool {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count == 1 && trimmed.first?.isWhitespace != true
        }
        var result: [SongLyrics.Line] = []
        var i = 0
        while i < lines.count {
            let first = lines[i]
            guard isCharacterLine(first.text) else {
                result.append(first)
                i += 1
                continue
            }
            var end = i + 1
            while end < lines.count {
                let previous = lines[end - 1]
                let next = lines[end]
                guard isCharacterLine(next.text) else { break }
                if let lastChar = previous.text.trimmingCharacters(in: .whitespacesAndNewlines).last,
                   characterLinePunctuation.contains(lastChar) { break }
                let gap = next.seconds - previous.seconds
                guard gap > 0, gap <= characterLineMaxGap else { break }
                end += 1
            }
            guard end - i >= 2 else {
                result.append(first)
                i += 1
                continue
            }
            var text = ""
            for k in i..<end {
                text += lines[k].text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            result.append(SongLyrics.Line(seconds: first.seconds, text: text))
            i = end
        }
        return result
    }

    func activeIndex(at seconds: Double, lookahead: Double = defaultLookahead) -> Int? {
        guard !entries.isEmpty, seconds.isFinite else { return nil }
        let query = max(0, seconds) + max(0, lookahead)
        var low = 0, high = entries.count - 1
        var result: Int?
        while low <= high {
            let mid = (low + high) >> 1
            if entries[mid].start <= query {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }

    func nextTransition(after index: Int?) -> Double? {
        let next = (index ?? -1) + 1
        return entries.indices.contains(next) ? entries[next].start : nil
    }

    func formattedLine(at index: Int?, includeTranslation: Bool = false) -> String? {
        guard let index, entries.indices.contains(index) else { return nil }
        let entry = entries[index]
        guard includeTranslation,
              let rawTranslation = entry.translationText.map(Self.normalizeSingleLine),
              !rawTranslation.isEmpty, rawTranslation.lowercased() != entry.mainText.lowercased() else {
            return entry.mainText
        }
        return "\(entry.mainText) / \(rawTranslation)"
    }
}

struct BluetoothLyricsMetadata: Equatable, Sendable {
    let title: String
    let artist: String?
    let album: String?
}

enum BluetoothLyricsFormatter {
    static func format(lyric: String, originalTitle: String, originalArtist: String,
                       mode: BluetoothLyricsMode) -> BluetoothLyricsMetadata? {
        let cleaned = BluetoothLyricsTimeline.normalizeSingleLine(lyric)
        guard !cleaned.isEmpty else { return nil }
        let title = originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = originalArtist.trimmingCharacters(in: .whitespacesAndNewlines)

        switch mode {
        case .title:
            let combined: String? = {
                switch (title.isEmpty, artist.isEmpty) {
                case (false, false): return "\(title) - \(artist)"
                case (false, true): return title
                case (true, false): return artist
                case (true, true): return nil
                }
            }()
            return BluetoothLyricsMetadata(title: cleaned, artist: combined, album: nil)
        case .artist:
            return BluetoothLyricsMetadata(
                title: title.isEmpty ? cleaned : title,
                artist: cleaned,
                album: artist.isEmpty ? nil : artist
            )
        }
    }
}

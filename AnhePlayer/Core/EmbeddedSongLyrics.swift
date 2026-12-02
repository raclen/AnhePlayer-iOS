import AVFoundation
import Foundation

enum EmbeddedSongLyrics {
    static let textLimit = 512 * 1024
    private static let blockLimit = 4 * 1024 * 1024

    static func load(at url: URL, in asset: AVURLAsset) async throws -> SongLyrics? {
        try Task.checkCancellation()
        if let text = try? readTags(at: url) { try Task.checkCancellation(); return text }
        try Task.checkCancellation()
        // M4A 的 ©lyr 及 AVFoundation 能直接解码的文本标签。
        let items = (try? await asset.load(.metadata)) ?? []
        try Task.checkCancellation()
        let ids: Set<String> = ["itsk/©lyr", "itsk/%c2%a9lyr", "itsk/%a9lyr", "mdta/com.apple.quicktime.lyrics",
                                "id3/uslt", "id3/ult", "id3/sylt", "org.xiph.flac/lyrics"]
        let keys: Set<String> = ["©lyr", "lyrics", "unsyncedlyrics", "syncedlyrics", "com.apple.quicktime.lyrics", "uslt", "ult", "sylt"]
        for item in items.prefix(1024) {
            let identifier = item.identifier?.rawValue.lowercased() ?? ""
            let key = (item.key as? String)?.lowercased() ?? ""
            guard ids.contains(identifier) || keys.contains(key) else { continue }
            if let text = try? await item.load(.stringValue), let lyrics = parseText(text) {
                try Task.checkCancellation()
                return lyrics
            }
        }
        try Task.checkCancellation()
        return nil
    }

    static func readTags(at url: URL) throws -> SongLyrics? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        if url.pathExtension.lowercased() == "m4a" { return try readMP4(file) }
        guard let signature = try read(file, count: 4) else { return nil }
        if signature.starts(with: [0x49, 0x44, 0x33]) {
            guard let tail = try read(file, count: 6) else { return nil }
            let header = signature + tail, flags = header[5], version = Int(header[3])
            guard let size = synchsafe(header[6..<10]), size <= blockLimit else { return nil }
            let id3 = try read(file, count: size).flatMap { parseID3($0, version: version, flags: flags) }
            if let id3 { return id3 }
            if version == 4 && flags & 0x10 != 0 { try file.seek(toOffset: UInt64(20 + size)) }
            guard try read(file, count: 4) == Data("fLaC".utf8) else { return nil }
        } else if signature != Data("fLaC".utf8) { return nil }

        for _ in 0..<128 {
            try Task.checkCancellation()
            guard let header = try read(file, count: 4) else { return nil }
            let size = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            if header[0] & 0x7f == 4, size <= blockLimit,
               let block = try read(file, count: size), let found = parseVorbis(block) { return found }
            else if header[0] & 0x7f != 4 || size > blockLimit { try file.seek(toOffset: file.offset() + UInt64(size)) }
            if header[0] & 0x80 != 0 { break }
        }
        return nil
    }

    private static func read(_ file: FileHandle, count: Int) throws -> Data? {
        if count == 0 { return Data() }
        guard let data = try file.read(upToCount: count), data.count == count else { return nil }
        return data
    }

    private static func readMP4(_ file: FileHandle) throws -> SongLyrics? {
        // 只走明确的 iTunes 元数据层级，不读取 mdat 或任意用户自定义数据盒。
        let end = try file.seekToEnd()
        guard let moov = try box(0x6d6f6f76, in: 0..<end, file: file) else { return nil }
        let udta = try box(0x75647461, in: moov, file: file)
        let containers = udta.map { [$0, moov] } ?? [moov]
        for container in containers {
            guard let meta = try box(0x6d657461, in: container, file: file), meta.count >= 4,
                  let list = try box(0x696c7374, in: (meta.lowerBound + 4)..<meta.upperBound, file: file),
                  let lyric = try box(0xa96c7972, in: list, file: file),
                  let value = try box(0x64617461, in: lyric, file: file), (9...(textLimit + 8)).contains(value.count) else { continue }
            try file.seek(toOffset: value.lowerBound)
            guard let bytes = try read(file, count: value.count) else { continue }
            let type = integer(bytes.prefix(4))
            guard type == 1 || type == 2,
                  let text = String(data: bytes.dropFirst(8), encoding: type == 1 ? .utf8 : .utf16BigEndian),
                  let lyrics = parseText(text) else { continue }
            return lyrics
        }
        return nil
    }

    private static func box(_ type: Int, in bounds: Range<UInt64>, file: FileHandle) throws -> Range<UInt64>? {
        var offset = bounds.lowerBound
        for _ in 0..<512 {
            try Task.checkCancellation()
            guard bounds.upperBound - offset >= 8 else { break }
            try file.seek(toOffset: offset)
            guard let header = try read(file, count: 8) else { return nil }
            let tag = integer(header[4..<8])
            var size = UInt64(integer(header.prefix(4))), start: UInt64 = 8
            if size == 1 {
                guard bounds.upperBound - offset >= 16, let expanded = try read(file, count: 8) else { return nil }
                size = expanded.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }; start = 16
            } else if size == 0 { size = bounds.upperBound - offset }
            guard size >= start, size <= bounds.upperBound - offset else { return nil }
            if tag == type { return (offset + start)..<(offset + size) }
            offset += size
        }
        return nil
    }

    private static func parseID3(_ data: Data, version: Int, flags: UInt8) -> SongLyrics? {
        guard (2...4).contains(version), flags & 0x80 == 0, !(version == 2 && flags & 0x40 != 0) else { return nil }
        var position = 0
        if version >= 3 && flags & 0x40 != 0 {
            guard data.count >= 4 else { return nil }
            if version == 3 { position = 4 + integer(data.prefix(4)) }
            else if let size = synchsafe(data.prefix(4)), size >= 4 { position = size }
            else { return nil }
        }
        let head = version == 2 ? 6 : 10
        var unsynced: SongLyrics?
        for _ in 0..<4096 {
            guard position <= data.count - head else { break }
            let nameSize = version == 2 ? 3 : 4
            let id = String(decoding: data[position..<(position + nameSize)], as: UTF8.self)
            if data[position] == 0 { break }
            let field = data[(position + nameSize)..<(position + (version == 2 ? 6 : 8))]
            guard let size = version == 4 ? synchsafe(field) : integer(field), size <= data.count - position - head else { break }
            let formats = version == 2 ? 0 : data[position + 9]
            position += head
            defer { position += size }
            guard size > 1, size <= textLimit + 1024, formats == 0,
                  ["USLT", "ULT", "TXXX", "TXX", "SYLT", "SLT"].contains(id) else { continue }
            let frame = Array(data[position..<(position + size)])
            let encoding = frame[0]
            guard encoding <= 3 else { continue }
            if id == "SYLT" || id == "SLT" {
                if let value = synchronized(frame, encoding: encoding) { return value }
            } else {
                let start = (id == "TXXX" || id == "TXX") ? 1 : 4
                guard frame.count > start, let (end, next) = terminator(frame, from: start, encoding: encoding) else { continue }
                if start == 1 {
                    let label = decode(frame[start..<end], encoding: encoding)?.lowercased() ?? ""
                    guard ["lyrics", "unsyncedlyrics", "syncedlyrics", "unsynced lyrics"].contains(label) else { continue }
                }
                let bigEndian = frame[start..<end].starts(with: [0xfe, 0xff])
                if let text = decode(frame[next...], encoding: encoding, bigEndian: bigEndian), let lyrics = parseText(text) {
                    if case .timed = lyrics { return lyrics }
                    if unsynced == nil { unsynced = lyrics }
                }
            }
        }
        return unsynced
    }

    private static func synchronized(_ frame: [UInt8], encoding: UInt8) -> SongLyrics? {
        // MPEG 帧计时需要码率/帧长上下文；只接受明确的毫秒时间戳与歌词内容类型。
        guard frame.count > 6, frame[4] == 2, frame[5] == 1,
              let (descriptorEnd, cursor) = terminator(frame, from: 6, encoding: encoding) else { return nil }
        var position = cursor, lines: [SongLyrics.Line] = []
        var bigEndian = frame[6..<descriptorEnd].starts(with: [0xfe, 0xff])
        while position < frame.count, lines.count < 4096 {
            guard let (end, next) = terminator(frame, from: position, encoding: encoding), next <= frame.count - 4 else { break }
            let part = frame[position..<end]
            if part.starts(with: [0xfe, 0xff]) { bigEndian = true }
            else if part.starts(with: [0xff, 0xfe]) { bigEndian = false }
            if let text = decode(part, encoding: encoding, bigEndian: bigEndian), !text.isEmpty, !text.contains("\0") {
                lines.append(.init(seconds: Double(integer(frame[next..<(next + 4)])) / 1000, text: text))
            }
            position = next + 4
        }
        return lines.isEmpty ? nil : .timed(lines.enumerated().sorted {
            $0.element.seconds == $1.element.seconds ? $0.offset < $1.offset : $0.element.seconds < $1.element.seconds
        }.map(\.element))
    }

    private static func parseVorbis(_ block: Data) -> SongLyrics? {
        var cursor = 0
        func number() -> Int? {
            guard cursor <= block.count - 4 else { return nil }
            var value = 0
            for index in 0..<4 { value |= Int(block[cursor + index]) << (index * 8) }
            cursor += 4; return value
        }
        guard let vendor = number(), vendor <= block.count - cursor else { return nil }
        cursor += vendor
        guard let count = number(), count <= 8192 else { return nil }
        var plain: SongLyrics?
        for _ in 0..<count {
            guard let size = number(), size <= block.count - cursor else { return nil }
            let value = block[cursor..<(cursor + size)]
            cursor += size
            guard size <= textLimit + 32, let separator = value.prefix(24).firstIndex(of: 61) else { continue }
            let key = String(decoding: value[..<separator], as: UTF8.self).lowercased()
            guard ["lyrics", "unsyncedlyrics", "syncedlyrics"].contains(key),
                  let text = String(data: value[(separator + 1)...], encoding: .utf8), let parsed = parseText(text) else { continue }
            if case .timed = parsed { return parsed }
            if plain == nil { plain = parsed }
        }
        return plain
    }

    private static func parseText(_ text: String) -> SongLyrics? {
        let clean = text.trimmingCharacters(in: CharacterSet(charactersIn: "\0\u{FEFF}").union(.whitespacesAndNewlines))
        guard clean.utf8.count <= textLimit, !clean.contains("\0") else { return nil }
        return SongLyrics.parse(clean)
    }

    private static func terminator(_ bytes: [UInt8], from start: Int, encoding: UInt8) -> (Int, Int)? {
        let width = (encoding == 1 || encoding == 2) ? 2 : 1
        var index = start
        while index <= bytes.count - width {
            if bytes[index] == 0 && (width == 1 || bytes[index + 1] == 0) { return (index, index + width) }
            index += width
        }
        return nil
    }

    private static func decode(_ bytes: ArraySlice<UInt8>, encoding: UInt8, bigEndian: Bool = false) -> String? {
        let format: String.Encoding
        switch encoding {
        case 0: format = .isoLatin1
        case 1:
            format = bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff]) ? .utf16 : (bigEndian ? .utf16BigEndian : .utf16LittleEndian)
        case 2: format = .utf16BigEndian
        case 3: format = .utf8
        default: return nil
        }
        return String(data: Data(bytes), encoding: format)
    }

    private static func integer(_ bytes: some Sequence<UInt8>) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }

    private static func synchsafe(_ bytes: some Sequence<UInt8>) -> Int? {
        var value = 0
        for byte in bytes {
            guard byte < 128 else { return nil }
            value = value << 7 | Int(byte)
        }
        return value
    }
}

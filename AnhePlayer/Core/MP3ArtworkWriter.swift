import CryptoKit
import Foundation

// 只改应用自己的 MP3 副本。复杂/损坏 ID3 保守拒绝，绝不转换音频或丢弃未知帧。
enum MP3ArtworkWriter {
    static let maximumFileBytes = 128 * 1024 * 1024
    private static let maximumTagBytes = 8 * 1024 * 1024
    private static let invalid = PlayerIssue("MP3 标签无法安全写入，原音频和独立封面保留。")

    struct Tag {
        let version: UInt8
        let offset: Int
        let body: Data
        let artwork: Data?
    }

    static func artwork(at url: URL) throws -> Data? { try readTag(at: url).artwork }

    static func readTag(at url: URL) throws -> Tag {
        let size = try fileSize(url)
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        let header = try reader.read(upToCount: 10) ?? Data()
        guard header.count == 10 else { throw invalid }
        if !header.starts(with: Data("ID3".utf8)) {
            guard isAudio(header) else { throw invalid }
            return Tag(version: 3, offset: 0, body: Data(), artwork: nil)
        }
        // unsynchronisation、扩展头、footer、旧 v2.2 等不猜测重写。
        guard [3, 4].contains(header[3]), header[4] == 0, header[5] == 0 else { throw invalid }
        let count = try decodeSize(Data(header[6..<10]), syncSafe: true)
        guard count <= maximumTagBytes, count + 10 < size else { throw invalid }
        let body = try reader.read(upToCount: count) ?? Data()
        guard body.count == count else { throw invalid }
        let prefix = try reader.read(upToCount: 4) ?? Data()
        guard isAudio(prefix) else { throw invalid }
        let image = try parseFrames(body, version: header[3])
        return Tag(version: header[3], offset: count + 10, body: body, artwork: image)
    }

    // 输出必须是不存在的同目录暂存文件；调用方负责音频校验与原子发布。
    static func prepare(at input: URL, jpeg: Data, to output: URL) throws -> Int64 {
        try Task.checkCancellation()
        guard input.deletingLastPathComponent() == output.deletingLastPathComponent(),
              !FileManager.default.fileExists(atPath: output.path), jpeg.starts(with: [0xff, 0xd8]),
              jpeg.count <= 2 * 1024 * 1024, SongArtworkImage.source(jpeg, maxDimension: 640) != nil else { throw invalid }
        let originalSize = try fileSize(input), tag = try readTag(at: input)
        guard tag.artwork == nil else { throw invalid }
        var payload = Data([0])
        payload.append(Data("image/jpeg".utf8)); payload.append(contentsOf: [0, 3, 0]); payload.append(jpeg)
        var frame = Data("APIC".utf8)
        frame.append(encodeSize(payload.count, syncSafe: tag.version == 4))
        frame.append(contentsOf: [0, 0]); frame.append(payload)
        // 原帧（含未知帧、标志和 padding）逐字节保留，新帧置前。
        let body = frame + tag.body
        let finalSize = originalSize - tag.offset + body.count + 10
        guard body.count <= maximumTagBytes, finalSize <= maximumFileBytes else { throw invalid }
        let header = Data("ID3".utf8) + Data([tag.version, 0, 0]) + encodeSize(body.count, syncSafe: true)
        try (header + body).write(to: output, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: output) } }
        let reader = try FileHandle(forReadingFrom: input), writer = try FileHandle(forWritingTo: output)
        defer { try? reader.close(); try? writer.close() }
        try reader.seek(toOffset: UInt64(tag.offset)); try writer.seekToEnd()
        var originalHash = SHA256(), copied = 0
        while let bytes = try reader.read(upToCount: 64 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            copied += bytes.count
            guard copied <= originalSize - tag.offset else { throw invalid }
            originalHash.update(data: bytes)
            try writer.write(contentsOf: bytes)
        }
        try writer.synchronize()
        guard copied == originalSize - tag.offset, try fileSize(input) == originalSize,
              try fileSize(output) == finalSize else { throw invalid }
        let verified = try readTag(at: output)
        guard verified.artwork == jpeg, verified.body == body,
              try hashAudio(at: output, offset: verified.offset) == Data(originalHash.finalize()) else { throw invalid }
        try Task.checkCancellation()
        keep = true
        return Int64(finalSize)
    }

    private static func fileSize(_ url: URL) throws -> Int {
        // URL 会缓存资源属性；暂存替换后必须重新 stat，不能拿旧大小验证新 APIC。
        var current = url
        current.removeAllCachedResourceValues()
        let info = try current.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
              (10...maximumFileBytes).contains(size) else { throw invalid }
        return size
    }

    private static func isAudio(_ bytes: Data) -> Bool {
        guard bytes.count >= 4 else { return false }
        return bytes[0] == 0xff && bytes[1] & 0xe0 == 0xe0 && bytes[1] & 0x18 != 0x08
            && bytes[1] & 0x06 != 0 && bytes[2] & 0xf0 != 0xf0 && bytes[2] & 0x0c != 0x0c
    }

    private static func decodeSize(_ bytes: Data, syncSafe: Bool) throws -> Int {
        guard bytes.count == 4, !syncSafe || bytes.allSatisfy({ $0 < 128 }) else { throw invalid }
        return bytes.reduce(0) { ($0 << (syncSafe ? 7 : 8)) | Int($1) }
    }

    static func encodeSize(_ value: Int, syncSafe: Bool) -> Data {
        let shift = syncSafe ? 7 : 8, mask = syncSafe ? 127 : 255
        return Data((0..<4).reversed().map { UInt8((value >> ($0 * shift)) & mask) })
    }

    private static func parseFrames(_ body: Data, version: UInt8) throws -> Data? {
        var cursor = 0, frames = 0, front: Data?, other: Data?
        while cursor < body.count {
            if body[cursor] == 0 {
                guard body[cursor...].allSatisfy({ $0 == 0 }) else { throw invalid }
                break
            }
            frames += 1
            guard frames <= 4096, body.count - cursor >= 10 else { throw invalid }
            let id = Data(body[cursor..<cursor + 4])
            guard id.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else { throw invalid }
            let size = try decodeSize(Data(body[cursor + 4..<cursor + 8]), syncSafe: version == 4)
            guard size > 0, size <= body.count - cursor - 10 else { throw invalid }
            if id == Data("APIC".utf8), body[cursor + 8] == 0, body[cursor + 9] == 0,
               let (kind, image) = picture(Data(body[cursor + 10..<cursor + 10 + size])) {
                if kind == 3 { front = front ?? image } else { other = other ?? image }
            }
            cursor += size + 10
        }
        return front ?? other
    }

    private static func picture(_ data: Data) -> (UInt8, Data)? {
        guard data.count > 5, data[0] <= 3, let mimeEnd = data[1...].firstIndex(of: 0),
              mimeEnd + 2 < data.count else { return nil }
        guard let mime = String(data: data[1..<mimeEnd], encoding: .ascii),
              ["image/jpeg", "image/png"].contains(mime) else { return nil }
        let kind = data[mimeEnd + 1], start = mimeEnd + 2
        let end: Int
        if data[0] == 1 || data[0] == 2 {
            var cursor = start
            while cursor + 1 < data.count && !(data[cursor] == 0 && data[cursor + 1] == 0) { cursor += 2 }
            guard cursor + 1 < data.count else { return nil }
            end = cursor + 2
        } else {
            guard let terminator = data[start...].firstIndex(of: 0) else { return nil }
            end = terminator + 1
        }
        let image = Data(data[end...])
        guard SongArtworkImage.source(image, maxDimension: 4096) != nil else { return nil }
        return (kind, image)
    }

    private static func hashAudio(at url: URL, offset: Int) throws -> Data {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        try reader.seek(toOffset: UInt64(offset))
        var hash = SHA256()
        while let data = try reader.read(upToCount: 64 * 1024), !data.isEmpty {
            try Task.checkCancellation(); hash.update(data: data)
        }
        return Data(hash.finalize())
    }
}

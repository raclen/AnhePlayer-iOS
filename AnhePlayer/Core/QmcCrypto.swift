import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - QMC 流式解密器（纯内存，不落盘、不输出日志）

protocol QmcStreamCipher: Sendable {
    func decrypt(_ buffer: inout [UInt8], startOffset: Int64)
}

extension QmcStreamCipher {
    func decryptData(_ data: Data, startOffset: Int64) -> Data {
        guard !data.isEmpty else { return data }
        var bytes = [UInt8](data)
        decrypt(&bytes, startOffset: startOffset)
        return Data(bytes)
    }
}

/// 与安卓端一致的 128 字节表按偏移流式异或基元。
enum QmcTable128 {
    static let offsetBoundary: Int64 = 0x7FFF

    static func transform(_ table: [UInt8], buffer: inout [UInt8], startOffset: Int64) {
        guard !buffer.isEmpty, startOffset >= 0 else { return }
        var pos = startOffset
        for i in 0..<buffer.count {
            let mapped = pos > offsetBoundary ? pos % offsetBoundary : pos
            let mask = table[Int(mapped & 0x7F)]
            buffer[i] ^= mask
            pos += 1
        }
    }
}

/// QMCv1 静态表解密（.qmc0 / .qmc3 / .qmcflac / .qmcogg 等）。
final class QmcStaticCipher: QmcStreamCipher, @unchecked Sendable {
    static let shared = QmcStaticCipher()

    // 与安卓端 QmcStaticCipher.STATIC_KEY 完全一致，数学上等价于旧版 256 字节 staticCipherBox。
    private static let staticKey: [UInt8] = [
        0xC3, 0x4A, 0xD6, 0xCA, 0x90, 0x67, 0xF7, 0x52,
        0xD8, 0xA1, 0x66, 0x62, 0x9F, 0x5B, 0x09, 0x00,
        0xC3, 0x5E, 0x95, 0x23, 0x9F, 0x13, 0x11, 0x7E,
        0xD8, 0x92, 0x3F, 0xBC, 0x90, 0xBB, 0x74, 0x0E,
        0xC3, 0x47, 0x74, 0x3D, 0x90, 0xAA, 0x3F, 0x51,
        0xD8, 0xF4, 0x11, 0x84, 0x9F, 0xDE, 0x95, 0x1D,
        0xC3, 0xC6, 0x09, 0xD5, 0x9F, 0xFA, 0x66, 0xF9,
        0xD8, 0xF0, 0xF7, 0xA0, 0x90, 0xA1, 0xD6, 0xF3,
        0xC3, 0xF3, 0xD6, 0xA1, 0x90, 0xA0, 0xF7, 0xF0,
        0xD8, 0xF9, 0x66, 0xFA, 0x9F, 0xD5, 0x09, 0xC6,
        0xC3, 0x1D, 0x95, 0xDE, 0x9F, 0x84, 0x11, 0xF4,
        0xD8, 0x51, 0x3F, 0xAA, 0x90, 0x3D, 0x74, 0x47,
        0xC3, 0x0E, 0x74, 0xBB, 0x90, 0xBC, 0x3F, 0x92,
        0xD8, 0x7E, 0x11, 0x13, 0x9F, 0x23, 0x95, 0x5E,
        0xC3, 0x00, 0x09, 0x5B, 0x9F, 0x62, 0x66, 0xA1,
        0xD8, 0x52, 0xF7, 0x67, 0x90, 0xCA, 0xD6, 0x4A
    ]

    private init() {}

    func decrypt(_ buffer: inout [UInt8], startOffset: Int64) {
        QmcTable128.transform(Self.staticKey, buffer: &buffer, startOffset: startOffset)
    }
}

/// QMCv2 Map 映射流密码（派生密钥长度 1...300）。
final class QmcMapCipher: QmcStreamCipher, @unchecked Sendable {
    private let table: [UInt8]

    init?(derivedKey: [UInt8]) {
        guard !derivedKey.isEmpty else { return nil }
        table = Self.compressKey(derivedKey)
    }

    static func compressKey(_ key: [UInt8]) -> [UInt8] {
        let n = key.count
        var compressed = [UInt8](repeating: 0, count: 128)
        for i in 0..<128 {
            let idx = (i * i + 71214) % n
            let k = Int(key[idx])
            let shift = (idx + 4) & 7
            compressed[i] = UInt8(((k << shift) | (k >> shift)) & 0xFF)
        }
        return compressed
    }

    func decrypt(_ buffer: inout [UInt8], startOffset: Int64) {
        QmcTable128.transform(table, buffer: &buffer, startOffset: startOffset)
    }
}

/// QMCv2 RC4 分段流密码（派生密钥长度 > 300）。
final class QmcRc4Cipher: QmcStreamCipher, @unchecked Sendable {
    static let firstSegmentSize: Int64 = 0x80
    static let segmentSize: Int64 = 0x1400
    private static let maxSkipSize = 0x200
    private static let keyStreamCacheSize = Int(segmentSize) + maxSkipSize

    private let key: [UInt8]
    private let hashBase: UInt32
    private let keyStream: [UInt8]

    init?(derivedKey: [UInt8]) {
        guard derivedKey.count > 300 else { return nil }
        key = derivedKey
        hashBase = Self.computeHash(derivedKey)
        keyStream = Self.buildKeyStream(derivedKey)
    }

    static func computeHash(_ key: [UInt8]) -> UInt32 {
        var h: UInt32 = 1
        for byte in key where byte != 0 {
            let next = h &* UInt32(byte)
            if next == 0 || next <= h { break }
            h = next
        }
        return h
    }

    static func segmentKey(id: Int64, seed: Int, hash: Double) -> Int64 {
        guard seed != 0 else { return 0 }
        let denom = Double(id + 1) * Double(seed)
        return Int64((hash / denom * 100.0).rounded(.down))
    }

    private static func buildKeyStream(_ key: [UInt8]) -> [UInt8] {
        let n = key.count
        var s = (0..<n).map { $0 & 0xFF }
        var j = 0
        for i in 0..<n {
            j = (j + s[i] + Int(key[i])) % n
            s.swapAt(i, j)
        }
        var stream = [UInt8](repeating: 0, count: keyStreamCacheSize)
        var x = 0
        j = 0
        for k in 0..<keyStreamCacheSize {
            x = (x + 1) % n
            j = (j + s[x]) % n
            s.swapAt(x, j)
            stream[k] = UInt8(s[(s[x] + s[j]) % n] & 0xFF)
        }
        return stream
    }

    private func segmentSkip(id: Int64) -> Int {
        let n = key.count
        let seed = Int(key[Int(id % Int64(n))])
        let value = Self.segmentKey(id: id, seed: seed, hash: Double(hashBase))
        return Int(value & 0x1FF)
    }

    func decrypt(_ buffer: inout [UInt8], startOffset: Int64) {
        let total = buffer.count
        guard total > 0, startOffset >= 0 else { return }
        var pos = 0
        var offset = startOffset
        let n = Int64(key.count)
        let hash = Double(hashBase)

        // 首段 [0, 128) 使用独立的单字节分段映射。
        if offset < Self.firstSegmentSize {
            let take = Int(min(Int64(total), Self.firstSegmentSize - offset))
            for i in 0..<take {
                let current = offset + Int64(i)
                let seed = Int(key[Int(current % n)])
                let index = Self.segmentKey(id: current, seed: seed, hash: hash) % n
                buffer[i] ^= key[Int(index)]
            }
            pos = take
            offset += Int64(take)
        }

        // 后续每 5120 字节（0x1400）一段，从预计算密钥流按段跳过偏移异或。
        while pos < total {
            let segmentID = offset / Self.segmentSize
            let blockOffset = Int(offset % Self.segmentSize)
            let take = min(total - pos, Int(Self.segmentSize) - blockOffset)
            let skip = segmentSkip(id: segmentID)
            let streamStart = skip + blockOffset
            for i in 0..<take {
                buffer[pos + i] ^= keyStream[streamStart + i]
            }
            pos += take
            offset += Int64(take)
        }
    }
}

// MARK: - EKey 密钥派生（V1 & EncV2 + TC-TEA + Base64）

enum QmcKeyDeriver {
    private static let encV2Prefix = Array("QQMusic EncV2,Key:".utf8)
    private static let encV2Key1: [UInt8] = [
        0x33, 0x38, 0x36, 0x5A, 0x4A, 0x59, 0x21, 0x40,
        0x23, 0x2A, 0x24, 0x25, 0x5E, 0x26, 0x29, 0x28
    ]
    private static let encV2Key2: [UInt8] = [
        0x2A, 0x2A, 0x23, 0x21, 0x28, 0x23, 0x24, 0x25,
        0x26, 0x5E, 0x61, 0x31, 0x63, 0x5A, 0x2C, 0x54
    ]

    static func createCipher(ekey: String) -> (any QmcStreamCipher)? {
        guard let derived = derive(ekey: ekey) else { return nil }
        return derived.count > 300 ? QmcRc4Cipher(derivedKey: derived) : QmcMapCipher(derivedKey: derived)
    }

    static func derive(ekey: String) -> [UInt8]? {
        var trimmed = ekey.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("\0") { trimmed.removeLast() }
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096 else { return nil }
        guard let raw = QmcBase64.decode(trimmed), raw.count >= 16 else { return nil }
        if raw.count >= encV2Prefix.count, Array(raw.prefix(encV2Prefix.count)) == encV2Prefix {
            guard let inner = deriveV2(Array(raw.dropFirst(encV2Prefix.count))), inner.count >= 16 else { return nil }
            return deriveV1(inner)
        }
        return deriveV1(raw)
    }

    private static func deriveV2(_ payload: [UInt8]) -> [UInt8]? {
        guard let stage1 = QmcTcTea.decryptCBC(payload, key: encV2Key1),
              let stage2 = QmcTcTea.decryptCBC(stage1, key: encV2Key2) else { return nil }
        let trimmed = stage2.prefix(while: { $0 != 0 })
        guard let text = String(bytes: trimmed, encoding: .utf8),
              let inner = QmcBase64.decode(text) else { return nil }
        return inner
    }

    private static func deriveV1(_ raw: [UInt8]) -> [UInt8]? {
        guard raw.count >= 16 else { return nil }
        let simpleKey = simpleMakeKey(seed: 106, length: 8)
        var teaKey = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            teaKey[i * 2] = simpleKey[i]
            teaKey[i * 2 + 1] = raw[i]
        }
        guard let decrypted = QmcTcTea.decryptCBC(Array(raw.dropFirst(8)), key: teaKey) else { return nil }
        var result = [UInt8]()
        result.reserveCapacity(8 + decrypted.count)
        result.append(contentsOf: raw.prefix(8))
        result.append(contentsOf: decrypted)
        return result.isEmpty ? nil : result
    }

    // 使用 32 位 Float 的 tanf 与单精度舍入，与官方和安卓端的 simpleMakeKey(106, 8) 保持一致。
    static func simpleMakeKey(seed: Int, length: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: length)
        let base = Float(seed)
        for i in 0..<length {
            let angle = base + Float(i) * Float(0.1)
            let scaled = abs(tanf(angle)) * Float(100.0)
            if scaled <= 0 {
                result[i] = 0
            } else if scaled >= 255 {
                result[i] = 255
            } else {
                result[i] = UInt8(Int(scaled))
            }
        }
        return result
    }
}

enum QmcTcTea {
    private static let delta: UInt32 = 0x9E3779B9
    private static let rounds = 16

    static func decryptCBC(_ cipher: [UInt8], key: [UInt8]) -> [UInt8]? {
        guard cipher.count >= 16, cipher.count % 8 == 0, key.count == 16 else { return nil }
        let k0 = readBE32(key, 0)
        let k1 = readBE32(key, 4)
        let k2 = readBE32(key, 8)
        let k3 = readBE32(key, 12)

        func decryptBlock(_ hi: UInt32, _ lo: UInt32) -> (UInt32, UInt32) {
            var v0 = hi
            var v1 = lo
            var sum = delta &* UInt32(rounds)
            for _ in 0..<rounds {
                v1 = v1 &- (((v0 << 4) &+ k2) ^ (v0 &+ sum) ^ ((v0 >> 5) &+ k3))
                v0 = v0 &- (((v1 << 4) &+ k0) ^ (v1 &+ sum) ^ ((v1 >> 5) &+ k1))
                sum = sum &- delta
            }
            return (v0, v1)
        }

        var output = [UInt8](repeating: 0, count: cipher.count)
        var iv1High: UInt32 = 0, iv1Low: UInt32 = 0
        var iv2High: UInt32 = 0, iv2Low: UInt32 = 0

        var offset = 0
        while offset < cipher.count {
            let blockHigh = readBE32(cipher, offset)
            let blockLow = readBE32(cipher, offset + 4)
            let inputHigh = blockHigh ^ iv2High
            let inputLow = blockLow ^ iv2Low
            let (decHigh, decLow) = decryptBlock(inputHigh, inputLow)
            writeBE32(decHigh ^ iv1High, into: &output, offset: offset)
            writeBE32(decLow ^ iv1Low, into: &output, offset: offset + 4)
            iv1High = blockHigh
            iv1Low = blockLow
            iv2High = decHigh
            iv2Low = decLow
            offset += 8
        }

        let padding = Int(output[0] & 0x07)
        let start = 1 + padding + 2
        let end = output.count - 7
        guard start <= end else { return nil }
        var zeroCheck: UInt8 = 0
        for i in end..<output.count { zeroCheck |= output[i] }
        guard zeroCheck == 0 else { return nil }
        return Array(output[start..<end])
    }

    private static func readBE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) |
        (UInt32(bytes[offset + 1]) << 16) |
        (UInt32(bytes[offset + 2]) << 8) |
        UInt32(bytes[offset + 3])
    }

    private static func writeBE32(_ value: UInt32, into bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8((value >> 24) & 0xFF)
        bytes[offset + 1] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 3] = UInt8(value & 0xFF)
    }
}

/// 兼容标准与 URL-safe 字符表、自动跳过空白及可选 '=' 填充的宽松 Base64 解码器。
enum QmcBase64 {
    private static let decodeTable: [Int8] = {
        var table = [Int8](repeating: -1, count: 128)
        for (index, ch) in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8.enumerated() { table[Int(ch)] = Int8(index) }
        for (index, ch) in "abcdefghijklmnopqrstuvwxyz".utf8.enumerated() { table[Int(ch)] = Int8(index + 26) }
        for (index, ch) in "0123456789".utf8.enumerated() { table[Int(ch)] = Int8(index + 52) }
        table[Int(UInt8(ascii: "+"))] = 62
        table[Int(UInt8(ascii: "-"))] = 62
        table[Int(UInt8(ascii: "/"))] = 63
        table[Int(UInt8(ascii: "_"))] = 63
        return table
    }()

    static func decode(_ input: String) -> [UInt8]? {
        var output = [UInt8]()
        output.reserveCapacity((input.utf8.count * 3) / 4 + 3)
        var acc = 0
        var bits = 0
        var seenPadding = false
        for byte in input.utf8 {
            if byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { continue }
            if byte == UInt8(ascii: "=") {
                seenPadding = true
                continue
            }
            if seenPadding { return nil }
            guard byte < 128 else { return nil }
            let value = decodeTable[Int(byte)]
            guard value >= 0 else { return nil }
            acc = ((acc << 6) | Int(value)) & 0xFFFF
            bits += 6
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((acc >> bits) & 0xFF))
            }
        }
        return output
    }
}

// MARK: - 格式检测、URL 元数据抽取与尾部解析

struct QmcStreamMetadata: Equatable, Sendable {
    let normalizedUrl: String
    let ekey: String?
    let isQmcPath: Bool
    let isQmc1: Bool
    let isQmc2: Bool
    let targetExtension: String?
}

enum QmcFormatDetector {
    static let qmc2Targets: [(String, String)] = [
        ("mflac", "flac"), ("mflac0", "flac"), ("mgg", "ogg"), ("mgg0", "ogg"),
        ("mgg1", "ogg"), ("mggl", "ogg"), ("mmp4", "m4a"), ("mmp3", "mp3")
    ]

    static let qmc1Targets: [(String, String)] = [
        ("qmcflac", "flac"), ("qmcogg", "ogg"), ("qmc0", "mp3"), ("qmc2", "ogg"),
        ("qmc3", "mp3"), ("qmc4", "ogg"), ("qmc6", "ogg"), ("qmc8", "ogg")
    ]

    static func lowerPath(of rawUrl: String) -> String {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://"), let components = URLComponents(string: trimmed) {
            return components.percentEncodedPath.lowercased()
        }
        var path = trimmed
        if let hash = path.firstIndex(of: "#") { path = String(path[..<hash]) }
        if let query = path.firstIndex(of: "?") { path = String(path[..<query]) }
        return path.lowercased()
    }

    static func pathExtension(of rawUrl: String) -> String {
        let path = lowerPath(of: rawUrl)
        let lastSegment = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = lastSegment.lastIndex(of: ".") else { return "" }
        return String(lastSegment[lastSegment.index(after: dot)...])
    }

    static func isQmc1Extension(_ ext: String) -> Bool { qmc1Targets.contains { $0.0 == ext.lowercased() } }
    static func isQmc2Extension(_ ext: String) -> Bool { qmc2Targets.contains { $0.0 == ext.lowercased() } }
    static func isQmc1Path(_ rawUrl: String) -> Bool { isQmc1Extension(pathExtension(of: rawUrl)) }
    static func isQmc2Path(_ rawUrl: String) -> Bool { isQmc2Extension(pathExtension(of: rawUrl)) }
    static func isQmcPath(_ rawUrl: String) -> Bool { isQmc1Path(rawUrl) || isQmc2Path(rawUrl) }

    static func targetExtension(for rawUrl: String) -> String? {
        let ext = pathExtension(of: rawUrl)
        if let hit = qmc2Targets.first(where: { $0.0 == ext }) { return hit.1 }
        if let hit = qmc1Targets.first(where: { $0.0 == ext }) { return hit.1 }
        return nil
    }

    static func utTypeIdentifier(forTargetExtension ext: String?) -> String {
        switch ext?.lowercased() {
        case "flac": return "org.xiph.flac"
        case "ogg": return "org.xiph.ogg"
        case "m4a", "mp4": return "public.mpeg-4-audio"
        case "mp3": return "public.mp3"
        case "wav": return "com.microsoft.waveform-audio"
        default: return "public.mp3"
        }
    }

    private static func keyFromParams(_ block: String) -> String? {
        guard !block.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        for pair in block.split(separator: "&", omittingEmptySubsequences: false) {
            guard let eq = pair.firstIndex(of: "="), eq > pair.startIndex else { continue }
            let name = pair[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            guard name == "ekey" || name == "key" || name == "ek" else { continue }
            let raw = pair[pair.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty else { continue }
            // 只做百分号解码，保留标准 Base64 中合法的 '+' 字符。
            let decoded = (String(raw).removingPercentEncoding ?? String(raw))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !decoded.isEmpty { return decoded }
        }
        return nil
    }

    static func extractStreamMetadata(rawUrl: String, explicitEkey: String? = nil) -> QmcStreamMetadata {
        var cleanUrl = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        var ekey = explicitEkey?.trimmingCharacters(in: .whitespacesAndNewlines)
        if ekey?.isEmpty == true { ekey = nil }

        if let hashIndex = cleanUrl.firstIndex(of: "#") {
            let fragment = String(cleanUrl[cleanUrl.index(after: hashIndex)...])
            if let fragmentKey = keyFromParams(fragment) {
                if ekey == nil { ekey = fragmentKey }
                cleanUrl = String(cleanUrl[..<hashIndex])
            }
        }


        if ekey == nil, isQmc2Path(cleanUrl), let queryStart = cleanUrl.firstIndex(of: "?") {
            let afterQuery = cleanUrl[cleanUrl.index(after: queryStart)...]
            let queryEnd = afterQuery.firstIndex(of: "#") ?? afterQuery.endIndex
            let query = String(afterQuery[..<queryEnd])
            ekey = keyFromParams(query)
        }

        let is1 = isQmc1Path(cleanUrl)
        let is2 = isQmc2Path(cleanUrl)
        return QmcStreamMetadata(
            normalizedUrl: cleanUrl,
            ekey: ekey,
            isQmcPath: is1 || is2,
            isQmc1: is1,
            isQmc2: is2,
            targetExtension: targetExtension(for: cleanUrl)
        )
    }
}

enum QmcAudioMagic {
    static func detectPlainFormat(_ bytes: [UInt8]) -> String? {
        guard bytes.count >= 4 else { return nil }
        if bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 { return "flac" }
        if bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 { return "mp3" }
        if bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0 { return "mp3" }
        if bytes[0] == 0x4F, bytes[1] == 0x67, bytes[2] == 0x67, bytes[3] == 0x53 { return "ogg" }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45 { return "wav" }
        if bytes.count >= 8,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 { return "m4a" }
        return nil
    }

    static func hasPlainAudioHeader(_ bytes: [UInt8]) -> Bool {
        detectPlainFormat(bytes) != nil
    }
}

struct QmcFooterMetadata: Equatable, Sendable {
    let audioLength: Int64
    let embeddedEkey: String?
}

enum QmcFooterParser {
    private static let musicExMagic: [UInt8] = Array("musicex\0".utf8)
    private static let sTagMagic: [UInt8] = Array("STag".utf8)
    private static let qTagMagic: [UInt8] = Array("QTag".utf8)
    private static let musicExTailSize: Int64 = 192

    static func parse(fileURL: URL) -> QmcFooterMetadata? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0 else { return nil }
        return parse(fileHandle: handle, fileSize: size)
    }

    static func parse(fileHandle: FileHandle, fileSize: Int64) -> QmcFooterMetadata {
        let fallback = QmcFooterMetadata(audioLength: fileSize, embeddedEkey: nil)
        guard fileSize >= 8 else { return fallback }

        // 1. 末尾 8 字节为 musicex\0（QQ 音乐新版客户端附加元数据尾）。
        if fileSize > musicExTailSize,
           let tail8 = readBytes(fileHandle, offset: fileSize - 8, count: 8), tail8 == musicExMagic {
            let dataSize = readBytes(fileHandle, offset: fileSize - 16, count: 4).map { Int64(readLE32($0, 0)) } ?? 0
            let footerSize = (dataSize >= 16 && dataSize < fileSize) ? dataSize : musicExTailSize
            return QmcFooterMetadata(audioLength: fileSize - footerSize, embeddedEkey: nil)
        }

        // 2. 末尾 4 字节为 STag / QTag：[payload][4 字节 BE 长度][4 字节魔数]。
        guard let tail8 = readBytes(fileHandle, offset: fileSize - 8, count: 8) else { return fallback }
        let magic = Array(tail8[4..<8])
        let payloadLen = Int64(readBE32(tail8, 0))
        let totalFooter = payloadLen + 8
        guard payloadLen >= 0, payloadLen <= 65_536, totalFooter >= 8, totalFooter < fileSize else { return fallback }

        if magic == sTagMagic {
            return QmcFooterMetadata(audioLength: fileSize - totalFooter, embeddedEkey: nil)
        }
        if magic == qTagMagic {
            let payload: [UInt8]?
            if payloadLen > 0 {
                payload = readBytes(fileHandle, offset: fileSize - totalFooter, count: Int(payloadLen))
            } else {
                payload = []
            }
            guard let payload else { return fallback }
            let rawText = String(bytes: payload, encoding: .utf8) ?? ""
            let firstField = rawText.split(separator: ",", maxSplits: 1).first
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let ekey = (firstField?.isEmpty == false) ? firstField : nil
            return QmcFooterMetadata(audioLength: fileSize - totalFooter, embeddedEkey: ekey)
        }
        return fallback
    }

    private static func readBytes(_ handle: FileHandle, offset: Int64, count: Int) -> [UInt8]? {
        guard offset >= 0, count > 0 else { return nil }
        do {
            try handle.seek(toOffset: UInt64(offset))
            guard let data = try handle.read(upToCount: count), data.count == count else { return nil }
            return [UInt8](data)
        } catch { return nil }
    }

    private static func readBE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16) |
        (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    private static func readLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8) |
        (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
    }
}

// MARK: - 进程内有界 LRU + TTL 密钥缓存（不保存 ekey 原文、不落盘）

final class QmcMemoryKeyStore: @unchecked Sendable {
    static let shared = QmcMemoryKeyStore()

    private struct Entry {
        let cipher: any QmcStreamCipher
        var expiresAt: TimeInterval
        var touchOrder: UInt64
    }

    private let lock = NSLock()
    private let maxEntries: Int
    private let ttlSeconds: TimeInterval
    private let now: () -> TimeInterval
    private var entries: [String: Entry] = [:]
    private var counter: UInt64 = 0

    init(maxEntries: Int = 128, ttlSeconds: TimeInterval = 3600,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.maxEntries = max(1, maxEntries)
        self.ttlSeconds = max(1, ttlSeconds)
        self.now = now
    }

    @discardableResult
    func register(url: String, ekey: String) -> (any QmcStreamCipher)? {
        guard let cipher = QmcKeyDeriver.createCipher(ekey: ekey) else { return nil }
        registerCipher(url: url, cipher: cipher)
        return cipher
    }

    func registerCipher(url: String, cipher: any QmcStreamCipher) {
        let key = Self.cacheKey(for: url)
        guard !key.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let current = now()
        pruneExpiredLocked(at: current)
        counter &+= 1
        entries[key] = Entry(cipher: cipher, expiresAt: current + ttlSeconds, touchOrder: counter)
        while entries.count > maxEntries {
            if let oldest = entries.min(by: { $0.value.touchOrder < $1.value.touchOrder })?.key {
                entries.removeValue(forKey: oldest)
            } else { break }
        }
    }

    func findCipher(for url: String) -> (any QmcStreamCipher)? {
        let key = Self.cacheKey(for: url)
        guard !key.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let current = now()
        pruneExpiredLocked(at: current)
        guard var hit = entries[key] else { return nil }
        counter &+= 1
        hit.touchOrder = counter
        hit.expiresAt = current + ttlSeconds
        entries[key] = hit
        return hit.cipher
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }

    private func pruneExpiredLocked(at current: TimeInterval) {
        entries = entries.filter { $0.value.expiresAt > current }
    }

    private static func cacheKey(for rawUrl: String) -> String {
        let normalized = QmcFormatDetector.extractStreamMetadata(rawUrl: rawUrl).normalizedUrl
        // 缓存键不保留 ekey/key/ek 原文；真实播放地址仍由调用方原样持有。
        guard var parts = URLComponents(string: normalized), let query = parts.percentEncodedQuery, !query.isEmpty else { return normalized }
        var removed = false
        let kept = query.split(separator: "&", omittingEmptySubsequences: false).filter { pair in
            let rawName = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let name = (rawName.removingPercentEncoding ?? rawName).lowercased()
            if ["ekey", "key", "ek"].contains(name) { removed = true; return false }
            return true
        }
        guard removed else { return normalized }
        parts.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        return parts.url?.absoluteString ?? normalized
    }
}

// MARK: - 下载暂存文件解密器

enum QmcDownloadDecryptor {
    struct Output: Equatable, Sendable {
        let decrypted: Bool
        let detectedFormat: String
        let byteCount: Int64
    }

    static func decryptFileIfNeeded(source: URL, destination: URL, sourceUrl: String,
                                    explicitCipher: (any QmcStreamCipher)? = nil,
                                    keyStore: QmcMemoryKeyStore = .shared) throws -> Output {
        let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize >= 12 else { throw PlayerIssue("音频文件过小或已损坏。") }

        let meta = QmcFormatDetector.extractStreamMetadata(rawUrl: sourceUrl)
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let footer = QmcFooterParser.parse(fileHandle: reader, fileSize: fileSize)
        let audioLength = footer.audioLength
        guard audioLength >= 12 else { throw PlayerIssue("加密音频内容无效。") }
        // 尾部解析会移动文件指针，读取头部前必须先回到文件起始。
        try reader.seek(toOffset: 0)
        guard let headData = try reader.read(upToCount: 16), headData.count >= 12 else {
            throw PlayerIssue("无法读取音频文件头。")
        }
        let headBytes = [UInt8](headData)

        let cipher: (any QmcStreamCipher)? = {
            if let explicitCipher { return explicitCipher }
            if let cached = keyStore.findCipher(for: meta.normalizedUrl) { return cached }
            if let embedded = footer.embeddedEkey, let created = QmcKeyDeriver.createCipher(ekey: embedded) { return created }
            if meta.isQmc1 { return QmcStaticCipher.shared }
            return nil
        }()

        let rawLooksAudio = QmcAudioMagic.detectPlainFormat(headBytes) != nil
        // 若上游已经直接返回标准明文音频，则旁路解密直接复制。
        if cipher == nil {
            if let rawFormat = QmcAudioMagic.detectPlainFormat(headBytes) {
                try FileManager.default.copyItem(at: source, to: destination)
                return Output(decrypted: false, detectedFormat: rawFormat, byteCount: fileSize)
            }
            throw PlayerIssue("检测到 QMC 加密音频但缺少有效解密密钥，无法保存。")
        }
        guard let cipher else { throw PlayerIssue("加密音频内容无效。") }

        var testHead = headBytes
        cipher.decrypt(&testHead, startOffset: 0)
        let decryptedFormat = QmcAudioMagic.detectPlainFormat(testHead)
        if decryptedFormat == nil, rawLooksAudio {
            try FileManager.default.copyItem(at: source, to: destination)
            let rawFormat = QmcAudioMagic.detectPlainFormat(headBytes) ?? "mp3"
            return Output(decrypted: false, detectedFormat: rawFormat, byteCount: fileSize)
        }
        guard let decryptedFormat else {
            throw PlayerIssue("QMC 音频解密校验失败，密钥可能不匹配或文件不受支持。")
        }

        let fm = FileManager.default
        guard fm.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
        #endif
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }

        try reader.seek(toOffset: 0)
        let chunkSize = 64 * 1024
        var offset: Int64 = 0
        while offset < audioLength {
            try Task.checkCancellation()
            let want = Int(min(Int64(chunkSize), audioLength - offset))
            guard let chunk = try reader.read(upToCount: want), !chunk.isEmpty else { break }
            var bytes = [UInt8](chunk)
            cipher.decrypt(&bytes, startOffset: offset)
            try writer.write(contentsOf: Data(bytes))
            offset += Int64(bytes.count)
        }
        try writer.synchronize()
        guard offset == audioLength else { throw PlayerIssue("QMC 音频解密未完整写入。") }
        return Output(decrypted: true, detectedFormat: decryptedFormat, byteCount: offset)
    }
}

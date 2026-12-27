import Foundation

// 非 UI 协议 smoke：验证 QMC 密码、ekey 派生、尾部解析、内存密钥表与下载暂存解密。
enum QmcCryptoSmoke {
    private static func hexBytes(_ text: String) -> [UInt8] {
        let chars = Array(text)
        precondition(chars.count % 2 == 0, "十六进制向量长度无效")
        var result: [UInt8] = []
        result.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            let pair = String(chars[index..<(index + 2)])
            result.append(UInt8(pair, radix: 16) ?? 0)
            index += 2
        }
        return result
    }

    private static func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16) |
        (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    private static func keyWords(_ key: [UInt8]) -> [UInt32] {
        (0..<4).map { readU32(key, $0 * 4) }
    }

    private static func encryptBlock(_ high: UInt32, _ low: UInt32, _ k: [UInt32]) -> (UInt32, UInt32) {
        var v0 = high, v1 = low
        var sum: UInt32 = 0
        let delta: UInt32 = 0x9E3779B9
        for _ in 0..<16 {
            sum = sum &+ delta
            let t0 = (((v1 << 4) &+ k[0]) ^ (v1 &+ sum) ^ ((v1 >> 5) &+ k[1]))
            v0 = v0 &+ t0
            let t1 = (((v0 << 4) &+ k[2]) ^ (v0 &+ sum) ^ ((v0 >> 5) &+ k[3]))
            v1 = v1 &+ t1
        }
        return (v0, v1)
    }

    private static func tcTeaEncrypt(_ plain: [UInt8], key: [UInt8]) -> [UInt8] {
        let salt: [UInt8] = [0xA5, 0x6E, 0x35, 0xBC, 0x7C, 0x31, 0x04, 0x55, 0xA0, 0xBF]
        let padLen = (8 - ((plain.count + 10) & 7)) & 7
        let total = plain.count + 10 + padLen
        let headerLen = 1 + padLen + 2
        var buf = [UInt8](repeating: 0, count: total)
        for i in 0..<headerLen { buf[i] = salt[i] }
        buf[0] = (buf[0] & 0xF8) | UInt8(padLen)
        let copyLen = min(16 - headerLen, plain.count)
        for i in 0..<copyLen { buf[headerLen + i] = plain[i] }
        for i in copyLen..<plain.count { buf[16 + (i - copyLen)] = plain[i] }

        let k = keyWords(key)
        var out = [UInt8](repeating: 0, count: total)
        var iv1High: UInt32 = 0, iv1Low: UInt32 = 0, iv2High: UInt32 = 0, iv2Low: UInt32 = 0
        var pos = 0
        while pos < total {
            let blockHigh = readU32(buf, pos), blockLow = readU32(buf, pos + 4)
            let nextIv2High = blockHigh ^ iv1High, nextIv2Low = blockLow ^ iv1Low
            let (encHigh, encLow) = encryptBlock(nextIv2High, nextIv2Low, k)
            let cipherHigh = encHigh ^ iv2High, cipherLow = encLow ^ iv2Low
            for (idx, value) in [cipherHigh, cipherLow].enumerated() {
                let base = pos + idx * 4
                out[base] = UInt8((value >> 24) & 0xFF)
                out[base + 1] = UInt8((value >> 16) & 0xFF)
                out[base + 2] = UInt8((value >> 8) & 0xFF)
                out[base + 3] = UInt8(value & 0xFF)
            }
            iv1High = cipherHigh; iv1Low = cipherLow
            iv2High = nextIv2High; iv2Low = nextIv2Low
            pos += 8
        }
        return out
    }

    private static let encV2Key1: [UInt8] = [
        0x33, 0x38, 0x36, 0x5A, 0x4A, 0x59, 0x21, 0x40,
        0x23, 0x2A, 0x24, 0x25, 0x5E, 0x26, 0x29, 0x28
    ]
    private static let encV2Key2: [UInt8] = [
        0x2A, 0x2A, 0x23, 0x21, 0x28, 0x23, 0x24, 0x25,
        0x26, 0x5E, 0x61, 0x31, 0x63, 0x5A, 0x2C, 0x54
    ]

    static func encodeV1Ekey(_ master: [UInt8]) -> String {
        let header = Array(master.prefix(8))
        let simple = QmcKeyDeriver.simpleMakeKey(seed: 106, length: 8)
        var teaKey = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            teaKey[i * 2] = simple[i]
            teaKey[i * 2 + 1] = header[i]
        }
        let body = tcTeaEncrypt(Array(master.dropFirst(8)), key: teaKey)
        return Data(header + body).base64EncodedString()
    }

    private static func encodeEncV2Ekey(_ master: [UInt8]) -> String {
        let v1 = Array(encodeV1Ekey(master).utf8) + [0, 0]
        let stage2 = tcTeaEncrypt(v1, key: encV2Key2)
        let stage1 = tcTeaEncrypt(stage2, key: encV2Key1)
        let full = Array("QQMusic EncV2,Key:".utf8) + stage1
        return Data(full).base64EncodedString()
    }

    private static func alphaKey(_ length: Int) -> [UInt8] {
        let lower: [UInt8] = (97...122).map { UInt8($0) }
        let upper: [UInt8] = (65...90).map { UInt8($0) }
        let digits: [UInt8] = (48...57).map { UInt8($0) }
        let alpha: [UInt8] = lower + upper + digits
        return (0..<length).map { alpha[$0 % alpha.count] }
    }

    private static func checkCiphers() {
        // 1. QMCv1 静态表规范向量（含 0x7FFF 边界）
        var start = hexBytes("ab2fbaa6ff47803daacd02")
        QmcStaticCipher.shared.decrypt(&start, startOffset: 0)
        precondition(String(decoding: start, as: UTF8.self) == "hello world", "QMCv1 静态表向量不匹配")
        var boundary = hexBytes("fafbfcfdfeff0001020304")
        QmcStaticCipher.shared.decrypt(&boundary, startOffset: 0x7FFA)
        precondition(boundary == hexBytes("0d9c6c3728b54ad7c89363"), "QMCv1 0x7FFF 边界向量不匹配")

        // 2. QMCv2 Map 压缩表与边界解密向量
        let longKey = alphaKey(325)
        let expectedCompressed = hexBytes(
            "79f400759e3600148a6300b4be770017ba0037000000bf8041bf83ddbc5c0243148249020055be6d" +
            "bf49808e4300fa4167a817f4ae161500c13782dd362138550079419e42c136facf35000041dd4342" +
            "174d8e8add00bef538b4bf007acc4d0200cfc1c102a80016c1bfc242004900c1c2f5001741dc83c2" +
            "009e41c171360080")
        precondition(QmcMapCipher.compressKey(longKey) == expectedCompressed, "QMCv2 Map 压缩表不匹配")
        let mapCipher = QmcMapCipher(derivedKey: longKey)!
        var mapData = hexBytes("009e41c171360080f400759e3600148a")
        mapCipher.decrypt(&mapData, startOffset: 32760)
        precondition(mapData == [UInt8](repeating: 0, count: 16), "QMCv2 Map 边界解密不匹配")

        // 3. QMCv2 RC4 Hash、段偏移与完整向量
        precondition(QmcRc4Cipher.computeHash(Array("hello world".utf8)) == 4_045_008_896)
        precondition(QmcRc4Cipher.segmentKey(id: 1, seed: 0, hash: 12345) == 0)
        precondition(QmcRc4Cipher.segmentKey(id: 1, seed: 123, hash: 12345) == 5018)
        precondition(QmcRc4Cipher.segmentKey(id: 51, seed: 35, hash: 516_402_887) == 28_373_784)
        precondition(QmcRc4Cipher.segmentKey(id: 0, seed: 66, hash: 3_908_240_000) == 5_921_575_757)

        let key512 = alphaKey(512)
        let cipher = QmcRc4Cipher(derivedKey: key512)!
        var vector = hexBytes(
            "395a4f753871376b3651536d7a66534b66506934676c337a5562355a32754f6844526d65756e3952" +
            "307a686273593948555773325a7064504e526a634d3937767247644d626d586875473756696b4a79" +
            "666370395934436b45325a313877704351796a62323365584a4d334e706262674c54786464776e" +
            "7237415439425247321ae41b716829b36eadc52812d6a44b067adc901599d6bf72a230376b5cd6" +
            "2f35148ad6fb9fee7d2db737f20b6e00fba03c40f336b276200f9ea5a31560231529a191bffb12" +
            "95aa8d92c60b8d4999a5e005cfb6ac07545828f996d19afe0b3cfb0b257a435a33c37afc33a3c2" +
            "6548298d2c8f4e88fd44fdd5cab98d624a48201d")
        cipher.decrypt(&vector, startOffset: 0)
        precondition(vector == [UInt8](repeating: 0, count: 256), "QMCv2 RC4 规范向量不匹配")

        // 4. 跨首段与多个 5120 字节段的随机偏移分块解密
        let chunkKey = (0..<512).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) }
        let chunkCipher = QmcRc4Cipher(derivedKey: chunkKey)!
        let plain = (0..<25_000).map { UInt8(truncatingIfNeeded: $0 * 13 + 7) }
        var encrypted = plain
        chunkCipher.decrypt(&encrypted, startOffset: 0)
        let sizes = [17, 111, 5, 5120, 333, 7000, 1, 4096, 8317]
        var restored: [UInt8] = []
        restored.reserveCapacity(plain.count)
        var position = 0, index = 0
        while position < encrypted.count {
            let length = min(sizes[index % sizes.count], encrypted.count - position)
            var slice = Array(encrypted[position..<(position + length)])
            chunkCipher.decrypt(&slice, startOffset: Int64(position))
            restored.append(contentsOf: slice)
            position += length
            index += 1
        }
        precondition(restored == plain, "QMCv2 RC4 分块解密应与整段解密一致")

        // 5. TC-TEA 规范向量与篡改校验
        let teaKey: [UInt8] = hexBytes("31323334353637384142434445464748")
        let good = hexBytes("91095162e3f5b6dc6b414b50d1a5b84ec50d0c1b1196fd3c")
        let expectedTea: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        precondition(QmcTcTea.decryptCBC(good, key: teaKey) == expectedTea, "TC-TEA 规范向量不匹配")
        var tampered = good
        tampered[tampered.count - 1] ^= 0x01
        precondition(QmcTcTea.decryptCBC(tampered, key: teaKey) == nil, "篡改的 TC-TEA 密文必须被拒绝")
    }

    private static func checkKeyDerivation() {
        precondition(QmcKeyDeriver.simpleMakeKey(seed: 106, length: 8) == hexBytes("695646382b20150b"), "simpleMakeKey 与官方单精度结果不一致")

        let mapMaster = (0..<128).map { UInt8(truncatingIfNeeded: $0 * 19 + 3) }
        let v1Map = encodeV1Ekey(mapMaster)
        precondition(QmcKeyDeriver.derive(ekey: v1Map) == mapMaster, "V1 Map ekey 派生不匹配")
        guard let mapCipher = QmcKeyDeriver.createCipher(ekey: v1Map), mapCipher is QmcMapCipher else { preconditionFailure("128 字节密钥应选择 Map 密码") }

        let rc4Master = (0..<512).map { UInt8(truncatingIfNeeded: $0 * 29 + 5) }
        let v1Rc4 = encodeV1Ekey(rc4Master)
        precondition(QmcKeyDeriver.derive(ekey: v1Rc4) == rc4Master, "V1 RC4 ekey 派生不匹配")
        guard let rc4Cipher = QmcKeyDeriver.createCipher(ekey: v1Rc4), rc4Cipher is QmcRc4Cipher else { preconditionFailure("长密钥应选择 RC4 密码") }

        let encV2 = encodeEncV2Ekey(rc4Master)
        precondition(QmcKeyDeriver.derive(ekey: encV2) == rc4Master, "EncV2 嵌套 ekey 派生不匹配")
        guard let encV2Cipher = QmcKeyDeriver.createCipher(ekey: encV2), encV2Cipher is QmcRc4Cipher else { preconditionFailure("EncV2 长密钥应选择 RC4 密码") }

        // URL-safe、无填充与首尾空白的宽松解码
        let urlSafe = v1Map.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        precondition(QmcKeyDeriver.derive(ekey: "  \(urlSafe)\t") == mapMaster, "宽松 Base64 ekey 应可派生")

        let secret = "SECRET_EKEY_DO_NOT_LEAK_123456"
        precondition(QmcKeyDeriver.derive(ekey: secret) == nil, "非法 ekey 不应派生成功")
        do {
            _ = try Web.playbackAddress("https://cdn.fixture.invalid/a.mflac", explicitEkey: secret)
            preconditionFailure("非法 ekey 的加密播放地址应被拒绝")
        } catch let issue as PlayerIssue {
            precondition(!issue.message.contains(secret), "错误消息不得泄露 ekey 原文")
        } catch { preconditionFailure("错误类型不符") }
    }

    private static func checkMetadataAndFooter(_ temp: URL) throws {
        let fragment = QmcFormatDetector.extractStreamMetadata(rawUrl: "HTTP://cdn.fixture.invalid/a.mflac?vkey=1#ekey=FRAG_KEY&x=2")
        precondition(fragment.normalizedUrl == "HTTP://cdn.fixture.invalid/a.mflac?vkey=1" && fragment.ekey == "FRAG_KEY", "fragment ekey 应被提取并剥离")
        precondition(fragment.isQmc2 && !fragment.isQmc1 && fragment.isQmcPath && fragment.targetExtension == "flac")

        let explicit = QmcFormatDetector.extractStreamMetadata(rawUrl: "https://cdn.fixture.invalid/a.mflac#ekey=FRAG", explicitEkey: "  EXPLICIT  ")
        precondition(explicit.ekey == "EXPLICIT" && explicit.normalizedUrl == "https://cdn.fixture.invalid/a.mflac", "显式 ekey 应优先于 fragment")

        let query = QmcFormatDetector.extractStreamMetadata(rawUrl: "https://cdn.fixture.invalid/a.mflac?vkey=1&ekey=QKEY")
        precondition(query.ekey == "QKEY" && query.normalizedUrl.contains("ekey=QKEY"), "QMCv2 路径可从 query 提取 ekey")

        let proxy = QmcFormatDetector.extractStreamMetadata(rawUrl: "https://proxy.fixture.invalid/decrypt.php?ekey=SECRET&url=a.mflac")
        precondition(!proxy.isQmcPath && proxy.ekey == nil && proxy.normalizedUrl.contains("decrypt.php"), "第三方中转链接不得被误判为本机 QMC 解密")
        let nonQmcQuery = QmcFormatDetector.extractStreamMetadata(rawUrl: "https://cdn.fixture.invalid/plain.mp3?ekey=KEEP")
        precondition(!nonQmcQuery.isQmcPath && nonQmcQuery.ekey == nil, "非 QMC 路径不提取 query ekey")

        precondition(QmcFormatDetector.isQmc1Path("https://cdn.fixture.invalid/a.QMC0") && QmcFormatDetector.targetExtension(for: "https://cdn.fixture.invalid/a.qmc0") == "mp3")
        precondition(QmcFormatDetector.targetExtension(for: "https://cdn.fixture.invalid/a.mmp3") == "mp3")
        precondition(QmcAudioMagic.detectPlainFormat([0x66, 0x4C, 0x61, 0x43]) == "flac")
        precondition(QmcAudioMagic.detectPlainFormat([0x4F, 0x67, 0x67, 0x53]) == "ogg")
        precondition(QmcAudioMagic.detectPlainFormat([0, 0, 0, 0, 0x66, 0x74, 0x79, 0x70]) == "m4a")

        // Footer 解析：QTag / STag / musicex\0 / 普通文件
        let tagPayload = Array("EKEY_IN_TAG,extra".utf8)
        var qTagData = [UInt8](repeating: 0x11, count: 64)
        qTagData += tagPayload
        let tagLength = UInt32(tagPayload.count)
        qTagData += [UInt8((tagLength >> 24) & 0xFF), UInt8((tagLength >> 16) & 0xFF), UInt8((tagLength >> 8) & 0xFF), UInt8(tagLength & 0xFF)]
        qTagData += Array("QTag".utf8)
        let qTagURL = temp.appendingPathComponent("qtag.qmcflac")
        try Data(qTagData).write(to: qTagURL)
        let qTag = QmcFooterParser.parse(fileURL: qTagURL)
        precondition(qTag?.audioLength == 64 && qTag?.embeddedEkey == "EKEY_IN_TAG", "QTag 尾部解析不匹配")

        let sTagPayload = Array("meta".utf8)
        var sTagData = [UInt8](repeating: 0x22, count: 64) + sTagPayload
        sTagData += [0, 0, 0, UInt8(sTagPayload.count)] + Array("STag".utf8)
        let sTagURL = temp.appendingPathComponent("stag.qmcflac")
        try Data(sTagData).write(to: sTagURL)
        let sTag = QmcFooterParser.parse(fileURL: sTagURL)
        precondition(sTag?.audioLength == 64 && sTag?.embeddedEkey == nil, "STag 尾部解析不匹配")

        var musicEx = [UInt8](repeating: 0x33, count: 300)
        let dataSize: UInt32 = 200
        for i in 0..<4 { musicEx[musicEx.count - 16 + i] = UInt8((dataSize >> (i * 8)) & 0xFF) }
        let musicExMagic = Array("musicex\0".utf8)
        for i in 0..<8 { musicEx[musicEx.count - 8 + i] = musicExMagic[i] }
        let musicExURL = temp.appendingPathComponent("musicex.qmcflac")
        try Data(musicEx).write(to: musicExURL)
        let musicExInfo = QmcFooterParser.parse(fileURL: musicExURL)
        precondition(musicExInfo?.audioLength == 100, "musicex 尾部解析不匹配")

        let plainURL = temp.appendingPathComponent("plain.qmcflac")
        try Data([UInt8](repeating: 0x44, count: 128)).write(to: plainURL)
        precondition(QmcFooterParser.parse(fileURL: plainURL)?.audioLength == 128, "普通文件不应误剥尾部")
    }

    private static func checkKeyStore() {
        var now: TimeInterval = 0
        let store = QmcMemoryKeyStore(maxEntries: 2, ttlSeconds: 60, now: { now })
        let cipher = QmcStaticCipher.shared
        store.registerCipher(url: "https://cdn.fixture.invalid/1.qmcflac", cipher: cipher)
        store.registerCipher(url: "https://cdn.fixture.invalid/2.qmcflac", cipher: cipher)
        precondition(store.findCipher(for: "https://cdn.fixture.invalid/1.qmcflac") != nil)
        store.registerCipher(url: "https://cdn.fixture.invalid/3.qmcflac", cipher: cipher)
        precondition(store.findCipher(for: "https://cdn.fixture.invalid/2.qmcflac") == nil, "最久未用的密钥应被淘汰")
        precondition(store.findCipher(for: "https://cdn.fixture.invalid/1.qmcflac") != nil, "最近访问的密钥应保留")
        precondition(store.findCipher(for: "https://cdn.fixture.invalid/3.qmcflac") != nil)
        now = 61
        precondition(store.findCipher(for: "https://cdn.fixture.invalid/1.qmcflac") == nil, "过期密钥应自动失效")
        precondition(store.findCipher(for: "https://cdn.fixture.invalid/3.qmcflac") == nil)
        store.clear()
        precondition(store.findCipher(for: "https://cdn.fixture.invalid/3.qmcflac") == nil)
        store.registerCipher(url: "https://cdn.fixture.invalid/4.mflac?ekey=SECRET_EKEY&foo=1", cipher: cipher)
        precondition(store.findCipher(for: "https://cdn.fixture.invalid/4.mflac?foo=1") != nil, "缓存键应剥离 ekey 查询参数")
        precondition(store.findCipher(for: "https://cdn.fixture.invalid/4.mflac?ekey=OTHER&foo=1") != nil)
        store.registerCipher(url: "https://cdn.fixture.invalid/5.mflac?foo=a%2Bb&ekey=SECRET_EKEY", cipher: cipher)
        precondition(store.findCipher(for: "https://cdn.fixture.invalid/5.mflac?foo=a%2Bb") != nil, "剥离 ekey 不应改写其他查询参数的编码")
    }

    private static func checkDownloadDecryptor(_ temp: URL) throws {
        let flacURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/fixtures/local/sample.flac")
        let original = try Data(contentsOf: flacURL)
        precondition(original.count > 64)

        // 1. 加密文件（QMCv1）解密后与原文逐字节一致
        var encrypted = [UInt8](original)
        QmcStaticCipher.shared.decrypt(&encrypted, startOffset: 0)
        let source = temp.appendingPathComponent("encrypted.qmcflac")
        try Data(encrypted).write(to: source)
        let dest = temp.appendingPathComponent("decrypted.flac")
        let result = try QmcDownloadDecryptor.decryptFileIfNeeded(source: source, destination: dest,
                                                                   sourceUrl: "https://fixture.invalid/song.qmcflac")
        precondition(result.decrypted && result.detectedFormat == "flac" && result.byteCount == Int64(original.count))
        let decryptedData = try Data(contentsOf: dest)
        precondition(decryptedData == original, "QMC 下载解密结果应与原始 FLAC 一致")

        // 2. QTag 尾部应被剥离且不进入输出
        let tagPayload = Array("ignored-key,1".utf8)
        var tagged = encrypted + tagPayload
        let length = UInt32(tagPayload.count)
        tagged += [UInt8((length >> 24) & 0xFF), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)]
        tagged += Array("QTag".utf8)
        let taggedURL = temp.appendingPathComponent("tagged.qmcflac")
        try Data(tagged).write(to: taggedURL)
        let taggedDest = temp.appendingPathComponent("tagged.flac")
        let taggedResult = try QmcDownloadDecryptor.decryptFileIfNeeded(source: taggedURL, destination: taggedDest,
                                                                         sourceUrl: "https://fixture.invalid/tagged.qmcflac")
        precondition(taggedResult.byteCount == Int64(original.count))
        let taggedData = try Data(contentsOf: taggedDest)
        precondition(taggedData == original, "QTag 尾部不应写入解密结果")

        // 3. 上游已返回明文时自动旁路，避免二次异或
        let plainSource = temp.appendingPathComponent("plain.qmcflac")
        try original.write(to: plainSource)
        let plainDest = temp.appendingPathComponent("plain-out.flac")
        let plainResult = try QmcDownloadDecryptor.decryptFileIfNeeded(source: plainSource, destination: plainDest,
                                                                        sourceUrl: "https://fixture.invalid/plain.qmcflac")
        precondition(!plainResult.decrypted && plainResult.detectedFormat == "flac")
        let plainData = try Data(contentsOf: plainDest)
        precondition(plainData == original, "明文旁路不得修改音频")

        // 4. 需要动态密钥但缺失时快速失败
        var v2Encrypted = [UInt8](original)
        QmcStaticCipher.shared.decrypt(&v2Encrypted, startOffset: 0)
        let v2Source = temp.appendingPathComponent("encrypted.mflac")
        try Data(v2Encrypted).write(to: v2Source)
        let v2Dest = temp.appendingPathComponent("missing.mflac")
        do {
            _ = try QmcDownloadDecryptor.decryptFileIfNeeded(source: v2Source, destination: v2Dest,
                                                              sourceUrl: "https://fixture.invalid/song.mflac")
            preconditionFailure("缺少 QMCv2 密钥时应拒绝写入")
        } catch is PlayerIssue { }
        precondition(!FileManager.default.fileExists(atPath: v2Dest.path))
    }

    static func run() throws {
        checkCiphers()
        checkKeyDerivation()
        let temp = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("temp/qmc-smoke-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try checkMetadataAndFooter(temp)
        checkKeyStore()
        try checkDownloadDecryptor(temp)
        print("QMC 密码、ekey 派生、尾部解析、内存密钥表与下载暂存解密：通过")
    }
}

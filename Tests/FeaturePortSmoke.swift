import AudioToolbox
import AVFoundation
import Foundation

// 非 UI 协议 smoke：实时音频详情、蓝牙歌词时间轴、搜索插播与本地音质徽标。
enum FeaturePortSmoke {
    private static func checkAudioDetails() {
        let entryA = UUID(), entryB = UUID(), attemptA = UUID(), attemptB = UUID()
        var tracker = PlaybackAudioDetailsTracker<UUID>()
        tracker.select(target: attemptA, entryID: entryA, trackID: "wy_1", attemptID: attemptA)
        _ = tracker.updateFormat(AudioStreamDetails(mimeType: "audio/flac", codec: "FLAC", bitrate: 900_000,
                                                     sampleRate: 96_000, bitsPerSample: 24, channelCount: 2), for: attemptA)
        _ = tracker.updateResourceSize(12_345_678, for: attemptA)
        precondition(tracker.current?.entryID == entryA && tracker.current?.attemptID == attemptA)
        precondition(tracker.current?.details.codec == "FLAC" && tracker.current?.details.sizeBytes == 12_345_678)
        // 旧尝试或另一条目的异步结果不能污染当前激活项。
        _ = tracker.updateFormat(AudioStreamDetails(codec: "MP3", bitrate: 128_000), for: attemptB)
        _ = tracker.updateResourceSize(999, for: attemptB)
        precondition(tracker.current?.details.codec == "FLAC" && tracker.current?.details.sizeBytes == 12_345_678)
        // 自动换源／重试产生新 attempt：即使 trackID 相同也必须清空旧数据。
        tracker.select(target: attemptB, entryID: entryA, trackID: "wy_1", attemptID: attemptB)
        precondition(tracker.current == nil, "新 attempt 不能沿用旧的实时音频格式或大小")
        _ = tracker.updateResourceSize(nil, for: attemptB)
        _ = tracker.updateFormat(AudioStreamDetails(codec: "AAC"), for: attemptB)
        _ = tracker.updateResourceSize(2048, for: attemptB)
        precondition(tracker.current?.details.codec == "AAC" && tracker.current?.details.sizeBytes == 2048)
        tracker.clear()
        precondition(tracker.current == nil)

        // 可信响应头大小解析
        precondition(PlaybackAudioDetailsParser.audioResourceSize(headers: ["Content-Range": ["bytes 0-1023/1234567"]]) == 1_234_567)
        precondition(PlaybackAudioDetailsParser.audioResourceSize(headers: ["Content-Range": ["bytes */500"], "Content-Length": ["500"]]) == 500)
        precondition(PlaybackAudioDetailsParser.audioResourceSize(headers: ["Content-Range": ["bytes 0-9/100"], "Content-Encoding": ["gzip"]]) == nil)
        precondition(PlaybackAudioDetailsParser.audioResourceSize(headers: ["Content-Length": ["2048"]]) == 2048)
        precondition(PlaybackAudioDetailsParser.audioResourceSize(headers: ["Content-Length": ["1024"]], position: 1024) == nil,
                     "分段响应长度不能当作整首大小")
        precondition(PlaybackAudioDetailsParser.audioResourceSize(headers: ["Content-Length": ["2048"]], position: 0, requestedLength: 1024) == nil,
                     "有界 Range 请求缺少 Content-Range 时不能误信 Content-Length")
        precondition(PlaybackAudioDetailsParser.audioResourceSize(headers: ["Content-Length": ["100", "200"]]) == nil)
        precondition(PlaybackAudioDetailsParser.audioResourceSize(headers: ["Content-Range": ["bytes 100-199/900"], "Content-Length": ["100"]]) == 900)
        precondition(PlaybackAudioDetailsParser.audioResourceSize(headers: ["Content-Range": ["bytes 0-10/10"]]) == nil)
        precondition(PlaybackAudioDetailsParser.audioResourceSize(headers: [:], position: 0, openedLength: 4096) == 4096)

        let asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatFLAC, mFormatFlags: 3,
                                               mBytesPerPacket: 0, mFramesPerPacket: 1, mBytesPerFrame: 0,
                                               mChannelsPerFrame: 2, mBitsPerChannel: 24, mReserved: 0)
        let parsed = PlaybackAudioDetailsParser.parse(asbd: asbd)
        precondition(parsed.codec == "FLAC" && parsed.mimeType == "audio/flac" && parsed.bitsPerSample == 24)
        precondition(parsed.sampleRate == 48_000 && parsed.channelCount == 2)
        let aac = PlaybackAudioDetailsParser.parse(asbd: AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0),
            estimatedBitrate: 256_000)
        precondition(aac.codec == "AAC" && aac.mimeType == "audio/mp4" && aac.bitrate == 256_000)
        let formatText = AudioStreamDetails(bitrate: 900_000, sampleRate: 44_100, bitsPerSample: 16, channelCount: 2)
        precondition(formatText.bitrateText == "900 kbps" && formatText.sampleRateText == "44.1 kHz")
        precondition(formatText.channelText == "立体声 (2)" && formatText.bitsPerSampleText == "16 bit")
    }

    private static func checkBluetoothLyrics() throws {
        precondition(BluetoothLyricsTimeline.normalizeSingleLine("  你好\n\t世界   呀  ") == "你好 世界 呀")
        precondition(BluetoothLyricsTimeline.from(nil).isEmpty)
        precondition(BluetoothLyricsTimeline.from(SongLyrics.plain("纯文本")).isEmpty)

        // 逐字行合并为整句；遇到标点断开，长间隔不合并，空白行丢弃，相同时间戳保留最后一条
        let lyrics: SongLyrics = .timed([
            .init(seconds: 0.0, text: "你"), .init(seconds: 0.3, text: "好"),
            .init(seconds: 0.6, text: "啊"), .init(seconds: 1.0, text: "！"),
            .init(seconds: 1.5, text: "  "),
            .init(seconds: 2.0, text: "下"), .init(seconds: 2.5, text: "一"),
            .init(seconds: 3.0, text: "句"),
            .init(seconds: 10.0, text: "旧歌词"), .init(seconds: 10.0, text: "新歌词"),
            .init(seconds: 20.0, text: "下一句")
        ])
        let timeline = BluetoothLyricsTimeline.from(lyrics)
        precondition(timeline.entries.map(\.mainText) == ["你好啊！", "下一句", "新歌词", "下一句"],
                     "逐字行合并与重复时间戳去重结果异常")
        precondition(timeline.entries.map(\.start) == [0.0, 2.0, 10.0, 20.0])
        // 逐字合并后条目应包含整句，且不存在单字条目（除标点外）
        let merged = BluetoothLyricsTimeline.from(SongLyrics.timed([
            .init(seconds: 0.0, text: "你"), .init(seconds: 0.3, text: "好"),
            .init(seconds: 0.6, text: "啊"), .init(seconds: 1.0, text: "！"),
            .init(seconds: 2.0, text: "下"), .init(seconds: 2.5, text: "一"),
            .init(seconds: 3.0, text: "句")
        ]))
        precondition(merged.entries == [
            BluetoothLyricEntry(start: 0.0, mainText: "你好啊！", translationText: nil),
            BluetoothLyricEntry(start: 2.0, mainText: "下一句", translationText: nil)
        ], "逐字行合并结果不匹配")

        // 150ms 提前量与下一句时间
        let simple = BluetoothLyricsTimeline.from(SongLyrics.timed([.init(seconds: 10, text: "第一句"), .init(seconds: 20, text: "第二句")]))
        precondition(simple.activeIndex(at: 9.8) == nil)
        precondition(simple.activeIndex(at: 9.86) == 0, "150ms 提前量应让下一句提前切换")
        precondition(simple.activeIndex(at: 19.84) == 0)
        precondition(simple.activeIndex(at: 19.86) == 1)
        precondition(simple.nextTransition(after: 0) == 20 && simple.nextTransition(after: nil) == 10)
        precondition(simple.nextTransition(after: 1) == nil)
        precondition(simple.formattedLine(at: 0) == "第一句" && simple.formattedLine(at: 2) == nil)

        // 格式化：歌名栏 / 歌手栏
        let titleMode = BluetoothLyricsFormatter.format(lyric: " 当前歌词\n", originalTitle: "歌名", originalArtist: "歌手", mode: .title)
        precondition(titleMode?.title == "当前歌词" && titleMode?.artist == "歌名 - 歌手" && titleMode?.album == nil)
        precondition(BluetoothLyricsFormatter.format(lyric: "词", originalTitle: "歌名", originalArtist: "", mode: .title)?.artist == "歌名")
        let artistMode = BluetoothLyricsFormatter.format(lyric: "当前歌词", originalTitle: "歌名", originalArtist: "歌手", mode: .artist)
        precondition(artistMode?.title == "歌名" && artistMode?.artist == "当前歌词" && artistMode?.album == "歌手")
        precondition(BluetoothLyricsFormatter.format(lyric: "   ", originalTitle: "歌名", originalArtist: "歌手", mode: .title) == nil)
        precondition(BluetoothLyricsMode.fromStoredValue(nil) == .title && BluetoothLyricsMode.fromStoredValue("ARTIST") == .artist)
        precondition(BluetoothLyricsMode.fromStoredValue("unknown") == .title)

        // 译文附着到同一时间轴并在勾选翻译时以「原文 / 译文」单行推送
        let translated = SongLyrics.attaching(
            translation: SongLyrics.timed([.init(seconds: 10, text: "译文"), .init(seconds: 20, text: "同文")]),
            to: SongLyrics.timed([.init(seconds: 10, text: "原文"), .init(seconds: 20, text: "同文")]))
        guard case .timed(let translatedLines)? = translated else { preconditionFailure("译文合并失败") }
        precondition(translatedLines[0].translation == "译文" && translatedLines[1].translation == nil)
        let translatedTimeline = BluetoothLyricsTimeline.from(translated)
        precondition(translatedTimeline.entries.first?.translationText == "译文")
        precondition(translatedTimeline.formattedLine(at: 0, includeTranslation: false) == "原文")
        precondition(translatedTimeline.formattedLine(at: 0, includeTranslation: true) == "原文 / 译文")
        precondition(translatedTimeline.formattedLine(at: 1, includeTranslation: true) == "同文")

        let neteasePayload = Data(#"{"code":200,"lrc":{"lyric":"[00:01.00]Hello\n[00:02.00]World"},"tlyric":{"lyric":"[00:01.00]你好"}}"#.utf8)
        let netease = try NeteasePresentation.parseLyrics(neteasePayload)
        guard case .timed(let neteaseLines)? = netease else { preconditionFailure("网易云歌词解析失败") }
        precondition(neteaseLines.map(\.text) == ["Hello", "World"] && neteaseLines[0].translation == "你好" && neteaseLines[1].translation == nil)
        let qq = try QQPresentation.parseLyrics(Data(#"{"code":0,"lyric":"[00:01.00]Hello","trans":"[00:01.00]你好"}"#.utf8))
        guard case .timed(let qqLines)? = qq else { preconditionFailure("QQ 歌词解析失败") }
        precondition(qqLines.first?.translation == "你好")
    }

    private static func checkQueueInsertionAndBadges() {
        let trackA = Track(source: "wy", sourceId: "1", title: "甲", artist: "A", seconds: 10, sourceData: nil)
        let trackB = Track(source: "wy", sourceId: "2", title: "乙", artist: "B", seconds: 20, sourceData: nil)
        let trackC = Track(source: "wy", sourceId: "3", title: "丙", artist: "C", seconds: 30, sourceData: nil)
        let existingA = PlaybackQueueEntry(track: trackA)
        let existingB = PlaybackQueueEntry(track: trackB)
        let existingC = PlaybackQueueEntry(track: trackC)
        let entries = [existingA, existingB, existingC]

        // 搜索到的新曲插到当前播放项之后
        let inserted = PlaybackQueueSearchInsertion.plan(track: Track(source: "wy", sourceId: "4", title: "丁", artist: "D", seconds: 40, sourceData: nil),
                                                         in: entries, currentIndex: 1)
        precondition(!inserted.replacedExisting && inserted.targetIndex == 2 && inserted.entries.count == 4)
        precondition(inserted.insertedNextID == inserted.targetID && inserted.entries[2].id == inserted.targetID)
        precondition(inserted.entries.map(\.track.id) == ["wy_1", "wy_2", "wy_4", "wy_3"])

        // 已在队列中则跳到该项，不重复插入
        let existing = PlaybackQueueSearchInsertion.plan(track: trackA, in: entries, currentIndex: 1)
        precondition(existing.replacedExisting && existing.targetIndex == 0 && existing.targetID == existingA.id && existing.entries.count == 3)

        // 队列中缺少元数据的旧项可用搜索结果的完整元数据补齐
        let info = MusicInfo(id: "2", songmid: "2", name: "乙", singer: "B", source: "wy", interval: "00:20",
                             meta: .init(songId: "2", albumName: "专辑", albumId: nil, qualitys: [], _qualitys: [:]))
        let rich = Track(source: "wy", sourceId: "2", title: "乙", artist: "B", seconds: 20, sourceData: info)
        let merged = PlaybackQueueSearchInsertion.plan(track: rich, in: entries, currentIndex: 0)
        precondition(merged.entries.count == 3 && merged.entries[1].track.sourceData == info && merged.entries[1].id == existingB.id)
        // 已有完整元数据不被搜索结果覆盖
        let kept = PlaybackQueueSearchInsertion.plan(track: Track(source: "wy", sourceId: "2", title: "", artist: "", seconds: 0, sourceData: info),
                                                     in: merged.entries, currentIndex: 0)
        precondition(kept.entries[1].track == rich)

        // 空队列与越界 currentIndex
        let single = PlaybackQueueSearchInsertion.plan(track: trackA, in: [], currentIndex: 0)
        precondition(single.entries.count == 1 && single.targetIndex == 0 && single.insertedNextID == nil && !single.replacedExisting)
        let clamped = PlaybackQueueSearchInsertion.plan(track: trackA, in: [existingB, existingC], currentIndex: 99)
        precondition(clamped.targetIndex == 2 && clamped.entries.count == 3)

        // 本地音质徽标
        let flac44 = LocalSong(id: "l1", title: "t", artist: "a", album: "b", seconds: 10, format: .flac)
        precondition(flac44.audioQualityBadge == LocalSong.QualityBadge.sq)
        let flac96 = LocalSong(id: "l2", title: "t", artist: "a", album: "b", seconds: 10, format: .flac, sampleRate: 96_000)
        precondition(flac96.audioQualityBadge == LocalSong.QualityBadge.hiRes)
        let flac24 = LocalSong(id: "l3", title: "t", artist: "a", album: "b", seconds: 10, format: .flac, sampleRate: 44_100, bitDepth: 24)
        precondition(flac24.audioQualityBadge == LocalSong.QualityBadge.hiRes)
        let mp3High = LocalSong(id: "l4", title: "t", artist: "a", album: "b", seconds: 10, format: .mp3, bitRate: 320_000)
        precondition(mp3High.audioQualityBadge == LocalSong.QualityBadge.hq)
        let mp3Low = LocalSong(id: "l5", title: "t", artist: "a", album: "b", seconds: 10, format: .mp3, bitRate: 128_000)
        precondition(mp3Low.audioQualityBadge == nil)
        let m4aHiRes = LocalSong(id: "l6", title: "t", artist: "a", album: "b", seconds: 10, format: .m4a, sampleRate: 96_000, bitDepth: 24)
        precondition(m4aHiRes.audioQualityBadge == LocalSong.QualityBadge.hiRes)
    }

    private static func checkPlaybackAddressQMC() throws {
        // QMCv1 地址使用静态表，无需 ekey
        let v1 = try Web.playbackAddress("http://cdn.fixture.invalid/a.qmcflac?vkey=1")
        precondition(v1.upgradedToHTTPS && v1.url.absoluteString == "https://cdn.fixture.invalid/a.qmcflac?vkey=1")
        precondition(v1.qmcCipher != nil && v1.qmcCipher! is QmcStaticCipher)
        // 非 QMC 地址不附带解密器
        let plain = try Web.playbackAddress("https://cdn.fixture.invalid/a.flac")
        precondition(plain.qmcCipher == nil)
        // QMCv2 合法 ekey 注册内存密钥并派生 Map 密码
        let master = (0..<128).map { UInt8(truncatingIfNeeded: $0 * 19 + 3) }
        let ekey = QmcCryptoSmoke.encodeV1Ekey(master)
        let v2 = try Web.playbackAddress("https://cdn.fixture.invalid/b.mflac#ekey=\(ekey)")
        precondition(v2.url.absoluteString == "https://cdn.fixture.invalid/b.mflac")
        precondition(v2.qmcCipher != nil && v2.qmcCipher! is QmcMapCipher)
        precondition(QmcMemoryKeyStore.shared.findCipher(for: v2.url.absoluteString) != nil)
        // 未携带 ekey 的 QMCv2 地址查不到缓存时保持 nil，交由播放器按普通流失败并触发自动换源
        let unknown = try Web.playbackAddress("https://cdn.fixture.invalid/missing.mflac")
        precondition(unknown.qmcCipher == nil)
    }

    static func run() throws {
        checkAudioDetails()
        try checkBluetoothLyrics()
        checkQueueInsertionAndBadges()
        try checkPlaybackAddressQMC()
        print("实时音频详情归属、蓝牙歌词时间轴、搜索插播与本地音质徽标：通过")
    }
}

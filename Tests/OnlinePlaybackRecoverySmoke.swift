import Foundation

// 纯协议 smoke：由主入口调用 run()，无需 AVFoundation、界面或真实网络。
enum OnlinePlaybackRecoverySmoke {
    private struct FixtureFailure: Error {}
    private static func expect(_ condition: Bool) { precondition(condition) }

    private static func track(_ source: String = "wy", _ id: String = "original", title: String = "青花瓷",
                              artist: String = "周杰伦", seconds: Int = 240, album: String = "我很忙") -> Track {
        let info = MusicInfo(id: id, songmid: id, name: title, singer: artist, source: source, interval: "04:00",
                             meta: MusicInfo.Meta(songId: id, albumName: album, albumId: nil,
                                                  qualitys: [.init(type: "128k")], _qualitys: [:]))
        return Track(source: source, sourceId: id, title: title, artist: artist, seconds: seconds, sourceData: info)
    }

    private static func route(_ track: Track) -> OnlinePlaybackRoute {
        OnlinePlaybackRoute(track: track, url: URL(string: "https://example.invalid/audio")!, upgradedToHTTPS: false)
    }

    @MainActor static func run() async throws {
        let original = track()
        let match = track("kg", "1", title: "青花瓷！", artist: "周傑倫", seconds: 245)
        precondition(OnlinePlaybackMatch.candidates([match], for: original, platform: .kugou) == [match])
        precondition(OnlinePlaybackMatch.candidates([track("kg", "2", seconds: 246)], for: original, platform: .kugou).isEmpty)
        precondition(OnlinePlaybackMatch.candidates([track("kg", "2", artist: "周杰伦 / 方文山")], for: original, platform: .kugou).isEmpty)
        precondition(OnlinePlaybackMatch.candidates([track("kg", "2", artist: "周杰")], for: original, platform: .kugou).isEmpty)

        let duet = track(title: "合唱", artist: "甲 / 乙")
        let reversed = track("kg", "duet", title: "合唱", artist: "乙 & 甲")
        precondition(OnlinePlaybackMatch.candidates([reversed], for: duet, platform: .kugou) == [reversed])
        precondition(OnlinePlaybackMatch.candidates([track("kg", "solo", title: "合唱", artist: "甲")], for: duet, platform: .kugou).isEmpty)
        // 歌手 token 内部的空格不是 contains 或随意拼接。
        precondition(OnlinePlaybackMatch.artistTokens("A B / C") != OnlinePlaybackMatch.artistTokens("AB / C"))

        for marker in ["Cover", "Remix", "DJ", "Demo", "Acoustic", "纯音乐", "加速", "翻唱"] {
            let altered = track("kg", marker, title: "青花瓷 (\(marker))")
            precondition(OnlinePlaybackMatch.candidates([altered], for: original, platform: .kugou).isEmpty)
            precondition(OnlinePlaybackMatch.candidates([match], for: altered, platform: .kugou).isEmpty)
        }
        let live = track(title: "青花瓷 (Live)")
        let concert = track("kg", "live", title: "青花瓷（現場版）")
        precondition(OnlinePlaybackMatch.candidates([concert], for: live, platform: .kugou) == [concert])
        let namedLive = track(title: "Live Forever")
        precondition(OnlinePlaybackMatch.candidates([track("kg", "name", title: "Forever")], for: namedLive, platform: .kugou).isEmpty)
        let namedCover = track(title: "Discovery")
        precondition(OnlinePlaybackMatch.candidates([track("kg", "name", title: "Dis")], for: namedCover, platform: .kugou).isEmpty)
        precondition(OnlinePlaybackMatch.candidates([track("kg", "venue", title: "青花瓷 (北京演唱会)")], for: live, platform: .kugou).isEmpty)

        let unknown = track(artist: "未知歌手")
        precondition(OnlinePlaybackMatch.candidates([match], for: unknown, platform: .kugou) == [match])
        precondition(OnlinePlaybackMatch.candidates([track("kg", "unknown", seconds: 0)], for: unknown, platform: .kugou).isEmpty)
        let unknownLive = track(title: "青花瓷 (Live)", artist: "未知歌手")
        precondition(OnlinePlaybackMatch.candidates([concert], for: unknownLive, platform: .kugou).isEmpty)
        precondition(!OnlinePlaybackMatch.eligible(track("kg", "kgc_reserved")))
        precondition(!OnlinePlaybackMatch.eligible(track("kg_concept")))
        precondition(!OnlinePlaybackMatch.eligible(track("local")))
        precondition(!OnlinePlaybackMatch.eligible(track("radio")))

        let entryID = UUID()
        var log = PlaybackLogState()
        log.select(entryID: entryID, track: original)
        log.record(.netease, status: .resolving)
        precondition(log.currentPlatform == nil)
        log.record(.netease, status: .playing)
        log.record(.netease, status: .paused)
        precondition(log.currentPlatform == .netease)
        log.record(.netease, status: .failed, failure: .media)
        precondition(log.currentPlatform == nil && log.steps.last?.failures == [.media])
        log.record(.kugou, status: .loading)
        precondition(log.currentPlatform == nil && log.originalPlatform == .netease)
        log.record(.kugou, status: .playing)
        precondition(log.currentPlatform == .kugou)
        log.record(.kugou, status: .loading)
        precondition(log.currentPlatform == nil)
        log.select(entryID: UUID(), track: original) // 同曲另一个 UUID 也必须重置。
        precondition(log.steps.isEmpty && log.currentPlatform == nil)
        log.record(.downloaded, status: .playing)
        precondition(log.originalPlatform == .netease && log.currentPlatform == .downloaded)

        var time: TimeInterval = 0
        var searched: [MusicPlatform] = [], resolved: [Track] = []
        var stages: [PlaybackLogStatus] = []
        let recovery = OnlinePlaybackRecovery(entryID: entryID, original: original, now: { time },
            search: { _, platform in
                searched.append(platform)
                return (1...3).map { track(platform.rawValue, "\(platform.rawValue)-\($0)") }
            }, resolve: { candidate, timeout in
                precondition(timeout > 0 && timeout <= 4.5)
                resolved.append(candidate); time += 1
                return route(candidate)
            }, stage: { _, status, _ in stages.append(status) })
        for _ in 0..<6 { expect(try await recovery.next() != nil) }
        expect(try await recovery.next() == nil)
        precondition(searched == [.kugou, .qq, .kuwo] && recovery.attemptedPlatforms.count == 3)
        precondition(resolved.map(\.source) == ["kg", "kg", "tx", "tx", "kw", "kw"])
        // resolve 完整候选，而非在原 sourceData 上只改 source；取址成功不宣称 playing。
        precondition(resolved.allSatisfy { $0.sourceData?.source == $0.source && $0.sourceData?.meta.songId == $0.sourceId })
        precondition(!stages.contains(.playing) && recovery.deadline == 30)
        for second in 7...12 { time = Double(second); recovery.observe(advancing: true, platform: .kuwo) }
        recovery.observe(advancing: false)
        precondition(recovery.attemptedPlatforms.count == 3 && recovery.deadline == 30)
        for second in 13...43 { time = Double(second); recovery.observe(advancing: true, platform: .kuwo) }
        precondition(recovery.canBeginNewCycle && recovery.attemptedPlatforms.count == 3 && recovery.deadline == 30)
        // 稳定后再正常听 47 秒、停滞 25 秒，下一次失败才开始全新的 30 秒预算。
        time = 90; recovery.observe(advancing: true, platform: .kuwo)
        precondition(recovery.deadline == 30)
        time = 115; recovery.observe(advancing: false); recovery.beginFailure()
        precondition(!recovery.canBeginNewCycle && recovery.attemptedPlatforms.isEmpty && recovery.deadline == 145)
        searched = []; resolved = []
        for _ in 0..<6 { expect(try await recovery.next() != nil) }
        expect(try await recovery.next() == nil)
        precondition(searched == [.kugou, .qq, .qishui] && !resolved.contains(where: { $0.source == "kw" }))

        time = 0
        var failureStages: [PlaybackLogFailure] = []
        let failing = OnlinePlaybackRecovery(entryID: UUID(), original: original, now: { time },
            search: { _, platform in
                if platform == .kugou { throw FixtureFailure() }
                if platform == .qq { return [] }
                return [track(platform.rawValue, "failed")]
            }, resolve: { _, _ in throw FixtureFailure() },
            stage: { _, _, failure in if let failure { failureStages.append(failure) } })
        expect(try await failing.next() == nil)
        precondition(failureStages == [.search, .resolve])

        time = 0
        let expired = OnlinePlaybackRecovery(entryID: UUID(), original: original, now: { time },
            search: { _, platform in time = 31; return [track(platform.rawValue)] },
            resolve: { _, _ in preconditionFailure("超预算后不能继续取址") })
        expect(try await expired.next() == nil && expired.remaining == 0)

        var cancelledStages: [PlaybackLogFailure] = []
        let cancelled = OnlinePlaybackRecovery(entryID: UUID(), original: original,
            search: { _, _ in try await Task.sleep(nanoseconds: 60_000_000_000); return [] },
            resolve: { candidate, _ in route(candidate) },
            stage: { _, _, failure in if let failure { cancelledStages.append(failure) } })
        let pending = Task { try await cancelled.next() }
        await Task.yield(); pending.cancel()
        do { _ = try await pending.value; preconditionFailure("取消必须向调用方传播") }
        catch is CancellationError {}
        precondition(cancelledStages.isEmpty)

        // 快速暂停/恢复时旧 HTTP 可能尚未清理：新 next 必须可取消地等待，而非返回 nil。
        var suspended: CheckedContinuation<[Track], Never>?
        var transportStarted = false, nextFinished = false
        var overlapSources: [MusicPlatform] = [], overlapFailures: [PlaybackLogFailure] = []
        let overlap = OnlinePlaybackRecovery(entryID: UUID(), original: original,
            search: { _, platform in
                overlapSources.append(platform)
                if platform == .kugou {
                    return await withCheckedContinuation { continuation in
                        suspended = continuation; transportStarted = true
                    }
                }
                return [track(platform.rawValue, "after-cancellation")]
            }, resolve: { candidate, _ in route(candidate) },
            stage: { _, _, failure in if let failure { overlapFailures.append(failure) } })
        let oldAttempt = Task { try await overlap.next() }
        while !transportStarted { await Task.yield() }
        oldAttempt.cancel()
        let newAttempt = Task {
            let value = try await overlap.next()
            nextFinished = true
            return value
        }
        let cancelledWaiter = Task { try await overlap.next() }
        try await Task.sleep(nanoseconds: 50_000_000)
        precondition(!nextFinished && overlapSources == [.kugou])
        cancelledWaiter.cancel()
        do { _ = try await cancelledWaiter.value; preconditionFailure("锁等待必须可取消") }
        catch is CancellationError {}
        suspended?.resume(returning: [track("kg", "late-result")]); suspended = nil
        do { _ = try await oldAttempt.value; preconditionFailure("旧传输结果不得被应用") }
        catch is CancellationError {}
        let resumed = try await newAttempt.value
        precondition(resumed?.track.source == "tx" && nextFinished && overlapSources == [.kugou, .qq])
        precondition(overlapFailures.isEmpty)

        var progress = OnlineMusicPlaybackProgress(attemptID: UUID(), now: 0, position: 0,
                                                  limits: .init(startup: 8, stalled: 25, seeking: 8))
        precondition(progress.sample(now: 1, position: 100, seeking: true, playing: true) == nil)
        precondition(progress.sample(now: 2, position: 100, seeking: false, playing: true) == nil)
        precondition(!progress.hasConfirmedProgress)
        _ = progress.sample(now: 3, position: 100.5, seeking: false, playing: false)
        precondition(!progress.hasConfirmedProgress)
        _ = progress.sample(now: 4, position: 101, seeking: false, playing: true)
        precondition(progress.hasConfirmedProgress)
        precondition(progress.lastProgressTime == 4)
        precondition(progress.sample(now: 29, position: 101, seeking: false, playing: true) == .stalled)
        var startup = OnlineMusicPlaybackProgress(attemptID: UUID(), now: 0, position: 0,
                                                 limits: .init(startup: 8, stalled: 25, seeking: 8))
        precondition(startup.sample(now: 8, position: 0, seeking: false, playing: false) == .startup)
        precondition(!PlaybackItemFailureOwnership.accepts(UUID(), current: progress.attemptID, lastActive: nil))
        print("OnlinePlaybackRecoverySmoke: passed")
    }
}

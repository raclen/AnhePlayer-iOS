import Foundation

// 非 UI 协议 smoke：覆盖脚本顺序、平台顺序、跨脚本搜索缓存和 30/90 秒预算。
enum OnlinePlaybackRecoverySmoke {
    private static func track(_ source: String = "wy", _ id: String = "original", title: String = "青花瓷",
                              artist: String = "周杰伦", seconds: Int = 240) -> Track {
        let info = MusicInfo(id: id, songmid: id, name: title, singer: artist, source: source, interval: "04:00",
                             meta: .init(songId: id, albumName: "我很忙", albumId: nil,
                                         qualitys: [.init(type: "128k")], _qualitys: [:]))
        return Track(source: source, sourceId: id, title: title, artist: artist, seconds: seconds, sourceData: info)
    }

    private static func route(_ track: Track, sourceID: UUID) -> OnlinePlaybackRoute {
        OnlinePlaybackRoute(track: track, url: URL(string: "https://example.invalid/audio")!,
                             upgradedToHTTPS: false, sourceID: sourceID, sourceFingerprint: "fixture")
    }

    @MainActor static func run() async throws {
        let original = track()
        let match = track("kg", "1", title: "青花瓷！", artist: "周傑倫", seconds: 245)
        precondition(OnlinePlaybackMatch.candidates([match], for: original, platform: .kugou) == [match])
        precondition(OnlinePlaybackMatch.candidates([track("kg", "2", seconds: 246)], for: original, platform: .kugou).isEmpty)
        precondition(!OnlinePlaybackMatch.eligible(track("kg", "kgc_reserved")))

        let first = UUID(), second = UUID(), third = UUID(), fourth = UUID()
        let sources = [first, second, third, fourth].map { PlaybackSourceDescriptor(id: $0, name: "fixture", fingerprint: "fixture") }
        var now: TimeInterval = 0
        var events: [String] = []
        var resolved: [(UUID, MusicPlatform)] = []
        let recovery = OnlinePlaybackRecovery(entryID: UUID(), original: original, sources: sources,
            initiallyFailedPlatform: .netease, skipOriginalFirstSource: true,
            now: { now },
            search: { _, platform in
                events.append("search:\(platform.rawValue)")
                return [track(platform.rawValue, "\(platform.rawValue)-1")]
            },
            resolve: { candidate, sourceID, timeout in
                let platform = MusicPlatform(rawValue: candidate.source)!
                events.append("resolve:\(sourceID):\(candidate.sourceId)")
                resolved.append((sourceID, platform))
                if sourceID == first { now += min(timeout, 4.5); throw PlayerIssue("fixture failure") }
                return route(candidate, sourceID: sourceID)
            }, stage: { _, _, _ in })
        var platformLoads: [UUID] = []
        recovery.setSourcePlatformsLoader { id in
            platformLoads.append(id)
            return [.netease, .kugou, .qq]
        }
        let found = try await recovery.next()
        precondition(found?.sourceID == second)
        precondition(resolved.contains { $0.0 == first && $0.1 == .kugou })
        precondition(resolved.first { $0.0 == second }?.1 == .netease,
                     "新音源应优先尝试原曲平台")
        precondition(events.first == "search:kg", "当前脚本应跳过已经失败的原平台")
        precondition(events.contains("resolve:\(second):original"), "新音源必须直接尝试原曲平台")
        precondition(platformLoads == [first, second])
        precondition(recovery.deadline == 90 && OnlinePlaybackRecovery.sourceLimit == 30)
        precondition(recovery.startupDeadline <= now + OnlinePlaybackRecovery.startupLimit)
        recovery.acceptDefaultRevision(42)
        precondition(recovery.defaultRevision == 42, "起播成功后应允许恢复轮接纳新默认 revision")

        var searched = [MusicPlatform: Int]()
        var emptyLoads: [UUID] = []
        var cacheNow: TimeInterval = 0
        let cacheRecovery = OnlinePlaybackRecovery(entryID: UUID(), original: original,
            sources: [first, second, third, fourth].map { PlaybackSourceDescriptor(id: $0, name: "source", fingerprint: "fixture") },
            initiallyFailedPlatform: .netease, skipOriginalFirstSource: true,
            now: { cacheNow },
            search: { _, platform in searched[platform, default: 0] += 1; cacheNow += 1; return [] },
            resolve: { _, _, _ in cacheNow += 1; throw PlayerIssue("fixture source failure") })
        cacheRecovery.setSourcePlatformsLoader { id in emptyLoads.append(id); return [.kugou, .qq, .kuwo, .netease, .qishui] }
        let exhausted = try await cacheRecovery.next()
        precondition(exhausted == nil)
        precondition(emptyLoads == [first, second, third, fourth], "不能用固定三音源上限截断已导入音源")
        precondition(searched.values.allSatisfy { $0 == 1 }, "多个脚本应复用同平台的目录搜索结果")

        let manySources = (0..<8).map { _ in PlaybackSourceDescriptor(id: UUID(), name: "source", fingerprint: "fixture") }
        var totalTime: TimeInterval = 0
        var spentBySource: [UUID: TimeInterval] = [:]
        var triedSources = Set<UUID>()
        let budgetRecovery = OnlinePlaybackRecovery(entryID: UUID(), original: original, sources: manySources,
            initiallyFailedPlatform: .netease, skipOriginalFirstSource: true,
            now: { totalTime },
            search: { _, platform in [track(platform.rawValue, "budget-\(platform.rawValue)")] },
            resolve: { candidate, sourceID, timeout in
                precondition(timeout > 0 && timeout <= 4.5)
                totalTime += timeout
                spentBySource[sourceID, default: 0] += timeout
                triedSources.insert(sourceID)
                throw PlayerIssue("fixture failure")
            })
        budgetRecovery.setSourcePlatformsLoader { _ in [.netease, .kugou, .qq, .kuwo, .qishui] }
        let budgetResult = try await budgetRecovery.next()
        precondition(budgetResult == nil && totalTime <= 90.001)
        precondition(spentBySource.values.allSatisfy { $0 <= 30.001 }, "单音源解析总耗时不可超过 30 秒")
        precondition(triedSources.count <= 8)

        let quickSources = (0..<5).map { _ in PlaybackSourceDescriptor(id: UUID(), name: "quick", fingerprint: "fixture") }
        var quickAttempts = Set<UUID>()
        let noFixedSourceCap = OnlinePlaybackRecovery(entryID: UUID(), original: original, sources: quickSources,
            initiallyFailedPlatform: .netease, skipOriginalFirstSource: true,
            search: { _, _ in [track("kg", "quick-match")] },
            resolve: { candidate, sourceID, _ in
                precondition(candidate.source == "kg")
                quickAttempts.insert(sourceID)
                throw PlayerIssue("fixture quick failure")
            })
        noFixedSourceCap.setSourcePlatformsLoader { _ in [.kugou] }
        let noMatch = try await noFixedSourceCap.next()
        precondition(noMatch == nil)
        precondition(quickAttempts.count == 5, "恢复不能硬性限制为三个音源")

        var progress = OnlineMusicPlaybackProgress(attemptID: UUID(), now: 0, position: 0,
                                                   limits: .init(startup: 8, stalled: 25, seeking: 8))
        precondition(progress.sample(now: 8, position: 0, seeking: false, playing: false) == .startup)
        precondition(progress.sample(now: 9, position: 1, seeking: false, playing: true) == nil)
        precondition(progress.hasConfirmedProgress)
        precondition(progress.sample(now: 34, position: 1, seeking: false, playing: true) == .stalled)

        var playbackLog = PlaybackLogState()
        playbackLog.select(entryID: UUID(), track: original)
        playbackLog.record(.netease, status: .resolving, sourceID: first, sourceName: "脚本甲")
        playbackLog.record(.netease, status: .playing, sourceID: first, sourceName: "脚本甲")
        playbackLog.record(.netease, status: .searching, sourceID: second, sourceName: "脚本乙")
        playbackLog.recordDefaultSave(.failed)
        precondition(playbackLog.steps.count == 2 && playbackLog.steps[1].sourceName == "脚本乙")
        precondition(playbackLog.defaultSave == .failed)
        print("OnlinePlaybackRecoverySmoke: source order and 30/90s budget passed")
    }
}

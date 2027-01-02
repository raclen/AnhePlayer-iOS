import Foundation

// 只约束默认 320k 的自动下载；单曲手选和播放音质不走这里。
enum DownloadFallbackPolicy {
    static let target: PlaybackQuality = .high
    static let totalBudget: TimeInterval = 15
    static let lookupBudget: TimeInterval = 4

    static func isAutomatic(original: Track, requestedQuality: PlaybackQuality?, preferredQuality: PlaybackQuality) -> Bool {
        requestedQuality == nil && preferredQuality == target && OnlinePlaybackMatch.eligible(original)
    }

    // 脚本明确报告更高档位时保留；只有低档或未报告时按脚本实际选择的档位判断。
    static func originalNeedsFallback(_ resolution: DownloadResolution) -> Bool {
        if let reported = resolution.resolvedQuality {
            return reported == PlaybackQuality.standard.rawValue
        }
        return resolution.attemptedQuality == PlaybackQuality.standard.rawValue
    }

    static func acceptsTarget(_ resolution: DownloadResolution, quality: PlaybackQuality = DownloadFallbackPolicy.target) -> Bool {
        resolution.requestedQuality == quality.rawValue && resolution.attemptedQuality == quality.rawValue
            && (resolution.resolvedQuality == nil || resolution.resolvedQuality == quality.rawValue)
    }

    static func platforms(original: Track, supported: Set<MusicPlatform>) -> [MusicPlatform] {
        let ordered: [MusicPlatform] = [.kugou, .qq, .kuwo, .netease, .qishui]
        let own = MusicPlatform(rawValue: original.source)
        return ordered.filter { $0 != own && supported.contains($0) }
    }

    static func keyword(for original: Track) -> String {
        ([original.title.trimmingCharacters(in: .whitespacesAndNewlines)] + OnlinePlaybackMatch.artistTokens(original.artist))
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}

@MainActor
final class DownloadSourceMatcher {
    struct Match {
        let track: Track
        let resolution: DownloadResolution
    }

    typealias Search = @MainActor (String, MusicPlatform) async throws -> [Track]
    typealias Resolve = @MainActor (Track, TimeInterval) async throws -> DownloadResolution
    private let search: Search
    private let resolve: Resolve
    private let now: @MainActor () -> TimeInterval
    private let budget: TimeInterval

    init(search: @escaping Search, resolve: @escaping Resolve,
         now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         budget: TimeInterval = DownloadFallbackPolicy.totalBudget) {
        self.search = search
        self.resolve = resolve
        self.now = now
        self.budget = budget
    }

    // 同一已选脚本、同一曲目匹配规则；只返回严格同曲且明确只请求目标档位的候选。
    func findAlternative(for original: Track, supportedPlatforms: Set<MusicPlatform>) async throws -> Match? {
        let keyword = DownloadFallbackPolicy.keyword(for: original)
        guard !keyword.isEmpty else { return nil }
        let deadline = now() + budget
        for platform in DownloadFallbackPolicy.platforms(original: original, supported: supportedPlatforms) {
            try Task.checkCancellation()
            let searchTime = min(DownloadFallbackPolicy.lookupBudget, deadline - now())
            guard searchTime > 0 else { return nil }
            let found: [Track]
            do {
                found = try await timed(searchTime) { try await self.search(keyword, platform) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                continue
            }
            try Task.checkCancellation()
            for candidate in OnlinePlaybackMatch.candidates(found, for: original, platform: platform) {
                let remaining = deadline - now()
                guard remaining > 0 else { return nil }
                do {
                    let limit = min(DownloadFallbackPolicy.lookupBudget, remaining)
                    let resolution = try await timed(limit) { try await self.resolve(candidate, limit) }
                    try Task.checkCancellation()
                    if DownloadFallbackPolicy.acceptsTarget(resolution) {
                        return Match(track: candidate, resolution: resolution)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    continue
                }
            }
        }
        return nil
    }

    private struct Timeout: Error {}

    private func timed<T: Sendable>(_ seconds: TimeInterval,
                                    _ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        guard seconds > 0 else { throw Timeout() }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw Timeout()
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw CancellationError() }
            return value
        }
    }
}

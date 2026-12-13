import Foundation

// 只判断当前原生播放项的时间轴；URL 解析由 LXRuntime 的独立超时负责。
struct OnlineMusicPlaybackProgress {
    enum Failure: Equatable { case startup, stalled, seeking }

    struct Limits {
        var startup: TimeInterval = 18
        var stalled: TimeInterval = 25
        var seeking: TimeInterval = 18
        var minimumAdvance: TimeInterval = 0.25
    }

    let attemptID: UUID
    private let limits: Limits
    private var deadline: TimeInterval
    private var anchor: TimeInterval?
    private var seekStarted: TimeInterval?
    private(set) var hasConfirmedProgress = false
    private(set) var lastProgressPosition: TimeInterval?
    private(set) var lastProgressTime: TimeInterval?

    init(attemptID: UUID, now: TimeInterval, position: TimeInterval?, limits: Limits = Limits()) {
        self.attemptID = attemptID; self.limits = limits
        deadline = now + limits.startup
        anchor = Self.valid(position)
    }

    var linkRetryDeadline: TimeInterval? { seekStarted == nil ? deadline : nil }

    // 暂停时销毁检测器，恢复时以实际时间重新建基线；seek 跳跃本身不算起播。
    mutating func sample(now: TimeInterval, position: TimeInterval?, seeking: Bool, playing: Bool = true) -> Failure? {
        let position = Self.valid(position)
        if seeking {
            if seekStarted == nil { seekStarted = now }
            anchor = position
            return now - seekStarted! >= limits.seeking ? .seeking : nil
        }
        if seekStarted != nil {
            seekStarted = nil; anchor = position
            deadline = now + (hasConfirmedProgress ? limits.stalled : limits.startup)
            return nil
        }
        if !playing {
            // 等待期间的定位/时钟修正只能重建基线，不能确认起播或延长停滞预算。
            anchor = position
            return now >= deadline ? (hasConfirmedProgress ? .stalled : .startup) : nil
        }
        if let position {
            if let previous = anchor, position - previous >= limits.minimumAdvance {
                hasConfirmedProgress = true; lastProgressPosition = position; lastProgressTime = now
                anchor = position; deadline = now + limits.stalled
            } else if anchor == nil {
                anchor = position
            }
            // 未经 seek 的反向抖动不降低进展基线，来回修正同一时间不能无限续期。
        }
        return now >= deadline ? (hasConfirmedProgress ? .stalled : .startup) : nil
    }

    private static func valid(_ value: TimeInterval?) -> TimeInterval? {
        value.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
}

enum PlaybackItemFailureOwnership {
    // 重复歌曲、单曲循环也按原生项的独立 attempt 判断，不仅比较队列条目或歌曲 ID。
    static func accepts(_ failed: UUID, current: UUID?, lastActive: UUID?) -> Bool {
        failed == (current ?? lastActive)
    }
}

struct ExpiredAudioLink: Error {
    static func canRefresh(httpStatus: Int) -> Bool { [401, 403, 410].contains(httpStatus) }

    static func matchesRequest(_ target: URL, _ reported: URL?) -> Bool {
        guard var original = URLComponents(url: target, resolvingAgainstBaseURL: false), original.scheme?.lowercased() == "https",
              let reported, var event = URLComponents(url: reported, resolvingAgainstBaseURL: false) else { return false }
        original.fragment = nil; event.fragment = nil
        guard let expected = original.url, let actual = event.url else { return false }
        return expected == actual
    }

    static func confirmsNativeFailure(status: Int, domain: String, comment: String?) -> Bool {
        if domain == "HTTP" || domain == "HTTPErrorDomain" { return canRefresh(httpStatus: status) }
        // AVFoundation 的负数状态码不是 HTTP 状态；只认原生日志明确报告的 HTTP 状态，不读取或回显其余文本。
        guard domain == "CoreMediaErrorDomain" || domain == "AVFoundationErrorDomain", let comment else { return false }
        return String(comment.prefix(256)).range(
            of: #"\bHTTP(?:/\d(?:\.\d)?)?(?:\s+response)?[ :]+\s*(?:401|403|410)\b"#,
            options: [.caseInsensitive, .regularExpression]
        ) != nil
    }
}

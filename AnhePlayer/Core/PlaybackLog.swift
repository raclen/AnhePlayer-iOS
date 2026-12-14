import Foundation

// 仅供当前进程展示：不接受地址、脚本异常、凭据或检索词，也不参与曲库持久化。
enum PlaybackLogPlatform: String, Equatable, Sendable {
    case kugou = "kg", qq = "tx", kuwo = "kw", netease = "wy", qishui = "qs"
    case local, downloaded, demo, radio, unknown

    init(source: String) { self = Self(rawValue: source) ?? .unknown }

    var title: String {
        switch self {
        case .kugou: return "酷狗"
        case .qq: return "QQ 音乐"
        case .kuwo: return "酷我"
        case .netease: return "网易云"
        case .qishui: return "汽水音乐"
        case .local: return "本地音乐"
        case .downloaded: return "已下载文件"
        case .demo: return "离线试听"
        case .radio: return "电台"
        case .unknown: return "未知来源"
        }
    }
}

enum PlaybackLogStatus: Equatable, Sendable {
    case searching, resolving, loading, playing, paused, failed, noMatch, cancelled

    var title: String {
        switch self {
        case .searching: return "正在搜索"
        case .resolving: return "正在取址"
        case .loading: return "正在缓冲"
        case .playing: return "正在播放"
        case .paused: return "已暂停"
        case .failed: return "失败"
        case .noMatch: return "没有同曲候选"
        case .cancelled: return "已取消"
        }
    }
}

enum PlaybackLogFailure: Equatable, Sendable {
    case initialize, search, resolve, media, startupTimeout, stallTimeout

    var title: String {
        switch self {
        case .initialize: return "音源初始化失败"
        case .search: return "搜索失败"
        case .resolve: return "取址失败"
        case .media: return "原生播放失败"
        case .startupTimeout: return "起播超时"
        case .stallTimeout: return "播放停滞超时"
        }
    }
}

struct PlaybackLogStep: Equatable, Sendable {
    let sourceID: UUID?
    let sourceName: String?
    let platform: PlaybackLogPlatform
    var status: PlaybackLogStatus
    var failures: [PlaybackLogFailure] = []
}

struct PlaybackLogState: Equatable, Sendable {
    enum DefaultSave: Equatable, Sendable { case saved, failed }
    private(set) var entryID: UUID?
    private(set) var originalPlatform: PlaybackLogPlatform = .unknown
    private(set) var currentPlatform: PlaybackLogPlatform?
    private(set) var originalTitle = ""
    private(set) var originalArtist = ""
    private(set) var steps: [PlaybackLogStep] = []
    private(set) var defaultSave: DefaultSave?

    mutating func select(entryID: UUID?, track: Track?) {
        guard self.entryID != entryID else { return }
        self.entryID = entryID
        originalPlatform = PlaybackLogPlatform(source: track?.source ?? "")
        originalTitle = track?.title ?? ""; originalArtist = track?.artist ?? ""
        currentPlatform = nil; steps = []; defaultSave = nil
    }

    mutating func record(_ platform: PlaybackLogPlatform, status: PlaybackLogStatus,
                         failure: PlaybackLogFailure? = nil, newAttempt: Bool = false,
                         sourceID: UUID? = nil, sourceName: String? = nil) {
        guard entryID != nil else { return }
        let previous = steps.last
        let effectiveSourceID = sourceID ?? previous?.sourceID
        let effectiveSourceName = sourceName ?? previous?.sourceName
        if newAttempt || previous?.platform != platform || previous?.sourceID != effectiveSourceID || steps.isEmpty {
            // 最多 8 个脚本及各平台候选，保留有界的有序轨迹。
            if steps.count == 128 { steps.removeFirst() }
            steps.append(PlaybackLogStep(sourceID: effectiveSourceID, sourceName: effectiveSourceName,
                                         platform: platform, status: status))
        } else { steps[steps.count - 1].status = status }
        if let failure, !steps[steps.count - 1].failures.contains(failure) {
            steps[steps.count - 1].failures.append(failure)
        }
        // 解析成功只是 loading，只有原生时间轴确认后才更新实际播放平台。
        if status == .playing { currentPlatform = platform }
        else if status != .paused { currentPlatform = nil }
    }

    mutating func recordDefaultSave(_ result: DefaultSave) { defaultSave = result }
}

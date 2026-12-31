import Combine
import Foundation

// 只给可确认的错误打固定码，不从本地化提示、脚本返回或系统异常正文推断原因。
enum DiagnosticCode: String, Sendable {
    case unknown, cancelled, network, offline, timeout
    case accessDenied = "access_denied", fileRead = "file_read", fileMissing = "file_missing"
    case wrongExtension = "wrong_extension", notFile = "not_regular_file", tooLarge = "size_limit"
    case invalidPlaylist = "invalid_playlist", badGzip = "invalid_gzip", emptyPlaylist = "empty_playlist"
    case entryLimit = "entry_limit", unsupportedHLS = "unsupported_hls"
    case noSource = "no_source", unsupportedPlatform = "unsupported_platform", sourceNotReady = "source_not_ready"
    case initTimeout = "init_timeout", resolveTimeout = "resolve_timeout", scriptFailure = "script_failure"
    case playerRejected = "player_rejected", saveFailed = "save_failed", audioSession = "audio_session"
    case media, resolve, initialize, search
    case startupTimeout = "startup_timeout", stallTimeout = "stall_timeout", seekTimeout = "seek_timeout"
    case recoveryTimeout = "recovery_timeout", noMatch = "no_match"

    static func playback(_ failure: PlaybackLogFailure) -> Self {
        switch failure {
        case .initialize: return .initialize
        case .search: return .search
        case .resolve: return .resolve
        case .media: return .media
        case .startupTimeout: return .startupTimeout
        case .stallTimeout: return .stallTimeout
        }
    }

    static func classify(_ error: Error) -> Self {
        if let issue = error as? PlayerIssue { return issue.diagnosticCode ?? .unknown }
        if error is CancellationError { return .cancelled }
        if let url = error as? URLError {
            switch url.code {
            case .cancelled: return .cancelled
            case .notConnectedToInternet: return .offline
            case .timedOut: return .timeout
            case .fileDoesNotExist: return .fileMissing
            case .noPermissionsToReadFile: return .accessDenied
            default: return .network
            }
        }
        if let cocoa = error as? CocoaError {
            switch cocoa.code {
            case .userCancelled: return .cancelled
            case .fileReadNoSuchFile: return .fileMissing
            case .fileReadNoPermission: return .accessDenied
            case .fileReadUnknown, .fileReadCorruptFile: return .fileRead
            default: break
            }
        }
        return .unknown
    }
}

@MainActor
final class AppDiagnostics: ObservableObject {
    static let shared = AppDiagnostics()

    enum Area: String {
        case app = "App", search = "Search", discovery = "Discovery", radio = "Radio", library = "LocalMusic"
        case playlistImport = "PlaylistImport", playlists = "Playlists", playlist = "PlaylistDetail"
        case settings = "Settings", source = "LXSource", player = "Player", downloads = "Downloads", backup = "WebDAV"
        case playbackSettings = "PlaybackSettings", audioEffects = "AudioEffects", presentation = "LyricsCover"
        case extensions = "Extensions", radioSettings = "RadioSettings", diagnostics = "Diagnostics", about = "About"
        case charts = "Charts", popularPlaylists = "PopularPlaylists", netease = "Netease", qq = "QQMusic"
        case radioList = "RadioList", favorites = "Favorites", recent = "Recent"
    }

    enum Level: String { case debug = "D", info = "I", warning = "W", error = "E" }

    enum Event: String {
        case launch, restoreFinished = "restore_finished", active, inactive, background
        case page = "screen_open", start, success, failure, cancelled
        case importFile = "import_file", importLink = "import_link", activate = "source_validate"
        case chooseFiles = "picker_requested", pickerShown = "picker_shown", filesSelected = "picker_selected"
        case filePickerClosed = "picker_closed", pickerCancelled = "picker_cancelled"
        case previewStarted = "preview_start", previewReady = "preview_ready", previewFailed = "preview_failed"
        case importSaved = "import_saved", importFailed = "import_failed"
        case filePreparing = "file_prepare", fileCopying = "file_copy", audioConverting = "audio_convert"
        case audioValidating = "audio_validate", audioMetadata = "audio_metadata", localSaving = "library_save", libraryRefreshing = "library_refresh"
        case play = "play_request", resolving = "resolve_start", resolved = "resolve_ready", resolveFailed = "resolve_failed"
        case playbackFailed = "playback_failed", playing, recovery = "recovery_start"
        case queueOpen = "queue_open", queueRows = "queue_rows", queueDrag = "queue_drag"
        case pageLoaded = "page_loaded", pageFailed = "page_failed"

        var level: Level {
            switch self {
            case .failure, .previewFailed, .importFailed, .playbackFailed, .pageFailed: return .error
            case .resolveFailed, .recovery: return .warning
            case .page, .filePickerClosed, .queueRows, .queueDrag, .filePreparing, .fileCopying, .audioConverting,
                 .audioValidating, .audioMetadata, .localSaving, .libraryRefreshing, .resolving, .resolved: return .debug
            default: return .info
            }
        }
    }

    enum Mode: String { case lx, m3u, link, current, prefetch, recovery }
    enum FileType: String { case lxmc, json, m3u, m3u8, other }

    struct Trace {
        fileprivate let id: Int
        fileprivate let mode: Mode
        fileprivate let start: TimeInterval
    }

    struct Entry: Identifiable {
        let id: Int
        let level: Level
        let line: String
    }

    @Published private(set) var entries: [Entry] = []
    private(set) var dropped = 0
    private var sequence = 0
    private var operation = 0
    let capacity: Int
    private let clock: () -> TimeInterval
    private let started: TimeInterval
    private let startedAt: String
    private let time: DateFormatter

    init(capacity: Int = 300, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.capacity = min(300, max(1, capacity))
        self.clock = clock
        started = clock()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSxxx"
        startedAt = formatter.string(from: Date())
        formatter.dateFormat = "HH:mm:ss.SSS"
        time = formatter
    }

    // 仅本次进程内递增的操作号，绝不复用歌曲、队列、音源或账号的业务标识。
    func newTrace(_ mode: Mode) -> Trace {
        operation += 1
        return Trace(id: operation, mode: mode, start: clock())
    }

    func record(_ area: Area, _ action: Event, count: Int? = nil, index: Int? = nil, trace: Trace? = nil,
                platform: PlaybackLogPlatform? = nil, fileType: FileType? = nil, tracks: Int? = nil,
                reason: DiagnosticCode? = nil) {
        let now = clock()
        let event = reason == .cancelled ? Event.cancelled : action
        sequence += 1
        var line = "[\(time.string(from: Date()))][\(event.level.rawValue)][\(area.rawValue)] event=\(event.rawValue)"
        line += " seq=\(sequence) t_ms=\(Int(max(0, now - started) * 1000))"
        if let trace {
            line += " op=\(trace.id) mode=\(trace.mode.rawValue) elapsed_ms=\(Int(max(0, now - trace.start) * 1000))"
        }
        if let platform { line += " platform=\(platform.rawValue)" }
        if let fileType { line += " type=\(fileType.rawValue)" }
        if let count { line += " count=\(count)" }
        if let index { line += " index=\(index)" }
        if let tracks { line += " tracks=\(tracks)" }
        if let reason { line += " reason=\(reason.rawValue)" }
        else if event.level == .error { line += " reason=unknown" }
        if entries.count == capacity { entries.removeFirst(); dropped += 1 }
        entries.append(Entry(id: sequence, level: event.level, line: line))
    }

    func clear() { dropped = 0; entries.removeAll() }

    func report(version: String, build: String, system: OperatingSystemVersion) -> String {
        func number(_ text: String) -> String {
            guard (1...32).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }) else { return "unknown" }
            return text
        }
        let os = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        let header = ["AnhePlayer \(number(version)) (\(number(build))) | iOS \(os) | runtime_log_v2",
                      "started=\(startedAt) entries=\(entries.count) capacity=\(capacity) dropped=\(dropped) order=oldest_first index_base=0"]
        return (header + entries.map(\.line)).joined(separator: "\n")
    }
}

enum AppRelease {
    static let website = URL(string: "https://github.com/raclen/AnhePlayer-iOS/releases/latest")!
    private static let endpoint = URL(string: "https://api.github.com/repos/raclen/AnhePlayer-iOS/releases/latest")!
    private static let session = Web.session(allowsRedirects: false, resourceTimeout: 12)

    static func latest() async throws -> String {
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, _) = try await Web.read(request, using: session) { response in
            guard response.statusCode == 200 else { throw PlayerIssue("暂时无法检查更新。") }
        }
        return try version(in: data)
    }

    static func version(in data: Data) throws -> String {
        guard let release = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              release["draft"] as? Bool == false, release["prerelease"] as? Bool == false,
              let tag = release["tag_name"] as? String, tag.hasPrefix("v"),
              components(String(tag.dropFirst())) != nil,
              let assets = release["assets"] as? [[String: Any]],
              assets.contains(where: { isValidIPAAsset($0, tag: tag) }) else {
            throw PlayerIssue("未找到含有效 IPA 的正式版本。")
        }
        return String(tag.dropFirst())
    }

    // 发布 IPA 同时兼容旧命名 <tag>-unsigned.ipa 与现行命名 <tag>-build<构建号>-unsigned.ipa。
    private static func isValidIPAAsset(_ asset: [String: Any], tag: String) -> Bool {
        guard asset["state"] as? String == "uploaded", let size = asset["size"] as? Int, size > 0,
              let name = asset["name"] as? String else { return false }
        let prefix = "AnhePlayer-iOS-\(tag)"
        let suffixMarker = "-unsigned.ipa"
        guard name.hasPrefix(prefix), name.hasSuffix(suffixMarker),
              name.count >= prefix.count + suffixMarker.count else { return false }
        let middle = name.dropFirst(prefix.count).dropLast(suffixMarker.count)
        if middle.isEmpty { return true }
        guard middle.hasPrefix("-build") else { return false }
        let build = middle.dropFirst("-build".count)
        return (1...9).contains(build.utf8.count) && build.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let a = components(candidate), let b = components(current) else { return false }
        return b.lexicographicallyPrecedes(a)
    }

    private static func components(_ value: String) -> [Int]? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part -> Int? in
            guard (1...9).contains(part.utf8.count), part.utf8.allSatisfy({ (48...57).contains($0) }),
                  part.count == 1 || part.first != "0" else { return nil }
            return Int(part)
        }
        return numbers.count == 3 && parts.count == 3 ? numbers : nil
    }
}

import Foundation

// 在选择回调里取得授权，跨越选择窗关闭和后台复制；最后一个使用者退出后才释放。
final class LocalMusicImportAccess: @unchecked Sendable {
    private let scoped: [URL]

    init(_ urls: [URL]) {
        scoped = Array(Set(urls)).filter { $0.startAccessingSecurityScopedResource() }
    }

    deinit { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
}

final class LocalMusicImportCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func check() throws {
        lock.lock(); let value = cancelled; lock.unlock()
        if value { throw CancellationError() }
        try Task.checkCancellation()
    }
    // 只在锁内决定提交是否已开始，不持锁做磁盘 I/O。
    // 取消禁止新的提交；取消前已获准的原子写入可完成，不能强行中断并破坏已有文件。
    func commit<T>(_ work: () throws -> T) throws -> T {
        lock.lock()
        let permitted = !cancelled && !Task.isCancelled
        lock.unlock()
        guard permitted else { throw CancellationError() }
        return try work()
    }
}

enum LocalMusicImportPhase: String {
    case preparing = "正在准备所选文件…"
    case copying = "正在复制音频到应用…"
    case converting = "正在转换 WMA…"
    case validating = "正在检查音频…"
    case readingTags = "正在读取音频资料…"
    case saving = "正在保存本地歌曲…"
    case refreshing = "正在更新本地曲库…"
}

// 暂存目录由实际执行复制的工作者拥有，超时后的迟到工作不能写入正式曲库。
final class LocalMusicImportDirectory: @unchecked Sendable {
    let url: URL
    private let root: URL

    init(root: URL) throws {
        self.root = root.standardizedFileURL
        url = root.appendingPathComponent(".incoming-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }

    deinit {
        guard url.standardizedFileURL.deletingLastPathComponent().path == root.path,
              url.lastPathComponent.hasPrefix(".incoming-") else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

enum LocalMusicCloudFile {
    enum State { case local, ready, waiting, failed }

    static func prepare(_ url: URL) async throws {
        func state() throws -> State {
            var fresh = url
            fresh.removeAllCachedResourceValues()
            let values = try fresh.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                                           .ubiquitousItemDownloadingErrorKey])
            guard values.isUbiquitousItem == true else { return .local }
            if values.ubiquitousItemDownloadingError != nil { return .failed }
            switch values.ubiquitousItemDownloadingStatus {
            case .current?, .downloaded?: return .ready
            default: return .waiting
            }
        }
        try await wait(state: state, start: { try FileManager.default.startDownloadingUbiquitousItem(at: url) })
    }

    // 非 iCloud 提供方仍走文件协调；不对它调用 iCloud 专用下载接口。
    static func wait(seconds: TimeInterval = 30, pollNanoseconds: UInt64 = 200_000_000,
                     state: () throws -> State, start: () throws -> Void) async throws {
        try Task.checkCancellation()
        switch try state() {
        case .local, .ready: return
        case .failed: throw PlayerIssue("云端音频下载失败，请先在「文件」App 下载到本机后重试。")
        case .waiting: break
        }
        try start()
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while true {
            try Task.checkCancellation()
            switch try state() {
            case .local, .ready: return
            case .failed: throw PlayerIssue("云端音频下载失败，请先在「文件」App 下载到本机后重试。")
            case .waiting: break
            }
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw PlayerIssue("云端音频尚未下载完成，请先在「文件」App 下载到本机后重试。")
            }
            try await Task.sleep(nanoseconds: pollNanoseconds)
        }
    }
}

import Combine
import Foundation

@MainActor
final class AppDiagnostics: ObservableObject {
    static let shared = AppDiagnostics()

    enum Area: String, CaseIterable {
        case home = "首页", search = "搜索", discovery = "在线发现", radio = "电台", library = "我的音乐"
        case settings = "设置", source = "洛雪音源", player = "播放器", downloads = "下载", backup = "WebDAV"
    }

    enum Event: String {
        case page = "打开页面", start = "开始", success = "成功", failure = "失败", cancelled = "取消"
        case importFile = "导入文件", importLink = "导入链接", activate = "验证音源"
        case chooseFiles = "打开文件选择器", filesSelected = "文件选择已确认"
        case filePickerClosed = "文件选择窗口已关闭"
        case filePreparing = "准备所选文件", fileCopying = "复制所选音频", audioConverting = "转换所选音频"
        case audioValidating = "检查音频", audioMetadata = "读取音频资料", localSaving = "保存本地歌曲", libraryRefreshing = "更新本地曲库"
        case play = "请求播放", resolveFailed = "取流失败", playbackFailed = "播放失败", playing = "实际起播"
        case queueOpen = "打开队列", queueRows = "队列数据就绪", queueDrag = "手动滑动队列"
        case pageLoaded = "读取列表", pageFailed = "读取列表失败"
    }

    struct Entry: Identifiable {
        let id = UUID()
        let line: String
    }

    @Published private(set) var entries: [Entry] = []
    private let capacity: Int
    private let clock: () -> TimeInterval
    private let started: TimeInterval

    init(capacity: Int = 40, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.capacity = min(40, max(1, capacity)); self.clock = clock; started = clock()
    }

    // 入口不接受自由文本、Error、URL 或业务 ID；导出只包含受控字段。
    func record(_ area: Area, _ event: Event, count: Int? = nil, index: Int? = nil) {
        let seconds = Int(max(0, clock() - started))
        var text = "+\(seconds)s | \(area.rawValue) · \(event.rawValue)"
        if let count { text += " · 项数 \(count)" }
        if let index { text += " · 索引 \(index)" }
        if entries.count == capacity { entries.removeFirst() }
        entries.append(.init(line: text))
    }

    func clear() { entries.removeAll() }

    func report(version: String, build: String, system: OperatingSystemVersion) -> String {
        let systemVersion = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        return (["AnhePlayer \(version) (\(build)) · iOS \(systemVersion)", "本次运行记录（由早到晚，索引从 0 开始）"]
                + (entries.isEmpty ? ["暂无记录"] : entries.map(\.line))).joined(separator: "\n")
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

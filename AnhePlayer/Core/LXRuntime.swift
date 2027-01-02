import CommonCrypto
import CryptoKit
import Foundation
import JavaScriptCore
import Security

// JSContext 和 JSValue 只在该实例的串行队列上访问。不同脚本不共享 VM、定时器或网络会话。
final class LXRuntime {
    private let queue = DispatchQueue(label: "anhe.lx.worker", qos: .userInitiated)
    private let session: URLSession
    private var context: JSContext?
    private var bridge: JSValue?
    private var requests: [String: Task<Void, Never>] = [:]
    private var requestOwners: [String: String] = [:]
    private var timers: [String: DispatchWorkItem] = [:]
    private var timerOwners: [String: String] = [:]
    private typealias Reply = (Result<String, Error>) -> Void
    private var pending: [String: Reply] = [:]
    private var initializationProgress: InitializationProgress?
    private(set) var supportedPlatforms: Set<MusicPlatform> = []
    // 仅记录同一脚本声明可请求 320k 下载的平台，供默认下载的跨平台同曲匹配。
    private(set) var download320Platforms: Set<MusicPlatform> = []

    init(session: URLSession = Web.session()) { self.session = session }

    private final class InitializationProgress {
        enum Stage: String {
            case waitingWorker = "等待音源工作队列"
            case creatingEnvironment = "创建脚本运行环境"
            case installingBridge = "安装原生音源桥"
            case executingScript = "执行音源脚本"
            case executingCallback = "执行初始化异步回调"
            case waitingDeclaration = "等待脚本发送 inited 就绪声明"
            case waitingHandler = "等待脚本注册 request 解析回调"
            case confirmingReady = "确认脚本就绪通知"
        }
        private let lock = NSLock()
        private var stage: Stage = .waitingWorker
        func update(_ stage: Stage) { lock.lock(); self.stage = stage; lock.unlock() }
        var timeoutMessage: String {
            lock.lock(); let current = stage; lock.unlock()
            // 只返回固定阶段，不读取 JSValue，也不回显脚本、网络地址或凭据。
            return "音源初始化超过 15 秒（阶段：\(current.rawValue)）。可重试；若反复出现，请反馈此阶段、音源版本及 iOS 版本。"
        }
    }

    private final class Once {
        private let lock = NSLock()
        private var action: Reply?
        private var result: Result<String, Error>?
        var finished: Bool { lock.lock(); defer { lock.unlock() }; return result != nil }
        func connect(_ action: @escaping Reply) {
            lock.lock()
            if let result { lock.unlock(); action(result) }
            else { self.action = action; lock.unlock() }
        }
        func send(_ result: Result<String, Error>) {
            lock.lock()
            guard self.result == nil else { lock.unlock(); return }
            self.result = result; let action = self.action; self.action = nil; lock.unlock()
            action?(result)
        }
    }

    private func perform(id: String, seconds: TimeInterval, initialization: InitializationProgress? = nil,
                         work: @escaping (LXRuntime) throws -> Void) async throws -> String {
        let once = Once()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                once.connect { continuation.resume(with: $0) }
                // 即使用户导入的脚本同步卡住，也不要让界面无限等待。
                let timeout = DispatchWorkItem { [weak self] in
                    let message = initialization?.timeoutMessage ?? "音源解析超时，请重试或更换脚本。"
                    let error = PlayerIssue(message, code: initialization == nil ? .resolveTimeout : .initTimeout)
                    once.send(.failure(error))
                    self?.queue.async { [weak self] in self?.finishOwner(id, .failure(error)) }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: timeout)
                queue.async {
                    guard !once.finished else { timeout.cancel(); return }
                    self.pending[id] = { timeout.cancel(); once.send($0) }
                    guard !once.finished else { self.finishOwner(id, .failure(CancellationError())); return }
                    do { try work(self) } catch { self.finishOwner(id, .failure(error)) }
                }
            }
        }, onCancel: { [weak self] in
            // 即使脚本同步阻塞串行队列，调用者也立即结束；资源在该队列可执行时按归属清理。
            once.send(.failure(CancellationError()))
            self?.queue.async { [weak self] in self?.finishOwner(id, .failure(CancellationError())) }
        })
    }

    private func finishOwner(_ owner: String, _ result: Result<String, Error>) {
        pending.removeValue(forKey: owner)?(result)
        if owner == "init" { initializationProgress = nil }
        // 不能关闭共享 session：下一首预取和下载可同时使用同一个脚本运行时。
        for id in requestOwners.compactMap({ $0.value == owner ? $0.key : nil }) {
            requestOwners[id] = nil; requests.removeValue(forKey: id)?.cancel()
        }
        for id in timerOwners.compactMap({ $0.value == owner ? $0.key : nil }) {
            timerOwners[id] = nil; timers.removeValue(forKey: id)?.cancel()
        }
        _ = bridge?.invokeMethod("cancelOwner", withArguments: [owner])
        context?.exception = nil
    }

    static func validatedExternalURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 1024, !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            return nil
        }
        return url
    }

    func start(script: String, name: String, bootstrap: String,
               onUpdateAlert: (@Sendable (String, URL?) -> Void)? = nil) async throws {
        let progress = InitializationProgress()
        _ = try await perform(id: "init", seconds: 15, initialization: progress) { runtime in
            runtime.initializationProgress = progress
            progress.update(.creatingEnvironment)
            guard let js = JSContext() else { throw PlayerIssue("无法创建音源运行环境。", code: .initialize) }
            runtime.context = js
            // 顶层脚本执行完再确认 init，防止先发 inited 后抛错的脚本被持久化。
            let finish: @convention(block) (String, Bool, String) -> Void = { [weak runtime] id, ok, value in
                runtime?.queue.async { [weak runtime] in
                    guard let runtime, runtime.pending[id] != nil else { return }
                    if id == "init", ok {
                        progress.update(.confirmingReady)
                        if runtime.bridge?.invokeMethod("ready", withArguments: [])?.toBool() == true {
                            // 不能因初始化成功取消脚本已经安排的后台预热。
                            runtime.pending.removeValue(forKey: id)?(.success(value))
                            runtime.initializationProgress = nil
                        } else {
                            runtime.finishOwner(id, .failure(PlayerIssue("此音源没有注册歌曲解析回调。", code: .sourceNotReady)))
                        }
                    } else { runtime.finishOwner(id, ok ? .success(value) : .failure(PlayerIssue(value, code: .scriptFailure))) }
                }
            }
            let http: @convention(block) (String, String, String, String) -> Void = { [weak runtime] id, url, options, owner in
                runtime?.http(id, url, options, owner: owner)
            }
            let cancel: @convention(block) (String) -> Void = { [weak runtime] id in
                runtime?.requests.removeValue(forKey: id)?.cancel(); runtime?.timers.removeValue(forKey: id)?.cancel()
                runtime?.requestOwners[id] = nil; runtime?.timerOwners[id] = nil
            }
            let timer: @convention(block) (String, Double, String) -> Void = { [weak runtime] id, delay, owner in
                guard let runtime else { return }
                let item = DispatchWorkItem { [weak runtime] in
                    runtime?.timers[id] = nil; runtime?.timerOwners[id] = nil
                    runtime?.invoke("tick", [id, owner], owner: owner)
                }
                runtime.timers[id] = item
                runtime.timerOwners[id] = owner
                runtime.queue.asyncAfter(deadline: .now() + delay / 1000, execute: item)
            }
            let md5: @convention(block) (String) -> String = { Insecure.MD5.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
            let random: @convention(block) (Int) -> String = { count in
                guard count > 0, count <= 65536 else { return "" }
                var bytes = [UInt8](repeating: 0, count: count)
                guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { return "" }
                return Data(bytes).base64EncodedString()
            }
            let aes: @convention(block) (String, String, String, String) -> String = { encryptAES($0, $1, $2, $3) }
            let updateAlert: @convention(block) (String, String) -> Void = { [weak runtime] log, rawURL in
                guard runtime != nil else { return }
                let cleanLog = log.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanLog.isEmpty else { return }
                onUpdateAlert?(String(cleanLog.prefix(1024)), Self.validatedExternalURL(rawURL))
            }
            // 显式交付 Objective-C block，避免回调经 Any 集合装箱后丢失可调用类型。
            let host: [String: AnyObject] = ["finish": finish as AnyObject, "http": http as AnyObject,
                                           "cancel": cancel as AnyObject, "timer": timer as AnyObject,
                                           "md5": md5 as AnyObject, "random": random as AnyObject, "aes": aes as AnyObject,
                                           "updateAlert": updateAlert as AnyObject]
            let meta = ["name": name, "description": annotation("description", script), "version": annotation("version", script),
                        "author": annotation("author", script), "homepage": annotation("homepage", script), "rawScript": script]
            progress.update(.installingBridge)
            runtime.bridge = js.evaluateScript(bootstrap)?.call(withArguments: [host, meta])
            guard js.exception == nil, runtime.bridge?.isObject == true else { throw PlayerIssue("内置音源桥初始化失败。", code: .initialize) }
            progress.update(.executingScript)
            js.evaluateScript(script)
            guard js.exception == nil else { throw PlayerIssue("脚本加载时出错，请确认它是兼容的洛雪移动端音源。", code: .scriptFailure) }
            runtime.updateInitializationProgress()
            let declared = runtime.bridge?.invokeMethod("supportedPlatforms", withArguments: [])?.toArray() as? [String] ?? []
            runtime.supportedPlatforms = Set(declared.compactMap { raw in
                raw == "qishui" ? .qishui : MusicPlatform(rawValue: raw)
            })
            let downloads = runtime.bridge?.invokeMethod("downloadPlatforms", withArguments: ["320k"])?.toArray() as? [String] ?? []
            runtime.download320Platforms = Set(downloads.compactMap { raw in
                raw == "qishui" ? .qishui : MusicPlatform(rawValue: raw)
            })
        }
    }

    func resolve(_ info: MusicInfo, preferredQuality: PlaybackQuality = .high, timeout: TimeInterval = 35) async throws -> PlaybackAddress {
        let json = String(decoding: try JSONEncoder().encode(info), as: UTF8.self)
        let id = UUID().uuidString
        let text = try await perform(id: id, seconds: timeout) { runtime in runtime.invoke("resolve", [id, json, preferredQuality.rawValue], owner: id) }
        try Task.checkCancellation()
        struct Packet: Decodable { let url: String; let ekey: String? }
        if let data = text.data(using: .utf8), let packet = try? JSONDecoder().decode(Packet.self, from: data) {
            return try Web.playbackAddress(packet.url, explicitEkey: packet.ekey)
        }
        return try Web.playbackAddress(text)
    }

    func downloadPlan(_ info: MusicInfo, preferredQuality: PlaybackQuality? = nil, timeout: TimeInterval = 35) async throws -> DownloadQualityPlan {
        let json = String(decoding: try JSONEncoder().encode(info), as: UTF8.self)
        let id = UUID().uuidString
        let text = try await perform(id: id, seconds: timeout) { runtime in
            runtime.invoke("downloadPlan", [id, json, preferredQuality == .high ? "320k" : ""], owner: id)
        }
        try Task.checkCancellation()
        return try JSONDecoder().decode(DownloadQualityPlan.self, from: Data(text.utf8))
    }

    func resolveDownload(_ info: MusicInfo, requestedQuality: PlaybackQuality?, preferredQuality: PlaybackQuality,
                         timeout: TimeInterval = 35) async throws -> DownloadResolution {
        let json = String(decoding: try JSONEncoder().encode(info), as: UTF8.self)
        let id = UUID().uuidString
        let text = try await perform(id: id, seconds: timeout) { runtime in
            runtime.invoke("resolveDownload", [id, json, preferredQuality.rawValue, requestedQuality?.rawValue ?? ""], owner: id)
        }
        try Task.checkCancellation()
        return try downloadResolution(from: text, manualRequest: requestedQuality)
    }

    func resolveDownloadTarget(_ info: MusicInfo, target: PlaybackQuality, timeout: TimeInterval = 35) async throws -> DownloadResolution {
        let json = String(decoding: try JSONEncoder().encode(info), as: UTF8.self)
        let id = UUID().uuidString
        let text = try await perform(id: id, seconds: timeout) { runtime in
            runtime.invoke("resolveDownloadTarget", [id, json, target.rawValue], owner: id)
        }
        try Task.checkCancellation()
        return try downloadResolution(from: text, manualRequest: target)
    }

    private struct DownloadPacket: Decodable {
        let url: String
        let requestedQuality: String?
        let attemptedQuality: String?
        let resolvedQuality: String?
        let ekey: String?
    }

    private func downloadResolution(from text: String, manualRequest: PlaybackQuality?) throws -> DownloadResolution {
        let packet = try JSONDecoder().decode(DownloadPacket.self, from: Data(text.utf8))
        func knownQuality(_ raw: String?) -> String? { raw.flatMap(PlaybackQuality.init(rawValue:))?.rawValue }
        return DownloadResolution(address: try Web.playbackAddress(packet.url, explicitEkey: packet.ekey),
                                  requestedQuality: manualRequest?.rawValue ?? knownQuality(packet.requestedQuality),
                                  attemptedQuality: knownQuality(packet.attemptedQuality), resolvedQuality: knownQuality(packet.resolvedQuality))
    }

    func close() {
        session.invalidateAndCancel()
        queue.async {
            self.requests.values.forEach { $0.cancel() }; self.requests.removeAll()
            self.timers.values.forEach { $0.cancel() }; self.timers.removeAll()
            self.requestOwners.removeAll(); self.timerOwners.removeAll()
            self.pending.values.forEach { $0(.failure(CancellationError())) }; self.pending.removeAll()
            self.initializationProgress = nil
            self.bridge = nil; self.context = nil
        }
    }

    private func invoke(_ name: String, _ args: [Any], owner: String) {
        if owner == "init" { initializationProgress?.update(.executingCallback) }
        let result = bridge?.invokeMethod(name, withArguments: args)
        // reply/tick 返回 false 表示 JS 已拦住同步异常；原生调用异常也只结束其所属等待。
        let failed = context?.exception != nil || result == nil || (result?.isBoolean == true && result?.toBool() == false)
        context?.exception = nil
        guard failed, !owner.isEmpty else {
            if owner == "init" { updateInitializationProgress() }
            return
        }
        let message = owner == "init" ? "脚本在初始化回调中出错，请检查音源版本或兼容性。" : "音源回调出错，请重试或更换脚本。"
        finishOwner(owner, .failure(PlayerIssue(message, code: .scriptFailure)))
    }

    private func updateInitializationProgress() {
        guard let progress = initializationProgress else { return }
        switch bridge?.invokeMethod("initializationState", withArguments: [])?.toString() {
        case "waiting-handler": progress.update(.waitingHandler)
        case "ready": progress.update(.confirmingReady)
        default: progress.update(.waitingDeclaration)
        }
    }

    private func http(_ id: String, _ url: String, _ json: String, owner: String) {
        let session = self.session
        requestOwners[id] = owner
        requests[id] = Task { [weak self] in
            var response = "", message = ""
            do {
                guard let options = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { throw PlayerIssue("音源请求格式无效。") }
                let (data, http) = try await Web.read(Web.scriptRequest(url: url, options: options), using: session)
                let body: Any = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) ?? (String(data: data, encoding: .utf8) ?? "")
                let headers = http.allHeaderFields.reduce(into: [String: String]()) { $0[String(describing: $1.key).lowercased()] = String(describing: $1.value) }
                let packet: [String: Any] = ["body": body, "headers": headers, "statusCode": http.statusCode, "statusMessage": HTTPURLResponse.localizedString(forStatusCode: http.statusCode)]
                response = String(decoding: try JSONSerialization.data(withJSONObject: packet), as: UTF8.self)
            } catch { message = (error as? PlayerIssue)?.message ?? "音源网络请求失败。" }
            let args = [id, message, response, owner]
            self?.queue.async { [weak self] in
                guard let self, self.requests.removeValue(forKey: id) != nil else { return }
                self.requestOwners[id] = nil
                self.invoke("reply", args, owner: owner)
            }
        }
    }
}

func annotation(_ key: String, _ script: String) -> String {
    for line in script.prefix(8192).split(whereSeparator: { $0.isNewline }) {
        let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t/*"))
        let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        if parts.count == 2, parts[0] == "@\(key)" { return String(parts[1].prefix(160)) }
    }
    return ""
}

private func encryptAES(_ text: String, _ mode: String, _ key64: String, _ iv64: String) -> String {
    guard let input = Data(base64Encoded: text), let key = Data(base64Encoded: key64), key.count == kCCKeySizeAES128,
          let iv = Data(base64Encoded: iv64), mode == "aes-128-ecb" || (mode == "aes-128-cbc" && iv.count == kCCBlockSizeAES128) else { return "!" }
    let capacity = input.count + kCCBlockSizeAES128
    var output = Data(count: capacity), written = 0
    let status = output.withUnsafeMutableBytes { dest in
        input.withUnsafeBytes { src in key.withUnsafeBytes { k in iv.withUnsafeBytes { vector in
            CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(mode == "aes-128-ecb" ? kCCOptionECBMode : kCCOptionPKCS7Padding),
                    k.baseAddress, key.count, vector.baseAddress, src.baseAddress, input.count, dest.baseAddress, capacity, &written)
        } } }
    }
    return status == kCCSuccess ? Data(output.prefix(written)).base64EncodedString() : "!"
}

import AVFoundation
import Foundation

/// 将 QMC 加密资源映射为 AVFoundation 可按任意字节范围读取的明文字节流。
/// 密钥仅保存在内存中的 QmcStreamCipher 里，不做任何磁盘缓存或日志输出。
final class QmcStreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let schemePrefix = "anhe-qmc-"

    let sourceURL: URL
    private let cipher: any QmcStreamCipher
    private let onResourceSize: @Sendable (Int64?) -> Void
    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: (UUID, Task<Void, Never>)] = [:]

    init(sourceURL: URL, cipher: any QmcStreamCipher, onResourceSize: @escaping @Sendable (Int64?) -> Void) {
        self.sourceURL = sourceURL
        self.cipher = cipher
        self.onResourceSize = onResourceSize
    }

    /// 还原自定义 scheme 背后的原始 HTTPS 地址，供链接过期刷新与错误匹配使用。
    static func originURL(from url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme.hasPrefix(schemePrefix),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = String(scheme.dropFirst(schemePrefix.count))
        return components.url
    }

    func customAssetURL() -> URL? {
        guard let scheme = sourceURL.scheme?.lowercased(), scheme == "https",
              var components = URLComponents(url: sourceURL, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = Self.schemePrefix + scheme
        return components.url
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let dataRequest = loadingRequest.dataRequest else {
            loadingRequest.finishLoading(with: PlayerIssue("QMC 资源请求无效。"))
            return false
        }
        let key = ObjectIdentifier(loadingRequest)
        let token = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.removeTask(for: key, token: token) }
            do {
                try await self.stream(loadingRequest: loadingRequest, dataRequest: dataRequest)
            } catch is CancellationError {
                if !loadingRequest.isCancelled { loadingRequest.finishLoading(with: PlayerIssue("QMC 音频读取已取消。")) }
            } catch {
                if !loadingRequest.isCancelled { loadingRequest.finishLoading(with: error) }
            }
        }
        lock.lock()
        tasks[key] = (token, task)
        lock.unlock()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        lock.lock()
        let task = tasks.removeValue(forKey: ObjectIdentifier(loadingRequest))?.1
        lock.unlock()
        task?.cancel()
    }

    private func removeTask(for key: ObjectIdentifier, token: UUID) {
        lock.lock()
        if tasks[key]?.0 == token { tasks.removeValue(forKey: key) }
        lock.unlock()
    }

    private struct RangeHeader {
        let start: Int64
        let end: Int64
        let total: Int64?
    }

    private static func parseRange(_ value: String) -> RangeHeader? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let body = trimmed.dropFirst(6).trimmingCharacters(in: .whitespaces)
        let parts = body.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let totalPart = parts[1].trimmingCharacters(in: .whitespaces)
        let total: Int64?
        if totalPart == "*" {
            total = nil
        } else {
            guard let parsed = Int64(totalPart), parsed > 0 else { return nil }
            total = parsed
        }
        let bounds = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]),
              start >= 0, end >= start else { return nil }
        if let total, end >= total { return nil }
        return RangeHeader(start: start, end: end, total: total)
    }

    private func stream(loadingRequest: AVAssetResourceLoadingRequest,
                        dataRequest: AVAssetResourceLoadingDataRequest) async throws {
        let start = max(0, dataRequest.requestedOffset)
        let current = dataRequest.currentOffset
        let offset = max(0, current != 0 ? current : start)
        let requestedLength = Int64(max(0, dataRequest.requestedLength))
        let requestedEnd: Int64
        if dataRequest.requestsAllDataToEndOfResource || requestedLength >= Int64.max - start {
            requestedEnd = Int64.max
        } else {
            requestedEnd = start + requestedLength
        }
        let wantsAll = requestedEnd == Int64.max
        var remaining = wantsAll ? Int64.max : max(0, requestedEnd - offset)
        guard remaining > 0 else { loadingRequest.finishLoading(); return }

        var request = URLRequest(url: sourceURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=\(offset)-\(wantsAll ? "" : String(offset + remaining - 1))", forHTTPHeaderField: "Range")

        let client = QmcHTTPStream()
        let events = client.start(request: request)
        var iterator = events.makeAsyncIterator()

        guard case .response(let http)? = try await iterator.next() else {
            throw PlayerIssue("QMC 音频服务器没有响应。")
        }
        guard let finalURL = http.url, Web.secureURL(finalURL.absoluteString) != nil else {
            throw PlayerIssue("QMC 音频请求未返回有效的 HTTPS 响应。")
        }

        let total: Int64?
        var discard: Int64 = 0
        switch http.statusCode {
        case 206:
            guard let range = http.value(forHTTPHeaderField: "Content-Range").flatMap(Self.parseRange),
                  range.start == offset else {
                throw PlayerIssue("QMC 音频服务器返回了不匹配的字节范围。")
            }
            total = range.total
            if !wantsAll {
                remaining = min(remaining, range.end - range.start + 1)
            }
        case 200:
            // 服务器忽略 Range 时，丢弃偏移前的字节后继续按流解密。
            guard offset <= 256 * 1024 * 1024 else { throw PlayerIssue("QMC 音频偏移无效。") }
            discard = offset
            total = http.expectedContentLength > 0 ? http.expectedContentLength : nil
        default:
            if ExpiredAudioLink.canRefresh(httpStatus: http.statusCode) {
                // 携带原始 HTTP 响应，让播放器的"直链确认过期"仅对当前项触发一次换链重取。
                throw NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse,
                              userInfo: [NSLocalizedDescriptionKey: "音频链接已失效。", "HTTPURLResponse": http])
            }
            throw PlayerIssue("QMC 音频服务器返回异常（HTTP \(http.statusCode)）。")
        }
        if let total { onResourceSize(total) }

        if let info = loadingRequest.contentInformationRequest {
            info.contentType = QmcFormatDetector.utTypeIdentifier(forTargetExtension: QmcFormatDetector.targetExtension(for: sourceURL.absoluteString))
            info.isByteRangeAccessSupported = true
            if let total { info.contentLength = total }
        }

        var activeCipher: (any QmcStreamCipher)? = cipher
        var headerChecked = offset != 0
        var pending = Data()
        pending.reserveCapacity(32)
        var rawProbe = Data()
        rawProbe.reserveCapacity(16)
        var fileOffset = offset
        var responded: Int64 = 0

        func emit(_ data: Data, cipher: (any QmcStreamCipher)?) throws {
            guard !data.isEmpty else { return }
            let limited: Data
            if remaining == Int64.max {
                limited = data
            } else {
                limited = Data(data.prefix(Int(min(Int64(data.count), remaining))))
            }
            if limited.isEmpty { return }
            var bytes = [UInt8](limited)
            cipher?.decrypt(&bytes, startOffset: fileOffset)
            dataRequest.respond(with: Data(bytes))
            fileOffset += Int64(bytes.count)
            if remaining != Int64.max { remaining -= Int64(bytes.count) }
            responded += Int64(bytes.count)
        }

        while remaining > 0 {
            try Task.checkCancellation()
            if loadingRequest.isCancelled { throw CancellationError() }
            guard let event = try await iterator.next() else { break }
            guard case .data(var chunk) = event, !chunk.isEmpty else { continue }

            // 即使在偏移读取或 200 全量响应场景，也先用原始流头部识别服务端已解密的明文。
            if activeCipher != nil, rawProbe.count < 16 {
                rawProbe.append(contentsOf: chunk.prefix(16 - rawProbe.count))
                if rawProbe.count == 16, QmcAudioMagic.hasPlainAudioHeader([UInt8](rawProbe)) {
                    activeCipher = nil
                }
            }

            if discard > 0 {
                let drop = Int(min(discard, Int64(chunk.count)))
                chunk = Data(chunk.dropFirst(drop))
                discard -= Int64(drop)
                if chunk.isEmpty { continue }
            }

            if !headerChecked {
                pending.append(chunk)
                guard pending.count >= 16 else { continue }
                let probe = [UInt8](pending.prefix(16))
                var decryptedProbe = probe
                activeCipher?.decrypt(&decryptedProbe, startOffset: 0)
                if QmcAudioMagic.hasPlainAudioHeader(decryptedProbe) {
                    headerChecked = true
                } else if QmcAudioMagic.hasPlainAudioHeader(probe) {
                    // 上游已是明文音频但携带了冗余 ekey，自动旁路避免二次异或。
                    activeCipher = nil
                    headerChecked = true
                } else {
                    throw PlayerIssue("QMC 音频解密校验失败，密钥可能不匹配或文件不受支持。")
                }
                let buffered = pending
                pending = Data()
                try emit(buffered, cipher: activeCipher)
                continue
            }

            try emit(chunk, cipher: activeCipher)
        }

        // 短于 16 字节的极小资源收尾：仍校验一次文件头。
        if !headerChecked, !pending.isEmpty {
            var probe = [UInt8](pending)
            activeCipher?.decrypt(&probe, startOffset: 0)
            if !QmcAudioMagic.hasPlainAudioHeader(probe), QmcAudioMagic.hasPlainAudioHeader([UInt8](pending)) {
                activeCipher = nil
            }
            try emit(pending, cipher: activeCipher)
        }

        if !loadingRequest.isCancelled { loadingRequest.finishLoading() }
    }
}

/// 基于 URLSessionDataDelegate 的流式分块请求，避免整曲明文/密文一次性读入内存。
private final class QmcHTTPStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case response(HTTPURLResponse)
        case data(Data)
    }

    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<Event, Error>.Continuation?
    private var session: URLSession?

    func start(request: URLRequest) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { continuation in
            lock.lock()
            self.continuation = continuation
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.httpShouldSetCookies = false
            configuration.timeoutIntervalForResource = 90
            configuration.timeoutIntervalForRequest = 30
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            queue.name = "AnhePlayer.QmcHTTP"
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
            self.session = session
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                self?.finish()
            }
            session.dataTask(with: request).resume()
        }
    }

    private func finish() {
        lock.lock()
        let session = self.session
        self.session = nil
        self.continuation = nil
        lock.unlock()
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            lock.lock()
            let continuation = self.continuation
            lock.unlock()
            continuation?.finish(throwing: PlayerIssue("QMC 音频请求未返回有效的 HTTP 响应。"))
            completionHandler(.cancel)
            return
        }
        lock.lock()
        let continuation = self.continuation
        lock.unlock()
        continuation?.yield(.response(http))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let continuation = self.continuation
        lock.unlock()
        continuation?.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        lock.unlock()
        if let error, (error as NSError).code != NSURLErrorCancelled {
            continuation?.finish(throwing: error)
        } else {
            continuation?.finish()
        }
        finish()
    }
}

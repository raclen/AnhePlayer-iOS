import Foundation

struct PlaybackAddress: Sendable {
    let url: URL
    let upgradedToHTTPS: Bool
    var qmcCipher: (any QmcStreamCipher)? = nil
}

enum Web {
    static let catalog = session()
    static let sourceDownloads = session()
    private static let defaultReadLimit = 2 * 1024 * 1024

    static func secureURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func playbackAddress(_ text: String, explicitEkey: String? = nil) throws -> PlaybackAddress {
        let metadata = QmcFormatDetector.extractStreamMetadata(rawUrl: text, explicitEkey: explicitEkey)
        let raw = metadata.normalizedUrl
        // 只改播放地址的协议，保留音源返回的路径与签名参数。
        let upgraded = raw.prefix(7).lowercased() == "http://"
        let candidate = upgraded ? "https://\(raw.dropFirst(7))" : raw
        guard let url = secureURL(candidate) else { throw PlayerIssue("音源没有返回有效的 HTTPS 播放地址。") }
        let cipher: (any QmcStreamCipher)?
        if let ekey = metadata.ekey {
            guard let created = QmcMemoryKeyStore.shared.register(url: url.absoluteString, ekey: ekey) else {
                throw PlayerIssue("音源返回的 QMC 解密密钥无效，请更换音源或音质后重试。")
            }
            cipher = metadata.isQmcPath ? created : nil
        } else if metadata.isQmcPath {
            cipher = metadata.isQmc1 ? QmcStaticCipher.shared : QmcMemoryKeyStore.shared.findCipher(for: url.absoluteString)
        } else {
            cipher = nil
        }
        return PlaybackAddress(url: url, upgradedToHTTPS: upgraded, qmcCipher: cipher)
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        private let allowsRedirects: Bool
        init(allowsRedirects: Bool) { self.allowsRedirects = allowsRedirects }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(allowsRedirects && request.url.flatMap { Web.secureURL($0.absoluteString) } != nil ? request : nil)
        }
    }

    static func session(allowsRedirects: Bool = true, resourceTimeout: TimeInterval = 35) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil; config.urlCache = nil
        config.httpShouldSetCookies = false; config.timeoutIntervalForResource = resourceTimeout
        return URLSession(configuration: config, delegate: RedirectPolicy(allowsRedirects: allowsRedirects), delegateQueue: nil)
    }

    static func read(_ request: URLRequest, using session: URLSession, limit: Int = defaultReadLimit,
                     validateResponse: (HTTPURLResponse) throws -> Void = { _ in }) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { bytes.task.cancel(); throw PlayerIssue("不是有效的网络响应。") }
        do { try validateResponse(http) } catch { bytes.task.cancel(); throw error }
        let size = limit == defaultReadLimit ? "2 MB" : "\(limit / (1024 * 1024)) MiB"
        let tooLarge = PlayerIssue("网络响应超过 \(size) 限制。")
        guard response.expectedContentLength <= Int64(limit) else { bytes.task.cancel(); throw tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { bytes.task.cancel(); throw tooLarge }
            data.append(byte)
        }
        return (data, http)
    }

    static func scriptRequest(url text: String, options: [String: Any]) throws -> URLRequest {
        guard let url = secureURL(text) else { throw PlayerIssue("首版音源请求只支持 HTTPS。") }
        let timeout = min(30, max(1, (options["timeout"] as? Double ?? 15_000) / 1000))
        var req = URLRequest(url: url, timeoutInterval: timeout)
        let method = (options["method"] as? String ?? "GET").uppercased()
        guard ["GET", "POST", "HEAD", "PUT", "PATCH", "DELETE"].contains(method) else { throw PlayerIssue("音源请求方法不受支持。") }
        guard options["binary"] as? Bool != true else { throw PlayerIssue("音源需要未支持的二进制响应。") }
        req.httpMethod = method
        for (name, value) in options["headers"] as? [String: String] ?? [:] {
            guard !name.contains(":"), !name.contains(where: { $0.isNewline }), !value.contains(where: { $0.isNewline }) else { throw PlayerIssue("音源请求头无效。") }
            req.setValue(value, forHTTPHeaderField: name)
        }
        guard method != "GET" && method != "HEAD" else { return req }
        func encode(_ value: Any) throws -> String {
            if let s = value as? String { return s }
            let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
            return String(decoding: data, as: UTF8.self)
        }
        if let form = options["form"] as? [String: Any] {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
            let fields = try form.sorted(by: { $0.key < $1.key }).map { "\(escape($0.key))=\(escape(try encode($0.value)))" }
            req.httpBody = Data(fields.joined(separator: "&").utf8)
            req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        } else if let form = options["formData"] as? [String: Any] {
            let boundary = UUID().uuidString
            var body = ""
            for (key, value) in form {
                guard !key.contains("\""), !key.contains(where: { $0.isNewline }) else { throw PlayerIssue("表单字段无效。") }
                body += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(try encode(value))\r\n"
            }
            req.httpBody = Data((body + "--\(boundary)--\r\n").utf8)
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        } else if let body = options["body"] ?? options["data"] {
            req.httpBody = Data(try encode(body).utf8)
            if req.value(forHTTPHeaderField: "Content-Type") == nil {
                req.setValue(body is String ? "text/plain; charset=utf-8" : "application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
        }
        return req
    }
}

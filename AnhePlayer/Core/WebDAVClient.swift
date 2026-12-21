import Foundation
import Security

struct WebDAVConfiguration: Codable, Equatable, Sendable {
    let server: URL
    let username: String
    let password: String
    var autoSync: Bool

    init(address: String, username: String, password: String, autoSync: Bool) throws {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let server = try Self.normalizedServer(address)
        guard !username.isEmpty, !password.isEmpty, !username.contains(":"), username.utf8.count <= 512, password.utf8.count <= 2048,
              !username.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !password.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw PlayerIssue("请输入有效的 WebDAV 用户名与密码。")
        }
        self.server = server; self.username = username; self.password = password; self.autoSync = autoSync
    }

    static func normalizedServer(_ address: String) throws -> URL {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.utf8.count <= 2048, !address.contains("\\"),
              let url = Web.secureURL(address), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.percentEncodedQuery == nil, parts.percentEncodedFragment == nil,
              !address.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw PlayerIssue("请输入 HTTPS WebDAV 目录地址，不要在地址中附带账号、查询参数或片段。")
        }
        parts.scheme = "https"
        if !parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath += "/" }
        guard let server = parts.url else { throw PlayerIssue("WebDAV 地址无效。") }
        return server
    }
}

enum WebDAVKeychain {
    private static var record: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "cc.loc.anheplayer.ios.webdav",
         kSecAttrAccount as String: "configuration-v1", kSecAttrSynchronizable as String: false]
    }
    private static let unavailable = PlayerIssue("无法访问本机钥匙串；请解锁设备后重试。")

    static func load() throws -> WebDAVConfiguration? {
        var query = record
        var result: CFTypeRef? = nil
        query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let config = try? JSONDecoder().decode(WebDAVConfiguration.self, from: data) else { throw unavailable }
        return try .init(address: config.server.absoluteString, username: config.username, password: config.password, autoSync: config.autoSync)
    }

    static func save(_ config: WebDAVConfiguration) throws {
        let data = try JSONEncoder().encode(config)
        var attributes = record
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecSuccess { return }
        guard status == errSecDuplicateItem,
              SecItemUpdate(record as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess else { throw unavailable }
    }

    static func remove() throws {
        let status = SecItemDelete(record as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw unavailable }
    }
}

struct WebDAVClient {
    enum Resource {
        case backup, companion
        var name: String { self == .backup ? "AnhePlayerBackup.json" : "AnhePlayerSyncData.json" }
        var limit: Int { self == .backup ? WebDAVBackup.byteLimit : WebDAVCompanion.byteLimit }
    }
    struct RemoteFile: Sendable {
        let data: Data
        let etag: String?
    }

    private enum Missing: Error { case file }
    private static let transport = Web.session(allowsRedirects: false, resourceTimeout: 40)
    private let configuration: WebDAVConfiguration
    private let session: URLSession
    private var folder: URL { configuration.server.appendingPathComponent("AnhePlayer", isDirectory: true) }

    init(_ configuration: WebDAVConfiguration, session: URLSession? = nil) {
        self.configuration = configuration; self.session = session ?? Self.transport
    }

    func check() async throws {
        var request = request("PROPFIND", at: configuration.server)
        request.setValue("0", forHTTPHeaderField: "Depth")
        _ = try await Web.read(request, using: session) { response in
            guard [200, 204, 207].contains(response.statusCode) else { throw Self.issue(response.statusCode) }
        }
    }

    func read(resource: Resource = .backup) async throws -> RemoteFile? {
        do {
            let file = folder.appendingPathComponent(resource.name)
            let (data, response) = try await Web.read(request("GET", at: file), using: session, limit: resource.limit) { response in
                if response.statusCode == 404 { throw Missing.file }
                guard response.statusCode == 200 else { throw Self.issue(response.statusCode) }
            }
            return .init(data: data, etag: Self.strongETag(response.value(forHTTPHeaderField: "ETag")))
        } catch Missing.file { return nil }
    }

    func write(_ data: Data, replacing previous: RemoteFile?, resource: Resource = .backup) async throws {
        guard data.count <= resource.limit else { throw PlayerIssue("待上传的 WebDAV 备份过大。") }
        let file = folder.appendingPathComponent(resource.name)
        var upload = request("PUT", at: file)
        if let previous {
            guard let etag = Self.strongETag(previous.etag) else {
                throw PlayerIssue("服务器没有提供可校验的 ETag，已停止写入，避免覆盖其他设备的备份。")
            }
            upload.setValue(etag, forHTTPHeaderField: "If-Match")
        } else {
            _ = try await Web.read(request("MKCOL", at: folder), using: session) { response in
                guard [200, 201, 204, 405].contains(response.statusCode) else { throw Self.issue(response.statusCode) }
            }
            upload.setValue("*", forHTTPHeaderField: "If-None-Match")
        }
        upload.httpBody = data
        upload.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        _ = try await Web.read(upload, using: session) { response in
            guard [200, 201, 204].contains(response.statusCode) else { throw Self.issue(response.statusCode) }
        }
    }

    private func request(_ method: String, at url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = method
        let auth = Data("\(configuration.username):\(configuration.password)".utf8).base64EncodedString()
        request.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func strongETag(_ raw: String?) -> String? {
        guard let raw, (2...256).contains(raw.utf8.count), raw.first == "\"", raw.last == "\"",
              raw.utf8.dropFirst().dropLast().allSatisfy({ $0 == 0x21 || (0x23...0x7E).contains($0) }) else { return nil }
        return raw
    }

    private static func issue(_ status: Int) -> PlayerIssue {
        switch status {
        case 300..<400: return PlayerIssue("服务器要求重定向。为保护凭据，请填写最终 HTTPS WebDAV 地址。")
        case 401, 403: return PlayerIssue("WebDAV 拒绝访问，请检查账号、应用密码和目录权限。")
        case 409, 412, 423: return PlayerIssue("云端备份已变更、目录不正确或文件被锁定，请检查后重试。")
        default: return PlayerIssue("WebDAV 请求失败（HTTP \(status)）。")
        }
    }
}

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
    struct Target: Equatable, Sendable {
        enum Mode: Equatable, Sendable { case verified, legacyFallback }
        let folder: URL
        let mode: Mode
        var isLegacyFallback: Bool { mode == .legacyFallback }
    }

    private enum Missing: Error { case file }
    private static let transport = Web.session(allowsRedirects: false, resourceTimeout: 40)
    private static let directoryName = "AnhePlayer"
    private static let legacyFallbackStatuses: Set<Int> = [403, 405, 501]
    private static let nutstoreHost = "dav.jianguoyun.com"
    private let configuration: WebDAVConfiguration
    private let session: URLSession

    init(_ configuration: WebDAVConfiguration, session: URLSession? = nil) {
        self.configuration = configuration; self.session = session ?? Self.transport
    }

    static func candidateFolders(for configuration: WebDAVConfiguration) -> [URL] {
        let legacy = configuration.server.appendingPathComponent(directoryName, isDirectory: true)
        if explicitParentURL(for: configuration.server) != nil {
            return [configuration.server, legacy]
        }
        return [legacy]
    }

    private static func explicitParentURL(for server: URL) -> URL? {
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        let path = components.percentEncodedPath
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        let suffix = "/" + directoryName
        guard trimmed.hasSuffix(suffix) else { return nil }
        let parentPath = String(trimmed.dropLast(suffix.count)) + "/"
        components.percentEncodedPath = parentPath.isEmpty ? "/" : parentPath
        return components.url
    }

    private var legacyFolder: URL {
        configuration.server.appendingPathComponent(Self.directoryName, isDirectory: true)
    }
    private var explicitParent: URL? { Self.explicitParentURL(for: configuration.server) }

    func check() async throws {
        let status = try await collectionStatus(at: configuration.server)
        if status == 404, let parent = explicitParent {
            let parentStatus = try await collectionStatus(at: parent)
            guard Self.collectionReachable(parentStatus) else { throw Self.directoryIssue(parentStatus) }
            return
        }
        guard Self.collectionReachable(status) else { throw Self.directoryIssue(status) }
    }

    /// 每次同步/备份只调用一次；目录明确 404 且上级可访问时才创建。
    func prepareForWriting() async throws -> Target {
        guard let target = try await resolve(createDirectory: true) else {
            throw PlayerIssue("WebDAV 未能准备备份目录。")
        }
        return target
    }

    /// 恢复预览与测试连接只读：目录缺失时返回 nil，不创建目录也不发起文件 GET。
    func resolveForReading() async throws -> Target? {
        try await resolve(createDirectory: false)
    }

    private func resolve(createDirectory: Bool) async throws -> Target? {
        if let explicitParent {
            let singleStatus = try await collectionStatus(at: configuration.server)
            if Self.collectionReachable(singleStatus) {
                let legacyStatus = try await collectionStatus(at: legacyFolder)
                if Self.collectionReachable(legacyStatus) {
                    return Target(folder: legacyFolder, mode: .verified)
                }
                if legacyStatus == 404 {
                    return Target(folder: configuration.server, mode: .verified)
                }
                if Self.legacyFallbackStatuses.contains(legacyStatus) {
                    return Target(folder: legacyFolder, mode: .legacyFallback)
                }
                throw Self.directoryIssue(legacyStatus)
            }
            if singleStatus == 404 {
                // 单层已明确不存在时，旧双层作为其子目录不可能存在；不探测子目录，避免 409 AncestorsNotFound。
                guard createDirectory else { return nil }
                return try await createFolder(at: configuration.server, parent: explicitParent)
            }
            if Self.legacyFallbackStatuses.contains(singleStatus) {
                return Target(folder: legacyFolder, mode: .legacyFallback)
            }
            throw Self.directoryIssue(singleStatus)
        }
        let folder = legacyFolder
        let status = try await collectionStatus(at: folder)
        if Self.collectionReachable(status) {
            return Target(folder: folder, mode: .verified)
        }
        if status == 404 {
            guard createDirectory else { return nil }
            return try await createFolder(at: folder, parent: configuration.server)
        }
        if Self.legacyFallbackStatuses.contains(status) {
            return Target(folder: folder, mode: .legacyFallback)
        }
        throw Self.directoryIssue(status)
    }

    private func createFolder(at folder: URL, parent: URL) async throws -> Target {
        let parentStatus = try await collectionStatus(at: parent)
        guard Self.collectionReachable(parentStatus) else {
            throw PlayerIssue("WebDAV 上级目录无法访问（HTTP \(parentStatus)），请检查 WebDAV 地址和权限。")
        }
        let (_, response) = try await Web.read(request("MKCOL", at: folder), using: session) { _ in }
        let status = response.statusCode
        if (200..<300).contains(status) {
            return Target(folder: folder, mode: .verified)
        }
        if status == 405 || status == 409 {
            let after = try await collectionStatus(at: folder)
            if Self.collectionReachable(after) {
                return Target(folder: folder, mode: .verified)
            }
        }
        throw PlayerIssue("WebDAV 创建 AnhePlayer 目录失败（HTTP \(status)），请检查目录写入权限。")
    }

    func read(resource: Resource = .backup, from target: Target) async throws -> RemoteFile? {
        do {
            let file = target.folder.appendingPathComponent(resource.name)
            let (data, response) = try await Web.read(request("GET", at: file), using: session, limit: resource.limit) { response in
                if response.statusCode == 404 { throw Missing.file }
                guard response.statusCode == 200 else { throw Self.issue(response.statusCode) }
            }
            return .init(data: data, etag: Self.strongETag(response.value(forHTTPHeaderField: "ETag"), host: configuration.server.host))
        } catch Missing.file { return nil }
    }

    func write(_ data: Data, replacing previous: RemoteFile?, resource: Resource = .backup, to target: Target) async throws {
        guard data.count <= resource.limit else { throw PlayerIssue("待上传的 WebDAV 备份过大。") }
        let file = target.folder.appendingPathComponent(resource.name)
        var upload = request("PUT", at: file)
        if let previous {
            guard let etag = Self.strongETag(previous.etag, host: configuration.server.host) else {
                throw PlayerIssue("服务器没有提供可校验的 ETag，已停止写入，避免覆盖其他设备的备份。")
            }
            upload.setValue(etag, forHTTPHeaderField: "If-Match")
        } else {
            upload.setValue("*", forHTTPHeaderField: "If-None-Match")
        }
        upload.httpBody = data
        upload.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        _ = try await Web.read(upload, using: session) { response in
            guard [200, 201, 204].contains(response.statusCode) else { throw Self.issue(response.statusCode) }
        }
    }

    private func collectionStatus(at url: URL) async throws -> Int {
        var probe = request("PROPFIND", at: url)
        probe.setValue("0", forHTTPHeaderField: "Depth")
        let (_, response) = try await Web.read(probe, using: session) { _ in }
        return response.statusCode
    }

    private func request(_ method: String, at url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = method
        let auth = Data("\(configuration.username):\(configuration.password)".utf8).base64EncodedString()
        request.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func collectionReachable(_ status: Int) -> Bool {
        [200, 204, 207].contains(status)
    }

    static func strongETag(_ raw: String?, host: String?) -> String? {
        guard let raw else { return nil }
        let bytes = Array(raw.utf8)
        if (2...256).contains(bytes.count), bytes.first == 0x22, bytes.last == 0x22 {
            let valid = bytes.dropFirst().dropLast().allSatisfy { $0 == 0x21 || (0x23...0x7E).contains($0) }
            return valid ? raw : nil
        }
        guard host?.lowercased() == Self.nutstoreHost, (1...256).contains(bytes.count),
              bytes.allSatisfy({ byte in
                  (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte)
                      || (0x61...0x7A).contains(byte) || byte == 0x5F || byte == 0x2D
              }) else { return nil }
        return raw
    }

    private static func directoryIssue(_ status: Int) -> PlayerIssue {
        switch status {
        case 300..<400, 401, 403: return issue(status)
        default: return PlayerIssue("WebDAV 目录探测失败（HTTP \(status)）。")
        }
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

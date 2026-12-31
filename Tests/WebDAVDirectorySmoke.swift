import Foundation

/// 仅用本地 URLProtocol 模拟 WebDAV 服务；不访问真实远程，也不使用真实凭据。
enum WebDAVDirectorySmoke {
    @MainActor static func run() async throws {
        try checkETagRules()
        try await checkNutstoreFirstSync()
        try await checkExplicitDirectorySelection()
        try await checkCreateSafetyAndConcurrency()
        try await checkLegacyCompatibility()
        try await checkConnectionAndReadOnly()
        try await checkBaselineIdentity()
        print("WebDAV 目录解析：MKCOL 时机、单双层兼容、旧服回退、坚果云 ETag 与基线隔离通过")
    }

    private static func reply(_ status: Int, etag: String? = nil, body: Data = Data(),
                              headers: [String: String] = [:]) -> WebDAVDirectoryReply {
        var headers = headers
        if let etag { headers["ETag"] = etag }
        return .init(status: status, headers: headers, body: body)
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebDAVDirectoryFixtureProtocol.self]
        return URLSession(configuration: config)
    }

    private static func makeClient(_ address: String, session: URLSession) throws -> WebDAVClient {
        let profile = try WebDAVConfiguration(address: address, username: "fixture", password: "pass", autoSync: false)
        return WebDAVClient(profile, session: session)
    }

    private static func wirePath(_ url: URL) -> String {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
    }

    private static func checkETagRules() throws {
        let official = "dav.jianguoyun.com"
        precondition(WebDAVClient.strongETag("AbC_123-xyz", host: official) == "AbC_123-xyz")
        precondition(WebDAVClient.strongETag("AbC_123-xyz", host: "DAV.JIANGUOYUN.COM") == "AbC_123-xyz")
        precondition(WebDAVClient.strongETag("\"quoted\"", host: official) == "\"quoted\"")
        precondition(WebDAVClient.strongETag(String(repeating: "a", count: 256), host: official) != nil)
        precondition(WebDAVClient.strongETag(String(repeating: "a", count: 257), host: official) == nil)
        let officialInvalid: [String?] = [nil, "", "*", "W/\"weak\"", "W/abc", "abc.def", "abc=", "abc def",
                                          "\"unterminated", "abc/def", "abc\"def", "中文", "\"a\"b\""]
        for raw in officialInvalid {
            precondition(WebDAVClient.strongETag(raw, host: official) == nil,
                         "官方主机不得接受无效 ETag：\(String(describing: raw))")
        }
        precondition(WebDAVClient.strongETag("\"quoted\"", host: "dav.example.test") == "\"quoted\"")
        let strictInvalid: [String?] = [nil, "", "*", "W/\"weak\"", "AbC_123-xyz"]
        for raw in strictInvalid {
            precondition(WebDAVClient.strongETag(raw, host: "dav.example.test") == nil,
                         "非官方主机必须保持严格引号：\(String(describing: raw))")
        }
        precondition(WebDAVClient.strongETag("AbC_123-xyz", host: "dav.jianguoyun.com.evil.test") == nil)
        precondition(WebDAVClient.strongETag("AbC_123-xyz", host: nil) == nil)
    }

    private static func checkNutstoreFirstSync() async throws {
        let session = makeSession(); defer { session.invalidateAndCancel() }
        let client = try makeClient("https://dav.jianguoyun.com/dav/", session: session)
        let state = WebDAVRemoteState()
        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"):
                precondition(request.header("Depth") == "0")
                return reply(state.folderExists ? 207 : 404)
            case ("PROPFIND", "/dav/"):
                precondition(request.header("Depth") == "0")
                return reply(207)
            case ("MKCOL", "/dav/AnhePlayer/"):
                precondition(request.header("Depth") == nil)
                precondition(!state.folderExists)
                state.folderExists = true
                return reply(201)
            case ("GET", "/dav/AnhePlayer/AnhePlayerBackup.json"):
                guard state.folderExists else { return reply(409) }
                return state.fileExists ? reply(200, etag: state.etag, body: Data(#"{"version":1,"musicSheets":[]}"#.utf8)) : reply(404)
            case ("PUT", "/dav/AnhePlayer/AnhePlayerBackup.json"):
                guard state.folderExists else { return reply(409) }
                if state.fileExists {
                    precondition(request.header("If-Match") == state.etag && request.header("If-None-Match") == nil)
                    state.etag = state.etag == "AbC_123-xyz" ? "Second_789-xyz" : "Third_000-xyz"
                    return reply(204)
                }
                precondition(request.header("If-None-Match") == "*" && request.header("If-Match") == nil)
                state.fileExists = true
                return reply(201)
            default:
                preconditionFailure("未预期请求 \(request.method) \(request.path)")
            }
        }
        let target = try await client.prepareForWriting()
        precondition(wirePath(target.folder) == "/dav/AnhePlayer/" && !target.isLegacyFallback)
        var requests = WebDAVDirectoryFixtureProtocol.requests()
        precondition(requests.map(\.signature) == ["PROPFIND /dav/AnhePlayer/", "PROPFIND /dav/", "MKCOL /dav/AnhePlayer/"])
        precondition(requests.allSatisfy { $0.header("Authorization") == "Basic Zml4dHVyZTpwYXNz" })
        let absent = try await client.read(from: target); precondition(absent == nil)
        try await client.write(Data("{".utf8), replacing: nil, to: target)
        requests = WebDAVDirectoryFixtureProtocol.requests()
        precondition(requests.suffix(2).map(\.signature) == ["GET /dav/AnhePlayer/AnhePlayerBackup.json", "PUT /dav/AnhePlayer/AnhePlayerBackup.json"])
        precondition(requests.filter { $0.method == "MKCOL" }.count == 1)
        precondition(requests.last?.header("If-None-Match") == "*" && requests.last?.header("If-Match") == nil)

        let existing = try await client.read(from: target)
        precondition(existing?.etag == "AbC_123-xyz")
        try await client.write(Data("{\"version\":1}".utf8), replacing: existing, to: target)
        requests = WebDAVDirectoryFixtureProtocol.requests()
        precondition(requests.last?.header("If-Match") == "AbC_123-xyz" && requests.last?.header("If-None-Match") == nil)
        let updated = try await client.read(from: target)
        precondition(updated?.etag == "Second_789-xyz")
        try await client.write(Data("{\"version\":1,\"n\":2}".utf8), replacing: updated, to: target)
        requests = WebDAVDirectoryFixtureProtocol.requests()
        precondition(requests.last?.header("If-Match") == "Second_789-xyz" && requests.last?.header("If-None-Match") == nil)
        precondition(requests.filter { $0.method == "MKCOL" }.count == 1)

        state.folderExists = false; state.fileExists = false
        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(404)
            case ("PROPFIND", "/dav/"): return reply(207)
            default: preconditionFailure("只读目录缺失不得请求 \(request.method) \(request.path)")
            }
        }
        let readOnly = try await client.resolveForReading()
        precondition(readOnly == nil)
        precondition(WebDAVDirectoryFixtureProtocol.requests().map(\.signature) == ["PROPFIND /dav/AnhePlayer/"])

        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(207)
            case ("GET", "/dav/AnhePlayer/AnhePlayerBackup.json"): return reply(409)
            default: preconditionFailure("真实 GET 409 不得当缺失或建目录：\(request.method) \(request.path)")
            }
        }
        let existingTarget = try await client.prepareForWriting()
        do { _ = try await client.read(from: existingTarget); preconditionFailure("真实 GET 409 不能当文件缺失") }
        catch is PlayerIssue { }
        precondition(WebDAVDirectoryFixtureProtocol.requests().filter { $0.method == "MKCOL" || $0.method == "PUT" }.isEmpty)
    }

    private static func checkExplicitDirectorySelection() async throws {
        let session = makeSession(); defer { session.invalidateAndCancel() }
        let client = try makeClient("https://webdav.invalid/dav/AnhePlayer/", session: session)

        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(207)
            case ("PROPFIND", "/dav/AnhePlayer/AnhePlayer/"): return reply(404)
            case ("GET", "/dav/AnhePlayer/AnhePlayerBackup.json"): return reply(404)
            default: preconditionFailure("单层选择不得请求 \(request.method) \(request.path)")
            }
        }
        let single = try await client.prepareForWriting()
        precondition(wirePath(single.folder) == "/dav/AnhePlayer/" && !single.isLegacyFallback)
        let singleAbsent = try await client.read(from: single); precondition(singleAbsent == nil)

        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(207)
            case ("PROPFIND", "/dav/AnhePlayer/AnhePlayer/"): return reply(207)
            case ("GET", "/dav/AnhePlayer/AnhePlayer/AnhePlayerBackup.json"): return reply(404)
            default: preconditionFailure("旧双层选择不得请求 \(request.method) \(request.path)")
            }
        }
        let legacy = try await client.prepareForWriting()
        precondition(wirePath(legacy.folder) == "/dav/AnhePlayer/AnhePlayer/" && !legacy.isLegacyFallback)
        let legacyAbsent = try await client.read(from: legacy); precondition(legacyAbsent == nil)
        precondition(WebDAVDirectoryFixtureProtocol.requests().filter { $0.method == "MKCOL" }.isEmpty)

        // 单层明确 404 时不得再探测其子目录（旧双层）；真实服务可能返回 409 AncestorsNotFound。
        let state = WebDAVRemoteState()
        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(state.folderExists ? 207 : 404)
            case ("PROPFIND", "/dav/"): return reply(207)
            case ("MKCOL", "/dav/AnhePlayer/"):
                precondition(!state.folderExists)
                state.folderExists = true
                return reply(201)
            case ("GET", "/dav/AnhePlayer/AnhePlayerBackup.json"): return reply(404)
            default: preconditionFailure("单层创建不得请求 \(request.method) \(request.path)")
            }
        }
        let created = try await client.prepareForWriting()
        precondition(wirePath(created.folder) == "/dav/AnhePlayer/")
        precondition(WebDAVDirectoryFixtureProtocol.requests().map(\.signature) == [
            "PROPFIND /dav/AnhePlayer/", "PROPFIND /dav/", "MKCOL /dav/AnhePlayer/"
        ])

        state.folderExists = false
        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(404)
            default: preconditionFailure("只读解析不得请求 \(request.method) \(request.path)")
            }
        }
        let readOnly = try await client.resolveForReading()
        precondition(readOnly == nil)
        precondition(WebDAVDirectoryFixtureProtocol.requests().map(\.signature) == ["PROPFIND /dav/AnhePlayer/"])

        let hostOnly = try makeClient("https://AnhePlayer/", session: session)
        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/AnhePlayer/"): return reply(207)
            default: preconditionFailure("主机名不是目录路径：\(request.method) \(request.path)")
            }
        }
        let hostTarget = try await hostOnly.prepareForWriting()
        precondition(wirePath(hostTarget.folder) == "/AnhePlayer/" && hostTarget.folder.host?.lowercased() == "anheplayer")
        precondition(WebDAVDirectoryFixtureProtocol.requests().map(\.signature) == ["PROPFIND /AnhePlayer/"])
    }

    private static func checkCreateSafetyAndConcurrency() async throws {
        let session = makeSession(); defer { session.invalidateAndCancel() }
        let client = try makeClient("https://webdav.invalid/dav/", session: session)

        for parentStatus in [403, 404, 500] {
            WebDAVDirectoryFixtureProtocol.install { request in
                switch (request.method, request.path) {
                case ("PROPFIND", "/dav/AnhePlayer/"): return reply(404)
                case ("PROPFIND", "/dav/"): return reply(parentStatus)
                default: preconditionFailure("上级不可访问不得 MKCOL 或 GET：\(request.method) \(request.path)")
                }
            }
            do { _ = try await client.prepareForWriting(); preconditionFailure("上级不可访问必须失败") }
            catch is PlayerIssue { }
            precondition(WebDAVDirectoryFixtureProtocol.requests().filter { $0.method == "MKCOL" }.isEmpty)
        }

        for mkcol in [405, 409] {
            let state = WebDAVRemoteState()
            WebDAVDirectoryFixtureProtocol.install { request in
                switch (request.method, request.path) {
                case ("PROPFIND", "/dav/AnhePlayer/"): return reply(state.folderExists ? 207 : 404)
                case ("PROPFIND", "/dav/"): return reply(207)
                case ("MKCOL", "/dav/AnhePlayer/"):
                    state.folderExists = true
                    return reply(mkcol)
                default: preconditionFailure("未预期 \(request.method) \(request.path)")
                }
            }
            let target = try await client.prepareForWriting()
            precondition(wirePath(target.folder) == "/dav/AnhePlayer/")
            precondition(WebDAVDirectoryFixtureProtocol.requests().map(\.signature) == [
                "PROPFIND /dav/AnhePlayer/", "PROPFIND /dav/", "MKCOL /dav/AnhePlayer/", "PROPFIND /dav/AnhePlayer/"
            ])
        }

        for mkcol in [405, 409] {
            WebDAVDirectoryFixtureProtocol.install { request in
                switch (request.method, request.path) {
                case ("PROPFIND", "/dav/AnhePlayer/"): return reply(404)
                case ("PROPFIND", "/dav/"): return reply(207)
                case ("MKCOL", "/dav/AnhePlayer/"): return reply(mkcol)
                default: preconditionFailure("并发冲突但目录仍不存在不得继续请求 \(request.method) \(request.path)")
                }
            }
            do { _ = try await client.prepareForWriting(); preconditionFailure("并发冲突但目录仍不存在必须失败") }
            catch let error as PlayerIssue { precondition(error.message.contains("\(mkcol)")) }
            precondition(WebDAVDirectoryFixtureProtocol.requests().filter { $0.method == "PUT" || $0.method == "GET" }.isEmpty)
        }

        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(404)
            case ("PROPFIND", "/dav/"): return reply(207)
            case ("MKCOL", "/dav/AnhePlayer/"): return reply(500)
            default: preconditionFailure("MKCOL 500 不得再探测或读取：\(request.method) \(request.path)")
            }
        }
        do { _ = try await client.prepareForWriting(); preconditionFailure("MKCOL 500 必须失败") }
        catch let error as PlayerIssue { precondition(error.message.contains("500")) }

        WebDAVDirectoryFixtureProtocol.install { _ in preconditionFailure("超限上传不得发出请求") }
        let oversizedTarget = WebDAVClient.Target(folder: URL(string: "https://webdav.invalid/dav/AnhePlayer/")!, mode: .verified)
        do {
            try await client.write(Data(repeating: 0x41, count: WebDAVBackup.byteLimit + 1), replacing: nil, to: oversizedTarget)
            preconditionFailure("超限上传必须失败")
        } catch is PlayerIssue { }
    }

    private static func checkLegacyCompatibility() async throws {
        let session = makeSession(); defer { session.invalidateAndCancel() }
        let root = try makeClient("https://webdav.invalid/dav/", session: session)

        for status in [403, 405, 501] {
            let state = WebDAVRemoteState()
            WebDAVDirectoryFixtureProtocol.install { request in
                switch (request.method, request.path) {
                case ("PROPFIND", "/dav/AnhePlayer/"):
                    precondition(request.header("Depth") == "0")
                    return reply(status)
                case ("GET", "/dav/AnhePlayer/AnhePlayerBackup.json"):
                    return state.fileExists ? reply(200, etag: "\"legacy\"", body: Data("{}".utf8)) : reply(404)
                case ("PUT", "/dav/AnhePlayer/AnhePlayerBackup.json"):
                    if state.fileExists {
                        precondition(request.header("If-Match") == "\"legacy\"" && request.header("If-None-Match") == nil)
                    } else {
                        precondition(request.header("If-None-Match") == "*" && request.header("If-Match") == nil)
                        state.fileExists = true
                    }
                    return reply(204)
                default:
                    preconditionFailure("旧服回退不得探测/创建/换路径：\(request.method) \(request.path)")
                }
            }
            let target = try await root.prepareForWriting()
            precondition(wirePath(target.folder) == "/dav/AnhePlayer/" && target.isLegacyFallback)
            let missing = try await root.read(from: target); precondition(missing == nil)
            try await root.write(Data("{}".utf8), replacing: nil, to: target)
            let existing = try await root.read(from: target)
            precondition(existing?.etag == "\"legacy\"")
            try await root.write(Data("{\"v\":2}".utf8), replacing: existing, to: target)
            precondition(WebDAVDirectoryFixtureProtocol.requests().filter { $0.method == "MKCOL" }.isEmpty)
            precondition(WebDAVDirectoryFixtureProtocol.requests().filter { $0.method == "PROPFIND" }.count == 1)
        }

        for create in [true, false] {
            WebDAVDirectoryFixtureProtocol.install { request in
                switch (request.method, request.path) {
                case ("PROPFIND", "/dav/AnhePlayer/"): return reply(403)
                case ("GET", "/dav/AnhePlayer/AnhePlayerBackup.json"): return reply(409)
                default: preconditionFailure("真实 GET 409 不得当缺失或建目录：\(request.method) \(request.path)")
                }
            }
            let target: WebDAVClient.Target?
            if create { target = try await root.prepareForWriting() } else { target = try await root.resolveForReading() }
            guard let target else { preconditionFailure("旧服应返回精确路径") }
            do { _ = try await root.read(from: target); preconditionFailure("GET 409 必须报错") }
            catch is PlayerIssue { }
            precondition(WebDAVDirectoryFixtureProtocol.requests().filter { $0.method == "MKCOL" || $0.method == "PUT" }.isEmpty)
        }

        for status in [302, 401, 409, 500] {
            WebDAVDirectoryFixtureProtocol.install { request in
                switch (request.method, request.path) {
                case ("PROPFIND", "/dav/AnhePlayer/"):
                    return reply(status, headers: status == 302 ? ["Location": "https://redirect.invalid/next"] : [:])
                default: preconditionFailure("异常目录状态不得回退/建目录：\(request.method) \(request.path)")
                }
            }
            do { _ = try await root.prepareForWriting(); preconditionFailure("目录探测 \(status) 必须失败") }
            catch is PlayerIssue { }
            do { _ = try await root.resolveForReading(); preconditionFailure("只读目录探测 \(status) 必须失败") }
            catch is PlayerIssue { }
        }

        let explicit = try makeClient("https://webdav.invalid/dav/AnhePlayer/", session: session)
        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(403)
            case ("GET", "/dav/AnhePlayer/AnhePlayer/AnhePlayerBackup.json"):
                return reply(200, etag: "\"legacy\"", body: Data("{}".utf8))
            default: preconditionFailure("显式地址旧服回退必须使用旧双层精确路径：\(request.method) \(request.path)")
            }
        }
        let explicitTarget = try await explicit.prepareForWriting()
        precondition(wirePath(explicitTarget.folder) == "/dav/AnhePlayer/AnhePlayer/" && explicitTarget.isLegacyFallback)
        let explicitRemote = try await explicit.read(from: explicitTarget)
        precondition(explicitRemote?.etag == "\"legacy\"")
        precondition(WebDAVDirectoryFixtureProtocol.requests().filter { $0.method == "MKCOL" }.isEmpty)

        for status in [403, 405, 501] {
            WebDAVDirectoryFixtureProtocol.install { request in
                switch (request.method, request.path) {
                case ("PROPFIND", "/dav/AnhePlayer/"): return reply(207)
                case ("PROPFIND", "/dav/AnhePlayer/AnhePlayer/"): return reply(status)
                case ("GET", "/dav/AnhePlayer/AnhePlayer/AnhePlayerBackup.json"): return reply(404)
                default: preconditionFailure("旧双层探测 \(status) 不得换单层或建目录：\(request.method) \(request.path)")
                }
            }
            let target = try await explicit.prepareForWriting()
            precondition(wirePath(target.folder) == "/dav/AnhePlayer/AnhePlayer/" && target.isLegacyFallback)
            let absent = try await explicit.read(from: target); precondition(absent == nil)
            precondition(WebDAVDirectoryFixtureProtocol.requests().filter { $0.method == "MKCOL" }.isEmpty)
        }

        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(207)
            case ("PROPFIND", "/dav/AnhePlayer/AnhePlayer/"): return reply(500)
            default: preconditionFailure("旧双层探测 500 不得回退：\(request.method) \(request.path)")
            }
        }
        do { _ = try await explicit.prepareForWriting(); preconditionFailure("双层探测 500 必须失败") }
        catch is PlayerIssue { }
    }

    private static func checkConnectionAndReadOnly() async throws {
        let session = makeSession(); defer { session.invalidateAndCancel() }
        let root = try makeClient("https://webdav.invalid/dav/", session: session)
        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/"):
                precondition(request.header("Depth") == "0")
                return reply(207)
            default: preconditionFailure("测试连接只读：\(request.method) \(request.path)")
            }
        }
        try await root.check()
        precondition(WebDAVDirectoryFixtureProtocol.requests().map(\.signature) == ["PROPFIND /dav/"])

        let explicit = try makeClient("https://webdav.invalid/dav/AnhePlayer/", session: session)
        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(404)
            case ("PROPFIND", "/dav/"): return reply(207)
            default: preconditionFailure("测试连接不得建目录：\(request.method) \(request.path)")
            }
        }
        try await explicit.check()
        precondition(WebDAVDirectoryFixtureProtocol.requests().map(\.signature) == ["PROPFIND /dav/AnhePlayer/", "PROPFIND /dav/"])

        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(404)
            case ("PROPFIND", "/dav/"): return reply(403)
            default: preconditionFailure("未预期 \(request.method) \(request.path)")
            }
        }
        do { try await explicit.check(); preconditionFailure("父目录不可访问时测试连接应失败") }
        catch is PlayerIssue { }

        WebDAVDirectoryFixtureProtocol.install { request in
            switch (request.method, request.path) {
            case ("PROPFIND", "/dav/AnhePlayer/"): return reply(207)
            case ("PROPFIND", "/dav/AnhePlayer/AnhePlayer/"): return reply(404)
            case ("GET", "/dav/AnhePlayer/AnhePlayerBackup.json"): return reply(404)
            default: preconditionFailure("恢复预览只读：\(request.method) \(request.path)")
            }
        }
        let target = try await explicit.resolveForReading()
        precondition(target.map { wirePath($0.folder) } == "/dav/AnhePlayer/")
        guard let target else { preconditionFailure("应解析到单层目录") }
        let absent = try await explicit.read(from: target); precondition(absent == nil)
        precondition(WebDAVDirectoryFixtureProtocol.requests().filter { $0.method == "MKCOL" || $0.method == "PUT" }.isEmpty)
    }

    @MainActor private static func checkBaselineIdentity() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("webdav-directory-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let storage = directory.appendingPathComponent("bases.json")
        let bases = WebDAVCompanionBaselines(storageURL: storage)
        let username = "fixture"
        let singleFolder = URL(string: "https://webdav.invalid/dav/AnhePlayer/")!
        let doubleFolder = URL(string: "https://webdav.invalid/dav/AnhePlayer/AnhePlayer/")!
        let single = WebDAVClient.Target(folder: singleFolder, mode: .verified)
        let legacy = WebDAVClient.Target(folder: doubleFolder, mode: .verified)
        let rootConfig = try WebDAVConfiguration(address: "https://webdav.invalid/dav/", username: username, password: "pass", autoSync: false)
        let explicitConfig = try WebDAVConfiguration(address: "https://webdav.invalid/dav/AnhePlayer/", username: username, password: "pass", autoSync: false)
        precondition(WebDAVClient.candidateFolders(for: rootConfig).map(\.absoluteString) == ["https://webdav.invalid/dav/AnhePlayer/"])
        precondition(WebDAVClient.candidateFolders(for: explicitConfig).map(\.absoluteString) == [
            "https://webdav.invalid/dav/AnhePlayer/", "https://webdav.invalid/dav/AnhePlayer/AnhePlayer/"
        ])
        let hostOnly = try WebDAVConfiguration(address: "https://AnhePlayer/", username: username, password: "pass", autoSync: false)
        let hostFolders = WebDAVClient.candidateFolders(for: hostOnly)
        precondition(hostFolders.count == 1 && wirePath(hostFolders[0]) == "/AnhePlayer/" && hostFolders[0].host?.lowercased() == "anheplayer")

        let oldRootKey = WebDAVCompanion.stableHash("https://webdav.invalid/dav/\u{0}\(username)")
        let oldExplicitKey = WebDAVCompanion.stableHash("https://webdav.invalid/dav/AnhePlayer/\u{0}\(username)")
        precondition(WebDAVCompanionBaselines.serverKey(folder: singleFolder, username: username) == oldRootKey)
        precondition(WebDAVCompanionBaselines.serverKey(folder: doubleFolder, username: username) == oldExplicitKey)
        let legacyServers: [String: WebDAVCompanionBaselines.Sections] = [
            oldRootKey: ["domesticRadio": ["root": "1"]],
            oldExplicitKey: ["domesticRadio": ["double": "1"]]
        ]
        let legacyStore: [String: Any] = ["version": 1, "servers": legacyServers]
        try JSONSerialization.data(withJSONObject: legacyStore).write(to: storage)
        let singleBefore = try bases.sections(for: single, username: username)
        let doubleBefore = try bases.sections(for: legacy, username: username)
        let otherUser = try bases.sections(for: single, username: "other")
        precondition(singleBefore == ["domesticRadio": ["root": "1"]])
        precondition(doubleBefore == ["domesticRadio": ["double": "1"]])
        precondition(otherUser.isEmpty)

        let singleSections: WebDAVCompanionBaselines.Sections = ["domesticRadio": ["root": "1"], "onlinePlaylists": ["root": "2"]]
        let doubleSections: WebDAVCompanionBaselines.Sections = ["domesticRadio": ["double": "1"], "onlinePlaylists": ["double": "2"]]
        try WebDAVLocalWrite.apply([try bases.prepareWrite(singleSections, for: single, username: username)])
        try WebDAVLocalWrite.apply([try bases.prepareWrite(doubleSections, for: legacy, username: username)])
        try WebDAVLocalWrite.apply([try bases.prepareClearingDisabledSections(for: explicitConfig, keeping: ["domesticRadio"])])
        let singleAfter = try bases.sections(for: single, username: username)
        let doubleAfter = try bases.sections(for: legacy, username: username)
        precondition(singleAfter == ["domesticRadio": ["root": "1"]])
        precondition(doubleAfter == ["domesticRadio": ["double": "1"]])
        let metadata = try String(contentsOf: storage, encoding: .utf8)
        precondition(!metadata.contains("https:") && !metadata.contains(username) && !metadata.contains("pass"))
    }
}

private final class WebDAVRemoteState {
    var folderExists = false
    var fileExists = false
    var etag = "AbC_123-xyz"
}

private struct WebDAVDirectoryReply {
    var status: Int
    var headers: [String: String] = [:]
    var body = Data()
}

private struct WebDAVDirectoryRecord {
    let method: String
    let url: URL
    let request: URLRequest
    var path: String { URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "" }
    var signature: String { "\(method) \(path)" }
    func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }
}

/// 本地模拟服务，所有请求均由 URLProtocol 返回；不会连接任何真实主机。
private final class WebDAVDirectoryFixtureProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((WebDAVDirectoryRecord) -> WebDAVDirectoryReply)?
    private static var recorded: [WebDAVDirectoryRecord] = []

    static func install(_ handler: @escaping (WebDAVDirectoryRecord) -> WebDAVDirectoryReply) {
        lock.lock(); defer { lock.unlock() }
        self.handler = handler
        recorded = []
    }

    static func requests() -> [WebDAVDirectoryRecord] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.scheme == "https" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let item = WebDAVDirectoryRecord(method: request.httpMethod ?? "", url: url, request: request)
        Self.lock.lock()
        Self.recorded.append(item)
        let handler = Self.handler
        Self.lock.unlock()
        let reply = handler?(item) ?? WebDAVDirectoryReply(status: 500)
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

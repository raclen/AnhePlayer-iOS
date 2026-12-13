import CryptoKit
import Foundation

struct QqSearch: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    static let timeout: TimeInterval = 5
    static let bodyLimit = 1_048_576
    static let shared: QqSearch = {
        let session = Web.session(allowsRedirects: false, resourceTimeout: timeout)
        return QqSearch { request in
            let (data, response) = try await Web.read(request, using: session, limit: bodyLimit) { response in
                guard (200..<300).contains(response.statusCode) else { throw unavailable }
            }
            return (data, response.statusCode)
        }
    }()

    private static let unavailable = PlayerIssue("QQ 音乐搜索暂不可用，请稍后重试。")
    private let searchID: @Sendable () -> String
    private let transport: Transport

    init(searchID: @escaping @Sendable () -> String = { QqSearch.makeSearchID() }, transport: @escaping Transport) {
        self.searchID = searchID
        self.transport = transport
    }

    func search(_ query: String, offset: Int) async throws -> CatalogPage {
        try Task.checkCancellation()
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw PlayerIssue("请输入歌名或歌手。") }
        try QQCatalog.validateSearchOffset(offset)
        if let page = try await attempt(request: { try signedRequest(keyword, offset: offset) },
                                        parse: { try QQCatalog.parseSigned($0, offset: offset) }) {
            return page
        }
        if let page = try await attempt(request: { try QQCatalog.request(for: keyword, offset: offset) },
                                        parse: { try QQCatalog.parse($0, offset: offset) }) {
            return page
        }
        throw Self.unavailable
    }

    private func attempt(request: () throws -> URLRequest, parse: (Data) throws -> CatalogPage) async throws -> CatalogPage? {
        try Task.checkCancellation()
        do {
            let (data, status) = try await transport(request())
            try Task.checkCancellation()
            guard (200..<300).contains(status), data.count <= Self.bodyLimit,
                  String(data: data, encoding: .utf8) != nil, !data.contains(0) else { return nil }
            let page = try parse(data)
            try Task.checkCancellation()
            return page
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            // 底层异常可能回显签名、搜索词或响应正文，只保留回退信号。
            return nil
        }
    }

    private func signedRequest(_ keyword: String, offset: Int) throws -> URLRequest {
        // 公开匿名参数参考 Android QqSearchClient 与 any-listen online-metadata。
        let comm: [String: Any] = [
            "_channelid": "0", "_os_version": "6.2.9200-2", "ct": "19", "cv": "2151",
            "guid": "1F70E520B2EAA7D25E11760783C53CA9", "patch": "118", "psrf_access_token_expiresAt": 0,
            "psrf_qqaccess_token": "", "psrf_qqopenid": "", "psrf_qqunionid": "", "tmeAppID": "qqmusic",
            "tmeLoginType": 0, "uin": "0", "wid": "7223299733393904640"
        ]
        let param: [String: Any] = [
            "grp": 1, "num_per_page": QQCatalog.pageSize, "page_num": offset / QQCatalog.pageSize + 1,
            "query": keyword, "remoteplace": "txt.newclient.top", "search_type": 0, "searchid": searchID()
        ]
        let req: [String: Any] = ["module": "music.search.SearchCgiService", "method": "DoSearchForQQMusicDesktop", "param": param]
        let body = try JSONSerialization.data(withJSONObject: ["comm": comm, "req": req], options: [.sortedKeys, .withoutEscapingSlashes])
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = "u.y.qq.com"; parts.path = "/cgi-bin/musics.fcg"
        // 直接签名同一份 UTF-8 Data，不重新序列化请求体。
        parts.queryItems = [URLQueryItem(name: "sign", value: Self.signature(body))]
        guard let url = parts.url else { throw Self.unavailable }
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("QQMusic 14090508(android 12)", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func makeSearchID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "") + String(format: "%05d", Int.random(in: 0..<100_000))
    }

    static func signature(_ body: Data) -> String {
        let digest = Array(Insecure.SHA1.hash(data: body))
        let hex = Array(digest.map { String(format: "%02x", Int($0)) }.joined())
        let mask: [UInt8] = [89, 39, 179, 150, 218, 82, 58, 252, 177, 52, 186, 123, 120, 64, 242, 133, 143, 161, 121, 179]
        // 参考实现包含索引 40，SHA-1 十六进制文本只有 40 字符，JS join 会跳过该项。
        let prefix = String([23, 14, 6, 36, 16, 7, 19].map { hex[$0] })
        let middle = Data(zip(digest, mask).map { $0.0 ^ $0.1 }).base64EncodedString().filter { !"+/=".contains($0) }
        let suffix = String([16, 1, 32, 12, 19, 27, 8, 5].map { hex[$0] })
        return ("zzc" + prefix + middle + suffix).lowercased()
    }
}

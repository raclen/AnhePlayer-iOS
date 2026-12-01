import Foundation

// 替代远程目录/音源服务，不替换 Swift 网络适配器、JavaScriptCore 或异步回调。
private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://fixture.invalid/resolve", request.httpMethod == "POST",
              request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-www-form-urlencoded") == true else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"url":"https://media.invalid/fixture.m4a"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
enum ProtocolSmoke {
    static func main() async throws {
        func file(_ name: String) -> URL { URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(name) }
        let rows = try NeteaseCatalog.parse(Data(contentsOf: file("Tests/fixtures/catalog.json")))
        precondition(rows.count == 2 && rows[0].artist == "甲 / 乙" && rows[0].sourceId == "9007199254740993" && rows[1].sourceId == "002")
        let info = rows[0].sourceData!
        precondition(info.meta.songId == info.musicId && info.interval == "00:12")
        let search = try NeteaseCatalog.request(for: " A+B & 音乐 ")
        precondition(search.url!.absoluteString.contains("A%2BB"))
        let form = try Web.scriptRequest(url: "https://fixture.invalid", options: ["method":"POST", "form":["value":"A+B & 音乐"]])
        precondition(String(decoding: form.httpBody!, as: UTF8.self) == "value=A%2BB%20%26%20%E9%9F%B3%E4%B9%90")
        precondition(Web.secureURL("https://user@fixture.invalid") == nil && Web.secureURL("http://fixture.invalid") == nil)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FixtureProtocol.self]
        let runtime = LXRuntime(session: URLSession(configuration: config)); defer { runtime.close() }
        let script = try checkSourceFile(file("Tests/fixtures/source.js"), temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
        let bridgeURL = file("AnhePlayer/Resources/lx-bridge.js")
        let bridge = try String(contentsOf: bridgeURL, encoding: .utf8)
        try await runtime.start(script: script.script, name: script.name, bootstrap: bridge)
        let resolved = try await runtime.resolve(info)
        precondition(resolved.absoluteString == "https://media.invalid/fixture.m4a")
        print("原生搜索映射 → JavaScriptCore 初始化 → HTTPS 模拟传输 → 播放地址：通过")
        try await checkSourceActivation(bridge: bridgeURL, temp: file("temp").appendingPathComponent(UUID().uuidString, isDirectory: true))
    }

    @MainActor
    private static func checkSourceActivation(bridge: URL, temp: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let saved = temp.appendingPathComponent("active-source.json")
        let library = SourceLibrary(storageURL: saved, bridgeURL: bridge)
        let source = temp.appendingPathComponent("异步音源.js")
        let declaration = "lx.send('inited', { sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })"
        let resolver = "lx.on('request', () => 'https://fixture.invalid/song')"
        try Data("\(declaration); setTimeout(() => \(resolver), 20)".utf8).write(to: source)
        await library.importFile(source)
        guard case .imported? = library.feedback, library.name == "异步音源", library.hasSavedScript else {
            preconditionFailure("异步注册的音源未启用")
        }
        let original = try Data(contentsOf: saved)
        let bad = temp.appendingPathComponent("失败的音源.js")
        try Data("setTimeout(() => { \(declaration); \(resolver); throw Error('private-token') }, 1)".utf8).write(to: bad)
        await library.importFile(bad)
        guard case .failure(let message)? = library.feedback, message.contains("初始化回调"), !message.contains("private-token"),
              library.name == "异步音源" else { preconditionFailure("初始化异常没有被识别，或覆盖了原音源") }
        let unchanged = try Data(contentsOf: saved)
        precondition(unchanged == original)
        let reopened = SourceLibrary(storageURL: saved, bridgeURL: bridge)
        await reopened.restore()
        precondition(reopened.name == "异步音源" && reopened.hasSavedScript)
        print("音源导入 → 异步初始化 → 失败不覆盖 → 重新读取已保存音源：通过")
    }

    private static func checkSourceFile(_ fixture: URL, temp: URL) throws -> SourceScript {
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let url = temp.appendingPathComponent("音源测试.JS")
        try fm.copyItem(at: fixture, to: url)
        let script = try SourceScript.read(from: url)
        precondition(script.name == "协议测试（仅用于测试，不是音乐服务）" && !script.script.isEmpty)
        func reject(_ name: String, _ data: Data) throws {
            let url = temp.appendingPathComponent(name)
            try data.write(to: url)
            do {
                _ = try SourceScript.read(from: url)
                preconditionFailure("不应接受 \(name)")
            } catch is PlayerIssue { }
        }
        try reject("误标.js.txt", Data(script.script.utf8))
        try reject("空白.js", Data(" \n".utf8))
        try reject("非 UTF-8.js", Data([0xff]))
        try reject("超限.js", Data(repeating: 0x41, count: 2 * 1024 * 1024 + 1))
        print("音源文件协调读取、扩展名、编码和大小校验：通过")
        return script
    }
}

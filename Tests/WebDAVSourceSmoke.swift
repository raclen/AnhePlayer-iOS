import Foundation

enum WebDAVSourceSmoke {
    @MainActor static func run() async throws {
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("temp/webdav-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bridge = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("AnhePlayer/Resources/lx-bridge.js")
        let source = SourceLibrary(storageURL: folder.appendingPathComponent("sources.json"), bridgeURL: bridge)
        await source.restore()
        func row(_ name: String, suffix: String = "") -> WebDAVCompanion.Row {
            ["name": name, "addedAt": 100, "script": "lx.on('request',()=> 'https://fixture.invalid/song'); lx.send('inited',{sources:{wy:{type:'music',actions:['musicUrl'],qualitys:['128k']}}});" + suffix]
        }
        let first = WebDAVCompanion.parse([row("第一音源"), row("第二音源")], section: .lxSources).entries
        let write = try await source.prepareCompanionWrite(first)
        precondition(source.savedSources.isEmpty && source.activeID == nil)
        try WebDAVLocalWrite.apply(write.map { [$0] } ?? [])
        precondition(source.savedSources.count == 2 && source.activeID == nil)
        let firstID = source.savedSources[0].id, secondID = source.savedSources[1].id
        await source.select(firstID)
        precondition(source.activeID == firstID)
        let unchanged = try await source.prepareCompanionWrite(first)
        precondition(unchanged == nil && source.activeID == firstID)
        let bad = WebDAVCompanion.parse([row("第一音源"), ["name": "坏脚本", "script": "throw Error('fixture');"]], section: .lxSources).entries
        do { _ = try await source.prepareCompanionWrite(bad); preconditionFailure("坏脚本不能部分保存") } catch { }
        precondition(source.savedSources.count == 2 && source.activeID == firstID)
        let changed = WebDAVCompanion.parse([row("第一音源", suffix: "\n// changed"), row("第二音源")], section: .lxSources).entries
        let pending = try await source.prepareCompanionWrite(changed)
        await source.select(secondID)
        do { try WebDAVLocalWrite.apply(pending.map { [$0] } ?? []); preconditionFailure("手动换源后旧写入必须作废") } catch { }
        precondition(source.activeID == secondID)
        let final = try await source.prepareCompanionWrite(changed)
        try WebDAVLocalWrite.apply(final.map { [$0] } ?? [])
        precondition(source.activeID == secondID && source.savedSources.map(\.id) == [firstID, secondID])
        let snapshot = try source.companionSnapshot()
        precondition(snapshot.map(\.key) == changed.map(\.key))
        var generic = row("自定义音源")
        generic["url"] = "https://example.com/public-source.js"
        let withURL = WebDAVCompanion.parse(changed.map(\.value) + [generic], section: .lxSources).entries
        let urlWrite = try await source.prepareCompanionWrite(withURL)
        try WebDAVLocalWrite.apply(urlWrite.map { [$0] } ?? [])
        let exported = try source.companionSnapshot()
        precondition(exported.map(\.key) == withURL.map(\.key) && source.activeID == secondID)
        var noVersion = row("目录版本 v1.0")
        noVersion["script"] = (noVersion["script"] as! String) + "\n// @version 1.0"
        let versionless = WebDAVCompanion.parse(exported.map(\.value) + [noVersion], section: .lxSources).entries
        let versionWrite = try await source.prepareCompanionWrite(versionless)
        try WebDAVLocalWrite.apply(versionWrite.map { [$0] } ?? [])
        let versionSnapshot = try source.companionSnapshot()
        precondition(versionSnapshot.map(\.key) == versionless.map(\.key))
        precondition(versionSnapshot.last?.value["version"] == nil)
        await source.select(firstID)
        var delayed = row("第一音源")
        delayed["script"] = "lx.on('request',()=> 'https://fixture.invalid/song'); setTimeout(()=>lx.send('inited',{sources:{wy:{type:'music',actions:['musicUrl'],qualitys:['128k']}}}),200);"
        let delayedEntries = WebDAVCompanion.parse([delayed] + exported.dropFirst().map(\.value), section: .lxSources).entries
        let inFlight = Task { @MainActor in try await source.prepareCompanionWrite(delayedEntries) }
        try await Task.sleep(nanoseconds: 20_000_000)
        await source.select(secondID)
        do { _ = try await inFlight.value; preconditionFailure("异步验证期间手动换源必须优先") } catch { }
        precondition(source.activeID == secondID)
        let suite = "WebDAVSourceSmoke-\(UUID().uuidString)"
        guard let preferences = UserDefaults(suiteName: suite) else { preconditionFailure("无法创建隔离偏好设置") }
        defer { preferences.removePersistentDomain(forName: suite) }
        let alerts = SourceLibrary(storageURL: folder.appendingPathComponent("alerts.json"), bridgeURL: bridge, preferences: preferences)
        let alert = SourceLibrary.UpdateAlert(sourceID: UUID(), sourceName: "测试音源", currentVersion: "1",
            log: "更新说明 https://play.invalid/song?sig=SECRET_PLAY_TOKEN",
            updateURL: URL(string: "https://example.invalid/source.js?token=SECRET_UPDATE_TOKEN")!)
        precondition(alert.fingerprint.count == 64 && !alert.fingerprint.contains("SECRET") && !alert.fingerprint.contains("https"))
        alerts.setUpdateAlertDismissed(alert, dismissed: true)
        precondition(alerts.isUpdateAlertDismissed(alert))
        let stored = preferences.dictionary(forKey: "dismissed-source-update-alerts") as? [String: String] ?? [:]
        precondition(stored.values.contains(alert.fingerprint) && !stored.values.contains { $0.contains("SECRET") || $0.contains("http") })
        print("WebDAV 音源：隔离验证、不自动启用、保留默认与 ID、手动换源优先、失败不部分保存：通过")
    }
}

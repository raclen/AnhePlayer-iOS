import Foundation
import CoreFoundation

/// 与 Android CompanionSyncMapper v1 共用协议；不向旧 musicSheets 添加扩展内容。
enum WebDAVCompanion {
    typealias Row = [String: Any]
    typealias Base = [String: String]
    static let byteLimit = 16 * 1024 * 1024
    static let scriptLimit = 2 * 1024 * 1024
    enum Section: String, CaseIterable, Codable, Hashable {
        case domesticRadio, onlinePlaylists, lxSources
        var limit: Int { self == .lxSources ? 20 : 500 }
    }
    struct Entry {
        let key: String
        let fingerprint: String
        let value: Row
    }
    struct Parsed {
        var entries: [Entry] = []
        var passthrough: [Row] = []
        var fingerprints: Base { WebDAVCompanion.fingerprints(entries) }
    }
    struct Merge {
        let entries: [Entry]
        let conflicts: Int
    }
    struct Document {
        private var root: Row
        init() { root = ["version": 1, "updatedAt": WebDAVCompanion.milliseconds(), "sections": Row()] }
        init(data: Data) throws {
            guard data.count <= byteLimit else { throw PlayerIssue("扩展同步文件超过 16 MiB 限制。") }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? Row,
                  let version = WebDAVCompanion.integer(root["version"]) else {
                throw PlayerIssue("扩展同步文件格式无效，未修改数据。")
            }
            guard version <= 1 else { throw PlayerIssue("扩展同步文件来自更新版本，请先升级应用。") }
            guard version == 1, root["sections"] == nil || root["sections"] is Row else {
                throw PlayerIssue("扩展同步文件格式无效，未修改数据。")
            }
            self.root = root
        }
        func items(_ section: Section) throws -> [Row]? {
            guard let value = (root["sections"] as? Row)?[section.rawValue] else { return nil }
            guard let object = value as? Row else { throw PlayerIssue("扩展同步分区格式无效。") }
            guard let value = object["items"] else { return [] }
            guard let rows = value as? [Row] else { throw PlayerIssue("扩展同步条目格式无效。") }
            return rows
        }
        func replacing(_ replacements: [Section: [Row]]) -> Self {
            guard !replacements.isEmpty else { return self }
            var result = self, sections = root["sections"] as? Row ?? [:]
            for (section, items) in replacements {
                // 保留分区新增的未知字段，与 Android items schema 兼容。
                var object = sections[section.rawValue] as? Row ?? [:]
                object["items"] = items; sections[section.rawValue] = object
            }
            result.root["sections"] = sections
            result.root["version"] = 1; result.root["updatedAt"] = WebDAVCompanion.milliseconds()
            return result
        }
        func encode() throws -> Data {
            let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
            guard data.count <= byteLimit else { throw PlayerIssue("扩展同步数据超过 16 MiB，请减少音源数量。") }
            return data
        }
    }

    static func milliseconds() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    // Android/JS 都遍历 UTF-16 code unit，并按 UInt32 溢出；不能改用 UTF-8 或 Swift Character。
    static func stableHash(_ text: String) -> String {
        var h1: UInt32 = 0x811c9dc5, h2: UInt32 = 0x9e3779b9
        for unit in text.utf16 {
            h1 = (h1 ^ UInt32(unit)) &* 0x01000193
            h2 = (h2 ^ UInt32(unit)) &* 0x85ebca6b
        }
        return String(format: "%08x%08x", h1, h2) + String(text.utf16.count, radix: 16)
    }
    static func fingerprints(_ entries: [Entry]) -> Base {
        Dictionary(entries.map { ($0.key, $0.fingerprint) }, uniquingKeysWith: { first, _ in first })
    }
    static func merge(local: [Entry], remote: [Entry], base: Base?) -> Merge {
        let l = Dictionary(local.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
        let r = Dictionary(remote.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
        let keys = Set(l.keys).union(r.keys).union(base?.keys.map { $0 } ?? [])
        var result: [Entry] = [], conflicts = 0
        for key in keys.sorted() {
            let left = l[key], right = r[key], lf = left?.fingerprint, rf = right?.fingerprint
            let kept: Entry?
            if let previous = base?[key] {
                let lc = lf != previous, rc = rf != previous
                if !lc && !rc { kept = left }
                else if lc && !rc { kept = left }
                else if !lc && rc { kept = right }
                else if lf == rf { kept = left }
                else { kept = left ?? right; conflicts += 1 }
            } else {
                kept = left ?? right
                if left != nil && right != nil && lf != rf { conflicts += 1 }
            }
            if let kept { result.append(kept) }
        }
        return .init(entries: result, conflicts: conflicts)
    }
    static func parse(_ rows: [Row], section: Section, supportsRadio: (String) -> Bool = RadioCatalog.isDomesticID) -> Parsed {
        var result = Parsed(), seen = Set<String>()
        for row in rows {
            let entry: Entry?
            switch section {
            case .domesticRadio: entry = radio(row, supports: supportsRadio)
            case .onlinePlaylists: entry = playlist(row)
            case .lxSources: entry = lx(row)
            }
            if let entry {
                if seen.insert(entry.key).inserted { result.entries.append(entry) }
            } else { result.passthrough.append(row) }
        }
        return result
    }
    static func validateCount(_ entries: [Entry], section: Section) throws {
        guard entries.count <= section.limit else { throw PlayerIssue("扩展同步条目超过数量限制（电台／在线歌单各 500，音源 20）。") }
    }
    private static func radio(_ row: Row, supports: (String) -> Bool) -> Entry? {
        let id = trim(row["id"] as? String ?? ""), name = take(trim(row["name"] as? String ?? ""), 160)
        guard !id.isEmpty, !name.isEmpty, supports(id) else { return nil }
        let rawCountry = trim(row["country"] as? String ?? "").uppercased(with: Locale(identifier: "en_US_POSIX"))
        let country = rawCountry.utf16.count == 2 ? rawCountry : "CN"
        return .init(key: id, fingerprint: stableHash([id, name, country].joined(separator: "\u{0}")),
                     value: ["id": id, "name": name, "country": country])
    }
    private static func playlist(_ row: Row) -> Entry? {
        let source = trim(row["sourceId"] as? String ?? ""), id = trim(row["playlistId"] as? String ?? "")
        let name = take(trim(row["name"] as? String ?? ""), 160), subtitle = take(trim(row["subtitle"] as? String ?? ""), 120)
        guard ["wy", "tx", "kg", "kw"].contains(source), !id.isEmpty, id.utf16.count <= 256, !name.isEmpty else { return nil }
        let cover = (row["coverUrl"] as? String).map(trim).flatMap { $0.hasPrefix("https://") && $0.utf16.count <= 2048 ? $0 : nil }
        let count = integer(row["songCount"]).flatMap { $0 > 0 && $0 <= Int64(Int32.max) ? $0 : nil }
        let time = max(0, integer(row["bookmarkedAt"]) ?? 0)
        var clean: Row = ["sourceId": source, "playlistId": id, "name": name, "subtitle": subtitle, "bookmarkedAt": time]
        if let cover { clean["coverUrl"] = cover }; if let count { clean["songCount"] = count }
        let text = [source, id, name, cover ?? "", subtitle, count.map { String($0) } ?? "", String(time)].joined(separator: "\u{0}")
        return .init(key: "\(source):\(id)", fingerprint: stableHash(text), value: clean)
    }
    private static func lx(_ row: Row) -> Entry? {
        let name = take(trim(row["name"] as? String ?? ""), 200)
        guard !name.isEmpty, let script = row["script"] as? String, !trim(script).isEmpty, script.utf16.count <= scriptLimit else { return nil }
        let version = (row["version"] as? String).map { take(trim($0), 100) }.flatMap { $0.isEmpty ? nil : $0 }
        let url = cleanUpdateURL(row["url"] as? String)
        var clean: Row = ["name": name, "script": script, "addedAt": max(0, integer(row["addedAt"]) ?? 0)]
        if let version { clean["version"] = version }; if let url { clean["url"] = url }
        return .init(key: lxIdentity(name: name, version: version, url: url, script: script), fingerprint: stableHash(script), value: clean)
    }
    static func lxIdentity(name: String, version: String?, url: String?, script: String) -> String {
        var base = trim(name)
        var version = trim(version ?? "")
        if version.hasPrefix("v") || version.hasPrefix("V") { version.removeFirst() }
        let suffix = " v\(version)"
        if !version.isEmpty, base.lowercased().hasSuffix(suffix.lowercased()) { base = trim(String(base.dropLast(suffix.count))) }
        base = trim(base.precomposedStringWithCompatibilityMapping)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .lowercased(with: Locale(identifier: "en_US_POSIX"))
        if !base.isEmpty && base != "自定义音源" { return "name:\(stableHash(base))" }
        if let url = cleanUpdateURL(url) { return "url:\(stableHash(url))" }
        return "hash:\(stableHash(script))"
    }
    static func cleanUpdateURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = trim(raw)
        guard value.utf16.count <= 2048, let url = URL(string: value),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.fragment == nil,
              !value.contains(where: { $0.isWhitespace }) else { return nil }
        let sensitive = Set(["token", "access_token", "authorization", "auth", "password", "passwd", "secret", "key", "apikey", "api_key", "sig", "signature"])
        guard !(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).contains(where: { sensitive.contains($0.name.lowercased()) }) else { return nil }
        return value
    }
    static func integer(_ value: Any?) -> Int64? {
        if let text = value as? String { return Int64(text) }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int64(number.stringValue)
    }
    static func trim(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func take(_ value: String, _ count: Int) -> String { String(decoding: value.utf16.prefix(count), as: UTF16.self) }
}

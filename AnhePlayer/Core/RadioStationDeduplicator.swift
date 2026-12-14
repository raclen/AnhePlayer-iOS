import CryptoKit
import Foundation

/// 全球目录去重；保留首条目录身份，展示层规则不改变收藏、历史或播放队列 ID。
enum RadioStationDeduplicator {
    struct Candidate: Sendable {
        let station: RadioStation
        fileprivate let streamIdentity: String?

        init(station: RadioStation, streamURL: String?) {
            self.station = station
            streamIdentity = streamURL.flatMap(Self.streamKey).map { key in
                SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
            }
        }

        fileprivate static func streamKey(_ value: String) -> String? { RadioStationDeduplicator.streamKey(value) }
    }

    struct State: Sendable {
        var uuids = Set<String>()
        var streams = Set<String>()
        init() {}
    }

    struct Result: Sendable {
        let stations: [RadioStation]
        let state: State
    }

    private static let volatileQueryParameters: Set<String> = [
        "access_token", "auth", "authorization", "cachebuster", "expires", "expiry", "nonce",
        "session", "sessionid", "sig", "signature", "token",
    ]

    static func deduplicate(_ stations: [RadioStation]) -> [RadioStation] {
        deduplicate(stations.map { Candidate(station: $0, streamURL: nil) }).stations
    }

    static func deduplicate(_ stations: [RadioStation], continuing state: State) -> Result {
        deduplicate(stations.map { Candidate(station: $0, streamURL: nil) }, continuing: state)
    }

    static func deduplicate(_ candidates: [Candidate], continuing state: State = State()) -> Result {
        var state = state
        var stations: [RadioStation] = []
        for candidate in candidates {
            let station = candidate.station
            let uuid = station.id.uuidString.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            let uuidKey = uuid.isEmpty ? nil : "uuid:\(uuid)"
            let stream = candidate.streamIdentity
            let duplicate = uuidKey.map(state.uuids.contains) == true || stream.map(state.streams.contains) == true

            // 被 UUID 去掉的记录也贡献直播线路，以识别不同 UUID 共用同一线路的重复项。
            if let uuidKey { state.uuids.insert(uuidKey) }
            if let stream { state.streams.insert(stream) }
            if !duplicate { stations.append(station) }
        }
        return .init(stations: stations, state: state)
    }

    private static func streamKey(_ value: String) -> String? {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let hostValue = parts.host?.lowercased(), !hostValue.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        let host = hostValue.hasSuffix(".") ? String(hostValue.dropLast()) : hostValue
        guard !host.isEmpty else { return nil }
        if (scheme == "http" && parts.port == 80) || (scheme == "https" && parts.port == 443) { parts.port = nil }
        let queryItems = parts.queryItems ?? []
        let path = parts.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")).nilIfEmpty
            .map { "/\($0)" } ?? "/"
        let stableNames = Set(queryItems.map { $0.name.lowercased() })
            .filter { !volatileQueryParameters.contains($0) }
        let stableValues = stableNames.flatMap { name in
            queryItems.filter { $0.name.lowercased() == name }.map { "\(name)=\($0.value ?? "")" }
        }.sorted()
        // 根路径只有易变凭据不足以识别频道，避免把同域名下不同频道误并。
        guard path != "/" || !stableValues.isEmpty else { return nil }
        let port = parts.port.map { ":\($0)" } ?? ""
        return "stream:\(host)\(port)\(path)" + (stableValues.isEmpty ? "" : "?\(stableValues.joined(separator: "&"))")
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

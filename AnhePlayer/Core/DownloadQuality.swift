import Foundation

// 计划只描述可请求的档位，不代表最终下载文件的音质。
struct DownloadQualityPlan: Codable, Equatable, Sendable {
    struct Option: Codable, Equatable, Identifiable, Sendable {
        let quality: String
        let size: String?
        var id: String { quality }
        var title: String { PlaybackQuality(rawValue: quality)?.title ?? quality }
        var sizeLabel: String? { DownloadQualityPlan.sizeLabel(size) }
    }
    let options: [Option]
    let selectionKnown: Bool
    var requiresSelection: Bool { selectionKnown && !options.isEmpty }

    func contains(_ quality: PlaybackQuality) -> Bool { options.contains { $0.quality == quality.rawValue } }

    static func sizeLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 32 else { return nil }
        if let bytes = Int64(text), bytes > 0, bytes <= 21_474_836_480 {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        // 目录可能提供格式化大小；只接受数值和大小单位，拒绝地址、错误正文等。
        let pattern = #"^[0-9]+(?:\.[0-9]+)?\s*(?:B|KB|MB|GB|KiB|MiB|GiB)$"#
        guard text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil,
              let value = Double(text.prefix { $0.isNumber || $0 == "." }), value > 0, value.isFinite else { return nil }
        return text
    }
}

struct DownloadQualitySelection: Identifiable {
    let id: UUID
    let track: Track
    let plan: DownloadQualityPlan
    var hostID: UUID? = nil
}

// address 仅供在途传输，绝不编码到离线记录。
struct DownloadResolution: Sendable {
    let address: PlaybackAddress
    let requestedQuality: String?
    let attemptedQuality: String?
    let resolvedQuality: String?
    // 仅用于本次地址过期后的重取，不进入历史、下载记录或持久化曲目。
    var matchedTrack: Track? = nil
}

struct DownloadAudioProperties: Codable, Equatable, Sendable {
    let format: String
    var bitRate: Int? = nil
    var sampleRate: Int? = nil
    var bitDepth: Int? = nil
    var lossless: Bool? = nil

    var summary: String {
        var parts = [format.uppercased()]
        if let lossless, lossless { parts.append("无损编码") }
        if let bitRate, bitRate > 0 { parts.append("实测约 \(Int((Double(bitRate) / 1000).rounded())) kbps") }
        if let sampleRate, sampleRate > 0 { parts.append(String(format: "%.1f kHz", Double(sampleRate) / 1000)) }
        if let bitDepth, bitDepth > 0 { parts.append("\(bitDepth)-bit") }
        return parts.joined(separator: " · ")
    }
}

struct DownloadQualityResult: Codable, Equatable, Sendable {
    let requestedQuality: String?
    let attemptedQuality: String?
    let resolvedQuality: String?
    let audio: DownloadAudioProperties

    private func rank(_ quality: String?) -> Int? {
        guard let quality else { return nil }
        return ["128k", "320k", "flac", "flac24bit"].firstIndex(of: quality)
    }

    var warning: String? {
        guard let requested = rank(requestedQuality) else { return nil }
        if let resolved = rank(resolvedQuality), resolved < requested {
            return "音源报告实际档位低于所选档位，已降档下载；请以文件实测信息为准。"
        }
        if requested >= 2, audio.lossless == false { return "所选无损档位实际返回有损音频，已降档下载。" }
        if requested == 3, audio.lossless == true, let depth = audio.bitDepth, depth < 24 {
            return "所选 24-bit 档位实际文件不足 24-bit，已降档下载。"
        }
        if requested == 1, audio.lossless == false, let rate = audio.bitRate, rate < 288_000 {
            return "文件实测码率低于所选 320 kbps 档位，可能发生降档。"
        }
        if requested == 0, audio.lossless == false, let rate = audio.bitRate, rate < 115_200 {
            return "文件实测码率低于所选 128 kbps 档位，可能发生降档。"
        }
        return nil
    }

    var summary: String {
        var parts = [audio.summary]
        if let requestedQuality, let requested = PlaybackQuality(rawValue: requestedQuality) {
            parts.append("请求：\(requested.title)")
        } else { parts.append("目录档位未知，未手选音质") }
        if let resolvedQuality, let resolved = PlaybackQuality(rawValue: resolvedQuality) {
            parts.append("音源报告：\(resolved.title)")
        } else { parts.append("音源未报告实际档位") }
        if let warning { parts.append(warning) }
        return parts.joined(separator: " · ")
    }
}

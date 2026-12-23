import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation

struct AudioStreamDetails: Equatable, Sendable {
    var mimeType: String? = nil
    var codec: String? = nil
    var bitrate: Int? = nil
    var sampleRate: Double? = nil
    var bitsPerSample: Int? = nil
    var channelCount: Int? = nil
    var sizeBytes: Int64? = nil

    var hasAnyInfo: Bool {
        mimeType != nil || codec != nil || bitrate != nil || sampleRate != nil ||
        bitsPerSample != nil || channelCount != nil || sizeBytes != nil
    }

    var bitrateText: String? {
        guard let bitrate, bitrate > 0 else { return nil }
        return "\(max(1, Int((Double(bitrate) / 1000.0).rounded()))) kbps"
    }

    var sampleRateText: String? {
        guard let sampleRate, sampleRate.isFinite, sampleRate > 0 else { return nil }
        let khz = sampleRate / 1000.0
        if abs(khz.rounded() - khz) < 0.005 {
            return "\(Int(khz.rounded())) kHz"
        }
        return "\(String(format: "%.1f", khz)) kHz"
    }

    var bitsPerSampleText: String? {
        guard let bitsPerSample, bitsPerSample > 0 else { return nil }
        return "\(bitsPerSample) bit"
    }

    var channelText: String? {
        guard let channelCount, channelCount > 0 else { return nil }
        switch channelCount {
        case 1: return "单声道 (1)"
        case 2: return "立体声 (2)"
        default: return "\(channelCount) 声道"
        }
    }

    func mergingFormat(_ incoming: AudioStreamDetails) -> AudioStreamDetails {
        AudioStreamDetails(
            mimeType: incoming.mimeType ?? mimeType,
            codec: incoming.codec ?? codec,
            bitrate: incoming.bitrate ?? bitrate,
            sampleRate: incoming.sampleRate ?? sampleRate,
            bitsPerSample: incoming.bitsPerSample ?? bitsPerSample,
            channelCount: incoming.channelCount ?? channelCount,
            sizeBytes: sizeBytes ?? incoming.sizeBytes
        )
    }
}

struct PlaybackAudioDetails: Equatable, Sendable {
    let entryID: UUID
    let trackID: String
    let attemptID: UUID
    var details: AudioStreamDetails
}

// 按原生播放项身份严格隔离实时音频详情，避免切歌、重复曲目、自动换源和重启后串入旧数据。
struct PlaybackAudioDetailsTracker<Target: Hashable>: Sendable where Target: Sendable {
    private var activeTarget: Target?
    private var activeEntryID: UUID?
    private var activeTrackID: String?
    private var activeAttemptID: UUID?
    private var activeDetails = AudioStreamDetails()

    var current: PlaybackAudioDetails? {
        guard let entryID = activeEntryID, let trackID = activeTrackID,
              let attemptID = activeAttemptID, activeDetails.hasAnyInfo else { return nil }
        return PlaybackAudioDetails(entryID: entryID, trackID: trackID, attemptID: attemptID, details: activeDetails)
    }

    mutating func select(target: Target, entryID: UUID, trackID: String, attemptID: UUID) {
        guard activeTarget != target || activeEntryID != entryID || activeTrackID != trackID || activeAttemptID != attemptID else { return }
        activeTarget = target
        activeEntryID = entryID
        activeTrackID = trackID
        activeAttemptID = attemptID
        activeDetails = AudioStreamDetails()
    }

    mutating func clear() {
        activeTarget = nil
        activeEntryID = nil
        activeTrackID = nil
        activeAttemptID = nil
        activeDetails = AudioStreamDetails()
    }

    @discardableResult
    mutating func updateFormat(_ incoming: AudioStreamDetails, for target: Target) -> Bool {
        guard activeTarget == target, incoming.hasAnyInfo else { return false }
        let merged = activeDetails.mergingFormat(incoming)
        guard merged != activeDetails else { return false }
        activeDetails = merged
        return true
    }

    @discardableResult
    mutating func updateResourceSize(_ sizeBytes: Int64?, for target: Target) -> Bool {
        guard activeTarget == target else { return false }
        let normalized = sizeBytes.flatMap { $0 > 0 ? $0 : nil }
        guard activeDetails.sizeBytes != normalized else { return false }
        activeDetails.sizeBytes = normalized
        return true
    }
}

enum PlaybackAudioDetailsParser {
    static func read(from asset: AVAsset) async -> AudioStreamDetails? {
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
              let track = tracks.first else { return nil }
        let estimatedBitrate = try? await track.load(.estimatedDataRate)
        let descriptions = (try? await track.load(.formatDescriptions)) ?? []
        var best: AudioStreamDetails?
        for desc in descriptions {
            if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                best = parse(asbd: asbd, estimatedBitrate: estimatedBitrate)
                if best?.hasAnyInfo == true { break }
            }
        }
        if best == nil, let estimatedBitrate, estimatedBitrate.isFinite, estimatedBitrate > 0 {
            best = AudioStreamDetails(bitrate: Int(estimatedBitrate.rounded()))
        }
        return best?.hasAnyInfo == true ? best : nil
    }

    static func parse(asbd: AudioStreamBasicDescription, estimatedBitrate: Float? = nil) -> AudioStreamDetails {
        let (codec, mime) = formatIdentity(for: asbd.mFormatID)
        let sampleRate = asbd.mSampleRate.isFinite && asbd.mSampleRate > 0 ? asbd.mSampleRate : nil
        let channelCount = asbd.mChannelsPerFrame > 0 ? Int(asbd.mChannelsPerFrame) : nil
        let bitrate: Int? = {
            if let rate = estimatedBitrate, rate.isFinite, rate > 0 {
                return Int(rate.rounded())
            }
            return nil
        }()
        let bitsPerSample: Int? = {
            if asbd.mBitsPerChannel > 0 { return Int(asbd.mBitsPerChannel) }
            if asbd.mFormatID == kAudioFormatFLAC || asbd.mFormatID == kAudioFormatAppleLossless {
                switch asbd.mFormatFlags {
                case 1: return 16
                case 2: return 20
                case 3: return 24
                case 4: return 32
                default: return nil
                }
            }
            return nil
        }()
        return AudioStreamDetails(
            mimeType: mime,
            codec: codec,
            bitrate: bitrate,
            sampleRate: sampleRate,
            bitsPerSample: bitsPerSample,
            channelCount: channelCount,
            sizeBytes: nil
        )
    }

    static func formatIdentity(for formatID: AudioFormatID) -> (codec: String?, mimeType: String?) {
        switch formatID {
        case kAudioFormatFLAC: return ("FLAC", "audio/flac")
        case kAudioFormatAppleLossless: return ("ALAC", "audio/mp4")
        case kAudioFormatMPEGLayer3: return ("MP3", "audio/mpeg")
        case kAudioFormatMPEGLayer2: return ("MP2", "audio/mpeg")
        case kAudioFormatMPEGLayer1: return ("MP1", "audio/mpeg")
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
             kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD, kAudioFormatMPEG4AAC_Spatial:
            return ("AAC", "audio/mp4")
        case kAudioFormatOpus: return ("Opus", "audio/opus")
        case kAudioFormatAC3: return ("AC-3", "audio/ac3")
        case kAudioFormatEnhancedAC3: return ("E-AC-3", "audio/eac3")
        case kAudioFormatLinearPCM: return ("PCM", "audio/wav")
        default:
            let code = fourCCString(formatID)
            return (code, nil)
        }
    }

    private static func fourCCString(_ value: UInt32) -> String? {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        let text = String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
        return text.isEmpty ? nil : text.uppercased()
    }

    // 严格从 HTTP 响应头解析可信完整资源长度，拒绝分段 Content-Length 或压缩编码误判。
    static func audioResourceSize(headers: [String: [String]], position: Int64 = 0,
                                  requestedLength: Int64? = nil, openedLength: Int64? = nil) -> Int64? {
        let normalized = Dictionary(grouping: headers.flatMap { key, values in
            values.map { (key.lowercased(), $0) }
        }, by: \.0).mapValues { $0.map(\.1) }

        // 若响应经过非 identity 传输压缩，长度反映压缩流而非真实音频字节数。
        if let encodings = normalized["content-encoding"] {
            let tokens = encodings.flatMap { $0.split(separator: ",") }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            if tokens.contains(where: { $0 != "identity" }) { return nil }
        }

        if let ranges = normalized["content-range"]?.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty }),
           !ranges.isEmpty {
            guard ranges.count == 1 else { return nil }
            return parseContentRangeTotal(ranges[0])
        }

        if let lengths = normalized["content-length"]?.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty }),
           !lengths.isEmpty {
            var parsed: Set<Int64> = []
            for raw in lengths {
                guard let value = Int64(raw), value > 0 else { return nil }
                parsed.insert(value)
            }
            guard parsed.count == 1, let single = parsed.first else { return nil }
            // 非零起始偏移或有界 Range 请求没有 Content-Range 时，不能把分段长度误当整首大小。
            if position > 0 || (requestedLength != nil && requestedLength! > 0) { return nil }
            return single
        }

        if position == 0, requestedLength == nil, let openedLength, openedLength > 0 {
            return openedLength
        }
        return nil
    }

    static func audioResourceSize(from response: HTTPURLResponse, position: Int64 = 0,
                                  requestedLength: Int64? = nil) -> Int64? {
        var headers: [String: [String]] = [:]
        for (k, v) in response.allHeaderFields {
            guard let key = k as? String else { continue }
            let value = String(describing: v)
            headers[key.lowercased(), default: []].append(value)
        }
        let expected = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        return audioResourceSize(headers: headers, position: position, requestedLength: requestedLength, openedLength: expected)
    }

    private static func parseContentRangeTotal(_ header: String) -> Int64? {
        // 标准格式：bytes 0-1023/1234567 或 bytes */1234567
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let body = trimmed.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = body.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let rangePart = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let totalPart = String(parts[1]).trimmingCharacters(in: .whitespaces)
        guard totalPart != "*", let total = Int64(totalPart), total > 0 else { return nil }
        if rangePart == "*" { return total }
        let bounds = rangePart.split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]),
              start >= 0, end >= start, end < total else { return nil }
        return total
    }
}

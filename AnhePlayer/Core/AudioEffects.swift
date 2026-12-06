import Foundation

struct AudioEffectsPreset: Identifiable {
    let id, title: String
    let tag: String?
    let author: String
    let gains: [Float]
    let preamp: Float

    // 与 Android EqualizerPresets.kt 保持相同频点、曲线和来源署名。
    static let frequencies: [Float] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let all: [Self] = [
        .init(id: "original_sound", title: "Original Sound", tag: "定制原声", author: "Moriafly",
              gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0], preamp: 0),
        .init(id: "bass", title: "低音 Bass", tag: "通用", author: "Moriafly",
              gains: [6, 5, 4, 2, 1, 0, -1, -1, -1, -1], preamp: -6),
        .init(id: "clear_v2", title: "清澈 Clear V2", tag: "通用", author: "Syaoran",
              gains: [-2, -1, 0, 0, 1, 2, 3, 3, 2, 1], preamp: -3),
        .init(id: "clear_sweet", title: "清澈悦耳", tag: "椒盐自调", author: "Moriafly",
              gains: [-1, 0, 1, 1, 2, 2, 2, 1, 0, -1], preamp: -2),
        .init(id: "akg_k240_mkii", title: "AKG K240 MKII", tag: nil, author: "Headphone.com",
              gains: [6.6, 5.1, -2, -3.9, -0.9, 1.3, 0.8, 3.7, -1, 2.5], preamp: -7.5),
        .init(id: "apple_airpods", title: "Apple AirPods", tag: nil, author: "oratory1990",
              gains: [6.3, 5.2, 2.2, 0.3, 1.4, 2.7, -3.9, 0, -2.8, -11.5], preamp: -7.4),
        .init(id: "apple_airpods_max", title: "Apple AirPods Max", tag: nil, author: "Crinacle, GRAS 43AG-7",
              gains: [-4.1, -0.9, -1.6, -2.1, -0.4, -2.9, 1.6, 2.9, 4.3, -10.6], preamp: -4.2),
        .init(id: "apple_airpods_pro", title: "Apple AirPods Pro", tag: "热门", author: "Rtings",
              gains: [3.5, 1.9, 1.6, -1.2, -2.5, 1.9, -0.7, 2.3, 0, -12], preamp: -3.9),
        .init(id: "beats_pro", title: "Beats Pro", tag: nil, author: "Innerfidelity",
              gains: [5.2, -1.2, -1.7, -2.9, -0.3, 3.7, 0.4, -2.6, 3.1, 4.3], preamp: -4.9),
        .init(id: "bose_quietcomfort_35_ii", title: "Bose QuietComfort 35 II", tag: nil, author: "Rtings",
              gains: [-0.8, -0.9, -1, -1.2, 1.1, 2.2, -1.5, 0.6, -1, -2.4], preamp: -2.1)
    ]
}

struct AudioEffectsSettings: Codable, Equatable {
    static let preferenceKey = "audio-effects-v1"
    static let defaults = Self(enabled: false, presetID: "original_sound", gains: Array(repeating: 0, count: 10), preamp: 0)
    var enabled: Bool
    var presetID: String
    var gains: [Float]
    var preamp: Float

    var isValid: Bool {
        gains.count == AudioEffectsPreset.frequencies.count && gains.allSatisfy { $0.isFinite && (-12...12).contains($0) }
            && preamp.isFinite && (-24...0).contains(preamp)
            && (presetID == "custom" || AudioEffectsPreset.all.contains { $0.id == presetID && $0.gains == gains && $0.preamp == preamp })
    }
    var title: String { AudioEffectsPreset.all.first { $0.id == presetID }?.title ?? "自定义" }

    mutating func select(_ preset: AudioEffectsPreset) {
        enabled = true; presetID = preset.id; gains = preset.gains; preamp = preset.preamp
    }
    mutating func setGain(_ gain: Float, at index: Int) {
        guard gains.indices.contains(index), gain.isFinite else { return }
        presetID = "custom"; gains[index] = min(12, max(-12, gain))
    }
    mutating func setPreamp(_ value: Float) {
        guard value.isFinite else { return }
        presetID = "custom"; preamp = min(0, max(-24, value))
    }
}

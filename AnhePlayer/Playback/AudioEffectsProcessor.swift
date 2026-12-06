import AnheEQDSP
import AVFoundation
import Combine
import MediaToolbox

@MainActor
final class AudioEffects: ObservableObject {
    enum Availability: Equatable {
        case idle, checking, waiting, active, unsupported, failed

        var message: String {
            switch self {
            case .idle: return "开始播放兼容音频后应用音效。"
            case .checking: return "正在检查当前音轨…"
            case .waiting: return "已连接处理器，等待音频数据；尚未确认音效生效。"
            case .active: return "当前音轨正在应用音效。"
            case .unsupported: return "当前音轨不支持音效处理，继续使用原声播放。"
            case .failed: return "未能启用当前音轨的音效，继续使用原声播放。"
            }
        }
    }

    @Published private(set) var settings: AudioEffectsSettings
    @Published private(set) var availability: Availability = .idle
    @Published private(set) var problem: String?
    private let defaults: UserDefaults
    private let control: OpaquePointer?
    private var processor: OpaquePointer?
    private var appliedVersion: UInt32 = 0
    private weak var currentItem: AVPlayerItem?
    private var currentEntryID: UUID?
    private var setup: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        control = aeq_control_create()
        if let data = defaults.data(forKey: AudioEffectsSettings.preferenceKey) {
            if let saved = try? JSONDecoder().decode(AudioEffectsSettings.self, from: data), saved.isValid { settings = saved }
            else {
                settings = .defaults
                problem = "无法读取已保存的音效设置，原设置未覆盖；本次先使用关闭状态。"
            }
        } else { settings = .defaults }
        applyControl()
        if control == nil { availability = .failed }
    }

    deinit {
        setup?.cancel()
        if let processor { aeq_processor_release(processor) }
        if let control { aeq_control_release(control) }
    }

    func update(_ edit: (inout AudioEffectsSettings) -> Void) {
        var next = settings
        edit(&next)
        guard next.isValid else { return }
        do {
            let data = try JSONEncoder().encode(next)
            defaults.set(data, forKey: AudioEffectsSettings.preferenceKey)
            settings = next; problem = nil
            applyControl()
            if next.enabled, processor == nil, setup == nil { prepareCurrent() }
            refreshStatus()
        } catch { problem = "无法保存音效设置，已保留原设置。" }
    }

    func select(_ preset: AudioEffectsPreset) { update { $0.select(preset) } }
    func reset() { update { let enabled = $0.enabled; $0 = .defaults; $0.enabled = enabled } }

    private func applyControl() {
        guard let control else { return }
        appliedVersion = settings.gains.withUnsafeBufferPointer {
            aeq_control_set(control, settings.enabled ? 1 : 0, settings.preamp, $0.baseAddress, UInt32($0.count))
        }
    }

    func setCurrent(_ item: AVPlayerItem?, entryID: UUID?) {
        guard currentItem !== item || currentEntryID != entryID else { refreshStatus(); return }
        setup?.cancel(); setup = nil
        if let processor { aeq_processor_release(processor) }
        processor = nil
        currentItem = item; currentEntryID = entryID
        availability = control == nil ? .failed : .idle
        if settings.enabled { prepareCurrent() }
    }

    private func prepareCurrent() {
        guard let item = currentItem, let control, processor == nil, setup == nil else { return }
        let entryID = currentEntryID
        if let asset = item.asset as? AVURLAsset, asset.url.pathExtension.lowercased() == "m3u8" {
            availability = .unsupported; return
        }
        // 不改播放地址、不下载副本、不重建 AVPlayerItem。失败只影响音效状态。
        availability = .checking
        setup = Task { @MainActor [weak self, weak item] in
            guard let self, let item else { return }
            do {
                let protected = try await item.asset.load(.hasProtectedContent)
                guard !Task.isCancelled, self.currentItem === item, self.currentEntryID == entryID else { return }
                guard !protected else { self.availability = .unsupported; self.setup = nil; return }
                let tracks = try await item.asset.loadTracks(withMediaType: .audio)
                guard !Task.isCancelled, self.currentItem === item, self.currentEntryID == entryID else { return }
                guard tracks.count == 1, let track = tracks.first, let processor = aeq_processor_create(control) else {
                    self.availability = .unsupported; self.setup = nil; return
                }
                var status: Int32 = 0
                guard let raw = aeq_create_audio_tap(processor, &status), status == 0 else {
                    aeq_processor_release(processor); self.availability = .failed; self.setup = nil; return
                }
                let tap = Unmanaged<MTAudioProcessingTap>.fromOpaque(raw).takeRetainedValue()
                let parameters = AVMutableAudioMixInputParameters(track: track)
                parameters.audioTapProcessor = tap
                let mix = AVMutableAudioMix(); mix.inputParameters = [parameters]
                self.processor = processor
                item.audioMix = mix
                self.setup = nil; self.availability = .waiting
            } catch {
                guard !Task.isCancelled, self.currentItem === item, self.currentEntryID == entryID else { return }
                self.setup = nil; self.availability = .failed
            }
        }
    }

    func refreshStatus() {
        guard let processor else { return }
        let status = aeq_processor_status(processor)
        let next: Availability = status == AEQ_UNSUPPORTED ? .unsupported
            : status == AEQ_PROCESSING && aeq_processor_version(processor) == appliedVersion ? .active : .waiting
        if availability != next { availability = next }
    }
}

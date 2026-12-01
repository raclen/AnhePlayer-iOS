import AVFoundation
import Combine
import MediaPlayer
import UIKit

@MainActor
final class Player: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var index = 0
    @Published private(set) var wantsPlay = false
    @Published private(set) var loading = false
    @Published private(set) var finished = false
    @Published private(set) var problem: String?
    @Published private(set) var elapsed: Double = 0
    var current: Track? { tracks.indices.contains(index) ? tracks[index] : nil }

    private struct ResolvedItem {
        let position: Int
        let upgradedToHTTPS: Bool

        func failureMessage(_ fallback: String) -> String {
            upgradedToHTTPS ? "音源返回了 HTTP 地址，改用 HTTPS 后仍无法播放。请检查网络或更换音源。" : fallback
        }
    }

    private let audio = AVQueuePlayer()
    private let sources: SourceLibrary
    private var generation = UUID()
    private var resolved: [ObjectIdentifier: ResolvedItem] = [:]
    private var nextToLoad = 0
    private var fetch: Task<Void, Never>?
    private var deferredError: String?
    private var observations: [NSKeyValueObservation] = []
    private var itemStatus: NSKeyValueObservation?
    private var notifications: [NSObjectProtocol] = []
    private var clock: Any?
    private var commands: [(MPRemoteCommand, Any)] = []
    private var resumeAfterInterruption = false

    init(sources: SourceLibrary) {
        self.sources = sources
        audio.actionAtItemEnd = .advance
        observations.append(audio.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.itemChanged() }
        })
        observations.append(audio.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateStatus() }
        })
        clock = audio.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateStatus() }
        }
        observe(.AVPlayerItemDidPlayToEndTime) { owner, notification in owner.ended(notification, failed: false) }
        observe(.AVPlayerItemFailedToPlayToEndTime) { owner, notification in owner.ended(notification, failed: true) }
        observe(AVAudioSession.interruptionNotification) { owner, notification in owner.interruption(notification) }
        observe(AVAudioSession.routeChangeNotification) { owner, notification in
            if notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { owner.pause() }
        }
        let remote = MPRemoteCommandCenter.shared()
        bind(remote.playCommand) { $0.resume() }; bind(remote.pauseCommand) { $0.pause() }
        bind(remote.togglePlayPauseCommand) { $0.toggle() }
        bind(remote.nextTrackCommand) { $0.skip(1) }; bind(remote.previousTrackCommand) { $0.skip(-1) }
        updateStatus()
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor (Player, Notification) -> Void) {
        notifications.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in if let self { action(self, note) } }
        })
    }
    private func bind(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player) -> Void) {
        let token = command.addTarget { [weak self] _ in
            Task { @MainActor in if let self { action(self) } }; return .success
        }
        commands.append((command, token))
    }

    func play(_ list: [Track], from position: Int) {
        guard list.indices.contains(position) else { return }
        generation = UUID(); fetch?.cancel(); fetch = nil; resolved.removeAll(); itemStatus = nil
        audio.pause(); audio.removeAllItems(); tracks = list; index = position; nextToLoad = position
        elapsed = 0; finished = false; problem = nil; deferredError = nil; resumeAfterInterruption = false
        wantsPlay = true; loading = true
        do { try activate(); fill(); updateStatus() } catch { stopWithError("无法启用系统音频会话。") }
    }

    func skip(_ step: Int) {
        let target = index + step
        guard tracks.indices.contains(target) else { return }
        let items = audio.items()
        if step == 1, items.count >= 2, resolved[ObjectIdentifier(items[1])]?.position == target {
            // 锁屏或耳机切歌直接消费已排好的条目，不重新联网解析同一首。
            resolved.removeValue(forKey: ObjectIdentifier(items[0])); audio.advanceToNextItem()
            index = target; elapsed = 0; resume(); return
        }
        play(tracks, from: target)
    }
    func toggle() { wantsPlay ? pause() : resume() }
    func pause() { resumeAfterInterruption = false; wantsPlay = false; audio.pause(); updateStatus() }
    func resume() {
        guard current != nil else { return }
        if finished || problem != nil { play(tracks, from: index); return }
        do { try activate(); wantsPlay = true; if audio.currentItem != nil { audio.play() }; fill(); updateStatus() }
        catch { stopWithError("无法恢复音频会话。") }
    }
    private func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default); try session.setActive(true)
    }

    // 提前向系统播放器排入下一首。正常切歌不依赖锁屏后主界面重新获得执行时间。
    private func fill() {
        guard fetch == nil, deferredError == nil, problem == nil, !finished,
              audio.items().count < 2, tracks.indices.contains(nextToLoad) else { return }
        let token = generation, position = nextToLoad, track = tracks[nextToLoad]
        fetch = Task { [weak self] in
            guard let self else { return }
            do {
                let address = try await self.sources.playbackAddress(for: track)
                guard self.generation == token, !Task.isCancelled else { return }
                let item = AVPlayerItem(url: address.url)
                let tail = self.audio.items().last
                guard self.audio.canInsert(item, after: tail) else { throw PlayerIssue("系统播放器无法接收这首歌。") }
                self.resolved[ObjectIdentifier(item)] = ResolvedItem(position: position, upgradedToHTTPS: address.upgradedToHTTPS)
                self.nextToLoad = position + 1
                self.audio.insert(item, after: tail); self.fetch = nil
                if self.wantsPlay { self.audio.play() }
                self.fill()
            } catch {
                guard self.generation == token, !Task.isCancelled else { return }
                self.fetch = nil
                let message = (error as? PlayerIssue)?.message ?? "歌曲解析失败，请重试。"
                self.deferredError = message
                if self.audio.items().isEmpty { self.index = position; self.stopWithError(message) }
            }
            self.updateStatus()
        }
    }

    private func itemChanged() {
        itemStatus = nil
        if let item = audio.currentItem, let entry = resolved[ObjectIdentifier(item)] {
            index = entry.position
            itemStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.audio.currentItem === item else { return }
                    if item.status == .failed { self.stopWithError(entry.failureMessage("系统无法播放此音频，请检查格式、网络或音源。")) }
                    else { self.updateStatus() }
                }
            }
        } else if let error = deferredError, problem == nil {
            index = nextToLoad; stopWithError(error)
        }
        fill(); updateStatus()
    }
    private func ended(_ note: Notification, failed: Bool) {
        guard let item = note.object as? AVPlayerItem, let entry = resolved.removeValue(forKey: ObjectIdentifier(item)) else { return }
        let position = entry.position
        if failed { index = position; stopWithError(entry.failureMessage("播放中断，请检查网络或切换音源后重试。")); return }
        if position == tracks.count - 1 {
            finished = true; wantsPlay = false; loading = false; elapsed = Double(tracks[position].seconds)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } else if audio.currentItem == nil && problem == nil { index = position + 1; elapsed = 0 }
        fill(); updateStatus()
    }
    private func stopWithError(_ message: String) {
        generation = UUID(); fetch?.cancel(); fetch = nil; resolved.removeAll(); itemStatus = nil
        audio.pause(); audio.removeAllItems(); problem = message; wantsPlay = false; loading = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        updateStatus()
    }
    private func interruption(_ note: Notification) {
        guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
        if type == AVAudioSession.InterruptionType.began.rawValue {
            let wasPlaying = wantsPlay; pause(); resumeAfterInterruption = wasPlaying
        } else if type == AVAudioSession.InterruptionType.ended.rawValue {
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            if resumeAfterInterruption && options.contains(.shouldResume) { resume() }; resumeAfterInterruption = false
        }
    }
    private func updateStatus() {
        let remote = MPRemoteCommandCenter.shared()
        remote.nextTrackCommand.isEnabled = tracks.indices.contains(index + 1)
        remote.previousTrackCommand.isEnabled = tracks.indices.contains(index - 1)
        remote.playCommand.isEnabled = current != nil && !wantsPlay; remote.pauseCommand.isEnabled = wantsPlay
        remote.togglePlayPauseCommand.isEnabled = current != nil
        guard let track = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        loading = wantsPlay && audio.timeControlStatus != .playing
        if audio.currentItem != nil {
            let time = audio.currentTime().seconds; if time.isFinite { elapsed = max(0, time) }
        }
        var info: [String: Any] = [MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed, MPNowPlayingInfoPropertyPlaybackRate: audio.rate,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index, MPNowPlayingInfoPropertyPlaybackQueueCount: tracks.count]
        if track.seconds > 0 { info[MPMediaItemPropertyPlaybackDuration] = track.seconds }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

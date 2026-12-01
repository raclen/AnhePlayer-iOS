import AVFoundation
import Combine
import MediaPlayer
import UIKit

@MainActor
final class Player: ObservableObject {
    struct QueueEntry: Identifiable {
        let id = UUID()
        let track: Track
    }

    enum SleepTimer: Equatable {
        case countdown(Date)
        case endOfTrack(UUID)
    }

    @Published private(set) var queue: [QueueEntry] = []
    @Published private(set) var index = 0
    @Published private(set) var wantsPlay = false
    @Published private(set) var loading = false
    @Published private(set) var finished = false
    @Published private(set) var problem: String?
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var canSeek = false
    @Published private(set) var sleepTimer: SleepTimer?
    @Published private var order = PlaybackOrder()
    var mode: PlaybackMode { order.mode }
    var currentEntry: QueueEntry? { queue.indices.contains(index) ? queue[index] : nil }
    var current: Track? { currentEntry?.track }
    var canGoBack: Bool { skipTarget(-1) != nil }
    var canGoForward: Bool { skipTarget(1) != nil }
    private var entryIDs: [UUID] { queue.map(\.id) }
    var visibleQueue: [QueueEntry] {
        guard mode == .shuffle else { return queue }
        let lookup = Dictionary(uniqueKeysWithValues: queue.map { ($0.id, $0) })
        return order.traversal(in: entryIDs).compactMap { lookup[$0] }
    }

    private struct ResolvedItem {
        let entryID: UUID
        let upgradedToHTTPS: Bool

        func failureMessage(_ fallback: String) -> String {
            upgradedToHTTPS ? "音源返回了 HTTP 地址，改用 HTTPS 后仍无法播放。请检查网络或更换音源。" : fallback
        }
    }

    private let audio = AVQueuePlayer()
    private let sources: SourceLibrary
    private let listening: ListeningLibrary
    private var generation = UUID()
    private var resolved: [ObjectIdentifier: ResolvedItem] = [:]
    private var nextToLoad: UUID?
    private var fetch: Task<Void, Never>?
    private var deferredError: String?
    private var observations: [NSKeyValueObservation] = []
    private var itemStatus: NSKeyValueObservation?
    private var notifications: [NSObjectProtocol] = []
    private var clock: Any?
    private var commands: [(MPRemoteCommand, Any)] = []
    private var resumeAfterInterruption = false
    private var pendingSeek: (id: UUID, item: ObjectIdentifier, seconds: Double)?
    private weak var recordedItem: AVPlayerItem?
    private var lastSavedQueue: ListeningLibrary.QueueSnapshot?
    private var resumePoint: (entry: UUID, seconds: Double, inFlight: Bool)?
    private var sleepTask: Task<Void, Never>?

    var canSleepAfterTrack: Bool { currentEntry != nil && !finished && problem == nil }

    init(sources: SourceLibrary, listening: ListeningLibrary) {
        self.sources = sources
        self.listening = listening
        audio.actionAtItemEnd = .advance
        observations.append(audio.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.itemChanged() }
        })
        observations.append(audio.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateStatus() }
        })
        clock = audio.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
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
        let changePosition = remote.changePlaybackPositionCommand
        let seekToken = changePosition.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent, event.positionTime.isFinite else { return .commandFailed }
            let seconds = event.positionTime
            Task { @MainActor in self?.seek(to: seconds) }
            return .success
        }
        commands.append((changePosition, seekToken))
        if let saved = listening.queue {
            lastSavedQueue = saved
            let entries = saved.tracks.map { QueueEntry(track: $0) }
            order = PlaybackOrder(saved.mode ?? .sequential, ids: entries.map(\.id),
                                  current: entries.isEmpty ? nil : entries[saved.index].id, savedOrder: saved.shuffledPositions)
            loadQueue(entries, at: saved.index, autoplay: false, resumeAt: saved.seconds)
        } else { updateStatus() }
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
        let entries = list.map { QueueEntry(track: $0) }
        order = PlaybackOrder(mode, ids: entries.map(\.id), current: entries[position].id)
        loadQueue(entries, at: position, autoplay: true)
    }

    private func loadQueue(_ entries: [QueueEntry], at position: Int, autoplay: Bool, resumeAt seconds: Double = 0) {
        if case .endOfTrack(let expected)? = sleepTimer, !entries.indices.contains(position) || entries[position].id != expected {
            cancelSleepTimer()
        }
        generation = UUID(); fetch?.cancel(); fetch = nil; resolved.removeAll(); itemStatus = nil
        audio.pause(); audio.removeAllItems(); queue = entries; index = position; nextToLoad = currentEntry?.id
        pendingSeek = nil; elapsed = seconds; finished = false; problem = nil; deferredError = nil; resumeAfterInterruption = false
        resumePoint = currentEntry.flatMap { entry in seconds > 0 ? (entry.id, seconds, false) : nil }
        wantsPlay = autoplay; loading = autoplay
        if autoplay {
            do { try activate(); fill() } catch { stopWithError("无法启用系统音频会话。") }
        } else {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        updateStatus()
        savePlaybackPosition()
    }

    private func position(of id: UUID) -> Int? { queue.firstIndex { $0.id == id } }

    private func skipTarget(_ direction: Int) -> UUID? {
        guard let currentEntry else { return nil }
        return order.skip(direction, from: currentEntry.id, in: entryIDs)
    }

    func setMode(_ mode: PlaybackMode) {
        syncCurrentIndex()
        guard self.mode != mode else { return }
        order = PlaybackOrder(mode, ids: entryIDs, current: currentEntry?.id)
        if let currentEntry { editQueue(queue, keeping: currentEntry.id) }
        else { updateStatus(); savePlaybackPosition() }
    }

    private func syncCurrentIndex() {
        guard let item = audio.currentItem, let entry = resolved[ObjectIdentifier(item)],
              let position = position(of: entry.entryID), position != index else { return }
        index = position; elapsed = 0
    }

    func enqueue(_ track: Track, next: Bool) {
        syncCurrentIndex()
        let entry = QueueEntry(track: track)
        guard let currentEntry else {
            order = PlaybackOrder(mode, ids: [entry.id], current: entry.id)
            loadQueue([entry], at: 0, autoplay: false); return
        }
        var updated = queue
        updated.insert(entry, at: next ? index + 1 : updated.count)
        editQueue(updated, keeping: currentEntry.id, playNext: next ? entry.id : nil)
    }

    func removeFromQueue(_ id: UUID) {
        syncCurrentIndex()
        guard let currentEntry, let removed = position(of: id) else { return }
        var updated = queue
        updated.remove(at: removed)
        if id == currentEntry.id {
            let successor = skipTarget(1).flatMap { next in updated.firstIndex { $0.id == next } }
            let position = successor ?? max(0, min(removed, updated.count - 1))
            order.reconcile(with: updated.map(\.id), current: id)
            loadQueue(updated, at: position, autoplay: wantsPlay && successor != nil)
        } else {
            editQueue(updated, keeping: currentEntry.id)
        }
    }

    func moveQueueEntries(from offsets: IndexSet, to destination: Int) {
        syncCurrentIndex()
        guard let currentEntry, let updated = ListOrdering.moving(visibleQueue, from: offsets, to: destination) else { return }
        if mode == .shuffle {
            let positions = Dictionary(uniqueKeysWithValues: queue.enumerated().map { ($0.element.id, $0.offset) })
            let permutation = updated.compactMap { positions[$0.id] }
            order = PlaybackOrder(.shuffle, ids: entryIDs, current: currentEntry.id, savedOrder: permutation)
            editQueue(queue, keeping: currentEntry.id)
        } else {
            editQueue(updated, keeping: currentEntry.id)
        }
    }

    private func editQueue(_ entries: [QueueEntry], keeping currentID: UUID, playNext: UUID? = nil) {
        guard let position = entries.firstIndex(where: { $0.id == currentID }) else { return }
        let previousTarget = nextToLoad
        let submitted = resolved.values.contains { $0.entryID == currentID }
        queue = entries; index = position
        let ids = entryIDs
        order.reconcile(with: ids, current: currentID, playNext: playNext)
        let next = submitted || finished ? order.next(after: currentID, in: ids) : currentID
        var newTarget = next

        // 只替换受编辑影响的预取条目，不移除当前 AVPlayerItem 或重置它的进度。
        if let item = audio.currentItem, resolved[ObjectIdentifier(item)]?.entryID == currentID {
            for upcoming in audio.items() where upcoming !== item {
                let key = ObjectIdentifier(upcoming)
                if let next, resolved[key]?.entryID == next { newTarget = order.next(after: next, in: ids) }
                else { resolved.removeValue(forKey: key); audio.remove(upcoming) }
            }
        }
        if previousTarget != newTarget {
            generation = UUID(); fetch?.cancel(); fetch = nil; deferredError = nil
        }
        nextToLoad = newTarget
        fill(); updateStatus(); savePlaybackPosition()
    }

    func selectQueueEntry(_ id: UUID) {
        syncCurrentIndex()
        if id == currentEntry?.id { toggle() }
        else { jump(to: id) }
    }

    func skip(_ step: Int) {
        syncCurrentIndex()
        guard let target = skipTarget(step) else { return }
        jump(to: target)
    }

    private func jump(to id: UUID) {
        guard let target = position(of: id) else { return }
        if case .endOfTrack? = sleepTimer { cancelSleepTimer() }
        let items = audio.items()
        if items.count >= 2, resolved[ObjectIdentifier(items[1])]?.entryID == id {
            // 锁屏或耳机切歌直接消费已排好的条目，不重新联网解析同一首。
            resolved.removeValue(forKey: ObjectIdentifier(items[0])); audio.advanceToNextItem()
            index = target; elapsed = 0; resume(); return
        }
        loadQueue(queue, at: target, autoplay: true)
    }
    func toggle() { wantsPlay ? pause() : resume() }
    func pause() { resumeAfterInterruption = false; wantsPlay = false; audio.pause(); updateStatus(); savePlaybackPosition() }

    func sleep(afterMinutes minutes: Int) {
        guard (1...120).contains(minutes) else { return }
        cancelSleepTimer()
        sleepTimer = .countdown(Date().addingTimeInterval(Double(minutes * 60)))
        sleepTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(minutes) * 60_000_000_000) }
            catch { return }
            guard !Task.isCancelled, let self else { return }
            self.cancelSleepTimer()
            self.pause()
        }
    }

    func sleepAfterCurrentTrack() {
        syncCurrentIndex()
        guard canSleepAfterTrack, let currentEntry else { return }
        cancelSleepTimer()
        sleepTimer = .endOfTrack(currentEntry.id)
        // 先让原生播放器在曲终停下，避免锁屏时回调尚未处理就已经播出下一首。
        audio.actionAtItemEnd = .pause
    }

    func cancelSleepTimer() {
        sleepTask?.cancel(); sleepTask = nil
        sleepTimer = nil
        audio.actionAtItemEnd = .advance
    }

    func resume() {
        guard let currentEntry else { return }
        if finished || problem != nil {
            let target = finished ? (order.next(after: currentEntry.id, in: entryIDs).flatMap { position(of: $0) } ?? index) : index
            let point = resumePoint
            let seconds = point?.entry == queue[target].id ? (point?.seconds ?? 0) : 0
            loadQueue(queue, at: target, autoplay: true, resumeAt: seconds); return
        }
        do { try activate(); wantsPlay = true; startCurrentItem(); fill(); updateStatus(); savePlaybackPosition() }
        catch { stopWithError("无法恢复音频会话。") }
    }
    private func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default); try session.setActive(true)
    }

    private func seekableRanges(for item: AVPlayerItem) -> [ClosedRange<Double>] {
        guard item.status == .readyToPlay, resumePoint == nil, !finished, problem == nil else { return [] }
        let endOfItem = item.duration.seconds
        guard endOfItem.isFinite, endOfItem > 0 else { return [] }
        return item.seekableTimeRanges.compactMap { value in
            let range = value.timeRangeValue
            let rawStart = range.start.seconds, rawEnd = range.end.seconds
            guard rawStart.isFinite, rawEnd.isFinite else { return nil }
            let start = max(0, rawStart), end = min(endOfItem, rawEnd)
            guard start < end else { return nil }
            return start...end
        }
    }

    func seek(to seconds: Double, entryID: UUID? = nil) {
        guard seconds.isFinite, let item = audio.currentItem,
              let activeID = resolved[ObjectIdentifier(item)]?.entryID, entryID == nil || entryID == activeID else { return }
        let targets = seekableRanges(for: item).map { min(max(seconds, $0.lowerBound), $0.upperBound) }
        guard let target = targets.min(by: { abs($0 - seconds) < abs($1 - seconds) }) else { return }
        let stamp = UUID(), itemID = ObjectIdentifier(item)
        pendingSeek = (stamp, itemID, target)
        let time = CMTime(seconds: target, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.1, preferredTimescale: 600)
        item.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.pendingSeek?.id == stamp else { return }
                self.pendingSeek = nil; self.updateStatus(); self.savePlaybackPosition()
            }
        }
        updateStatus()
    }

    private func startCurrentItem() {
        guard wantsPlay, let item = audio.currentItem else { return }
        guard let point = resumePoint else { audio.play(); return }
        guard resolved[ObjectIdentifier(item)]?.entryID == point.entry else {
            resumePoint = nil; audio.play(); return
        }
        guard item.status == .readyToPlay, !point.inFlight else { return }
        resumePoint?.inFlight = true
        let duration = item.duration.seconds
        let target = duration.isFinite && duration > 0 ? min(point.seconds, max(0, duration - 0.25)) : point.seconds
        let time = CMTime(seconds: target, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.15, preferredTimescale: 600)
        item.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.audio.currentItem === item, self.resumePoint?.entry == point.entry else { return }
                self.resumePoint = nil
                self.startCurrentItem(); self.updateStatus(); self.savePlaybackPosition()
            }
        }
    }

    func savePlaybackPosition() { persistQueue(force: true) }

    private func persistQueue(force: Bool = false) {
        if queue.isEmpty, lastSavedQueue == nil, mode == .sequential { return }
        let seconds = finished ? 0 : (resumePoint?.seconds ?? (pendingSeek == nil ? elapsed : (lastSavedQueue?.seconds ?? 0)))
        let snapshot = ListeningLibrary.QueueSnapshot(tracks: queue.map(\.track), index: index, seconds: seconds,
                                                       mode: mode, shuffledPositions: order.savedOrder(in: entryIDs))
        if let saved = lastSavedQueue, snapshot.tracks == saved.tracks, snapshot.index == saved.index,
           mode == (saved.mode ?? .sequential), snapshot.shuffledPositions == saved.shuffledPositions {
            let delta = abs(snapshot.seconds - saved.seconds)
            guard delta >= (force ? 0.25 : 5) || finished && saved.seconds != 0 else { return }
        }
        if listening.storeQueue(snapshot) { lastSavedQueue = snapshot }
    }

    // 提前向系统播放器排入下一首。正常切歌不依赖锁屏后主界面重新获得执行时间。
    private func fill() {
        guard fetch == nil, deferredError == nil, problem == nil, !finished,
              wantsPlay || !audio.items().isEmpty, audio.items().count < 2,
              let nextToLoad, let position = position(of: nextToLoad) else { return }
        let token = generation, entry = queue[position]
        fetch = Task { [weak self] in
            guard let self else { return }
            do {
                let address = try await self.sources.playbackAddress(for: entry.track)
                guard self.generation == token, !Task.isCancelled else { return }
                self.fetch = nil
                guard self.nextToLoad == entry.id else { self.fill(); return }
                let item = AVPlayerItem(url: address.url)
                let tail = self.audio.items().last
                guard self.audio.canInsert(item, after: tail) else { throw PlayerIssue("系统播放器无法接收这首歌。") }
                self.resolved[ObjectIdentifier(item)] = ResolvedItem(entryID: entry.id, upgradedToHTTPS: address.upgradedToHTTPS)
                self.nextToLoad = self.order.next(after: entry.id, in: self.entryIDs)
                self.audio.insert(item, after: tail)
                self.startCurrentItem()
                self.fill()
            } catch {
                guard self.generation == token, !Task.isCancelled else { return }
                self.fetch = nil
                guard self.nextToLoad == entry.id, let position = self.position(of: entry.id) else { self.fill(); return }
                let message = (error as? PlayerIssue)?.message ?? "歌曲解析失败，请重试。"
                self.deferredError = message
                if self.audio.items().isEmpty { self.index = position; self.stopWithError(message) }
            }
            self.updateStatus()
        }
    }

    private func itemChanged() {
        itemStatus = nil
        if let item = audio.currentItem, let entry = resolved[ObjectIdentifier(item)],
           let position = position(of: entry.entryID) {
            if index != position { index = position; elapsed = 0 }
            itemStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.audio.currentItem === item else { return }
                    if item.status == .failed { self.stopWithError(entry.failureMessage("系统无法播放此音频，请检查格式、网络或音源。")) }
                    else {
                        if self.resumePoint != nil { self.startCurrentItem() }
                        self.updateStatus()
                    }
                }
            }
        } else if let error = deferredError, problem == nil, let nextToLoad, let position = position(of: nextToLoad) {
            index = position; stopWithError(error); return
        }
        fill(); updateStatus()
    }
    private func ended(_ note: Notification, failed: Bool) {
        guard let item = note.object as? AVPlayerItem, let entry = resolved.removeValue(forKey: ObjectIdentifier(item)),
              let position = position(of: entry.entryID) else { return }
        if failed { index = position; stopWithError(entry.failureMessage("播放中断，请检查网络或切换音源后重试。")); return }
        let successor = order.next(after: entry.entryID, in: entryIDs)
        if case .endOfTrack(let expected)? = sleepTimer, expected == entry.entryID {
            audio.pause(); wantsPlay = false; resumeAfterInterruption = false
            cancelSleepTimer()
            if let successor, let next = self.position(of: successor) {
                loadQueue(queue, at: next, autoplay: false)
                return
            }
            audio.removeAllItems()
        }
        let advanced = audio.currentItem.map { $0 !== item && resolved[ObjectIdentifier($0)] != nil } ?? false
        if successor == nil && !advanced {
            index = position
            finished = true; wantsPlay = false; loading = false; elapsed = duration > 0 ? duration : Double(queue[position].track.seconds)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } else if !advanced, problem == nil, let successor, let next = self.position(of: successor) {
            index = next; elapsed = 0
        }
        fill(); updateStatus()
    }
    private func stopWithError(_ message: String) {
        generation = UUID(); fetch?.cancel(); fetch = nil; resolved.removeAll(); itemStatus = nil
        pendingSeek = nil; resumePoint?.inFlight = false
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
        syncCurrentIndex()
        let item = audio.currentItem.flatMap { resolved[ObjectIdentifier($0)] == nil ? nil : $0 }
        if let seek = pendingSeek, seek.item != item.map(ObjectIdentifier.init) { pendingSeek = nil }
        let available = item.map { !seekableRanges(for: $0).isEmpty } ?? false
        if canSeek != available { canSeek = available }
        remote.changePlaybackPositionCommand.isEnabled = canSeek
        remote.nextTrackCommand.isEnabled = canGoForward
        remote.previousTrackCommand.isEnabled = canGoBack
        remote.playCommand.isEnabled = current != nil && !wantsPlay; remote.pauseCommand.isEnabled = wantsPlay
        remote.togglePlayPauseCommand.isEnabled = current != nil
        guard let track = current else { duration = 0; MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        let actualDuration = item?.duration.seconds ?? 0
        let shownDuration = actualDuration.isFinite && actualDuration > 0 ? actualDuration : Double(track.seconds)
        if duration != shownDuration { duration = shownDuration }
        loading = wantsPlay && audio.timeControlStatus != .playing
        let actualTime = item?.currentTime().seconds ?? 0
        if let point = resumePoint { elapsed = point.seconds }
        else if let seek = pendingSeek { elapsed = seek.seconds }
        else if item != nil, actualTime.isFinite { elapsed = max(0, actualTime) }
        if let item, audio.timeControlStatus == .playing, pendingSeek == nil, actualTime.isFinite, actualTime > 0,
           item !== recordedItem, let active = resolved[ObjectIdentifier(item)], active.entryID == currentEntry?.id {
            recordedItem = item
            listening.recordPlayback(track)
        }
        var info: [String: Any] = [MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed, MPNowPlayingInfoPropertyPlaybackRate: audio.rate,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index, MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        persistQueue()
    }
}

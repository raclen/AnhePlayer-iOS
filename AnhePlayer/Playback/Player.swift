import AVFoundation
import Combine
import MediaPlayer
import UIKit

@MainActor
final class Player: ObservableObject {
    typealias QueueEntry = PlaybackQueueEntry

    enum SleepTimer: Equatable {
        case countdown(Date)
        case endOfTrack(UUID)
    }

    enum RadioOrigin: Equatable {
        case directory, favorites
    }

    nonisolated static let radioReconnectKey = "radio-auto-reconnect"
    nonisolated static let autoSwitchSourceKey = "auto-switch-source"
    nonisolated static let autoResumeOnLaunchKey = "auto-resume-on-launch"
    nonisolated static let bluetoothLyricsKey = "bluetooth-car-lyrics"
    nonisolated static let bluetoothLyricsModeKey = "bluetooth-car-lyrics-mode"
    nonisolated static let bluetoothLyricsOnlyConnectedKey = "bluetooth-car-lyrics-only-connected"
    nonisolated static let bluetoothLyricsTranslationKey = "bluetooth-car-lyrics-translation"
    private static let audioMixingKey = "allow-audio-mixing"

    @Published private(set) var allowsAudioMixing: Bool
    @Published private(set) var queue: [QueueEntry] = []
    @Published private(set) var index = 0
    @Published private(set) var wantsPlay = false
    @Published private(set) var loading = false
    @Published private(set) var isActuallyPlaying = false
    @Published private(set) var playbackLog = PlaybackLogState()
    @Published private(set) var currentAudioDetails: PlaybackAudioDetails?
    @Published private(set) var finished = false
    @Published private(set) var problem: String?
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var canSeek = false
    @Published private(set) var sleepTimer: SleepTimer?
    @Published private(set) var offlineOnly = false
    @Published private(set) var radioRecoveryMessage: String?
    @Published private(set) var recentRadio = RadioRecentHistory.restore(UserDefaults.standard.data(forKey: "domestic-radio-recent"))
    @Published private(set) var recentGlobalRadio = RadioRecentHistory.restore(UserDefaults.standard.data(forKey: "global-radio-recent"), global: true)
    @Published private var order = PlaybackOrder()
    var mode: PlaybackMode { order.mode }
    var currentEntry: QueueEntry? { queue.indices.contains(index) ? queue[index] : nil }
    var current: Track? { currentEntry?.track }
    var isRadio: Bool { suspendedMusic != nil }
    var hasMusicToRestore: Bool { !(suspendedMusic?.entries.isEmpty ?? true) }
    var currentRadioStation: RadioStation? { current.flatMap { radioStations[$0.id] } }

    func removeRecentRadio(_ id: UUID, global: Bool) {
        let current = global ? recentGlobalRadio : recentRadio
        let updated = current.filter { $0.id != id }
        guard updated.count != current.count else { return }
        let key = global ? "global-radio-recent" : "domestic-radio-recent"
        if updated.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
        else {
            guard let data = try? JSONEncoder().encode(updated) else { return }
            UserDefaults.standard.set(data, forKey: key)
        }
        if global { recentGlobalRadio = updated } else { recentRadio = updated }
    }

    func clearRecentRadio(global: Bool) {
        let key = global ? "global-radio-recent" : "domestic-radio-recent"
        UserDefaults.standard.removeObject(forKey: key)
        if global { recentGlobalRadio = [] } else { recentRadio = [] }
    }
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
        let generation: UUID
        let sourceID: UUID?
        let sourceName: String?
        let sourceFingerprint: String?
        let defaultRevision: Int
        let upgradedToHTTPS: Bool
        let onlineMusic: Bool
        let refreshedLink: Bool
        var refreshDeadline: TimeInterval?
        let platform: PlaybackLogPlatform
        let trace: AppDiagnostics.Trace
        var alternative = false
        var startupDeadline: TimeInterval?
        let attemptID = UUID()

        func failureMessage(_ fallback: String) -> String {
            upgradedToHTTPS ? "音源返回了 HTTP 地址，改用 HTTPS 后仍无法播放。请检查网络或更换音源。" : fallback
        }
    }

    private struct SuspendedMusic {
        let entries: [QueueEntry]
        let index: Int
        let seconds: Double
        let order: PlaybackOrder
        let offlineOnly: Bool
    }

    private let audio = AVQueuePlayer()
    let effects = AudioEffects()
    private let sources: SourceLibrary
    private let listening: ListeningLibrary
    private let offlineFiles: OfflinePlaybackFiles
    private var generation = UUID()
    private var resolved: [ObjectIdentifier: ResolvedItem] = [:]
    private var qmcLoaders: [ObjectIdentifier: QmcStreamResourceLoader] = [:]
    private var nextToLoad: UUID?
    private var fetch: Task<Void, Never>?
    private var deferredError: (message: String, reason: DiagnosticCode, trace: AppDiagnostics.Trace)?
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
    private var resumeSeekID = UUID()
    private var sleepTask: Task<Void, Never>?
    private var suspendedMusic: SuspendedMusic?
    private var radioFavoriteIDs: Set<String>?
    private var radioStations: [String: RadioStation] = [:]
    private var recordedRadioEntryID: UUID?
    private var radioRecovery = RadioPlaybackRecovery()
    private var radioRetry: Task<Void, Never>?
    private var radioWatchdog: Task<Void, Never>?
    private var musicWatchdog: Task<Void, Never>?
    private var musicProgress: OnlineMusicPlaybackProgress?
    private var refreshingLinkBefore: TimeInterval?
    private var lastActiveAttempt: UUID?
    private var confirmedMusicPosition: (attempt: UUID, entry: UUID, seconds: Double)?
    private var musicRecovery: OnlinePlaybackRecovery?
    private var musicRecoveryTask: Task<Void, Never>?
    private var recoveryWindow: [(AVPlayerItem, ResolvedItem)] = []
    private var recoveryObservation: (time: TimeInterval, position: TimeInterval)?
    private var originalLinkRefreshed = false
    private var promotedDefaultAttempt: UUID?
    private var musicRecoveryDeadlineTask: Task<Void, Never>?
    private var radioAutoReconnect: Bool { UserDefaults.standard.object(forKey: Self.radioReconnectKey) as? Bool ?? true }
    private var autoSwitchSource: Bool { UserDefaults.standard.object(forKey: Self.autoSwitchSourceKey) as? Bool ?? true }
    private var autoResumeOnLaunch: Bool { UserDefaults.standard.bool(forKey: Self.autoResumeOnLaunchKey) }
    private var didAttemptLaunchAutoResume = false
    private var artworkState = NowPlayingArtworkState<MPMediaItemArtwork>()
    private var artworkTask: Task<Void, Never>?
    private var artworkVersions: [String: UUID] = [:]
    private var localArtworkVersions: [String: UUID] = [:]
    private var audioDetailsTracker = PlaybackAudioDetailsTracker<UUID>()
    private var audioDetailsTask: Task<Void, Never>?
    private var audioDetailsInspectedAttempt: UUID?
    private var pendingAudioResourceSizes: [UUID: Int64] = [:]
    private var bluetoothLyricsTimeline = BluetoothLyricsTimeline.empty
    private var bluetoothLyricsEntryID: UUID?
    private var bluetoothLyricsLoadingEntryID: UUID?
    private var bluetoothLyricsLoadTask: Task<Void, Never>?
    private var bluetoothLyricsTickTask: Task<Void, Never>?
    private var bluetoothLyricsEnabled: Bool { UserDefaults.standard.bool(forKey: Self.bluetoothLyricsKey) }
    private var bluetoothLyricsMode: BluetoothLyricsMode {
        BluetoothLyricsMode.fromStoredValue(UserDefaults.standard.string(forKey: Self.bluetoothLyricsModeKey))
    }
    private var bluetoothLyricsOnlyWhenConnected: Bool {
        UserDefaults.standard.object(forKey: Self.bluetoothLyricsOnlyConnectedKey) as? Bool ?? true
    }
    private var bluetoothLyricsIncludeTranslation: Bool {
        UserDefaults.standard.bool(forKey: Self.bluetoothLyricsTranslationKey)
    }

    var canSleepAfterTrack: Bool { !isRadio && currentEntry != nil && !finished && problem == nil }

    init(sources: SourceLibrary, listening: ListeningLibrary, localMusic: LocalMusicFiles, offlineDownloads: OfflineDownloadFiles) {
        allowsAudioMixing = UserDefaults.standard.bool(forKey: Self.audioMixingKey)
        self.sources = sources
        self.listening = listening
        offlineFiles = OfflinePlaybackFiles(local: localMusic, downloads: offlineDownloads)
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
            owner.updateBluetoothLyricsRoute()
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
            offlineOnly = saved.offlineOnly == true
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
        startMusic(list, from: position, offlineOnly: false)
    }

    func playSearchResult(_ track: Track) {
        guard !track.isRadio else { return }
        if let music = suspendedMusic {
            clearRadioSession()
            order = music.order
            offlineOnly = music.offlineOnly
            queue = music.entries
            index = music.entries.indices.contains(music.index) ? music.index : 0
        }
        guard !queue.isEmpty else {
            play([track], from: 0)
            return
        }
        if offlineOnly, (try? offlineFiles.address(for: track)) == nil {
            play([track], from: 0)
            return
        }
        syncCurrentIndex()
        let previousCurrentID = currentEntry?.id
        let plan = PlaybackQueueSearchInsertion.plan(track: track, in: queue, currentIndex: index)
        if plan.replacedExisting {
            if let existing = currentEntry, existing.id == plan.targetID {
                queue = plan.entries
                if !wantsPlay { resume() }
                else { updateStatus(); savePlaybackPosition() }
                return
            }
            order.reconcile(with: plan.entries.map(\.id), current: plan.targetID)
            loadQueue(plan.entries, at: plan.targetIndex, autoplay: true)
            return
        }
        let anchor = previousCurrentID ?? plan.targetID
        order.reconcile(with: plan.entries.map(\.id), current: anchor,
                        playNext: plan.insertedNextID.map { [$0] } ?? [])
        loadQueue(plan.entries, at: plan.targetIndex, autoplay: true)
    }

    func attemptAutoResumeOnLaunch(isForeground: Bool) {
        guard !didAttemptLaunchAutoResume, isForeground else { return }
        didAttemptLaunchAutoResume = true
        guard autoResumeOnLaunch, !isRadio, !wantsPlay, !finished, problem == nil,
              currentEntry != nil else { return }
        resume()
    }

    func playShuffled(_ list: [Track]) {
        guard let position = list.indices.randomElement() else { return }
        startMusic(list, from: position, offlineOnly: false, playbackMode: .shuffle)
    }

    func playOffline(_ list: [Track]) async -> Int? {
        let token = generation, files = offlineFiles
        let work = Task.detached(priority: .userInitiated) { files.availableTracks(in: list) }
        let available = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled, generation == token else { return nil }
        if !available.isEmpty { startMusic(available, from: 0, offlineOnly: true) }
        return available.count
    }

    private func startMusic(_ list: [Track], from position: Int, offlineOnly: Bool, playbackMode: PlaybackMode? = nil) {
        guard list.indices.contains(position), !list.contains(where: \.isRadio) else { return }
        let entries = list.map { QueueEntry(track: $0) }
        let musicMode = playbackMode ?? suspendedMusic?.order.mode ?? mode
        clearRadioSession()
        self.offlineOnly = offlineOnly
        order = PlaybackOrder(musicMode, ids: entries.map(\.id), current: entries[position].id)
        loadQueue(entries, at: position, autoplay: true)
    }

    func playRadio(_ stations: [RadioStation], at id: UUID, origin: RadioOrigin, step: Int? = nil) {
        var seen = Set<UUID>()
        let unique = stations.filter { $0.canPlay && seen.insert($0.id).inserted }
        let entries = unique.map { QueueEntry(track: $0.track) }
        guard let position = unique.firstIndex(where: { $0.id == id }) else { return }
        if !isRadio {
            syncCurrentIndex()
            savePlaybackPosition()
            suspendedMusic = SuspendedMusic(entries: queue, index: index, seconds: savedSeconds, order: order, offlineOnly: offlineOnly)
        }
        offlineOnly = false
        radioStations = Dictionary(uniqueKeysWithValues: zip(entries.map(\.track.id), unique))
        radioFavoriteIDs = origin == .favorites ? Set(entries.map(\.track.id)) : nil
        radioRecovery = RadioPlaybackRecovery()
        if let step { radioRecovery.beginStep(step, remaining: entries.count - 2) }
        // 手动切台可循环；仅本次切台失败可尝试后续台，正常收听断流时只重连当前台。
        order = PlaybackOrder(.repeatAll, ids: entries.map(\.id), current: entries[position].id)
        loadQueue(entries, at: position, autoplay: true)
    }

    func updateRadioFavorites(_ favorites: [RadioStation]) {
        guard radioFavoriteIDs != nil, let currentEntry, let playing = currentRadioStation else { return }
        var seen = Set<String>()
        let favorites = favorites.filter { $0.isGlobal == playing.isGlobal && $0.canPlay && seen.insert($0.track.id).inserted }
        radioFavoriteIDs = Set(favorites.map { $0.track.id })
        radioStations = Dictionary(uniqueKeysWithValues: favorites.map { ($0.track.id, $0) })
        if radioStations[currentEntry.track.id] == nil { radioStations[currentEntry.track.id] = playing }
        let old = Dictionary(uniqueKeysWithValues: queue.map { ($0.track.id, $0) })
        var entries = favorites.map { station in old[station.track.id] ?? QueueEntry(track: station.track) }
        // 取消当前台的收藏时先留住该播放项；下一次切台后它才离开队列。
        if !entries.contains(where: { $0.id == currentEntry.id }) { entries.insert(currentEntry, at: 0) }
        updateRadioQueue(entries, keeping: currentEntry.id)
    }

    private func updateRadioQueue(_ entries: [QueueEntry], keeping currentID: UUID) {
        guard entries.map(\.id) != entryIDs, let position = entries.firstIndex(where: { $0.id == currentID }) else { return }
        // 直播只读当前播放项；追加或整理收藏不干预正在解析、播放或重连的频道。
        queue = entries; index = position
        order.reconcile(with: entryIDs, current: currentID)
        updateStatus()
    }

    func leaveRadio() {
        guard let music = suspendedMusic else { return }
        clearRadioSession()
        order = music.order
        offlineOnly = music.offlineOnly
        loadQueue(music.entries, at: music.index, autoplay: false, resumeAt: music.seconds)
    }

    private func clearRadioSession() {
        suspendedMusic = nil; radioFavoriteIDs = nil; radioStations = [:]; recordedRadioEntryID = nil
        radioRecovery = RadioPlaybackRecovery()
    }

    private func loadQueue(_ entries: [QueueEntry], at position: Int, autoplay: Bool, resumeAt seconds: Double = 0,
                           refreshingBefore deadline: TimeInterval? = nil) {
        if autoplay {
            let platform = entries.indices.contains(position) ? PlaybackLogPlatform(source: entries[position].track.source) : .unknown
            AppDiagnostics.shared.record(isRadio ? .radio : .player, .play, count: entries.count, index: position, platform: platform)
        }
        cancelRadioRecovery()
        cancelMusicWatchdog()
        cancelBluetoothLyricsTick()
        cancelOnlineRecovery(reset: true)
        refreshingLinkBefore = deadline
        confirmedMusicPosition = nil; lastActiveAttempt = nil; promotedDefaultAttempt = nil
        if entries.isEmpty { offlineOnly = false }
        if case .endOfTrack(let expected)? = sleepTimer, !entries.indices.contains(position) || entries[position].id != expected {
            cancelSleepTimer()
        }
        generation = UUID(); fetch?.cancel(); fetch = nil; resolved.removeAll(); qmcLoaders.removeAll(); itemStatus = nil
        resetAudioDetails()
        resumeSeekID = UUID()
        audio.pause(); audio.removeAllItems(); queue = entries; index = position; nextToLoad = currentEntry?.id
        playbackLog.select(entryID: currentEntry?.id, track: current)
        pendingSeek = nil; elapsed = seconds; finished = false; problem = nil; deferredError = nil; resumeAfterInterruption = false
        resumePoint = currentEntry.flatMap { entry in seconds > 0 ? (entry.id, seconds, false) : nil }
        wantsPlay = autoplay; loading = autoplay
        if autoplay {
            do { try activate(); fill() } catch { stopWithError("无法启用系统音频会话。", reason: .audioSession) }
        } else {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        updateStatus()
        savePlaybackPosition()
    }

    private func position(of id: UUID) -> Int? { queue.firstIndex { $0.id == id } }

    func containsInQueue(_ track: Track) -> Bool {
        queue.contains { $0.track.id == track.id } || suspendedMusic?.entries.contains { $0.track.id == track.id } == true
    }

    private func skipTarget(_ direction: Int) -> UUID? {
        guard let currentEntry else { return nil }
        return order.skip(direction, from: currentEntry.id, in: entryIDs)
    }

    private func nextAutomatic(after id: UUID, in ids: [UUID]) -> UUID? {
        isRadio ? nil : order.next(after: id, in: ids)
    }

    func setMode(_ mode: PlaybackMode) {
        guard !isRadio else { return }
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

    func canEnqueue(_ track: Track) -> Bool {
        !isRadio && !track.isRadio && (!offlineOnly || (try? offlineFiles.address(for: track)) != nil)
    }

    func enqueue(_ track: Track, next: Bool) {
        guard canEnqueue(track) else { return }
        insertInQueue([track], next: next)
    }

    func enqueue(_ tracks: [Track], next: Bool = false) async -> Int? {
        guard !isRadio, !Task.isCancelled else { return nil }
        let music = tracks.filter { !$0.isRadio }
        var available = music
        if offlineOnly {
            let token = generation, files = offlineFiles
            let work = Task.detached(priority: .userInitiated) { files.availableTracks(in: music) }
            available = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, generation == token, offlineOnly, !isRadio else { return nil }
        }
        insertInQueue(available, next: next)
        return available.count
    }

    private func insertInQueue(_ tracks: [Track], next: Bool) {
        guard !tracks.isEmpty else { return }
        syncCurrentIndex()
        let entries = tracks.map { QueueEntry(track: $0) }
        guard let currentEntry else {
            order = PlaybackOrder(mode, ids: entries.map(\.id), current: entries.first?.id)
            loadQueue(entries, at: 0, autoplay: false); return
        }
        var updated = queue
        updated.insert(contentsOf: entries, at: next ? index + 1 : updated.count)
        editQueue(updated, keeping: currentEntry.id, playNext: next ? entries.map(\.id) : [])
    }

    func removeFromQueue(_ id: UUID) { removeFromQueue([id]) }

    @discardableResult func removeFromQueue(_ ids: Set<UUID>) -> Int {
        guard !isRadio else { return 0 }
        syncCurrentIndex()
        guard let currentEntry,
              let removal = PlaybackQueueRemoval(entries: queue, currentID: currentEntry.id, removing: ids, order: order) else { return 0 }
        let count = queue.count - removal.entries.count
        if removal.currentID == currentEntry.id {
            editQueue(removal.entries, keeping: currentEntry.id)
        } else {
            let position = removal.entries.firstIndex { $0.id == removal.currentID } ?? 0
            order.reconcile(with: removal.entries.map(\.id), current: removal.currentID ?? currentEntry.id)
            loadQueue(removal.entries, at: position, autoplay: wantsPlay && removal.shouldAutoplay)
        }
        return count
    }

    func removeLocalCopies(_ trackIDs: Set<String>) {
        guard !trackIDs.isEmpty else { return }
        func matchingEntries(_ entries: [QueueEntry]) -> Set<UUID> {
            Set(entries.lazy.filter { $0.track.isLocal && trackIDs.contains($0.track.id) }.map(\.id))
        }
        if let music = suspendedMusic {
            guard music.entries.indices.contains(music.index) else { return }
            let current = music.entries[music.index].id
            guard let removal = PlaybackQueueRemoval(entries: music.entries, currentID: current,
                                                     removing: matchingEntries(music.entries), order: music.order) else { return }
            let ids = removal.entries.map(\.id)
            let position = ids.firstIndex { $0 == removal.currentID } ?? 0
            let seconds = removal.currentID == current ? music.seconds : 0
            let offline = music.offlineOnly && !ids.isEmpty
            var savedOrder = music.order
            savedOrder.reconcile(with: ids, current: removal.currentID ?? current)
            suspendedMusic = SuspendedMusic(entries: removal.entries, index: position, seconds: seconds,
                                            order: savedOrder, offlineOnly: offline)
            // 当前仍在收听电台，也要立刻保存清理后的音乐队列供异常退出后恢复。
            saveQueueSnapshot(.init(tracks: removal.entries.map(\.track), index: position, seconds: seconds,
                                    mode: savedOrder.mode, shuffledPositions: savedOrder.savedOrder(in: ids),
                                    offlineOnly: offline ? true : nil), force: true, finished: false)
        } else {
            removeFromQueue(matchingEntries(queue))
        }
    }

    func moveQueueEntries(from offsets: IndexSet, to destination: Int, expectedIDs: [UUID]) {
        guard !isRadio else { return }
        syncCurrentIndex()
        guard visibleQueue.map(\.id) == expectedIDs else { return }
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

    private func editQueue(_ entries: [QueueEntry], keeping currentID: UUID, playNext: [UUID] = []) {
        guard let position = entries.firstIndex(where: { $0.id == currentID }) else { return }
        // 编辑队列必须作废搜索/取址，但保留当前实际项和本轮已尝试平台。
        let wasRecovering = musicRecoveryTask != nil
        cancelOnlineRecovery(reset: false)
        let previousTarget = nextToLoad
        let submitted = resolved.values.contains { $0.entryID == currentID }
        queue = entries; index = position
        let ids = entryIDs
        order.reconcile(with: ids, current: currentID, playNext: playNext)
        let next = submitted || finished ? nextAutomatic(after: currentID, in: ids) : currentID
        var newTarget = next

        // 只替换受编辑影响的预取条目，不移除当前 AVPlayerItem 或重置它的进度。
        if let item = audio.currentItem, resolved[ObjectIdentifier(item)]?.entryID == currentID {
            for upcoming in audio.items() where upcoming !== item {
                let key = ObjectIdentifier(upcoming)
                if let next, resolved[key]?.entryID == next { newTarget = nextAutomatic(after: next, in: ids) }
                else { resolved.removeValue(forKey: key); qmcLoaders.removeValue(forKey: key); audio.remove(upcoming) }
            }
        }
        if previousTarget != newTarget {
            cancelBluetoothLyricsTick()
            generation = UUID(); fetch?.cancel(); fetch = nil; deferredError = nil
            resumeSeekID = UUID(); resumePoint?.inFlight = false
        }
        nextToLoad = newTarget
        if wasRecovering {
            cancelBluetoothLyricsTick()
            generation = UUID(); fetch?.cancel(); fetch = nil; deferredError = nil
            nextToLoad = currentID
        }
        startCurrentItem(); fill(); updateStatus(); savePlaybackPosition()
    }

    func selectQueueEntry(_ id: UUID) {
        syncCurrentIndex()
        if id == currentEntry?.id { toggle() }
        else {
            if isRadio { radioRecovery = RadioPlaybackRecovery() }
            jump(to: id)
        }
    }

    func skip(_ step: Int) {
        syncCurrentIndex()
        guard let target = skipTarget(step) else { return }
        if isRadio { radioRecovery.beginStep(step, remaining: queue.count - 2) }
        jump(to: target)
    }

    private func jump(to id: UUID) {
        guard let target = position(of: id) else { return }
        if isRadio {
            let entries = radioFavoriteIDs.map { favorites in queue.filter { $0.id == id || favorites.contains($0.track.id) } } ?? queue
            guard let position = entries.firstIndex(where: { $0.id == id }) else { return }
            if let old = currentEntry, let favorites = radioFavoriteIDs, old.id != id, !favorites.contains(old.track.id) {
                radioStations[old.track.id] = nil
            }
            loadQueue(entries, at: position, autoplay: true)
            return
        }
        if case .endOfTrack? = sleepTimer { cancelSleepTimer() }
        let items = audio.items()
        if items.count >= 2, resolved[ObjectIdentifier(items[1])]?.entryID == id {
            cancelOnlineRecovery(reset: true)
            // 锁屏或耳机切歌直接消费已排好的条目，不重新联网解析同一首。
            qmcLoaders.removeValue(forKey: ObjectIdentifier(items[0]))
            resolved.removeValue(forKey: ObjectIdentifier(items[0])); audio.advanceToNextItem()
            index = target; elapsed = 0; resume(); return
        }
        loadQueue(queue, at: target, autoplay: true)
    }
    func toggle() { wantsPlay ? pause() : resume() }
    func pause() {
        cancelBluetoothLyricsTick()
        resumeAfterInterruption = false; wantsPlay = false; audio.pause()
        resumeSeekID = UUID(); resumePoint?.inFlight = false
        cancelOnlineRecovery(reset: false)
        if let step = playbackLog.steps.last {
            playbackLog.record(step.platform, status: step.status == .searching || step.status == .resolving ? .cancelled : .paused)
        }
        cancelMusicWatchdog()
        refreshingLinkBefore = nil
        if let item = audio.currentItem {
            resolved[ObjectIdentifier(item)]?.refreshDeadline = nil
            resolved[ObjectIdentifier(item)]?.startupDeadline = nil
        }
        if !isRadio, audio.items().isEmpty {
            // 暂停正在解析的当前曲；已存在当前项时，保留属于下一首的预取任务。
            fetch?.cancel(); fetch = nil
        }
        if isRadio {
            // 直播暂停就断开流，恢复时重新连接，不从旧的缓冲继续播放。
            cancelRadioRecovery()
            radioRecovery = RadioPlaybackRecovery()
            cancelBluetoothLyricsTick()
            generation = UUID(); fetch?.cancel(); fetch = nil; resolved.removeAll(); qmcLoaders.removeAll(); itemStatus = nil
            audio.removeAllItems(); nextToLoad = currentEntry?.id; deferredError = nil
        }
        updateStatus(); savePlaybackPosition()
    }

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
        if isRadio, !wantsPlay {
            radioRecovery = RadioPlaybackRecovery()
            loadQueue(queue, at: index, autoplay: true); return
        }
        if !isRadio, let item = audio.currentItem, item.status == .failed {
            if let entry = resolved[ObjectIdentifier(item)] { rememberActualPosition(item: item, entry: entry) }
            let seconds = resumePoint?.entry == currentEntry.id ? (resumePoint?.seconds ?? 0) : 0
            loadQueue(queue, at: index, autoplay: true, resumeAt: seconds); return
        }
        if finished || problem != nil {
            let target = finished ? (nextAutomatic(after: currentEntry.id, in: entryIDs).flatMap { position(of: $0) } ?? index) : index
            let point = resumePoint
            let seconds = point?.entry == queue[target].id ? (point?.seconds ?? 0) : 0
            loadQueue(queue, at: target, autoplay: true, resumeAt: seconds); return
        }
        do { try activate(); wantsPlay = true; startCurrentItem(); fill(); updateStatus(); savePlaybackPosition() }
        catch { stopWithError("无法恢复音频会话。", reason: .audioSession) }
    }
    private func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try configureAudioSession(session, mixing: allowsAudioMixing)
        try session.setActive(true)
    }

    func setAudioMixing(_ enabled: Bool) throws {
        guard enabled != allowsAudioMixing else { return }
        if wantsPlay {
            // 活跃会话可以直接更新类别选项，无需停播或重新激活。
            try configureAudioSession(AVAudioSession.sharedInstance(), mixing: enabled)
        }
        UserDefaults.standard.set(enabled, forKey: Self.audioMixingKey)
        allowsAudioMixing = enabled
    }

    private func configureAudioSession(_ session: AVAudioSession, mixing: Bool) throws {
        try session.setCategory(.playback, mode: .default, options: mixing ? [.mixWithOthers] : [])
    }

    private func seekableRanges(for item: AVPlayerItem) -> [ClosedRange<Double>] {
        guard !isRadio, item.status == .readyToPlay, resumePoint == nil, !finished, problem == nil else { return [] }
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
        cancelBluetoothLyricsTick()
        guard seconds.isFinite, let item = audio.currentItem,
              let activeID = resolved[ObjectIdentifier(item)]?.entryID, entryID == nil || entryID == activeID else { return }
        let targets = seekableRanges(for: item).map { min(max(seconds, $0.lowerBound), $0.upperBound) }
        guard let target = targets.min(by: { abs($0 - seconds) < abs($1 - seconds) }) else { return }
        cancelOnlineRecovery(reset: false)
        cancelMusicWatchdog()
        resumeSeekID = UUID()
        resolved[ObjectIdentifier(item)]?.startupDeadline = nil
        resolved[ObjectIdentifier(item)]?.refreshDeadline = nil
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
        let stamp = UUID(), token = generation
        resumeSeekID = stamp
        let duration = item.duration.seconds
        let target = duration.isFinite && duration > 0 ? min(point.seconds, max(0, duration - 0.25)) : point.seconds
        let time = CMTime(seconds: target, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.15, preferredTimescale: 600)
        item.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.generation == token, self.resumeSeekID == stamp,
                      self.audio.currentItem === item, self.resumePoint?.entry == point.entry else { return }
                guard self.wantsPlay else { self.resumePoint?.inFlight = false; return }
                self.resumePoint = nil
                self.startCurrentItem(); self.updateStatus(); self.savePlaybackPosition()
            }
        }
    }

    func savePlaybackPosition() { persistQueue(force: true) }

    private var savedSeconds: Double {
        finished ? 0 : (resumePoint?.seconds ?? (pendingSeek == nil ? elapsed : (lastSavedQueue?.seconds ?? 0)))
    }

    private func persistQueue(force: Bool = false) {
        guard !isRadio else { return }
        if queue.isEmpty, lastSavedQueue == nil, mode == .sequential { return }
        let seconds = savedSeconds
        let snapshot = ListeningLibrary.QueueSnapshot(tracks: queue.map(\.track), index: index, seconds: seconds,
                                                       mode: mode, shuffledPositions: order.savedOrder(in: entryIDs),
                                                       offlineOnly: offlineOnly ? true : nil)
        saveQueueSnapshot(snapshot, force: force, finished: finished)
    }

    private func saveQueueSnapshot(_ snapshot: ListeningLibrary.QueueSnapshot, force: Bool, finished: Bool) {
        if let saved = lastSavedQueue, snapshot.tracks == saved.tracks, snapshot.index == saved.index,
           (snapshot.mode ?? .sequential) == (saved.mode ?? .sequential), snapshot.shuffledPositions == saved.shuffledPositions,
           snapshot.offlineOnly == saved.offlineOnly {
            let delta = abs(snapshot.seconds - saved.seconds)
            guard delta >= (force ? 0.25 : 5) || finished && saved.seconds != 0 else { return }
        }
        if listening.storeQueue(snapshot) { lastSavedQueue = snapshot }
    }

    // 提前向系统播放器排入下一首。正常切歌不依赖锁屏后主界面重新获得执行时间。
    private func fill() {
        guard musicRecoveryTask == nil, fetch == nil, deferredError == nil, problem == nil, !finished,
              wantsPlay || !audio.items().isEmpty, audio.items().count < 2,
              let nextToLoad, let position = position(of: nextToLoad) else { return }
        let token = generation, entry = queue[position]
        if entry.id == currentEntry?.id {
            playbackLog.select(entryID: entry.id, track: entry.track)
            playbackLog.record(PlaybackLogPlatform(source: entry.track.source), status: .resolving,
                               newAttempt: playbackLog.steps.last?.status == .failed)
        }
        let retryDeadline = entry.id == currentEntry?.id ? refreshingLinkBefore : nil
        // 在发起取流时固定用途；等待期间预载项有可能已经切成当前项。
        let trace = AppDiagnostics.shared.newTrace(audio.items().isEmpty ? .current : .prefetch)
        let platform = PlaybackLogPlatform(source: entry.track.source)
        AppDiagnostics.shared.record(isRadio ? .radio : .player, .resolving, count: queue.count, index: position,
                                     trace: trace, platform: platform)
        fetch = Task { [weak self] in
            guard let self else { return }
            do {
                let address: PlaybackAddress
                var sourceID: UUID?
                var sourceName: String?
                var sourceFingerprint: String?
                var defaultRevision = self.sources.defaultRevision
                if entry.track.isRadio { address = try await RadioCatalog.resolve(entry.track) }
                else if self.offlineOnly || entry.track.isLocal { address = try self.offlineFiles.address(for: entry.track) }
                else {
                    let now = ProcessInfo.processInfo.systemUptime
                    let timeout = retryDeadline.map { min(10, $0 - now) } ?? 10
                    guard timeout > 0 else { throw PlayerIssue("播放地址重取超时，点击播放可重新取流。", code: .resolveTimeout) }
                    if let offline = self.offlineFiles.downloads.address(for: entry.track) { address = offline }
                    else {
                        let route = try await self.sources.playbackRoute(for: entry.track, resolveTimeout: timeout)
                        address = route.address; sourceID = route.sourceID; sourceFingerprint = route.fingerprint
                        sourceName = route.sourceName
                        defaultRevision = route.defaultRevision
                    }
                    if let retryDeadline, ProcessInfo.processInfo.systemUptime >= retryDeadline {
                        throw PlayerIssue("播放地址重取超时，点击播放可重新取流。", code: .resolveTimeout)
                    }
                }
                guard self.generation == token, !Task.isCancelled else { return }
                self.fetch = nil
                guard self.nextToLoad == entry.id else { self.fill(); return }
                if let sourceID, let sourceFingerprint,
                   !self.sources.containsSource(sourceID, fingerprint: sourceFingerprint) { self.fill(); return }
                if retryDeadline != nil { self.refreshingLinkBefore = nil }
                let online = !self.offlineOnly && !address.url.isFileURL && MusicPlatform(rawValue: entry.track.source) != nil
                let resolvedItem = ResolvedItem(entryID: entry.id, generation: token, sourceID: sourceID, sourceName: sourceName,
                                                sourceFingerprint: sourceFingerprint, defaultRevision: defaultRevision,
                                                upgradedToHTTPS: address.upgradedToHTTPS, onlineMusic: online,
                                                refreshedLink: retryDeadline != nil, refreshDeadline: retryDeadline,
                                                platform: PlaybackLogPlatform(source: address.url.isFileURL && MusicPlatform(rawValue: entry.track.source) != nil ? "downloaded" : entry.track.source),
                                                trace: trace)
                let item = try self.makePlayerItem(for: address, token: token, attemptID: resolvedItem.attemptID)
                let tail = self.audio.items().last
                guard self.audio.canInsert(item, after: tail) else {
                    self.qmcLoaders.removeValue(forKey: ObjectIdentifier(item))
                    throw PlayerIssue("系统播放器无法接收这首歌。", code: .playerRejected)
                }
                AppDiagnostics.shared.record(self.isRadio ? .radio : .player, .resolved, trace: trace, platform: resolvedItem.platform)
                if entry.id == self.currentEntry?.id {
                    self.playbackLog.record(resolvedItem.platform, status: .loading,
                                            sourceID: resolvedItem.sourceID, sourceName: resolvedItem.sourceName)
                }
                self.resolved[ObjectIdentifier(item)] = resolvedItem
                if online, tail == nil, let point = self.resumePoint, point.entry == entry.id {
                    // 从已有断点重试，若 seek 成功但尚未恢复出声就再次失败，保留原断点。
                    self.confirmedMusicPosition = (resolvedItem.attemptID, entry.id, point.seconds)
                }
                self.nextToLoad = self.nextAutomatic(after: entry.id, in: self.entryIDs)
                self.audio.insert(item, after: tail)
                if tail == nil { self.restoreRecoveryWindow(after: item) }
                self.startCurrentItem()
                self.fill()
            } catch {
                guard self.generation == token, !Task.isCancelled else { return }
                self.fetch = nil
                guard self.nextToLoad == entry.id, let position = self.position(of: entry.id) else { self.fill(); return }
                if retryDeadline != nil { self.refreshingLinkBefore = nil }
                let reason = DiagnosticCode.classify(error)
                AppDiagnostics.shared.record(self.isRadio ? .radio : .player, .resolveFailed,
                                             count: self.queue.count, index: position, trace: trace, platform: platform, reason: reason)
                let message = (error as? PlayerIssue)?.message ?? (entry.track.isRadio ? "无法连接直播电台，请重试。" : "歌曲解析失败，请重试。")
                if entry.id == self.currentEntry?.id, self.audio.items().isEmpty {
                    self.playbackLog.record(PlaybackLogPlatform(source: entry.track.source), status: .failed, failure: .resolve)
                }
                if entry.id == self.currentEntry?.id, self.audio.items().isEmpty,
                   self.recoverOnline(entry: entry, failure: .resolve) { return }
                self.deferredError = (message, reason, trace)
                if self.audio.items().isEmpty {
                    self.index = position
                    if self.isRadio { self.handleRadioFailure(message, reconnect: false) }
                    else { self.stopWithError(message, reason: reason, trace: trace) }
                }
            }
            self.updateStatus()
        }
    }

    // 在线 QMC 地址通过资源加载器按字节流解密；其余地址保持原生或本地文件加载。
    private func makePlayerItem(for address: PlaybackAddress, token: UUID, attemptID: UUID) throws -> AVPlayerItem {
        if let cipher = address.qmcCipher, !address.url.isFileURL {
            let loader = QmcStreamResourceLoader(sourceURL: address.url, cipher: cipher) { [weak self] size in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.recordAudioResourceSize(size, for: attemptID)
                }
            }
            guard let customURL = loader.customAssetURL() else { throw PlayerIssue("QMC 播放地址无效。") }
            let asset = AVURLAsset(url: customURL)
            asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "AnhePlayer.QMCResourceLoader"))
            let item = AVPlayerItem(asset: asset)
            qmcLoaders[ObjectIdentifier(item)] = loader
            return item
        }
        return address.url.isFileURL ? AVPlayerItem(asset: LocalMusicFiles.asset(at: address.url)) : AVPlayerItem(url: address.url)
    }

    private func itemChanged() {
        itemStatus = nil
        if let item = audio.currentItem, let entry = resolved[ObjectIdentifier(item)],
           let position = position(of: entry.entryID) {
            lastActiveAttempt = entry.attemptID
            if index != position { index = position; elapsed = 0 }
            if playbackLog.entryID != entry.entryID {
                cancelOnlineRecovery(reset: true)
                playbackLog.select(entryID: entry.entryID, track: current)
                playbackLog.record(entry.platform, status: .loading)
            }
            itemStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.audio.currentItem === item else { return }
                    if item.status == .failed {
                        guard self.wantsPlay else { self.updateStatus(); return }
                        if self.isRadio { self.handleRadioFailure("无法播放此电台，请重试或切换电台。") }
                        else if !self.refreshExpiredLink(item, entry: entry, error: item.error) {
                            self.playbackLog.record(entry.platform, status: .failed, failure: .media)
                            if !self.recoverOnline(item: item, resolvedItem: entry, failure: .media) {
                                self.stopWithError(entry.failureMessage("系统无法播放此音频，请检查格式、网络或音源。"),
                                                   expectedAttempt: entry.attemptID, failedItem: item, reason: .media)
                            }
                        }
                    }
                    else {
                        if item.status == .readyToPlay {
                            self.inspectAudioDetailsIfNeeded(item: item, entry: entry)
                        }
                        if self.resumePoint != nil { self.startCurrentItem() }
                        self.updateStatus()
                    }
                }
            }
        } else if let error = deferredError, problem == nil, let nextToLoad, let position = position(of: nextToLoad) {
            index = position; stopWithError(error.message, reason: error.reason, trace: error.trace); return
        }
        fill(); updateStatus()
    }
    private func ended(_ note: Notification, failed: Bool) {
        guard let item = note.object as? AVPlayerItem, let entry = resolved[ObjectIdentifier(item)],
              let position = position(of: entry.entryID) else { return }
        if failed {
            let active = audio.currentItem.flatMap { resolved[ObjectIdentifier($0)]?.attemptID }
            guard PlaybackItemFailureOwnership.accepts(entry.attemptID, current: active, lastActive: lastActiveAttempt) else {
                // 仍在原生队列的预取项要保留映射，等它真正成为当前项后检查状态。
                if !audio.items().contains(where: { $0 === item }) {
                    let key = ObjectIdentifier(item)
                    resolved.removeValue(forKey: key); qmcLoaders.removeValue(forKey: key)
                }
                return
            }
            if !wantsPlay {
                rememberActualPosition(item: item, entry: entry)
                if audio.currentItem == nil { nextToLoad = entry.entryID }
                updateStatus(); return
            }
        }
        if isRadio { index = position; handleRadioFailure("电台直播已中断，点击播放可重新连接。"); return }
        if failed {
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? item.error
            if refreshExpiredLink(item, entry: entry, error: error) { return }
            playbackLog.record(entry.platform, status: .failed, failure: .media)
            if recoverOnline(item: item, resolvedItem: entry, failure: .media) { return }
            if !stopWithError(entry.failureMessage("播放中断，请检查网络或切换音源后重试。"), expectedAttempt: entry.attemptID, failedItem: item, reason: .media) {
                let key = ObjectIdentifier(item)
                resolved.removeValue(forKey: key); qmcLoaders.removeValue(forKey: key)
            }
            return
        }
        let endedKey = ObjectIdentifier(item)
        resolved.removeValue(forKey: endedKey); qmcLoaders.removeValue(forKey: endedKey)
        let successor = nextAutomatic(after: entry.entryID, in: entryIDs)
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

    private func refreshExpiredLink(_ item: AVPlayerItem, entry: ResolvedItem, error: Error?) -> Bool {
        guard wantsPlay, !isRadio, !offlineOnly, !finished, problem == nil, entry.onlineMusic, !entry.refreshedLink,
              !entry.alternative, !originalLinkRefreshed,
              resolved[ObjectIdentifier(item)]?.attemptID == entry.attemptID, pendingSeek == nil,
              let rawURL = (item.asset as? AVURLAsset)?.url else { return false }
        let url = QmcStreamResourceLoader.originURL(from: rawURL) ?? rawURL
        let active = audio.currentItem.flatMap { resolved[ObjectIdentifier($0)]?.attemptID }
        guard PlaybackItemFailureOwnership.accepts(entry.attemptID, current: active, lastActive: lastActiveAttempt),
              entry.entryID == currentEntry?.id, position(of: entry.entryID) != nil else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let deadline: TimeInterval
        if let progress = musicProgress, progress.attemptID == entry.attemptID {
            guard let initial = progress.linkRetryDeadline else { return false }
            deadline = initial
        } else { deadline = now + OnlineMusicPlaybackProgress.Limits().startup }
        guard deadline - now >= 1, Self.hasExpiryEvidence(item, error: error, url: url) else { return false }
        rememberActualPosition(item: item, entry: entry)
        let seconds = resumePoint?.entry == entry.entryID ? (resumePoint?.seconds ?? 0) : 0
        // 只重建当前原生项所处的播放窗口，不改变逻辑队列、随机顺序或音源平台。
        playbackLog.record(entry.platform, status: .failed, failure: .media)
        ensureOnlineRecovery(failedPlatform: entry.platform, failedSourceID: entry.sourceID)
        rebuildCurrentWindow(resumeAt: seconds, refreshingBefore: min(deadline, musicRecovery?.deadline ?? deadline))
        originalLinkRefreshed = true
        return true
    }

    private static func hasExpiryEvidence(_ item: AVPlayerItem, error: Error?, url: URL) -> Bool {
        if let event = item.errorLog()?.events.last,
           ExpiredAudioLink.matchesRequest(url, event.uri.flatMap { URL(string: $0) }.map { QmcStreamResourceLoader.originURL(from: $0) ?? $0 }),
           ExpiredAudioLink.confirmsNativeFailure(status: event.errorStatusCode, domain: event.errorDomain, comment: event.errorComment) {
            return true
        }
        var underlying = error.map { $0 as NSError }
        for _ in 0..<4 {
            guard let candidate = underlying else { break }
            if candidate.userInfo.values.contains(where: {
                guard let response = $0 as? HTTPURLResponse else { return false }
                let reported = response.url.map { QmcStreamResourceLoader.originURL(from: $0) ?? $0 }
                return ExpiredAudioLink.canRefresh(httpStatus: response.statusCode) && ExpiredAudioLink.matchesRequest(url, reported)
            }) { return true }
            underlying = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    @discardableResult
    private func stopWithError(_ message: String, expectedAttempt: UUID? = nil, failedItem: AVPlayerItem? = nil,
                               reason: DiagnosticCode = .unknown, trace: AppDiagnostics.Trace? = nil) -> Bool {
        if let expectedAttempt {
            let active = audio.currentItem.flatMap { resolved[ObjectIdentifier($0)]?.attemptID }
            guard PlaybackItemFailureOwnership.accepts(expectedAttempt, current: active, lastActive: lastActiveAttempt) else { return false }
        }
        syncCurrentIndex()
        if let item = audio.currentItem ?? failedItem, let entry = resolved[ObjectIdentifier(item)] {
            if audio.currentItem == nil, let position = position(of: entry.entryID) { index = position }
            rememberActualPosition(item: item, entry: entry)
        }
        if !isRadio {
            if resumePoint?.entry != currentEntry?.id { resumePoint = nil }
            // 失败后的进度只来自当前条目的断点，不能把上一曲或未完成的拖动写入快照。
            elapsed = resumePoint?.seconds ?? 0
        }
        let failed = (audio.currentItem ?? failedItem).flatMap { resolved[ObjectIdentifier($0)] }
        AppDiagnostics.shared.record(isRadio ? .radio : .player, .playbackFailed,
                                     count: queue.count, index: index, trace: failed?.trace ?? trace,
                                     platform: failed?.platform ?? current.map { PlaybackLogPlatform(source: $0.source) }, reason: reason)
        cancelRadioRecovery()
        cancelMusicWatchdog()
        cancelOnlineRecovery(reset: false)
        if let step = playbackLog.steps.last, step.status != .failed, step.status != .noMatch {
            playbackLog.record(step.platform, status: .failed)
        }
        refreshingLinkBefore = nil
        cancelBluetoothLyricsTick()
        generation = UUID(); fetch?.cancel(); fetch = nil; resolved.removeAll(); qmcLoaders.removeAll(); itemStatus = nil
        pendingSeek = nil; resumePoint?.inFlight = false
        audio.pause(); audio.removeAllItems(); problem = message; wantsPlay = false; loading = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        updateStatus()
        savePlaybackPosition()
        return true
    }

    private func rememberActualPosition(item: AVPlayerItem, entry: ResolvedItem) {
        guard !isRadio, entry.entryID == currentEntry?.id else { return }
        let actual: Double?
        if entry.onlineMusic {
            // seek 的展示目标和 .playing 状态都不等于音频已经推进。
            actual = confirmedMusicPosition.flatMap {
                $0.attempt == entry.attemptID && $0.entry == entry.entryID ? $0.seconds : nil
            }
        } else {
            actual = pendingSeek == nil && resumePoint == nil ? item.currentTime().seconds : nil
        }
        if let actual, actual.isFinite, actual > 0 {
            resumePoint = (entry.entryID, actual, false)
        }
    }

    private func cancelOnlineRecovery(reset: Bool) {
        musicRecoveryTask?.cancel(); musicRecoveryTask = nil
        musicRecoveryDeadlineTask?.cancel(); musicRecoveryDeadlineTask = nil
        musicRecovery?.observe(advancing: false); recoveryObservation = nil
        if reset {
            musicRecovery = nil; recoveryWindow = []; originalLinkRefreshed = false
        }
    }

    private func ensureOnlineRecovery(failedPlatform: PlaybackLogPlatform? = nil, failedSourceID: UUID? = nil) {
        guard let entry = currentEntry else { return }
        if let recovery = musicRecovery, recovery.entryID == entry.id,
           recovery.defaultRevision == sources.defaultRevision, !recovery.canBeginNewCycle { return }
        let id = entry.id
        let descriptors = sources.sourceDescriptors().map {
            PlaybackSourceDescriptor(id: $0.id, name: $0.name, fingerprint: $0.fingerprint)
        }
        musicRecovery = OnlinePlaybackRecovery(entryID: id, original: entry.track, sources: descriptors,
            defaultRevision: sources.defaultRevision,
            initiallyFailedPlatform: failedPlatform.flatMap { MusicPlatform(rawValue: $0.rawValue) },
            skipOriginalFirstSource: failedSourceID == nil || failedSourceID == descriptors.first?.id,
            search: { query, platform in
                // 统一目录入口负责平台分页与限量，不使用任何账号取流接口。
                try await platform.search(query, offset: 0).tracks
            }, resolve: { [weak self] track, sourceID, timeout in
                guard let self else { throw CancellationError() }
                // 不查候选的下载副本；替代路径永不落盘，也不改变原曲的资料或身份。
                let route = try await self.sources.playbackRoute(for: track, sourceID: sourceID, resolveTimeout: timeout)
                return OnlinePlaybackRoute(track: track, url: route.address.url, upgradedToHTTPS: route.address.upgradedToHTTPS,
                                           qmcCipher: route.address.qmcCipher,
                                           sourceID: route.sourceID, sourceName: route.sourceName, sourceFingerprint: route.fingerprint,
                                           defaultRevision: route.defaultRevision)
            }, stage: { [weak self] platform, status, failure in
                guard let self, !Task.isCancelled, self.wantsPlay, self.currentEntry?.id == id,
                      self.musicRecoveryTask != nil else { return }
                self.playbackLog.record(PlaybackLogPlatform(source: platform.rawValue), status: status, failure: failure,
                                        newAttempt: status == .searching || status == .resolving && self.playbackLog.steps.last?.status == .failed)
        })
        musicRecovery?.setDetailedStage { [weak self] sourceID, sourceName, platform, status, failure in
            guard let self, !Task.isCancelled, self.wantsPlay, self.currentEntry?.id == id,
                  self.musicRecoveryTask != nil else { return }
            self.playbackLog.record(PlaybackLogPlatform(source: platform.rawValue), status: status, failure: failure,
                                    newAttempt: status == .searching || status == .resolving && self.playbackLog.steps.last?.status == .failed,
                                    sourceID: sourceID, sourceName: sourceName)
        }
        musicRecovery?.setSourcePlatformsLoader { [weak self] sourceID in
            guard let self else { throw CancellationError() }
            return try await self.sources.supportedPlatforms(for: sourceID)
        }
    }

    // 冻结当前窗口，保留原生下一首对象。移除失败的加载器后才开始搜索，不能误播后继。
    private func rebuildCurrentWindow(resumeAt seconds: Double, refreshingBefore deadline: TimeInterval? = nil) {
        let oldCurrent = audio.currentItem
        if !audio.items().isEmpty {
            recoveryWindow = audio.items().compactMap { item in
                guard item !== oldCurrent, let info = resolved[ObjectIdentifier(item)] else { return nil }
                return (item, info)
            }
        }
        cancelMusicWatchdog()
        cancelBluetoothLyricsTick()
        generation = UUID(); fetch?.cancel(); fetch = nil; itemStatus = nil
        resumeSeekID = UUID()
        audio.pause(); audio.removeAllItems(); resolved.removeAll()
        lastActiveAttempt = nil; pendingSeek = nil; deferredError = nil
        elapsed = seconds; resumePoint = currentEntry.flatMap { seconds > 0 ? ($0.id, seconds, false) : nil }
        nextToLoad = currentEntry?.id; refreshingLinkBefore = deadline
        isActuallyPlaying = false; loading = wantsPlay
        if deadline != nil { fill() }
    }

    private func restoreRecoveryWindow(after item: AVPlayerItem) {
        let retained = recoveryWindow; recoveryWindow = []
        var tail = item
        for (upcoming, info) in retained {
            guard let currentID = resolved[ObjectIdentifier(tail)]?.entryID,
                  nextAutomatic(after: currentID, in: entryIDs) == info.entryID,
                  audio.canInsert(upcoming, after: tail) else { continue }
            resolved[ObjectIdentifier(upcoming)] = info
            audio.insert(upcoming, after: tail); tail = upcoming
            nextToLoad = nextAutomatic(after: info.entryID, in: entryIDs)
        }
    }

    private func recoverOnline(item: AVPlayerItem, resolvedItem info: ResolvedItem, failure: PlaybackLogFailure) -> Bool {
        let active = audio.currentItem.flatMap { resolved[ObjectIdentifier($0)]?.attemptID }
        guard info.onlineMusic, !isRadio, !offlineOnly, wantsPlay, !finished, problem == nil,
              pendingSeek == nil, info.entryID == currentEntry?.id,
              resolved[ObjectIdentifier(item)]?.attemptID == info.attemptID,
              PlaybackItemFailureOwnership.accepts(info.attemptID, current: active, lastActive: lastActiveAttempt),
              let entry = currentEntry else { return false }
        if musicRecoveryTask != nil { return true }
        rememberActualPosition(item: item, entry: info)
        return recoverOnline(entry: entry, failure: failure, platform: info.platform, sourceID: info.sourceID)
    }

    @discardableResult
    private func recoverOnline(entry: QueueEntry, failure: PlaybackLogFailure, platform: PlaybackLogPlatform? = nil,
                               sourceID: UUID? = nil) -> Bool {
        guard autoSwitchSource, entry.id == currentEntry?.id, !isRadio, !offlineOnly, wantsPlay, !finished, problem == nil,
              OnlinePlaybackMatch.eligible(entry.track), pendingSeek == nil,
              audio.currentItem == nil || resolved[ObjectIdentifier(audio.currentItem!)]?.entryID == entry.id else { return false }
        if musicRecoveryTask != nil { return true }
        playbackLog.select(entryID: entry.id, track: entry.track)
        playbackLog.record(platform ?? PlaybackLogPlatform(source: entry.track.source), status: .failed, failure: failure)
        ensureOnlineRecovery(failedPlatform: platform, failedSourceID: sourceID)
        guard let recovery = musicRecovery else { return false }
        recovery.beginFailure()
        guard recovery.remaining > 0 else { return false }
        let trace = AppDiagnostics.shared.newTrace(.recovery)
        AppDiagnostics.shared.record(.player, .recovery, index: index, trace: trace,
                                     platform: platform ?? PlaybackLogPlatform(source: entry.track.source), reason: .playback(failure))
        let point = resumePoint?.entry == entry.id ? (resumePoint?.seconds ?? 0) : 0
        rebuildCurrentWindow(resumeAt: point)
        let token = generation
        musicRecoveryDeadlineTask?.cancel()
        musicRecoveryDeadlineTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(max(0, recovery.remaining) * 1_000_000_000)) }
            catch { return }
            guard let self, !Task.isCancelled, self.generation == token,
                  self.currentEntry?.id == entry.id, self.musicRecovery === recovery, self.wantsPlay else { return }
            if self.musicProgress?.hasConfirmedProgress != true {
                self.stopWithError("自动恢复已达到 90 秒上限，点击播放可重新尝试。", reason: .recoveryTimeout, trace: trace)
            }
        }
        musicRecoveryTask = Task { [weak self] in
            do {
                let route = try await recovery.next()
                try Task.checkCancellation()
                guard let self, self.generation == token, self.currentEntry?.id == entry.id,
                      self.wantsPlay, self.musicRecovery === recovery, self.audio.currentItem == nil else { return }
                self.musicRecoveryTask = nil
                guard self.sources.defaultRevision == recovery.defaultRevision else {
                    self.cancelOnlineRecovery(reset: true)
                    self.pause()
                    return
                }
                guard let route, recovery.remaining > 0 else {
                    self.stopWithError("未能找到可播放的同曲，点击播放可重新尝试。",
                                       reason: recovery.remaining > 0 ? .noMatch : .recoveryTimeout, trace: trace); return
                }
                guard let sourceID = route.sourceID else {
                    self.playbackLog.record(PlaybackLogPlatform(source: route.track.source), status: .failed, failure: .resolve,
                                            sourceID: route.sourceID, sourceName: route.sourceName)
                    self.stopWithError("备用音源缺少脚本身份，请重试。", reason: .noSource, trace: trace)
                    return
                }
                guard let fingerprint = route.sourceFingerprint,
                      self.sources.containsSource(sourceID, fingerprint: fingerprint) else { return }
                let info = ResolvedItem(entryID: entry.id, generation: token, sourceID: sourceID, sourceName: route.sourceName,
                    sourceFingerprint: fingerprint, defaultRevision: route.defaultRevision ?? self.sources.defaultRevision,
                    upgradedToHTTPS: route.upgradedToHTTPS, onlineMusic: true,
                    refreshedLink: true, refreshDeadline: nil, platform: PlaybackLogPlatform(source: route.track.source),
                    trace: trace, alternative: true, startupDeadline: recovery.startupDeadline)
                let item: AVPlayerItem
                do {
                    let address = PlaybackAddress(url: route.url, upgradedToHTTPS: route.upgradedToHTTPS, qmcCipher: route.qmcCipher)
                    item = try self.makePlayerItem(for: address, token: token, attemptID: info.attemptID)
                } catch {
                    self.playbackLog.record(PlaybackLogPlatform(source: route.track.source), status: .failed, failure: .media,
                                            sourceID: route.sourceID, sourceName: route.sourceName)
                    if !self.recoverOnline(entry: entry, failure: .media, platform: PlaybackLogPlatform(source: route.track.source)) {
                        self.stopWithError("系统播放器无法接收备用音频，请重试。", reason: .playerRejected, trace: trace)
                    }
                    return
                }
                guard self.audio.canInsert(item, after: nil) else {
                    self.qmcLoaders.removeValue(forKey: ObjectIdentifier(item))
                    self.playbackLog.record(PlaybackLogPlatform(source: route.track.source), status: .failed, failure: .media,
                                            sourceID: route.sourceID, sourceName: route.sourceName)
                    if !self.recoverOnline(entry: entry, failure: .media, platform: PlaybackLogPlatform(source: route.track.source)) {
                        self.stopWithError("系统播放器无法接收备用音频，请重试。", reason: .playerRejected, trace: trace)
                    }
                    return
                }
                self.resolved[ObjectIdentifier(item)] = info
                AppDiagnostics.shared.record(.player, .resolved, index: self.index, trace: trace, platform: info.platform)
                if point > 0 { self.confirmedMusicPosition = (info.attemptID, entry.id, point) }
                self.nextToLoad = self.nextAutomatic(after: entry.id, in: self.entryIDs)
                self.audio.insert(item, after: nil)
                self.restoreRecoveryWindow(after: item)
                self.startCurrentItem(); self.fill(); self.updateStatus()
            } catch is CancellationError {
                guard let self, !Task.isCancelled, self.generation == token, self.currentEntry?.id == entry.id else { return }
                // 音源运行时主动关闭与用户取消不同；清理等待，不把取消算作平台失败。
                self.musicRecoveryTask = nil
                AppDiagnostics.shared.record(.player, .cancelled, trace: trace)
                if let step = self.playbackLog.steps.last { self.playbackLog.record(step.platform, status: .cancelled) }
                self.pause()
            }
            catch {
                guard let self, !Task.isCancelled, self.generation == token, self.currentEntry?.id == entry.id, self.wantsPlay else { return }
                self.musicRecoveryTask = nil
                self.stopWithError("备用播放恢复失败，请重试。", reason: .classify(error), trace: trace)
            }
        }
        updateStatus()
        return true
    }

    private func cancelMusicWatchdog() {
        musicWatchdog?.cancel(); musicWatchdog = nil; musicProgress = nil
    }

    // periodic time observer 在无进展时可能不再回调，独立任务才能为原生等待兜底。
    private func updateMusicProgress(item: AVPlayerItem?) -> Bool {
        guard wantsPlay, !finished, problem == nil, !isRadio, !offlineOnly,
              let item, let entry = resolved[ObjectIdentifier(item)], entry.onlineMusic,
              entry.entryID == currentEntry?.id else {
            cancelMusicWatchdog(); return false
        }
        let now = ProcessInfo.processInfo.systemUptime
        if musicProgress?.attemptID != entry.attemptID {
            if let deadline = entry.startupDeadline, now >= deadline {
                if recoverOnline(item: item, resolvedItem: entry, failure: .startupTimeout) { return true }
                return stopWithError("备用音频起播超时，点击播放可重试。", expectedAttempt: entry.attemptID, reason: .startupTimeout)
            }
            cancelMusicWatchdog()
            var limits = OnlineMusicPlaybackProgress.Limits()
            if entry.alternative { limits.startup = OnlinePlaybackRecovery.startupLimit; limits.seeking = OnlinePlaybackRecovery.startupLimit }
            musicProgress = OnlineMusicPlaybackProgress(attemptID: entry.attemptID, now: now, position: item.currentTime().seconds, limits: limits)
        }
        let seeking = pendingSeek != nil || resumePoint?.inFlight == true
        if let deadline = entry.startupDeadline, now >= deadline, musicProgress?.hasConfirmedProgress != true {
            if recoverOnline(item: item, resolvedItem: entry, failure: .startupTimeout) { return true }
            return stopWithError("备用音频起播超时，点击播放可重试。", expectedAttempt: entry.attemptID, reason: .startupTimeout)
        }
        let failure = musicProgress?.sample(now: now, position: item.currentTime().seconds, seeking: seeking,
                                            playing: audio.timeControlStatus == .playing)
        if let seconds = musicProgress?.lastProgressPosition {
            confirmedMusicPosition = (entry.attemptID, entry.entryID, seconds)
            resolved[ObjectIdentifier(item)]?.startupDeadline = nil
            resolved[ObjectIdentifier(item)]?.refreshDeadline = nil
            if promotedDefaultAttempt != entry.attemptID,
               entry.generation == generation, audio.currentItem === item, wantsPlay,
                !sources.busy, sources.defaultRevision == entry.defaultRevision,
               let sourceID = entry.sourceID, let fingerprint = entry.sourceFingerprint {
                promotedDefaultAttempt = entry.attemptID
                let saved = sources.promoteDefault(sourceID: sourceID, fingerprint: fingerprint,
                                                   expectedRevision: entry.defaultRevision)
                if saved, musicRecovery?.entryID == entry.entryID {
                    musicRecovery?.acceptDefaultRevision(sources.defaultRevision)
                }
                playbackLog.recordDefaultSave(saved ? .saved : .failed)
            }
            musicRecoveryDeadlineTask?.cancel(); musicRecoveryDeadlineTask = nil
        }
        if let deadline = entry.refreshDeadline, now >= deadline, musicProgress?.hasConfirmedProgress != true {
            if recoverOnline(item: item, resolvedItem: entry, failure: .startupTimeout) { return true }
            return stopWithError("重新取流后未能起播，点击播放可重试。", expectedAttempt: entry.attemptID, reason: .startupTimeout)
        }
        if let deadline = entry.startupDeadline, now >= deadline, musicProgress?.hasConfirmedProgress != true {
            if recoverOnline(item: item, resolvedItem: entry, failure: .startupTimeout) { return true }
            return stopWithError("备用音频起播超时，点击播放可重试。", expectedAttempt: entry.attemptID, reason: .startupTimeout)
        }
        if let failure {
            let message: String
            switch failure {
            case .startup: message = "歌曲起播超时，点击播放可重新解析并重试。"
            case .stalled: message = "歌曲播放长时间没有进展，点击播放可从断点重试。"
            case .seeking: message = "播放位置调整超时，点击播放可从上次有效进度重试。"
            }
            let category: PlaybackLogFailure = failure == .stalled ? .stallTimeout : .startupTimeout
            if failure != .seeking, recoverOnline(item: item, resolvedItem: entry, failure: category) { return true }
            return stopWithError(message, expectedAttempt: entry.attemptID,
                                 reason: failure == .seeking ? .seekTimeout : .playback(category))
        }
        let actual = item.currentTime().seconds
        if let recovery = musicRecovery, recovery.entryID == entry.entryID, actual.isFinite {
            if let previous = recoveryObservation {
                if now - previous.time >= 0.45 {
                    recovery.observe(advancing: !seeking && audio.timeControlStatus == .playing &&
                                     musicProgress?.hasConfirmedProgress == true && actual - previous.position >= 0.1,
                                     platform: MusicPlatform(rawValue: entry.platform.rawValue))
                    recoveryObservation = (now, actual)
                }
            } else { recoveryObservation = (now, actual) }
        }
        if musicWatchdog == nil {
            let attempt = entry.attemptID
            musicWatchdog = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                    guard let self, !Task.isCancelled, self.wantsPlay,
                          self.musicProgress?.attemptID == attempt else { return }
                    self.updateStatus()
                }
            }
        }
        return false
    }

    private func cancelRadioRecovery() {
        radioRetry?.cancel(); radioRetry = nil
        radioWatchdog?.cancel(); radioWatchdog = nil
        if radioRecoveryMessage != nil { radioRecoveryMessage = nil }
    }

    private func handleRadioFailure(_ message: String, reconnect: Bool = true) {
        guard isRadio, wantsPlay, let currentEntry else { return }
        let alternative = skipTarget(radioRecovery.stepDirection)
        guard let action = radioRecovery.next(canStep: alternative != nil, canReconnect: reconnect && radioAutoReconnect) else {
            stopWithError(message); return
        }
        cancelRadioRecovery()
        cancelBluetoothLyricsTick()
        generation = UUID(); fetch?.cancel(); fetch = nil; resolved.removeAll(); qmcLoaders.removeAll(); itemStatus = nil
        nextToLoad = nil; deferredError = nil
        audio.pause(); audio.removeAllItems()
        let delay: UInt64
        switch action {
        case .step:
            delay = 350; radioRecoveryMessage = "此台暂不可用，正在尝试换台…"
        case .reconnect(let attempt, let interval):
            delay = interval; radioRecoveryMessage = "直播连接中断，正在重连（\(attempt)/\(RadioPlaybackRecovery.reconnectLimit)）…"
        }
        let token = generation, id = currentEntry.id
        radioRetry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: delay * 1_000_000) } catch { return }
            guard let self, self.generation == token, self.currentEntry?.id == id, self.wantsPlay else { return }
            switch action {
            case .step(let direction):
                guard let target = self.skipTarget(direction) else { self.stopWithError(message); return }
                self.jump(to: target)
            case .reconnect:
                guard self.radioAutoReconnect else { self.stopWithError(message); return }
                self.loadQueue(self.queue, at: self.index, autoplay: true)
            }
        }
        updateStatus()
    }

    private func updateRadioWatchdog(hasItem: Bool) {
        if wantsPlay, audio.timeControlStatus == .playing { radioRecovery = RadioPlaybackRecovery() }
        guard wantsPlay, hasItem, loading, radioRetry == nil else {
            radioWatchdog?.cancel(); radioWatchdog = nil
            return
        }
        guard radioWatchdog == nil else { return }
        let token = generation
        radioWatchdog = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 25_000_000_000) } catch { return }
            guard let self, self.generation == token, self.wantsPlay, self.audio.timeControlStatus != .playing else { return }
            self.radioWatchdog = nil
            self.handleRadioFailure("电台缓冲超时，请检查网络或换台。")
        }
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

    func updateDownloadedArtworkVersions(_ versions: [String: UUID]) {
        let trackID = current?.id
        let previous = trackID.flatMap { artworkVersions[$0] }
        artworkVersions = versions
        if previous != trackID.flatMap({ versions[$0] }) { updateStatus() }
    }

    func updateLocalArtworkVersions(_ versions: [String: UUID]) {
        let id = current.flatMap { $0.isLocal ? $0.id : nil }
        let previous = id.flatMap { localArtworkVersions[$0] }
        localArtworkVersions = versions
        if previous != id.flatMap({ versions[$0] }) { updateStatus() }
    }

    private func selectNowPlayingArtwork(for entry: QueueEntry?) {
        let eligible = entry.flatMap { entry in
            entry.track.isLocal || MusicPlatform(rawValue: entry.track.source) != nil ? entry : nil
        }
        let previous = artworkState.request
        let revision = eligible.flatMap { $0.track.isLocal ? localArtworkVersions[$0.track.id] : artworkVersions[$0.track.id] }
        let request = artworkState.select(entryID: eligible?.id, revision: revision,
                                          onlineEligible: !offlineOnly && eligible?.track.isLocal == false, wantsPlay: wantsPlay)
        guard artworkState.request != previous else { return }
        artworkTask?.cancel(); artworkTask = nil
        guard let request, let track = eligible?.track else { return }
        let presentation = PlaybackSongPresentation(local: offlineFiles.local, downloads: offlineFiles.downloads)
        // 文件读取和缩略图解码独立于 AVQueuePlayer，不等待封面就能开始播放。
        artworkTask = Task.detached(priority: .utility) { [weak self] in
            let image = await presentation.systemArtwork(for: track, allowsNetwork: request.allowsNetwork)
            guard !Task.isCancelled else { return }
            await self?.installNowPlayingArtwork(image, for: request)
        }
    }

    private func installNowPlayingArtwork(_ image: CGImage?, for request: NowPlayingArtworkState<MPMediaItemArtwork>.Request) {
        syncCurrentIndex()
        guard currentEntry?.id == request.entryID, artworkState.request == request else { return }
        artworkTask = nil
        guard let image else { return }
        let cover = UIImage(cgImage: image)
        let artwork = MPMediaItemArtwork(boundsSize: cover.size) { size in
            // 系统界面可能请求不同尺寸；等比绘制，不拉伸横版或竖版封面。
            guard (1...cover.size.width).contains(size.width), (1...cover.size.height).contains(size.height),
                  size != cover.size else { return cover }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let bounds = CGRect(origin: .zero, size: size)
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in
                cover.draw(in: AVMakeRect(aspectRatio: cover.size, insideRect: bounds))
            }
        }
        artworkState.accept(artwork, for: request)
        updateStatus()
    }

    private func updateStatus() {
        let remote = MPRemoteCommandCenter.shared()
        syncCurrentIndex()
        let item = audio.currentItem.flatMap { resolved[ObjectIdentifier($0)] == nil ? nil : $0 }
        if playbackLog.entryID != currentEntry?.id {
            cancelOnlineRecovery(reset: true)
            playbackLog.select(entryID: currentEntry?.id, track: current)
            if let item, let entry = resolved[ObjectIdentifier(item)] { playbackLog.record(entry.platform, status: .loading) }
        }
        if let item, let entry = resolved[ObjectIdentifier(item)] {
            lastActiveAttempt = entry.attemptID
            syncAudioDetails(item: item, entry: entry)
        } else {
            clearAudioDetailsIfNoCurrentItem()
        }
        effects.setCurrent(item, entryID: item.flatMap { resolved[ObjectIdentifier($0)]?.entryID })
        if let seek = pendingSeek, seek.item != item.map(ObjectIdentifier.init) { pendingSeek = nil }
        let available = item.map { !seekableRanges(for: $0).isEmpty } ?? false
        if canSeek != available { canSeek = available }
        remote.changePlaybackPositionCommand.isEnabled = canSeek
        remote.nextTrackCommand.isEnabled = canGoForward
        remote.previousTrackCommand.isEnabled = canGoBack
        remote.playCommand.isEnabled = current != nil && !wantsPlay; remote.pauseCommand.isEnabled = wantsPlay
        remote.togglePlayPauseCommand.isEnabled = current != nil
        selectNowPlayingArtwork(for: currentEntry)
        guard let track = current else {
            cancelBluetoothLyricsTick()
            duration = 0; isActuallyPlaying = false; MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return
        }
        let actualDuration = item?.duration.seconds ?? 0
        let shownDuration = track.isRadio ? 0 : (actualDuration.isFinite && actualDuration > 0 ? actualDuration : Double(track.seconds))
        if duration != shownDuration { duration = shownDuration }
        if updateMusicProgress(item: item) { return }
        let recentlyAdvanced = musicProgress?.lastProgressTime.map { ProcessInfo.processInfo.systemUptime - $0 < 2 } ?? false
        let needsConfirmation = item.flatMap { resolved[ObjectIdentifier($0)]?.onlineMusic } == true &&
            (musicProgress?.hasConfirmedProgress != true || !recentlyAdvanced)
        let buffering = wantsPlay && (audio.timeControlStatus != .playing || needsConfirmation)
        if loading != buffering { loading = buffering }
        let actuallyPlaying = wantsPlay && problem == nil && item != nil && audio.timeControlStatus == .playing && !needsConfirmation &&
            pendingSeek == nil && resumePoint == nil
        if isActuallyPlaying != actuallyPlaying { isActuallyPlaying = actuallyPlaying }
        if let item, let entry = resolved[ObjectIdentifier(item)], problem == nil, entry.entryID == currentEntry?.id {
            playbackLog.record(entry.platform, status: actuallyPlaying ? .playing : (wantsPlay ? .loading : .paused),
                               sourceID: entry.sourceID, sourceName: entry.sourceName)
        }
        if track.isRadio { updateRadioWatchdog(hasItem: item != nil) }
        let actualTime = item?.currentTime().seconds ?? 0
        if track.isRadio { if elapsed != 0 { elapsed = 0 } }
        else if let point = resumePoint { elapsed = point.seconds }
        else if let seek = pendingSeek { elapsed = seek.seconds }
        else if item != nil, actualTime.isFinite { elapsed = max(0, actualTime) }
        let bluetoothLyric = prepareBluetoothLyrics(track: track, entryID: currentEntry?.id, position: elapsed, playing: actuallyPlaying)
        if track.isRadio, let item, let station = currentRadioStation, let entry = currentEntry,
           audio.timeControlStatus == .playing, resolved[ObjectIdentifier(item)]?.entryID == entry.id,
           recordedRadioEntryID != entry.id {
            recordedRadioEntryID = entry.id
            let updated = RadioRecentHistory.record(station, in: station.isGlobal ? recentGlobalRadio : recentRadio)
            if let data = try? JSONEncoder().encode(updated) {
                UserDefaults.standard.set(data, forKey: station.isGlobal ? "global-radio-recent" : "domestic-radio-recent")
            }
            if station.isGlobal { recentGlobalRadio = updated } else { recentRadio = updated }
            AppDiagnostics.shared.record(.radio, .playing, count: queue.count, index: index,
                                         trace: resolved[ObjectIdentifier(item)]?.trace, platform: .radio)
        }
        if !track.isRadio, let item, audio.timeControlStatus == .playing, pendingSeek == nil, actualTime.isFinite, actualTime > 0,
           item !== recordedItem, let active = resolved[ObjectIdentifier(item)], active.entryID == currentEntry?.id,
           !active.onlineMusic || musicProgress?.hasConfirmedProgress == true {
            recordedItem = item
            AppDiagnostics.shared.record(.player, .playing, count: queue.count, index: index,
                                         trace: active.trace, platform: active.platform)
            listening.recordPlayback(track)
        }
        var info: [String: Any] = [MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyPlaybackRate: audio.rate,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index, MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count]
        if let artwork = artworkState.artwork { info[MPMediaItemPropertyArtwork] = artwork }
        if track.isRadio { info[MPNowPlayingInfoPropertyIsLiveStream] = true }
        else {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
            if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        }
        // 在同一份 nowPlayingInfo 上覆盖歌词字段，保留已缓存封面，避免锁屏与车机封面闪烁。
        if let bluetoothLyric,
           let metadata = BluetoothLyricsFormatter.format(lyric: bluetoothLyric, originalTitle: track.title,
                                                           originalArtist: track.artist, mode: bluetoothLyricsMode) {
            info[MPMediaItemPropertyTitle] = metadata.title
            if let artist = metadata.artist { info[MPMediaItemPropertyArtist] = artist }
            if let album = metadata.album { info[MPMediaItemPropertyAlbumTitle] = album }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        persistQueue()
    }

    /// NowPlayingView 加载或用户手动选择的歌词可实时覆盖播放器的后台时间轴。
    func setBluetoothLyrics(_ lyrics: SongLyrics?, for entryID: UUID) {
        guard let lyrics else { return }
        cancelBluetoothLyricsLoad()
        bluetoothLyricsLoadingEntryID = nil
        bluetoothLyricsEntryID = entryID
        bluetoothLyricsTimeline = BluetoothLyricsTimeline.from(lyrics)
        cancelBluetoothLyricsTick()
        if currentEntry?.id == entryID { updateStatus() }
    }

    /// 重新读取蓝牙歌词配置；设置页切换开关或显示位置后即时生效。
    func applyBluetoothLyricsSettings() {
        cancelBluetoothLyricsTick()
        if !bluetoothLyricsEnabled {
            cancelBluetoothLyricsLoad()
            bluetoothLyricsEntryID = nil
            bluetoothLyricsLoadingEntryID = nil
            bluetoothLyricsTimeline = .empty
        }
        updateStatus()
    }

    private var isBluetoothAudioOutputActive: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { output in
            switch output.portType {
            case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .carAudio: return true
            default: return false
            }
        }
    }

    private func updateBluetoothLyricsRoute() {
        guard bluetoothLyricsEnabled else {
            cancelBluetoothLyricsTick()
            return
        }
        updateStatus()
    }

    private func cancelBluetoothLyricsTick() {
        bluetoothLyricsTickTask?.cancel()
        bluetoothLyricsTickTask = nil
    }

    private func cancelBluetoothLyricsLoad() {
        bluetoothLyricsLoadTask?.cancel()
        bluetoothLyricsLoadTask = nil
    }

    private func ensureBluetoothLyricsLoaded(for track: Track, entryID: UUID) {
        guard bluetoothLyricsEntryID != entryID, bluetoothLyricsLoadingEntryID != entryID else { return }
        cancelBluetoothLyricsLoad()
        bluetoothLyricsLoadingEntryID = entryID
        let presentation = PlaybackSongPresentation(local: offlineFiles.local, downloads: offlineFiles.downloads)
        let offlineOnly = self.offlineOnly
        bluetoothLyricsLoadTask = Task { [weak self] in
            let result = try? await presentation.lyrics(for: track, offlineOnly: offlineOnly, autoMatch: false)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                if self.bluetoothLyricsLoadingEntryID == entryID { self.bluetoothLyricsLoadingEntryID = nil }
                self.bluetoothLyricsLoadTask = nil
                guard self.currentEntry?.id == entryID, self.bluetoothLyricsEnabled else { return }
                if let loaded = result?.lyrics {
                    self.setBluetoothLyrics(loaded, for: entryID)
                } else {
                    // 无时间轴歌词时记住已尝试的条目，避免每次状态刷新都重复发起歌词请求。
                    self.bluetoothLyricsEntryID = entryID
                    self.bluetoothLyricsTimeline = .empty
                    self.cancelBluetoothLyricsTick()
                    self.updateStatus()
                }
            }
        }
    }

    /// 计算本次锁屏/车机元数据应展示的歌词行，并安排下一句的精准推送。
    private func prepareBluetoothLyrics(track: Track, entryID: UUID?, position: Double, playing: Bool) -> String? {
        guard bluetoothLyricsEnabled, !track.isRadio, let entryID else {
            cancelBluetoothLyricsTick()
            return nil
        }
        guard !bluetoothLyricsOnlyWhenConnected || isBluetoothAudioOutputActive else {
            cancelBluetoothLyricsTick()
            return nil
        }
        if bluetoothLyricsEntryID != entryID {
            cancelBluetoothLyricsTick()
            ensureBluetoothLyricsLoaded(for: track, entryID: entryID)
            return nil
        }
        guard playing else {
            cancelBluetoothLyricsTick()
            return nil
        }
        let index = bluetoothLyricsTimeline.activeIndex(at: position)
        if let next = bluetoothLyricsTimeline.nextTransition(after: index) {
            scheduleBluetoothLyricsTick(nextTransition: next, position: position)
        } else {
            cancelBluetoothLyricsTick()
        }
        return bluetoothLyricsTimeline.formattedLine(at: index, includeTranslation: bluetoothLyricsIncludeTranslation)
    }

    private func scheduleBluetoothLyricsTick(nextTransition: Double, position: Double) {
        guard bluetoothLyricsTickTask == nil else { return }
        let target = nextTransition - BluetoothLyricsTimeline.defaultLookahead
        let delay = min(15.0, max(0.18, target - position))
        let token = generation
        bluetoothLyricsTickTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.bluetoothLyricsTickTask = nil
                guard self.generation == token else { return }
                self.updateStatus()
            }
        }
    }

    private func resetAudioDetails() {
        audioDetailsTask?.cancel()
        audioDetailsTask = nil
        audioDetailsInspectedAttempt = nil
        pendingAudioResourceSizes.removeAll()
        audioDetailsTracker.clear()
        if currentAudioDetails != nil { currentAudioDetails = nil }
    }

    private func clearAudioDetailsIfNoCurrentItem() {
        audioDetailsTask?.cancel()
        audioDetailsTask = nil
        audioDetailsInspectedAttempt = nil
        audioDetailsTracker.clear()
        if currentAudioDetails != nil { currentAudioDetails = nil }
    }

    func recordAudioResourceSize(_ sizeBytes: Int64?, for attemptID: UUID) {
        if let sizeBytes, sizeBytes > 0 {
            pendingAudioResourceSizes[attemptID] = sizeBytes
        } else {
            pendingAudioResourceSizes.removeValue(forKey: attemptID)
        }
        if audioDetailsTracker.updateResourceSize(sizeBytes, for: attemptID) {
            currentAudioDetails = audioDetailsTracker.current
        }
    }

    private func syncAudioDetails(item: AVPlayerItem, entry: ResolvedItem) {
        guard !isRadio, let track = queue.first(where: { $0.id == entry.entryID })?.track else {
            clearAudioDetailsIfNoCurrentItem()
            return
        }
        let previousAttempt = audioDetailsInspectedAttempt
        audioDetailsTracker.select(target: entry.attemptID, entryID: entry.entryID, trackID: track.id, attemptID: entry.attemptID)
        if let pendingSize = pendingAudioResourceSizes[entry.attemptID] {
            _ = audioDetailsTracker.updateResourceSize(pendingSize, for: entry.attemptID)
        }
        if previousAttempt != entry.attemptID {
            currentAudioDetails = audioDetailsTracker.current
            if item.status == .readyToPlay {
                inspectAudioDetailsIfNeeded(item: item, entry: entry)
            }
        }
    }

    private func inspectAudioDetailsIfNeeded(item: AVPlayerItem, entry: ResolvedItem) {
        guard !isRadio, audioDetailsInspectedAttempt != entry.attemptID else { return }
        guard let track = queue.first(where: { $0.id == entry.entryID })?.track else { return }
        audioDetailsInspectedAttempt = entry.attemptID
        audioDetailsTracker.select(target: entry.attemptID, entryID: entry.entryID, trackID: track.id, attemptID: entry.attemptID)
        if let pendingSize = pendingAudioResourceSizes[entry.attemptID] {
            _ = audioDetailsTracker.updateResourceSize(pendingSize, for: entry.attemptID)
        }
        audioDetailsTask?.cancel()
        let asset = item.asset
        let attemptID = entry.attemptID
        let accessBitrate = item.accessLog()?.events.last.flatMap { event -> Int? in
            let rate = event.indicatedAverageBitrate > 0 ? event.indicatedAverageBitrate : event.indicatedBitrate
            return rate.isFinite && rate > 0 ? Int(rate.rounded()) : nil
        }
        audioDetailsTask = Task { [weak self] in
            var details = await PlaybackAudioDetailsParser.read(from: asset) ?? AudioStreamDetails()
            if details.bitrate == nil, let accessBitrate { details.bitrate = accessBitrate }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.audioDetailsInspectedAttempt == attemptID else { return }
                if details.hasAnyInfo {
                    _ = self.audioDetailsTracker.updateFormat(details, for: attemptID)
                }
                self.currentAudioDetails = self.audioDetailsTracker.current
            }
        }
    }
}

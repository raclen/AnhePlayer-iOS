import Combine
import Foundation
import Security

protocol NeteaseCredentialStore {
    func load() throws -> NeteaseCredential?
    func save(_ credential: NeteaseCredential) throws
    func remove() throws
}

struct NeteaseKeychain: NeteaseCredentialStore {
    private var record: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "cc.loc.anheplayer.ios.netease",
         kSecAttrAccount as String: "session-v1", kSecAttrSynchronizable as String: false]
    }
    private var failure: PlayerIssue { PlayerIssue("无法访问本机钥匙串，请解锁设备后重试。") }

    func load() throws -> NeteaseCredential? {
        var query = record, result: CFTypeRef?
        query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let raw = String(data: data, encoding: .utf8) else { throw failure }
        return try NeteaseCredential(raw)
    }

    func save(_ credential: NeteaseCredential) throws {
        let data = Data(credential.cookie.utf8)
        var attributes = record
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecSuccess { return }
        guard status == errSecDuplicateItem,
              SecItemUpdate(record as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess else { throw failure }
    }

    func remove() throws {
        let status = SecItemDelete(record as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure }
    }
}

@MainActor
final class NeteaseAccount: ObservableObject {
    @Published private(set) var profile: NeteaseProfile?
    @Published private(set) var hasSavedLogin = false
    @Published private(set) var verifying = false
    @Published private(set) var expired = false
    @Published private(set) var problem: String?
    @Published private(set) var sessionID = UUID()
    @Published private(set) var collections: [NeteaseRecommendationTab: NeteaseRecommendationsAPI.Collection] = [:]
    @Published private(set) var errors: [NeteaseRecommendationTab: String] = [:]
    @Published private(set) var loading: NeteaseRecommendationTab?
    @Published private(set) var myPlaylists: [NeteaseRecommendationsAPI.MyPlaylist] = []
    @Published private(set) var myPlaylistsLoaded = false
    @Published private(set) var myPlaylistsNextOffset: Int?
    @Published private(set) var myPlaylistsLoading = false
    @Published private(set) var myPlaylistsError: String?
    @Published private(set) var myPlaylistsVersion = UUID()
    @Published private(set) var myPlaylist: LoadedMyPlaylist?
    @Published private(set) var myPlaylistLoading = false
    @Published private(set) var myPlaylistError: String?
    struct LoadedMyPlaylist {
        let detail: NeteaseRecommendationsAPI.MyPlaylistDetail
        var tracks: [Track]
        var nextOffset: Int?
    }
    let api: NeteaseRecommendationsAPI
    private let store: NeteaseCredentialStore
    private var credential: NeteaseCredential?
    private var attemptID = UUID()
    private var loadID = UUID()
    private var restored = false
    private var myPlaylistsLoadID = UUID()
    private var myPlaylistLoadID = UUID()

    init(api: NeteaseRecommendationsAPI = .init(), store: NeteaseCredentialStore = NeteaseKeychain()) {
        self.api = api; self.store = store
    }

    func restore(force: Bool = false) async {
        guard force || !restored else { return }
        restored = true
        let attempt = UUID(); attemptID = attempt
        verifying = true; problem = nil
        defer { if attemptID == attempt { verifying = false } }
        do {
            guard let candidate = try store.load() else { hasSavedLogin = false; return }
            hasSavedLogin = true
            let user = try await api.profile(candidate)
            guard !Task.isCancelled, attemptID == attempt else { if attemptID == attempt { restored = false }; return }
            credential = candidate; profile = user; expired = false
            clearSessionResults()
        } catch {
            guard !Task.isCancelled, attemptID == attempt else { if attemptID == attempt { restored = false }; return }
            expired = error is NeteaseAccountError
            if expired { invalidateExpiredSession() }
            problem = Self.message(error, fallback: "无法验证网易云账号，请检查网络后重试。")
        }
    }

    func login(_ candidate: NeteaseCredential, isCurrent: (@MainActor () async -> Bool)? = nil) async throws {
        let attempt = UUID(); attemptID = attempt
        verifying = true
        defer { if attemptID == attempt { verifying = false } }
        let user = try await api.profile(candidate)
        try Task.checkCancellation()
        guard attemptID == attempt else { throw CancellationError() }
        if let isCurrent {
            guard await isCurrent() else { throw CancellationError() }
            try Task.checkCancellation()
            guard attemptID == attempt else { throw CancellationError() }
        }
        // 验证完成、请求仍有效且持久化成功，才替换现有账号及内存推荐。
        try store.save(candidate)
        credential = candidate; profile = user; hasSavedLogin = true; expired = false; restored = true
        problem = nil; collections = [:]; errors = [:]; loading = nil; loadID = UUID(); sessionID = UUID()
        clearMyPlaylists()
    }

    func cancelLogin() { attemptID = UUID(); verifying = false }

    func logout() {
        do { try store.remove() }
        catch { problem = Self.message(error, fallback: "未能移除网易云授权，请重试。"); return }
        attemptID = UUID(); loadID = UUID(); sessionID = UUID()
        credential = nil; profile = nil; hasSavedLogin = false; verifying = false; expired = false
        problem = nil; collections = [:]; errors = [:]; loading = nil; restored = true
        clearMyPlaylists()
    }

    func load(_ tab: NeteaseRecommendationTab, force: Bool = false) async {
        guard !expired, let credential, let profile, force || collections[tab] == nil else { return }
        let id = UUID(), session = sessionID
        loadID = id; loading = tab; errors[tab] = nil
        defer { if loadID == id { loading = nil } }
        do {
            let collection = try await api.collection(tab, credential: credential, profile: profile)
            guard !Task.isCancelled, loadID == id, sessionID == session else { return }
            collections[tab] = collection
        } catch {
            guard !Task.isCancelled, loadID == id, sessionID == session else { return }
            if error is NeteaseAccountError {
                invalidateExpiredSession()
            } else { errors[tab] = Self.message(error, fallback: "推荐加载失败，请检查网络后重试。") }
        }
    }

    // 所有账号歌单操作只接受已验证凭据；不会调用公开歌单导入器或向任意链接发送授权。
    func loadMyPlaylists(force: Bool = false, allRemaining: Bool = false) async {
        guard !expired, let credential, let profile,
              force || !myPlaylistsLoaded || myPlaylistsNextOffset != nil else { return }
        let id = UUID(), session = sessionID
        myPlaylistsLoadID = id; myPlaylistsLoading = true; myPlaylistsError = nil
        if force {
            myPlaylistsVersion = UUID(); myPlaylistLoadID = UUID()
            myPlaylist = nil; myPlaylistError = nil; myPlaylistLoading = false
        }
        defer { if myPlaylistsLoadID == id { myPlaylistsLoading = false } }
        var offset = force || !myPlaylistsLoaded ? 0 : myPlaylistsNextOffset!
        var replace = force || !myPlaylistsLoaded
        do {
            repeat {
                let page = try await api.myPlaylists(credential: credential, profile: profile, offset: offset)
                guard !Task.isCancelled, myPlaylistsLoadID == id, sessionID == session else { return }
                var seen = Set(replace ? [] : myPlaylists.map(\.id))
                let added = page.items.filter { seen.insert($0.id).inserted }
                guard replace || !added.isEmpty || page.nextOffset == nil else {
                    throw PlayerIssue("网易云没有返回新的歌单，已保留当前列表，请重试本页。")
                }
                if replace { myPlaylists = added } else { myPlaylists.append(contentsOf: added) }
                myPlaylistsLoaded = true; myPlaylistsNextOffset = page.nextOffset; replace = false
                guard allRemaining, let next = page.nextOffset else { break }
                offset = next
            } while true
        } catch {
            guard !Task.isCancelled, myPlaylistsLoadID == id, sessionID == session else { return }
            if error is NeteaseAccountError { invalidateExpiredSession() }
            else { myPlaylistsError = Self.message(error, fallback: "我的歌单加载失败，请检查网络后重试。") }
        }
    }

    func loadMyPlaylist(_ playlistID: String, session: UUID, version: UUID, force: Bool = false, allRemaining: Bool = false) async {
        guard !expired, sessionID == session, myPlaylistsVersion == version,
              let credential, profile != nil, myPlaylists.contains(where: { $0.id == playlistID }) else { return }
        if myPlaylist?.detail.id == playlistID, myPlaylist?.nextOffset == nil, !force { return }
        let id = UUID(); myPlaylistLoadID = id; myPlaylistLoading = true; myPlaylistError = nil
        defer { if myPlaylistLoadID == id { myPlaylistLoading = false } }
        func current() -> Bool {
            !Task.isCancelled && myPlaylistLoadID == id && sessionID == session && myPlaylistsVersion == version
        }
        do {
            var loaded: LoadedMyPlaylist
            if !force, let saved = myPlaylist, saved.detail.id == playlistID { loaded = saved }
            else {
                let detail = try await api.myPlaylistDetail(playlistID, credential: credential)
                guard current() else { return }
                loaded = .init(detail: detail, tracks: [], nextOffset: detail.songIDs.isEmpty ? nil : 0)
            }
            repeat {
                guard let offset = loaded.nextOffset else { break }
                let end = min(offset + NeteaseRecommendationsAPI.myPlaylistPageSize, loaded.detail.songIDs.count)
                let songs = try await api.myPlaylistSongs(Array(loaded.detail.songIDs[offset..<end]), credential: credential)
                guard current() else { return }
                var seen = Set(loaded.tracks.map(\.id))
                loaded.tracks.append(contentsOf: songs.filter { seen.insert($0.id).inserted })
                loaded.nextOffset = end < loaded.detail.songIDs.count ? end : nil
                myPlaylist = loaded
            } while allRemaining
            guard current() else { return }
            myPlaylist = loaded
        } catch {
            guard current() else { return }
            if error is NeteaseAccountError { invalidateExpiredSession() }
            else { myPlaylistError = Self.message(error, fallback: "歌单详情加载失败，请检查网络后重试。") }
        }
    }

    func closeMyPlaylist() {
        myPlaylistLoadID = UUID(); myPlaylistLoading = false
        myPlaylist = nil; myPlaylistError = nil
    }

    private func clearMyPlaylists() {
        myPlaylistsLoadID = UUID(); myPlaylistLoadID = UUID(); myPlaylistsVersion = UUID()
        myPlaylists = []; myPlaylistsLoaded = false; myPlaylistsNextOffset = nil
        myPlaylistsLoading = false; myPlaylistsError = nil
        myPlaylist = nil; myPlaylistLoading = false; myPlaylistError = nil
    }

    private func clearSessionResults() {
        sessionID = UUID(); loadID = UUID(); loading = nil; collections = [:]; errors = [:]
        clearMyPlaylists()
    }

    private func invalidateExpiredSession() {
        expired = true; credential = nil; profile = nil
        clearSessionResults()
        problem = NeteaseAccountError.expired.errorDescription
    }

    private static func message(_ error: Error, fallback: String) -> String {
        (error as? PlayerIssue)?.message ?? (error as? NeteaseAccountError)?.errorDescription ?? fallback
    }
}

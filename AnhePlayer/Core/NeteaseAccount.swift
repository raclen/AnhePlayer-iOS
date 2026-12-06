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
    let api: NeteaseRecommendationsAPI
    private let store: NeteaseCredentialStore
    private var credential: NeteaseCredential?
    private var attemptID = UUID()
    private var loadID = UUID()
    private var restored = false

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
            credential = candidate; profile = user; expired = false; sessionID = UUID()
        } catch {
            guard !Task.isCancelled, attemptID == attempt else { if attemptID == attempt { restored = false }; return }
            expired = error is NeteaseAccountError
            problem = Self.message(error, fallback: "无法验证网易云账号，请检查网络后重试。")
        }
    }

    func login(_ candidate: NeteaseCredential) async throws {
        let attempt = UUID(); attemptID = attempt
        verifying = true
        defer { if attemptID == attempt { verifying = false } }
        let user = try await api.profile(candidate)
        try Task.checkCancellation()
        guard attemptID == attempt else { throw CancellationError() }
        // 验证完成、请求仍有效且持久化成功，才替换现有账号及内存推荐。
        try store.save(candidate)
        credential = candidate; profile = user; hasSavedLogin = true; expired = false; restored = true
        problem = nil; collections = [:]; errors = [:]; loading = nil; loadID = UUID(); sessionID = UUID()
    }

    func cancelLogin() { attemptID = UUID(); verifying = false }

    func logout() {
        do { try store.remove() }
        catch { problem = Self.message(error, fallback: "未能移除网易云授权，请重试。"); return }
        attemptID = UUID(); loadID = UUID(); sessionID = UUID()
        credential = nil; profile = nil; hasSavedLogin = false; verifying = false; expired = false
        problem = nil; collections = [:]; errors = [:]; loading = nil; restored = true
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
                expired = true; self.credential = nil; self.profile = nil
                collections = [:]; errors = [:]; problem = NeteaseAccountError.expired.errorDescription
            } else { errors[tab] = Self.message(error, fallback: "推荐加载失败，请检查网络后重试。") }
        }
    }

    private static func message(_ error: Error, fallback: String) -> String {
        (error as? PlayerIssue)?.message ?? (error as? NeteaseAccountError)?.errorDescription ?? fallback
    }
}

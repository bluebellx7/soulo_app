import AuthenticationServices
import CryptoKit
import Foundation
import Security

/// The signed-in market account. Tokens come from the shared Soulo account system
/// (`POST /api/auth/apple`) and are kept in the Keychain, never in UserDefaults.
struct CustomMarketCredentials: Codable, Equatable, Sendable {
    var token: String
    var refreshToken: String
    var expiresAt: Date
    var displayName: String
}

protocol CustomMarketCredentialStore: AnyObject {
    func load() -> CustomMarketCredentials?
    func save(_ credentials: CustomMarketCredentials?)
}

final class KeychainCredentialStore: CustomMarketCredentialStore {
    private let service = "com.dkluge.soulo.custom-market", account = "session"

    func load() -> CustomMarketCredentials? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(CustomMarketCredentials.self, from: data)
    }

    func save(_ credentials: CustomMarketCredentials?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let credentials, let data = try? JSONEncoder().encode(credentials) else { return }
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

final class MemoryCredentialStore: CustomMarketCredentialStore {
    private var credentials: CustomMarketCredentials?
    init(_ credentials: CustomMarketCredentials? = nil) { self.credentials = credentials }
    func load() -> CustomMarketCredentials? { credentials }
    func save(_ credentials: CustomMarketCredentials?) { self.credentials = credentials }
}

struct AppleSignInProof: Equatable, Sendable {
    let identityToken: String
    let rawNonce: String
    let fullName: PersonNameComponents?
}

@MainActor
final class CustomMarketSession: ObservableObject, CustomMarketAuthorizing {
    static let shared = CustomMarketSession(onAccountChanged: {
        CustomMarketSubmissionLinkStore.shared.clearReviewState()
    })

    @Published private(set) var credentials: CustomMarketCredentials?
    private(set) var accountGeneration = UUID()
    var isSignedIn: Bool { credentials != nil }
    var displayName: String { credentials?.displayName ?? "" }

    private let store: any CustomMarketCredentialStore
    private let session: URLSession
    private let baseURL: URL
    private let deviceID: String
    private let onAccountChanged: () -> Void
    private var refreshing: Task<String?, Never>?

    init(store: any CustomMarketCredentialStore = KeychainCredentialStore(), session: URLSession = .shared,
         baseURL: URL = CustomMarketConfiguration.apiBase, defaults: UserDefaults = .standard,
         onAccountChanged: @escaping () -> Void = {}) {
        self.store = store
        self.session = session
        self.baseURL = baseURL
        self.onAccountChanged = onAccountChanged
        // The refresh token is bound to this id on the server, so it must survive relaunches.
        let key = "soulo_custom_market_device_id"
        let id = defaults.string(forKey: key) ?? UUID().uuidString
        defaults.set(id, forKey: key)
        deviceID = id
        credentials = store.load()
    }

    // MARK: Sign in with Apple

    /// A fresh nonce for one sign-in: Apple receives the SHA-256 hex, our server the original.
    func makeNonce() -> (raw: String, hashed: String) {
        let raw = (0..<2).map { _ in UUID().uuidString }.joined()
        return (raw, Self.sha256Hex(raw))
    }

    nonisolated static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func signIn(with proof: AppleSignInProof) async throws {
        struct Reply: Decodable {
            struct User: Decodable { let nickname: String? }
            struct Data: Decodable { let token: String; let refresh_token: String; let expires_in: Double; let user: User? }
            let code: Int
            let data: Data?
        }
        var body: [String: Any] = ["identityToken": proof.identityToken, "nonce": proof.rawNonce]
        if let name = proof.fullName {
            var parts: [String: String] = [:]
            if let given = name.givenName { parts["givenName"] = given }
            if let family = name.familyName { parts["familyName"] = family }
            if !parts.isEmpty { body["fullName"] = parts }
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("auth/apple"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceID, forHTTPHeaderField: "x-dk-device")
        request.setValue("ios", forHTTPHeaderField: "X-Soulo-Client")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) } catch { throw CustomMarketError.offline }
        guard let http = response as? HTTPURLResponse else { throw CustomMarketError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw CustomMarketClient.error(status: http.statusCode, data: data) }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.code == 0, let payload = reply.data else {
            throw CustomMarketError.invalidResponse
        }
        let name = proof.fullName.map { PersonNameComponentsFormatter().string(from: $0) }.flatMap { $0.isEmpty ? nil : $0 }
        replaceAccount(with: CustomMarketCredentials(token: payload.token, refreshToken: payload.refresh_token,
                                       expiresAt: Date().addingTimeInterval(payload.expires_in),
                                       displayName: name ?? payload.user?.nickname ?? ""))
    }

    func signOut() {
        let old = credentials
        replaceAccount(with: nil)
        // Revoke the refresh token on the server; a failure only leaves it to expire.
        guard let old else { return }
        var request = URLRequest(url: baseURL.appendingPathComponent("auth/logout"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(old.token)", forHTTPHeaderField: "Authorization")
        request.setValue(deviceID, forHTTPHeaderField: "x-dk-device")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["refresh_token": old.refreshToken])
        let session = session
        Task.detached { _ = try? await session.data(for: request) }
    }

    // MARK: CustomMarketAuthorizing

    func accessToken() async -> String? {
        guard let credentials else { return nil }
        if credentials.expiresAt.timeIntervalSinceNow > 60 { return credentials.token }
        return await refreshAfterUnauthorized()
    }

    func refreshAfterUnauthorized() async -> String? {
        // Concurrent requests share one refresh so the refresh token is used once.
        if let refreshing { return await refreshing.value }
        guard let current = credentials else { return nil }
        let account = accountGeneration
        let task = Task { [weak self] () -> String? in await self?.refresh(using: current, account: account) }
        refreshing = task
        let token = await task.value
        if account == accountGeneration { refreshing = nil }
        return token
    }

    private func refresh(using current: CustomMarketCredentials, account: UUID) async -> String? {
        struct Reply: Decodable {
            struct Data: Decodable { let token: String; let refresh_token: String?; let expires_in: Double? }
            let data: Data?
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("user/refresh-token"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceID, forHTTPHeaderField: "x-dk-device")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["refresh_token": current.refreshToken])
        do {
            let (data, response) = try await session.data(for: request)
            guard account == accountGeneration, !Task.isCancelled else { return nil }
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let payload = (try? JSONDecoder().decode(Reply.self, from: data))?.data {
                update(CustomMarketCredentials(token: payload.token, refreshToken: payload.refresh_token ?? current.refreshToken,
                                               expiresAt: Date().addingTimeInterval(payload.expires_in ?? 3600), displayName: current.displayName))
                return payload.token
            }
            // A rejected refresh token means the session is over; a network error keeps it for later.
            if let http = response as? HTTPURLResponse, [400, 401, 403].contains(http.statusCode) {
                replaceAccount(with: nil)
            }
        } catch {}
        return nil
    }

    private func replaceAccount(with credentials: CustomMarketCredentials?) {
        accountGeneration = UUID()
        refreshing?.cancel()
        refreshing = nil
        onAccountChanged()
        update(credentials)
    }

    private func update(_ value: CustomMarketCredentials?) {
        credentials = value
        store.save(value)
    }
}

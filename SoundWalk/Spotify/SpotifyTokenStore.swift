import Foundation
import Security

struct SpotifyTokens: Codable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    /// 許可されたスコープ（スペース区切り）。この項目を足す前に保存したトークンでは nil
    var scope: String?

    func grants(_ scope: String) -> Bool {
        self.scope?.split(separator: " ").contains(Substring(scope)) ?? false
    }

    func isExpiring(within margin: TimeInterval = 60) -> Bool {
        expiresAt.timeIntervalSinceNow < margin
    }
}

/// トークンをKeychainに保存する
struct SpotifyTokenStore: Sendable {
    private let service = "SoundWalk.Spotify"
    private let account = "tokens"

    func load() -> SpotifyTokens? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(SpotifyTokens.self, from: data)
    }

    func save(_ tokens: SpotifyTokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        // 画面ロック中（ポケットの中）でもバックグラウンドでリフレッシュできるように
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

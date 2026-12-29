import Foundation
import Security

/// Device-only Keychain secret storage for macOS & iOS (no iCloud sync, never logged or written to JSON).
public enum KeychainStore {
    private static let service = "com.emerald.chat.secrets"

    public static let syncBearerTokenAccount = "cloudflare-sync-bearer-token"
    public static let syncEncryptionPassphraseAccount = "cloudflare-sync-encryption-passphrase"
    public static let mcpGatewayTokenAccount = "mcp-streamable-gateway-token"

    public static func starlingTokenKey(for botID: UUID) -> String {
        "starling-pat-\(botID.uuidString)"
    }

    public static func endpointAPIKeyAccount(for profileID: UUID) -> String {
        "endpoint-api-key-\(profileID.uuidString)"
    }

    public static func gmailCredentialsAccount(for accountID: UUID) -> String {
        "gmail-oauth-\(accountID.uuidString)"
    }

    public static func saveSecret(_ value: String, account: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            deleteSecret(account: account)
            return
        }
        guard let data = trimmed.data(using: .utf8) else { return }

        // Delete existing item first so accessibility attributes stay exact
        deleteSecret(account: account)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Keychain save failed (OSStatus \(status))"]
            )
        }
    }

    public static func readSecret(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let secret = String(data: data, encoding: .utf8),
              !secret.isEmpty else {
            return nil
        }
        return secret
    }

    public static func deleteSecret(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    public static func hasSecret(account: String) -> Bool {
        readSecret(account: account) != nil
    }

    public static func maskedPreview(account: String) -> String? {
        guard let secret = readSecret(account: account) else { return nil }
        let suffix = secret.suffix(4)
        return "••••••••••••\(suffix)"
    }
}

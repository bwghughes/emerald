import Foundation
import CryptoKit

public enum SyncCryptoError: LocalizedError, Sendable {
    case emptyPassphrase
    case invalidUTF8
    case invalidBase64
    case invalidCiphertext
    case decryptionFailed

    public var errorDescription: String? {
        switch self {
        case .emptyPassphrase:
            return "Sync encryption passphrase cannot be empty."
        case .invalidUTF8:
            return "Payload could not be encoded/decoded as UTF-8."
        case .invalidBase64:
            return "Encrypted payload is not valid Base64."
        case .invalidCiphertext:
            return "Encrypted payload format is invalid or corrupted."
        case .decryptionFailed:
            return "Failed to decrypt sync payload. Verify your encryption passphrase matches across devices."
        }
    }
}

/// Cross-platform AES-256-GCM envelope encryption using HKDF-SHA256 key derivation.
/// Uses a fixed domain salt so macOS and iOS derive the exact same 256-bit key from the user's passphrase.
public enum SyncCrypto: Sendable {
    private static let hkdfSalt = Data("emerald.sync.v1.hkdf.salt".utf8)
    private static let hkdfInfo = Data("emerald.sync.v1.aes256gcm.key".utf8)

    public static func deriveKey(passphrase: String) throws -> SymmetricKey {
        guard !passphrase.isEmpty else {
            throw SyncCryptoError.emptyPassphrase
        }
        let ikm = SymmetricKey(data: Data(passphrase.utf8))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: hkdfSalt,
            info: hkdfInfo,
            outputByteCount: 32
        )
    }

    public static func encrypt(_ plaintext: String, passphrase: String) throws -> String {
        let key = try deriveKey(passphrase: passphrase)
        let plaintextData = Data(plaintext.utf8)
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plaintextData, using: key, nonce: nonce)
        guard let combined = sealed.combined else {
            throw SyncCryptoError.invalidCiphertext
        }
        return combined.base64EncodedString()
    }

    public static func decrypt(_ ciphertextBase64: String, passphrase: String) throws -> String {
        let key = try deriveKey(passphrase: passphrase)
        guard let combined = Data(base64Encoded: ciphertextBase64) else {
            throw SyncCryptoError.invalidBase64
        }
        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(combined: combined)
        } catch {
            throw SyncCryptoError.invalidCiphertext
        }
        let opened: Data
        do {
            opened = try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw SyncCryptoError.decryptionFailed
        }
        guard let plaintext = String(data: opened, encoding: .utf8) else {
            throw SyncCryptoError.invalidUTF8
        }
        return plaintext
    }
}

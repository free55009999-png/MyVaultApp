import Foundation
import Security
import CryptoKit
import CommonCrypto

/// Manages the cryptographic hierarchy:
/// - Passcode verifier & Key Encryption Key (PBKDF2-HMAC-SHA256, 200,000 iterations)
/// - Master 256-bit Vault Key (wrapped and stored in iOS Keychain)
/// - Per-file unique 256-bit keys (wrapped by Master Key)
/// - Hybrid Curve25519 asymmetric keypair for write-only Share Extension ingestion
final class VaultKeyManager {
    static let shared = VaultKeyManager()

    private let pbkdf2Iterations: UInt32 = 200_000
    private let saltLength = 32
    private let keyLength = 32

    private enum KeychainAccount: String {
        case passcodeSalt = "vault.passcode.salt"
        case passcodeHash = "vault.passcode.hash"
        case wrappedMasterKeyByPasscode = "vault.master.wrapped.passcode"
        case biometricSessionMasterKey = "vault.master.biometric"
        case wrappedInboxPrivateKey = "vault.inbox.private.wrapped"
        case lockoutState = "vault.auth.lockout"
        case failedAttemptLogs = "vault.auth.failed.logs"
    }

    enum KeyError: LocalizedError {
        case randomGenerationFailed
        case keyDerivationFailed
        case keychainError(OSStatus)
        case vaultNotInitialized
        case invalidPasscode
        case invalidSealedPayload

        var errorDescription: String? {
            switch self {
            case .randomGenerationFailed: return "تعذر توليد مفاتيح عشوائية آمنة"
            case .keyDerivationFailed: return "تعذر اشتقاق مفتاح التشفير"
            case .keychainError(let code): return "خطأ في سلسلة المفاتيح الآمنة (رمز \(code))"
            case .vaultNotInitialized: return "لم يتم إعداد الخزنة بعد"
            case .invalidPasscode: return "كلمة السر غير صحيحة"
            case .invalidSealedPayload: return "بيانات المفتاح المشفرة غير صالحة"
            }
        }
    }

    private init() {}

    // MARK: - Initialization Check

    var isVaultInitialized: Bool {
        (try? readKeychainData(account: .passcodeHash)) != nil &&
        (try? readKeychainData(account: .wrappedMasterKeyByPasscode)) != nil
    }

    // MARK: - First-Time Setup

    /// Creates a brand new Master Key, Curve25519 Inbox keypair, and wraps everything securely with the passcode.
    func initializeVault(passcode: String, enableBiometricFastUnlock: Bool) throws -> SymmetricKey {
        try VaultConfiguration.ensureDirectoriesExist()

        let salt = try randomBytes(count: saltLength)
        let derived = try deriveKey(passcode: passcode, salt: salt, length: 64)
        let verifierHash = Data(derived.prefix(32))
        let wrappingKey = SymmetricKey(data: Data(derived.suffix(32)))

        let masterKey = SymmetricKey(size: .bits256)
        let masterKeyRaw = masterKey.withUnsafeBytes { Data($0) }
        let wrappedMaster = try StreamingVaultCipher.encryptData(masterKeyRaw, using: wrappingKey)

        // Generate Curve25519 keypair for Share Extension (write-only encryption)
        let inboxPrivateKey = Curve25519.KeyAgreement.PrivateKey()
        let wrappedInboxPrivate = try StreamingVaultCipher.encryptData(inboxPrivateKey.rawRepresentation, using: masterKey)

        try saveKeychainData(salt, account: .passcodeSalt)
        try saveKeychainData(verifierHash, account: .passcodeHash)
        try saveKeychainData(wrappedMaster, account: .wrappedMasterKeyByPasscode)
        try saveKeychainData(wrappedInboxPrivate, account: .wrappedInboxPrivateKey)

        if enableBiometricFastUnlock {
            try saveKeychainData(masterKeyRaw, account: .biometricSessionMasterKey, strictDeviceOnly: true)
        } else {
            deleteKeychainData(account: .biometricSessionMasterKey)
        }

        // Publish only the Curve25519 PUBLIC key so Share Extension can encrypt without decryption ability.
        try publishInboxPublicKey(inboxPrivateKey.publicKey.rawRepresentation)

        return masterKey
    }

    // MARK: - Passcode Verification & Unlocking

    func verifyPasscodeOnly(_ passcode: String) -> Bool {
        guard let salt = try? readKeychainData(account: .passcodeSalt),
              let expectedHash = try? readKeychainData(account: .passcodeHash),
              let derived = try? deriveKey(passcode: passcode, salt: salt, length: 64) else {
            return false
        }
        let candidateHash = Data(derived.prefix(32))
        return constantTimeEqual(candidateHash, expectedHash)
    }

    func unlockMasterKey(withPasscode passcode: String) throws -> SymmetricKey {
        guard let salt = try readKeychainData(account: .passcodeSalt),
              let expectedHash = try readKeychainData(account: .passcodeHash),
              let wrappedMaster = try readKeychainData(account: .wrappedMasterKeyByPasscode) else {
            throw KeyError.vaultNotInitialized
        }

        let derived = try deriveKey(passcode: passcode, salt: salt, length: 64)
        let candidateHash = Data(derived.prefix(32))
        guard constantTimeEqual(candidateHash, expectedHash) else {
            throw KeyError.invalidPasscode
        }

        let wrappingKey = SymmetricKey(data: Data(derived.suffix(32)))
        let masterKeyRaw = try StreamingVaultCipher.decryptData(wrappedMaster, using: wrappingKey)
        let masterKey = SymmetricKey(data: masterKeyRaw)

        // Ensure public key exists on disk in case container was recreated
        ensureInboxPublicKeyPublished(masterKey: masterKey)
        return masterKey
    }

    /// Used ONLY when LockMode == .biometricOrPasscode and Face ID / Touch ID succeeded.
    func unlockMasterKeyForBiometricMode() throws -> SymmetricKey {
        guard let raw = try readKeychainData(account: .biometricSessionMasterKey) else {
            throw KeyError.vaultNotInitialized
        }
        let masterKey = SymmetricKey(data: raw)
        ensureInboxPublicKeyPublished(masterKey: masterKey)
        return masterKey
    }

    /// Updates whether biometric-only unlock copy is persisted (deleted immediately when strict 2FA mode is enabled!).
    func syncBiometricKeyStorage(masterKey: SymmetricKey, allowBiometricOnlyUnlock: Bool) throws {
        if allowBiometricOnlyUnlock {
            let raw = masterKey.withUnsafeBytes { Data($0) }
            try saveKeychainData(raw, account: .biometricSessionMasterKey, strictDeviceOnly: true)
        } else {
            deleteKeychainData(account: .biometricSessionMasterKey)
        }
    }

    /// Re-wraps the existing Master Key with a new passcode (no need to re-encrypt media files).
    func changePasscode(currentPasscode: String, newPasscode: String, allowBiometricOnlyUnlock: Bool) throws {
        let masterKey = try unlockMasterKey(withPasscode: currentPasscode)
        let newSalt = try randomBytes(count: saltLength)
        let derived = try deriveKey(passcode: newPasscode, salt: newSalt, length: 64)
        let newHash = Data(derived.prefix(32))
        let newWrappingKey = SymmetricKey(data: Data(derived.suffix(32)))

        let masterRaw = masterKey.withUnsafeBytes { Data($0) }
        let newWrappedMaster = try StreamingVaultCipher.encryptData(masterRaw, using: newWrappingKey)

        try saveKeychainData(newSalt, account: .passcodeSalt)
        try saveKeychainData(newHash, account: .passcodeHash)
        try saveKeychainData(newWrappedMaster, account: .wrappedMasterKeyByPasscode)
        try syncBiometricKeyStorage(masterKey: masterKey, allowBiometricOnlyUnlock: allowBiometricOnlyUnlock)
    }

    // MARK: - Per-File Key Wrapping

    func generateFileKey() -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }

    func wrapFileKey(_ fileKey: SymmetricKey, with masterKey: SymmetricKey) throws -> Data {
        let raw = fileKey.withUnsafeBytes { Data($0) }
        return try StreamingVaultCipher.encryptData(raw, using: masterKey)
    }

    func unwrapFileKey(_ wrapped: Data, with masterKey: SymmetricKey) throws -> SymmetricKey {
        let raw = try StreamingVaultCipher.decryptData(wrapped, using: masterKey)
        return SymmetricKey(data: raw)
    }

    // MARK: - Hybrid Asymmetric Sealing for Share Extension (Curve25519 + HKDF-SHA256 + AES-GCM)

    /// Called inside Share Extension (no access to Master Key or Private Key needed!).
    static func sealFileKeyForInbox(fileKey: SymmetricKey, recipientPublicKeyData: Data) throws -> Data {
        let recipientPublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipientPublicKeyData)
        let ephemeralPrivate = Curve25519.KeyAgreement.PrivateKey()
        let sharedSecret = try ephemeralPrivate.sharedSecretFromKeyAgreement(with: recipientPublicKey)

        let salt = Data("SafeVault.Inbox.v1".utf8)
        let info = ephemeralPrivate.publicKey.rawRepresentation + recipientPublicKey.rawRepresentation
        let wrappingKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: info,
            outputByteCount: 32
        )

        let rawFileKey = fileKey.withUnsafeBytes { Data($0) }
        let sealedKeyData = try StreamingVaultCipher.encryptData(rawFileKey, using: wrappingKey)

        var payload = Data(capacity: 32 + sealedKeyData.count)
        payload.append(ephemeralPrivate.publicKey.rawRepresentation)
        payload.append(sealedKeyData)
        return payload
    }

    /// Called inside main app after authentication to ingest files shared from Photos.
    func unsealInboxFileKey(sealedPayload: Data, masterKey: SymmetricKey) throws -> SymmetricKey {
        guard sealedPayload.count > 32 else {
            throw KeyError.invalidSealedPayload
        }
        guard let wrappedPriv = try readKeychainData(account: .wrappedInboxPrivateKey) else {
            throw KeyError.vaultNotInitialized
        }
        let privateKeyRaw = try StreamingVaultCipher.decryptData(wrappedPriv, using: masterKey)
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKeyRaw)

        let ephemeralPublicData = Data(sealedPayload.prefix(32))
        let encryptedKeyData = Data(sealedPayload.dropFirst(32))

        let ephemeralPublic = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeralPublicData)
        let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: ephemeralPublic)

        let salt = Data("SafeVault.Inbox.v1".utf8)
        let info = ephemeralPublic.rawRepresentation + privateKey.publicKey.rawRepresentation
        let wrappingKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: info,
            outputByteCount: 32
        )

        let rawFileKey = try StreamingVaultCipher.decryptData(encryptedKeyData, using: wrappingKey)
        return SymmetricKey(data: rawFileKey)
    }

    private func publishInboxPublicKey(_ publicKeyData: Data) throws {
        try VaultConfiguration.ensureDirectoriesExist()
        try publicKeyData.write(to: VaultConfiguration.publicKeyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func ensureInboxPublicKeyPublished(masterKey: SymmetricKey) {
        if FileManager.default.fileExists(atPath: VaultConfiguration.publicKeyURL.path) {
            return
        }
        guard let wrappedPriv = try? readKeychainData(account: .wrappedInboxPrivateKey),
              let rawPriv = try? StreamingVaultCipher.decryptData(wrappedPriv, using: masterKey),
              let priv = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawPriv) else {
            return
        }
        try? publishInboxPublicKey(priv.publicKey.rawRepresentation)
    }

    // MARK: - Lockout & Security Audit Persistence in Keychain

    func saveLockoutData(_ data: Data) {
        try? saveKeychainData(data, account: .lockoutState)
    }

    func loadLockoutData() -> Data? {
        try? readKeychainData(account: .lockoutState)
    }

    func saveFailedLogsData(_ data: Data) {
        try? saveKeychainData(data, account: .failedAttemptLogs)
    }

    func loadFailedLogsData() -> Data? {
        try? readKeychainData(account: .failedAttemptLogs)
    }

    // MARK: - Backup Password Key Derivation

    func deriveBackupKey(password: String, salt: Data) throws -> SymmetricKey {
        let raw = try deriveKey(passcode: password, salt: salt, length: 32)
        return SymmetricKey(data: raw)
    }

    func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            throw KeyError.randomGenerationFailed
        }
        return Data(bytes)
    }

    // MARK: - PBKDF2-HMAC-SHA256 & Constant-Time Compare

    private func deriveKey(passcode: String, salt: Data, length: Int) throws -> Data {
        let passwordData = Data(passcode.utf8)
        var derived = [UInt8](repeating: 0, count: length)

        let status: Int32 = passwordData.withUnsafeBytes { passRaw in
            salt.withUnsafeBytes { saltRaw in
                let passPtr = passRaw.bindMemory(to: Int8.self).baseAddress
                let saltPtr = saltRaw.bindMemory(to: UInt8.self).baseAddress
                return CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passPtr,
                    passwordData.count,
                    saltPtr,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    pbkdf2Iterations,
                    &derived,
                    length
                )
            }
        }

        guard status == kCCSuccess else {
            throw KeyError.keyDerivationFailed
        }
        return Data(derived)
    }

    private func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<lhs.count {
            diff |= lhs[lhs.startIndex + i] ^ rhs[rhs.startIndex + i]
        }
        return diff == 0
    }

    // MARK: - Low-Level Keychain Operations

    private func saveKeychainData(_ data: Data, account: KeychainAccount, strictDeviceOnly: Bool = false) throws {
        let accessibility = strictDeviceOnly
            ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: VaultConfiguration.keychainService,
            kSecAttrAccount as String: account.rawValue
        ]

        SecItemDelete(baseQuery as CFDictionary)

        var insertQuery = baseQuery
        insertQuery[kSecValueData as String] = data
        insertQuery[kSecAttrAccessible as String] = accessibility

        let status = SecItemAdd(insertQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeyError.keychainError(status)
        }
    }

    private func readKeychainData(account: KeychainAccount) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: VaultConfiguration.keychainService,
            kSecAttrAccount as String: account.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeyError.keychainError(status)
        }
        return item as? Data
    }

    private func deleteKeychainData(account: KeychainAccount) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: VaultConfiguration.keychainService,
            kSecAttrAccount as String: account.rawValue
        ]
        SecItemDelete(query as CFDictionary)
    }
}

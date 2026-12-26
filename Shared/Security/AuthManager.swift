import Foundation
import LocalAuthentication
import CryptoKit

/// Handles strict Face ID / Touch ID biometric verification (never falling back to the iPhone screen passcode),
/// progressive brute-force lockout persisted in Keychain, and failed attempt auditing.
final class AuthManager {
    static let shared = AuthManager()

    private struct LockoutState: Codable {
        var failedCount: Int = 0
        var lockedUntil: Date?
    }

    enum BiometricType {
        case faceID
        case touchID
        case none

        var arabicName: String {
            switch self {
            case .faceID: return "بصمة الوجه (Face ID)"
            case .touchID: return "بصمة الإصبع (Touch ID)"
            case .none: return "غير متوفرة على هذا الجهاز"
            }
        }

        var systemIcon: String {
            switch self {
            case .faceID: return "faceid"
            case .touchID: return "touchid"
            case .none: return "lock.shield"
            }
        }
    }

    enum AuthError: LocalizedError {
        case lockedOut(remainingSeconds: Int)
        case biometricUnavailable(String)
        case biometricFailed(String)
        case invalidPasscode(remainingAttempts: Int)
        case biometricRequiredFirst

        var errorDescription: String? {
            switch self {
            case .lockedOut(let seconds):
                let mins = seconds / 60
                let secs = seconds % 60
                if mins > 0 {
                    return "تم القفل مؤقتاً للحماية. حاول بعد \(mins) دقيقة و\(secs) ثانية"
                }
                return "تم القفل مؤقتاً للحماية. حاول بعد \(secs) ثانية"
            case .biometricUnavailable(let reason):
                return reason
            case .biometricFailed(let reason):
                return reason
            case .invalidPasscode(let remaining):
                if remaining > 0 {
                    return "كلمة السر غير صحيحة (متبقي \(remaining) محاولات قبل القفل المؤقت)"
                }
                return "كلمة السر غير صحيحة — تم تفعيل القفل المؤقت للحماية"
            case .biometricRequiredFirst:
                return "يجب التحقق من بصمة الوجه أولاً في وضع القفل المزدوج"
            }
        }
    }

    private let maxAttemptsBeforeLockout = 5

    private init() {}

    // MARK: - Biometrics Capability

    var availableBiometricType: BiometricType {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return .none
        }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        default: return .none
        }
    }

    var isBiometricsAvailable: Bool {
        availableBiometricType != .none
    }

    /// Strict biometric authentication using `.deviceOwnerAuthenticationWithBiometrics` ONLY.
    /// Does NOT accept the iOS device screen passcode so nobody with the phone PIN can break in.
    func authenticateBiometrics(reason: String = "التحقق من هويتك لفتح الخزنة السرية") async throws {
        if let remaining = remainingLockoutSeconds() {
            throw AuthError.lockedOut(remainingSeconds: remaining)
        }

        let context = LAContext()
        context.localizedCancelTitle = "إلغاء"
        context.localizedFallbackTitle = "" // Hide system fallback button to prevent device PIN bypass

        var canEvalError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &canEvalError) else {
            let msg = canEvalError?.localizedDescription ?? "بصمة الوجه غير مفعّلة أو غير متاحة حالياً"
            throw AuthError.biometricUnavailable(msg)
        }

        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: reason
            )
            if !success {
                recordFailedAttempt(reason: "فشل التحقق ببصمة الوجه")
                throw AuthError.biometricFailed("لم يتم التعرف على بصمة الوجه")
            }
        } catch let laError as LAError {
            switch laError.code {
            case .userCancel, .appCancel, .systemCancel:
                throw AuthError.biometricFailed("تم إلغاء التحقق ببصمة الوجه")
            case .biometryLockout:
                recordFailedAttempt(reason: "تم إيقاف بصمة الوجه مؤقتاً من النظام")
                throw AuthError.biometricFailed("تم إيقاف بصمة الوجه مؤقتاً بسبب محاولات متعددة")
            default:
                recordFailedAttempt(reason: "فشل التحقق ببصمة الوجه")
                throw AuthError.biometricFailed("فشل التحقق ببصمة الوجه، حاول مرة أخرى")
            }
        } catch {
            recordFailedAttempt(reason: "فشل التحقق ببصمة الوجه")
            throw AuthError.biometricFailed("تعذر التحقق ببصمة الوجه")
        }
    }

    // MARK: - Passcode Verification with Progressive Lockout

    func unlockWithPasscode(_ passcode: String) throws -> SymmetricKey {
        if let remaining = remainingLockoutSeconds() {
            throw AuthError.lockedOut(remainingSeconds: remaining)
        }

        do {
            let masterKey = try VaultKeyManager.shared.unlockMasterKey(withPasscode: passcode)
            resetLockout()
            return masterKey
        } catch VaultKeyManager.KeyError.invalidPasscode {
            let remainingBeforeLock = registerFailedPasscodeAttempt()
            throw AuthError.invalidPasscode(remainingAttempts: remainingBeforeLock)
        }
    }

    // MARK: - Lockout State Helpers

    func remainingLockoutSeconds() -> Int? {
        let state = loadLockoutState()
        guard let until = state.lockedUntil else { return nil }
        let diff = Int(ceil(until.timeIntervalSinceNow))
        return diff > 0 ? diff : nil
    }

    func resetLockout() {
        saveLockoutState(LockoutState(failedCount: 0, lockedUntil: nil))
    }

    private func registerFailedPasscodeAttempt() -> Int {
        var state = loadLockoutState()
        state.failedCount += 1
        recordFailedAttempt(reason: "كلمة سر خاطئة (محاولة رقم \(state.failedCount))")

        if state.failedCount >= maxAttemptsBeforeLockout {
            let overflow = state.failedCount - maxAttemptsBeforeLockout
            let duration: TimeInterval
            switch overflow {
            case 0: duration = 30
            case 1: duration = 120
            case 2: duration = 300
            default: duration = 900
            }
            state.lockedUntil = Date().addingTimeInterval(duration)
            saveLockoutState(state)
            return 0
        } else {
            saveLockoutState(state)
            return max(0, maxAttemptsBeforeLockout - state.failedCount)
        }
    }

    private func loadLockoutState() -> LockoutState {
        guard let data = VaultKeyManager.shared.loadLockoutData(),
              let state = try? JSONDecoder().decode(LockoutState.self, from: data) else {
            return LockoutState()
        }
        return state
    }

    private func saveLockoutState(_ state: LockoutState) {
        if let data = try? JSONEncoder().encode(state) {
            VaultKeyManager.shared.saveLockoutData(data)
        }
    }

    // MARK: - Failed Attempts Audit Log

    func loadFailedAttemptLogs() -> [FailedAttemptLog] {
        guard let data = VaultKeyManager.shared.loadFailedLogsData(),
              let logs = try? JSONDecoder().decode([FailedAttemptLog].self, from: data) else {
            return []
        }
        return logs.sorted { $0.timestamp > $1.timestamp }
    }

    func clearFailedAttemptLogs() {
        if let data = try? JSONEncoder().encode([FailedAttemptLog]()) {
            VaultKeyManager.shared.saveFailedLogsData(data)
        }
    }

    func recordFailedAttempt(reason: String) {
        var logs = loadFailedAttemptLogs()
        logs.insert(FailedAttemptLog(reason: reason), at: 0)
        if logs.count > 30 {
            logs = Array(logs.prefix(30))
        }
        if let data = try? JSONEncoder().encode(logs) {
            VaultKeyManager.shared.saveFailedLogsData(data)
        }
    }
}

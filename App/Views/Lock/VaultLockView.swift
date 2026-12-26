import SwiftUI
import UIKit

/// High-security authentication gateway enforcing Face ID / Touch ID + secret passcode + brute-force lockout.
struct VaultLockView: View {
    @EnvironmentObject private var session: VaultSessionManager

    @State private var enteredPasscode: String = ""
    @State private var biometricVerifiedInSession: Bool = false
    @State private var isAuthenticatingBio: Bool = false
    @State private var errorMessage: String? = nil
    @State private var shakeTrigger: Int = 0
    @State private var lockoutSecondsRemaining: Int = 0

    private let passcodeLength = 6
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var lockMode: LockMode {
        // Fallback safely if biometrics are unavailable on device
        if session.settings.lockMode != .passcodeOnly && !AuthManager.shared.isBiometricsAvailable {
            return .passcodeOnly
        }
        return session.settings.lockMode
    }

    private var needsBiometricFirst: Bool {
        lockMode == .biometricAndPasscode && !biometricVerifiedInSession
    }

    private var isLockedOut: Bool {
        lockoutSecondsRemaining > 0
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.05, green: 0.08, blue: 0.14), Color(red: 0.10, green: 0.15, blue: 0.25)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 20) {
                // Top Bar
                HStack {
                    if !session.settings.openDirectlyToLockScreen {
                        Button {
                            session.cancelLockGateway()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.right")
                                Text("رجوع للمفكرة")
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.white.opacity(0.8))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.white.opacity(0.1)))
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)

                Spacer(minLength: 4)

                // Security Shield Header
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(biometricVerifiedInSession ? Color.green.opacity(0.2) : Color.blue.opacity(0.18))
                            .frame(width: 82, height: 82)
                        Image(systemName: biometricVerifiedInSession ? "checkmark.shield.fill" : AuthManager.shared.availableBiometricType.systemIcon)
                            .font(.system(size: 36, weight: .semibold))
                            .foregroundColor(biometricVerifiedInSession ? .green : Color(red: 0.35, green: 0.74, blue: 1.0))
                    }

                    Text(statusTitle)
                        .font(.title3.weight(.bold))
                        .foregroundColor(.white)

                    Text(statusSubtitle)
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }

                // Lockout Countdown OR Passcode Dots / Biometric Prompt
                if isLockedOut {
                    VStack(spacing: 12) {
                        Image(systemName: "hourglass.circle.fill")
                            .font(.system(size: 44))
                            .foregroundColor(.orange)
                        Text("تم إيقاف المحاولات مؤقتاً للحماية")
                            .font(.headline)
                            .foregroundColor(.white)
                        Text(formatCountdown(lockoutSecondsRemaining))
                            .font(.system(size: 34, weight: .bold, design: .monospaced))
                            .foregroundColor(.orange)
                    }
                    .padding(24)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.08)))
                    .padding(.horizontal, 24)
                } else if needsBiometricFirst {
                    VStack(spacing: 16) {
                        Button {
                            triggerBiometricVerification()
                        } label: {
                            HStack(spacing: 10) {
                                if isAuthenticatingBio {
                                    ProgressView().tint(.white)
                                } else {
                                    Image(systemName: AuthManager.shared.availableBiometricType.systemIcon)
                                        .font(.title2)
                                    Text("التحقق الآن باستخدام \(AuthManager.shared.availableBiometricType.arabicName)")
                                        .font(.headline)
                                }
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color(red: 0.16, green: 0.56, blue: 0.96))
                            )
                        }
                        .disabled(isAuthenticatingBio)
                        .padding(.horizontal, 28)

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                    }
                    .padding(.vertical, 24)
                } else {
                    PasscodeDotsView(
                        enteredCount: enteredPasscode.count,
                        totalCount: passcodeLength,
                        shakeTrigger: shakeTrigger
                    )
                    .padding(.top, 8)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote.weight(.medium))
                            .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    } else {
                        Color.clear.frame(height: 18)
                    }

                    PasscodeKeypadView(
                        isDisabled: isLockedOut,
                        showBiometricButton: lockMode == .biometricOrPasscode && AuthManager.shared.isBiometricsAvailable,
                        biometricIcon: AuthManager.shared.availableBiometricType.systemIcon,
                        onDigit: handleDigit,
                        onDelete: handleDelete,
                        onBiometricTap: triggerBiometricVerification
                    )
                }

                Spacer(minLength: 14)
            }
        }
        .onAppear {
            refreshLockout()
            if !isLockedOut && lockMode != .passcodeOnly {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    triggerBiometricVerification()
                }
            }
        }
        .onReceive(timer) { _ in
            if lockoutSecondsRemaining > 0 {
                refreshLockout()
            }
        }
    }

    private var statusTitle: String {
        switch lockMode {
        case .biometricAndPasscode:
            return biometricVerifiedInSession ? "الخطوة 2: أدخل كلمة السر السرية" : "الخطوة 1: التحقق ببصمة الوجه"
        case .biometricOrPasscode:
            return "فتح الخزنة المحمية"
        case .passcodeOnly:
            return "أدخل كلمة السر السرية"
        }
    }

    private var statusSubtitle: String {
        switch lockMode {
        case .biometricAndPasscode:
            return biometricVerifiedInSession
                ? "تم التحقق من بصمة الوجه بنجاح ✓ أكمل بإدخال كلمة السر"
                : "القفل المزدوج مفعّل — يتطلب بصمة الوجه ثم كلمة السر"
        case .biometricOrPasscode:
            return "استخدم بصمة الوجه أو أدخل كلمة السر المكونة من 6 أرقام"
        case .passcodeOnly:
            return "أدخل كلمة السر المكونة من 6 أرقام لفتح الخزنة"
        }
    }

    private func triggerBiometricVerification() {
        guard !isAuthenticatingBio, !isLockedOut else { return }
        isAuthenticatingBio = true
        errorMessage = nil

        Task {
            do {
                try await AuthManager.shared.authenticateBiometrics()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                if lockMode == .biometricOrPasscode {
                    // Direct unlock in single-factor biometric mode
                    let key = try VaultKeyManager.shared.unlockMasterKeyForBiometricMode()
                    session.unlockWithMasterKey(key)
                } else {
                    // Strict 2FA mode: biometric passed, now require secret passcode
                    withAnimation {
                        biometricVerifiedInSession = true
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
                refreshLockout()
            }
            isAuthenticatingBio = false
        }
    }

    private func handleDigit(_ digit: String) {
        guard !isLockedOut, enteredPasscode.count < passcodeLength else { return }
        errorMessage = nil
        enteredPasscode.append(digit)
        if enteredPasscode.count == passcodeLength {
            verifyPasscode(enteredPasscode)
        }
    }

    private func handleDelete() {
        if !enteredPasscode.isEmpty {
            enteredPasscode.removeLast()
        }
    }

    private func verifyPasscode(_ code: String) {
        if lockMode == .biometricAndPasscode && !biometricVerifiedInSession {
            errorMessage = AuthManager.AuthError.biometricRequiredFirst.localizedDescription
            enteredPasscode = ""
            return
        }

        do {
            let masterKey = try AuthManager.shared.unlockWithPasscode(code)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            session.unlockWithMasterKey(masterKey)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = error.localizedDescription
            withAnimation(.default) { shakeTrigger += 1 }
            refreshLockout()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                enteredPasscode = ""
            }
        }
    }

    private func refreshLockout() {
        lockoutSecondsRemaining = AuthManager.shared.remainingLockoutSeconds() ?? 0
    }

    private func formatCountdown(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%02d:%02d", m, s)
    }
}

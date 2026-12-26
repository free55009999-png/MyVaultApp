import SwiftUI
import UIKit

/// Guided Arabic first-launch setup for passcode, Face ID security mode, and secret entry explanation.
struct OnboardingSetupView: View {
    @EnvironmentObject private var session: VaultSessionManager

    enum Step {
        case createPasscode
        case confirmPasscode
        case securityOptions
    }

    @State private var step: Step = .createPasscode
    @State private var firstPasscode: String = ""
    @State private var confirmPasscode: String = ""
    @State private var selectedLockMode: LockMode = AuthManager.shared.isBiometricsAvailable ? .biometricAndPasscode : .passcodeOnly
    @State private var errorMessage: String? = nil
    @State private var shakeTrigger: Int = 0
    @State private var isCreating: Bool = false

    private let passcodeLength = 6

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.06, green: 0.09, blue: 0.16), Color(red: 0.11, green: 0.16, blue: 0.27)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 22) {
                // Header
                VStack(spacing: 10) {
                    Image(systemName: step == .securityOptions ? "faceid" : "lock.shield.fill")
                        .font(.system(size: 46, weight: .semibold))
                        .foregroundColor(Color(red: 0.32, green: 0.72, blue: 1.0))
                        .padding(.top, 20)

                    Text(headerTitle)
                        .font(.title2.weight(.bold))
                        .foregroundColor(.white)

                    Text(headerSubtitle)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.76))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }

                if step == .createPasscode || step == .confirmPasscode {
                    Spacer(minLength: 8)

                    PasscodeDotsView(
                        enteredCount: step == .createPasscode ? firstPasscode.count : confirmPasscode.count,
                        totalCount: passcodeLength,
                        shakeTrigger: shakeTrigger
                    )

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote.weight(.medium))
                            .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    } else {
                        Text("تشفير AES-256 محلي بالكامل • بدون اتصال بالإنترنت")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.5))
                    }

                    Spacer(minLength: 4)

                    PasscodeKeypadView(
                        isDisabled: false,
                        showBiometricButton: false,
                        biometricIcon: "faceid",
                        onDigit: handleDigit,
                        onDelete: handleDelete,
                        onBiometricTap: {}
                    )

                    if step == .confirmPasscode {
                        Button("تغيير كلمة السر السابقة") {
                            step = .createPasscode
                            firstPasscode = ""
                            confirmPasscode = ""
                            errorMessage = nil
                        }
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.75))
                        .padding(.top, 4)
                    }

                    Spacer(minLength: 16)
                } else {
                    securityOptionsStep
                }
            }
            .padding(.bottom, 12)
        }
    }

    private var headerTitle: String {
        switch step {
        case .createPasscode: return "إعداد كلمة سر الخزنة"
        case .confirmPasscode: return "تأكيد كلمة السر"
        case .securityOptions: return "حماية بصمة الوجه والتمويه"
        }
    }

    private var headerSubtitle: String {
        switch step {
        case .createPasscode:
            return "اختر كلمة سر من 6 أرقام لحماية صورك وفيديوهاتك السرية بتشفير قوي"
        case .confirmPasscode:
            return "أعد إدخال نفس الأرقام الستة للتأكيد"
        case .securityOptions:
            return "اختر مستوى الحماية وتعرّف على طريقة الدخول السرية من داخل «مفكرتي»"
        }
    }

    private var securityOptionsStep: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Lock mode cards
                VStack(alignment: .leading, spacing: 10) {
                    Text("مستوى قفل الخزنة")
                        .font(.headline)
                        .foregroundColor(.white)

                    ForEach(LockMode.allCases) { mode in
                        let disabled = (mode != .passcodeOnly && !AuthManager.shared.isBiometricsAvailable)
                        Button {
                            selectedLockMode = mode
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selectedLockMode == mode ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundColor(selectedLockMode == mode ? Color(red: 0.32, green: 0.72, blue: 1.0) : .white.opacity(0.45))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(mode.arabicTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.white)
                                    Text(mode.shortDescription)
                                        .font(.caption)
                                        .foregroundColor(.white.opacity(0.7))
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer()
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(selectedLockMode == mode ? Color.white.opacity(0.16) : Color.white.opacity(0.07))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .stroke(selectedLockMode == mode ? Color(red: 0.32, green: 0.72, blue: 1.0) : Color.clear, lineWidth: 1.5)
                                    )
                            )
                        }
                        .disabled(disabled)
                        .opacity(disabled ? 0.4 : 1.0)
                    }
                }

                // Secret entry guide card
                VStack(alignment: .leading, spacing: 10) {
                    Label("كيف تفتح الخزنة من واجهة «مفكرتي»؟", systemImage: "eye.slash.fill")
                        .font(.headline)
                        .foregroundColor(Color(red: 0.98, green: 0.80, blue: 0.32))

                    Text("سيظهر التطبيق من الخارج كـ «مفكرتي» لكتابة الملاحظات اليومية العادية. لفتح خزنتك السرية استخدم أياً من الطريقتين:")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.8))

                    HStack(alignment: .top, spacing: 10) {
                        Text("1")
                            .font(.caption.bold())
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.blue.opacity(0.35)))
                            .foregroundColor(.white)
                        Text("اضغط مطوّلاً على عنوان «مفكرتي» في أعلى الشاشة لمدة ثانية واحدة.")
                            .font(.subheadline)
                            .foregroundColor(.white)
                    }

                    HStack(alignment: .top, spacing: 10) {
                        Text("2")
                            .font(.caption.bold())
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.blue.opacity(0.35)))
                            .foregroundColor(.white)
                        Text("أو اكتب كلمة سرك (6 أرقام) داخل خانة البحث في المفكرة.")
                            .font(.subheadline)
                            .foregroundColor(.white)
                    }
                }
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(0.09))
                )

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                }

                Button {
                    finalizeSetup()
                } label: {
                    HStack {
                        if isCreating {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "checkmark.shield.fill")
                            Text("تفعيل الخزنة والبدء")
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
                .disabled(isCreating)
                .padding(.top, 6)
            }
            .padding(.horizontal, 20)
        }
    }

    private func handleDigit(_ digit: String) {
        errorMessage = nil
        if step == .createPasscode {
            guard firstPasscode.count < passcodeLength else { return }
            firstPasscode.append(digit)
            if firstPasscode.count == passcodeLength {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    withAnimation { step = .confirmPasscode }
                }
            }
        } else if step == .confirmPasscode {
            guard confirmPasscode.count < passcodeLength else { return }
            confirmPasscode.append(digit)
            if confirmPasscode.count == passcodeLength {
                if confirmPasscode == firstPasscode {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        withAnimation { step = .securityOptions }
                    }
                } else {
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                    errorMessage = "كلمتا السر غير متطابقتين، حاول مرة أخرى"
                    withAnimation(.default) { shakeTrigger += 1 }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        confirmPasscode = ""
                    }
                }
            }
        }
    }

    private func handleDelete() {
        if step == .createPasscode, !firstPasscode.isEmpty {
            firstPasscode.removeLast()
        } else if step == .confirmPasscode, !confirmPasscode.isEmpty {
            confirmPasscode.removeLast()
        }
    }

    private func finalizeSetup() {
        isCreating = true
        errorMessage = nil

        Task {
            if selectedLockMode != .passcodeOnly && AuthManager.shared.isBiometricsAvailable {
                do {
                    try await AuthManager.shared.authenticateBiometrics(reason: "تفعيل بصمة الوجه لحماية خزنتك السرية")
                } catch {
                    isCreating = false
                    errorMessage = "لم يكتمل التحقق ببصمة الوجه: \(error.localizedDescription)"
                    return
                }
            }

            do {
                try session.completeInitialSetup(passcode: firstPasscode, lockMode: selectedLockMode)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                errorMessage = error.localizedDescription
            }
            isCreating = false
        }
    }
}

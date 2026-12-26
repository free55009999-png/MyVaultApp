import SwiftUI

/// Root router switching seamlessly between Onboarding, Disguise Notes App, Biometric/Passcode Lock, and the Unlocked Vault.
struct RootContainerView: View {
    @EnvironmentObject private var session: VaultSessionManager

    var body: some View {
        ZStack {
            if !session.isInitialized {
                OnboardingSetupView()
                    .transition(.opacity)
            } else if session.isUnlocked {
                VaultMainTabView()
                    .transition(.opacity)
            } else if session.showLockGateway {
                VaultLockView()
                    .transition(.opacity)
            } else {
                DecoyNotesView()
                    .transition(.opacity)
            }

            if session.isPrivacyCurtainVisible {
                PrivacyCurtainView()
                    .transition(.opacity)
                    .zIndex(90)
            }

            if session.isBusy {
                BusyProgressOverlayView(message: session.busyMessage, progress: session.busyProgress)
                    .zIndex(95)
            }

            if let toast = session.toastMessage {
                VStack {
                    ToastBannerView(message: toast, isError: session.toastIsError)
                        .padding(.top, 12)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(100)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: session.isUnlocked)
        .animation(.easeInOut(duration: 0.22), value: session.showLockGateway)
        .animation(.easeInOut(duration: 0.15), value: session.isPrivacyCurtainVisible)
    }
}

import SwiftUI
import UIKit

// MARK: - Privacy Curtain (Displayed instantly in iOS App Switcher)

struct PrivacyCurtainView: View {
    var body: some View {
        ZStack {
            Color(UIColor.systemGroupedBackground)
                .ignoresSafeArea()
            VStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color(red: 0.96, green: 0.76, blue: 0.19).opacity(0.18))
                        .frame(width: 92, height: 92)
                    Image(systemName: "note.text")
                        .font(.system(size: 42, weight: .semibold))
                        .foregroundColor(Color(red: 0.85, green: 0.58, blue: 0.08))
                }
                Text("مفكرتي")
                    .font(.title2.weight(.bold))
                    .foregroundColor(.primary)
            }
        }
    }
}

// MARK: - Toast Notification Banner

struct ToastBannerView: View {
    let message: String
    let isError: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.body.weight(.semibold))
                .foregroundColor(.white)
            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundColor(.white)
                .multilineTextAlignment(.trailing)
                .lineLimit(3)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isError ? Color.red.opacity(0.94) : Color(red: 0.12, green: 0.55, blue: 0.34).opacity(0.95))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        )
        .padding(.horizontal, 20)
    }
}

// MARK: - Busy Progress Overlay

struct BusyProgressOverlayView: View {
    let message: String
    let progress: Double?

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
            VStack(spacing: 16) {
                ProgressView()
                    .scaleEffect(1.25)
                    .tint(.white)
                Text(message)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                if let progress {
                    ProgressView(value: min(max(progress, 0), 1))
                        .tint(Color(red: 0.25, green: 0.68, blue: 1.0))
                        .frame(width: 210)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.white.opacity(0.85))
                }
            }
            .padding(24)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(red: 0.12, green: 0.14, blue: 0.18).opacity(0.96))
            )
            .padding(32)
        }
    }
}

// MARK: - Numeric Passcode Dots & Tactile Keypad (LTR digits for familiar iOS entry)

struct PasscodeDotsView: View {
    let enteredCount: Int
    let totalCount: Int
    let shakeTrigger: Int

    var body: some View {
        HStack(spacing: 16) {
            ForEach(0..<totalCount, id: \.self) { index in
                Circle()
                    .fill(index < enteredCount ? Color.white : Color.clear)
                    .frame(width: 15, height: 15)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.82), lineWidth: 1.8)
                    )
                    .scaleEffect(index < enteredCount ? 1.08 : 1.0)
                    .animation(.spring(response: 0.2, dampingFraction: 0.65), value: enteredCount)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .modifier(ShakeEffect(animatableData: CGFloat(shakeTrigger)))
    }
}

struct PasscodeKeypadView: View {
    let isDisabled: Bool
    let showBiometricButton: Bool
    let biometricIcon: String
    let onDigit: (String) -> Void
    let onDelete: () -> Void
    let onBiometricTap: () -> Void

    private let rows: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"]
    ]

    var body: some View {
        VStack(spacing: 16) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 24) {
                    ForEach(row, id: \.self) { digit in
                        keypadButton(label: digit) {
                            hapticTap()
                            onDigit(digit)
                        }
                    }
                }
            }

            HStack(spacing: 24) {
                if showBiometricButton {
                    Button {
                        hapticTap()
                        onBiometricTap()
                    } label: {
                        Image(systemName: biometricIcon)
                            .font(.system(size: 26, weight: .medium))
                            .foregroundColor(.white)
                            .frame(width: 74, height: 74)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                    .disabled(isDisabled)
                } else {
                    Color.clear.frame(width: 74, height: 74)
                }

                keypadButton(label: "0") {
                    hapticTap()
                    onDigit("0")
                }

                Button {
                    hapticTap()
                    onDelete()
                } label: {
                    Image(systemName: "delete.left.fill")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white.opacity(0.9))
                        .frame(width: 74, height: 74)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .disabled(isDisabled)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .opacity(isDisabled ? 0.45 : 1.0)
    }

    private func keypadButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 30, weight: .regular, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 74, height: 74)
                .background(
                    Circle()
                        .fill(Color.white.opacity(0.14))
                        .overlay(
                            Circle().stroke(Color.white.opacity(0.18), lineWidth: 1)
                        )
                )
        }
        .disabled(isDisabled)
    }

    private func hapticTap() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }
}

struct ShakeEffect: GeometryEffect {
    var amount: CGFloat = 10
    var shakesPerUnit = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(
            CGAffineTransform(translationX: amount * sin(animatableData * .pi * CGFloat(shakesPerUnit)), y: 0)
        )
    }
}

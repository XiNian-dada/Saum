import SaumCore
import Observation
import SwiftUI

/// Architecture: Publishes only the state needed by the full-screen cleaning-mode prompt.
/// Performance: Progress redraws are limited to the deliberate hold gesture and visibility transitions.
/// Troubleshooting: Check overlay visibility, language, and lock level when emergency guidance is absent.
@MainActor
@Observable
final class CleaningModeOverlayState {
    var progress = 0.0
    var isHolding = false
    var isVisible = true
    var lockLevel = CleaningLockLevel.screenAndLocalLock
    var language = AppLanguage.system
}

struct CleaningModeOverlayView: View {
    let state: CleaningModeOverlayState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var secondaryHintColor: Color {
        isHighContrast ? NotchInk.secondary : NotchInk.tertiary
    }

    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(.white.opacity(isHighContrast ? 0.24 : 0.14), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: state.progress)
                        .stroke(NotchInk.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: state.isHolding ? "lock.open.fill" : "sparkles")
                        .font(.title3)
                        .foregroundStyle(NotchInk.primary)
                }
                .frame(width: 44, height: 44)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text("cleaning.unlock_hint"))
                .accessibilityValue("\(Int((state.progress * 100).rounded()))%")
                Text(text("cleaning.title"))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(NotchInk.primary)
                Text(text("cleaning.unlock_hint"))
                    .font(.callout)
                    .foregroundStyle(NotchInk.secondary)
                Text(text("cleaning.emergency_hint"))
                    .font(.subheadline)
                    .foregroundStyle(secondaryHintColor)
                if state.lockLevel == .screenAndLocalLock {
                    Text(text("cleaning.local_detail"))
                        .font(.subheadline)
                        .foregroundStyle(secondaryHintColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: 380)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous)
                    .strokeBorder(
                        Color.white.opacity(isHighContrast ? 0.36 : 0.10),
                        lineWidth: isHighContrast ? 1.1 : 0.75
                    )
            )
            .opacity(state.isVisible ? 1 : 0)
            .animation(SaumMotion.adaptive(SaumMotion.swiftEase, reduceMotion: reduceMotion), value: state.isVisible)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    private func text(_ key: String) -> String { L10n.string(key, language: state.language) }
}

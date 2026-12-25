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

    var body: some View {
        let card = RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous)
        let title = text("cleaning.title")
        let hint = text("cleaning.unlock_hint")
        let emergency = text("cleaning.emergency_hint")
        ZStack {
            // Keep both exit paths available to VoiceOver after the visual prompt fades.
            Color.black
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: [title, hint, emergency].joined(separator: "\n")))
                .accessibilityHidden(state.isVisible)
            VStack(spacing: 16) {
                UnlockPrompt(state: state, title: title, hint: hint)
                Text(emergency)
                    .font(.body.weight(.medium))
                    .foregroundStyle(NotchInk.primary)
                if state.lockLevel == .screenAndLocalLock {
                    Text(text("cleaning.local_detail"))
                        .font(.callout)
                        .foregroundStyle(isHighContrast ? NotchInk.primary : NotchInk.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(24)
            .frame(maxWidth: 420)
            .background(Color(white: 0.05), in: card)
            .overlay {
                card.strokeBorder(Color.white.opacity(isHighContrast ? 0.48 : 0.16), lineWidth: SaumStroke.regular)
            }
            .padding(.horizontal, 16)
            .accessibilityHidden(!state.isVisible)
            .opacity(state.isVisible ? 1 : 0)
            .animation(SaumMotion.adaptive(SaumMotion.swiftEase, reduceMotion: reduceMotion), value: state.isVisible)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    // Keep timer-driven progress observations out of the card and its emergency instructions.
    private struct UnlockPrompt: View {
        let state: CleaningModeOverlayState
        let title: String
        let hint: String
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let progress = state.isHolding ? min(1, max(0, state.progress)) : 0
            let percentage = (progress * 100).rounded(.down) / 100
            let progressText = Text(percentage, format: .percent.precision(.fractionLength(0)))
            let highContrast = contrast == .increased
            let stroke = highContrast ? SaumStroke.ring : SaumStroke.glyph
            VStack(spacing: 8) {
                ZStack {
                    Circle().stroke(Color.white.opacity(highContrast ? 0.44 : 0.36), lineWidth: stroke)
                    if reduceMotion && state.isHolding {
                        progressText
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                    } else {
                        if progress > 0 {
                            Circle()
                                .trim(from: 0, to: progress)
                                .stroke(style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        // A hold can still be cancelled. Only the controller confirms unlock by dismissing the overlay.
                        Image(systemName: "lock.fill")
                            .font(.title3.weight(.medium))
                    }
                }
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
                Text(title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(hint)
                    .font(.body)
                    .foregroundStyle(highContrast ? NotchInk.primary : NotchInk.secondary)
                    .accessibilityLabel(Text(hint))
                    .accessibilityValue(state.isHolding ? progressText : Text(verbatim: ""))
            }
            .foregroundStyle(NotchInk.primary)
        }
    }

    private func text(_ key: String) -> String { L10n.string(key, language: state.language) }
}

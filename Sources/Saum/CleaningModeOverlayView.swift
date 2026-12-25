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
        let card = RoundedRectangle(cornerRadius: SaumRadius.panel, style: .continuous)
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
                Divider()
                VStack(spacing: SaumSpace.sm) {
                    Text(emergency)
                        .font(.body.weight(.medium))
                        .foregroundStyle(NotchInk.primary)
                    if state.lockLevel == .screenAndLocalLock {
                        Text(text("cleaning.local_detail"))
                            .font(.callout)
                            .foregroundStyle(isHighContrast ? NotchInk.primary : NotchInk.secondary)
                    }
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(24)
            .frame(maxWidth: 420)
            .background { ObsidianSurface(shape: card) }
            .padding(.horizontal, 16)
            .accessibilityHidden(!state.isVisible)
            .opacity(state.isVisible ? 1 : 0)
            .animation(SaumMotion.adaptive(SaumMotion.swiftEase, reduceMotion: reduceMotion), value: state.isVisible)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    // Light only the two surfaces over the black shield. Never sample the desktop behind it.
    private struct ObsidianSurface<S: InsettableShape>: View {
        let shape: S
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            if reduceTransparency || contrast == .increased {
                shape.fill(Color(white: 0.065))
                    .overlay {
                        shape.strokeBorder(Color.white.opacity(contrast == .increased ? 0.60 : 0.24), lineWidth: SaumStroke.regular)
                    }
            } else {
                shape.fill(LinearGradient(
                    colors: [.white.opacity(0.12), NotchSurface.cardFill, NotchSurface.wellFill],
                    startPoint: .top, endPoint: .bottom
                ))
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.34), .white.opacity(0.10), .white.opacity(0.16)],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: SaumStroke.regular
                    )
                }
            }
        }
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
            VStack(spacing: 8) {
                ZStack {
                    ObsidianSurface(shape: Circle())
                        .padding(SaumSpace.sm)
                    Circle().strokeBorder(Color.white.opacity(highContrast ? 0.44 : 0.24), lineWidth: SaumStroke.ring)
                    if reduceMotion && state.isHolding {
                        progressText
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                    } else {
                        if progress > 0 {
                            progressRing(progress)
                                .rotationEffect(.degrees(-90))
                        }
                        // A hold can still be cancelled. Only the controller confirms unlock by dismissing the overlay.
                        Image(systemName: "lock.fill")
                            .font(.title2.weight(.medium))
                    }
                }
                .frame(width: 60, height: 60)
                .padding(.bottom, SaumSpace.xs)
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

        @ViewBuilder
        private func progressRing(_ progress: Double) -> some View {
            // Rotate a continuous full turn with the leading cap, including the pixels beyond the trim.
            let tail = contrast == .increased ? Color.white : Color.white.opacity(0.58)
            let light = AngularGradient(
                colors: [.white, tail, .white], center: .center, angle: .degrees(360 * progress)
            )
            if progress == 1 {
                // Close the path at noon without overlapping two round caps.
                Circle().strokeBorder(light, lineWidth: SaumStroke.ring)
            } else {
                Circle()
                    .inset(by: SaumStroke.ring / 2)
                    .trim(from: 0, to: progress)
                    .stroke(light, style: StrokeStyle(lineWidth: SaumStroke.ring, lineCap: .round))
            }
        }
    }

    private func text(_ key: String) -> String { L10n.string(key, language: state.language) }
}

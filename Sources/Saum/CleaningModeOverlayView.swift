import SaumCore
import Observation
import SwiftUI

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

    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 12) {
                ZStack {
                    Circle().stroke(.white.opacity(0.12), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: state.progress)
                        .stroke(.white.opacity(0.65), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: state.isHolding ? "lock.open.fill" : "sparkles")
                        .font(.title3)
                }
                .frame(width: 44, height: 44)
                Text(text("cleaning.title")).font(.headline)
                Text(text("cleaning.unlock_hint")).font(.callout)
                Text(text("cleaning.emergency_hint")).font(.caption)
                if state.lockLevel == .screenAndLocalLock {
                    Text(text("cleaning.local_detail"))
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(.white.opacity(0.5))
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: 380)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous))
            .opacity(state.isVisible ? 1 : 0)
            .animation(.easeOut(duration: reduceMotion ? 0.15 : 0.25), value: state.isVisible)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }

    private func text(_ key: String) -> String { L10n.string(key, language: state.language) }
}

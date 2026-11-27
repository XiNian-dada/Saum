import SwiftUI

/// Semantic motion category for transient Notch Island HUD strips (Focus, Power, Caps Lock).
enum NotchHUDMotionKind: Equatable {
    case focusOn
    case focusOff
    case powerConnected
    case powerDisconnected
    case capsOn
    case capsOff
}

/// Restrained, single-gesture semantic glyph for Focus, Power, and Caps Lock HUD banners.
/// Communicates state physically on appear and immediately settles still (zero repeating timers).
struct NotchHUDGlyph: View {
    let symbolName: String
    let tint: Color
    let kind: NotchHUDMotionKind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    private var isMoon: Bool {
        symbolName.contains("moon")
    }

    var body: some View {
        let active = settled || reduceMotion
        Image(systemName: symbolName)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(tint)
            .rotationEffect(.degrees(kind == .focusOn && isMoon && !active ? -14 : 0))
            .scaleEffect(initialScale(active: active))
            .offset(x: initialOffsetX(active: active), y: initialOffsetY(active: active))
            .opacity(initialOpacity(active: active))
            .frame(width: NotchFocusHUD.iconWidth)
            .onAppear {
                guard !reduceMotion else {
                    settled = true
                    return
                }
                let anim: Animation = switch kind {
                case .focusOn, .powerConnected, .capsOn:
                    .spring(duration: 0.32, bounce: 0.18)
                case .focusOff, .powerDisconnected, .capsOff:
                    .spring(duration: 0.26, bounce: 0.0)
                }
                withAnimation(anim) {
                    settled = true
                }
            }
            .accessibilityHidden(true)
    }

    private func initialScale(active: Bool) -> CGFloat {
        switch kind {
        case .focusOn, .powerConnected:
            return active ? 1.0 : 0.86
        case .capsOn:
            return active ? 1.0 : 0.90
        case .focusOff:
            return active ? 0.96 : 1.04
        case .powerDisconnected:
            return active ? 1.0 : 1.04
        case .capsOff:
            return 1.0
        }
    }

    private func initialOffsetX(active: Bool) -> CGFloat {
        (kind == .powerDisconnected && !active) ? -3.0 : 0
    }

    private func initialOffsetY(active: Bool) -> CGFloat {
        switch kind {
        case .powerConnected, .capsOn:
            return active ? 0 : 3.5
        case .capsOff:
            return active ? 0 : -3.0
        default:
            return 0
        }
    }

    private func initialOpacity(active: Bool) -> Double {
        switch kind {
        case .focusOff:
            return active ? 0.72 : 0.96
        default:
            return active ? 1.0 : 0.45
        }
    }
}

/// Restrained single-shot damped bell tilt for schedule reminders and newly arriving notifications.
struct NotchBellGlyph: View {
    let symbolName: String
    let color: Color
    let triggerID: String
    let shouldSwing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var swingCount: CGFloat = 0

    var body: some View {
        Image(systemName: symbolName)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .modifier(BellSwingEffect(count: reduceMotion ? 0 : swingCount))
            .onAppear {
                triggerSwing()
            }
            .onChange(of: triggerID) { _, _ in
                triggerSwing()
            }
    }

    private func triggerSwing() {
        guard shouldSwing && !reduceMotion else { return }
        withAnimation(.easeOut(duration: 0.42)) {
            swingCount += 1
        }
    }
}

private struct BellSwingEffect: ViewModifier, Animatable {
    var count: CGFloat
    nonisolated var animatableData: CGFloat {
        get { count }
        set { count = newValue }
    }

    func body(content: Content) -> some View {
        let phase = count - floor(count)
        let decay = 1.0 - phase
        let angle = sin(phase * .pi * 3.0) * decay * 11.0
        return content.rotationEffect(.degrees(angle), anchor: .top)
    }
}

/// Vertical calendar color bar that unfurls downward from the notch on appear.
struct NotchScheduleAccentBar: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unfurled = false

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(color)
            .frame(width: 3, height: 28)
            .scaleEffect(y: (unfurled || reduceMotion) ? 1.0 : 0.35, anchor: .top)
            .onAppear {
                guard !reduceMotion else {
                    unfurled = true
                    return
                }
                withAnimation(.spring(duration: 0.30, bounce: 0.10)) {
                    unfurled = true
                }
            }
    }
}

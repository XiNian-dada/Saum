import SwiftUI

struct PopoverSearchField: View {
    @Binding var text: String
    let placeholder: String
    let clearLabel: String
    var focused: FocusState<Bool>.Binding

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = colorScheme == .dark
        let highContrast = contrast == .increased
        let solid = reduceTransparency || highContrast
        let hasFocus = focused.wrappedValue
        let secondary = highContrast ? Color.primary : Color.primary.opacity(dark ? 0.80 : 0.76)
        let prompt = highContrast ? Color.primary : Color.primary.opacity(dark ? 0.74 : 0.72)
        let fillOpacity = solid ? 1.0 : (dark ? 0.54 : 0.82)
        let outline = Color.primary.opacity(highContrast ? 0.70 : (dark ? 0.24 : 0.20))
        let focusRing = SaumPalette.keyboardFocus
        let idleWidth = highContrast ? SaumStroke.increased : SaumStroke.hairline
        let ringWidth = hasFocus ? (highContrast ? 3 : SaumStroke.focus) : idleWidth

        HStack(spacing: SaumSpace.md) {
            Image(systemName: "magnifyingglass")
                .font(.body)
                .foregroundStyle(secondary)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text, prompt: Text(placeholder).foregroundColor(prompt))
                .focused(focused)
                .focusEffectDisabled()
                .textFieldStyle(.plain)
                .font(.body)
                .accessibilityLabel(placeholder)
            if !text.isEmpty {
                Button {
                    text = ""
                    focused.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(secondary)
                        .frame(width: 26, height: 26)
                        .background(HoverHighlightBackdrop(isCapsule: true, hoverAlpha: highContrast ? 0.18 : 0.09))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .insetCapsuleFocus()
                .help(clearLabel)
                .accessibilityLabel(clearLabel)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .frame(minHeight: 26)
        .animation(reduceMotion ? nil : SaumMotion.quickFade, value: text.isEmpty)
        .padding(.leading, 12)
        .padding(.trailing, text.isEmpty ? 12 : SaumSpace.xs)
        .padding(.vertical, SaumSpace.xs)
        .background {
            Capsule()
                .fill(Color(nsColor: .textBackgroundColor).opacity(fillOpacity))
                .onTapGesture { focused.wrappedValue = true }
        }
        .overlay {
            ZStack {
                if hasFocus && !solid {
                    Capsule().strokeBorder(focusRing.opacity(dark ? 0.20 : 0.12), lineWidth: 4)
                }
                Capsule().strokeBorder(hasFocus ? focusRing : outline, lineWidth: ringWidth)
            }
            .animation(reduceMotion ? nil : SaumMotion.quickFade, value: hasFocus)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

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
        let highContrast = contrast == .increased
        let hasFocus = focused.wrappedValue
        let secondary = highContrast ? Color.primary : Color.primary.opacity(0.8)
        let fillOpacity = reduceTransparency || highContrast ? 1.0 : (colorScheme == .dark ? 0.35 : 0.72)
        let outline = Color.primary.opacity(highContrast ? 0.70 : (colorScheme == .dark ? 0.22 : 0.18))
        let focusRing = Color(nsColor: .keyboardFocusIndicatorColor.withAlphaComponent(1))
        let ringWidth: CGFloat = hasFocus ? (highContrast ? 3 : SaumStroke.ring) : SaumStroke.regular

        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.body)
                .foregroundStyle(secondary)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text, prompt: Text(placeholder).foregroundColor(secondary))
                .focused(focused)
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
                        .frame(width: 24, height: 24)
                        .background(HoverHighlightBackdrop(isCapsule: true, hoverAlpha: highContrast ? 0.18 : 0.09))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(clearLabel)
                .accessibilityLabel(clearLabel)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .frame(minHeight: 24)
        .animation(reduceMotion ? nil : SaumMotion.quickFade, value: text.isEmpty)
        .padding(.leading, 12)
        .padding(.trailing, text.isEmpty ? 12 : 5)
        .padding(.vertical, 5)
        .background {
            Capsule()
                .fill(Color(nsColor: .textBackgroundColor).opacity(fillOpacity))
                .onTapGesture { focused.wrappedValue = true }
        }
        .overlay {
            Capsule()
                .strokeBorder(hasFocus ? focusRing : outline, lineWidth: ringWidth)
                .allowsHitTesting(false)
        }
    }
}

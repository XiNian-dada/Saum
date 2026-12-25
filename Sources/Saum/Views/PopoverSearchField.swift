import SwiftUI

struct PopoverSearchField: View {
    @Binding var text: String
    let placeholder: String
    let clearLabel: String
    var focused: FocusState<Bool>.Binding

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.body)
                .foregroundStyle(Color.readableSecondary)
            TextField(placeholder, text: $text)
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
                        .foregroundStyle(Color.readableSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(clearLabel)
                .accessibilityLabel(clearLabel)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .frame(minHeight: 24)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: text.isEmpty)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.35 : 0.72))
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    focused.wrappedValue ? Color(nsColor: .keyboardFocusIndicatorColor) : Color.primary.opacity(contrast == .increased ? 0.45 : (colorScheme == .dark ? 0.14 : 0.11)),
                    lineWidth: focused.wrappedValue ? 2.5 : 0.7
                )
                .allowsHitTesting(false)
        )
    }
}

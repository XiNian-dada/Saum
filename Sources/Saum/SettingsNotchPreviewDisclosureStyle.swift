import SwiftUI

struct SettingsNotchPreviewDisclosureStyle: DisclosureGroupStyle {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    configuration.label
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(configuration.isExpanded ? .degrees(90) : .zero)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(state.t(configuration.isExpanded ? "common.expanded" : "common.collapsed"))

            VStack(alignment: .leading, spacing: 6) {
                configuration.content
            }
            .padding(.top, 4)
            .padding(.bottom, 6)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(SettingsNotchPreviewReveal(progress: configuration.isExpanded ? 1 : 0))
            .disabled(!configuration.isExpanded)
            .allowsHitTesting(configuration.isExpanded)
            .accessibilityHidden(!configuration.isExpanded)
        }
        .animation(reduceMotion ? nil : SaumMotion.disclosure, value: configuration.isExpanded)
    }
}

private struct SettingsNotchPreviewReveal: ViewModifier, Animatable {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        SettingsNotchPreviewRevealLayout(progress: min(max(progress, 0), 1)) {
            // Keep the same content through a reversal and release it at rest.
            if progress > 0 {
                content.transition(.identity)
            }
        }
        .clipped()
    }
}

private struct SettingsNotchPreviewRevealLayout: Layout {
    var progress: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? size.width, height: size.height * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}

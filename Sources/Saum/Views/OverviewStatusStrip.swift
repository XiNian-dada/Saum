import SwiftUI
import SaumCore

/// Quiet one-line status conclusion shown above the metric cards when no anomaly is active.
/// Reuses existing audit timestamps and `lastUpdated` with zero extra sampling or permissions.
struct OverviewStatusStrip: View {
    let state: AppState
    let hasInitialAudit: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var borderOpacity: Double {
        if contrast == .increased { return 0.22 }
        return scheme == .dark ? 0.08 : 0.055
    }

    private var fillOpacity: Double {
        scheme == .dark ? 0.045 : 0.03
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
        HStack(spacing: SaumSpace.md) {
            if hasInitialAudit {
                Image(systemName: "checkmark.circle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(OverviewGlyphInk(tint: SaumPalette.normal))
                    .accessibilityHidden(true)
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityHidden(true)
            }

            Text(state.t(hasInitialAudit ? "overview.status.calm" : "overview.status.checking"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, SaumSpace.md + SaumSpace.xs)
        .padding(.vertical, SaumSpace.sm)
        .background(shape.fill(Color.primary.opacity(fillOpacity)))
        .overlay(shape.strokeBorder(Color.primary.opacity(borderOpacity), lineWidth: SaumStroke.hairline))
        .accessibilityElement(children: .combine)
    }
}

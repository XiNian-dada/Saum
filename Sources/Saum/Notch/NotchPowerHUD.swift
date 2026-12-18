import SwiftUI
import SaumCore

struct NotchPowerHUD: View {
    let hud: NotchFocusHUD
    let layout: NotchPowerLayout
    let language: AppLanguage

    var body: some View {
        Group {
            if layout.cutoutHeight == 0 {
                HStack(spacing: 10) {
                    source.frame(width: 36)
                    title.frame(maxWidth: .infinity)
                    level
                }
                .padding(.horizontal, 6)
                .frame(height: layout.height)
            } else {
                notchedContent
            }
        }
        .frame(width: layout.bodyWidth, height: layout.height, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(hud.title) \(hud.subtitle)"))
    }

    private var notchedContent: some View {
        let cutoutWidth = layout.bodyWidth - 2 * layout.wing
        let wingWidth = max(54, layout.wing)
        let compactHeight = layout.cutoutHeight + 28
        // Keep both rows at fixed anchors. A departing row must clear the title
        // before it moves up, even if available menu bar space reverses mid-flight.
        return ZStack(alignment: .top) {
            HStack(spacing: cutoutWidth) {
                source.frame(width: wingWidth)
                level.frame(width: wingWidth)
            }
            .frame(height: layout.cutoutHeight)
            .visualEffect { content, proxy in
                let width = proxy.bounds(of: .named("notch.surface"))?.width ?? layout.width
                let available = layout.wing + (width - layout.width) / 2
                return content.opacity(min(1, max(0, (available - 40) / 14)))
            }
            HStack(spacing: 10) {
                source
                level
            }
            .frame(height: 22)
            .padding(.top, layout.cutoutHeight)
            .visualEffect { content, proxy in
                let height = proxy.bounds(of: .named("notch.surface"))?.height ?? layout.height
                return content.opacity(min(1, max(0, (height - compactHeight - 16) / 6)))
            }
            title
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
                .frame(height: 28)
                .visualEffect { content, proxy in
                    let height = proxy.bounds(of: .named("notch.surface"))?.height ?? layout.height
                    return content
                        .offset(y: max(layout.cutoutHeight, height - 28))
                        .opacity(min(1, max(0, (height - compactHeight + 14) / 14)))
                }
        }
    }

    private var source: some View {
        Image(systemName: hud.symbolName)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(hud.tint)
            .frame(width: 26, height: 20)
            .transaction { $0.animation = nil }
            .contentTransition(.identity)
    }

    private var title: some View {
        Text(verbatim: hud.title)
            .font(NotchType.calloutTitle(for: language))
            .foregroundStyle(NotchInk.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .transaction { $0.animation = nil }
            .contentTransition(.identity)
    }

    private var level: some View {
        Text(verbatim: hud.subtitle)
            .font(NotchType.callout.weight(.medium).monospacedDigit())
            .foregroundStyle(NotchInk.secondary)
            .lineLimit(1)
            .fixedSize()
            .frame(width: 36)
            .transaction { $0.animation = nil }
            .contentTransition(.identity)
    }
}

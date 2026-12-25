import SwiftUI
import SaumCore

struct NotchDownloadCardView: View {
    let item: DownloadProgressItem
    let activeItems: [DownloadProgressItem]
    let allowsFileAccess: Bool
    let reduceMotion: Bool
    let language: AppLanguage
    let earRadius: CGFloat
    let notchHeight: CGFloat
    let onReveal: () -> Void
    let onOpenFolder: () -> Void
    let onSelect: (DownloadProgressItem) -> Void
    let fileURL: () -> URL?
    let onInteractionChanged: (Bool) -> Void
    let onCollapse: () -> Void

    var body: some View {
        VStack(spacing: isCompleted ? 0 : 12) {
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    ZStack {
                        Image(systemName: isCompleted ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                            .id(isCompleted)
                            .foregroundStyle(isCompleted ? SaumPalette.normal : NotchInk.primary)
                            .font(NotchType.iconHero)
                            .transition(.opacity)
                    }
                    .frame(width: 30, height: 30)
                    .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: isCompleted)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.displayName)
                            .font(NotchType.headline(for: language))
                            .foregroundStyle(NotchInk.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(item.displayName)
                        Text(status)
                            .font(NotchType.calloutMedium)
                            .monospacedDigit()
                            .foregroundStyle(isCompleted ? SaumPalette.normal : NotchInk.secondary)
                            .lineLimit(1)
                            .contentTransition(.identity)
                            .animation(nil, value: status)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .overlay {
                    if isCompleted, allowsFileAccess, !item.isPreview {
                        NotchDownloadFileDragSource(fileURL: fileURL, onReveal: onReveal, onInteractionChanged: onInteractionChanged)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(item.displayName)
                            .accessibilityHint(L10n.string("notch.download.drag_hint", language: language))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { onReveal() }
                    }
                }
                .help(isCompleted && allowsFileAccess && !item.isPreview ? L10n.string("notch.download.drag_hint", language: language) : item.displayName)
                if otherCount > 0 {
                    NotchDownloadPicker(items: activeItems, displayed: item, otherCount: otherCount,
                        accessibilityTitle: L10n.string("notch.download.choose_active", language: language),
                        onSelect: onSelect, onInteractionChanged: onInteractionChanged)
                        .frame(width: 30, height: 30)
                        .notchInsetFocus(in: Circle())
                }
                Button(action: onOpenFolder) {
                    Image(systemName: "magnifyingglass")
                        .font(NotchType.iconRegular)
                        .foregroundStyle(NotchInk.secondary)
                        .frame(width: 26, height: 26)
                        .notchControlChrome(in: Circle())
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(NotchTactileButtonStyle())
                .notchInsetFocus(in: Circle())
                .opacity(allowsFileAccess && !item.isPreview ? 1 : 0.5)
                .disabled(!allowsFileAccess || item.isPreview)
                .accessibilityLabel(L10n.string("notch.download.open_folder", language: language))
                .help(L10n.string("notch.download.open_folder", language: language))
            }
            progressBar
            if !isCompleted {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.formattedSizeSummary)
                    Spacer()
                    Text(item.formattedSpeed ?? "")
                        .foregroundStyle(NotchInk.secondary)
                }
                .font(NotchType.caption.monospacedDigit())
                .lineLimit(1)
                .foregroundStyle(NotchInk.tertiary)
                .transition(.identity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, earRadius + 16)
        .padding(.top, notchHeight + 14)
        .padding(.bottom, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : SaumMotion.Notch.content, value: isCompleted)
        .contentShape(Rectangle())
        .visualEffect { content, proxy in
            let bounds = proxy.bounds(of: .named("notch.surface")) ?? CGRect(origin: .zero, size: proxy.size)
            let inset = max(0, (proxy.size.width - bounds.width) / 2)
            let room = bounds.height - notchHeight - 42
            let opacity = min(max(0, 1 - inset / 36), max(0, min(1, room / 16)))
            return content.opacity(reduceMotion ? 1 : opacity)
        }
    }

    // Keep the bar in place while the enclosing island shortens. Independent animations let
    // the same fill reach the right edge before it fades, even for an unknown total size.
    private var progressBar: some View {
        let fraction = isCompleted ? 1 : item.fraction
        let fade = SaumMotion.quickFade.delay(isCompleted && !reduceMotion ? 0.12 : 0)
        // Unknown size stays a quiet, unfilled track. Keep one canvas through completion.
        return SaumSeamBar(
            progress: CGFloat(fraction ?? 0),
            barHeight: 3,
            trackOpacity: fraction == nil ? SaumSeam.engagedTrackOpacity : SaumSeam.trackOpacity,
            leadingColor: NotchInk.secondary,
            trailingColor: NotchInk.primary
        )
        .frame(height: 3)
        .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: fraction)
        .opacity(isCompleted ? 0 : 1)
        .animation(reduceMotion ? nil : fade, value: isCompleted)
        .frame(height: isCompleted ? 0 : 3)
        .accessibilityHidden(true)
    }

    private var isCompleted: Bool { item.phase == .completed }

    private var otherCount: Int {
        activeItems.filter { $0.id != item.id || $0.startedAt != item.startedAt }.count
    }

    private var status: String {
        if item.phase == .completed {
            return L10n.string(item.isPreview || !allowsFileAccess ? "notch.download.preview_complete" : "notch.download.complete", language: language)
        }
        if let percent = item.percentInt {
            return String(format: L10n.string("notch.download.percent_fmt", language: language), percent)
        }
        return L10n.string("notch.download.downloading", language: language)
    }
}

struct NotchDownloadWingView: View {
    let item: DownloadProgressItem
    let showsValue: Bool
    let language: AppLanguage
    let onOpen: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var wingFocused: Bool

    private var activeRate: Double? {
        guard item.phase == .downloading, let rate = item.bytesPerSecond,
              rate > 0, rate < Double(Int64.max) else { return nil }
        return rate
    }

    private var compactValue: String {
        if let percent = item.percentInt { return "\(percent)%" }
        guard var rate = activeRate else { return item.formattedSizeSummary }
        // Match the decimal units of the full .file speed in the tooltip and VoiceOver.
        let units = ["B", "K", "M", "G", "T", "P", "E"]
        var index = 0
        while rate.rounded() >= 1_000 && index < units.count - 1 {
            rate /= 1_000
            index += 1
        }
        return "\(Int(rate.rounded()))\(units[index])"
    }

    var body: some View {
        Button(action: onOpen) {
            if showsValue {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: compactValue)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                    Image(systemName: "arrow.down")
                }
                .font(NotchType.micro)
                .contentShape(Rectangle())
            } else {
                ZStack {
                    Circle().stroke(NotchInk.quaternary, lineWidth: SaumStroke.glyph)
                    if item.fraction == 1 {
                        Circle().stroke(NotchInk.primary, lineWidth: SaumStroke.glyph)
                    } else if let fraction = item.fraction, fraction > 0 {
                        Circle().trim(from: 0, to: fraction)
                            .stroke(
                                AngularGradient(colors: [NotchInk.secondary, .white], center: .center, startAngle: .degrees(0), endAngle: .degrees(360 * fraction)),
                                style: StrokeStyle(lineWidth: SaumStroke.glyph, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                    } else if item.fraction == nil, item.phase == .downloading {
                        if !reduceMotion, activeRate != nil {
                            NotchDownloadOrbit()
                                .transition(.identity)
                        } else {
                            Circle().trim(from: 0, to: 0.55)
                                .stroke(NotchInk.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .transition(.identity)
                        }
                    }
                    Image(systemName: "arrow.down.to.line").font(NotchType.micro)
                        .frame(width: 18, height: 18)
                }
                .frame(width: 18, height: 18)
                .contentShape(Circle())
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused($wingFocused)
        // An outline here would overpaint the 18 pt progress arc and imply completion.
        .background {
            if wingFocused {
                RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous)
                    .fill(Color.white.opacity(0.24))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .help(item.wingHelpText(language: language))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: item.displayName))
        .accessibilityValue(Text(verbatim: item.wingAccessibilityValue(language: language)))
        .accessibilityHint(Text(verbatim: L10n.string("notch.download.wing_hint", language: language)))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
    }
}

// Removing this view also removes the repeating animation and its state on a stall.
private struct NotchDownloadOrbit: View {
    @State private var orbiting = false

    var body: some View {
        Circle().trim(from: 0, to: 0.38)
            .stroke(NotchInk.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .rotationEffect(.degrees(orbiting ? 270 : -90))
            .onAppear {
                withAnimation(SaumMotion.Notch.pendingOrbit) { orbiting = true }
            }
    }
}

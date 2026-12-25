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
                        Text(item.displayName).font(NotchType.headline).lineLimit(1).truncationMode(.middle)
                            .help(item.displayName)
                        Text(status).font(NotchType.callout).monospacedDigit().foregroundStyle(NotchInk.tertiary)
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
                }
                Button(action: onOpenFolder) {
                    Image(systemName: "magnifyingglass").font(NotchType.iconMedium)
                        .foregroundStyle(NotchInk.secondary).frame(width: 30, height: 30, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!allowsFileAccess || item.isPreview)
                .accessibilityLabel(L10n.string("notch.download.open_folder", language: language))
                .help(L10n.string("notch.download.open_folder", language: language))
            }
            progressBar
            if !isCompleted {
                HStack {
                    Text(item.formattedSizeSummary)
                    Spacer()
                    Text(item.formattedSpeed ?? "")
                }
                .font(NotchType.caption.monospacedDigit())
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
        return GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                if let fraction {
                    Capsule().fill(Color.white.opacity(0.88))
                        .frame(width: width * max(0, min(1, fraction)))
                        .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: fraction)
                } else {
                    Capsule().fill(Color.white.opacity(0.28))
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 3)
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
    @State private var indeterminateOrbit = false

    private var isIndeterminateActive: Bool {
        item.phase == .downloading && item.fraction == nil
    }

    var body: some View {
        Button(action: onOpen) {
            if showsValue {
                Text(item.percentInt.map { "\($0)%" } ?? item.formattedSpeed ?? item.formattedSizeSummary)
                    .font(NotchType.micro).monospacedDigit().lineLimit(1)
                    .contentShape(Rectangle())
            } else {
                ZStack {
                    Circle().stroke(NotchInk.quaternary, lineWidth: 1.5)
                    if let fraction = item.fraction {
                        Circle().trim(from: 0, to: fraction).stroke(NotchInk.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    } else if isIndeterminateActive {
                        Circle().trim(from: 0, to: reduceMotion ? 0.55 : 0.38)
                            .stroke(NotchInk.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                            .rotationEffect(.degrees(indeterminateOrbit ? 270 : -90))
                            .onAppear {
                                guard !reduceMotion else { return }
                                withAnimation(SaumMotion.Notch.pendingOrbit) { indeterminateOrbit = true }
                            }
                            .onChange(of: reduceMotion) { _, reduced in
                                if reduced {
                                    var t = Transaction()
                                    t.disablesAnimations = true
                                    withTransaction(t) { indeterminateOrbit = false }
                                } else {
                                    withAnimation(SaumMotion.Notch.pendingOrbit) { indeterminateOrbit = true }
                                }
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
        .help(item.wingHelpText(language: language))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: item.displayName))
        .accessibilityValue(Text(verbatim: item.wingAccessibilityValue(language: language)))
        .accessibilityHint(Text(verbatim: L10n.string("notch.download.wing_hint", language: language)))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
            }
}

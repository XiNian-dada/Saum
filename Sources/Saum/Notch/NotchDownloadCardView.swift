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
    @State private var shimmer = false

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    ZStack {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(NotchInk.primary)
                            .opacity(isCompleted ? 0 : 1)
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(SaumPalette.normal)
                            .opacity(isCompleted ? 1 : 0)
                    }
                        .font(.system(size: 24, weight: .medium))
                        .frame(width: 30, height: 30)
                        .animation(statusAnimation, value: isCompleted)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.displayName).font(NotchType.headline).lineLimit(1).truncationMode(.middle)
                            .help(item.displayName)
                        Text(status).font(NotchType.callout).monospacedDigit().foregroundStyle(NotchInk.tertiary)
                            .lineLimit(1).contentTransition(.opacity)
                            .animation(statusAnimation, value: isCompleted)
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
                    Image(systemName: "folder").font(.system(size: 14, weight: .medium))
                        .foregroundStyle(NotchInk.secondary).frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .disabled(!allowsFileAccess || item.isPreview)
                .accessibilityLabel(L10n.string("notch.download.open_folder", language: language))
            }
            if !isCompleted {
                VStack(spacing: 12) {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.12))
                            if let fraction = item.fraction {
                                Capsule().fill(Color.white.opacity(0.88)).frame(width: geometry.size.width * fraction)
                                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: fraction)
                            } else {
                                Capsule().fill(Color.white.opacity(0.45)).frame(width: geometry.size.width * 0.34)
                                    .offset(x: reduceMotion ? geometry.size.width * 0.33 : (shimmer ? geometry.size.width * 0.66 : 0))
                            }
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 3)
                    HStack {
                        Text(item.formattedSizeSummary)
                        Spacer()
                        Text(item.formattedSpeed ?? "")
                    }
                    .font(NotchType.caption.monospacedDigit())
                    .foregroundStyle(NotchInk.tertiary)
                }
                .transition(.opacity.animation(statusAnimation))
            }
        }
        .padding(.horizontal, earRadius + 16)
        .padding(.top, notchHeight + 12)
        .padding(.bottom, 17)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .task(id: animatesIndeterminateProgress) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { shimmer = false }
            guard animatesIndeterminateProgress else { return }
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) { shimmer = true }
        }
    }

    private var animatesIndeterminateProgress: Bool {
        item.phase == .downloading && item.fraction == nil && !reduceMotion
    }

    private var isCompleted: Bool { item.phase == .completed }

    private var otherCount: Int {
        activeItems.filter { $0.id != item.id || $0.startedAt != item.startedAt }.count
    }

    private var statusAnimation: Animation {
        .easeOut(duration: reduceMotion ? 0.12 : 0.2)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        if showsValue {
            Text(item.percentInt.map { "\($0)%" } ?? item.formattedSpeed ?? item.formattedSizeSummary)
                .font(NotchType.micro).monospacedDigit().lineLimit(1)
        } else {
            ZStack {
                Circle().stroke(NotchInk.quaternary.opacity(!reduceMotion && pulse ? 0.75 : 1), lineWidth: 1.5)
                if let fraction = item.fraction {
                    Circle().trim(from: 0, to: fraction).stroke(NotchInk.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: "arrow.down.to.line").font(.system(size: 10, weight: .medium))
                    .frame(width: 18, height: 18)
                    .scaleEffect(item.fraction == nil && !reduceMotion && pulse ? 0.9 : 1)
            }
            .frame(width: 18, height: 18)
            .task(id: shouldPulse) {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { pulse = false }
                guard shouldPulse else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { pulse = true }
            }
        }
    }

    private var shouldPulse: Bool { item.phase == .downloading && item.fraction == nil && !reduceMotion && !showsValue }
}

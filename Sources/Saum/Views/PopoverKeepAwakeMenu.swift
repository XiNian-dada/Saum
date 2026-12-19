import SwiftUI
import SaumCore

/// Architecture: Presents keep-awake presets and live session controls using AppState as the sole source of truth.
/// Performance: Only timed sessions use TimelineView. Hover remains a CALayer update without state invalidation.
/// Troubleshooting: Compare selected presets with the active mode and assertion state before debugging display sleep.
struct PopoverKeepAwakeMenu: View {
    let state: AppState
    let dismiss: () -> Void

    static let warmGold = SaumPalette.warning

    enum Option: Identifiable {
        case timed(seconds: TimeInterval, titleKey: String)
        case indefinite

        var id: String {
            switch self {
            case .timed(let seconds, _): return "timed-\(Int(seconds))"
            case .indefinite: return "indefinite"
            }
        }

        var titleKey: String {
            switch self {
            case .timed(_, let titleKey): return titleKey
            case .indefinite: return "keep_awake.preset.indefinite"
            }
        }

        var symbolName: String {
            switch self {
            case .timed: return "timer"
            case .indefinite: return "infinity"
            }
        }
    }

    static let options: [Option] = [
        .timed(seconds: 30 * 60, titleKey: "keep_awake.preset.30m"),
        .timed(seconds: 60 * 60, titleKey: "keep_awake.preset.1h"),
        .timed(seconds: 2 * 60 * 60, titleKey: "keep_awake.preset.2h"),
        .indefinite
    ]

    static func selectedOptionID(_ state: KeepAwakeState?) -> String? {
        guard let state else { return nil }
        switch state.mode {
        case .timed(let duration, _, _):
            return options.first {
                if case .timed(let target, _) = $0 { return abs(duration - target) < 1 }
                return false
            }?.id
        case .indefinite:
            return options.first {
                if case .indefinite = $0 { return true }
                return false
            }?.id
        case .untilProcessExits:
            return nil
        }
    }

    func isSelected(_ option: Option) -> Bool {
        guard let active = state.keepAwakeState else { return false }
        switch (option, active.mode) {
        case (.timed(let target, _), .timed(let duration, _, _)):
            return abs(duration - target) < 1
        case (.indefinite, .indefinite):
            return true
        default:
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: state.keepAwakeState != nil ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(state.keepAwakeState != nil ? Self.warmGold : Color.readableSecondary)
                Text(state.t("keep_awake.title"))
                    .readableSecondaryText(font: .caption.weight(.semibold))
            }
            .padding(.horizontal, 8)
            .padding(.top, 2)

            if let active = state.keepAwakeState {
                Group {
                    if case .timed = active.mode {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(active.formattedStatusSummary(at: context.date, language: state.language))
                        }
                    } else {
                        Text(active.formattedStatusSummary(at: Date(), language: state.language))
                    }
                }
                .readableSecondaryNumericText(font: .caption2)
                .lineLimit(2)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

                Button {
                    state.stopKeepAwake(reason: .manual)
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.circle.fill")
                            .font(.callout)
                            .foregroundStyle(Self.warmGold)
                            .frame(width: 18)
                        Text(state.t("keep_awake.stop"))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(menuItemBackground(
                        fillColor: Self.warmGold.opacity(0.10),
                        strokeColor: Self.warmGold.opacity(0.24)
                    ))
                    .clipShape(RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider()
                    .padding(.vertical, 2)
            }

            ForEach(Self.options) { option in
                let selected = isSelected(option)
                Button {
                    switch option {
                    case .timed(let seconds, _):
                        state.startKeepAwake(duration: seconds)
                    case .indefinite:
                        state.startKeepAwakeIndefinitely()
                    }
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: option.symbolName)
                            .font(.callout)
                            .foregroundStyle(selected ? Self.warmGold : Color.readableSecondary)
                            .frame(width: 18)
                        Text(state.t(option.titleKey))
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Self.warmGold)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(menuItemBackground(
                        fillColor: selected ? Self.warmGold.opacity(0.12) : .clear,
                        strokeColor: selected ? Self.warmGold.opacity(0.28) : .clear
                    ))
                    .clipShape(RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Divider()
                .padding(.vertical, 2)

            HStack(spacing: 8) {
                Image(systemName: state.prefs.keepAwakePreventDisplaySleep ? "sun.max.fill" : "moon.zzz")
                    .font(.caption)
                    .foregroundStyle(state.prefs.keepAwakePreventDisplaySleep ? Self.warmGold : Color.readableSecondary)
                    .frame(width: 18)
                Text(state.t("keep_awake.prevent_display_sleep"))
                    .readableSecondaryText(font: .caption)
                Spacer(minLength: 6)
                Toggle(state.t("keep_awake.prevent_display_sleep"), isOn: Binding(
                    get: { state.prefs.keepAwakePreventDisplaySleep },
                    set: { state.setKeepAwakePreventDisplaySleep($0) }
                ))
                .labelsHidden()
                .accessibilityLabel(state.t("keep_awake.prevent_display_sleep"))
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .padding(8)
        .frame(width: 224)
    }

    private func menuItemBackground(fillColor: Color, strokeColor: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
        return ZStack {
            shape.fill(fillColor).overlay(shape.strokeBorder(strokeColor, lineWidth: 0.6))
            HoverHighlightBackdrop(cornerRadius: SaumRadius.menuItem, hoverAlpha: 0.075)
        }
    }
}

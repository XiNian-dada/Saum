import AppKit
import SaumCore
import SwiftUI

enum ClipboardPanelMetrics {
    static let panelSize = NSSize(width: 580, height: 500)
    static let listWidth: CGFloat = 264
    static let paneRadius = SaumRadius.subcard
    static let rowRadius = SaumRadius.row
    static let leadingSlot: CGFloat = 28

    // Small captions need more contrast than secondaryLabelColor on the light panel.
    static func detailText(highContrast: Bool) -> Color {
        Color.primary.opacity(highContrast ? 1 : 0.66)
    }

    static func swatchBorder(scheme: ColorScheme, highContrast: Bool) -> Color {
        let edge = scheme == .light ? Color.black : Color.white
        return edge.opacity(highContrast ? 0.72 : (scheme == .light ? 0.44 : 0.36))
    }
}

/// Keep Tab and Space on the native control. Only the focus drawing moves inside its hit target.
private struct ClipboardControlFocus<Outline: InsettableShape>: ViewModifier {
    let outline: Outline
    let prominent: Bool
    @FocusState private var focused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .focusEffectDisabled()
            .overlay {
                if focused {
                    outline.strokeBorder(
                        prominent ? Color.white : Color.primary.opacity(contrast == .increased ? 1 : 0.82),
                        lineWidth: contrast == .increased ? SaumStroke.ring : SaumStroke.glyph
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}

extension View {
    func clipboardFocus<S: InsettableShape>(in outline: S, prominent: Bool = false) -> some View {
        modifier(ClipboardControlFocus(outline: outline, prominent: prominent))
    }

    func clipboardFocus() -> some View {
        clipboardFocus(in: RoundedRectangle(cornerRadius: SaumRadius.control, style: .continuous))
    }
}

struct ClipboardPane: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ClipboardPanelMetrics.paneRadius, style: .continuous)
        let fill = reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(scheme == .dark ? 0.04 : 0.045)
        content
            .background(fill, in: shape)
            .clipShape(shape)
            .overlay {
                Group {
                    if contrast == .increased {
                        shape.strokeBorder(Color.primary.opacity(0.44), lineWidth: SaumStroke.increased)
                    } else if scheme == .dark {
                        let rim = LinearGradient(
                            colors: [.white.opacity(0.18), .white.opacity(0.05)],
                            startPoint: .top, endPoint: .bottom
                        )
                        shape.strokeBorder(rim, lineWidth: 1 / scale)
                    } else {
                        shape.strokeBorder(Color.black.opacity(0.12), lineWidth: 1 / scale)
                        shape.inset(by: 1 / scale).strokeBorder(
                            LinearGradient(colors: [.white.opacity(0.85), .white.opacity(0)], startPoint: .top, endPoint: .center),
                            lineWidth: 1 / scale
                        )
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

extension ClipboardFilterCategory {
    var localizationKey: String {
        switch self {
        case .all: "clipboard.filter.all"
        case .pinned: "clipboard.filter.pinned"
        case .text: "clipboard.filter.text"
        case .image: "clipboard.filter.image"
        case .link: "clipboard.filter.link"
        case .color: "clipboard.filter.color"
        case .file: "clipboard.filter.file"
        }
    }

    var symbolName: String {
        switch self {
        case .all: "square.grid.2x2"
        case .pinned: "pin"
        case .text: "text.alignleft"
        case .image: "photo"
        case .link: "link"
        case .color: "circle.lefthalf.filled"
        case .file: "doc"
        }
    }
}

extension ClipboardItemKind {
    var localizationKey: String {
        switch self {
        case .text: "clipboard.filter.text"
        case .image: "clipboard.filter.image"
        case .link: "clipboard.filter.link"
        case .color: "clipboard.filter.color"
        case .file: "clipboard.filter.file"
        }
    }

    var symbolName: String {
        switch self {
        case .link: "link"
        case .file: "doc"
        case .image: "photo"
        case .color: "circle.lefthalf.filled"
        case .text: "text.alignleft"
        }
    }
}

extension ClipboardColorParser {
    static func swatchColor(fromHex hex: String) -> Color {
        guard let rgb = rgbComponents(fromHex: hex) else { return .clear }
        return Color(
            .sRGB,
            red: Double(rgb.r) / 255,
            green: Double(rgb.g) / 255,
            blue: Double(rgb.b) / 255,
            opacity: 1
        )
    }
}

struct ClipboardFilterBar: View {
    let appState: AppState
    @Binding var selection: ClipboardFilterCategory
    var suppressSelectionAnimation = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let categories = ClipboardFilterCategory.allCases
        let selectedIndex = categories.firstIndex(of: selection) ?? 0
        let isHighContrast = (colorSchemeContrast == .increased)

        HStack(spacing: 2) {
            ForEach(categories) { filter in
                let isSelected = (selection == filter)
                let title = appState.t(filter.localizationKey)
                Button {
                    guard selection != filter else { return }
                    withAnimation(SaumMotion.adaptive(SaumMotion.snappy, reduceMotion: reduceMotion)) {
                        selection = filter
                    }
                } label: {
                    ViewThatFits(in: .horizontal) {
                        Text(title)
                            .lineLimit(1)
                            .fixedSize()
                        Image(systemName: filter.symbolName)
                    }
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : ClipboardPanelMetrics.detailText(highContrast: isHighContrast))
                    .animation(
                        reduceMotion || suppressSelectionAnimation ? nil : SaumMotion.quickFade,
                        value: isSelected
                    )
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 4)
                    .contentShape(Capsule())
                    .background(
                        HoverHighlightBackdrop(
                            isCapsule: true,
                            hoverAlpha: colorScheme == .dark ? 0.065 : 0.050
                        )
                    )
                }
                .buttonStyle(.plain)
                .clipboardFocus(in: Capsule())
                .help(title)
                .accessibilityLabel(title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .background(
            TabSlidingPillBackdrop(
                tabCount: max(1, categories.count),
                selectedIndex: selectedIndex,
                isDark: colorScheme == .dark,
                highContrast: isHighContrast,
                reduceMotion: reduceMotion || suppressSelectionAnimation
            )
            .allowsHitTesting(false)
        )
        .padding(3)
        .background {
            if reduceTransparency {
                Capsule().fill(Color(nsColor: .controlBackgroundColor))
            } else {
                Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.045))
            }
        }
        .overlay(
            Capsule()
                .strokeBorder(
                    Color.primary.opacity(isHighContrast ? 0.36 : (colorScheme == .dark ? 0.08 : 0.09)),
                    lineWidth: isHighContrast ? SaumStroke.increased : SaumStroke.hairline
                )
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(appState.t("clipboard.filter.title"))
    }
}

struct ClipboardRecordingControl: View {
    let monitor: ClipboardMonitor
    let appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if let pause = monitor.recording.manualPause {
                Button { monitor.updateRecording(.resume) } label: {
                    HStack(spacing: SaumSpace.sm) {
                        Text(status(pause))
                            .font(.subheadline.weight(.medium))
                            .monospacedDigit()
                            .lineLimit(1)
                            .foregroundStyle(.primary)
                        Image(systemName: "play.circle.fill")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(.horizontal, SaumSpace.md)
                    .frame(minHeight: 24)
                    .background(HoverHighlightBackdrop(isCapsule: true))
                    .background(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.06), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            Color.primary.opacity(contrast == .increased ? 0.5 : 0.12),
                            lineWidth: SaumStroke.regular
                        )
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .clipboardFocus(in: Capsule())
                .help(appState.t("clipboard.recording.resume"))
                .accessibilityLabel(appState.t("clipboard.recording.resume"))
                .accessibilityValue(status(pause))
                .transition(.opacity)
            } else {
                Menu {
                    Button(appState.t("clipboard.recording.quarter_hour")) {
                        monitor.updateRecording(.pause(.until(.now.addingTimeInterval(900))))
                    }
                    Button(appState.t("clipboard.recording.hour")) {
                        monitor.updateRecording(.pause(.until(.now.addingTimeInterval(3600))))
                    }
                    Button(appState.t("clipboard.recording.unlock")) {
                        monitor.updateRecording(.pause(.untilUnlock))
                    }
                } label: {
                    Image(systemName: "pause.circle")
                        .font(.callout.weight(.medium))
                        .frame(width: 24, height: 24)
                        .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.control))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .clipboardFocus()
                .help(appState.t("clipboard.recording.pause"))
                .accessibilityLabel(appState.t("clipboard.recording.pause"))
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.quickFade, value: monitor.recording.manualPause)
    }

    private func status(_ pause: ClipboardRecordingState.Pause) -> String {
        switch pause {
        case .until(let date): appState.f("clipboard.recording.until_fmt", date.formatted(date: .omitted, time: .shortened))
        case .untilUnlock: appState.t("clipboard.recording.paused_unlock")
        }
    }
}

struct ClipboardShortcutHints: View {
    let appState: AppState
    let kind: ClipboardItemKind?
    let searching: Bool
    let filtered: Bool
    let autoPaste: Bool
    @State private var modifiers: NSEvent.ModifierFlags = []
    @State private var flagsMonitor: Any?

    var body: some View {
        let shortcuts = hints
        ViewThatFits(in: .horizontal) {
            hintRow(shortcuts)
            hintRow(Array(shortcuts.suffix(2)))
            Text(shortcuts.last ?? "").monospacedDigit().fixedSize()
        }
        .lineLimit(1)
        .onAppear {
            modifiers = NSEvent.modifierFlags
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                modifiers = event.modifierFlags
                return event
            }
        }
        .onDisappear {
            if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
            flagsMonitor = nil
        }
    }

    private func hintRow(_ labels: [String]) -> some View {
        Text(labels.joined(separator: " · "))
            .monospacedDigit()
            .fixedSize()
    }

    private var hints: [String] {
        let escape = appState.t(searching ? "clipboard.footer.clear_search" : filtered ? "clipboard.footer.all" : "clipboard.footer.close")
        guard let kind else { return [escape] }
        if modifiers.contains(.option) {
            return ["⌥↩ " + appState.t("clipboard.action.copy_only"), escape]
        }
        if modifiers.contains(.shift), kind.supportsPlainText {
            return ["⇧↩ " + appState.t(autoPaste ? "clipboard.action.paste_plain" : "clipboard.action.copy_plain"), escape]
        }
        let first = kind == .file && !searching ? "clipboard.footer.quick_look" : "clipboard.footer.navigate"
        let action = appState.t(autoPaste ? "clipboard.action.paste" : "clipboard.action.copy")
        return [appState.t(first), "↩ " + action, escape]
    }
}

struct ClipboardPanelFooter: View {
    let appState: AppState
    let itemCount: Int
    let canUndoDelete: Bool
    let confirmingClear: Bool
    let selectedKind: ClipboardItemKind?
    let searching: Bool
    let filtered: Bool
    let autoPaste: Bool
    let onUndo: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: SaumSpace.sm) {
            Divider()
            HStack(spacing: SaumSpace.md) {
                if canUndoDelete {
                    HStack(spacing: SaumSpace.sm) {
                        Image(systemName: "trash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(appState.t("clipboard.undo.deleted"))
                            .foregroundStyle(.primary)
                        Button(appState.t("clipboard.undo.action"), action: onUndo)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .clipboardFocus()
                        Text("⌘Z")
                            .font(.footnote.monospaced())
                            .accessibilityHidden(true)
                    }
                    .transition(.opacity)
                } else {
                    Text(appState.f("clipboard.count.items", itemCount))
                        .fontWeight(.medium)
                        .monospacedDigit()
                        .transition(.opacity)
                }
                Spacer(minLength: 8)
                if confirmingClear {
                    Text("⎋ " + appState.t("clipboard.clear.cancel"))
                } else {
                    ClipboardShortcutHints(
                        appState: appState,
                        kind: selectedKind,
                        searching: searching,
                        filtered: filtered,
                        autoPaste: autoPaste
                    )
                }
            }
            .frame(minHeight: 22)
            .animation(SaumMotion.adaptive(SaumMotion.gentle, reduceMotion: reduceMotion), value: canUndoDelete)
        }
        .font(.footnote)
        .foregroundStyle(ClipboardPanelMetrics.detailText(highContrast: contrast == .increased))
    }
}

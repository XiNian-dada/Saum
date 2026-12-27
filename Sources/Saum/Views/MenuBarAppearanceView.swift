import SwiftUI
import SaumCore

/// Architecture: Presents menu-bar metric and icon choices using renderer-generated previews.
/// Performance: Preview specimens are shared with MenuBarRenderer's raster cache.
/// Troubleshooting: Compare the selected preference with its renderer specimen before diagnosing a mismatch.
struct MenuBarAppearanceView: View {
    @Bindable var state: AppState
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let icons = state.prefs.menuBarIcons
        let samples = MenuBarMetric.allCases.map { MenuBarReading.example(for: $0).item(icon: icons[$0]) }

        Section {
            ViewThatFits(in: .horizontal) {
                previewStrip(samples)
                VStack(spacing: SaumSpace.sm) {
                    previewStrip(Array(samples.prefix(4)))
                    Divider()
                        .padding(.horizontal, SaumSpace.md)
                    previewStrip(Array(samples.dropFirst(4)))
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 2 * SaumSpace.md)
            .padding(.vertical, SaumSpace.md)
            .background { MenuBarPreviewSurface() }
            .frame(maxWidth: .infinity)
            .padding(.vertical, SaumSpace.xs)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(samples.map {
                state.t($0.metric.titleKey) + " " + state.t(icons[$0.metric].titleKey) + " " + $0.text
            }.joined(separator: ", "))
            .settingsAnchor("settings.appearance.preview")
        } header: {
            HStack(alignment: .firstTextBaseline, spacing: SaumSpace.sm) {
                Text(state.t("settings.appearance.preview"))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(state.t("settings.appearance.example"))
                    .font(.caption)
                    .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        Section {
            ForEach(MenuBarMetric.allCases, id: \.self) { metric in
                LabeledContent(state.t(metric.titleKey)) {
                    iconPicker(for: metric)
                }
            }
        } header: {
            HStack(spacing: SaumSpace.sm) {
                Text(state.t("settings.appearance.icons"))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                RestoreIconsButton(title: state.t("settings.appearance.reset")) {
                    state.prefs.menuBarIcons = .init()
                }
                .fixedSize()
                .padding(.trailing, SaumSpace.sm)
                .padding(.vertical, SaumSpace.sm)
                .accessibilityIdentifier("appearance.reset")
                .disabled(icons == .init())
                .settingsAnchor("settings.appearance.reset")
            }
            .textCase(nil)
            .settingsAnchor("settings.appearance.icons")
        }
    }

    private func previewStrip(_ items: [MenuBarRenderer.MetricItem]) -> some View {
        let dark = colorScheme == .dark
        let name: NSAppearance.Name = contrast == .increased
            ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
            : (dark ? .darkAqua : .aqua)
        return Image(nsImage: MenuBarRenderer.render(
            statusSymbol: nil,
            tone: .monochrome,
            items: items,
            appearance: NSAppearance(named: name),
            scale: displayScale
        ))
        .interpolation(.none)
        .fixedSize()
    }

    @ViewBuilder private func iconPicker(for metric: MenuBarMetric) -> some View {
        let selection = Binding(get: { state.prefs.menuBarIcons[metric] }, set: { state.prefs.menuBarIcons[metric] = $0 })
        IconMenu(metric: metric, language: state.language, selection: selection, scale: displayScale)
            .frame(width: 220, height: 26)
    }
}

/// Shared backing for the rendered specimens and the live AppKit status button.
/// Keep the material and its single-pixel rim behind the image at its native scale.
struct MenuBarPreviewSurface: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let strip = RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
        let dark = colorScheme == .dark
        let pixel = SaumStroke.regular / max(1, displayScale)
        ZStack {
            if reduceTransparency || contrast == .increased {
                strip.fill(Color(nsColor: .controlBackgroundColor))
                strip.strokeBorder(
                    Color.primary.opacity(contrast == .increased ? 0.65 : 0.2),
                    lineWidth: contrast == .increased ? SaumStroke.increased : SaumStroke.regular
                )
            } else {
                strip.fill(.regularMaterial)
                strip.fill(LinearGradient(
                    colors: [.white.opacity(dark ? 0.10 : 0.46), .white.opacity(dark ? 0.03 : 0.12), .black.opacity(0.035)],
                    startPoint: .top, endPoint: .bottom
                ))
                strip.strokeBorder(Color.primary.opacity(dark ? 0.12 : 0.16), lineWidth: pixel)
                strip.inset(by: pixel).strokeBorder(
                    LinearGradient(colors: [.white.opacity(dark ? 0.28 : 0.90), .clear], startPoint: .top, endPoint: .center),
                    lineWidth: pixel
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Keep the header action discoverable by the same native control walk as the pickers.
private struct RestoreIconsButton: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let reset: () -> Void

    @MainActor final class Coordinator: NSObject {
        var reset: (() -> Void)?

        @objc func restore(_ sender: NSButton) {
            guard sender.isEnabled else { return }
            reset?()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.restore(_:)))
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.setAccessibilityIdentifier("appearance.reset")
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.reset = reset
        if button.title != title { button.title = title }
        button.isEnabled = isEnabled
    }
}

/// A native pop-up keeps every specimen at menu bar size as the catalogue grows.
private struct IconMenu: NSViewRepresentable {
    let metric: MenuBarMetric
    let language: AppLanguage
    @Binding var selection: MenuBarIcon
    let scale: CGFloat

    @MainActor final class Coordinator: NSObject {
        var picker: IconMenu
        init(_ picker: IconMenu) { self.picker = picker }

        @objc func choose(_ control: NSPopUpButton) {
            guard let raw = control.selectedItem?.representedObject as? String, let icon = MenuBarIcon(rawValue: raw) else { return }
            picker.selection = icon
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let control = NSPopUpButton()
        control.target = context.coordinator
        control.action = #selector(Coordinator.choose(_:))
        control.imagePosition = .imageLeading
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        populate(control)
        return control
    }

    func updateNSView(_ control: NSPopUpButton, context: Context) {
        let old = context.coordinator.picker
        if old.metric != metric || old.language != language || old.scale != scale { populate(control) }
        control.isEnabled = context.environment.isEnabled
        context.coordinator.picker = self
        control.selectItem(at: metric.icons.firstIndex(of: selection) ?? 0)
    }

    private func populate(_ control: NSPopUpButton) {
        control.removeAllItems()
        control.setAccessibilityIdentifier("appearance." + metric.rawValue)
        control.setAccessibilityLabel(L10n.string(metric.titleKey, language: language))
        let sample = MenuBarReading.example(for: metric)
        // The battery symbol can exceed the widest fixed artwork (24 pt).
        let battery = MenuBarReading.example(for: .battery).item(icon: .battery)
        let batterySize = MenuBarRenderer.specimen(battery, scale: scale).size
        let canvas = CGSize(width: max(24, ceil(batterySize.width)) + SaumSpace.sm, height: max(20, ceil(batterySize.height)))
        for icon in metric.icons {
            control.addItem(withTitle: L10n.string(icon.titleKey, language: language))
            control.lastItem?.representedObject = icon.rawValue
            control.lastItem?.image = menuImage(for: sample.item(icon: icon), canvas: canvas)
        }
    }

    private func menuImage(for item: MenuBarRenderer.MetricItem, canvas: CGSize) -> NSImage {
        let specimen = MenuBarRenderer.specimen(item, scale: scale)
        guard let glyph = specimen.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = MenuBarRenderer.makeBitmapContext(width: canvas.width, height: canvas.height, scale: scale) else { return specimen }
        let size = CGSize(width: CGFloat(glyph.width) / scale, height: CGFloat(glyph.height) / scale)
        let origin = CGPoint(
            x: MenuBarRenderer.snap((canvas.width - size.width) / 2, scale: scale),
            y: MenuBarRenderer.snap((canvas.height - size.height) / 2, scale: scale)
        )
        context.draw(glyph, in: CGRect(origin: origin, size: size))
        guard let padded = context.makeImage() else { return specimen }
        let image = NSImage(cgImage: padded, size: canvas)
        image.isTemplate = true
        return image
    }
}

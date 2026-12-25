import SwiftUI
import SaumCore

/// Architecture: Presents menu-bar metric and icon choices using renderer-generated previews.
/// Performance: Preview specimens are shared with MenuBarRenderer's raster cache.
/// Troubleshooting: Compare the selected preference with its renderer specimen before diagnosing a mismatch.
struct MenuBarAppearanceView: View {
    @Bindable var state: AppState
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let icons = state.prefs.menuBarIcons
        let samples = MenuBarMetric.allCases.map { MenuBarReading.example(for: $0).item(icon: icons[$0]) }

        Section {
            ViewThatFits(in: .horizontal) {
                previewStrip(samples)
                VStack(spacing: 4) {
                    previewStrip(Array(samples.prefix(4)))
                    Divider()
                        .padding(.horizontal, 8)
                    previewStrip(Array(samples.dropFirst(4)))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .accessibilityLabel(samples.map {
                state.t($0.metric.titleKey) + " " + state.t(icons[$0.metric].titleKey) + " " + $0.text
            }.joined(separator: ", "))
            .settingsAnchor("settings.appearance.preview")
        } header: {
            HStack {
                Text(state.t("settings.appearance.preview"))
                Spacer()
                Text(state.t("settings.appearance.example"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        Section {
            ForEach(MenuBarMetric.allCases, id: \.self) { metric in
                LabeledContent(state.t(metric.titleKey)) {
                    iconPicker(for: metric)
                }
            }
        } header: {
            HStack {
                Text(state.t("settings.appearance.icons"))
                Spacer()
                RestoreIconsButton(title: state.t("settings.appearance.reset")) {
                    state.prefs.menuBarIcons = .init()
                }
                .fixedSize()
                .accessibilityIdentifier("appearance.reset")
                .disabled(icons == .init())
                .settingsAnchor("settings.appearance.reset")
            }
            .textCase(nil)
            .settingsAnchor("settings.appearance.icons")
        }
    }

    private func previewStrip(_ items: [MenuBarRenderer.MetricItem]) -> some View {
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        return Image(nsImage: MenuBarRenderer.render(
            statusSymbol: nil,
            tone: .monochrome,
            items: items,
            appearance: appearance,
            scale: displayScale
        ))
        .fixedSize()
    }

    @ViewBuilder private func iconPicker(for metric: MenuBarMetric) -> some View {
        let selection = Binding(get: { state.prefs.menuBarIcons[metric] }, set: { state.prefs.menuBarIcons[metric] = $0 })
        IconMenu(metric: metric, language: state.language, selection: selection, scale: displayScale)
            .frame(width: 220, height: 26)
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
        button.controlSize = .small
        button.setAccessibilityIdentifier("appearance.reset")
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.reset = reset
        button.title = title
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
        let canvas = CGSize(width: max(24, ceil(batterySize.width)) + 6, height: max(20, ceil(batterySize.height)))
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

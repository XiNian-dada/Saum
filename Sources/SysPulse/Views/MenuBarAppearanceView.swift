import SwiftUI
import SysPulseCore

struct MenuBarAppearanceView: View {
    @Bindable var state: AppState
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let icons = state.prefs.menuBarIcons
        let samples = MenuBarMetric.allCases.map { MenuBarReading.example(for: $0).item(icon: icons[$0]) }

        VStack(spacing: 14) {
            SurfaceCard(padding: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(state.t("settings.appearance.preview"))
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Text(state.t("settings.appearance.example"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ViewThatFits(in: .horizontal) {
                        previewStrip(samples)
                        VStack(spacing: 3) {
                            previewStrip(Array(samples.prefix(4)))
                            previewStrip(Array(samples.dropFirst(4)))
                        }
                    }
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityLabel(samples.map {
                            state.t($0.metric.titleKey) + " " + state.t(icons[$0.metric].titleKey) + " " + $0.text
                        }.joined(separator: ", "))
                }
            }

            SurfaceCard(padding: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(state.t("settings.appearance.icons"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                        .padding(.bottom, 5)

                    ForEach(MenuBarMetric.allCases, id: \.self) { metric in
                        HStack(spacing: 8) {
                            Text(state.t(metric.titleKey))
                                .font(.system(size: 12.5))
                                .frame(width: 92, alignment: .leading)
                            iconPicker(for: metric)
                        }
                        .padding(.vertical, 7)
                        if metric != MenuBarMetric.allCases.last { Divider() }
                    }
                }
            }

            HStack {
                Spacer()
                Button(state.t("settings.appearance.reset")) { state.prefs.menuBarIcons = .init() }
                    .accessibilityIdentifier("appearance.reset")
                    .disabled(icons == .init())
                    .controlSize(.small)
            }
        }
    }

    private func previewStrip(_ items: [MenuBarRenderer.MetricItem]) -> some View {
        Image(nsImage: MenuBarRenderer.render(statusSymbol: nil, tone: .monochrome, items: items, scale: displayScale))
            .fixedSize()
    }

    @ViewBuilder private func iconPicker(for metric: MenuBarMetric) -> some View {
        let selection = Binding(get: { state.prefs.menuBarIcons[metric] }, set: { state.prefs.menuBarIcons[metric] = $0 })
        if metric.icons.count > 3 {
            IconMenu(metric: metric, language: state.language, selection: selection, scale: displayScale)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
        } else {
            IconPicker(metric: metric, language: state.language, selection: selection, scale: displayScale)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
        }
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
        control.font = .systemFont(ofSize: 12)
        control.imagePosition = .imageLeading
        populate(control)
        return control
    }

    func updateNSView(_ control: NSPopUpButton, context: Context) {
        let old = context.coordinator.picker
        if old.metric != metric || old.language != language || old.scale != scale { populate(control) }
        context.coordinator.picker = self
        control.selectItem(at: metric.icons.firstIndex(of: selection) ?? 0)
    }

    private func populate(_ control: NSPopUpButton) {
        control.removeAllItems()
        control.setAccessibilityIdentifier("appearance." + metric.rawValue)
        control.setAccessibilityLabel(L10n.string(metric.titleKey, language: language))
        let sample = MenuBarReading.example(for: metric)
        for icon in metric.icons {
            control.addItem(withTitle: L10n.string(icon.titleKey, language: language))
            control.lastItem?.representedObject = icon.rawValue
            control.lastItem?.image = MenuBarRenderer.specimen(sample.item(icon: icon), scale: scale)
        }
    }
}

/// SwiftUI's macOS segmented Picker omits the icon from a Label. AppKit supports
/// both the native template image and its readable title in each segment.
private struct IconPicker: NSViewRepresentable {
    let metric: MenuBarMetric
    let language: AppLanguage
    @Binding var selection: MenuBarIcon
    let scale: CGFloat

    @MainActor final class Coordinator: NSObject {
        var picker: IconPicker
        init(_ picker: IconPicker) { self.picker = picker }

        @objc func selectIcon(_ control: NSSegmentedControl) {
            let index = control.selectedSegment
            guard picker.metric.icons.indices.contains(index) else { return }
            picker.selection = picker.metric.icons[index]
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = metric.icons.count
        control.trackingMode = .selectOne
        control.segmentDistribution = .fillEqually
        control.font = .systemFont(ofSize: 11.5)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.target = context.coordinator
        control.action = #selector(Coordinator.selectIcon(_:))
        configure(control)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        let previous = context.coordinator.picker
        if previous.metric != metric || previous.language != language || previous.scale != scale {
            configure(control)
        }
        context.coordinator.picker = self
        control.selectedSegment = metric.icons.firstIndex(of: selection) ?? 0
    }

    private func configure(_ control: NSSegmentedControl) {
        control.setAccessibilityIdentifier("appearance." + metric.rawValue)
        control.setAccessibilityLabel(L10n.string(metric.titleKey, language: language))
        let sample = MenuBarReading.example(for: metric)
        for (index, icon) in metric.icons.enumerated() {
            let title = L10n.string(icon.titleKey, language: language)
            control.setLabel(title, forSegment: index)
            control.setToolTip(title, forSegment: index)
            control.setImage(MenuBarRenderer.specimen(sample.item(icon: icon), scale: scale), forSegment: index)
            control.setImageScaling(.scaleProportionallyDown, forSegment: index)
        }
    }
}

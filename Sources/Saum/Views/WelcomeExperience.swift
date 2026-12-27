import SwiftUI
import SaumCore

enum WelcomeExperience: CaseIterable {
    case monitor, island, tools

    var title: String {
        switch self {
        case .monitor: "welcome.monitor"
        case .island: "settings.section.notch"
        case .tools: "welcome.tools"
        }
    }
}

struct WelcomeExperienceView: View {
    @Bindable var state: AppState
    @Bindable var model: OnboardingModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private static let panelWidth: CGFloat = 544
    private static let previewHeight: CGFloat = 48

    private var detailColor: Color {
        Color.primary.opacity(contrast == .increased ? 1 : 0.76)
    }

    var body: some View {
        VStack(spacing: SaumSpace.section + SaumSpace.sm) {
            Picker(state.t("welcome.choose"), selection: $model.experience) {
                ForEach(WelcomeExperience.allCases, id: \.self) { item in
                    Text(state.t(item.title)).tag(item)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.large)
            .frame(width: 412)

            ZStack {
                selectedExperience
                    .id(model.experience)
                    .transition(.opacity)
            }
            .animation(SaumMotion.adaptive(SaumMotion.quickFade, reduceMotion: reduceMotion), value: model.experience)
            .frame(width: Self.panelWidth)
            .frame(minHeight: 228)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .onChange(of: state.prefs.notchIslandEnabled) { _, _ in model.refreshStatus(state) }
        .onChange(of: state.hasHardwareNotchScreen) { _, _ in model.refreshStatus(state) }
    }

    @ViewBuilder private var selectedExperience: some View {
        switch model.experience {
        case .monitor: monitor
        case .island: island
        case .tools: shortcuts
        }
    }

    private var monitor: some View {
        VStack(spacing: SaumSpace.section + SaumSpace.sm) {
            VStack(spacing: SaumSpace.md) {
                Text(state.t("welcome.current")).font(.headline)
                if let image = model.statusImage {
                    menuBarPreview(image)
                    note("welcome.open")
                } else {
                    Image(systemName: "menubar.rectangle")
                        .font(.title)
                        .foregroundStyle(detailColor)
                        .frame(height: Self.previewHeight)
                        .accessibilityHidden(true)
                    note("welcome.wait")
                }
            }
            SurfaceCard(padding: 2 * SaumSpace.md) {
                if state.prefs.menuBarDotOnly {
                    switchRow("settings.menubar.dot_only", isOn: $state.prefs.menuBarDotOnly)
                } else {
                    HStack(spacing: 2 * SaumSpace.md) {
                        monitorToggle("settings.menubar.cpu", isOn: $state.prefs.showMenuBarCPU)
                        monitorToggle("settings.menubar.memory", isOn: $state.prefs.showMenuBarMemory)
                        monitorToggle("settings.menubar.network", isOn: $state.prefs.showMenuBarNetwork)
                    }
                }
            }
        }
    }

    private func monitorToggle(_ key: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(state.t(key))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private func menuBarPreview(_ image: NSImage) -> some View {
        ScrollView(.horizontal) {
            WelcomeStatusButton(image: image, label: state.t("notch.action.open_saum")) { model.openPanel?() }
                .frame(width: max(52, image.size.width + 4 * SaumSpace.md), height: max(36, image.size.height + SaumSpace.content))
                .background { MenuBarPreviewSurface() }
                .environment(\.colorScheme, model.statusIsDark ? .dark : .light)
                // Leave the focus ring inside the scroll viewport even for a full-width status item.
                .padding(SaumSpace.sm)
                .frame(minWidth: Self.panelWidth, minHeight: Self.previewHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var island: some View {
        if state.hasHardwareNotchScreen {
            VStack(spacing: SaumSpace.section + SaumSpace.md) {
                VStack(spacing: SaumSpace.md + SaumSpace.xxs) {
                    Text(state.t("welcome.island.try")).font(.headline)
                    ViewThatFits(in: .horizontal) {
                        previewButtons.controlSize(.large)
                        previewButtons.controlSize(.regular)
                        VStack(spacing: SaumSpace.md + SaumSpace.xxs) { previewActions }
                            .controlSize(.regular)
                    }
                    .padding(.horizontal, SaumSpace.sm)
                    .frame(minHeight: Self.previewHeight)
                    note("welcome.preview")
                }
                SurfaceCard(padding: 2 * SaumSpace.md) {
                    switchRow("settings.notch.enable", isOn: $state.prefs.notchIslandEnabled)
                }
            }
        } else {
            note("settings.notch.no_hardware_notch")
                .frame(maxWidth: 460)
        }
    }

    private var previewButtons: some View {
        HStack(spacing: SaumSpace.md + SaumSpace.xxs) { previewActions }
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private var previewActions: some View {
        sample(.nowPlaying, icon: "music.note")
        sample(.airPodsConnect, icon: "airpodspro")
        sample(.downloadComplete, icon: "arrow.down.circle")
    }

    private func sample(_ effect: NotchPreviewEffect, icon: String) -> some View {
        Button { state.onPreviewNotchEffect?(effect) } label: {
            Label {
                Text(state.t(effect.titleKey))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: icon)
            }
        }
    }

    private var shortcuts: some View {
        VStack(spacing: SaumSpace.md + SaumSpace.xxs) {
            SurfaceCard(padding: 2 * SaumSpace.md) {
                VStack(spacing: SaumSpace.md) {
                    switchRow("settings.hotkeys.enable", isOn: $state.prefs.globalHotkeysEnabled)
                        .font(.headline)
                    Divider()
                    Group {
                        SettingsHotkeyRow(state: state, action: .togglePopover, isOn: $state.prefs.hotkeyTogglePopover)
                        SettingsHotkeyRow(state: state, action: .captureScreenshot, isOn: $state.prefs.hotkeyCaptureScreenshot)
                        SettingsHotkeyRow(state: state, action: .toggleClipboardHistory, isOn: $state.prefs.hotkeyToggleClipboard)
                    }
                    .labeledContentStyle(WelcomeRowStyle())
                    .foregroundStyle(state.prefs.globalHotkeysEnabled ? Color.primary : detailColor)
                    .disabled(!state.prefs.globalHotkeysEnabled)
                }
            }
            note("welcome.tools.note")
                .frame(maxWidth: 460, minHeight: 30)
        }
    }

    private func switchRow(_ key: String, isOn: Binding<Bool>) -> some View {
        LabeledContent(state.t(key)) {
            Toggle(state.t(key), isOn: isOn).labelsHidden()
        }
        .labeledContentStyle(WelcomeRowStyle())
    }

    private struct WelcomeRowStyle: LabeledContentStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 0) {
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: SaumSpace.section)
                configuration.content
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func note(_ key: String) -> some View {
        Text(state.t(key))
            .font(.callout)
            .foregroundStyle(detailColor)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Keep the exact status item image, including its template flag, semantic colors and point size.
private struct WelcomeStatusButton: NSViewRepresentable {
    let image: NSImage
    let label: String
    let open: () -> Void

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(image: image, target: context.coordinator, action: #selector(Coordinator.openPanel))
        button.identifier = NSUserInterfaceItemIdentifier("SaumWelcomeStatus")
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.open = open
        button.setAccessibilityLabel(label)
        button.image = image
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        var open: (() -> Void)?
        @objc func openPanel() { open?() }
    }
}

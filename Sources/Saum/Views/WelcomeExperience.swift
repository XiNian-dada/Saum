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

    var body: some View {
        VStack(spacing: 18) {
            Picker(state.t("welcome.choose"), selection: $model.experience) {
                ForEach(WelcomeExperience.allCases, id: \.self) { item in
                    Text(state.t(item.title)).tag(item)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.large)
            .frame(width: 412)

            Group {
                switch model.experience {
                case .monitor: monitor
                case .island: island
                case .tools: shortcuts
                }
            }
            .frame(width: 544, height: 228)
            .transition(.opacity)
            .animation(reduceMotion ? nil : SaumMotion.smooth, value: model.experience)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .onChange(of: state.prefs.notchIslandEnabled) { _, _ in model.refreshStatus(state) }
    }

    private var monitor: some View {
        VStack(spacing: 19) {
            VStack(spacing: 12) {
                Text(state.t("welcome.current")).font(.headline)
                if let image = model.statusImage {
                    ScrollView(.horizontal) {
                        WelcomeStatusButton(image: image, label: state.t("welcome.open")) { model.openPanel?() }
                            .frame(width: max(44, image.size.width + 24), height: max(36, image.size.height + 12))
                            .background(.background, in: RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous).strokeBorder(.primary.opacity(0.14), lineWidth: 1))
                            .environment(\.colorScheme, model.statusIsDark ? .dark : .light)
                            .frame(minWidth: 544)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .fixedSize(horizontal: false, vertical: true)
                    note("welcome.open")
                } else {
                    Text(state.t("welcome.wait")).foregroundStyle(.secondary)
                }
            }
            SurfaceCard(padding: 16) {
                HStack {
                    if state.prefs.menuBarDotOnly {
                        switchRow("settings.menubar.dot_only", isOn: $state.prefs.menuBarDotOnly)
                    } else {
                        Toggle(state.t("settings.menubar.cpu"), isOn: $state.prefs.showMenuBarCPU)
                        Spacer()
                        Toggle(state.t("settings.menubar.memory"), isOn: $state.prefs.showMenuBarMemory)
                        Spacer()
                        Toggle(state.t("settings.menubar.network"), isOn: $state.prefs.showMenuBarNetwork)
                    }
                }
            }
        }
    }

    @ViewBuilder private var island: some View {
        if state.hasHardwareNotchScreen {
            VStack(spacing: 19) {
                VStack(spacing: 12) {
                    Text(state.t("welcome.island.try")).font(.headline)
                    HStack(spacing: 10) {
                        sample(.nowPlaying, icon: "music.note")
                        sample(.airPodsConnect, icon: "airpodspro")
                        sample(.downloadComplete, icon: "arrow.down.circle")
                    }
                    .controlSize(.large)
                    note("welcome.preview")
                }
                SurfaceCard(padding: 16) {
                    switchRow("settings.notch.enable", isOn: $state.prefs.notchIslandEnabled)
                }
            }
        } else {
            note("settings.notch.no_hardware_notch")
        }
    }

    private func sample(_ effect: NotchPreviewEffect, icon: String) -> some View {
        Button { state.onPreviewNotchEffect?(effect) } label: {
            Label(state.t(effect.titleKey), systemImage: icon)
        }
    }

    private var shortcuts: some View {
        VStack(spacing: 10) {
            SurfaceCard(padding: 16) {
                VStack(spacing: 10) {
                    switchRow("settings.hotkeys.enable", isOn: $state.prefs.globalHotkeysEnabled)
                        .font(.headline)
                    SaumHairlineDivider()
                    Group {
                        SettingsHotkeyRow(state: state, action: .togglePopover, isOn: $state.prefs.hotkeyTogglePopover)
                        SettingsHotkeyRow(state: state, action: .captureScreenshot, isOn: $state.prefs.hotkeyCaptureScreenshot)
                        SettingsHotkeyRow(state: state, action: .toggleClipboardHistory, isOn: $state.prefs.hotkeyToggleClipboard)
                    }
                    .labeledContentStyle(WelcomeRowStyle())
                    .foregroundStyle(state.prefs.globalHotkeysEnabled ? .primary : .secondary)
                    .disabled(!state.prefs.globalHotkeysEnabled)
                }
            }
            note("welcome.tools.note")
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
            HStack {
                configuration.label
                Spacer()
                configuration.content
            }
        }
    }

    private func note(_ key: String) -> some View {
        Text(state.t(key))
            .font(.callout)
            .foregroundStyle(.secondary)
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

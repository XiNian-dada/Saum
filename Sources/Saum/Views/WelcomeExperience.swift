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
    @Environment(\.colorScheme) private var scheme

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

            VStack(spacing: 18) {
                ZStack(alignment: .top) {
                    backdrop
                    HStack(spacing: 10) {
                        Image(systemName: "apple.logo")
                        Text(state.t("app.title")).fontWeight(.semibold)
                        Spacer()
                        Image(systemName: "wifi")
                        Image(systemName: "battery.75percent")
                    }
                    .font(.callout)
                    .padding(.horizontal, 18)
                    .frame(height: 32)
                    .background(.ultraThinMaterial)
                    Color.black.frame(width: 128, height: 32)
                        .clipShape(NotchPeninsulaShape(topEarRadius: 8, bottomCornerRadius: 12))
                    preview
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, 28)
                        .id(model.experience)
                        .transition(.opacity)
                }
                .frame(height: 158)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.09), lineWidth: 0.5))
                .animation(reduceMotion ? nil : SaumMotion.smooth, value: model.experience)
                controls.frame(height: 60)
            }
        }
        .padding(.horizontal, 54)
        .onChange(of: state.prefs.notchIslandEnabled) { _, _ in model.refreshStatus(state) }
    }

    private var backdrop: some View {
        ZStack {
            LinearGradient(colors: scheme == .dark
                           ? [Color(red: 0.07, green: 0.14, blue: 0.27), Color(red: 0.25, green: 0.43, blue: 0.68)]
                           : [Color(red: 0.64, green: 0.77, blue: 0.96), Color(red: 0.86, green: 0.91, blue: 1)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Canvas { context, size in
                for layer in 0..<5 {
                    let y = CGFloat(layer) * 16
                    var curve = Path()
                    curve.move(to: CGPoint(x: 0, y: 40 + y))
                    curve.addCurve(to: CGPoint(x: size.width, y: 72 + y),
                                   control1: CGPoint(x: 160, y: 250 - y),
                                   control2: CGPoint(x: size.width - 90, y: 40 + y))
                    curve.addLine(to: CGPoint(x: size.width, y: size.height))
                    curve.addLine(to: CGPoint(x: 0, y: size.height))
                    context.fill(curve, with: .color(.white.opacity(scheme == .dark ? 0.09 : 0.22)))
                }
            }
        }
    }

    @ViewBuilder private var preview: some View {
        switch model.experience {
        case .monitor:
            HStack(spacing: 30) {
                let prefs = state.prefs
                if prefs.menuBarDotOnly || !(prefs.showMenuBarCPU || prefs.showMenuBarMemory || prefs.showMenuBarNetwork) {
                    Label(state.t("app.title"), systemImage: "waveform.path.ecg").font(.headline)
                } else {
                    if prefs.showMenuBarCPU {
                        metric("cpu", "overview.cpu", state.vitals?.cpuTotalPercent)
                    }
                    if prefs.showMenuBarMemory {
                        if prefs.showMenuBarCPU { Divider().frame(height: 36) }
                        metric("memorychip", "overview.memory", state.vitals?.memoryUsedPercent)
                    }
                    if prefs.showMenuBarNetwork {
                        if prefs.showMenuBarCPU || prefs.showMenuBarMemory { Divider().frame(height: 36) }
                        VStack(alignment: .leading, spacing: 5) {
                            Label(state.vitals.map { SaumFormat.rate($0.netRxBytesPerSec) } ?? "—", systemImage: "arrow.down")
                            Label(state.vitals.map { SaumFormat.rate($0.netTxBytesPerSec) } ?? "—", systemImage: "arrow.up")
                        }
                        .font(.headline).monospacedDigit().lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 26).padding(.vertical, 14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        case .island:
            HStack(spacing: 10) {
                ForEach([NotchPreviewEffect.nowPlaying, .airPodsConnect, .downloadComplete], id: \.rawValue) { effect in
                    Button {
                        state.onPreviewNotchEffect?(effect)
                    } label: {
                        Label(state.t(effect.titleKey), systemImage: effect == .nowPlaying ? "music.note" : effect == .airPodsConnect ? "airpodspro" : "arrow.down.circle")
                    }
                    .controlSize(.large)
                    .disabled(!state.hasHardwareNotchScreen)
                }
            }
        case .tools:
            VStack(spacing: 7) {
                ForEach([GlobalHotkeyAction.togglePopover, .captureScreenshot, .toggleClipboardHistory]) { item in
                    HStack {
                        Text(state.t(item.titleKey))
                        Spacer()
                        Text(state.prefs.effectiveHotkeyBinding(for: item).shortcutBadge)
                            .fontWeight(.medium).monospacedDigit()
                    }
                }
            }
            .frame(width: 300)
            .padding(.horizontal, 20).padding(.vertical, 11)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func metric(_ icon: String, _ key: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(state.t(key), systemImage: icon).font(.callout)
            Text(value.map { String(format: "%.1f%%", $0) } ?? "—")
                .font(.system(size: 25, weight: .medium, design: .rounded)).monospacedDigit()
        }
    }

    @ViewBuilder private var controls: some View {
        switch model.experience {
        case .monitor:
            HStack(spacing: 22) {
                Toggle(state.t("settings.menubar.cpu"), isOn: $state.prefs.showMenuBarCPU)
                Toggle(state.t("settings.menubar.memory"), isOn: $state.prefs.showMenuBarMemory)
                Toggle(state.t("settings.menubar.network"), isOn: $state.prefs.showMenuBarNetwork)
            }.toggleStyle(.switch).controlSize(.small).disabled(state.prefs.menuBarDotOnly)
        case .island:
            if state.hasHardwareNotchScreen {
                VStack(spacing: 6) {
                    Toggle(state.t("settings.notch.enable"), isOn: $state.prefs.notchIslandEnabled).toggleStyle(.switch)
                    Text(state.t("welcome.preview")).foregroundStyle(.secondary).font(.callout)
                }
            } else {
                Text(state.t("settings.notch.no_hardware_notch")).foregroundStyle(.secondary)
            }
        case .tools:
            VStack(spacing: 6) {
                Toggle(state.t("settings.hotkeys.enable"), isOn: $state.prefs.globalHotkeysEnabled).toggleStyle(.switch)
                Text(state.t("welcome.tools.note")).foregroundStyle(.secondary).font(.callout)
            }
        }
    }
}

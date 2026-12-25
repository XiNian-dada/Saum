import SwiftUI
import SaumCore

extension NotchRailTool {
    var symbol: String {
        switch self {
        case .mirror: "person.crop.rectangle"
        case .screenshot: "camera.viewfinder"
        case .shelf: "tray.and.arrow.down"
        case .keepAwake: "cup.and.saucer"
        case .timer: "timer"
        case .cleaning: "sparkles"
        }
    }

    var titleKey: String {
        switch self {
        case .mirror: "notch.mirror.open_help"
        case .screenshot: "menu.capture_screenshot"
        case .shelf: "notch.drop.title"
        case .keepAwake: "keep_awake.title"
        case .timer: "notch.timer.title"
        case .cleaning: "cleaning.title"
        }
    }
}

struct SettingsNotchToolsView: View {
    let state: AppState

    var body: some View {
        let tools = state.prefs.notchPinnedTools
        LabeledContent(state.t("settings.notch.pinned_tools")) {
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { slot in
                    let selected = tools.indices.contains(slot) ? tools[slot] : nil
                    let title = state.t(selected?.titleKey ?? "settings.notch.add_tool")
                    Menu {
                        ForEach(NotchRailTool.allCases, id: \.self) { tool in
                            Button {
                                var next = tools
                                if let index = next.firstIndex(of: tool) {
                                    guard next.indices.contains(slot) else { return }
                                    next.swapAt(index, slot)
                                } else if next.indices.contains(slot) {
                                    next[slot] = tool
                                } else {
                                    next.append(tool)
                                }
                                state.prefs.notchPinnedTools = next
                            } label: {
                                Label(state.t(tool.titleKey), systemImage: tool == selected ? "checkmark" : tool.symbol)
                            }
                            .accessibilityAddTraits(tool == selected ? .isSelected : [])
                            .disabled(selected == nil && tools.contains(tool))
                        }
                        if tools.count == 4 {
                            Divider()
                            Button(state.t("settings.notch.unpin_tool")) { state.prefs.notchPinnedTools.remove(at: slot) }
                        }
                    } label: {
                        Image(systemName: selected?.symbol ?? "plus")
                            .font(.body.weight(selected == nil ? .semibold : .medium))
                            .foregroundStyle(selected == nil ? Color.accentColor : Color.primary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .fixedSize()
                    .accessibilityLabel(title)
                    .help(title)
                }
            }
        }
    }
}

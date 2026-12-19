import AppKit
import SwiftUI
import SaumCore

private struct SettingsHighlight: EnvironmentKey {
    static let defaultValue: String? = nil
}

private extension EnvironmentValues {
    var settingsHighlight: String? {
        get { self[SettingsHighlight.self] }
        set { self[SettingsHighlight.self] = newValue }
    }
}

private struct SettingsTarget: ViewModifier {
    @Environment(\.settingsHighlight) private var highlight
    let key: String

    func body(content: Content) -> some View {
        content.background {
            if highlight == key {
                RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .fill(Color.accentColor.opacity(0.13))
                    .padding(-4)
                    .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    func settingsAnchor(_ key: String) -> some View {
        modifier(SettingsTarget(key: key)).id(key)
    }
}

@MainActor
private struct SettingsMatch: Identifiable {
    let section: AppState.SettingsSection
    nonisolated let id: String
    let keywords: String

    init(_ section: AppState.SettingsSection, _ key: String, _ aliases: String = "", labels: [String] = []) {
        self.section = section
        id = key
        let keys = [SettingsWindowController.titleKey(for: section), key] + labels
        let titles = keys.flatMap { [L10n.string($0, language: .zhHans), L10n.string($0, language: .en)] }
        keywords = (titles + [aliases]).joined(separator: " ").lowercased()
    }

    static let entries: [SettingsMatch] = [
        .init(.general, "settings.language", "中文 english"),
        .init(.general, "settings.launch_at_login", "自启 开机启动 startup"),
        .init(.general, "settings.haptic_feedback", "触控板 震动 trackpad"),
        .init(.general, "settings.section.updates", "版本 测试版 beta version"),
        .init(.general, "cleaning.title", "锁键盘 keyboard"),
        .init(.general, "settings.section.profiles", "风扇 fan", labels: SystemProfile.allCases.map(\.titleKey)),
        .init(.general, "settings.section.hotkeys", "热键 hotkeys screenshot", labels: GlobalHotkeyAction.allCases.map(\.titleKey)),
        .init(.monitoring, "settings.section.alerts", "阈值 忽略 暂缓 threshold mute", labels: ["settings.notifications", "settings.runaway_threshold", "settings.disk_write_threshold"]),
        .init(.monitoring, "settings.section.energy", "耗电 battery"),
        .init(.monitoring, "settings.section.tabs", "进程 风扇 电池 自启 端口 缓存 process fan battery startup port cache"),
        .init(.monitoring, "settings.section.overview", "折线 趋势 CPU 内存 磁盘 电池 网络 风扇 sparkline memory disk battery network fans"),
        .init(.menuBar, "settings.section.menubar", "顶栏", labels: MenuBarMetric.allCases.map(\.titleKey) + ["settings.menubar.dot_only"]),
        .init(.menuBar, "settings.section.shelf", "顶栏 让位 扩展 隐藏 权限 shelf bartender overflow permissions"),
        .init(.appearance, "settings.appearance.preview", "顶栏", labels: ["settings.appearance.icons"]),
        .init(.appearance, "settings.appearance.reset"),
        .init(.notch, "settings.notch.section.core", "刘海 日历 日程 文件 暂存 计时 calendar timer drop shelf", labels: ["settings.notch.enable", "settings.notch.hover_expand"]),
        .init(.notch, "scene.title", "静默 全屏 专注 隐私 共享 会议 外接 quiet fullscreen focus privacy meeting sharing external"),
        .init(.notch, "settings.notch.pinned_tools", "工具栏 toolbar"),
        .init(.notch, "settings.notch.group.peripherals", "耳机 蓝牙 显示器 键盘 鼠标 airpods bluetooth usb headphones display"),
        .init(.notch, "settings.notch.group.system_hud", "下载 音量 亮度 专注 充电 电池 隐私 网络 download volume brightness focus charge battery privacy network"),
        .init(.notch, "settings.notch.section.music", "封面 播放 artwork playing spotify"),
        .init(.notch, "settings.notch.section.weather", "城市 定位 location city"),
        .init(.notch, "settings.notch.section.notifications", "权限 辅助功能 隐私 permissions accessibility privacy"),
        .init(.notch, "settings.notch.preview_menu", "动效 animation"),
        .init(.clipboard, "settings.clipboard.enable", "粘贴板", labels: ["settings.clipboard.max_items", "settings.clipboard.store_images", "settings.clipboard.auto_paste"]),
        .init(.clipboard, "settings.clipboard.section.privacy", labels: ["settings.clipboard.ignore_concealed", "settings.clipboard.excluded_apps"]),
        .init(.clipboard, "settings.clipboard.section.storage", labels: ["settings.clipboard.clear_all", "settings.clipboard.clear_unpinned"])
    ]

    func needsIsland(_ state: AppState) -> Bool {
        section == .notch && !state.prefs.notchIslandEnabled && id != "settings.notch.section.core" && id != "settings.notch.preview_menu"
    }
}

struct SearchableSettings<Content: View>: View {
    let state: AppState
    let registerSearch: (NSSearchField) -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var selected = 0
    @State private var destination: String?

    var body: some View {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        let searching = !words.isEmpty
        let results = searching ? SettingsMatch.entries.filter { result in words.allSatisfy { result.keywords.contains($0) } } : []
        VStack(spacing: 0) {
            SettingsSearchField(query: $query, placeholder: state.t("settings.search.placeholder"), register: registerSearch) { offset in
                guard results.indices.contains(selected) else { return }
                if offset == 0 {
                    navigate(to: results[selected])
                } else {
                    selected = min(max(0, selected + offset), results.count - 1)
                }
            }
            .frame(height: 26)
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 8)

            SaumHairlineDivider()

            ScrollViewReader { proxy in
                content()
                    .environment(\.settingsHighlight, destination)
                    .opacity(searching ? 0 : 1)
                    .accessibilityHidden(searching)
                    .disabled(searching)
                    .task(id: destination) {
                        guard let destination else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo(destination, anchor: .center)
                        try? await Task.sleep(for: .milliseconds(1450))
                        guard !Task.isCancelled else { return }
                        withAnimation(reduceMotion ? nil : SaumMotion.gentle) { self.destination = nil }
                    }
            }
            .overlay {
                if searching {
                    if results.isEmpty {
                        ContentUnavailableView(state.t("settings.search.empty"), systemImage: "magnifyingglass")
                    } else {
                        resultList(results)
                    }
                }
            }
        }
        .onChange(of: query) { _, text in
            selected = 0
            if !text.isEmpty { destination = nil }
        }
        .onChange(of: state.selectedSettingsSection) { _, _ in query = "" }
    }

    private func navigate(to result: SettingsMatch) {
        query = ""
        state.selectedSettingsSection = result.section
        destination = result.needsIsland(state) ? "settings.notch.section.core" : result.id
    }

    private func resultList(_ results: [SettingsMatch]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                        Button { navigate(to: result) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: SettingsWindowController.symbolName(for: result.section))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20)
                                Text(state.t(result.id))
                                Spacer()
                                Text(state.t(result.needsIsland(state) ? "settings.search.enable_notch" : SettingsWindowController.titleKey(for: result.section)))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .padding(10)
                            .background(Color.accentColor.opacity(index == selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: SaumRadius.row))
                            .interactiveRow()
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(index == selected ? .isSelected : [])
                        .id(index)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .onChange(of: selected) { _, index in proxy.scrollTo(index) }
            .onChange(of: query) { _, _ in proxy.scrollTo(0, anchor: .top) }
        }
    }
}

private struct SettingsSearchField: NSViewRepresentable {
    @Binding var query: String
    let placeholder: String
    let register: (NSSearchField) -> Void
    let select: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.recentsAutosaveName = nil
        field.setAccessibilityIdentifier("settings.search")
        register(field)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        if field.stringValue != query { field.stringValue = query }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SettingsSearchField

        init(_ parent: SettingsSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !parent.query.isEmpty, !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveUp(_:)): parent.select(-1)
            case #selector(NSResponder.moveDown(_:)): parent.select(1)
            case #selector(NSResponder.insertNewline(_:)): parent.select(0)
            case #selector(NSResponder.cancelOperation(_:)): parent.query = ""
            default: return false
            }
            return true
        }
    }
}

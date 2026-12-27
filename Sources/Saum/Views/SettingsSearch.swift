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

private struct SettingsSearchFocus: EnvironmentKey {
    static var defaultValue: FocusState<String?>.Binding { FocusState<String?>().projectedValue }
}

private struct SettingsSearchGeneration: EnvironmentKey {
    static let defaultValue = 0
}

private struct SettingsSearchAnchor: PreferenceKey {
    struct Marker: Equatable, Sendable {
        let destination: String
        let generation: Int
    }

    static let defaultValue: Marker? = nil

    static func reduce(value: inout Marker?, nextValue: () -> Marker?) {
        if let next = nextValue() { value = next }
    }
}

private extension EnvironmentValues {
    var settingsSearchFocus: FocusState<String?>.Binding {
        get { self[SettingsSearchFocus.self] }
        set { self[SettingsSearchFocus.self] = newValue }
    }

    var settingsSearchGeneration: Int {
        get { self[SettingsSearchGeneration.self] }
        set { self[SettingsSearchGeneration.self] = newValue }
    }
}

private struct SettingsSearchFocusModifier: ViewModifier {
    @Environment(\.settingsSearchFocus) private var focus
    let id: String?

    func body(content: Content) -> some View {
        content.focused(focus, equals: id)
    }
}

private struct SettingsSelectionBackground: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
        shape.fill(Color.accentColor.opacity(0.13))
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(.primary, lineWidth: SaumStroke.increased)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct SettingsTarget: ViewModifier {
    @Environment(\.settingsHighlight) private var highlight
    @Environment(\.settingsSearchGeneration) private var generation
    let key: String

    func body(content: Content) -> some View {
        content.background {
            if highlight == key {
                SettingsSelectionBackground().padding(-SaumSpace.xs)
            }
        }
        .preference(key: SettingsSearchAnchor.self, value: highlight == key ? .init(destination: key, generation: generation) : nil)
    }
}

extension View {
    func settingsAnchor(_ key: String) -> some View {
        modifier(SettingsTarget(key: key))
            .settingsSearchFocus(key)
            .id(key)
    }

    func settingsSearchFocus(_ id: String?) -> some View {
        modifier(SettingsSearchFocusModifier(id: id))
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
        .init(.general, "settings.general.onboarding", labels: ["settings.general.replay_onboarding"]),
        .init(.general, "settings.section.permissions", "权限 隐私 授权 permission privacy fda accessibility screen calendar location"),
        .init(.general, "settings.section.updates", "版本 version"),
        .init(.general, "settings.updates.check_now"),
        .init(.general, "settings.updates.channel", "测试版 beta"),
        .init(.general, "settings.updates.auto_check"),
        .init(.general, "cleaning.title", "锁键盘 keyboard"),
        .init(.general, "settings.section.profiles", "风扇 fan"),
        .init(.general, "settings.section.hotkeys", "热键 hotkeys"),
        .init(.general, "settings.hotkeys.enable"),
        .init(.notch, "settings.notch.section.core", "刘海"),
        .init(.notch, "settings.notch.section.tools"),
        .init(.notch, "settings.notch.section.agenda", "日程 计时 calendar timer"),
        .init(.notch, "settings.notch.enable"),
        .init(.notch, "settings.notch.hover_expand"),
        .init(.notch, "scene.title", "静默 全屏 专注 隐私 共享 会议 外接 quiet fullscreen focus privacy meeting sharing external"),
        .init(.notch, "settings.notch.drop_shelf", "暂存 drop shelf"),
        .init(.notch, "settings.notch.system_pulse"),
        .init(.notch, "settings.notch.pinned_tools", "工具栏 toolbar", labels: ["settings.notch.add_tool", "settings.notch.unpin_tool"]),
        .init(.notch, "settings.notch.calendar", "日程 calendar"),
        .init(.notch, "settings.notch.countdown_hints"),
        .init(.notch, "settings.notch.group.peripherals", "外设 peripherals"),
        .init(.notch, "settings.notch.audio", "耳机 headphones"),
        .init(.notch, "settings.notch.bluetooth_hid", "蓝牙 键盘 鼠标 bluetooth"),
        .init(.notch, "settings.notch.usb", "U盘 usb"),
        .init(.notch, "settings.notch.displays", "显示器 display"),
        .init(.notch, "settings.notch.airpods_case_open"),
        .init(.notch, "settings.notch.airpods_custom_assets"),
        .init(.notch, "settings.notch.airpods_assets_folder"),
        .init(.notch, "settings.notch.group.system_hud", "系统提示 hud"),
        .init(.notch, "settings.notch.downloads", "download"),
        .init(.notch, "settings.notch.volume_hud", "音量 volume hud"),
        .init(.notch, "settings.notch.brightness_hud", "亮度 brightness hud"),
        .init(.notch, "settings.notch.focus_prompts", "focus"),
        .init(.notch, "settings.notch.battery_milestones", "充电 charge"),
        .init(.notch, "settings.notch.privacy_indicators", "摄像头 麦克风 camera microphone"),
        .init(.notch, "settings.notch.network_status", "网络 network wifi"),
        .init(.notch, "settings.notch.timer_presets", "timer"),
        .init(.notch, "settings.notch.artwork", "封面 artwork"),
        .init(.notch, "settings.notch.lyrics"),
        .init(.notch, "settings.notch.collapsed_lyrics"),
        .init(.notch, "settings.notch.desktop_music"),
        .init(.notch, "settings.notch.section.music", "播放 spotify", labels: ["settings.notch.now_playing"]),
        .init(.notch, "settings.notch.section.weather", labels: ["settings.notch.weather"]),
        .init(.notch, "settings.notch.weather.cadence", "天气频率 weather"),
        .init(.notch, "settings.notch.weather.location_mode", "城市 定位 location city"),
        .init(.notch, "settings.notch.weather.mode.manual", labels: ["settings.notch.weather.city_placeholder"]),
        .init(.notch, "settings.notch.weather.perm.title", labels: ["settings.notch.weather.mode.automatic"]),
        .init(.notch, "settings.notch.weather.change_alerts"),
        .init(.notch, "settings.notch.section.notifications", "权限 辅助功能 permissions accessibility", labels: ["settings.notch.notifications"]),
        .init(.notch, "settings.notch.notif.other_devices", "iPhone"),
        .init(.notch, "settings.notch.notif.mute_focus"),
        .init(.notch, "settings.notch.notif.hide_preview"),
        .init(.notch, "settings.notch.notif.privacy_mode", "隐私 privacy"),
        .init(.notch, "settings.notch.perm.calendar", labels: ["settings.notch.section.permissions"]),
        .init(.notch, "settings.notch.perm.focus_detail", labels: ["settings.notch.section.permissions"]),
        .init(.notch, "settings.notch.perm.notif_ax", labels: ["settings.notch.section.permissions"]),
        .init(.notch, "settings.notch.perm.notif_db", labels: ["settings.notch.section.permissions"]),
        .init(.notch, "settings.notch.preview_menu", "动效 animation"),
        .init(.monitoring, "settings.section.alerts", "阈值 threshold"),
        .init(.monitoring, "settings.section.suppressed_alerts", "忽略 暂缓 mute"),
        .init(.monitoring, "settings.notifications"),
        .init(.monitoring, "settings.runaway_threshold"),
        .init(.monitoring, "settings.disk_write_threshold"),
        .init(.monitoring, "settings.section.energy", "耗电 battery"),
        .init(.monitoring, "settings.energy_threshold"),
        .init(.monitoring, "settings.energy_include_system"),
        .init(.monitoring, "settings.section.tabs"),
        .init(.monitoring, "settings.tabs.processes"),
        .init(.monitoring, "settings.tabs.battery"),
        .init(.monitoring, "settings.tabs.fans"),
        .init(.monitoring, "settings.tabs.startup"),
        .init(.monitoring, "settings.tabs.ports"),
        .init(.monitoring, "settings.overview.caches"),
        .init(.monitoring, "settings.section.overview"),
        .init(.monitoring, "settings.overview.cpu"),
        .init(.monitoring, "settings.overview.memory"),
        .init(.monitoring, "settings.overview.disk"),
        .init(.monitoring, "settings.overview.battery"),
        .init(.monitoring, "settings.overview.trusted_devices", "iPhone iPad USB 健康度 循环次数 cycles health"),
        .init(.monitoring, "settings.overview.net_fans"),
        .init(.monitoring, "settings.overview.top_groups"),
        .init(.monitoring, "settings.overview.sparklines", "折线 趋势 sparkline"),
        .init(.menuBar, "settings.section.menubar", "顶栏"),
        .init(.menuBar, "settings.menubar.dot_only"),
        .init(.menuBar, "settings.section.shelf", "顶栏 让位 扩展 隐藏 shelf bartender overflow", labels: ["settings.shelf.mode.yield", "settings.shelf.mode.bartender"]),
        .init(.menuBar, "settings.shelf.auto_hide"),
        .init(.menuBar, "settings.shelf.auto_restore"),
        .init(.menuBar, "settings.shelf.layout_style", labels: ["settings.shelf.style.append", "settings.shelf.style.clean"]),
        .init(.menuBar, "settings.shelf.hide_barrier"),
        .init(.menuBar, "settings.shelf.subsection.permissions", labels: ["settings.shelf.refresh_perms"]),
        .init(.menuBar, "settings.shelf.perm.screen"),
        .init(.menuBar, "settings.shelf.perm.accessibility"),
        .init(.menuBar, "settings.shelf.advanced", labels: ["settings.shelf.auto_fit", "settings.shelf.preview_bar", "settings.shelf.test_yield"]),
        .init(.appearance, "settings.appearance.preview", "顶栏"),
        .init(.appearance, "settings.appearance.icons", "顶栏"),
        .init(.appearance, "settings.appearance.reset"),
        .init(.clipboard, "settings.clipboard.enable", "粘贴板"),
        .init(.clipboard, "settings.clipboard.max_items"),
        .init(.clipboard, "settings.clipboard.store_images"),
        .init(.clipboard, "settings.clipboard.auto_paste"),
        .init(.clipboard, "settings.clipboard.section.privacy"),
        .init(.clipboard, "settings.clipboard.ignore_concealed"),
        .init(.clipboard, "settings.clipboard.excluded_apps", labels: ["settings.clipboard.choose_app"]),
        .init(.clipboard, "settings.clipboard.section.storage"),
        .init(.clipboard, "settings.clipboard.open_panel"),
        .init(.clipboard, "settings.clipboard.clear_all"),
        .init(.clipboard, "settings.clipboard.clear_unpinned")
    ] + SystemProfile.allCases.map { SettingsMatch(.general, $0.titleKey) }
        + GlobalHotkeyAction.allCases.map { SettingsMatch(.general, $0.titleKey, "快捷键 hotkey") }
        + MenuBarMetric.allCases.map { SettingsMatch(.menuBar, $0.titleKey, "顶栏") }

    // The grouped Form scrolls to a row. Highlight the individual action inside it.
    static func rowID(for destination: String) -> String {
        switch destination {
        case "settings.appearance.reset": "settings.appearance.icons"
        case "settings.clipboard.clear_all", "settings.clipboard.clear_unpinned": SettingsClipboardSection.clearActionsID
        default: destination
        }
    }

    func prerequisite(_ state: AppState) -> String? {
        let prefs = state.prefs
        if section == .notch, !prefs.notchIslandEnabled,
           !["settings.notch.enable", "settings.notch.section.core", "settings.notch.preview_menu"].contains(id) {
            return "settings.notch.enable"
        }
        if id.hasPrefix("settings.hotkeys."), id != "settings.hotkeys.enable", !prefs.globalHotkeysEnabled { return "settings.hotkeys.enable" }
        if id.hasPrefix("settings.menubar."), id != "settings.menubar.dot_only", prefs.menuBarDotOnly { return "settings.menubar.dot_only" }
        if id.hasPrefix("settings.shelf."), prefs.menuBarShelfMode == .off { return "settings.section.shelf" }
        if id.hasPrefix("settings.notch.weather."), !prefs.notchShowWeatherGreeting { return "settings.notch.section.weather" }
        if id == "settings.notch.notif.hide_preview", prefs.notchNotificationPrivacyMode { return "settings.notch.notif.privacy_mode" }
        if id.hasPrefix("settings.notch.notif."), prefs.notchNotificationMode == .off { return "settings.notch.section.notifications" }
        switch id {
        case "settings.shelf.auto_hide", "settings.shelf.subsection.permissions", "settings.shelf.perm.screen", "settings.shelf.perm.accessibility":
            return prefs.menuBarShelfMode == .bartenderBar ? nil : "settings.section.shelf"
        case "settings.shelf.auto_restore" where prefs.menuBarShelfMode != .yieldSpace:
            return "settings.section.shelf"
        case "settings.shelf.hide_barrier" where prefs.menuBarLayoutStyle == .cleanMinimal:
            return "settings.shelf.layout_style"
        case "settings.notch.weather.mode.manual" where prefs.weatherLocationMode != .manual:
            return "settings.notch.weather.location_mode"
        case "settings.notch.weather.perm.title" where prefs.weatherLocationMode != .automatic:
            return "settings.notch.weather.location_mode"
        case "settings.notch.perm.calendar" where !prefs.notchShowCalendar:
            return "settings.notch.calendar"
        case "settings.notch.perm.focus_detail" where !prefs.notchShowFocusPrompts:
            return "settings.notch.focus_prompts"
        case "settings.notch.perm.notif_ax" where prefs.notchNotificationMode != .accessibilityBanner:
            return "settings.notch.section.notifications"
        case "settings.notch.perm.notif_db" where prefs.notchNotificationMode != .notificationDatabase:
            return "settings.notch.section.notifications"
        case "settings.notch.artwork", "settings.notch.lyrics", "settings.notch.collapsed_lyrics", "settings.notch.desktop_music":
            return prefs.notchShowNowPlaying ? nil : "settings.notch.section.music"
        case "settings.notch.airpods_custom_assets", "settings.notch.airpods_assets_folder":
            if !prefs.notchAirPodsCaseOpenPopup { return "settings.notch.airpods_case_open" }
            if id == "settings.notch.airpods_assets_folder", !prefs.notchAirPodsUseCustomAssets { return "settings.notch.airpods_custom_assets" }
        case "settings.notch.notif.other_devices" where prefs.notchNotificationMode == .saumOnly:
            return "settings.notch.section.notifications"
        case "settings.overview.caches" where !prefs.showPortsTab:
            return "settings.tabs.ports"
        default:
            break
        }
        return nil
    }

}

struct SearchableSettings<Content: View>: View {
    let state: AppState
    let registerSearch: (NSSearchField) -> Void
    let restoreScroll: () -> Void
    let prepareDisclosure: (String) -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var selected = 0
    @State private var target: SettingsMatch?
    @FocusState private var focusedDestination: String?
    @State private var searchGeneration = 0
    @State private var readyAnchor: SettingsSearchAnchor.Marker?

    var body: some View {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        let searching = !words.isEmpty
        let results = searching ? SettingsMatch.entries.filter { result in
            if result.id == "settings.section.suppressed_alerts", state.totalSavedSuppressionRulesCount == 0 { return false }
            return words.allSatisfy { result.keywords.contains($0) }
        } : []
        let active = target?.section == state.selectedSettingsSection ? target : nil
        let prerequisite = active?.prerequisite(state)
        let destination = prerequisite ?? active?.id
        VStack(spacing: 0) {
            SettingsSearchField(
                query: Binding(get: { query }, set: { updateQuery($0) }),
                placeholder: state.t("settings.search.placeholder"),
                register: registerSearch,
                cancel: cancelSearch
            ) { offset in
                guard results.indices.contains(selected) else { return }
                if offset == 0 {
                    navigate(to: results[selected])
                } else {
                    selected = min(max(0, selected + offset), results.count - 1)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, SaumSpace.md)

            Divider()

            if let active, let prerequisite {
                HStack {
                    Text(state.f("settings.search.require_fmt", state.t(active.id), state.t(prerequisite)))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(state.t("common.cancel"), action: cancelNavigation)
                        .buttonStyle(.link)
                }
                .font(.subheadline)
                .padding(.horizontal, 20)
                .padding(.top, SaumSpace.md)
                .transition(reduceMotion ? .opacity : .appleReveal)
            }

            ScrollViewReader { proxy in
                content()
                    .environment(\.settingsHighlight, destination)
                    .environment(\.settingsSearchFocus, $focusedDestination)
                    .environment(\.settingsSearchGeneration, searchGeneration)
                    .opacity(searching ? 0 : 1)
                    .accessibilityHidden(searching)
                    .disabled(searching)
                    .onPreferenceChange(SettingsSearchAnchor.self) { readyAnchor = $0 }
                    .task(id: state.selectedSettingsSection) {
                        await Task.yield()
                        guard !Task.isCancelled, target?.section != state.selectedSettingsSection else { return }
                        restoreScroll()
                    }
                    .task(id: searchGeneration) {
                        guard let destination else { return }
                        let request = searchGeneration
                        let anchor = SettingsSearchAnchor.Marker(destination: destination, generation: request)
                        for _ in 0..<24 {
                            guard !Task.isCancelled, request == searchGeneration,
                                  target?.section == state.selectedSettingsSection else { return }
                            if readyAnchor == anchor { break }
                            try? await Task.sleep(for: .milliseconds(16))
                        }
                        guard !Task.isCancelled, request == searchGeneration,
                              target?.section == state.selectedSettingsSection, readyAnchor == anchor else { return }
                        proxy.scrollTo(SettingsMatch.rowID(for: destination), anchor: .center)
                        await Task.yield()
                        guard !Task.isCancelled, request == searchGeneration,
                              target?.section == state.selectedSettingsSection, readyAnchor == anchor else { return }
                        focusedDestination = destination
                        guard prerequisite == nil else { return }
                        try? await Task.sleep(for: .milliseconds(1450))
                        guard !Task.isCancelled, request == searchGeneration else { return }
                        withAnimation(SaumMotion.adaptive(SaumMotion.gentle, reduceMotion: reduceMotion)) { target = nil }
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
        .animation(SaumMotion.adaptive(SaumMotion.smooth, reduceMotion: reduceMotion), value: prerequisite != nil)
        .onChange(of: query) { _, _ in selected = 0 }
        .onChange(of: state.selectedSettingsSection) { _, section in
            query = ""
            if let target, target.section != section { cancelNavigation() }
        }
    }

    private func updateQuery(_ text: String) {
        guard query != text else { return }
        query = text
        cancelNavigation()
    }

    private func cancelSearch() -> Bool {
        guard !query.isEmpty || target != nil else { return false }
        query = ""
        cancelNavigation()
        return true
    }

    private func cancelNavigation() {
        searchGeneration &+= 1
        target = nil
        focusedDestination = nil
    }

    private func navigate(to result: SettingsMatch) {
        let destination = result.prerequisite(state) ?? result.id
        prepareDisclosure(destination)
        searchGeneration &+= 1
        focusedDestination = nil
        query = ""
        target = result
        state.selectedSettingsSection = result.section
    }

    private func resultList(_ results: [SettingsMatch]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                        Button { navigate(to: result) } label: {
                            HStack(alignment: .center, spacing: 10) {
                                Image(systemName: SettingsWindowController.symbolName(for: result.section))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20)
                                    .accessibilityHidden(true)
                                Text(state.t(result.id))
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .layoutPriority(1)
                                Spacer(minLength: 8)
                                Text(state.t(result.prerequisite(state) == "settings.notch.enable" ? "settings.search.enable_notch" : SettingsWindowController.titleKey(for: result.section)))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, SaumSpace.md)
                            .frame(minHeight: 34)
                            .background {
                                if index == selected { SettingsSelectionBackground() }
                            }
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
    let cancel: () -> Bool
    let select: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.recentsAutosaveName = nil
        field.setAccessibilityIdentifier("settings.search")
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        register(field)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        if field.stringValue != query { field.stringValue = query }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSearchField, context: Context) -> CGSize? {
        let fitting = nsView.fittingSize
        let width = proposal.width ?? max(fitting.width, 160)
        let height = max(26, ceil(fitting.height))
        return CGSize(width: width, height: height)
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
            guard !textView.hasMarkedText() else { return false }
            if command == #selector(NSResponder.cancelOperation(_:)) { return parent.cancel() }
            guard !parent.query.isEmpty else { return false }
            switch command {
            case #selector(NSResponder.moveUp(_:)): parent.select(-1)
            case #selector(NSResponder.moveDown(_:)): parent.select(1)
            case #selector(NSResponder.insertNewline(_:)): parent.select(0)
            default: return false
            }
            return true
        }
    }
}

import AppKit
import QuartzCore
import SwiftUI
import SaumCore

@MainActor
private final class SettingsShortcutWindow: NSWindow {
    var selectSection: ((Int) -> Void)?
    weak var searchField: NSSearchField?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let recorder = firstResponder as? ShortcutRecorderButton, recorder.recording {
            return recorder.performKeyEquivalent(with: event)
        }
        if event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command,
           event.charactersIgnoringModifiers == "f", let searchField {
            searchField.selectText(nil)
            return true
        }
        if event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command,
           let characters = event.charactersIgnoringModifiers, let index = Int(characters), (1...6).contains(index) {
            selectSection?(index - 1)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Standalone native macOS Preferences window controller (`NSToolbarPreference` + `Form(.grouped)`),
/// keeping all Settings views lazily mounted and completely tearing down on close.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private static let sectionToolbarIdentifiers: [AppState.SettingsSection: NSToolbarItem.Identifier] = [
        .general: NSToolbarItem.Identifier("settings.general"),
        .monitoring: NSToolbarItem.Identifier("settings.monitoring"),
        .menuBar: NSToolbarItem.Identifier("settings.menuBar"),
        .appearance: NSToolbarItem.Identifier("settings.appearance"),
        .notch: NSToolbarItem.Identifier("settings.notch"),
        .clipboard: NSToolbarItem.Identifier("settings.clipboard")
    ]

    private let appState: AppState
    private var window: NSWindow?
    private var toolbar: NSToolbar?
    private var displayedSection: AppState.SettingsSection?
    private var scrollOffsets: [AppState.SettingsSection: CGFloat] = [:]
    private var isTearingDown = false
    var onClose: (() -> Void)?

    var isWindowAlive: Bool { window != nil }
    var windowForBench: NSWindow? { window }

    init(appState: AppState) {
        self.appState = appState
        super.init()
    }

    func show(activateApp: Bool = true) {
        if let existing = window {
            syncSelectedSection(appState.selectedSettingsSection)
            refreshLocalizedTitles()
            existing.deminiaturize(nil)
            if activateApp {
                NSApp.activate(ignoringOtherApps: true)
                existing.makeKeyAndOrderFront(nil)
            } else {
                existing.orderFront(nil)
            }
            appState.onRefreshOverflowPermissions?()
            appState.onRefreshNotchStatus?()
            return
        }

        let contentSize = NSSize(width: 560, height: 600)
        let win = SettingsShortcutWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.toolbarStyle = .preference
        win.isReleasedWhenClosed = false
        win.setAccessibilityIdentifier("SaumSettingsWindow")
        win.delegate = self
        win.selectSection = { [weak self] index in
            guard let self else { return }
            let section = Self.orderedSections[index]
            self.appState.selectedSettingsSection = section
            self.syncSelectedSection(section)
        }

        let tb = NSToolbar(identifier: NSToolbar.Identifier("SaumSettingsToolbar"))
        tb.delegate = self
        tb.allowsUserCustomization = false
        tb.autosavesConfiguration = false
        tb.displayMode = .iconAndLabel
        tb.selectedItemIdentifier = Self.itemIdentifier(for: appState.selectedSettingsSection)
        win.toolbar = tb

        displayedSection = appState.selectedSettingsSection
        let vc = NSHostingController(rootView: SettingsView(state: appState, registerSearch: { [weak win] field in
            win?.searchField = field
        }, restoreScroll: { [weak self] in
            self?.restoreFormScroll()
        }))
        win.contentViewController = vc
        win.setContentSize(contentSize)
        win.title = appState.t(Self.titleKey(for: appState.selectedSettingsSection))
        win.center()

        self.toolbar = tb
        self.window = win

        appState.onRefreshOverflowPermissions?()
        appState.onRefreshNotchStatus?()

        if activateApp {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
        } else {
            win.orderFront(nil)
        }
    }

    func syncSelectedSection(_ section: AppState.SettingsSection) {
        if let previous = displayedSection, previous != section {
            if let scroll = formScrollView(in: window?.contentView), let document = scroll.documentView {
                let visible = scroll.documentVisibleRect
                scrollOffsets[previous] = document.isFlipped ? visible.minY : document.bounds.maxY - visible.maxY
            }
            displayedSection = section
        }
        toolbar?.selectedItemIdentifier = Self.itemIdentifier(for: section)
        window?.title = appState.t(Self.titleKey(for: section))
    }

    private func formScrollView(in view: NSView?) -> NSScrollView? {
        guard let view, !view.isHidden, !(view is NSSearchField) else { return nil }
        if let scroll = view as? NSScrollView, scroll.documentView != nil { return scroll }
        for child in view.subviews {
            if let scroll = formScrollView(in: child) { return scroll }
        }
        return nil
    }

    private func restoreFormScroll() {
        window?.layoutIfNeeded()
        guard let section = displayedSection, let scroll = formScrollView(in: window?.contentView), let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let limit = max(0, document.bounds.height - clip.bounds.height)
        let offset = min(limit, max(0, scrollOffsets[section] ?? 0))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: document.isFlipped ? offset : limit - offset))
        scroll.reflectScrolledClipView(clip)
    }

    func refreshLocalizedTitles() {
        window?.title = appState.t(Self.titleKey(for: appState.selectedSettingsSection))
        guard let items = toolbar?.items else { return }
        for item in items {
            if let section = Self.section(for: item.itemIdentifier) {
                let localized = appState.t(Self.titleKey(for: section))
                item.label = localized
                item.paletteLabel = localized
            }
        }
    }

    func close() {
        tearDownWindow(orderOut: true)
    }

    func windowWillClose(_ notification: Notification) {
        tearDownWindow(orderOut: false)
    }

    private func tearDownWindow(orderOut: Bool) {
        guard !isTearingDown else { return }
        isTearingDown = true
        defer { isTearingDown = false }

        if let win = window {
            win.delegate = nil
            if orderOut {
                win.orderOut(nil)
            }
            win.toolbar = nil
            win.contentViewController = nil
            window = nil
        }
        toolbar?.delegate = nil
        toolbar = nil
        displayedSection = nil
        scrollOffsets.removeAll()
        ReleaseFlowerEmblemView.clearCache()
        CATransaction.flush()
        onClose?()
        if appState.showSettings {
            appState.showSettings = false
        }
    }

    // MARK: - NSToolbarDelegate

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.orderedIdentifiers
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.orderedIdentifiers
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.orderedIdentifiers
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let section = Self.section(for: itemIdentifier) else { return nil }
        let title = appState.t(Self.titleKey(for: section))
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = title
        item.paletteLabel = title
        item.image = NSImage(systemSymbolName: Self.symbolName(for: section), accessibilityDescription: title)
        item.target = self
        item.action = #selector(selectToolbarSection(_:))
        return item
    }

    @objc private func selectToolbarSection(_ sender: NSToolbarItem) {
        guard let section = Self.section(for: sender.itemIdentifier) else { return }
        if appState.selectedSettingsSection != section {
            appState.selectedSettingsSection = section
        }
        window?.title = appState.t(Self.titleKey(for: section))
    }

    // MARK: - Section Mapping

    private static let orderedSections: [AppState.SettingsSection] = [
        .general, .monitoring, .menuBar, .appearance, .notch, .clipboard
    ]

    private static var orderedIdentifiers: [NSToolbarItem.Identifier] {
        orderedSections.compactMap { sectionToolbarIdentifiers[$0] }
    }

    private static func itemIdentifier(for section: AppState.SettingsSection) -> NSToolbarItem.Identifier {
        sectionToolbarIdentifiers[section] ?? NSToolbarItem.Identifier("settings.general")
    }

    private static func section(for identifier: NSToolbarItem.Identifier) -> AppState.SettingsSection? {
        sectionToolbarIdentifiers.first(where: { $0.value == identifier })?.key
    }

    static func titleKey(for section: AppState.SettingsSection) -> String {
        switch section {
        case .general: return "settings.group.general"
        case .monitoring: return "settings.group.monitoring"
        case .menuBar: return "settings.group.menubar"
        case .appearance: return "settings.group.appearance"
        case .notch: return "settings.group.notch"
        case .clipboard: return "settings.tab.clipboard"
        }
    }

    static func symbolName(for section: AppState.SettingsSection) -> String {
        switch section {
        case .general: return "gearshape"
        case .monitoring: return "gauge.with.dots.needle.67percent"
        case .menuBar: return "menubar.rectangle"
        case .appearance: return "paintbrush"
        case .notch: return "rectangle.topthird.inset.filled"
        case .clipboard: return "doc.on.clipboard"
        }
    }
}

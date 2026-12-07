import AppKit
import ApplicationServices
import ImageIO
import SaumCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ClipboardPanelController: NSObject, NSWindowDelegate {
    var onSendToDropShelf: (([URL]) -> Void)?
    var onEnableClipboard: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    private let monitor: ClipboardMonitor
    private let appState: AppState
    private var panel: ClipboardFloatingPanel?
    private weak var previousApp: NSRunningApplication?

    init(monitor: ClipboardMonitor, appState: AppState) {
        self.monitor = monitor
        self.appState = appState
    }

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() {
        if isVisible {
            close()
        } else {
            show()
        }
    }

    func show() {
        previousApp = NSWorkspace.shared.frontmostApplication
        if previousApp?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            previousApp = nil
        }
        let target = panel ?? makePanel()
        panel = target
        let hostingController = NSHostingController(
            rootView: ClipboardPanelView(
                monitor: monitor,
                appState: appState,
                onSelect: { [weak self] item, plain in self?.selectItem(item, plainTextOnly: plain) },
                onSendToDropShelf: { [weak self] item in self?.sendToDropShelf(item) },
                onEnable: { [weak self] in self?.onEnableClipboard?() },
                onSettings: { [weak self] in self?.onOpenSettings?() },
                onClose: { [weak self] in self?.close() }
            )
        )
        hostingController.sizingOptions = []
        target.contentViewController = hostingController
        target.setContentSize(NSSize(width: 580, height: 440))
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = target.frame
            let origin = CGPoint(
                x: screen.visibleFrame.midX - frame.width * 0.5,
                y: screen.visibleFrame.maxY - frame.height - 90
            )
            target.setFrameOrigin(origin)
        }
        target.alphaValue = 0
        target.orderFrontRegardless()
        target.makeKeyAndOrderFront(nil)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                target.animator().alphaValue = 1
            }
        } else {
            target.alphaValue = 1
        }
    }

    func close() {
        guard let panel, panel.isVisible || panel.contentViewController != nil else { return }
        panel.orderOut(nil)
        panel.contentViewController = nil
        monitor.releaseThumbnailCache()
    }

    func tearDown() {
        close()
        panel?.delegate = nil
        panel = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }

    func selectItem(_ item: ClipboardItem, plainTextOnly: Bool) {
        Task { [weak self] in
            guard let self else { return }
            let copied = await monitor.copyItem(item, plainTextOnly: plainTextOnly)
            close()
            guard copied,
                  appState.prefs.clipboardAutoPaste,
                  AXIsProcessTrusted(),
                  let previousApp else {
                return
            }
            previousApp.activate()
            try? await Task.sleep(for: .milliseconds(90))
            let source = CGEventSource(stateID: .hidSystemState)
            let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
            down?.flags = .maskCommand
            up?.flags = .maskCommand
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
        }
    }

    func sendToDropShelf(_ item: ClipboardItem) {
        if item.kind == .file {
            let urls = item.filePaths
                .map { URL(fileURLWithPath: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            if !urls.isEmpty {
                onSendToDropShelf?(urls)
                close()
            }
            return
        }
        guard item.kind == .image, let filename = item.imageBlobFilename else { return }
        Task { [weak self] in
            guard let self, let data = await monitor.imageData(filename: filename) else { return }
            let exportedURL = await Task.detached(priority: .userInitiated) { () -> URL? in
                let manager = FileManager.default
                let directory = URL(fileURLWithPath: NSTemporaryDirectory())
                    .appendingPathComponent("SaumClipboardExport", isDirectory: true)
                do {
                    try manager.createDirectory(
                        at: directory,
                        withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700]
                    )
                    let cutoff = Date().addingTimeInterval(-86_400)
                    let existing = (try? manager.contentsOfDirectory(
                        at: directory,
                        includingPropertiesForKeys: [.contentModificationDateKey]
                    )) ?? []
                    for staleURL in existing {
                        let modified = (try? staleURL.resourceValues(forKeys: [.contentModificationDateKey])
                            .contentModificationDate) ?? .distantPast
                        if modified < cutoff {
                            try? manager.removeItem(at: staleURL)
                        }
                    }
                    let destination = directory.appendingPathComponent("\(UUID().uuidString).png")
                    if filename.lowercased().hasSuffix(".png") {
                        try data.write(to: destination, options: .atomic)
                        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                        return destination
                    }
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
                          let target = CGImageDestinationCreateWithURL(
                              destination as CFURL,
                              UTType.png.identifier as CFString,
                              1,
                              nil
                          ) else {
                        return nil
                    }
                    CGImageDestinationAddImage(target, cgImage, nil)
                    guard CGImageDestinationFinalize(target) else { return nil }
                    try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                    return destination
                } catch {
                    return nil
                }
            }.value
            guard let exportedURL else { return }
            self.onSendToDropShelf?([exportedURL])
            self.close()
        }
    }

    private func makePanel() -> ClipboardFloatingPanel {
        let result = ClipboardFloatingPanel(
            contentRect: CGRect(x: 0, y: 0, width: 580, height: 440),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        result.isFloatingPanel = true
        result.becomesKeyOnlyIfNeeded = false
        result.level = .floating
        result.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        result.backgroundColor = .clear
        result.isOpaque = false
        result.hasShadow = true
        result.hidesOnDeactivate = false
        result.delegate = self
        return result
    }
}

private final class ClipboardFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

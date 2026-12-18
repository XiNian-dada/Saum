import AppKit
import Foundation
import SaumCore

/// Low-overhead macOS Focus / Do Not Disturb monitor combining:
/// 1. High-fidelity Focus DB parsing (`~/Library/DoNotDisturb/DB/*.json`) off `@MainActor` when Full Disk Access is granted,
/// 2. Zero-permission Distributed & Darwin notifications + `DispatchSource` directory watcher for instant transitions,
/// 3. Coarse 120-second fallback only when the Focus DB directory cannot be watched (0 forks).
@MainActor
final class FocusModeMonitor {
    var onStateChange: ((FocusModeState, Bool) -> Void)? // (newState, isUserTransition)
    var onDetailedAccessChanged: ((Bool) -> Void)?

    private(set) var currentState: FocusModeState = .inactive
    private(set) var hasDetailedFocusAccess = false

    private var language: AppLanguage
    private var isRunning = false
    private var distributedObservers: [NSObjectProtocol] = []
    private var wakeObserver: NSObjectProtocol?
    private var darwinObserverToken: UnsafeMutableRawPointer?
    private var dbDirWatcher: DirectoryWatcher?
    private var fallbackTimerTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var needsAnotherRefresh = false
    private var pendingRefreshEmitTransition = false
    private var refreshGeneration = 0
    private var cachedConfigs: [String: FocusDatabaseParser.ModeMetadata] = [:]
    private var lastConfigLoadAt: Date?
    private var explicitNotificationActive: Bool?

    private static let focusDBDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/DoNotDisturb/DB", isDirectory: true)
    private static let assertionsURL = focusDBDirectoryURL.appendingPathComponent("Assertions.json")
    private static let modeConfigsURL = focusDBDirectoryURL.appendingPathComponent("ModeConfigurations.json")

    private final class DirectoryWatcher {
        private var source: DispatchSourceFileSystemObject?
        private let queue = DispatchQueue(label: "com.saum.focus-db-watcher", qos: .utility)

        init?(url: URL, onChange: @escaping @Sendable () -> Void) {
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { return nil }
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .extend],
                queue: queue
            )
            src.setEventHandler(handler: onChange)
            src.setCancelHandler {
                close(fd)
            }
            self.source = src
            src.resume()
        }

        func cancel() {
            source?.cancel()
            source = nil
        }

        deinit {
            cancel()
        }
    }

    init(language: AppLanguage) {
        self.language = language
    }

    func setLanguage(_ language: AppLanguage) {
        guard self.language != language else { return }
        self.language = language
        if isRunning {
            refresh(emitTransition: false)
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        let dnc = DistributedNotificationCenter.default()
        let enabledNames = [
            Notification.Name("_NSDoNotDisturbEnabledNotification")
        ]
        let disabledNames = [
            Notification.Name("_NSDoNotDisturbDisabledNotification")
        ]
        let genericChangedNames = [
            Notification.Name("com.apple.focus.activity-changed"),
            Notification.Name("com.apple.controlcenter.user-focus-changed")
        ]

        for name in enabledNames {
            let obs = dnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.explicitNotificationActive = true
                    self?.refresh(emitTransition: true)
                }
            }
            distributedObservers.append(obs)
        }

        for name in disabledNames {
            let obs = dnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.explicitNotificationActive = false
                    self?.refresh(emitTransition: true)
                }
            }
            distributedObservers.append(obs)
        }

        for name in genericChangedNames {
            let obs = dnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.explicitNotificationActive = nil
                    self?.refresh(emitTransition: true)
                }
            }
            distributedObservers.append(obs)
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.explicitNotificationActive = nil
                self.refresh(emitTransition: true)
            }
        }

        registerDarwinObserver()

        dbDirWatcher = DirectoryWatcher(url: Self.focusDBDirectoryURL) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.explicitNotificationActive = nil
                self.refresh(emitTransition: true)
            }
        }

        // Initial baseline read (do not fire transient banner on launch).
        refresh(emitTransition: false)

        // Zero-poll when the directory watcher is active; coarse 120s fallback only if the DB directory
        // could not be watched yet (e.g., before Full Disk Access is granted or directory is created).
        if dbDirWatcher == nil {
            fallbackTimerTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(120))
                    guard !Task.isCancelled, let self, self.isRunning else { break }
                    self.refresh(emitTransition: true)
                }
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        refreshGeneration &+= 1

        refreshTask?.cancel()
        refreshTask = nil
        needsAnotherRefresh = false
        pendingRefreshEmitTransition = false

        dbDirWatcher?.cancel()
        dbDirWatcher = nil

        fallbackTimerTask?.cancel()
        fallbackTimerTask = nil

        if let wake = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wake)
            wakeObserver = nil
        }

        let dnc = DistributedNotificationCenter.default()
        for obs in distributedObservers {
            dnc.removeObserver(obs)
        }
        distributedObservers.removeAll(keepingCapacity: false)
        unregisterDarwinObserver()
    }

    func refreshNow() {
        guard isRunning else { return }
        refresh(emitTransition: false)
    }

    private struct DatabaseReadResult: Sendable {
        let state: FocusModeState?
        let updatedConfigs: [String: FocusDatabaseParser.ModeMetadata]?
        let configsLoadedAt: Date?
    }

    private func refresh(emitTransition: Bool) {
        guard isRunning else { return }
        if refreshTask != nil {
            needsAnotherRefresh = true
            pendingRefreshEmitTransition = pendingRefreshEmitTransition || emitTransition
            return
        }

        let generation = refreshGeneration
        let lang = language
        let existingConfigs = cachedConfigs
        let now = Date()
        let shouldReloadConfigs = existingConfigs.isEmpty || (lastConfigLoadAt.map { now.timeIntervalSince($0) > 120 } ?? true)
        let assertionsURL = Self.assertionsURL
        let modeConfigsURL = Self.modeConfigsURL

        refreshTask = Task { [weak self] in
            let dbResult = await Task.detached(priority: .utility) { () -> DatabaseReadResult in
                guard !Task.isCancelled,
                      let assertionsData = try? Data(contentsOf: assertionsURL) else {
                    return DatabaseReadResult(state: nil, updatedConfigs: nil, configsLoadedAt: nil)
                }

                var configs = existingConfigs
                var updatedConfigs: [String: FocusDatabaseParser.ModeMetadata]?
                var loadedAt: Date?
                if shouldReloadConfigs, let cfgData = try? Data(contentsOf: modeConfigsURL) {
                    let parsed = FocusDatabaseParser.parseModeConfigurations(from: cfgData)
                    configs = parsed
                    updatedConfigs = parsed
                    loadedAt = Date()
                }

                let activeID = FocusDatabaseParser.parseActiveModeIdentifier(fromAssertionsData: assertionsData)
                let resolved = FocusDatabaseParser.resolveState(
                    activeIdentifier: activeID,
                    configurations: configs,
                    language: lang
                )
                return DatabaseReadResult(state: resolved, updatedConfigs: updatedConfigs, configsLoadedAt: loadedAt)
            }.value

            guard let self, self.isRunning, self.refreshGeneration == generation else { return }
            self.refreshTask = nil

            if let updatedConfigs = dbResult.updatedConfigs {
                self.cachedConfigs = updatedConfigs
                self.lastConfigLoadAt = dbResult.configsLoadedAt
            }

            let resolved: FocusModeState
            if let dbState = dbResult.state {
                if !self.hasDetailedFocusAccess {
                    self.hasDetailedFocusAccess = true
                    self.onDetailedAccessChanged?(true)
                }
                resolved = self.sanitizeSymbolIfNeeded(dbState)
            } else {
                if self.hasDetailedFocusAccess {
                    self.hasDetailedFocusAccess = false
                    self.onDetailedAccessChanged?(false)
                }
                let ccActive = UserDefaults(suiteName: "com.apple.controlcenter")?
                    .bool(forKey: "NSStatusItem Visible FocusModes") ?? false
                let isActive = self.explicitNotificationActive ?? ccActive
                if isActive {
                    resolved = FocusModeState(
                        isActive: true,
                        modeIdentifier: "com.apple.donotdisturb.mode.default",
                        displayName: L10n.string("notch.focus.dnd", language: self.language),
                        symbolName: "moon.fill",
                        tint: .indigo
                    )
                } else {
                    resolved = .inactive
                }
            }

            if resolved != self.currentState {
                self.currentState = resolved
                self.onStateChange?(resolved, emitTransition)
            }

            if self.needsAnotherRefresh {
                let nextEmit = self.pendingRefreshEmitTransition
                self.needsAnotherRefresh = false
                self.pendingRefreshEmitTransition = false
                self.refresh(emitTransition: nextEmit)
            }
        }
    }

    private func sanitizeSymbolIfNeeded(_ resolved: FocusModeState) -> FocusModeState {
        guard resolved.isActive else { return resolved }
        // Guard against Focus database SF Symbols unavailable on the host macOS version (e.g. iOS-only symbols
        // like `person.lanyardcard.fill`) which otherwise render as invisible 0x0 views on the right notch ear.
        if NSImage(systemSymbolName: resolved.symbolName, accessibilityDescription: nil) != nil {
            return resolved
        }
        let fallbackSymbol: String = {
            let lower = (resolved.modeIdentifier ?? "").lowercased()
            if lower.contains("work") { return "briefcase.fill" }
            if lower.contains("sleep") || lower.contains("bed") { return "bed.double.fill" }
            if lower.contains("personal") { return "person.fill" }
            return "moon.fill"
        }()
        return FocusModeState(
            isActive: resolved.isActive,
            modeIdentifier: resolved.modeIdentifier,
            displayName: resolved.displayName,
            symbolName: fallbackSymbol,
            tint: resolved.tint
        )
    }

    private func registerDarwinObserver() {
        unregisterDarwinObserver()
        let token = Unmanaged.passUnretained(self).toOpaque()
        darwinObserverToken = token
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            token,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let monitor = Unmanaged<FocusModeMonitor>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    monitor.explicitNotificationActive = nil
                    monitor.refresh(emitTransition: true)
                }
            },
            "com.apple.donotdisturb.state.changed" as CFString,
            nil,
            .deliverImmediately
        )
    }

    private func unregisterDarwinObserver() {
        guard let token = darwinObserverToken else { return }
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), token)
        darwinObserverToken = nil
    }
}

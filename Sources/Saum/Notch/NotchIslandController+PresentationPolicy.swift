import AppKit
import SwiftUI
import SaumCore

extension NotchIslandController {
    var presentationPolicy: NotchPresentationPolicy {
        NotchPresentationPolicy(preferences: appState.prefs, focus: !isPreviewSurface && model.focusState.isActive,
                                fullScreen: !isPreviewSurface && NSApp.currentSystemPresentationOptions.contains(.fullScreen),
                                sensors: isPreviewSurface ? PrivacySensorSnapshot() : model.privacySensorSnapshot,
                                cleaning: isSuppressedForCleaningMode)
    }

    func syncSceneObservation() {
        if appState.prefs.notchQuietFullScreen && !appState.suppressPreferencesPersistence && !isPreviewSurface {
            if presentationObservation == nil {
                presentationObservation = NSApp.observe(\.currentSystemPresentationOptions, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor [weak self] in self?.applyScenePolicy() }
                }
            }
        } else {
            presentationObservation = nil
        }
        applyScenePolicy()
    }

    func applyScenePolicy() {
        guard isSurfaceActive, !isPreviewSurface else { return }
        let next = presentationPolicy
        let previous = appliedPolicy
        appliedPolicy = next
        applyNotificationPrivacy(next.redact || appState.prefs.notchNotificationPrivacyMode)
        guard previous != next else { return }
        syncLyricVisibility()
        if next.hideDownloads != previous?.hideDownloads { syncDownloadMonitorState() }
        if next.quiet {
            pendingAudio = nil
            pendingUSB = PendingUSBNotices()
            for kind in NotchSystemEventQueue.Kind.allCases where !next.permits(kind) {
                removePendingSystemEvent(kind)
            }
            if !notificationQueue.items.contains(where: { $0.severity == .critical }) {
                delayedNotificationTask?.cancel()
                dismissAllNotifications(userInitiated: true)
            }
            if [.weatherGreeting, .volumeHUD, .focusHUD, .schedulePeek].contains(model.phase) {
                collapse(userInitiated: true, allowCountdownRestore: false)
            }
        } else if previous?.quiet == true, model.phase == .collapsed {
            if !showNextPendingSystemEvent() { _ = showNextPendingWeather() }
        }
        syncPanelMousePassThrough()
    }

    func applyNotificationPrivacy(_ enabled: Bool) {
        guard model.notificationPrivacyMode != enabled else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            model.notificationPrivacyMode = enabled
        }
    }

    func performIslandTransition(
        _ animation: Animation?,
        reduceMotion: Bool,
        changes: () -> Void
    ) {
        var transaction = Transaction(animation: reduceMotion ? nil : animation)
        transaction.disablesAnimations = reduceMotion
        withTransaction(transaction, changes)
    }

    @discardableResult
    func commitHandoff(_ surface: NotchPresentationPolicy.Surface, reduceMotion: Bool) -> Bool {
        switch surface {
        case .notification, .download:
            return false
        case .peripheral:
            guard showNextPendingPeripheral() else { return false }
            performIslandTransition(SaumMotion.Notch.morph, reduceMotion: reduceMotion) {
                model.clearTransientPayloads(
                    [.allTransients, .expandedControls],
                    preserving: [.usb, .audio, .airPodsShowcase],
                    resetDayOffset: true
                )
            }
            return true
        case .countdown:
            guard let countdown = model.scheduleDigest.continuousCountdownEvent,
                  !dismissedCountdownEventIDs.contains(countdown.id), countdown.startDate > Date() else {
                return false
            }
            performIslandTransition(SaumMotion.Notch.morph, reduceMotion: reduceMotion) {
                model.clearTransientPayloads(
                    [.allTransients, .expandedControls],
                    preserving: [.focusHUD, .schedulePeek],
                    resetDayOffset: true
                )
                presentSchedulePeek(for: countdown, now: Date(), persistent: true)
            }
            return true
        case .system:
            return showNextPendingSystemEvent()
        case .weather:
            return showNextPendingWeather()
        }
    }

    func syncLyricVisibility() {
        let policy = presentationPolicy
        let full = appState.prefs.notchShowLyrics && !policy.redact
        let collapsed = appState.prefs.notchShowCollapsedLyrics && !policy.redact && !policy.quiet
        guard full != model.showLyrics || collapsed != model.showCollapsedLyrics else { return }
        withAnimation(policy.redact ? nil : notchAnimation(SaumMotion.Notch.morph)) {
            model.showLyrics = full
            model.showCollapsedLyrics = collapsed
            if !collapsed { model.holdCollapsedLyricChin = false }
        }
        syncNowPlayingLyricsIfNeeded()
        syncNowPlayingTick()
        syncPanelMousePassThrough()
    }

    func discardTransientBacklog(preservePeripheralBacklog: Bool = false) {
        clearPendingSystemEvents()
        pendingWeather = nil
        pendingCompletedDownload = nil
        if !preservePeripheralBacklog {
            pendingUSB = PendingUSBNotices()
            pendingAudio = nil
        }
        clearDeferredEjections()
        delayedNotificationTask?.cancel()
        notificationQueue.clearAll()
        notificationIcons.removeAll()
        axBannerByNotificationID.removeAll()
    }
}

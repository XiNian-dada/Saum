import AppKit
import SaumCore

struct NotchSurfaceConfiguration {
    let previewMusic: Bool
    let isBenchMode: Bool
    let reduceMotionOverride: Bool?
}

struct NotchSurfaceServices {
    let mirrorController: NotchMirrorSessionController?
    let audioOutputDevicesProvider: () -> [AudioOutputDeviceInfo]
}

enum NotchSurfaceAction {
    case tapNotch, openMainPopover, openSettings, triggerMenuBarShelf
    case requestCalendarAccess, dismissSchedulePeek, selectDayOffset(Int)
    case openNotification(NotchNotificationItem), dismissNotification(String), dismissAllNotifications, cycleNotifications
    case startTimer(TimeInterval, Bool), extendTimer(TimeInterval), toggleTimerPause, cancelTimer, toggleTimerPresets
    case startKeepAwakeTimed(TimeInterval), startKeepAwakeIndefinite, stopKeepAwake, toggleKeepAwakePresets
    case openDropShelf, captureScreenshot, startCleaningMode, pasteDropShelf
    case revealDropItem(NotchDropItem), removeDropItem(UUID), clearDropShelf, undoClearDropShelf
    case addDropShelfFiles, airDropShelf, exportDropShelfGIF(NotchDropItem)
    case selectAudioOutputDevice(UInt32), audioOutputMenuPresentationChanged(Bool), toggleMicMute
    case openMirror, openNowPlaying, toggleNowPlayingPlayPause, previousNowPlayingTrack, nextNowPlayingTrack
    case seekNowPlaying(Double), toggleNowPlayingLyrics, openNowPlayingApp, openAgendaFromMusic
    case connectAirPodsShowcase, dismissAirPodsShowcase, airPodsShowcaseFrontAligned
    case activateProcessApp(Int32), revealDownload(DownloadProgressItem), openDownloadFolder(DownloadProgressItem)
    case openDownload, collapse
}

/// Stable, non-observable action router decoupling `NotchIslandSurfaceView` (and its child cards) from
/// `NotchIslandController` without passing 50+ closure properties down the SwiftUI view hierarchy.
///
/// Design Invariants:
/// 1. `dispatchAction` captures `[weak self]` on `NotchIslandController`, preventing retain cycles when the
///    hosting view outlives a torn-down notch panel.
/// 2. Dispatch is strictly synchronous on `@MainActor` (never `Task { ... }`), so calls made inside a view's
///    `withAnimation` block preserve the exact SwiftUI `Transaction` and spring velocity continuity.
@MainActor
final class NotchSurfaceActions {
    static let noop = NotchSurfaceActions { _ in }

    private let dispatchAction: (NotchSurfaceAction) -> Void

    init(_ dispatch: @escaping (NotchSurfaceAction) -> Void) {
        dispatchAction = dispatch
    }

    func send(_ action: NotchSurfaceAction) {
        dispatchAction(action)
    }

    func handler(_ action: NotchSurfaceAction) -> () -> Void {
        { [self] in send(action) }
    }
}

extension NotchIslandController {
    func makeLiveNotchSurfaceActions() -> NotchSurfaceActions {
        return NotchSurfaceActions { [weak self] action in
            guard let self else { return }
            switch action {
            case .tapNotch: self.handleDirectNotchTap()
            case .openMainPopover:
                self.collapse()
                self.onOpenMainPopover?()
            case .openSettings:
                self.collapse()
                self.onOpenSettings?()
            case .triggerMenuBarShelf:
                self.collapse()
                self.onTriggerMenuBarShelf?()
            case .requestCalendarAccess: self.requestCalendarAccess()
            case .dismissSchedulePeek: self.dismissSchedulePeek(suppressPersistent: true)
            case .selectDayOffset(let offset): self.selectDayOffset(offset, haptic: false)
            case .openNotification(let item): self.openNotificationItem(item)
            case .dismissNotification(let id): self.dismissNotificationItem(id: id)
            case .dismissAllNotifications: self.dismissAllNotifications(userInitiated: true)
            case .cycleNotifications: self.cycleNotificationOverflow()
            case .startTimer(let duration, let isBreak): self.startTimer(duration: duration, isBreak: isBreak)
            case .extendTimer(let delta): self.extendTimer(by: delta)
            case .toggleTimerPause: self.toggleTimerPause()
            case .cancelTimer: self.cancelTimer()
            case .toggleTimerPresets: self.toggleTimerPresetBar()
            case .startKeepAwakeTimed(let duration): self.appState.startKeepAwake(duration: duration)
            case .startKeepAwakeIndefinite: self.appState.startKeepAwakeIndefinitely()
            case .stopKeepAwake: self.appState.stopKeepAwake(reason: .manual)
            case .toggleKeepAwakePresets: self.toggleKeepAwakePresetBar()
            case .openDropShelf: self.openDropShelf(targeted: false)
            case .captureScreenshot:
                self.collapse()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in self?.onCaptureScreenshot?() }
            case .startCleaningMode:
                self.collapse(userInitiated: true, allowCountdownRestore: false)
                self.onStartCleaningMode?()
            case .pasteDropShelf: self.pasteFromClipboardToDropShelf()
            case .revealDropItem(let item): self.revealDropShelfItem(item)
            case .removeDropItem(let id): self.removeDropShelfItem(id: id)
            case .clearDropShelf: self.clearDropShelf()
            case .undoClearDropShelf: self.undoClearDropShelf()
            case .addDropShelfFiles: self.addFilesToDropShelf()
            case .airDropShelf: self.airDropShelfItems()
            case .exportDropShelfGIF(let item): self.exportDropShelfItemToGIF(item)
            case .selectAudioOutputDevice(let id): self.selectAudioOutputDevice(id: id)
            case .audioOutputMenuPresentationChanged(let presented): self.setAudioOutputMenuPresented(presented)
            case .toggleMicMute: self.toggleDefaultMicMute()
            case .openMirror: self.openMirror()
            case .openNowPlaying: self.openNowPlaying()
            case .toggleNowPlayingPlayPause: self.toggleNowPlayingPlayPause()
            case .previousNowPlayingTrack: self.previousNowPlayingTrack()
            case .nextNowPlayingTrack: self.nextNowPlayingTrack()
            case .seekNowPlaying(let fraction): self.seekNowPlaying(to: fraction)
            case .toggleNowPlayingLyrics: self.toggleNowPlayingLyrics()
            case .openNowPlayingApp: self.openNowPlayingApp()
            case .openAgendaFromMusic: self.expand()
            case .connectAirPodsShowcase: self.connectAirPodsFromShowcase()
            case .dismissAirPodsShowcase:
                self.airPodsProximityMonitor.dismissManually()
                self.collapse(userInitiated: true)
            case .airPodsShowcaseFrontAligned: self.handleAirPodsShowcaseFrontAligned()
            case .activateProcessApp(let pid): self.activateProcessApp(pid: pid)
            case .revealDownload(let item): self.revealDownloadInFinder(item)
            case .openDownloadFolder(let item): self.openDownloadFolder(item)
            case .openDownload: self.openActiveDownload()
            case .collapse: self.collapse(userInitiated: true)
            }
        }
    }
}

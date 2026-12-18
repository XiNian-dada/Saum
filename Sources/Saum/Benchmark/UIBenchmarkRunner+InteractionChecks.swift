import AppKit
import SaumCore

extension UIBenchmarkRunner {
    func verifyDropShelfRemoval(_ preview: NotchIslandController, item: NotchDropItem) async {
        let original = preview.model.dropShelfItems.map(\.id)
        preview.removeDropShelfItem(id: item.id)
        if let next = preview.model.dropShelfItems.first { preview.removeDropShelfItem(id: next.id) }
        guard preview.model.canUndoDropShelfClear, !preview.model.dropShelfItems.contains(where: { $0.id == item.id }),
              FileManager.default.fileExists(atPath: item.url.path) else {
            recordAssertionFailure("dropShelf removed item was not held for undo")
            return
        }
        try? await Task.sleep(for: .milliseconds(300))
        if let view = preview.panelContentViewForBench {
            captureViewSnapshot(view, filename: "02_drop_undo.png")
        }
        preview.undoClearDropShelf()
        guard preview.model.dropShelfItems.map(\.id) == original, !preview.model.canUndoDropShelfClear,
              preview.model.dropShelfThumbnailIDs.contains(item.id), FileManager.default.fileExists(atPath: item.url.path) else {
            recordAssertionFailure("dropShelf undo did not restore order, file and thumbnail")
            return
        }
        preview.removeDropShelfItem(id: item.id)
        preview.commitDropShelfClearUndo()
        if FileManager.default.fileExists(atPath: item.url.path) || preview.model.canUndoDropShelfClear {
            recordAssertionFailure("dropShelf managed temp file survived committed removal")
        }
    }

    func verifyDownloadSelection(_ preview: NotchIslandController) async {
        guard preview.isPreviewSurface, let first = preview.model.downloadCardItem, first.isPreview else {
            recordAssertionFailure("download sample was not isolated")
            return
        }
        let name = "Preview.zip"
        let second = DownloadProgressItem(id: name, displayName: name, destinationURL: first.folderURL.appendingPathComponent(name),
                                          folderURL: first.folderURL, bytesReceived: 125, totalBytes: 500, bytesPerSecond: nil,
                                          phase: .downloading, startedAt: .now, updatedAt: .now, sourceKind: .generic, isPreview: true)
        let original = preview.model.downloadSelection
        defer {
            preview.model.downloadSelection = original
            preview.model.downloadCardItem = first
        }
        preview.model.downloadSelection.update(active: [first, second], completed: [], displayed: first)
        try? await Task.sleep(for: .milliseconds(230))
        if let view = preview.panelContentViewForBench {
            captureViewSnapshot(view, filename: "02_download_switch.png")
        }
        preview.model.downloadCardItem = preview.model.downloadSelection.select(id: second.id)
        if preview.model.activeDownloadCount != 2 || preview.model.activeDownload != second || preview.model.downloadCardItem != second {
            recordAssertionFailure("download selection lost active item")
        }
    }

    func verifyMusicPreview(_ preview: NotchIslandController) async {
        guard preview.isPreviewSurface, preview.model.showLyrics,
              let track = preview.model.nowPlayingTrack, track.isPlaying,
              let view = preview.panelContentViewForBench else {
            recordAssertionFailure("now playing preview missing active track, lyrics or surface")
            return
        }
        try? await Task.sleep(for: .milliseconds(360))
        captureViewSnapshot(view, filename: "02_music_nowPlaying.png")
        for playing in [false, true] {
            preview.toggleNowPlayingPlayPause()
            try? await Task.sleep(for: .milliseconds(300))
            guard let current = preview.model.nowPlayingTrack, current.trackID == track.trackID,
                  current.isPlaying == playing, preview.model.phase == .nowPlaying else {
                recordAssertionFailure("preview playback did not settle on the same track, playing=\(playing)")
                return
            }
            captureViewSnapshot(view, filename: playing ? "02_music_resumed.png" : "02_music_paused.png")
        }
    }

    func verifyTabBounce() -> String {
        guard let root = popoverProvider()?.contentViewController?.view,
              let deck = tabDeck(in: root),
              deck.mountedTab == .processes,
              deck.hosts.count == 2,
              deck.subviews.count == 1,
              let active = deck.hosts[.processes],
              active.superview === deck, !active.isHidden,
              let layer = active.layer,
              (layer.presentation() ?? layer).opacity == 1,
              abs((layer.presentation() ?? layer).transform.m41) < 0.1 else {
            recordAssertionFailure("tab_switch interrupted bounce did not settle on processes")
            return "switches=12 settled=false"
        }
        return "switches=12 settled=true"
    }

    func verifyPostAlignmentStatusBarObservation(_ hooks: FeatureHooks) async -> (Bool, String) {
        guard let delegate = NSApp.delegate as? AppDelegate,
              let button = hooks.statusBarButton() else {
            return (false, "missing_app_delegate_or_button")
        }
        let previousVitals = appState.vitals
        let previousBattery = appState.battery
        let previousPrefs = appState.prefs
        let previousAligning = delegate.isAligningCleanMinimal
        defer {
            delegate.isAligningCleanMinimal = previousAligning
            appState.vitals = previousVitals
            appState.battery = previousBattery
            appState.prefs = previousPrefs
            delegate.refreshStatusBarImageNow()
        }
        var prefs = previousPrefs
        prefs.menuBarDotOnly = false
        prefs.showMenuBarCPU = true
        prefs.showMenuBarMemory = true
        prefs.showMenuBarBattery = true
        prefs.chargeLimitEnabled = true
        appState.prefs = prefs

        func makeBattery(percent: Int, onAC: Bool, inhibited: Bool) -> BatteryTelemetry {
            BatteryTelemetry(
                isPresent: true, chargePercent: percent, isExternalConnected: onAC, isCharging: false,
                isFullyCharged: percent == 100, timeRemainingMinutes: 240, designCapacityMah: 5000,
                rawMaxCapacityMah: 4900, nominalMaxCapacityMah: 4900, rawCurrentCapacityMah: percent * 49,
                cycleCount: 42, batteryTempC: 30, batteryAmperageMa: onAC ? 0 : -600, batteryVoltageMv: 12000,
                batteryPowerW: onAC ? 0 : -7.2, systemPowerW: 7.2, adapterPowerW: onAC ? 7.2 : nil,
                adapterWatts: onAC ? 67 : nil, adapterVoltageMv: nil, adapterAmperageMa: nil,
                adapterName: nil, adapterManufacturer: nil, adapterSerial: nil, batterySerial: nil,
                isLowPowerModeEnabled: false, isChargingInhibitedSMC: inhibited, isAdapterInhibitedSMC: false,
                supportsChargeControl: true, supportsDischargeControl: true
            )
        }
        func makeVitals(cpu: Double, mem: UInt64) -> SystemVitals {
            SystemVitals(
                timestamp: .now, cpuTotalPercent: cpu, cpuUserPercent: cpu, cpuSystemPercent: 0,
                load1: 0, load5: 0, load15: 0, logicalCores: 8, memoryTotalBytes: 100, memoryUsedBytes: mem,
                memoryAppBytes: 0, memoryWiredBytes: 0, memoryCompressedBytes: 0, memoryCachedBytes: 0,
                swapUsedBytes: 0, swapTotalBytes: 0, memoryPressure: .normal, diskTotalBytes: 100,
                diskFreeBytes: 50, diskImportantFreeBytes: 50, diskMountPath: "/", netRxBytesPerSec: 0,
                netTxBytesPerSec: 0, uptimeSeconds: 600
            )
        }

        // Simulate Clean Minimal startup alignment locking out telemetry reads during initial observation arm.
        delegate.isAligningCleanMinimal = true
        delegate.restartStatusBarObservation()
        appState.vitals = makeVitals(cpu: 49, mem: 74)
        appState.battery = makeBattery(percent: 100, onAC: true, inhibited: true)
        delegate.isAligningCleanMinimal = false
        delegate.refreshStatusBarImageNow()

        // Mutate vitals & battery without mutating prefs/language/yield/healthLevel; status bar must auto-refresh.
        let targetCPU = "\(appState.t("settings.menubar.cpu")) 23%"
        let targetMem = "\(appState.t("settings.menubar.memory")) 61%"
        let targetBat = "\(appState.t("settings.menubar.battery")) 95%"
        for _ in 0..<24 {
            appState.vitals = makeVitals(cpu: 23, mem: 61)
            appState.battery = makeBattery(percent: 95, onAC: false, inhibited: false)
            try? await Task.sleep(for: .milliseconds(15))
            if let help = button.accessibilityHelp(),
               help.contains(targetCPU), help.contains(targetMem), help.contains(targetBat) {
                return (true, "postAlignObs=true")
            }
        }
        return (false, "postAlignObs=false help=\(button.accessibilityHelp() ?? "nil")")
    }
}

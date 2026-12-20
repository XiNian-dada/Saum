import AppKit
import SaumCore

extension UIBenchmarkRunner {
    func verifyDiskNavigation() async {
        let disks = appState.disks
        let savedLanguage = appState.language
        let savedAppearance = NSApp.appearance
        let savedEnabled = appState.prefs.showOverviewDisk
        defer {
            disks.selection = nil
            appState.prefs.showOverviewDisk = savedEnabled
            if captureDirectory != nil {
                appState.language = savedLanguage
                setBenchmarkAppearance(savedAppearance)
            }
        }
        appState.showSettings = false
        appState.selectedTab = .overview
        appState.prefs.showOverviewDisk = true
        openAction()
        let deadline = ContinuousClock.now + .seconds(3)
        while disks.volumes.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard let system = disks.volumes.first(where: \.isSystem) else {
            recordAssertionFailure("no mounted startup volume in overview")
            return
        }
        if captureDirectory != nil {
            appState.language = .zhHans
            setBenchmarkAppearance(NSAppearance(named: .darkAqua))
            appState.applyAnomalySnapshot(AnomalyEngine.filter(anomalies: [], mutedKeys: [], snoozedUntil: [:]))
            await capturePopoverSnapshot(filename: "disk_overview.png", settlingFor: 450, fallbackBackground: .black)
        }
        let sample = [system] + disks.volumes.filter { !$0.isSystem }.prefix(1)
        for volume in sample {
            disks.selection = volume
            try? await Task.sleep(for: .milliseconds(captureDirectory == nil ? 350 : 800))
            guard disks.selection?.id == volume.id, currentPopoverWindow?.isVisible == true else {
                recordAssertionFailure("disk details lost selection or closed the popover, volumes=\(disks.volumes.count) open=\(appState.isPopoverOpen)")
                return
            }
            if captureDirectory != nil {
                let label = volume.isSystem ? "system" : "external"
                await capturePopoverSnapshot(filename: "disk_\(label)_zh.png")
                appState.language = .en
                setBenchmarkAppearance(NSAppearance(named: .aqua))
                await capturePopoverSnapshot(filename: "disk_\(label)_en.png", settlingFor: 420, fallbackBackground: .white)
                checkBenchmark(disks.selection?.id == volume.id, "changing appearance discarded the selected disk")
                appState.language = .zhHans
                setBenchmarkAppearance(NSAppearance(named: .darkAqua))
            }
            if volume.isSystem {
                disks.selection = nil
            } else {
                // Simulate the inventory after removal without unmounting the user's physical drive.
                disks.update(disks.volumes.filter { $0.id != volume.id })
                checkBenchmark(disks.selection == nil, "removed volume remained selected")
                disks.revision &+= 1
            }
            try? await Task.sleep(for: .milliseconds(350))
            checkBenchmark(appState.selectedTab == .overview && currentPopoverWindow?.isVisible == true, "disk details failed to return to overview")
        }
        if captureDirectory != nil { appState.recomputeAuditAnomalies() }
    }
}

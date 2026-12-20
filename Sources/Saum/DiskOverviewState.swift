import AppKit
import SaumCore
import SwiftUI

@MainActor
@Observable
final class DiskOverviewState {
    let inventory = DiskInventory()
    private(set) var volumes: [DiskVolume] = []
    var selection: DiskVolume?
    var revision = 0

    func update(_ snapshot: [DiskVolume]) {
        if volumes != snapshot { volumes = snapshot }
        if let selection {
            let latest = snapshot.first { $0.id == selection.id }
            if latest != selection { self.selection = latest }
        }
    }
}

/// Kept outside the tab host so switching to details doesn't tear down mount observation.
struct DiskOverviewSampling: View {
    let disks: DiskOverviewState

    var body: some View {
        let center = NSWorkspace.shared.notificationCenter
        Color.clear
            .allowsHitTesting(false)
            .onReceive(center.publisher(for: NSWorkspace.didMountNotification)) { _ in disks.revision &+= 1 }
            .onReceive(center.publisher(for: NSWorkspace.didUnmountNotification)) { _ in disks.revision &+= 1 }
            .onReceive(center.publisher(for: NSWorkspace.didRenameVolumeNotification)) { _ in disks.revision &+= 1 }
            .task(id: disks.revision) {
                while !Task.isCancelled {
                    let snapshot = await disks.inventory.mountedVolumes()
                    guard !Task.isCancelled else { return }
                    disks.update(snapshot)
                    try? await Task.sleep(for: .seconds(30))
                }
            }
    }
}

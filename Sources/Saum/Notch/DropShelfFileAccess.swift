import AppKit
import SaumCore

/// Architecture: Tracks temporary-file leases shared by previews, sharing, and the Drop Shelf queue.
/// Geometry invariant: File lifetime never changes tile or island geometry.
/// Lifecycle invariant: A path is deleted only after all leases and queue protections release it.
/// Troubleshooting: Inspect standardized paths, lease tokens, and protectedPaths before changing deletion.

@MainActor
enum DropShelfFileAccess {
    private static var lifetime = NotchDropShelfFileLifetime()
    private static var leases: [UUID: Set<String>] = [:]

    static var protectedPaths: Set<String> { lifetime.protectedPaths }

    private static func managedPath(for url: URL) -> String? {
        guard NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
            url: url, stagingDirectory: NotchIslandController.clipboardStagingDirectory, isManagedTempFile: true
        ) else { return nil }
        return url.standardizedFileURL.path
    }

    static func retain(_ urls: [URL]) -> UUID {
        let token = UUID()
        let paths = Set(urls.compactMap(managedPath(for:)))
        leases[token] = paths
        lifetime.retain(paths: paths)
        return token
    }

    static func keep(_ urls: [URL]) {
        lifetime.keep(paths: Set(urls.map { $0.standardizedFileURL.path }))
    }

    static func release(_ token: UUID, after delay: Duration = .zero) {
        if delay != .zero {
            Task {
                try? await Task.sleep(for: delay)
                release(token)
            }
            return
        }
        guard let paths = leases.removeValue(forKey: token) else { return }
        for path in lifetime.release(paths: paths) {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: path))
        }
    }

    static func deleteWhenUnused(_ url: URL) {
        guard let path = managedPath(for: url), lifetime.requestDeletion(path: path) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

@MainActor
final class DropShelfSharingSession: NSObject, @preconcurrency NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    private static var active: [UUID: DropShelfSharingSession] = [:]
    private let id = UUID()
    private let lease: UUID
    private var picker: NSSharingServicePicker?
    private var service: NSSharingService?

    private init(urls: [URL]) {
        lease = DropShelfFileAccess.retain(urls)
        super.init()
    }

    static func show(urls: [URL], anchor: NSView, preferAirDrop: Bool = false) {
        guard !urls.isEmpty, !NotchDropShelfOutgoingDragState.isBenchMode else { return }
        let session = DropShelfSharingSession(urls: urls)
        active[session.id] = session
        if preferAirDrop, let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) {
            session.service = service
            service.delegate = session
            service.perform(withItems: urls)
        } else {
            session.picker = NSSharingServicePicker(items: urls)
            session.picker?.delegate = session
            session.picker?.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, delegateFor sharingService: NSSharingService) -> NSSharingServiceDelegate? {
        self
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        self.service = service
        picker = nil
        if service == nil { finish() }
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        finish()
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        finish()
    }

    private func finish() {
        DropShelfFileAccess.release(lease)
        picker = nil
        service = nil
        Self.active.removeValue(forKey: id)
    }
}

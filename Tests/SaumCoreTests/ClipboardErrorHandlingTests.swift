import XCTest
@testable import SaumCore

@MainActor
final class ClipboardErrorHandlingTests: XCTestCase {
    func testFirstPageKeepsOnlyBoundedSummariesAndRestoresKeyboardOrder() async throws {
        let small = try makeItems()
        let long = try XCTUnwrap(ClipboardItem.makeText(String(repeating: "a", count: 4097)))
        let rich = try XCTUnwrap(ClipboardItem.makeText("formatted", rtfData: Data([1, 2])))
        let rest = try (0..<16).map { try XCTUnwrap(ClipboardItem.makeText("next \($0)")) }
        let items = small + [long, rich] + rest
        let store = MockClipboardHistoryStore(items: items)
        let coordinator = ClipboardOperationCoordinator(store: store)
        coordinator.setHistoryScope(.firstPage)
        await coordinator.load()
        let limit = await store.lastRequestedLimit
        XCTAssertEqual(limit, 13)
        XCTAssertEqual(coordinator.state.items, items.prefix(12).map { $0.lightweightSummary() })
        XCTAssertEqual(coordinator.state.items.first?.textContent, small.first?.textContent)
        XCTAssertTrue(coordinator.state.items[2].isPayloadDeferred)
        XCTAssertNil(coordinator.state.items[3].rtfData)
        XCTAssertFalse(coordinator.state.hasVerifiedStoreContents)

        coordinator.setHistoryScope(.panel)
        await loadInitial(items, into: coordinator)
        coordinator.setHistoryScope(.firstPage)
        XCTAssertEqual(coordinator.state.items.map(\.id), items.prefix(12).map(\.id))
        coordinator.setHistoryScope(.stopped)
        await coordinator.load()
        XCTAssertTrue(coordinator.state.items.isEmpty)
        XCTAssertFalse(coordinator.state.hasVerifiedStoreContents)
    }

    func testFirstPageEnforcesByteBudgetWithoutSkippingOversizeRow() async throws {
        let small = try makeItems()
        let paths = (0..<400).map { "/item-\($0)-" + String(repeating: "x", count: 180) }
        let oversized = try XCTUnwrap(ClipboardItem.makeFiles(paths))
        let store = MockClipboardHistoryStore(items: [small[0], oversized, small[1]])
        let coordinator = ClipboardOperationCoordinator(store: store)
        coordinator.setHistoryScope(.firstPage)
        await coordinator.load()
        XCTAssertEqual(coordinator.state.items, [small[0].lightweightSummary()])
        XCTAssertFalse(coordinator.state.hasVerifiedStoreContents)
        await coordinator.clearUnpinned()
        XCTAssertEqual(coordinator.state.items, [small[0].lightweightSummary()])
        XCTAssertTrue(coordinator.state.hasVerifiedStoreContents)
        await coordinator.clearAll()
        XCTAssertTrue(coordinator.state.items.isEmpty)
        XCTAssertTrue(coordinator.state.hasVerifiedStoreContents)
    }

    func testReopeningAfterBackgroundLoadPreservesFailedMutationAndRetry() async throws {
        let store = MockClipboardHistoryStore(items: try makeItems(), clearAllShouldFail: true)
        let coordinator = ClipboardOperationCoordinator(store: store)
        coordinator.setHistoryScope(.firstPage)
        await coordinator.clearAll()
        coordinator.setHistoryScope(.panel)
        await coordinator.load()
        XCTAssertEqual(coordinator.state.storeError, .clearAllFailed)
        let retry = await coordinator.retryFailedOperation()
        XCTAssertFalse(retry.mutationSucceeded)
    }

    func testClosingOrStoppingDuringReadCannotRefillFullHistory() async throws {
        let items = try (0..<32).map { try XCTUnwrap(ClipboardItem.makeText("entry-\($0)")) }
        let store = MockClipboardHistoryStore(items: items)
        let coordinator = ClipboardOperationCoordinator(store: store)
        await store.beforeNextResult { coordinator.setHistoryScope(.firstPage) }
        await coordinator.load()
        XCTAssertEqual(coordinator.state.items.map(\.id), items.prefix(12).map(\.id))
        XCTAssertFalse(coordinator.state.hasVerifiedStoreContents)
        coordinator.setHistoryScope(.panel)
        await store.beforeNextResult { coordinator.setHistoryScope(.stopped) }
        await coordinator.load()
        XCTAssertTrue(coordinator.state.items.isEmpty)
        XCTAssertFalse(coordinator.state.hasVerifiedStoreContents)
    }

    func testClipboardIngestionBoundaryRejectsPreClearCapturesAndAcceptsNewCopies() {
        var boundary = ClipboardIngestionBoundary()
        let capturedBeforeClear = boundary.generation

        XCTAssertTrue(boundary.accepts(capturedBeforeClear))

        let generationAfterClear = boundary.advance()
        let capturedAfterClear = boundary.generation

        XCTAssertEqual(generationAfterClear, capturedAfterClear)
        XCTAssertFalse(boundary.accepts(capturedBeforeClear))
        XCTAssertTrue(boundary.accepts(capturedAfterClear))
    }

    func testFailedDeleteAndReloadPreserveItemsAndWarnThatDeletionMayRemainOnDisk() async throws {
        let items = try makeItems()
        let store = MockClipboardHistoryStore(items: items, deleteShouldFail: true)
        let coordinator = ClipboardOperationCoordinator(store: store)
        await loadInitial(items, into: coordinator)
        await store.failNextLoads(1)

        let result = await coordinator.delete(id: items[0].id)

        XCTAssertFalse(result.mutationSucceeded)
        XCTAssertFalse(result.loadSucceeded)
        XCTAssertEqual(coordinator.state.items, items)
        XCTAssertEqual(coordinator.state.storeError, .deleteFailed)
    }

    func testFailedClearUnpinnedAndReloadPreserveItems() async throws {
        let items = try makeItems()
        let store = MockClipboardHistoryStore(items: items, clearUnpinnedShouldFail: true)
        let coordinator = ClipboardOperationCoordinator(store: store)
        await loadInitial(items, into: coordinator)
        await store.failNextLoads(1)

        let result = await coordinator.clearUnpinned()

        XCTAssertFalse(result.mutationSucceeded)
        XCTAssertFalse(result.loadSucceeded)
        XCTAssertEqual(coordinator.state.items, items)
        XCTAssertEqual(coordinator.state.storeError, .clearUnpinnedFailed)
    }

    func testSuccessfulClearUnpinnedPreservesPinsAndAllowsSubsequentCopies() async throws {
        let items = try makeItems()
        let store = MockClipboardHistoryStore(items: items)
        let coordinator = ClipboardOperationCoordinator(store: store)
        await loadInitial(items, into: coordinator)

        let result = await coordinator.clearUnpinned()
        XCTAssertTrue(result.mutationSucceeded)
        XCTAssertEqual(coordinator.state.items, [items[0]])

        let freshCopy = try XCTUnwrap(ClipboardItem.makeText("post-clear-copy"))
        await store.insert(freshCopy)
        let loadedAfterUnpinnedClear = await coordinator.load()
        XCTAssertTrue(loadedAfterUnpinnedClear)
        XCTAssertEqual(coordinator.state.items, [items[0], freshCopy])
    }

    func testFailedClearAllAndReloadPreserveItems() async throws {
        let items = try makeItems()
        let store = MockClipboardHistoryStore(items: items, clearAllShouldFail: true)
        let coordinator = ClipboardOperationCoordinator(store: store)
        await loadInitial(items, into: coordinator)
        await store.failNextLoads(1)

        let result = await coordinator.clearAll()

        XCTAssertFalse(result.mutationSucceeded)
        XCTAssertFalse(result.loadSucceeded)
        XCTAssertEqual(coordinator.state.items, items)
        XCTAssertEqual(coordinator.state.storeError, .clearAllFailed)
    }

    func testFailedClearAllWithSuccessfulReloadStillSurfacesMutationError() async throws {
        let items = try makeItems()
        let store = MockClipboardHistoryStore(items: items, clearAllShouldFail: true)
        let coordinator = ClipboardOperationCoordinator(store: store)
        await loadInitial(items, into: coordinator)

        let result = await coordinator.clearAll()

        XCTAssertFalse(result.mutationSucceeded)
        XCTAssertTrue(result.loadSucceeded)
        XCTAssertEqual(coordinator.state.items, items)
        XCTAssertEqual(coordinator.state.storeError, .clearAllFailed)
        XCTAssertTrue(coordinator.state.hasVerifiedStoreContents)

        let retryStillFailing = await coordinator.retryFailedOperation()
        XCTAssertFalse(retryStillFailing.mutationSucceeded)
        XCTAssertEqual(coordinator.state.storeError, .clearAllFailed)
    }

    func testSuccessfulClearAllWithFailedReloadShowsVerifiedMutationAndLoadWarning() async throws {
        let items = try makeItems()
        let store = MockClipboardHistoryStore(items: items)
        let coordinator = ClipboardOperationCoordinator(store: store)
        await loadInitial(items, into: coordinator)
        await store.failNextLoads(1)

        let result = await coordinator.clearAll()

        XCTAssertTrue(result.mutationSucceeded)
        XCTAssertFalse(result.loadSucceeded)
        XCTAssertTrue(coordinator.state.items.isEmpty)
        XCTAssertEqual(coordinator.state.storeError, .loadFailed)
        XCTAssertTrue(coordinator.state.hasVerifiedStoreContents)
    }

    func testSuccessfulClearAllAllowsSubsequentCopies() async throws {
        let items = try makeItems()
        let store = MockClipboardHistoryStore(items: items)
        let coordinator = ClipboardOperationCoordinator(store: store)
        await loadInitial(items, into: coordinator)

        let result = await coordinator.clearAll()
        XCTAssertTrue(result.mutationSucceeded)
        XCTAssertTrue(coordinator.state.items.isEmpty)

        let freshCopy = try XCTUnwrap(ClipboardItem.makeText("post-clear-copy"))
        await store.insert(freshCopy)
        let loadedAfterFullClear = await coordinator.load()
        XCTAssertTrue(loadedAfterFullClear)
        XCTAssertEqual(coordinator.state.items, [freshCopy])
    }

    func testCommittedDeleteRetriesOnlyBlobCleanup() async throws {
        let items = try makeItems()
        let store = CommittedCleanupStore(items: items)
        let coordinator = ClipboardOperationCoordinator(store: store)
        await loadInitial(items, into: coordinator)

        let firstResult = await coordinator.delete(id: items[1].id)
        XCTAssertTrue(firstResult.mutationSucceeded)
        XCTAssertTrue(firstResult.blobCleanupPending)
        XCTAssertEqual(coordinator.state.storeError, .blobCleanupFailed)
        let deleteCallsAfterCommit = await store.deleteCalls
        XCTAssertEqual(deleteCallsAfterCommit, 1)

        let laterCopy = try XCTUnwrap(ClipboardItem.makeText("later-copy"))
        await store.insert(laterCopy)
        let retry = await coordinator.retryFailedOperation()
        XCTAssertTrue(retry.mutationSucceeded)
        let deleteCallsAfterRetry = await store.deleteCalls
        let cleanupRetries = await store.cleanupRetries
        XCTAssertEqual(deleteCallsAfterRetry, 1)
        XCTAssertEqual(cleanupRetries, 1)
        XCTAssertTrue(coordinator.state.items.contains { $0.id == laterCopy.id })
        XCTAssertFalse(coordinator.state.items.contains { $0.id == items[1].id })
    }

    func testSQLiteDeletionRetriesOnlyBlobCleanupAfterDirectoryEnumerationFails() async throws {
        enum Operation: CaseIterable { case delete, clearUnpinned, clearAll }
        let manager = FileManager.default
        for operation in Operation.allCases {
            let directory = manager.temporaryDirectory.appendingPathComponent("SaumClipboardCleanup-\(UUID().uuidString)")
            defer { try? manager.removeItem(at: directory) }
            let store = ClipboardHistoryStore(directoryURL: directory)
            let coordinator = ClipboardOperationCoordinator(store: store)
            let data = Data([1, 2, 3])
            let image = try XCTUnwrap(ClipboardItem.makeImage(pngOrCompressedData: data, width: 1, height: 1))
            let filename = try XCTUnwrap(image.imageBlobFilename)
            try await store.upsert(image, imageData: data)
            let blobs = directory.appendingPathComponent("blobs", isDirectory: false)
            let savedBlobs = directory.appendingPathComponent("saved-blobs")
            try manager.moveItem(at: blobs, to: savedBlobs)
            try Data([0]).write(to: blobs)

            let result = switch operation {
            case .delete: await coordinator.delete(id: image.id)
            case .clearUnpinned: await coordinator.clearUnpinned()
            case .clearAll: await coordinator.clearAll()
            }
            XCTAssertTrue(result.mutationSucceeded)
            XCTAssertTrue(result.blobCleanupPending)
            XCTAssertEqual(coordinator.state.storeError, .blobCleanupFailed)
            XCTAssertTrue(coordinator.state.items.isEmpty)
            let retryWhileBlocked = await coordinator.retryFailedOperation()
            XCTAssertTrue(retryWhileBlocked.blobCleanupPending)

            try manager.removeItem(at: blobs)
            try manager.moveItem(at: savedBlobs, to: blobs)
            // Prime disk measurement without sweeping so the next text capture leaves cleanup to the retry.
            let measured = await store.diskUsageBytes()
            XCTAssertEqual(measured, Int64(data.count))
            let laterCopy = try XCTUnwrap(ClipboardItem.makeText("copied after SQL committed"))
            try await store.upsert(laterCopy)
            let orphan = blobs.appendingPathComponent(filename)
            XCTAssertTrue(manager.fileExists(atPath: orphan.path))

            let retry = await coordinator.retryFailedOperation()
            XCTAssertTrue(retry.mutationSucceeded)
            XCTAssertTrue(retry.loadSucceeded)
            XCTAssertFalse(retry.blobCleanupPending)
            XCTAssertNil(coordinator.state.storeError)
            XCTAssertEqual(coordinator.state.items.map(\.id), [laterCopy.id])
            XCTAssertFalse(manager.fileExists(atPath: orphan.path))
            await store.close()
        }
    }

    func testFailedRefreshRetainsItemsUntilRetrySucceeds() async throws {
        let initial = try makeItems()
        let replacement = try makeItems(prefix: "updated")
        let store = MockClipboardHistoryStore(items: initial)
        let coordinator = ClipboardOperationCoordinator(store: store)
        await loadInitial(initial, into: coordinator)
        await store.replaceItems(replacement)
        await store.failNextLoads(1)

        let failedLoad = await coordinator.load()
        XCTAssertFalse(failedLoad)
        XCTAssertEqual(coordinator.state.items, initial)
        XCTAssertEqual(coordinator.state.storeError, .loadFailed)
        XCTAssertFalse(coordinator.state.hasVerifiedStoreContents)

        let retrySucceeded = await coordinator.load()
        XCTAssertTrue(retrySucceeded)
        XCTAssertEqual(coordinator.state.items, replacement)
        XCTAssertNil(coordinator.state.storeError)
        XCTAssertTrue(coordinator.state.hasVerifiedStoreContents)
    }

    func testDismissingInitialLoadFailureDoesNotConfirmEmptyHistory() async {
        let store = MockClipboardHistoryStore(items: [], loadFailuresRemaining: 1)
        let coordinator = ClipboardOperationCoordinator(store: store)

        let succeeded = await coordinator.load()
        XCTAssertFalse(succeeded)
        coordinator.dismissStoreError()

        XCTAssertNil(coordinator.state.storeError)
        XCTAssertFalse(coordinator.state.hasVerifiedStoreContents)
    }

    func testPanelScopeUsesLoadPanelSummariesSoPinnedNeverCrowdsOutUnpinned() async throws {
        let pinned = try (0..<250).map { index -> ClipboardItem in
            var item = try XCTUnwrap(ClipboardItem.makeText("pinned-\(index)"))
            item.isPinned = true
            return item
        }
        let unpinned = try (0..<200).map { index in
            try XCTUnwrap(ClipboardItem.makeText("unpinned-\(index)"))
        }
        let store = MockClipboardHistoryStore(items: pinned + unpinned)
        let coordinator = ClipboardOperationCoordinator(store: store)
        coordinator.setHistoryScope(.panel)

        let loaded = await coordinator.load(limit: 200)
        let requestedUnpinnedLimit = await store.lastRequestedUnpinnedLimit
        XCTAssertTrue(loaded)
        XCTAssertEqual(requestedUnpinnedLimit, 200)
        XCTAssertEqual(coordinator.state.items.count, 450)
        XCTAssertEqual(coordinator.state.items.filter(\.isPinned).count, 250)
        XCTAssertEqual(coordinator.state.items.filter { !$0.isPinned }.count, 200)
        XCTAssertTrue(coordinator.state.hasVerifiedStoreContents)

        coordinator.setHistoryScope(.firstPage)
        XCTAssertEqual(coordinator.state.items.count, 12)
        XCTAssertFalse(coordinator.state.hasVerifiedStoreContents)
        await coordinator.load(limit: 200)
        let requestedFirstPageLimit = await store.lastRequestedLimit
        XCTAssertEqual(requestedFirstPageLimit, 13)
        XCTAssertEqual(coordinator.state.items.count, 12)
        XCTAssertFalse(coordinator.state.hasVerifiedStoreContents)
    }

    func testStoreFailureMessagesResolveInBothLanguages() {
        for failure in ClipboardStoreFailure.allCases {
            XCTAssertNotEqual(L10n.string(failure.localizationKey, language: .en), failure.localizationKey)
            XCTAssertNotEqual(L10n.string(failure.localizationKey, language: .zhHans), failure.localizationKey)
        }
    }

    private func loadInitial(
        _ items: [ClipboardItem],
        into coordinator: ClipboardOperationCoordinator
    ) async {
        let loaded = await coordinator.load()
        XCTAssertTrue(loaded)
        XCTAssertEqual(coordinator.state.items, items)
    }

    private func makeItems(prefix: String = "entry") throws -> [ClipboardItem] {
        var pinned = try XCTUnwrap(ClipboardItem.makeText("\(prefix)-pinned"))
        pinned.isPinned = true
        let unpinned = try XCTUnwrap(ClipboardItem.makeText("\(prefix)-unpinned"))
        return [pinned, unpinned]
    }
}

private actor MockClipboardHistoryStore: ClipboardHistoryStoring {
    private(set) var lastRequestedLimit: Int?
    private(set) var lastRequestedUnpinnedLimit: Int?
    private var nextResultHook: (@MainActor @Sendable () -> Void)?

    func beforeNextResult(_ hook: @escaping @MainActor @Sendable () -> Void) {
        nextResultHook = hook
    }
    private var items: [ClipboardItem]
    private var loadFailuresRemaining: Int
    private let deleteShouldFail: Bool
    private let clearUnpinnedShouldFail: Bool
    private let clearAllShouldFail: Bool

    init(
        items: [ClipboardItem],
        loadFailuresRemaining: Int = 0,
        deleteShouldFail: Bool = false,
        clearUnpinnedShouldFail: Bool = false,
        clearAllShouldFail: Bool = false
    ) {
        self.items = items
        self.loadFailuresRemaining = loadFailuresRemaining
        self.deleteShouldFail = deleteShouldFail
        self.clearUnpinnedShouldFail = clearUnpinnedShouldFail
        self.clearAllShouldFail = clearAllShouldFail
    }

    func loadRecentSummaries(limit: Int) async throws -> [ClipboardItem] {
        lastRequestedLimit = limit
        let hook = nextResultHook
        nextResultHook = nil
        await hook?()
        if loadFailuresRemaining > 0 {
            loadFailuresRemaining -= 1
            throw MockStoreError.failure
        }
        return Array(items.prefix(limit))
    }

    func loadPanelSummaries(unpinnedLimit: Int) async throws -> [ClipboardItem] {
        lastRequestedUnpinnedLimit = unpinnedLimit
        let hook = nextResultHook
        nextResultHook = nil
        await hook?()
        if loadFailuresRemaining > 0 {
            loadFailuresRemaining -= 1
            throw MockStoreError.failure
        }
        let pinned = items.filter(\.isPinned)
        let unpinned = items.filter { !$0.isPinned }.prefix(max(0, unpinnedLimit))
        return pinned + unpinned
    }

    func searchSummaries(query: String, category: ClipboardFilterCategory) async throws -> [ClipboardItem] {
        ClipboardSearchEngine.filter(items, query: query, category: category).map { $0.lightweightSummary() }
    }

    func delete(id: UUID) async throws {
        guard !deleteShouldFail else { throw MockStoreError.failure }
        items.removeAll { $0.id == id }
    }

    func clearUnpinned() async throws {
        guard !clearUnpinnedShouldFail else { throw MockStoreError.failure }
        items.removeAll { !$0.isPinned }
    }

    func clearAll() async throws {
        guard !clearAllShouldFail else { throw MockStoreError.failure }
        items = []
    }

    func replaceItems(_ replacement: [ClipboardItem]) {
        items = replacement
    }

    func insert(_ item: ClipboardItem) {
        items.append(item)
    }

    func failNextLoads(_ count: Int) {
        loadFailuresRemaining = count
    }
}

private enum MockStoreError: Error {
    case failure
}

private actor CommittedCleanupStore: ClipboardHistoryStoring, ClipboardBlobCleanupRetrying {
    private(set) var items: [ClipboardItem]
    private(set) var deleteCalls = 0
    private(set) var cleanupRetries = 0
    private var cleanupFailuresRemaining = 1

    init(items: [ClipboardItem]) {
        self.items = items
    }

    func loadRecentSummaries(limit: Int) async throws -> [ClipboardItem] {
        Array(items.prefix(limit))
    }

    func loadPanelSummaries(unpinnedLimit: Int) async throws -> [ClipboardItem] {
        let pinned = items.filter(\.isPinned)
        let unpinned = items.filter { !$0.isPinned }.prefix(max(0, unpinnedLimit))
        return pinned + unpinned
    }

    func searchSummaries(query: String, category: ClipboardFilterCategory) async throws -> [ClipboardItem] {
        ClipboardSearchEngine.filter(items, query: query, category: category)
    }

    func delete(id: UUID) async throws {
        deleteCalls += 1
        items.removeAll { $0.id == id }
        if cleanupFailuresRemaining > 0 {
            cleanupFailuresRemaining -= 1
            throw ClipboardCommittedMutationError()
        }
    }

    func clearUnpinned() async throws {
        items.removeAll { !$0.isPinned }
    }

    func clearAll() async throws {
        items.removeAll()
    }

    func retryPendingBlobCleanup() async throws {
        cleanupRetries += 1
        if cleanupFailuresRemaining > 0 {
            cleanupFailuresRemaining -= 1
            throw MockStoreError.failure
        }
    }

    func insert(_ item: ClipboardItem) {
        items.append(item)
    }
}

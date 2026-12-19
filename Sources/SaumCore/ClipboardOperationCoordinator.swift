import Foundation

/// Architecture: coordinates actor-backed clipboard mutations with UI-facing state and retry intent.
/// Invariants: mutation errors survive refreshes, and verified contents can remain after a failed reload.
/// Troubleshooting: inspect mutation and reload results separately because a committed change can outlive a failed refresh.
public protocol ClipboardHistoryStoring: Sendable {
    func loadRecentSummaries(limit: Int) async throws -> [ClipboardItem]
    func delete(id: UUID) async throws
    func clearUnpinned() async throws
    func clearAll() async throws
}

public enum ClipboardStoreFailure: String, CaseIterable, Equatable, Sendable {
    case loadFailed
    case deleteFailed
    case clearUnpinnedFailed
    case clearAllFailed

    public var localizationKey: String {
        "clipboard.store_error.\(rawValue.snakeCase)"
    }

    var isMutationFailure: Bool {
        self != .loadFailed
    }
}

public struct ClipboardHistoryOperationState: Equatable, Sendable {
    public private(set) var items: [ClipboardItem] = []
    public private(set) var storeError: ClipboardStoreFailure?
    public private(set) var hasVerifiedStoreContents = false

    mutating func loadSucceeded(_ items: [ClipboardItem], preservingError: Bool = false) {
        self.items = items
        if !preservingError {
            storeError = nil
        }
        hasVerifiedStoreContents = true
    }

    mutating func loadFailed(preservingVerifiedContents: Bool = false) {
        if storeError?.isMutationFailure != true {
            storeError = .loadFailed
        }
        if !preservingVerifiedContents {
            hasVerifiedStoreContents = false
        }
    }

    mutating func mutationFailed(_ failure: ClipboardStoreFailure) {
        storeError = failure
        hasVerifiedStoreContents = false
    }

    mutating func deleteSucceeded(id: UUID) {
        items.removeAll { $0.id == id }
        storeError = nil
    }

    mutating func clearUnpinnedSucceeded() {
        items.removeAll { !$0.isPinned }
        storeError = nil
    }

    mutating func clearAllSucceeded() {
        items = []
        storeError = nil
        hasVerifiedStoreContents = true
    }

    mutating func dismissStoreError() {
        storeError = nil
    }
}

public struct ClipboardHistoryOperationResult: Equatable, Sendable {
    public let mutationSucceeded: Bool
    public let loadSucceeded: Bool

    public init(mutationSucceeded: Bool, loadSucceeded: Bool) {
        self.mutationSucceeded = mutationSucceeded
        self.loadSucceeded = loadSucceeded
    }
}

@MainActor
public final class ClipboardOperationCoordinator {
    private enum FailedMutation: Equatable {
        case delete(UUID)
        case clearUnpinned
        case clearAll

        var failure: ClipboardStoreFailure {
            switch self {
            case .delete: .deleteFailed
            case .clearUnpinned: .clearUnpinnedFailed
            case .clearAll: .clearAllFailed
            }
        }
    }

    private let store: any ClipboardHistoryStoring
    private var lastFailedMutation: FailedMutation?
    public private(set) var state = ClipboardHistoryOperationState()

    public init(store: any ClipboardHistoryStoring) {
        self.store = store
    }

    @discardableResult
    public func load(
        limit: Int = 500,
        preservingVerifiedContentsOnFailure: Bool = false,
        preservingErrorOnSuccess: Bool = false
    ) async -> Bool {
        do {
            state.loadSucceeded(
                try await store.loadRecentSummaries(limit: limit),
                preservingError: preservingErrorOnSuccess
            )
            return true
        } catch {
            state.loadFailed(preservingVerifiedContents: preservingVerifiedContentsOnFailure)
            return false
        }
    }

    public func recordLoadFailure() {
        state.loadFailed()
    }

    @discardableResult
    public func delete(id: UUID, limit: Int = 500) async -> ClipboardHistoryOperationResult {
        await performMutation(.delete(id), limit: limit)
    }

    @discardableResult
    public func clearUnpinned(limit: Int = 500) async -> ClipboardHistoryOperationResult {
        await performMutation(.clearUnpinned, limit: limit)
    }

    @discardableResult
    public func clearAll(limit: Int = 500) async -> ClipboardHistoryOperationResult {
        await performMutation(.clearAll, limit: limit)
    }

    @discardableResult
    public func retryFailedOperation(limit: Int = 500) async -> ClipboardHistoryOperationResult {
        switch lastFailedMutation {
        case .delete(let id):
            return await delete(id: id, limit: limit)
        case .clearUnpinned:
            return await clearUnpinned(limit: limit)
        case .clearAll:
            return await clearAll(limit: limit)
        case nil:
            return ClipboardHistoryOperationResult(
                mutationSucceeded: true,
                loadSucceeded: await load(limit: limit)
            )
        }
    }

    public func dismissStoreError() {
        lastFailedMutation = nil
        state.dismissStoreError()
    }

    private func mutationFailed(
        _ failure: ClipboardStoreFailure,
        limit: Int
    ) async -> ClipboardHistoryOperationResult {
        state.mutationFailed(failure)
        let loadSucceeded = await load(limit: limit, preservingErrorOnSuccess: true)
        return ClipboardHistoryOperationResult(mutationSucceeded: false, loadSucceeded: loadSucceeded)
    }

    private func performMutation(
        _ mutation: FailedMutation,
        limit: Int
    ) async -> ClipboardHistoryOperationResult {
        do {
            switch mutation {
            case .delete(let id):
                try await store.delete(id: id)
                state.deleteSucceeded(id: id)
            case .clearUnpinned:
                try await store.clearUnpinned()
                state.clearUnpinnedSucceeded()
            case .clearAll:
                try await store.clearAll()
                state.clearAllSucceeded()
            }
            lastFailedMutation = nil
            let loadSucceeded = await load(limit: limit, preservingVerifiedContentsOnFailure: true)
            return ClipboardHistoryOperationResult(mutationSucceeded: true, loadSucceeded: loadSucceeded)
        } catch {
            lastFailedMutation = mutation
            return await mutationFailed(mutation.failure, limit: limit)
        }
    }
}

private extension String {
    var snakeCase: String {
        reduce(into: "") { result, character in
            if character.isUppercase {
                result.append("_")
                result.append(character.lowercased())
            } else {
                result.append(character)
            }
        }
    }
}

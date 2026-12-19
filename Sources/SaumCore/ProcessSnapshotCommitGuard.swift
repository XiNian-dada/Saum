import Foundation

/// Architecture: issues revision tokens for asynchronous process samples, sorting, and display derivation.
/// Invariants: commits must match lifecycle and input epochs, and reclaim invalidates outstanding work.
/// Troubleshooting: compare token and current revisions when stale results are rejected after cache cleanup.
/// Orders commits by full-request generation, snapshot generation, sort revision, and display-input revision.
/// Reclaim advances the lifecycle epoch first, so stale async work cannot restore trimmed caches.
public struct ProcessSnapshotCommitGuard: Sendable, Equatable {
    public struct FullSampleToken: Sendable, Equatable {
        public let lifecycleEpoch: UInt64
        public let requestID: UInt64
        public let sortRevision: UInt64
    }

    public struct SortRebuildToken: Sendable, Equatable {
        public let lifecycleEpoch: UInt64
        public let snapshotGeneration: UInt64
        public let sortRevision: UInt64
        public let displayInputRevision: UInt64
    }

    public struct DisplayDeriveToken: Sendable, Equatable {
        public let lifecycleEpoch: UInt64
        public let snapshotGeneration: UInt64
        public let sortRevision: UInt64
        public let committedSortRevision: UInt64
        public let displayInputRevision: UInt64
        public let deriveRequestID: UInt64
    }

    public private(set) var lifecycleEpoch: UInt64 = 0
    public private(set) var snapshotGeneration: UInt64 = 0
    public private(set) var sortRevision: UInt64 = 0
    public private(set) var committedSortRevision: UInt64 = 0
    public private(set) var displayInputRevision: UInt64 = 0
    public private(set) var committedDisplayInputRevision: UInt64 = 0
    private var nextRequestID: UInt64 = 0
    private var latestRequestID: UInt64 = 0
    private var latestDeriveRequestID: UInt64 = 0

    public init() {}

    public mutating func beginFullSample() -> FullSampleToken {
        nextRequestID &+= 1
        latestRequestID = nextRequestID
        return FullSampleToken(
            lifecycleEpoch: lifecycleEpoch,
            requestID: latestRequestID,
            sortRevision: sortRevision
        )
    }

    public mutating func commitFullSample(
        token: FullSampleToken,
        isPopoverOpen: Bool,
        builtSortRevision: UInt64? = nil
    ) -> Bool {
        guard isPopoverOpen,
              token.lifecycleEpoch == lifecycleEpoch,
              token.requestID == latestRequestID else {
            return false
        }
        snapshotGeneration &+= 1
        if let builtSortRevision {
            committedSortRevision = builtSortRevision
        }
        return true
    }

    public func isSortCurrent(for token: FullSampleToken) -> Bool {
        token.sortRevision == sortRevision
    }

    public mutating func beginSortRebuild() -> SortRebuildToken {
        sortRevision &+= 1
        return SortRebuildToken(
            lifecycleEpoch: lifecycleEpoch,
            snapshotGeneration: snapshotGeneration,
            sortRevision: sortRevision,
            displayInputRevision: displayInputRevision
        )
    }

    public func canCommitSortRebuild(token: SortRebuildToken) -> Bool {
        token.lifecycleEpoch == lifecycleEpoch
            && token.snapshotGeneration == snapshotGeneration
            && token.sortRevision == sortRevision
    }

    public mutating func commitSortRebuild(token: SortRebuildToken) -> Bool {
        guard canCommitSortRebuild(token: token) else {
            return false
        }
        committedSortRevision = token.sortRevision
        return true
    }

    @discardableResult
    public mutating func noteDisplayInputChanged() -> UInt64 {
        displayInputRevision &+= 1
        return displayInputRevision
    }

    public mutating func beginDisplayDerivation() -> DisplayDeriveToken {
        latestDeriveRequestID &+= 1
        return DisplayDeriveToken(
            lifecycleEpoch: lifecycleEpoch,
            snapshotGeneration: snapshotGeneration,
            sortRevision: sortRevision,
            committedSortRevision: committedSortRevision,
            displayInputRevision: displayInputRevision,
            deriveRequestID: latestDeriveRequestID
        )
    }

    public mutating func commitDisplayDerivation(token: DisplayDeriveToken) -> Bool {
        guard token.lifecycleEpoch == lifecycleEpoch,
              token.snapshotGeneration == snapshotGeneration,
              token.sortRevision == sortRevision,
              token.committedSortRevision == committedSortRevision,
              token.displayInputRevision == displayInputRevision,
              token.deriveRequestID == latestDeriveRequestID else {
            return false
        }
        committedDisplayInputRevision = token.displayInputRevision
        return true
    }

    public func canCommitBundledDisplay(displayInputRevision builtRevision: UInt64) -> Bool {
        builtRevision == displayInputRevision
    }

    public mutating func markBundledDisplayCommitted(displayInputRevision builtRevision: UInt64) {
        latestDeriveRequestID &+= 1
        committedDisplayInputRevision = builtRevision
    }

    public mutating func invalidateOnReclaim() {
        lifecycleEpoch &+= 1
        snapshotGeneration &+= 1
        displayInputRevision &+= 1
        latestDeriveRequestID &+= 1
        committedDisplayInputRevision = displayInputRevision
    }
}


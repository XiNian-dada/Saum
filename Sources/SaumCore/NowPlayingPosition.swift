import Foundation

/// A seek invalidates reads started both before the command and while the player was handling it.
package struct NowPlayingPositionGate: Sendable {
    private var revisions: [NowPlayingSource: UInt64] = [:]
    private var pending: NowPlayingSource?

    package init() {}

    package mutating func beginSeek(for source: NowPlayingSource) {
        revisions[source, default: 0] &+= 1
        pending = source
    }

    package mutating func finishSeek() {
        guard let source = pending else { return }
        revisions[source, default: 0] &+= 1
        pending = nil
    }

    package func isSeeking(_ source: NowPlayingSource) -> Bool { pending == source }

    package func accepts(read: Self, for source: NowPlayingSource) -> Bool {
        read.revisions[source] == revisions[source] && !isSeeking(source)
    }
}

/// Keep the player clock anchored to the sample, including during slow artwork decoding.
package struct NowPlayingPositionSample: Sendable {
    let elapsed: TimeInterval
    let sampledAt: Date

    package init?(elapsed: TimeInterval?, sampledAt: Date) {
        guard let elapsed, elapsed.isFinite, elapsed >= 0 else { return nil }
        self.elapsed = elapsed
        self.sampledAt = sampledAt
    }

    package func applying(to current: NowPlayingTrack, requestedFor track: NowPlayingTrack) -> NowPlayingTrack? {
        guard current.source == track.source, current.trackID == track.trackID,
              current.snapshotDate == track.snapshotDate, sampledAt >= current.snapshotDate else { return nil }
        return current.updating(elapsed: elapsed, snapshotDate: sampledAt)
    }
}

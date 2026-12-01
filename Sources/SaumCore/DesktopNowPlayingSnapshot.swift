import Foundation

/// A per-client sample returned by macOS MediaRemote for the validated QQ Music process.
package struct DesktopNowPlayingSnapshot: Decodable, Sendable, Equatable {
    package let bundleIdentifier: String
    package let processIdentifier: Int32
    package let title: String
    package let artist: String
    package let album: String
    package let duration: TimeInterval
    package let elapsedTime: TimeInterval
    package let playbackRate: Double
    package let timestamp: TimeInterval
}

/// Result envelope distinguishes an inactive QQ client from a temporarily unavailable private API.
package struct DesktopNowPlayingResponse: Decodable, Sendable, Equatable {
    package enum Status: String, Decodable, Sendable {
        case available, inactive, unavailable
    }

    package let status: Status
    package let snapshot: DesktopNowPlayingSnapshot?
}

import Foundation

/// Errors produced by the bounded streaming HTTP fetcher.
public enum BoundedHTTPFetchError: Error, Sendable, Equatable {
    case invalidResponse
    case unacceptableStatus(Int)
    case contentLengthExceedsLimit(expected: Int64, limit: Int)
    case responseExceedsLimit(limit: Int)
}

/// Streams an HTTP response into memory while enforcing a hard byte limit.
/// The response body is never allowed to grow beyond `limit`.
public enum BoundedHTTPFetcher {
    public static func fetch(
        _ request: URLRequest,
        in session: URLSession,
        limit: Int,
        acceptableStatusCodes: ClosedRange<Int> = 200...299
    ) async throws -> Data {
        precondition(limit >= 0, "limit must be non-negative")
        let (bytes, response) = try await session.bytes(for: request)
        var completedNormally = false
        defer {
            if !completedNormally {
                bytes.task.cancel()
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw BoundedHTTPFetchError.invalidResponse
        }
        guard acceptableStatusCodes.contains(http.statusCode) else {
            throw BoundedHTTPFetchError.unacceptableStatus(http.statusCode)
        }
        if http.expectedContentLength >= 0, http.expectedContentLength > Int64(limit) {
            throw BoundedHTTPFetchError.contentLengthExceedsLimit(
                expected: http.expectedContentLength,
                limit: limit
            )
        }

        var data = Data()
        data.reserveCapacity(min(limit, max(0, Int(http.expectedContentLength))))
        for try await byte in bytes {
            try Task.checkCancellation()
            if data.count == limit {
                throw BoundedHTTPFetchError.responseExceedsLimit(limit: limit)
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        completedNormally = true
        return data
    }
}

/// Pure request ownership state used by the weather monitor to reject stale work.
public struct WeatherFetchHandle: Sendable, Equatable {
    public let generation: UInt64
    public let token: UInt64
    public let coordinateKey: String

    public init(generation: UInt64, token: UInt64, coordinateKey: String) {
        self.generation = generation
        self.token = token
        self.coordinateKey = coordinateKey
    }
}

public struct WeatherFetchGenerationState: Sendable, Equatable {
    public private(set) var configurationGeneration: UInt64 = 0
    public private(set) var activeFetchToken: UInt64?
    private var nextToken: UInt64 = 0

    public init() {}

    @discardableResult
    public mutating func configurationChanged() -> UInt64 {
        configurationGeneration &+= 1
        activeFetchToken = nil
        return configurationGeneration
    }

    public mutating func beginFetch(coordinateKey: String) -> WeatherFetchHandle {
        nextToken &+= 1
        let handle = WeatherFetchHandle(
            generation: configurationGeneration,
            token: nextToken,
            coordinateKey: coordinateKey
        )
        activeFetchToken = handle.token
        return handle
    }

    public mutating func bindCoordinateKey(_ coordinateKey: String, for handle: WeatherFetchHandle) -> WeatherFetchHandle? {
        guard handle.generation == configurationGeneration,
              activeFetchToken == handle.token else {
            return nil
        }
        return WeatherFetchHandle(
            generation: handle.generation,
            token: handle.token,
            coordinateKey: coordinateKey
        )
    }

    public func isCurrent(_ handle: WeatherFetchHandle, coordinateKey: String) -> Bool {
        handle.generation == configurationGeneration
            && handle.coordinateKey == coordinateKey
            && activeFetchToken == handle.token
    }

    @discardableResult
    public mutating func finish(_ handle: WeatherFetchHandle) -> Bool {
        guard activeFetchToken == handle.token else { return false }
        activeFetchToken = nil
        return true
    }

    public mutating func stop() {
        configurationGeneration &+= 1
        activeFetchToken = nil
    }
}

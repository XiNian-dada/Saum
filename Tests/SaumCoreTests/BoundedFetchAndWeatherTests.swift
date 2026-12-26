import Foundation
import os
import XCTest
@testable import SaumCore

final class BoundedFetchAndWeatherTests: XCTestCase {
    private func request() -> URLRequest { URLRequest(url: URL(string: "https://test.invalid/stream")!) }

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BoundedTestURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func waitForStop(timeoutMs: Int = 500) async -> Bool {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            if BoundedTestURLProtocol.lastStopped { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return BoundedTestURLProtocol.lastStopped
    }

    func testExactLimitPassesAndOneByteOverLimitIsRejected() async throws {
        BoundedTestURLProtocol.handler = .init(status: 200, body: Data(repeating: 7, count: 64 * 1024))
        let exact = try await BoundedHTTPFetcher.fetch(request(), in: session(), limit: 64 * 1024)
        XCTAssertEqual(exact.count, 64 * 1024)

        BoundedTestURLProtocol.handler = .init(status: 200, body: Data(repeating: 7, count: 256 * 1024))
        let largerExact = try await BoundedHTTPFetcher.fetch(request(), in: session(), limit: 256 * 1024)
        XCTAssertEqual(largerExact.count, 256 * 1024)

        BoundedTestURLProtocol.handler = .init(status: 200, body: Data(repeating: 7, count: 256 * 1024 + 1), sendContentLength: true)
        do {
            _ = try await BoundedHTTPFetcher.fetch(request(), in: session(), limit: 256 * 1024)
            XCTFail("expected bounded fetch to reject oversized Content-Length")
        } catch let error as BoundedHTTPFetchError {
            XCTAssertEqual(error, .contentLengthExceedsLimit(expected: 256 * 1024 + 1, limit: 256 * 1024))
        }
        let stoppedAfterHeader = await waitForStop()
        XCTAssertTrue(stoppedAfterHeader)

        BoundedTestURLProtocol.handler = .init(status: 200, body: Data(repeating: 7, count: 256 * 1024 + 1), sendContentLength: false)
        do {
            _ = try await BoundedHTTPFetcher.fetch(request(), in: session(), limit: 256 * 1024)
            XCTFail("expected bounded fetch to reject the extra streamed byte")
        } catch let error as BoundedHTTPFetchError {
            XCTAssertEqual(error, .responseExceedsLimit(limit: 256 * 1024))
        }
        let stoppedAfterStream = await waitForStop()
        XCTAssertTrue(stoppedAfterStream)
    }

    func testChunkedAndSmallOrMissingContentLengthAreStillBounded() async throws {
        BoundedTestURLProtocol.handler = .init(status: 200, body: Data(repeating: 1, count: 65 * 1024), contentLength: 1, sendContentLength: true, chunked: false)
        do {
            _ = try await BoundedHTTPFetcher.fetch(request(), in: session(), limit: 64 * 1024)
            XCTFail("expected lying small Content-Length response to be bounded")
        } catch let error as BoundedHTTPFetchError {
            XCTAssertEqual(error, .responseExceedsLimit(limit: 64 * 1024))
        }

        BoundedTestURLProtocol.handler = .init(status: 200, body: Data(repeating: 1, count: 65 * 1024), sendContentLength: false, chunked: true)
        do {
            _ = try await BoundedHTTPFetcher.fetch(request(), in: session(), limit: 64 * 1024)
            XCTFail("expected chunked response to be bounded")
        } catch let error as BoundedHTTPFetchError {
            XCTAssertEqual(error, .responseExceedsLimit(limit: 64 * 1024))
        }

        BoundedTestURLProtocol.handler = .init(status: 200, body: Data(repeating: 1, count: 65 * 1024), sendContentLength: false, chunked: false)
        do {
            _ = try await BoundedHTTPFetcher.fetch(request(), in: session(), limit: 64 * 1024)
            XCTFail("expected response without Content-Length to be bounded")
        } catch let error as BoundedHTTPFetchError {
            XCTAssertEqual(error, .responseExceedsLimit(limit: 64 * 1024))
        }
    }

    func testOversizedAdvertisedLengthAndNon2xxAreRejectedBeforeBody() async throws {
        BoundedTestURLProtocol.handler = .init(status: 200, body: Data(repeating: 1, count: 10), contentLength: 65 * 1024, sendContentLength: true)
        do {
            _ = try await BoundedHTTPFetcher.fetch(request(), in: session(), limit: 64 * 1024)
            XCTFail("expected advertised length rejection")
        } catch let error as BoundedHTTPFetchError {
            XCTAssertEqual(error, .contentLengthExceedsLimit(expected: 65 * 1024, limit: 64 * 1024))
        }

        BoundedTestURLProtocol.handler = .init(status: 503, body: Data(repeating: 1, count: 10))
        do {
            _ = try await BoundedHTTPFetcher.fetch(request(), in: session(), limit: 64 * 1024, acceptableStatusCodes: 200...299)
            XCTFail("expected status rejection")
        } catch let error as BoundedHTTPFetchError {
            XCTAssertEqual(error, .unacceptableStatus(503))
        }
    }

    func testTaskCancellationStopsStreamingRequest() async throws {
        BoundedTestURLProtocol.handler = .init(status: 200, body: Data(repeating: 3, count: 256 * 1024), delay: 0.05)
        let req = request()
        let sess = session()
        let task = Task { try await BoundedHTTPFetcher.fetch(req, in: sess, limit: 512 * 1024) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cancelled)
        }
        let stoppedAfterCancel = await waitForStop()
        XCTAssertTrue(stoppedAfterCancel)
    }

    func testGenerationInvalidatesOldHandleAndProtectsNewHandle() {
        var state = WeatherFetchGenerationState()
        let old = state.beginFetch(coordinateKey: "A")
        XCTAssertTrue(state.isCurrent(old, coordinateKey: "A"))
        state.configurationChanged()
        let new = state.beginFetch(coordinateKey: "B")
        XCTAssertFalse(state.isCurrent(old, coordinateKey: "A"))
        XCTAssertTrue(state.isCurrent(new, coordinateKey: "B"))
        state.finish(old)
        XCTAssertEqual(state.activeFetchToken, new.token)
        state.finish(new)
        XCTAssertNil(state.activeFetchToken)
    }

    func testStopInvalidatesAndCancelsActiveHandle() {
        var state = WeatherFetchGenerationState()
        let handle = state.beginFetch(coordinateKey: "B")
        state.stop()
        XCTAssertFalse(state.isCurrent(handle, coordinateKey: "B"))
        XCTAssertNil(state.activeFetchToken)
    }

    func testRedirectPolicyAllowsSameHostHTTPSAndRejectsCrossHostOrDowngrade() {
        let origin = URL(string: "https://api.open-meteo.com/v1/forecast")!
        XCTAssertTrue(BoundedHTTPFetcher.isAllowedRedirect(
            from: origin,
            to: URL(string: "https://API.OPEN-METEO.COM/v2/forecast")!
        ))
        XCTAssertFalse(BoundedHTTPFetcher.isAllowedRedirect(
            from: origin,
            to: URL(string: "http://api.open-meteo.com/v1/forecast")!
        ))
        XCTAssertFalse(BoundedHTTPFetcher.isAllowedRedirect(
            from: origin,
            to: URL(string: "https://127.0.0.1/secret")!
        ))
        XCTAssertFalse(BoundedHTTPFetcher.isAllowedRedirect(
            from: origin,
            to: URL(string: "https://evil.example/redirect")!
        ))
        XCTAssertTrue(BoundedHTTPFetcher.isAllowedRedirect(
            from: origin,
            to: URL(string: "https://cdn.open-meteo.com/data")!,
            allowedHosts: ["cdn.open-meteo.com"]
        ))
    }

    func testRedirectDiagnosticsKeepOnlyTargetHostAndPort() {
        let target = URL(string: "https://user@evil.example:8443/redirect?token=secret#fragment")!
        let description = BoundedHTTPFetcher.redirectTargetDescription(for: target)

        XCTAssertEqual(description, "evil.example:8443")
        XCTAssertFalse(description.contains("/"))
        XCTAssertFalse(description.contains("?"))
        XCTAssertFalse(description.contains("secret"))
        XCTAssertEqual(BoundedHTTPFetcher.redirectTargetDescription(for: nil), "missing")
    }

    func testTransportErrorsDropRequestURLBeforeAndDuringStreaming() async throws {
        let url = URL(string: "https://test.invalid/stream?city=private-test-city")!
        for point in [BoundedTestURLProtocol.FailurePoint.beforeResponse, .duringBody] {
            BoundedTestURLProtocol.handler = .init(status: 200, body: Data([1, 2]), failure: point)
            do {
                _ = try await BoundedHTTPFetcher.fetch(URLRequest(url: url), in: session(), limit: 1024)
                XCTFail("Expected a transport error")
            } catch let failure as URLError {
                XCTAssertEqual(failure.code, .networkConnectionLost)
                XCTAssertNil(failure.failingURL)
                XCTAssertNil((failure as NSError).userInfo[NSURLErrorFailingURLStringErrorKey])
                XCTAssertFalse(String(describing: (failure as NSError).userInfo).contains("private-test-city"))
            }
        }
    }
}

private final class BoundedTestURLProtocol: URLProtocol, @unchecked Sendable {
    enum FailurePoint: Sendable { case beforeResponse, duringBody }

    struct Handler: Sendable {
        let status: Int
        let body: Data
        var contentLength: Int? = nil
        var sendContentLength = true
        var chunked = false
        var delay: TimeInterval = 0
        var failure: FailurePoint?
    }
    private struct SharedState: Sendable {
        var handler = Handler(status: 200, body: Data())
        var lastStopped = false
    }

    private static let sharedState = OSAllocatedUnfairLock(initialState: SharedState())
    private static let deliveryQueue = DispatchQueue(label: "SaumCoreTests.BoundedTestURLProtocol", qos: .userInitiated)

    static var handler: Handler {
        get { sharedState.withLock { $0.handler } }
        set {
            sharedState.withLock { state in
                state.handler = newValue
                state.lastStopped = false
            }
        }
    }

    static var lastStopped: Bool {
        sharedState.withLock { $0.lastStopped }
    }

    private let instanceStopped = OSAllocatedUnfairLock(initialState: false)

    private func isStopped() -> Bool {
        instanceStopped.withLock { $0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func failWithRequestURL() {
        guard let url = request.url else { return }
        let error = URLError(.networkConnectionLost, userInfo: [
            NSURLErrorFailingURLErrorKey: url,
            NSURLErrorFailingURLStringErrorKey: url.absoluteString,
            NSLocalizedDescriptionKey: url.absoluteString
        ])
        client?.urlProtocol(self, didFailWithError: error)
    }

    override func startLoading() {
        instanceStopped.withLock { $0 = false }
        let h = Self.sharedState.withLock { state -> Handler in
            state.lastStopped = false
            return state.handler
        }
        if h.failure == .beforeResponse {
            failWithRequestURL()
            return
        }
        var headers = [String: String]()
        if h.sendContentLength {
            headers["Content-Length"] = String(h.contentLength ?? h.body.count)
        }
        if h.chunked {
            headers["Transfer-Encoding"] = "chunked"
            headers.removeValue(forKey: "Content-Length")
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: h.status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if h.failure == .duringBody {
            client?.urlProtocol(self, didLoad: Data(h.body.prefix(1)))
            failWithRequestURL()
            return
        }

        let body = h.body
        let delay = h.delay
        Self.deliveryQueue.async { [weak self] in
            guard let self else { return }
            for chunk in stride(from: 0, to: body.count, by: 4096) {
                if self.isStopped() { return }
                if delay > 0 {
                    Thread.sleep(forTimeInterval: delay)
                    if self.isStopped() { return }
                }
                let end = min(chunk + 4096, body.count)
                self.client?.urlProtocol(self, didLoad: body.subdata(in: chunk..<end))
            }
            if !self.isStopped() {
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {
        instanceStopped.withLock { $0 = true }
        Self.sharedState.withLock { $0.lastStopped = true }
    }
}

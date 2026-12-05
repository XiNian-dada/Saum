import Foundation
import SaumCore

enum AppUpdateFetchError: Error, Sendable {
    case invalidResponse
    case rateLimited
    case httpStatus(Int)
    case responseTooLarge
    case decodeFailed
    case networkFailed(String)
}

/// Zero-polling, bounded-size GitHub Releases client for on-demand and 24h throttled update checks.
enum AppUpdateChecker {
    static let maxResponseBytes = 262_144

    static func fetchReleases(userAgentVersion: String) async -> Result<[GitHubReleasePayload], AppUpdateFetchError> {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: AppUpdateEvaluator.releasesEndpoint)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Saum/\(userAgentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(.invalidResponse)
            }
            if http.statusCode == 403 || http.statusCode == 429 {
                return .failure(.rateLimited)
            }
            guard (200...299).contains(http.statusCode) else {
                return .failure(.httpStatus(http.statusCode))
            }

            if let expectedLength = http.expectedContentLength > 0 ? Int(http.expectedContentLength) : nil,
               expectedLength > maxResponseBytes {
                return .failure(.responseTooLarge)
            }

            var data = Data()
            data.reserveCapacity(min(maxResponseBytes, 32_768))
            for try await byte in bytes {
                if data.count >= maxResponseBytes {
                    return .failure(.responseTooLarge)
                }
                data.append(byte)
            }

            do {
                let decoded = try JSONDecoder().decode([GitHubReleasePayload].self, from: data)
                return .success(decoded)
            } catch {
                return .failure(.decodeFailed)
            }
        } catch is CancellationError {
            return .failure(.networkFailed("cancelled"))
        } catch {
            return .failure(.networkFailed(error.localizedDescription))
        }
    }
}

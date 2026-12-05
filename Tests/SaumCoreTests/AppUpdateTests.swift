import XCTest
@testable import SaumCore

final class AppUpdateTests: XCTestCase {
    func testSemVerParsingComparisonAndCodenameDisplay() throws {
        let v071 = try XCTUnwrap(AppVersionInfo(parsing: "v0.7.1"))
        let v100Beta1 = try XCTUnwrap(AppVersionInfo(parsing: "v1.0.0-beta.1"))
        let v100Beta2 = try XCTUnwrap(AppVersionInfo(parsing: "1.0.0-beta.2"))
        let v100Beta10 = try XCTUnwrap(AppVersionInfo(parsing: "v1.0.0-beta.10"))
        let v100RC1 = try XCTUnwrap(AppVersionInfo(parsing: "v1.0.0-rc.1"))
        let v100 = try XCTUnwrap(AppVersionInfo(parsing: "v1.0.0"))
        let v101 = try XCTUnwrap(AppVersionInfo(parsing: "v1.0.1"))
        let v110Beta1 = try XCTUnwrap(AppVersionInfo(parsing: "v1.1.0-beta.1"))
        let v110 = try XCTUnwrap(AppVersionInfo(parsing: "v1.1.0"))

        XCTAssertTrue(v071 < v100Beta1)
        XCTAssertTrue(v100Beta1 < v100Beta2)
        XCTAssertTrue(v100Beta2 < v100Beta10)
        XCTAssertTrue(v100Beta10 < v100RC1)
        XCTAssertTrue(v100RC1 < v100)
        XCTAssertTrue(v100 < v101)
        XCTAssertTrue(v101 < v110Beta1)
        XCTAssertTrue(v110Beta1 < v110)

        XCTAssertEqual(v100.displayName(codename: "Primrose"), "Primrose 1.0")
        XCTAssertEqual(v101.displayName(codename: "Primrose"), "Primrose 1.0.1")
        XCTAssertEqual(v110.displayName(codename: "Primrose"), "Primrose 1.1")
        XCTAssertEqual(v110Beta1.displayName(codename: "Primrose"), "Primrose 1.1-beta.1")
        XCTAssertEqual(v071.displayName(codename: nil), "v0.7.1")

        XCTAssertEqual(
            AppVersionInfo.extractCodename(fromReleaseTitle: "Saum Primrose 1.0 (v1.0.0) — The Edge, refined."),
            "Primrose"
        )
        XCTAssertEqual(
            AppVersionInfo.extractCodename(fromReleaseTitle: "Saum Primrose 1.1-beta.1 — Preview"),
            "Primrose"
        )
        XCTAssertNil(AppVersionInfo.extractCodename(fromReleaseTitle: "Saum v0.7.1 — The Edge, refined."))
        XCTAssertNil(AppVersionInfo(parsing: "not-a-version"))
    }

    func testChannelSelectionFiltersDraftsPrereleasesMatchesArchAndRespectsSkip() throws {
        let current = try XCTUnwrap(AppVersionInfo(parsing: "1.0.0"))

        let releases: [GitHubReleasePayload] = [
            GitHubReleasePayload(
                tagName: "v1.2.0",
                name: "Saum Primrose 1.2 (v1.2.0)",
                draft: true,
                prerelease: false,
                htmlURL: "https://github.com/XiNian-dada/Saum/releases/tag/v1.2.0"
            ),
            GitHubReleasePayload(
                tagName: "v1.1.0-beta.2",
                name: "Saum Primrose 1.1-beta.2 (v1.1.0-beta.2) — The Edge, refined.",
                body: "## Saum Primrose 1.1-beta.2\n- Added GitHub update checker\n- Polished Notch springs\n\n### Downloads\n- arm64\n\n### SHA-256 Checksums\n```text\nabc123\n```",
                draft: false,
                prerelease: true,
                htmlURL: "https://github.com/XiNian-dada/Saum/releases/tag/v1.1.0-beta.2",
                publishedAt: "2026-12-06T12:00:00Z",
                assets: [
                    GitHubReleaseAsset(
                        name: "Saum-1.1.0-beta.2-macos-arm64.dmg",
                        browserDownloadURL: "https://github.com/XiNian-dada/Saum/releases/download/v1.1.0-beta.2/Saum-1.1.0-beta.2-macos-arm64.dmg",
                        size: 18_500_000
                    ),
                    GitHubReleaseAsset(
                        name: "Saum-1.1.0-beta.2-macos-x86_64.dmg",
                        browserDownloadURL: "https://github.com/XiNian-dada/Saum/releases/download/v1.1.0-beta.2/Saum-1.1.0-beta.2-macos-x86_64.dmg",
                        size: 19_200_000
                    )
                ]
            ),
            GitHubReleasePayload(
                tagName: "v1.0.1",
                name: "Saum Primrose 1.0.1 (v1.0.1) — The Edge, refined.",
                body: "- Bug fixes",
                draft: false,
                prerelease: false,
                htmlURL: "https://github.com/XiNian-dada/Saum/releases/tag/v1.0.1",
                assets: [
                    GitHubReleaseAsset(
                        name: "Saum-1.0.1-macos-arm64.dmg",
                        browserDownloadURL: "https://github.com/XiNian-dada/Saum/releases/download/v1.0.1/Saum-1.0.1-macos-arm64.dmg",
                        size: 18_100_000
                    ),
                    GitHubReleaseAsset(
                        name: "Saum-1.0.1-macos-x86_64.dmg",
                        browserDownloadURL: "https://github.com/XiNian-dada/Saum/releases/download/v1.0.1/Saum-1.0.1-macos-x86_64.dmg",
                        size: 18_900_000
                    )
                ]
            )
        ]

        // Stable channel picks v1.0.1 and ignores draft v1.2.0 and prerelease v1.1.0-beta.2.
        let stablePick = try XCTUnwrap(
            AppUpdateEvaluator.selectUpdate(
                from: releases,
                currentVersion: current,
                channel: .stable,
                architecture: "arm64"
            )
        )
        XCTAssertEqual(stablePick.tagName, "v1.0.1")
        XCTAssertEqual(stablePick.displayVersion, "Primrose 1.0.1")
        XCTAssertFalse(stablePick.isPrerelease)
        XCTAssertEqual(stablePick.dmgFilename, "Saum-1.0.1-macos-arm64.dmg")

        // Beta channel picks highest version (v1.1.0-beta.2) and matches x86_64 DMG cleanly.
        let betaPick = try XCTUnwrap(
            AppUpdateEvaluator.selectUpdate(
                from: releases,
                currentVersion: current,
                channel: .beta,
                architecture: "x86_64"
            )
        )
        XCTAssertEqual(betaPick.tagName, "v1.1.0-beta.2")
        XCTAssertEqual(betaPick.displayVersion, "Primrose 1.1-beta.2")
        XCTAssertTrue(betaPick.isPrerelease)
        XCTAssertEqual(betaPick.dmgFilename, "Saum-1.1.0-beta.2-macos-x86_64.dmg")
        XCTAssertEqual(betaPick.releaseNotesSummary, "- Added GitHub update checker\n- Polished Notch springs")

        // Skipped tag is suppressed automatically, but still shown on manual check (`ignoreSkipped: true`).
        XCTAssertNil(
            AppUpdateEvaluator.selectUpdate(
                from: releases,
                currentVersion: current,
                channel: .beta,
                architecture: "arm64",
                skippedTag: "v1.1.0-beta.2",
                ignoreSkipped: false
            )
        )
        XCTAssertNotNil(
            AppUpdateEvaluator.selectUpdate(
                from: releases,
                currentVersion: current,
                channel: .beta,
                architecture: "arm64",
                skippedTag: "v1.1.0-beta.2",
                ignoreSkipped: true
            )
        )
    }

    func testURLSanitizationThrottleAndPreferencesBackwardCompatibility() throws {
        XCTAssertNil(AppUpdateEvaluator.sanitizedGitHubURL(from: "http://github.com/XiNian-dada/Saum"))
        XCTAssertNil(AppUpdateEvaluator.sanitizedGitHubURL(from: "https://evil.example.com/Saum.dmg"))
        XCTAssertNotNil(AppUpdateEvaluator.sanitizedGitHubURL(from: "https://github.com/XiNian-dada/Saum/releases/tag/v1.0.0"))
        XCTAssertNotNil(AppUpdateEvaluator.sanitizedGitHubURL(from: "https://objects.githubusercontent.com/saum.dmg"))

        let now = Date(timeIntervalSince1970: 1_765_000_000)
        XCTAssertFalse(AppUpdateEvaluator.shouldPerformAutomaticCheck(enabled: false, lastCheckedAt: nil, now: now))
        XCTAssertTrue(AppUpdateEvaluator.shouldPerformAutomaticCheck(enabled: true, lastCheckedAt: nil, now: now))
        XCTAssertFalse(
            AppUpdateEvaluator.shouldPerformAutomaticCheck(
                enabled: true,
                lastCheckedAt: now.addingTimeInterval(-3600),
                now: now
            )
        )
        XCTAssertTrue(
            AppUpdateEvaluator.shouldPerformAutomaticCheck(
                enabled: true,
                lastCheckedAt: now.addingTimeInterval(-86_401),
                now: now
            )
        )

        // Legacy empty JSON decodes cleanly with conservative update defaults.
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded.updateChannel, .stable)
        XCTAssertFalse(decoded.autoCheckUpdates)
        XCTAssertNil(decoded.skippedUpdateTag)
        XCTAssertEqual(decoded.lastUpdateCheckTimestamp, 0)

        var custom = UserPreferences()
        custom.updateChannel = .beta
        custom.autoCheckUpdates = true
        custom.skippedUpdateTag = "v1.1.0-beta.1"
        custom.lastUpdateCheckTimestamp = 1_765_000_123
        let roundTripped = try JSONDecoder().decode(UserPreferences.self, from: JSONEncoder().encode(custom))
        XCTAssertEqual(roundTripped.updateChannel, .beta)
        XCTAssertTrue(roundTripped.autoCheckUpdates)
        XCTAssertEqual(roundTripped.skippedUpdateTag, "v1.1.0-beta.1")
        XCTAssertEqual(roundTripped.lastUpdateCheckTimestamp, 1_765_000_123)
    }
}

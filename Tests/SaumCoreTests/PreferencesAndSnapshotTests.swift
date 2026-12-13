import Foundation
import XCTest
@testable import SaumCore

final class PreferencesAndSnapshotTests: XCTestCase {
    private func isolatedDefaults() -> UserDefaults {
        let suite = "Saum.PreferencesAndSnapshotTests.\(UUID().uuidString)"
        return UserDefaults(suiteName: suite)!
    }

    func testPreferencesKeepValidFieldsAndReportCorruptFields() throws {
        let defaults = isolatedDefaults()

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: try JSONEncoder().encode(UserPreferences()))) as! [String: Any]
        object["updateChannel"] = "future-channel"
        object["showMenuBarCPU"] = "not-a-bool"
        object["menuBarIcons"] = ["unexpected": ["nested": "shape"]]
        object["showMenuBarGPU"] = true
        let data = try JSONSerialization.data(withJSONObject: object)
        defaults.set(data, forKey: "Saum.preferences")

        let result = UserPreferences.loadWithDiagnostics(from: defaults)
        XCTAssertFalse(result.rootWasCorrupted)
        XCTAssertEqual(result.preferences.showMenuBarGPU, true)
        XCTAssertEqual(result.preferences.showMenuBarCPU, UserPreferences().showMenuBarCPU)
        XCTAssertEqual(result.preferences.updateChannel, .stable)
        XCTAssertTrue(result.corruptedKeys.contains("updateChannel"))
        XCTAssertTrue(result.corruptedKeys.contains("showMenuBarCPU"))
        XCTAssertTrue(result.corruptedKeys.contains("menuBarIcons"))

        var changed = result.preferences
        changed.showMenuBarMemory = false
        changed.save(to: defaults)
        let roundTrip = UserPreferences.loadWithDiagnostics(from: defaults)
        XCTAssertEqual(roundTrip.preferences.showMenuBarGPU, true)
        XCTAssertEqual(roundTrip.preferences.showMenuBarMemory, false)
        XCTAssertEqual(roundTrip.preferences.updateChannel, .stable)
    }

    func testPreferencesAcceptOlderPayloadWithMissingFields() throws {
        let defaults = isolatedDefaults()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: try JSONEncoder().encode(UserPreferences()))) as! [String: Any]
        object.removeValue(forKey: "notchShowSystemPulse")
        object.removeValue(forKey: "showOverviewSparklines")
        object.removeValue(forKey: "hapticFeedbackEnabled")
        defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: "Saum.preferences")

        let result = UserPreferences.loadWithDiagnostics(from: defaults)
        XCTAssertFalse(result.rootWasCorrupted)
        XCTAssertEqual(result.preferences.notchShowSystemPulse, UserPreferences().notchShowSystemPulse)
        XCTAssertEqual(result.preferences.showOverviewSparklines, UserPreferences().showOverviewSparklines)
        XCTAssertTrue(result.preferences.hapticFeedbackEnabled)
        XCTAssertTrue(result.corruptedKeys.isEmpty)
    }

    func testHapticsOptOutSurvivesReload() throws {
        var preferences = UserPreferences()
        preferences.hapticFeedbackEnabled = false
        let data = try JSONEncoder().encode(preferences)
        XCTAssertFalse(try JSONDecoder().decode(UserPreferences.self, from: data).hapticFeedbackEnabled)
    }

    func testRootCorruptionIsBackedUp() {
        let defaults = isolatedDefaults()
        defaults.set(Data("not-json".utf8), forKey: "Saum.preferences")

        let result = UserPreferences.loadWithDiagnostics(from: defaults)
        XCTAssertTrue(result.rootWasCorrupted)
        XCTAssertEqual(result.corruptedKeys.count, 1)
        XCTAssertTrue(result.corruptedKeys.contains("<root>"))
        XCTAssertEqual(defaults.data(forKey: UserPreferences.corruptedBackupStorageKey), Data("not-json".utf8))
    }

    func testSuccessfulEmptyLightweightSampleDoesNotFallback() {
        let old = [makeProcess(pid: 42)]
        XCTAssertEqual(selectTelemetryProcesses(snapshot: .sampled([], Date()), topProcesses: old), [])
    }

    func testUnsampledAndFailedSnapshotsFallbackToTopProcesses() {
        let old = [makeProcess(pid: 42)]
        XCTAssertEqual(selectTelemetryProcesses(snapshot: .unsampled, topProcesses: old), old)
        XCTAssertEqual(selectTelemetryProcesses(snapshot: .failed(Date()), topProcesses: old), old)
    }

    private func makeProcess(pid: Int32) -> ProcessEntry {
        ProcessEntry(
            pid: pid, ppid: 1, uid: 501, cpuPercent: 99, rssBytes: 1,
            elapsedText: "00:10", name: "runaway", executablePath: "/tmp/runaway",
            appGroupName: nil, isOwnedByCurrentUser: true, sustainedHighCPUSeconds: 180
        )
    }

}

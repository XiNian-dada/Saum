import XCTest
@testable import SaumCore

final class NotchPresentationPolicyTests: XCTestCase {
    func testDefaultAndOptInScenes() throws {
        var prefs = try JSONDecoder().decode(UserPreferences.self, from: Data("{}".utf8))
        func policy(_ sensors: PrivacySensorSnapshot, fullScreen: Bool = false, focus: Bool = false) -> NotchPresentationPolicy {
            .init(preferences: prefs, focus: focus, fullScreen: fullScreen, sensors: sensors, cleaning: false)
        }
        let call = PrivacySensorSnapshot(microphoneActive: true)
        XCTAssertFalse(policy(call, fullScreen: true, focus: true).hideDownloads)
        prefs.notchPrivateDuringCapture = true
        XCTAssertTrue(policy(call).redact)
        XCTAssertTrue(policy(.init(cameraActive: true)).hideDownloads)
        XCTAssertTrue(policy(.init(screenRecordingActive: true)).redact)
        XCTAssertFalse(policy(.init()).redact)
        prefs.notchShowPrivacyIndicators = false
        XCTAssertFalse(policy(call).redact)
        prefs.notchQuietFullScreen = true
        prefs.notchQuietFocus = true
        XCTAssertTrue(policy(.init(), focus: true).quiet)
        let game = policy(.init(), fullScreen: true)
        XCTAssertFalse(game.permits(.network))
        XCTAssertTrue(game.permits(.privacy))
        XCTAssertTrue(game.permits(.criticalBattery))
        XCTAssertTrue(game.permits(.timer))
        let restored = try JSONDecoder().decode(UserPreferences.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(restored, prefs)
    }

    func testHandoffAndCancellation() {
        func order(cleaning: Bool = false, manual: Bool = false, urgent: Bool = false, notification: Bool = false,
                   preview: Bool = false) -> [NotchPresentationPolicy.Surface] {
            let policy = NotchPresentationPolicy(preferences: .init(), focus: false, fullScreen: false, sensors: .init(), cleaning: cleaning)
            return policy.handoff(userInitiated: manual, previewing: preview, notificationWaiting: notification,
                                  urgentSystem: urgent, restoreCountdown: true)
        }
        XCTAssertEqual(order(), [.peripheral, .countdown, .system, .weather, .download])
        XCTAssertEqual(order(urgent: true), [.system, .peripheral, .countdown, .weather, .download])
        XCTAssertEqual(order(notification: true).first, .notification)
        XCTAssertTrue(order(cleaning: true, notification: true).isEmpty)
        XCTAssertTrue(order(manual: true).isEmpty)
        XCTAssertTrue(order(preview: true).isEmpty)
    }
}

import XCTest
@testable import SaumCore

final class SessionTabVisibilityTests: XCTestCase {
    private enum Tab: Hashable {
        case overview
        case processes
        case battery
    }

    func testTemporaryRevealAddsHiddenTabWithoutChangingConfiguredTabs() {
        let visible: [Tab] = SessionTabVisibility.tabs(
            ordered: [Tab.overview, .processes, .battery],
            configured: [Tab.overview, .battery],
            temporarilyRevealed: [Tab.processes]
        )

        XCTAssertEqual(visible, [.overview, .processes, .battery])
    }

    func testConfiguredVisibilityAndOrderArePreserved() {
        let visible: [Tab] = SessionTabVisibility.tabs(
            ordered: [Tab.overview, .processes, .battery],
            configured: [Tab.battery, .overview],
            temporarilyRevealed: []
        )

        XCTAssertEqual(visible, [.overview, .battery])
    }

    func testClearingTemporaryRevealRestoresConfiguredVisibility() {
        let revealed: Set<Tab> = [.processes]

        let visibleBeforeClose: [Tab] = SessionTabVisibility.tabs(
            ordered: [Tab.overview, .processes, .battery],
            configured: [Tab.overview, .battery],
            temporarilyRevealed: revealed
        )
        let visibleAfterClose: [Tab] = SessionTabVisibility.tabs(
            ordered: [Tab.overview, .processes, .battery],
            configured: [Tab.overview, .battery],
            temporarilyRevealed: []
        )

        XCTAssertEqual(visibleBeforeClose, [.overview, .processes, .battery])
        XCTAssertEqual(visibleAfterClose, [.overview, .battery])
    }
}

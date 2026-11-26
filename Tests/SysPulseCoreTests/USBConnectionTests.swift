import XCTest
import SysPulseCore

final class USBConnectionTests: XCTestCase {
    func testMountAndMatchInEitherOrderAnnounceVolumeOnce() {
        for mountedFirst in [false, true] {
            var devices = USBConnections()
            if !mountedFirst { XCTAssertTrue(devices.attach(id: 1, name: "Controller")) }
            let first = devices.mount(id: 1, name: "Photos")
            XCTAssertEqual(first?.notice, USBConnectionNotice(id: 1, name: "Photos", isVolume: true))
            XCTAssertEqual(first?.renameOnly, false)
            XCTAssertFalse(devices.attach(id: 1, name: "Controller"))
            XCTAssertNil(devices.announceDevice(id: 1))
            XCTAssertNil(devices.mount(id: 1, name: "Second Partition"))
        }
    }

    func testSlowMountOnlyUpdatesTheMatchingCard() {
        var devices = USBConnections()
        XCTAssertTrue(devices.attach(id: 1, name: "Reader"))
        XCTAssertTrue(devices.attach(id: 2, name: "Reader"))
        XCTAssertEqual(devices.announceDevice(id: 1)?.name, "Reader")
        XCTAssertNil(devices.announceDevice(id: 1))
        let mount = devices.mount(id: 1, name: "Archive")
        XCTAssertEqual(mount?.renameOnly, true)
        XCTAssertEqual(mount?.notice.id, 1)
        XCTAssertEqual(devices.announceDevice(id: 2)?.id, 2)
    }

    func testExistingAndDisconnectedDevicesStayQuietUntilReconnect() {
        var devices = USBConnections()
        XCTAssertFalse(devices.attach(id: 42, name: "Drive", existing: true))
        XCTAssertNil(devices.mount(id: 42, name: "Archive"))
        devices.detach(id: 42)
        XCTAssertTrue(devices.attach(id: 42, name: "Drive"))
        devices.detach(id: 42)
        XCTAssertNil(devices.announceDevice(id: 42))
        XCTAssertTrue(devices.attach(id: 43, name: "Drive"))
        XCTAssertNotNil(devices.announceDevice(id: 43))
    }
}

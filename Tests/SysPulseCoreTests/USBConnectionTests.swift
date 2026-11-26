import XCTest
import SysPulseCore

final class USBConnectionTests: XCTestCase {
    func testMountAndMatchInEitherOrderAnnounceVolumeOnce() {
        for mountedFirst in [false, true] {
            var devices = USBConnections()
            if !mountedFirst { XCTAssertTrue(devices.attach(id: 1)) }
            XCTAssertEqual(devices.mount(id: 1, disk: "disk4s2", name: "其它"),
                           USBConnectionNotice(id: 1, name: "其它", kind: .volumeReady))
            XCTAssertFalse(devices.attach(id: 1))
            XCTAssertNil(devices.announceDevice(id: 1, name: "Bridge", isStorage: true))
            XCTAssertNil(devices.mount(id: 1, disk: "disk4s2", name: "其它"))
            XCTAssertNil(devices.mount(id: 1, disk: "disk4s3", name: "Backup"))
        }
    }

    func testSlowStorageMountKeepsIdentityAndReportsHardwareModel() {
        var devices = USBConnections()
        XCTAssertTrue(devices.attach(id: 1))
        XCTAssertTrue(devices.attach(id: 2))
        XCTAssertEqual(devices.announceDevice(id: 1, name: "AS2115", isStorage: true),
                       USBConnectionNotice(id: 1, name: "AS2115", kind: .storageConnected))
        XCTAssertNil(devices.announceDevice(id: 1, name: "AS2115", isStorage: true))
        XCTAssertEqual(devices.mount(id: 1, disk: "disk4s2", name: "其它")?.id, 1)
        XCTAssertEqual(devices.announceDevice(id: 2, name: "Microphone", isStorage: false),
                       USBConnectionNotice(id: 2, name: "Microphone", kind: .accessory))
    }

    func testStartupIsSilentAndReaderCanMountAgainWithoutUSBReattachment() {
        var devices = USBConnections()
        XCTAssertFalse(devices.attach(id: 42, existing: true))
        XCTAssertNil(devices.announceDevice(id: 42, name: "Reader", isStorage: true))
        XCTAssertNil(devices.mount(id: 42, disk: "disk4s2", name: "Archive", existing: true))
        XCTAssertNil(devices.mount(id: 42, disk: "disk4s2", name: "Archive"))
        XCTAssertNil(devices.mount(id: 42, disk: "disk4s3", name: "Backup"))
        XCTAssertNil(devices.unmount(disk: "disk4s2"))
        XCTAssertEqual(devices.unmount(disk: "disk4s3"), 42)
        XCTAssertEqual(devices.mount(id: 42, disk: "disk4s2", name: "New Card")?.name, "New Card")
        devices.detach(id: 42)
        XCTAssertTrue(devices.attach(id: 43))
        XCTAssertEqual(devices.mount(id: 43, disk: "disk4s2", name: "Reconnected")?.id, 43)
    }

    func testPhysicalRemovalRemembersNameAfterFinderEjectAndIgnoresUnknownNodes() {
        var devices = USBConnections()
        XCTAssertFalse(devices.attach(id: 7, existing: true))
        XCTAssertNil(devices.mount(id: 7, disk: "disk7", name: "其它", existing: true))
        XCTAssertEqual(devices.unmount(disk: "disk7"), 7)
        XCTAssertEqual(devices.detach(id: 7), USBConnectionNotice(id: 7, name: "其它", kind: .disconnected))
        XCTAssertNil(devices.detach(id: 7))
        XCTAssertNil(devices.detach(id: 100))
        XCTAssertFalse(devices.attach(id: 8, existing: true, existingName: "Microphone"))
        XCTAssertEqual(devices.detach(id: 8)?.name, "Microphone")
    }

    func testPendingReconnectOnSamePortRetainsModelAndReadyState() {
        var pending = PendingUSBNotices()
        let off = USBConnectionNotice(id: 1, name: "Photos", kind: .disconnected, port: 7)
        let on = USBConnectionNotice(id: 2, name: "AS2115", kind: .storageConnected, port: 7)
        let ready = USBConnectionNotice(id: 2, name: "Photos", kind: .volumeReady, port: 7)
        pending.enqueue(off)
        pending.enqueue(on)
        pending.enqueue(ready)
        let next = pending.takeNext()
        XCTAssertEqual(next?.first, on)
        XCTAssertEqual(next?.ready, ready)
        XCTAssertNil(pending.takeNext())
    }

    func testNewAccessoryPrecedesUnrelatedDisconnectButPreservesBoth() {
        var pending = PendingUSBNotices()
        let off = USBConnectionNotice(id: 1, kind: .disconnected, port: 7)
        let on = USBConnectionNotice(id: 2, name: "CP2102", kind: .accessory, port: 8)
        pending.enqueue(off)
        pending.enqueue(on)
        XCTAssertEqual(pending.takeNext()?.first, on)
        XCTAssertEqual(pending.takeNext()?.first, off)
    }

    func testLateRemovalOfOldRegistryNodeDoesNotOverrideNewOwnerOfPort() {
        var devices = USBConnections()
        XCTAssertTrue(devices.attach(id: 10, port: 7))
        XCTAssertTrue(devices.attach(id: 11, port: 7))
        XCTAssertNil(devices.detach(id: 10))
        XCTAssertEqual(devices.announceDevice(id: 11, name: "ESP32-S3", isStorage: false),
                       USBConnectionNotice(id: 11, name: "ESP32-S3", kind: .accessory, port: 7))
    }

    func testEmptyReaderPresentAtStartupAndDisconnectBeforeAnnouncement() {
        var devices = USBConnections()
        XCTAssertFalse(devices.attach(id: 10, existing: true))
        XCTAssertEqual(devices.mount(id: 10, disk: "disk8", name: "Card")?.kind, .volumeReady)
        XCTAssertTrue(devices.attach(id: 11))
        devices.detach(id: 11)
        XCTAssertNil(devices.announceDevice(id: 11, name: "Reader", isStorage: true))
    }
}

import XCTest
import SaumCore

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
        XCTAssertNil(devices.unmount(disk: "disk4s2", confirmed: true))
        XCTAssertEqual(devices.unmount(disk: "disk4s3", confirmed: true)?.id, 42)
        XCTAssertEqual(devices.mount(id: 42, disk: "disk4s2", name: "New Card")?.name, "New Card")
        devices.detach(id: 42)
        XCTAssertTrue(devices.attach(id: 43))
        XCTAssertEqual(devices.mount(id: 43, disk: "disk4s2", name: "Reconnected")?.id, 43)
    }

    func testPhysicalRemovalRemembersNameAfterFinderEjectAndIgnoresUnknownNodes() {
        var devices = USBConnections()
        XCTAssertFalse(devices.attach(id: 7, existing: true))
        XCTAssertNil(devices.mount(id: 7, disk: "disk7", name: "其它", existing: true))
        XCTAssertEqual(devices.unmount(disk: "disk7", confirmed: true)?.kind, .ejected)
        XCTAssertEqual(devices.detach(id: 7), USBConnectionNotice(id: 7, name: "其它", kind: .disconnected, isStorageDevice: true))
        XCTAssertNil(devices.detach(id: 7))
        XCTAssertNil(devices.detach(id: 100))
        XCTAssertFalse(devices.attach(id: 8, existing: true, existingName: "Microphone"))
        XCTAssertEqual(devices.detach(id: 8), USBConnectionNotice(id: 8, name: "Microphone", kind: .disconnected))
    }

    func testUnmountedDriveRetainsItsHardwareTypeUntilUnplug() {
        var devices = USBConnections()
        _ = devices.attach(id: 1, existing: true, existingName: "Reader", existingIsStorage: true)
        _ = devices.attach(id: 2)
        _ = devices.announceDevice(id: 2, name: "SSD", isStorage: true)
        XCTAssertEqual(devices.detach(id: 1)?.isStorageDevice, true)
        XCTAssertEqual(devices.detach(id: 2)?.isStorageDevice, true)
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

    func testStorageRemovalDistinguishesUnmountFromMissingMediaInEitherOrder() {
        for mediaDisappearedFirst in [true, false] {
            var devices = USBConnections()
            _ = devices.attach(id: 3)
            _ = devices.mount(id: 3, disk: "disk6s1", name: "Archive", existing: true)
            if mediaDisappearedFirst { XCTAssertNil(devices.unmount(disk: "disk6s1", confirmed: false)) }
            XCTAssertEqual(devices.detach(id: 3), USBConnectionNotice(id: 3, name: "Archive", kind: .unsafeRemoval))
            XCTAssertNil(devices.unmount(disk: "disk6s1", confirmed: false))
        }
        var devices = USBConnections()
        _ = devices.attach(id: 4)
        _ = devices.mount(id: 4, disk: "disk7", name: "One")
        _ = devices.mount(id: 4, disk: "disk8", name: "Two")
        XCTAssertNil(devices.unmount(disk: "disk7", confirmed: false))
        XCTAssertNil(devices.unmount(disk: "disk8", confirmed: true))
        XCTAssertEqual(devices.detach(id: 4)?.kind, .unsafeRemoval)
    }

    func testUsageBoundsAndFinderVolumeTotals() {
        XCTAssertNil(USBConnectionNotice.Usage(total: 0, available: 0))
        XCTAssertNil(USBConnectionNotice.Usage(total: 9, available: 10))
        let usage = USBConnectionNotice.Usage(total: 253_181_952_000, available: 251_587_592_192)
        XCTAssertEqual(usage?.used, 1_594_359_808)
        XCTAssertEqual(usage?.fraction ?? 0, 0.006297, accuracy: 0.00001)
        XCTAssertEqual(USBConnectionNotice.Usage(total: 256, available: 0)?.fraction, 1)
    }

    func testDisplaysOnlyReportTopologyChangesAndRememberDisconnectedName() {
        var displays = ExternalDisplayConnections()
        XCTAssertTrue(displays.update([1: "27G2R"]).isEmpty)
        XCTAssertTrue(displays.update([1: "27G2R"]).isEmpty)
        let added = displays.update([1: "27G2R", 2: "Studio Display"])
        XCTAssertEqual(added.map(\.kind), [.displayConnected])
        XCTAssertEqual(added.first?.name, "Studio Display")
        XCTAssertEqual(displays.update([2: "Studio Display"]).first?.name, "27G2R")
        let removed = displays.update([:])
        XCTAssertEqual(removed.first?.kind, .displayDisconnected)
        XCTAssertEqual(removed.first?.id, added.first?.id)
    }

    func testEmptyReaderPresentAtStartupAndDisconnectBeforeAnnouncement() {
        var devices = USBConnections()
        XCTAssertFalse(devices.attach(id: 10, existing: true))
        XCTAssertEqual(devices.mount(id: 10, disk: "disk8", name: "Card")?.kind, .volumeReady)
        XCTAssertTrue(devices.attach(id: 11))
        devices.detach(id: 11)
        XCTAssertNil(devices.announceDevice(id: 11, name: "Reader", isStorage: true))
    }

    func testAppleMobileDevicesKeepPhoneAndPadIdentityAcrossConnectAndDisconnect() {
        XCTAssertEqual(USBConnections.classifyAccessory(vendorID: 0x05AC, productID: 0x12A8, productName: "iPhone"), .iPhone)
        XCTAssertEqual(USBConnections.classifyAccessory(vendorID: 0x05AC, productID: 0x12AB, productName: "iPad"), .iPad)
        XCTAssertEqual(USBConnections.classifyAccessory(vendorID: 0x05AC, productID: 0x9999, productName: "iPhone 16 Pro"), .iPhone)
        XCTAssertEqual(USBConnections.classifyAccessory(vendorID: 0x05AC, productID: 0x9999, productName: "iPad Pro"), .iPad)
        // Non-Apple vendor strings mentioning iPhone/iPad must stay generic accessories.
        XCTAssertEqual(USBConnections.classifyAccessory(vendorID: 0x1234, productID: 0x12A8, productName: "iPhone Dock"), .generic)
        XCTAssertEqual(USBConnections.classifyAccessory(vendorID: nil, productID: nil, productName: "iPhone"), .generic)

        // Multi-era hardware classification via CPID serial prefix, USB speed, PID, and product name.
        XCTAssertEqual(USBConnections.classifyAppleMobileDevice(vendorID: 0x05AC, productID: 0x12A8, productName: "iPhone", serialNumber: "00008140-001234567890ABCD").variant, .iPhoneDynamicIsland)
        XCTAssertEqual(USBConnections.classifyAppleMobileDevice(vendorID: 0x05AC, productID: 0x12A8, productName: "iPhone", serialNumber: "00008110-001234567890ABCD").variant, .iPhoneNotch)
        XCTAssertEqual(USBConnections.classifyAppleMobileDevice(vendorID: 0x05AC, productID: 0x12A8, productName: "iPhone SE").variant, .iPhoneSE)
        XCTAssertEqual(
            USBConnections.classifyAppleMobileDevice(
                vendorID: 0x05AC, productID: 0x12A8, productName: "iPhone",
                serialNumber: "0123456789abcdef0123456789abcdef01234567"
            ).variant,
            .iPhoneClassic
        )
        XCTAssertEqual(USBConnections.classifyAppleMobileDevice(vendorID: 0x05AC, productID: 0x1297, productName: "iPhone").variant, .iPhoneClassic)
        XCTAssertEqual(USBConnections.classifyAppleMobileDevice(vendorID: 0x05AC, productID: 0x12A8, productName: "iPhone", deviceSpeed: 3).variant, .iPhoneDynamicIsland)

        XCTAssertEqual(USBConnections.classifyAppleMobileDevice(vendorID: 0x05AC, productID: 0x12AB, productName: "iPad", serialNumber: "00008132-001234567890ABCD").variant, .iPadPro)
        XCTAssertEqual(USBConnections.classifyAppleMobileDevice(vendorID: 0x05AC, productID: 0x12AB, productName: "iPad", serialNumber: "00008110-001234567890ABCD").variant, .iPadMini)
        XCTAssertEqual(USBConnections.classifyAppleMobileDevice(vendorID: 0x05AC, productID: 0x12AB, productName: "iPad", serialNumber: "00008030-001234567890ABCD").variant, .iPadHomeButton)
        XCTAssertEqual(USBConnections.classifyAppleMobileDevice(vendorID: 0x05AC, productID: 0x12AB, productName: "iPad mini 5").variant, .iPadHomeButton)

        var devices = USBConnections()
        XCTAssertTrue(devices.attach(id: 21, port: 3))
        let phoneConnect = devices.announceDevice(id: 21, name: "iPhone 13", isStorage: false, category: .iPhone, mobileVariant: .iPhoneNotch)
        XCTAssertEqual(phoneConnect, USBConnectionNotice(id: 21, name: "iPhone 13", kind: .accessory, port: 3, category: .iPhone, mobileVariant: .iPhoneNotch))
        let phoneDisconnect = devices.detach(id: 21)
        XCTAssertEqual(phoneDisconnect, USBConnectionNotice(id: 21, name: "iPhone 13", kind: .disconnected, port: 3, category: .iPhone, mobileVariant: .iPhoneNotch))

        XCTAssertFalse(devices.attach(id: 22, existing: true, existingName: "iPad mini", existingCategory: .iPad, existingMobileVariant: .iPadMini, port: 4))
        XCTAssertEqual(devices.detach(id: 22), USBConnectionNotice(id: 22, name: "iPad mini", kind: .disconnected, port: 4, category: .iPad, mobileVariant: .iPadMini))
    }
}

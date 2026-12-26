import Foundation
import XCTest
@testable import SaumCore

final class DiskTelemetryTests: XCTestCase {
    func testFixedUSBAndRemovableStorageDoNotRequireEjectableFlag() {
        XCTAssertTrue(DiskVolume.isExternal(internalDevice: false, removable: false, connection: "USB"))
        XCTAssertTrue(DiskVolume.isExternal(internalDevice: false, removable: false, connection: "PCI-Express"))
        XCTAssertTrue(DiskVolume.isExternal(internalDevice: true, removable: true, connection: "Secure Digital"))
        XCTAssertFalse(DiskVolume.isExternal(internalDevice: true, removable: false, connection: "Apple Fabric"))
        XCTAssertFalse(DiskVolume.isExternal(internalDevice: false, removable: true, connection: "Disk Image"))
        XCTAssertFalse(DiskVolume.isExternal(internalDevice: nil, removable: false, connection: ""))
    }

    func testDiskUtilityUnits() {
        XCTAssertEqual(DiskVolume.capacity(253_181_952_000), "253.2 GB")
        XCTAssertEqual(DiskVolume.capacity(195_590_356_992), "195.6 GB")
        XCTAssertEqual(DiskVolume.capacity(107_177_978_880_000), "107.18 TB")
        XCTAssertEqual(DiskVolume.capacity(0), "0 B")
    }

    func testDiskInventoryRejectsOverflowingBlockByteCounts() {
        XCTAssertEqual(
            DiskInventory.byteCounts(blocks: 100, availableBlocks: 40, blockSize: 4096)?.total,
            UInt64(409_600)
        )
        XCTAssertEqual(
            DiskInventory.byteCounts(blocks: 100, availableBlocks: 40, blockSize: 4096)?.free,
            UInt64(163_840)
        )
        XCTAssertNil(DiskInventory.byteCounts(blocks: UInt64.max, availableBlocks: UInt64.max, blockSize: 2))
        XCTAssertNil(DiskInventory.byteCounts(blocks: 100, availableBlocks: 40, blockSize: 0))
    }

    @MainActor
    func testStartupDiskCanReopenSMARTClientAfterSuccessfulRead() async throws {
        let inventory = DiskInventory()
        let disks = await inventory.mountedVolumes()
        guard let startup = disks.first(where: \.isSystem),
              await inventory.health(for: startup).hasWarning != nil else {
            throw XCTSkip("The startup disk does not expose readable SMART data on this host")
        }
        let refreshed = await inventory.health(for: startup)
        XCTAssertNotNil(refreshed.hasWarning, "Reopening the SMART client lost access to the disk")
    }

    func testNVMeHealthAndLittleEndianCounters() throws {
        var log = [UInt8](repeating: 0, count: 512)
        log[1] = 49
        log[2] = 1
        log[3] = 100
        log[5] = 104
        log[32] = 10
        log[49] = 2
        log[112] = 12
        log[128] = 32
        log[129] = 20
        log[144] = 43
        let health = try XCTUnwrap(NVMeHealth(log: log))
        XCTAssertEqual(DiskHealth.nvme(health).hasWarning, false)
        XCTAssertEqual(health.temperatureC, 32)
        XCTAssertEqual(health.sparePercent, 100)
        XCTAssertEqual(health.percentageUsed, 104)
        XCTAssertEqual(health.bytesRead, 5_120_000)
        XCTAssertEqual(health.bytesWritten, 262_144_000)
        XCTAssertEqual(health.powerCycles, 12)
        XCTAssertEqual(health.powerOnHours, 5_152)
        XCTAssertEqual(health.unsafeShutdowns, 43)
        XCTAssertEqual(health.mediaErrors, 0)
        log[0] = 4
        XCTAssertEqual(DiskHealth.nvme(try XCTUnwrap(NVMeHealth(log: log))).hasWarning, true)
        XCTAssertEqual(DiskHealth.ata(thresholdExceeded: true).hasWarning, true)
    }

    func testMissingOrOverflowingSMARTDoesNotBecomeHealthyOrWrap() throws {
        XCTAssertNil(DiskHealth.unsupported.hasWarning)
        XCTAssertNil(DiskHealth.unavailable.hasWarning)
        XCTAssertNil(NVMeHealth(log: []))
        XCTAssertNil(NVMeHealth(log: Array(repeating: 0, count: 512)))
        XCTAssertNil(NVMeHealth(log: Array(repeating: 255, count: 512)))
        var log = [UInt8](repeating: 0, count: 512)
        log[3] = 255
        log[39] = 255
        log[56] = 1
        log[168] = 1
        let health = try XCTUnwrap(NVMeHealth(log: log))
        XCTAssertNil(health.temperatureC)
        XCTAssertNil(health.sparePercent)
        XCTAssertNil(health.bytesRead)
        XCTAssertNil(health.bytesWritten)
        XCTAssertNil(health.mediaErrors)
    }

    func testHotPlugDoesNotCauseWriteSpikeOrHideOtherDiskActivity() {
        var rates = DiskRateAccumulator()
        let start = Date()
        let system = DiskCounter(read: 400, write: 10)
        let attached = DiskCounter(read: 5_000, write: 1_000_000_000)
        XCTAssertTrue(rates.sample([1: system], at: start).byDriver.isEmpty)
        let mount = rates.sample([1: .init(read: 420, write: 30), 2: attached], at: start.addingTimeInterval(2))
        XCTAssertEqual(mount.writePerSec, 10)
        XCTAssertNil(mount.byDriver[2])
        let active = rates.sample([1: .init(read: 422, write: 40), 2: .init(read: 5_020, write: 1_000_000_060)], at: start.addingTimeInterval(4))
        XCTAssertEqual(active.byDriver[1]?.readPerSec, 1)
        XCTAssertEqual(active.byDriver[2]?.writePerSec, 30)
        XCTAssertEqual(active.writePerSec, 35)
        let unmount = rates.sample([1: .init(read: 430, write: 60)], at: start.addingTimeInterval(6))
        XCTAssertEqual(unmount.writePerSec, 10)
        XCTAssertNil(unmount.byDriver[2])
        let reset = rates.sample([1: system, 2: attached], at: start.addingTimeInterval(8))
        XCTAssertTrue(reset.byDriver.isEmpty)
    }
}

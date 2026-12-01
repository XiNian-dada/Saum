import Foundation
import XCTest
@testable import SaumCore

final class AirPodsProximityTests: XCTestCase {
    private func makeBLEPacket(
        productID: UInt16 = 0x2024, // AirPods Pro 2 USB-C
        status: UInt8,
        budsByte: UInt8,
        chargeCaseByte: UInt8,
        lidByte: UInt8
    ) -> Data {
        let lo = UInt8(productID & 0xFF)
        let hi = UInt8((productID >> 8) & 0xFF)
        let bytes: [UInt8] = [
            0x4C, 0x00, // Apple Company ID 0x004C
            0x07, 0x19, // Continuity Proximity Pairing, length 25
            0x01,       // Prefix
            lo, hi,     // Little-endian Model Product ID
            status,
            budsByte,
            chargeCaseByte,
            lidByte,
            0x00, 0x00, 0x00, 0x00
        ]
        return Data(bytes)
    }

    func testParseValidOpenLidPacketNormalAndFlipped() {
        // Flipped bit cleared (0x20 == 0 => flipped == true): high nibble = left, low nibble = right
        // Left=90% (9), Right=80% (8), Case=70% (7), left+case charging (0x05), lid open (bit 3 == 0), counter 3
        let data = makeBLEPacket(
            productID: 0x2024,
            status: 0x44,       // flipped=true (0x20==0), both in case (0x04 | 0x40), not in ear
            budsByte: 0x98,     // high=9 (L=90%), low=8 (R=80%)
            chargeCaseByte: 0x57, // charge=0x5 (left+case), case=7 (70%)
            lidByte: 0x03       // bit3=0 (open), counter=3
        )
        let parsed = AirPodsProximityPacket.parse(manufacturerData: data, rssi: -48)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.model, .airPodsPro2)
        XCTAssertEqual(parsed?.leftPercent, 90)
        XCTAssertEqual(parsed?.rightPercent, 80)
        XCTAssertEqual(parsed?.casePercent, 70)
        XCTAssertEqual(parsed?.leftCharging, true)
        XCTAssertEqual(parsed?.rightCharging, false)
        XCTAssertEqual(parsed?.caseCharging, true)
        XCTAssertEqual(parsed?.isLidOpen, true)
        XCTAssertEqual(parsed?.lidOpenCounter, 3)
        XCTAssertEqual(parsed?.anyInEar, false)
        XCTAssertEqual(parsed?.leftInCase, true)
        XCTAssertEqual(parsed?.rightInCase, true)

        // Non-flipped (0x20 != 0): low nibble = left, high nibble = right; primary in ear (0x02) -> rightInEar
        let dataUnflipped = makeBLEPacket(
            productID: 0x2027, // AirPods Pro 3
            status: 0x22,      // flipped=false, primaryInEar=true (right)
            budsByte: 0xA6,    // high=10 (R=100%), low=6 (L=60%)
            chargeCaseByte: 0x29, // charge=0x2 (left charging when !flipped), case=9 (90%)
            lidByte: 0x09      // bit3=1 (closed), counter=1
        )
        let parsed2 = AirPodsProximityPacket.parse(manufacturerData: dataUnflipped, rssi: -52)
        XCTAssertEqual(parsed2?.model, .airPodsPro3)
        XCTAssertEqual(parsed2?.leftPercent, 60)
        XCTAssertEqual(parsed2?.rightPercent, 100)
        XCTAssertEqual(parsed2?.casePercent, 90)
        XCTAssertEqual(parsed2?.leftCharging, true)
        XCTAssertEqual(parsed2?.rightCharging, false)
        XCTAssertEqual(parsed2?.rightInEar, true)
        XCTAssertEqual(parsed2?.leftInEar, false)
        XCTAssertEqual(parsed2?.isLidOpen, false)
    }

    func testClosedPocketedCaseWithUnknownCaseBatteryNeverTriggersLidOpen() {
        // Case battery nibble = 0xF (unknown / sleeping case), lidByte = 0x00 -> must NOT report isLidOpen.
        let data = makeBLEPacket(
            productID: 0x2019, // AirPods 4
            status: 0x02,      // primary in ear
            budsByte: 0x88,
            chargeCaseByte: 0x0F,
            lidByte: 0x00
        )
        let parsed = AirPodsProximityPacket.parse(manufacturerData: data, rssi: -45)
        XCTAssertNotNil(parsed)
        XCTAssertNil(parsed?.casePercent)
        XCTAssertEqual(parsed?.isLidOpen, false)
    }

    func testAlternatingBroadcastBit0x40WhileChargingDoesNotCauseInCaseTwitch() {
        for status: UInt8 in [0x04, 0x44, 0x24, 0x64] {
            let data = makeBLEPacket(
                productID: 0x2024,
                status: status,
                budsByte: 0x88,      // L=80%, R=80%
                chargeCaseByte: 0x38, // both buds charging (0x03), case=80%
                lidByte: 0x02
            )
            let parsed = AirPodsProximityPacket.parse(manufacturerData: data, rssi: -46)
            XCTAssertNotNil(parsed)
            XCTAssertEqual(parsed?.leftCharging, true, "status=\(status)")
            XCTAssertEqual(parsed?.rightCharging, true, "status=\(status)")
            XCTAssertEqual(parsed?.leftInEar, false, "status=\(status)")
            XCTAssertEqual(parsed?.rightInEar, false, "status=\(status)")
            XCTAssertEqual(parsed?.leftInCase, true, "leftInCase twitched for status=\(status)")
            XCTAssertEqual(parsed?.rightInCase, true, "rightInCase twitched for status=\(status)")
        }
    }

    func testStateMachineLifecycleOpenUpdateInEarHandoffAndCooldown() {
        var machine = AirPodsProximityStateMachine()
        let paired: Set<AirPodsModel> = [.airPodsPro2]
        let t0 = Date(timeIntervalSince1970: 1_000)

        // Neighbor far away (-72 dBm) -> ignored
        let farPacket = AirPodsProximityPacket(
            productID: 0x2024, model: .airPodsPro2,
            leftPercent: 90, rightPercent: 90, casePercent: 70,
            leftCharging: true, rightCharging: true, caseCharging: false,
            leftInEar: false, rightInEar: false, leftInCase: true, rightInCase: true,
            isLidOpen: true, lidOpenCounter: 2, rssi: -72
        )
        XCTAssertEqual(machine.ingest(farPacket, pairedModels: paired, at: t0), .none)

        // Nearby lid open (-48 dBm) -> present showcase
        let nearOpen = AirPodsProximityPacket(
            productID: 0x2024, model: .airPodsPro2,
            leftPercent: 90, rightPercent: 90, casePercent: 70,
            leftCharging: true, rightCharging: true, caseCharging: false,
            leftInEar: false, rightInEar: false, leftInCase: true, rightInCase: true,
            isLidOpen: true, lidOpenCounter: 2, rssi: -48
        )
        XCTAssertEqual(machine.ingest(nearOpen, pairedModels: paired, at: t0), .presentShowcase(nearOpen))

        // Live battery/placement update while open -> updateShowcase
        let lifted = AirPodsProximityPacket(
            productID: 0x2024, model: .airPodsPro2,
            leftPercent: 90, rightPercent: 90, casePercent: 70,
            leftCharging: false, rightCharging: true, caseCharging: false,
            leftInEar: false, rightInEar: false, leftInCase: false, rightInCase: true,
            isLidOpen: true, lidOpenCounter: 2, rssi: -47
        )
        XCTAssertEqual(machine.ingest(lifted, pairedModels: paired, at: t0.addingTimeInterval(0.8)), .updateShowcase(lifted))

        // Put left bud in ear -> smooth handoffToConnected!
        let worn = AirPodsProximityPacket(
            productID: 0x2024, model: .airPodsPro2,
            leftPercent: 90, rightPercent: 90, casePercent: 70,
            leftCharging: false, rightCharging: true, caseCharging: false,
            leftInEar: true, rightInEar: false, leftInCase: false, rightInCase: true,
            isLidOpen: true, lidOpenCounter: 2, rssi: -47
        )
        XCTAssertEqual(machine.ingest(worn, pairedModels: paired, at: t0.addingTimeInterval(1.5)), .handoffToConnected(worn))

        // Same lid counter immediately after handoff -> suppressed (no spam re-popup)
        XCTAssertEqual(machine.ingest(nearOpen, pairedModels: paired, at: t0.addingTimeInterval(2.5)), .none)

        // Brand-new lid open event (counter incremented 2 -> 3) -> presents again!
        let reopened = AirPodsProximityPacket(
            productID: 0x2024, model: .airPodsPro2,
            leftPercent: 80, rightPercent: 80, casePercent: 60,
            leftCharging: true, rightCharging: true, caseCharging: false,
            leftInEar: false, rightInEar: false, leftInCase: true, rightInCase: true,
            isLidOpen: true, lidOpenCounter: 3, rssi: -49
        )
        XCTAssertEqual(machine.ingest(reopened, pairedModels: paired, at: t0.addingTimeInterval(4.0)), .presentShowcase(reopened))

        // Lid closed -> debounced before dismissing
        let closed = AirPodsProximityPacket(
            productID: 0x2024, model: .airPodsPro2,
            leftPercent: 80, rightPercent: 80, casePercent: 60,
            leftCharging: true, rightCharging: true, caseCharging: false,
            leftInEar: false, rightInEar: false, leftInCase: true, rightInCase: true,
            isLidOpen: false, lidOpenCounter: 3, rssi: -50
        )
        XCTAssertEqual(machine.ingest(closed, pairedModels: paired, at: t0.addingTimeInterval(5.0)), .none)
        XCTAssertEqual(machine.tick(at: t0.addingTimeInterval(6.3)), .dismissShowcase)
    }
}

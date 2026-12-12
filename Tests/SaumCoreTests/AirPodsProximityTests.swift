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

    func testTurntableAlignmentSignedDeltaQuadrantsAndNoReverseZeroCrossing() {
        let dur = 4.0
        let front = AirPodsTurntableAlignment.defaultFrontFraction * dur // ~0.152789s

        // 1. Already at front -> 0
        XCTAssertEqual(AirPodsTurntableAlignment.signedTimeDelta(from: front, duration: dur), 0, accuracy: 0.001)
        XCTAssertEqual(AirPodsTurntableAlignment.signedTimeDelta(from: front + 0.008, duration: dur), 0, accuracy: 0.001)

        // 2. Shortly past front (0.8s > 0.1528s, backward <= 35% of loop) -> gentle negative reverse without crossing t=0
        let pastDelta = AirPodsTurntableAlignment.signedTimeDelta(from: 0.8, duration: dur)
        XCTAssertEqual(pastDelta, front - 0.8, accuracy: 0.001)
        XCTAssertTrue(pastDelta < 0)

        // 3. Backside / past 35% threshold (2.1s) -> positive forward wrap
        let backDelta = AirPodsTurntableAlignment.signedTimeDelta(from: 2.1, duration: dur)
        XCTAssertEqual(backDelta, dur - 2.1 + front, accuracy: 0.001)
        XCTAssertTrue(backDelta > 0)

        // 4. Approaching front (3.8s) -> short forward wrap across loop seam
        let approachDelta = AirPodsTurntableAlignment.signedTimeDelta(from: 3.8, duration: dur)
        XCTAssertEqual(approachDelta, dur - 3.8 + front, accuracy: 0.001)
        XCTAssertTrue(approachDelta > 0)

        // 5. Custom frontFraction = 0.0 never returns negative crossing t = 0 even at 0.3s
        let zeroDelta = AirPodsTurntableAlignment.signedTimeDelta(from: 0.3, duration: dur, frontFraction: 0.0)
        XCTAssertGreaterThan(zeroDelta, 0)
    }

    func testTurntableAlignmentYawDurationAndEasedRate() {
        // Yaw quadrants
        XCTAssertEqual(AirPodsTurntableAlignment.signedYawDelta(from: 0.01), 0, accuracy: 0.001)
        let smallPos = AirPodsTurntableAlignment.signedYawDelta(from: 0.8)
        XCTAssertEqual(smallPos, -0.8, accuracy: 0.001)
        let backYaw = AirPodsTurntableAlignment.signedYawDelta(from: .pi)
        XCTAssertEqual(backYaw, .pi, accuracy: 0.001)
        let nearWrap = AirPodsTurntableAlignment.signedYawDelta(from: 2.0 * .pi - 0.5)
        XCTAssertEqual(nearWrap, 0.5, accuracy: 0.001)

        // Duration bounds & monotonic increase
        let dShort = AirPodsTurntableAlignment.turnDuration(forNormalizedDistance: 0.05)
        let dMid = AirPodsTurntableAlignment.turnDuration(forNormalizedDistance: 0.35)
        let dLong = AirPodsTurntableAlignment.turnDuration(forNormalizedDistance: 0.90)
        XCTAssertGreaterThanOrEqual(dShort, 0.38)
        XCTAssertLessThanOrEqual(dLong, 0.76)
        XCTAssertLessThan(dShort, dMid)
        XCTAssertLessThan(dMid, dLong)

        // Eased playback rate deceleration, arrival stop, timeout stop, and direction sign
        let rateEarly = AirPodsTurntableAlignment.easedPlaybackRate(
            remainingDistance: 1.8, totalDistance: 2.0, elapsed: 0.05, plannedDuration: 0.85, direction: 1.0
        )
        let rateLate = AirPodsTurntableAlignment.easedPlaybackRate(
            remainingDistance: 0.15, totalDistance: 2.0, elapsed: 0.72, plannedDuration: 0.85, direction: 1.0
        )
        let rateReverse = AirPodsTurntableAlignment.easedPlaybackRate(
            remainingDistance: 0.5, totalDistance: 0.65, elapsed: 0.10, plannedDuration: 0.55, direction: -1.0
        )
        XCTAssertGreaterThan(rateEarly, rateLate)
        XCTAssertGreaterThan(rateLate, 0)
        XCTAssertLessThan(rateReverse, 0)
        XCTAssertEqual(
            AirPodsTurntableAlignment.easedPlaybackRate(
                remainingDistance: 0.015, totalDistance: 2.0, elapsed: 0.5, plannedDuration: 0.85, direction: 1.0
            ),
            0
        )
        XCTAssertEqual(
            AirPodsTurntableAlignment.easedPlaybackRate(
                remainingDistance: 0.5, totalDistance: 2.0, elapsed: 1.06, plannedDuration: 0.85, direction: 1.0
            ),
            0
        )
    }

    func testTurntableAlignmentMidFlightMorph2DBlendAndOpacities() {
        // Stays 100% pure 3D near center even if already facing front
        XCTAssertEqual(AirPodsTurntableAlignment.morph2DBlend(flightProgress: 0.15, frontAlignmentProgress: 1.0), 0, accuracy: 0.0001)

        // Never reveals front-facing 2D icon over rear-facing 3D model
        XCTAssertEqual(AirPodsTurntableAlignment.morph2DBlend(flightProgress: 0.50, frontAlignmentProgress: 0.30), 0, accuracy: 0.0001)

        // Smooth continuous blend mid-flight as it glides & shrinks toward the left wing
        let midBlend = AirPodsTurntableAlignment.morph2DBlend(flightProgress: 0.55, frontAlignmentProgress: 0.85)
        XCTAssertGreaterThan(midBlend, 0.30)
        XCTAssertLessThan(midBlend, 0.75)

        // Arrives 100% 2D cleanly before wing landing
        XCTAssertEqual(AirPodsTurntableAlignment.morph2DBlend(flightProgress: 0.85, frontAlignmentProgress: 1.0), 1.0, accuracy: 0.0001)

        // Luminance-compensated opacity curves
        let atStart = AirPodsTurntableAlignment.videoAndVectorOpacities(for: 0.0)
        XCTAssertEqual(atStart.video, 1.0, accuracy: 0.0001)
        XCTAssertEqual(atStart.vector, 0.0, accuracy: 0.0001)

        let atEnd = AirPodsTurntableAlignment.videoAndVectorOpacities(for: 1.0)
        XCTAssertEqual(atEnd.video, 0.0, accuracy: 0.0001)
        XCTAssertEqual(atEnd.vector, 1.0, accuracy: 0.0001)

        let atMid = AirPodsTurntableAlignment.videoAndVectorOpacities(for: 0.5)
        XCTAssertGreaterThan(atMid.video, 0.40)
        XCTAssertGreaterThan(atMid.vector, 0.50)
        for step in 0...100 {
            let layers = AirPodsTurntableAlignment.videoAndVectorOpacities(for: Double(step) / 100)
            let coverage = layers.vector + layers.video * (1 - layers.vector)
            XCTAssertGreaterThanOrEqual(coverage, 0.90)
            XCTAssertLessThanOrEqual(coverage, 1)
        }
    }

    func testSingleEarWornBLEPlacementKeepsFullSeatedCounterpartInsideCase() throws {
        // Real AirPods Continuity clears caseSeatedBit (0x04) when the first bud is removed, and a
        // 100%-full seated bud clears its charging bit (0x02). When leftInEar == true with awake case battery,
        // right must remain seated (false) so only the left bud lifts during handoff.
        let leftOnlyData = makeBLEPacket(
            productID: 0x2024,
            status: 0x02,       // flipped=true (0x20==0), primaryInEar=true (left), caseSeatedBit=0
            budsByte: 0x8A,     // L=80%, R=100%
            chargeCaseByte: 0x08, // right not charging (full), case=80%
            lidByte: 0x04
        )
        let leftOnly = try XCTUnwrap(AirPodsProximityPacket.parse(manufacturerData: leftOnlyData, rssi: -46))
        XCTAssertTrue(leftOnly.leftInEar)
        XCTAssertFalse(leftOnly.rightInEar)
        XCTAssertEqual(leftOnly.audioPlacement, NotchAudioNotice.Placement(left: true, right: false))

        // Mirror: right bud worn, left seated in awake case
        let rightOnlyData = makeBLEPacket(
            productID: 0x2024,
            status: 0x08,       // flipped=true, secondaryInEar=true (right), caseSeatedBit=0
            budsByte: 0xA8,     // L=100%, R=80%
            chargeCaseByte: 0x08, // case=80%
            lidByte: 0x04
        )
        let rightOnly = try XCTUnwrap(AirPodsProximityPacket.parse(manufacturerData: rightOnlyData, rssi: -46))
        XCTAssertFalse(rightOnly.leftInEar)
        XCTAssertTrue(rightOnly.rightInEar)
        XCTAssertEqual(rightOnly.audioPlacement, NotchAudioNotice.Placement(left: false, right: true))

        // Both buds worn
        let bothData = makeBLEPacket(
            productID: 0x2024,
            status: 0x0A,       // left + right in ear
            budsByte: 0x88,
            chargeCaseByte: 0x08,
            lidByte: 0x04
        )
        let bothWorn = try XCTUnwrap(AirPodsProximityPacket.parse(manufacturerData: bothData, rssi: -46))
        XCTAssertEqual(bothWorn.audioPlacement, NotchAudioNotice.Placement(left: true, right: true))
    }

    func testTurntableAlignmentMorph2DBlendGatesOnPoseProgress() {
        // Never crossfade to lifted 2D wing icon while the 3D bud is still lifting out of the case.
        XCTAssertEqual(
            AirPodsTurntableAlignment.morph2DBlend(flightProgress: 0.65, frontAlignmentProgress: 1.0, poseProgress: 0.25),
            0,
            accuracy: 0.0001
        )
        let partialPose = AirPodsTurntableAlignment.morph2DBlend(
            flightProgress: 0.70, frontAlignmentProgress: 1.0, poseProgress: 0.72
        )
        XCTAssertGreaterThan(partialPose, 0.15)
        XCTAssertLessThan(partialPose, 0.85)
        XCTAssertEqual(
            AirPodsTurntableAlignment.morph2DBlend(flightProgress: 0.86, frontAlignmentProgress: 1.0, poseProgress: 1.0),
            1.0,
            accuracy: 0.0001
        )
    }

    func testSequentialPrepareProgressTurnsFrontBeforeLiftingAndSettling() {
        let turnDur = 0.50
        let liftDur = 0.52
        let settle = 0.14

        // Stage 1 (mid-turn, < 0.88 * turnDur): rotating toward front, earbud still cleanly seated in case
        let midTurn = AirPodsTurntableAlignment.sequentialPrepareProgress(
            elapsed: 0.25,
            turnDuration: turnDur,
            liftDuration: liftDur,
            settleBeat: settle
        )
        XCTAssertEqual(midTurn.turnProgress, 0.50, accuracy: 0.001)
        XCTAssertEqual(midTurn.liftProgress, 0.0, accuracy: 0.001)
        XCTAssertFalse(midTurn.readyForWingShrink)

        // Stage 2 (post-turn, mid-lift): model already facing front, earbud smoothly lifting out
        let midLift = AirPodsTurntableAlignment.sequentialPrepareProgress(
            elapsed: 0.70,
            turnDuration: turnDur,
            liftDuration: liftDur,
            settleBeat: settle
        )
        XCTAssertEqual(midLift.turnProgress, 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(midLift.liftProgress, 0.40)
        XCTAssertLessThan(midLift.liftProgress, 0.70)
        XCTAssertFalse(midLift.readyForWingShrink)

        // Post-lift settle beat: lift finished (0.44 + 0.52 = 0.96s), still resting briefly before shrink
        let settling = AirPodsTurntableAlignment.sequentialPrepareProgress(
            elapsed: 1.02,
            turnDuration: turnDur,
            liftDuration: liftDur,
            settleBeat: settle
        )
        XCTAssertEqual(settling.turnProgress, 1.0, accuracy: 0.001)
        XCTAssertEqual(settling.liftProgress, 1.0, accuracy: 0.001)
        XCTAssertFalse(settling.readyForWingShrink)

        // After settle beat (>= 0.96 + 0.14 = 1.10s): ready to shrink cleanly toward left wing
        let ready = AirPodsTurntableAlignment.sequentialPrepareProgress(
            elapsed: 1.12,
            turnDuration: turnDur,
            liftDuration: liftDur,
            settleBeat: settle
        )
        XCTAssertEqual(ready.turnProgress, 1.0, accuracy: 0.001)
        XCTAssertEqual(ready.liftProgress, 1.0, accuracy: 0.001)
        XCTAssertTrue(ready.readyForWingShrink)
    }

    func testOverEarShowcaseAudioBatteryMapsMainPercentAndEarbudsKeepLRCase() {
        let maxPacket = AirPodsProximityPacket(
            productID: AirPodsModel.airPodsMax.defaultProductID,
            model: .airPodsMax,
            leftPercent: 88,
            rightPercent: nil,
            casePercent: nil,
            leftCharging: false,
            rightCharging: false,
            caseCharging: false,
            leftInEar: false,
            rightInEar: false,
            leftInCase: false,
            rightInCase: false,
            isLidOpen: true,
            lidOpenCounter: 1,
            rssi: -46
        )
        XCTAssertEqual(maxPacket.audioBattery.mainPercent, 88)
        XCTAssertNil(maxPacket.audioBattery.leftPercent)
        XCTAssertNil(maxPacket.audioBattery.casePercent)

        let beatsPacket = AirPodsProximityPacket(
            productID: AirPodsModel.beatsStudioPro.defaultProductID,
            model: .beatsStudioPro,
            leftPercent: 86,
            rightPercent: nil,
            casePercent: nil,
            leftCharging: false,
            rightCharging: false,
            caseCharging: false,
            leftInEar: false,
            rightInEar: false,
            leftInCase: false,
            rightInCase: false,
            isLidOpen: true,
            lidOpenCounter: 1,
            rssi: -48
        )
        XCTAssertEqual(beatsPacket.audioBattery.mainPercent, 86)

        let pillPacket = AirPodsProximityPacket(
            productID: AirPodsModel.beatsPill.defaultProductID,
            model: .beatsPill,
            leftPercent: 95,
            rightPercent: nil,
            casePercent: nil,
            leftCharging: false,
            rightCharging: false,
            caseCharging: false,
            leftInEar: false,
            rightInEar: false,
            leftInCase: false,
            rightInCase: false,
            isLidOpen: false,
            lidOpenCounter: 0,
            rssi: -50
        )
        XCTAssertEqual(pillPacket.audioBattery.mainPercent, 95)
        XCTAssertNil(pillPacket.audioBattery.leftPercent)

        let budsPacket = AirPodsProximityPacket(
            productID: AirPodsModel.powerbeatsFit.defaultProductID,
            model: .powerbeatsFit,
            leftPercent: 90,
            rightPercent: 92,
            casePercent: 74,
            leftCharging: true,
            rightCharging: true,
            caseCharging: false,
            leftInEar: false,
            rightInEar: false,
            leftInCase: true,
            rightInCase: true,
            isLidOpen: true,
            lidOpenCounter: 2,
            rssi: -45
        )
        XCTAssertEqual(budsPacket.audioBattery.leftPercent, 90)
        XCTAssertEqual(budsPacket.audioBattery.rightPercent, 92)
        XCTAssertEqual(budsPacket.audioBattery.casePercent, 74)
        XCTAssertNil(budsPacket.audioBattery.mainPercent)
    }
}

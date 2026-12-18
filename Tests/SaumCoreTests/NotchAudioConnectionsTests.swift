import XCTest
@testable import SaumCore

final class NotchAudioConnectionsTests: XCTestCase {
    func testArtworkUsesHardwareBeforeNamesAndKeepsUnknownDevicesGeneric() {
        let renamed = NotchAudioNotice(id: "1", kind: .airPods, productID: 0x2026, displayName: "AirPods Pro")
        XCTAssertEqual(renamed.artworkModel(title: "AirPods Pro"), .beatsSoloBuds)
        let unknown = NotchAudioNotice(id: "2", kind: .airPods, displayName: "FreeClip")
        XCTAssertNil(unknown.artworkModel(title: "AirPods"))
        XCTAssertNil(NotchAudioNotice(id: "3", kind: .headphones).artworkModel(title: "AirPods Pro"))
        XCTAssertEqual(NotchAudioNotice(id: "4", kind: .airPods).artworkModel(title: "AirPods"), .airPodsGen1_2)
        XCTAssertNotEqual(AirPodsModel.beatsStudioBudsPlus.deviceSymbolName, AirPodsModel.beatsFlex.deviceSymbolName)
    }

    func testHALPlacementMapsTheCurrentPrimarySideAndKeepsUnknownValuesUnknown() {
        typealias Placement = NotchAudioNotice.Placement
        XCTAssertEqual(Placement(halStates: [1, 3], primarySide: 1), .init(left: true, right: false))
        XCTAssertEqual(Placement(halStates: [1, 3], primarySide: 2), .init(left: false, right: true))
        XCTAssertEqual(Placement(halStates: [2, 1], primarySide: 1), .init(left: true, right: true))
        XCTAssertEqual(Placement(halStates: [0, 3], primarySide: 1), .init(right: false))
        XCTAssertEqual(Placement(halStates: [9, 9], primarySide: 1), .init())
        XCTAssertEqual(Placement(halStates: [1, 3], primarySide: 3), .init())
        XCTAssertEqual(Placement(halStates: [1], primarySide: 1), .init())
    }

    func testPartialHALSnapshotsKeepTheCorrespondingEarThroughTakeoutAndReturn() throws {
        let key = "bluetooth:buds"
        let outputs: [String: NotchAudioNotice.Kind] = [key: .airPods]
        let seated = NotchAudioNotice.Placement(left: false, right: false)
        var state = NotchAudioConnections()
        _ = state.update(outputs, placements: [key: seated])

        // Role changes may first report just the active ear and then only the opposite ear.
        let leftCallback = NotchAudioNotice.Placement(halStates: [2, 0], primarySide: 1)
        let rightSettled = NotchAudioNotice.Placement(halStates: [3, 0], primarySide: 2)
        let left = try XCTUnwrap(state.updatePlacement(rightSettled.supplementing(leftCallback), for: key))
        XCTAssertEqual(left.previousPlacement, seated)
        XCTAssertEqual(left.placement, .init(left: true, right: false))
        XCTAssertNil(state.updatePlacement(.init(), for: key))

        let right = try XCTUnwrap(state.updatePlacement(.init(right: true), for: key))
        XCTAssertEqual(right.previousPlacement, left.placement)
        XCTAssertEqual(right.placement, .init(left: true, right: true))

        let rightBack = try XCTUnwrap(state.updatePlacement(.init(right: false), for: key))
        XCTAssertEqual(rightBack.placement, left.placement)
        XCTAssertTrue(rightBack.showsCaseReturn)
        let leftBack = try XCTUnwrap(state.updatePlacement(.init(left: false), for: key))
        XCTAssertEqual(leftBack.placement, seated)
        XCTAssertTrue(leftBack.showsCaseReturn)
        XCTAssertEqual(leftBack.id, left.id)
    }

    func testPlacementChangesAfterStartupHaveStableIdentityAndReturnNeedsSensorEvidence() throws {
        var state = NotchAudioConnections()
        let key = "bluetooth:aa0000000001"
        let outputs = [key: NotchAudioNotice.Kind.airPods]
        XCTAssertTrue(state.update(outputs, placements: [key: .init(left: true, right: false)]).arrivals.isEmpty)
        XCTAssertNil(state.updatePlacement(.init(left: true, right: nil), for: key))
        let both = try XCTUnwrap(state.updatePlacement(.init(right: true), for: key))
        XCTAssertEqual(both.previousPlacement, .init(left: true, right: false))
        XCTAssertEqual(both.placement, .init(left: true, right: true))
        let update = try XCTUnwrap(state.update(outputs, batteries: [key: .init(rightPercent: 90)]).updates.first)
        XCTAssertEqual(update.id, both.id)
        XCTAssertNil(update.previousPlacement)
        let detached = try XCTUnwrap(state.update([:]).detachedAirPods[key])
        XCTAssertEqual(detached.placement, both.placement)
        XCTAssertNil(detached.confirmingInsertion(.init()))
        XCTAssertNil(detached.confirmingInsertion(.init(left: true)))
        let leftReturned = try XCTUnwrap(detached.confirmingInsertion(.init(left: false)))
        XCTAssertEqual(leftReturned.placement, .init(left: false, right: true))
        XCTAssertTrue(leftReturned.showsCaseReturn)
        XCTAssertNil(leftReturned.confirmingInsertion(.init(left: false)))
        let closed = try XCTUnwrap(leftReturned.confirmingInsertion(.init(right: false)))
        XCTAssertEqual(closed.id, both.id)
        XCTAssertTrue(closed.placement.bothInCase)
        XCTAssertNil(state.updatePlacement(.init(left: false, right: false), for: key))
        let reconnect = try XCTUnwrap(state.update(outputs).arrivals.first)
        XCTAssertNotEqual(reconnect.id, closed.id)
        XCTAssertEqual(reconnect.placement, .init())
    }

    func testWiredHeadphoneClassification() {
        XCTAssertEqual(NotchAudioOutput.kind(transport: .builtIn, headphoneTerminal: false, builtInHeadphoneRoute: true), .headphones)
        XCTAssertEqual(NotchAudioOutput.kind(transport: .builtIn, headphoneTerminal: true, jackConnected: true), .headphones)
        XCTAssertNil(NotchAudioOutput.kind(transport: .builtIn, headphoneTerminal: true, jackConnected: false, builtInHeadphoneRoute: true))
        XCTAssertNil(NotchAudioOutput.kind(transport: .builtIn, headphoneTerminal: false, jackConnected: true))
        XCTAssertEqual(NotchAudioOutput.kind(transport: .usb, headphoneTerminal: true), .headphones)
        XCTAssertEqual(NotchAudioOutput.kind(transport: .usb, headphoneTerminal: false, modelName: "EarPods (USB-C)"), .headphones)
        XCTAssertNil(NotchAudioOutput.kind(transport: .usb, headphoneTerminal: false, modelName: "USB Line-out"))
        XCTAssertNil(NotchAudioOutput.kind(transport: .usb, headphoneTerminal: false, deviceName: "My Headset"))
        XCTAssertNil(NotchAudioOutput.kind(transport: .other, headphoneTerminal: true, modelName: "Headphones"))
    }

    func testAirPodsUsesModelMetadataForRenamedDevices() {
        XCTAssertEqual(NotchAudioOutput.kind(transport: .bluetooth, headphoneTerminal: true, modelName: "AirPods Pro", deviceName: "Custom label"), .airPods)
        XCTAssertEqual(NotchAudioOutput.kind(transport: .bluetooth, headphoneTerminal: false, modelUID: "Apple_AirPodsMax"), .airPods)
        XCTAssertEqual(NotchAudioOutput.kind(transport: .bluetooth, headphoneTerminal: true, manufacturer: "Apple Inc.", deviceName: "Named AirPods"), .airPods)
        XCTAssertNil(NotchAudioOutput.kind(transport: .bluetooth, headphoneTerminal: false, deviceName: "AirPods"))
        XCTAssertNil(NotchAudioOutput.kind(transport: .bluetooth, headphoneTerminal: true, modelName: "Bluetooth Headset"))
        XCTAssertNil(NotchAudioOutput.kind(transport: .bluetooth, headphoneTerminal: false, manufacturer: "Apple Inc.", modelName: "HomePod", deviceName: "AirPods"))
    }

    func testBluetoothProductIdentifiesOnlyMatchingHALCandidatesUnderCustomNames() {
        let output = """
        {"SPBluetoothDataType":[{"device_connected":[
          {"FreeClip":{"device_address":"AA:00:00:00:00:01","device_vendorID":"0x004C","device_productID":"0x2024","unrelated":true}},
          {"Other Apple product":{"device_address":"AA:00:00:00:00:02","device_vendorID":"0x004C","device_productID":"0x1234"}},
          {"AirPods":{"device_address":"AA:00:00:00:00:03","device_vendorID":"0x7777","device_productID":"0x2024"}},
          {"Unrelated AirPods":{"device_address":"AA:00:00:00:00:04","device_vendorID":"0x004C","device_productID":"0x2024"}},
          {"Conflict":{"device_address":"AA:00:00:00:00:06","device_vendorID":"0x004C","device_productID":"0x2024"}}
        ],"device_not_connected":[
          {"Paired AirPods":{"device_address":"AA:00:00:00:00:05","device_vendorID":"0x004C","device_productID":"0x2024"}},
          {"Conflicting record":{"device_address":"AA:00:00:00:00:06","device_vendorID":"0x004C","device_productID":"0x8888"}}
        ]}]}
        """
        let addresses: Set<String> = ["aa0000000001", "aa0000000002", "aa0000000003", "aa0000000005", "aa0000000006"]
        XCTAssertEqual(NotchAudioOutput.confirmedAirPods(in: output, addresses: addresses), ["aa0000000001", "aa0000000005"])
        XCTAssertTrue(NotchAudioOutput.confirmedAirPods(in: output, addresses: []).isEmpty)
        XCTAssertTrue(NotchAudioOutput.confirmedAirPods(in: "{", addresses: addresses).isEmpty)
        XCTAssertNil(NotchAudioOutput.kind(transport: .bluetooth, headphoneTerminal: true, deviceName: "FreeClip"))
    }

    func testIdentityCanArriveAfterBluetoothOutputWithoutReplayingTheConnection() throws {
        let endpoint = "paired-output"
        var connections = NotchAudioConnections()
        XCTAssertTrue(connections.update([:]).arrivals.isEmpty)
        XCTAssertTrue(connections.update([:], pendingBluetooth: [endpoint]).arrivals.isEmpty)
        let kind = NotchAudioNotice.Kind.airPods
        let notice = try XCTUnwrap(connections.update([endpoint: kind]).arrivals.first)
        XCTAssertEqual(notice.kind, .airPods)
        XCTAssertTrue(connections.update([endpoint: kind]).arrivals.isEmpty)
        XCTAssertTrue(connections.update([:], pendingBluetooth: [endpoint]).removals.isEmpty)
        XCTAssertTrue(connections.update([endpoint: kind]).arrivals.isEmpty)
        XCTAssertEqual(connections.update([:]).removals, [notice.id])
    }

    func testPendingBluetoothOutputAtStartupStaysSilentUntilPhysicalReconnect() {
        let endpoint = "paired-output"
        var connections = NotchAudioConnections()
        XCTAssertTrue(connections.update([:], pendingBluetooth: [endpoint]).arrivals.isEmpty)
        XCTAssertTrue(connections.update([endpoint: .airPods]).arrivals.isEmpty)
        XCTAssertTrue(connections.update([:]).removals.isEmpty)
        XCTAssertEqual(connections.update([endpoint: .airPods]).arrivals.map(\.kind), [.airPods])
    }

    func testConnectedAirPodsUseOnlyReportedBatteryReadings() throws {
        let report = """
        {"SPBluetoothDataType":[{"device_connected":[
          {"Custom  AirPods":{
            "device_address":"AA:00:00:00:00:01",
            "device_batteryLevelLeft":"87%",
            "device_batteryLevelRight":"٧٢٪",
            "device_batteryLevelCase":"63 %",
            "device_batteryLevelMain":"100％"
          }},
          {"Case only":{
            "device_address":"AA:00:00:00:00:02",
            "device_vendorID":"0x004C",
            "device_productID":"0x2024",
            "device_batteryLevelCase":"32%",
            "device_batteryLevelLeft":"101%",
            "device_batteryLevelRight":"-1%",
            "device_batteryLevelMain":52
          }},
          {"Empty ear":{"device_address":"AA:00:00:00:00:03","device_batteryLevelLeft":"0%","device_batteryLevelMain":"not reported"}},
          {"Single level":{"device_address":"AA:00:00:00:00:04","device_batteryLevelMain":"%54"}}
        ],"device_not_connected":[
          {"Stale":{"device_address":"AA:00:00:00:00:05","device_vendorID":"0x004C","device_productID":"0x2024","device_batteryLevelLeft":"95%","device_batteryLevelCase":"87%"}}
        ]}]}
        """
        let details = NotchAudioOutput.airPodsDetails(in: report, addresses: ["aa0000000001", "aa0000000002", "aa0000000003", "aa0000000004", "aa0000000005"])
        let complete = try XCTUnwrap(details["aa0000000001"])
        XCTAssertEqual(complete.displayName, "Custom AirPods")
        XCTAssertEqual(complete.battery, .init(leftPercent: 87, rightPercent: 72, casePercent: 63, mainPercent: 100))
        XCTAssertEqual(complete.battery?.hasEarReadings, true)
        XCTAssertEqual(complete.battery?.hasBothEarReadings, true)
        XCTAssertFalse(complete.isAirPods, "An active HAL match can use metadata without using it as proof of product identity")

        XCTAssertEqual(details["aa0000000002"]?.battery, .init(casePercent: 32))
        XCTAssertEqual(details["aa0000000002"]?.battery?.hasEarReadings, false)
        XCTAssertEqual(details["aa0000000002"]?.battery?.hasBothEarReadings, false)
        XCTAssertEqual(details["aa0000000003"]?.battery, .init(leftPercent: 0))
        XCTAssertEqual(details["aa0000000003"]?.battery?.hasEarReadings, true)
        XCTAssertEqual(details["aa0000000003"]?.battery?.hasBothEarReadings, false)
        XCTAssertEqual(details["aa0000000004"]?.battery, .init(mainPercent: 54))
        XCTAssertEqual(details["aa0000000004"]?.battery?.hasEarReadings, false)
        XCTAssertEqual(details["aa0000000004"]?.battery?.hasBothEarReadings, false)
        XCTAssertEqual(details["aa0000000005"]?.isAirPods, true)
        XCTAssertNil(details["aa0000000005"]?.battery)
    }

    func testBluetoothReportCombinesComplementaryComponentsAndDropsConflicts() {
        let report = """
        {"SPBluetoothDataType":[{"device_connected":[
          {"Split":{"device_address":"AA:00:00:00:00:01","device_batteryLevelLeft":"79%","device_batteryLevelCase":"85%"}},
          {"Split":{"device_address":"AA:00:00:00:00:01","device_batteryLevelRight":"62%"}},
          {"Conflict":{"device_address":"AA:00:00:00:00:02","device_batteryLevelLeft":"78%","device_batteryLevelRight":"47%"}},
          {"Conflict":{"device_address":"AA:00:00:00:00:02","device_batteryLevelLeft":"68%","device_batteryLevelRight":"47%"}}
        ]}]}
        """
        let details = NotchAudioOutput.airPodsDetails(in: report, addresses: ["aa0000000001", "aa0000000002"])
        XCTAssertEqual(details["aa0000000001"]?.battery, .init(leftPercent: 79, rightPercent: 62, casePercent: 85))
        XCTAssertEqual(details["aa0000000002"]?.battery, .init(rightPercent: 47))
    }

    func testMetadataCompletesSameNoticeWithoutReplayingOrChangingItsIdentity() throws {
        let endpoint = "bluetooth-output"
        let battery = NotchAudioNotice.Battery(leftPercent: 65, rightPercent: 71)
        var connections = NotchAudioConnections()
        XCTAssertTrue(connections.update([:]).arrivals.isEmpty)
        let first = try XCTUnwrap(connections.update([endpoint: .airPods], displayNames: [endpoint: "Custom AirPods"]).arrivals.first)
        XCTAssertNil(first.battery)

        let details = connections.update([endpoint: .airPods], displayNames: [endpoint: "Custom AirPods"], batteries: [endpoint: battery])
        XCTAssertTrue(details.arrivals.isEmpty)
        XCTAssertEqual(details.updates, [.init(id: first.id, kind: .airPods, displayName: "Custom AirPods", battery: battery)])
        XCTAssertTrue(connections.update([endpoint: .airPods], displayNames: [endpoint: "Custom AirPods"], batteries: [endpoint: battery]).updates.isEmpty)
        XCTAssertEqual(connections.update([:]).removals, [first.id])

        var baseline = NotchAudioConnections()
        XCTAssertTrue(baseline.update([endpoint: .airPods]).arrivals.isEmpty)
        XCTAssertTrue(baseline.update([endpoint: .airPods], displayNames: [endpoint: "Existing"], batteries: [endpoint: battery]).updates.isEmpty)
    }

    func testAdditionalBatteryReadingPreservesPreviouslyReportedComponents() throws {
        let address = "aa0000000001"
        let first = """
        {"SPBluetoothDataType":[{"device_connected":[{"Custom name":{"device_address":"AA:00:00:00:00:01",
          "device_vendorID":"0x004C","device_productID":"0x2024","device_batteryLevelLeft":"68%",
          "device_batteryLevelCase":"76%","device_batteryLevelMain":"70%"}}]}]}
        """
        let second = """
        {"SPBluetoothDataType":[{"device_connected":[{"Custom name":{"device_address":"AA:00:00:00:00:01",
          "device_batteryLevelRight":"65%"}}]}]}
        """
        let prior = try XCTUnwrap(NotchAudioOutput.airPodsDetails(in: first, addresses: [address])[address])
        let new = try XCTUnwrap(NotchAudioOutput.airPodsDetails(in: second, addresses: [address])[address])
        XCTAssertEqual(prior.battery, .init(leftPercent: 68, casePercent: 76, mainPercent: 70))
        XCTAssertEqual(prior.battery?.hasBothEarReadings, false)
        XCTAssertEqual(new.battery?.hasBothEarReadings, false)
        let combined = new.supplementing(prior)
        XCTAssertTrue(combined.isAirPods)
        XCTAssertEqual(combined.displayName, "Custom name")
        XCTAssertEqual(combined.battery, .init(leftPercent: 68, rightPercent: 65, casePercent: 76, mainPercent: 70))
        XCTAssertEqual(combined.battery?.hasBothEarReadings, true)
    }

    func testSeedRepeatedSnapshotsRemovalAndReconnect() throws {
        let existing = "existing-output"
        let firstBluetoothProfile = NotchAudioOutput.bluetoothConnectionKey("00-01-02-03-04-05:output")
        let secondBluetoothProfile = NotchAudioOutput.bluetoothConnectionKey("00:01:02:03:04:05:input")
        XCTAssertEqual(firstBluetoothProfile, secondBluetoothProfile)
        XCTAssertEqual(NotchAudioOutput.bluetoothConnectionKey("opaque-device-id"), "opaque-device-id")

        var connections = NotchAudioConnections()
        XCTAssertTrue(connections.update([existing: .headphones]).arrivals.isEmpty)
        XCTAssertTrue(connections.update([:]).removals.isEmpty)
        let battery = NotchAudioNotice.Battery(leftPercent: 72, rightPercent: 65)
        let arrival = try XCTUnwrap(connections.update([firstBluetoothProfile: .airPods],
                                                       batteries: [firstBluetoothProfile: battery]).arrivals.first)
        XCTAssertEqual(arrival.kind, .airPods)
        XCTAssertEqual(arrival.battery, battery)
        XCTAssertNotEqual(arrival.id, firstBluetoothProfile)

        let repeated = connections.update([secondBluetoothProfile: .airPods])
        XCTAssertTrue(repeated.arrivals.isEmpty)
        XCTAssertTrue(repeated.removals.isEmpty)
        XCTAssertEqual(connections.update([:]).removals, [arrival.id])
        let reconnect = try XCTUnwrap(connections.update([secondBluetoothProfile: .airPods]).arrivals.first)
        XCTAssertNotEqual(reconnect.id, arrival.id)
        XCTAssertNil(reconnect.battery)
        var restarted = NotchAudioConnections()
        XCTAssertTrue(restarted.update([secondBluetoothProfile: .airPods]).arrivals.isEmpty)
    }

    func testAirPodsModelClassificationCoversAllGenerationsAndPreservesModelAcrossUpdates() throws {
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2002), .airPodsGen1_2)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x200F), .airPodsGen1_2)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2013), .airPodsGen3)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2019), .airPodsGen4)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x201B), .airPodsGen4)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x200E), .airPodsPro1)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2014), .airPodsPro2)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2024), .airPodsPro2)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2027), .airPodsPro3)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x200A), .airPodsMax)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x201F), .airPodsMax)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x202D), .airPodsMax)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x201D), .powerbeatsPro2)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2012), .powerbeatsFit)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x202F), .powerbeatsFit)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2026), .beatsSoloBuds)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2011), .beatsStudioBudsPlus)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2016), .beatsStudioBudsPlus)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2017), .beatsStudioPro)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2025), .beatsSolo4)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2010), .beatsFlex)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x202C), .beatsPill)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x200B), .beatsEarbuds)
        XCTAssertEqual(AirPodsModel(appleProductID: 0x2009), .beatsHeadphones)
        XCTAssertNil(AirPodsModel(appleProductID: 0x1234))

        XCTAssertFalse(AirPodsModel.airPodsMax.hasChargingCase)
        XCTAssertTrue(AirPodsModel.airPodsMax.isOverEar)
        XCTAssertFalse(AirPodsModel.beatsFlex.hasChargingCase)
        XCTAssertFalse(AirPodsModel.beatsFlex.isOverEar)
        XCTAssertFalse(AirPodsModel.beatsPill.hasChargingCase)
        XCTAssertFalse(AirPodsModel.beatsPill.isOverEar)
        XCTAssertTrue(AirPodsModel.powerbeatsPro2.hasChargingCase)
        XCTAssertTrue(AirPodsModel.airPodsPro2.hasChargingCase)
        XCTAssertEqual(AirPodsModel.infer(from: ["Apple_AirPodsMax"]), .airPodsMax)
        XCTAssertEqual(AirPodsModel.infer(from: ["Powerbeats Pro 2"]), .powerbeatsPro2)
        XCTAssertEqual(AirPodsModel.infer(from: ["Beats Solo Buds"]), .beatsSoloBuds)
        XCTAssertEqual(AirPodsModel.infer(from: ["Beats Pill"]), .beatsPill)
        XCTAssertEqual(AirPodsModel.infer(from: ["Beats Flex"]), .beatsFlex)
        XCTAssertEqual(AirPodsModel.infer(from: ["AirPods 4"]), .airPodsGen4)
        XCTAssertEqual(AirPodsModel.infer(from: ["AirPods Pro 3"]), .airPodsPro3)
        XCTAssertNil(AirPodsModel.infer(from: ["AirPods"]))
        XCTAssertNil(AirPodsModel.infer(from: ["  AirPods  "]))
        XCTAssertEqual(AirPodsModel.infer(from: ["AirPods 2"]), .airPodsGen1_2)
        XCTAssertEqual(AirPodsModel.infer(from: ["AirPods (2nd generation)"]), .airPodsGen1_2)

        let report = """
        {"SPBluetoothDataType":[{"device_connected":[
          {"Studio Max":{"device_address":"AA:00:00:00:00:10","device_vendorID":"0x004C","device_productID":"0x202D","device_batteryLevelMain":"88%"}},
          {"Daily Buds":{"device_address":"AA:00:00:00:00:11","device_vendorID":"0x004C","device_productID":"0x2019","device_batteryLevelLeft":"91%","device_batteryLevelRight":"89%"}}
        ]}]}
        """
        let details = NotchAudioOutput.airPodsDetails(in: report, addresses: ["aa0000000010", "aa0000000011"])
        XCTAssertEqual(details["aa0000000010"]?.isAirPods, true)
        XCTAssertEqual(details["aa0000000010"]?.model, .airPodsMax)
        XCTAssertEqual(details["aa0000000010"]?.productID, 0x202D)
        XCTAssertEqual(details["aa0000000011"]?.model, .airPodsGen4)
        XCTAssertEqual(details["aa0000000011"]?.productID, 0x2019)

        var state = NotchAudioConnections()
        let key = "bluetooth:aa0000000010"
        _ = state.update([:])
        let arrival = try XCTUnwrap(state.update([key: .airPods], displayNames: [key: "Studio Max"]).arrivals.first)
        XCTAssertNil(arrival.model)
        let enriched = try XCTUnwrap(state.update([key: .airPods], models: [key: .airPodsMax], productIDs: [key: 0x202D],
                                                  displayNames: [key: "Studio Max"]).updates.first)
        XCTAssertEqual(enriched.id, arrival.id)
        XCTAssertEqual(enriched.model, .airPodsMax)
        XCTAssertEqual(enriched.productID, 0x202D)
    }

    func testAdoptingHALNoticePreservesSingleEarPlacementAndBatteryDuringHandoff() {
        let bleNotice = NotchAudioNotice(
            id: "proximity-airPodsPro2-1",
            kind: .airPods,
            model: .airPodsPro2,
            productID: 0x2024,
            displayName: "AirPods Pro",
            battery: .init(leftPercent: 90, rightPercent: 90, casePercent: 76),
            placement: .init(left: true, right: false)
        )
        let halInitial = NotchAudioNotice(
            id: "hal-uuid-1",
            kind: .airPods,
            model: nil,
            productID: nil,
            displayName: "Bernards AirPods Pro",
            battery: .init(leftPercent: 92, rightPercent: 94),
            placement: .init(left: nil, right: nil)
        )

        let adopted = bleNotice.adoptingHALNotice(halInitial)
        XCTAssertEqual(adopted.id, "hal-uuid-1")
        XCTAssertEqual(adopted.model, .airPodsPro2)
        XCTAssertEqual(adopted.productID, 0x2024)
        XCTAssertEqual(adopted.displayName, "Bernards AirPods Pro")
        XCTAssertEqual(adopted.placement, .init(left: true, right: false))
        XCTAssertEqual(adopted.battery, .init(leftPercent: 92, rightPercent: 94, casePercent: 76))
        XCTAssertNil(adopted.previousPlacement)

        // When HAL subsequently reports the second ear also came out, transition incrementally
        let halBothOut = NotchAudioNotice(
            id: "hal-uuid-1",
            kind: .airPods,
            model: .airPodsPro2,
            productID: 0x2024,
            displayName: "Bernards AirPods Pro",
            battery: .init(leftPercent: 92, rightPercent: 94),
            placement: .init(left: true, right: true)
        )
        let progressed = adopted.adoptingHALNotice(halBothOut)
        XCTAssertEqual(progressed.placement, .init(left: true, right: true))
        XCTAssertEqual(progressed.previousPlacement, .init(left: true, right: false))
    }
}

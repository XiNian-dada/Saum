import XCTest
@testable import SysPulseCore

final class NotchAudioConnectionsTests: XCTestCase {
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

    func testSeedRepeatedSnapshotsRemovalAndReconnect() throws {
        let existing = "existing-output"
        let firstBluetoothProfile = NotchAudioOutput.bluetoothConnectionKey("00-01-02-03-04-05:output")
        let secondBluetoothProfile = NotchAudioOutput.bluetoothConnectionKey("00:01:02:03:04:05:input")
        XCTAssertEqual(firstBluetoothProfile, secondBluetoothProfile)
        XCTAssertEqual(NotchAudioOutput.bluetoothConnectionKey("opaque-device-id"), "opaque-device-id")

        var connections = NotchAudioConnections()
        XCTAssertTrue(connections.update([existing: .headphones]).arrivals.isEmpty)
        XCTAssertTrue(connections.update([:]).removals.isEmpty)
        let arrival = try XCTUnwrap(connections.update([firstBluetoothProfile: .airPods]).arrivals.first)
        XCTAssertEqual(arrival.kind, .airPods)
        XCTAssertNotEqual(arrival.id, firstBluetoothProfile)

        let repeated = connections.update([secondBluetoothProfile: .airPods])
        XCTAssertTrue(repeated.arrivals.isEmpty)
        XCTAssertTrue(repeated.removals.isEmpty)
        XCTAssertEqual(connections.update([:]).removals, [arrival.id])
        let reconnect = try XCTUnwrap(connections.update([secondBluetoothProfile: .airPods]).arrivals.first)
        XCTAssertNotEqual(reconnect.id, arrival.id)
        var restarted = NotchAudioConnections()
        XCTAssertTrue(restarted.update([secondBluetoothProfile: .airPods]).arrivals.isEmpty)
    }
}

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

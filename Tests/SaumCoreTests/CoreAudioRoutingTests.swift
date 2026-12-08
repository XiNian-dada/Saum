import SaumCore
import XCTest

final class CoreAudioRoutingTests: XCTestCase {
    func testFilterHidesEmptyAndAppleAggregateButKeepsInstalledVirtualOutputs() {
        let devices = [
            device(1, "Aggregate", uid: "Apple.CADefaultDeviceAggregate", transport: .virtual),
            device(2, "   ", transport: .usb),
            device(3, "BlackHole 2ch", uid: "BlackHole2ch", transport: .virtual),
            device(4, "Loopback Audio", uid: "Loopback", transport: .virtual),
            device(5, "USB DAC", transport: .usb)
        ]

        let filtered = AudioRoutingPolicy.filterAndSortOutputDevices(devices, defaultID: 5)

        XCTAssertEqual(filtered.map(\.id), [3, 4, 5])
        XCTAssertEqual(filtered.map(\.isDefault), [false, false, true])
    }

    func testDefaultAggregateIsRetainedAndDefaultFlagIsRecomputed() {
        let aggregate = device(1, "System Audio", uid: "Apple.CADefaultDeviceAggregate", transport: .virtual, isDefault: false)
        let real = device(2, "Speakers", transport: .builtIn, isDefault: true)

        let filtered = AudioRoutingPolicy.filterAndSortOutputDevices([aggregate, real], defaultID: 1)

        XCTAssertEqual(filtered.map(\.id), [2, 1])
        XCTAssertEqual(filtered.map(\.isDefault), [false, true])
    }

    func testSortIsDeterministicWithBuiltInFirstAndAlphabeticalExternalDevices() {
        let devices = [
            device(5, "USB Z", transport: .usb),
            device(3, "Built-in Speakers", transport: .builtIn),
            device(4, "Bluetooth Headphones", transport: .bluetooth),
            device(2, "USB A", transport: .usb)
        ]

        let result = AudioRoutingPolicy.filterAndSortOutputDevices(devices, defaultID: nil)

        XCTAssertEqual(result.map(\.id), [3, 4, 2, 5])
    }

    func testSymbolNamesMapTransportAndRecognizedHeadphones() {
        XCTAssertEqual(device(1, "Built-in", transport: .builtIn).symbolName, "macbook")
        XCTAssertEqual(device(2, "AirPods Pro", transport: .bluetooth).symbolName, "airpodspro")
        XCTAssertEqual(device(3, "Beats Studio", transport: .bluetoothLE).symbolName, "airpodspro")
        XCTAssertEqual(device(4, "Wireless", transport: .bluetooth).symbolName, "headphones")
        XCTAssertEqual(device(5, "USB DAC", transport: .usb).symbolName, "cable.connector")
        XCTAssertEqual(device(6, "TV", transport: .hdmi).symbolName, "display")
        XCTAssertEqual(device(7, "Living Room", transport: .airPlay).symbolName, "airplayaudio")
    }

    func testInputMuteStateHelpers() {
        XCTAssertFalse(AudioInputMuteState.unavailable.isMuted)
        XCTAssertFalse(AudioInputMuteState.unavailable.canToggle)
        XCTAssertNil(AudioInputMuteState.unavailable.deviceName)

        let muted = AudioInputMuteState.muted(deviceName: "USB Mic")
        XCTAssertTrue(muted.isMuted)
        XCTAssertTrue(muted.canToggle)
        XCTAssertEqual(muted.deviceName, "USB Mic")

        let unmuted = AudioInputMuteState.unmuted(deviceName: "Built-in Mic")
        XCTAssertFalse(unmuted.isMuted)
        XCTAssertTrue(unmuted.canToggle)

        let unsupported = AudioInputMuteState.unsupported(deviceName: "Camera Mic")
        XCTAssertFalse(unsupported.isMuted)
        XCTAssertFalse(unsupported.canToggle)
        XCTAssertEqual(unsupported.deviceName, "Camera Mic")
    }

    private func device(
        _ id: UInt32,
        _ name: String,
        uid: String = "device-uid-\(UUID().uuidString)",
        transport: AudioDeviceTransportKind,
        isDefault: Bool = false
    ) -> AudioOutputDeviceInfo {
        AudioOutputDeviceInfo(id: id, uid: uid, name: name, transport: transport, isDefault: isDefault)
    }
}

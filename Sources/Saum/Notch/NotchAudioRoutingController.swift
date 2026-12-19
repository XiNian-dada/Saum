import AudioToolbox
import CoreAudio
import Foundation
import SaumCore

/// Architecture: reads live output and microphone routing state and applies explicit user selections.
/// Invariant: only visible devices with active output channels are offered. Mute state covers writable input channels.
/// Troubleshooting: if a route is absent or mute is unsupported, inspect property scope, channel buffers, and settable flags.
@MainActor
final class NotchAudioRoutingController {
    private typealias Property = NotchAudioMonitor.Property

    func refreshSnapshot() -> AudioRoutingSnapshot {
        let defaultOutputID = Self.readDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
        let rawDevices = Self.deviceIDs().compactMap { deviceID -> AudioOutputDeviceInfo? in
            guard Self.readUInt32(deviceID, selector: kAudioDevicePropertyDeviceIsAlive) != 0,
                  Self.readUInt32(deviceID, selector: kAudioDevicePropertyIsHidden) == 0,
                  Self.channelCount(deviceID, scope: kAudioDevicePropertyScopeOutput) > 0,
                  let name = Property(deviceID, kAudioObjectPropertyName).readString() else {
                return nil
            }
            let uid = Property(deviceID, kAudioDevicePropertyDeviceUID).readString() ?? ""
            let transport = Self.readUInt32(deviceID, selector: kAudioDevicePropertyTransportType)
            return AudioOutputDeviceInfo(
                id: deviceID,
                uid: uid,
                name: name,
                transport: Self.transportKind(transport),
                isDefault: deviceID == defaultOutputID
            )
        }
        let devices = AudioRoutingPolicy.filterAndSortOutputDevices(rawDevices, defaultID: defaultOutputID)
        return AudioRoutingSnapshot(
            outputDevices: devices,
            defaultOutputDeviceID: defaultOutputID,
            micState: Self.readInputMuteState()
        )
    }

    @discardableResult
    func selectOutputDevice(id: AudioDeviceID) -> AudioRoutingSnapshot {
        var address = Property(Property.systemObject, kAudioHardwarePropertyDefaultOutputDevice).address
        var deviceID = id
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectSetPropertyData(
            Property.systemObject,
            &address,
            0,
            nil,
            size,
            &deviceID
        )
        return refreshSnapshot()
    }

    @discardableResult
    func toggleDefaultInputMute() -> AudioRoutingSnapshot {
        let inputID = Self.readDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
        if inputID != kAudioObjectUnknown, let status = Self.inputMuteStatus(inputID) {
            let next: UInt32 = status.values.allSatisfy { $0 != 0 } ? 0 : 1
            for muteAddress in status.addresses {
                var mutableAddress = muteAddress
                var value = next
                AudioObjectSetPropertyData(inputID, &mutableAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
            }
        }
        return refreshSnapshot()
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        Property(Property.systemObject, kAudioHardwarePropertyDevices).readUInt32Values() ?? []
    }

    private static func readDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID {
        Property(Property.systemObject, selector).readValue(as: AudioDeviceID.self) ?? kAudioObjectUnknown
    }

    private static func readUInt32(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> UInt32 {
        Property(objectID, selector).readValue(as: UInt32.self) ?? 0
    }

    private static func channelCount(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        let property = Property(deviceID, kAudioDevicePropertyStreamConfiguration, scope)
        var propertyAddress = property.address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &propertyAddress, 0, nil, &size) == noErr,
              Int(size) >= MemoryLayout<AudioBufferList>.size else { return 0 }
        let allocatedBytes = Int(size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: allocatedBytes, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { buffer.deallocate() }
        guard property.read(into: buffer, size: &size) == noErr,
              Int(size) >= MemoryLayout<AudioBufferList>.size,
              Int(size) <= allocatedBytes else { return 0 }
        let rawList = buffer.assumingMemoryBound(to: AudioBufferList.self)
        let bufferCount = Int(rawList.pointee.mNumberBuffers)
        guard let buffersOffset = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers),
              bufferCount >= 0,
              buffersOffset + bufferCount * MemoryLayout<AudioBuffer>.stride <= Int(size) else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(rawList)
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func transportKind(_ transport: UInt32) -> AudioDeviceTransportKind {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth: .bluetooth
        case kAudioDeviceTransportTypeBluetoothLE: .bluetoothLE
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeAirPlay: .airPlay
        case kAudioDeviceTransportTypeHDMI: .hdmi
        case kAudioDeviceTransportTypeVirtual: .virtual
        default: .unknown
        }
    }

    private static func readInputMuteState() -> AudioInputMuteState {
        let inputID = readDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
        guard inputID != kAudioObjectUnknown,
              let name = Property(inputID, kAudioObjectPropertyName).readString() else { return .unavailable }
        guard let status = inputMuteStatus(inputID) else { return .unsupported(deviceName: name) }
        let isMuted = status.values.allSatisfy { $0 != 0 }
        return isMuted ? .muted(deviceName: name) : .unmuted(deviceName: name)
    }

    private static func readMuteValue(_ deviceID: AudioDeviceID, address propertyAddress: AudioObjectPropertyAddress) -> UInt32? {
        Property(deviceID, address: propertyAddress).readUInt32()
    }

    private static func inputMuteStatus(_ deviceID: AudioDeviceID) -> (addresses: [AudioObjectPropertyAddress], values: [UInt32])? {
        let masterAddress = Property(deviceID, kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput).address
        if isSettable(deviceID, address: masterAddress),
           let value = readMuteValue(deviceID, address: masterAddress) {
            return ([masterAddress], [value])
        }
        let inputChannels = max(1, channelCount(deviceID, scope: kAudioDevicePropertyScopeInput))
        var addresses: [AudioObjectPropertyAddress] = []
        var values: [UInt32] = []
        for channel in 1...inputChannels {
            let channelAddress = Property(
                deviceID,
                kAudioDevicePropertyMute,
                kAudioDevicePropertyScopeInput,
                AudioObjectPropertyElement(channel)
            ).address
            guard isSettable(deviceID, address: channelAddress),
                  let value = readMuteValue(deviceID, address: channelAddress) else { continue }
            addresses.append(channelAddress)
            values.append(value)
        }
        guard !addresses.isEmpty else { return nil }
        return (addresses, values)
    }

    private static func isSettable(_ deviceID: AudioDeviceID, address propertyAddress: AudioObjectPropertyAddress) -> Bool {
        var mutableAddress = propertyAddress
        var isWritable = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(deviceID, &mutableAddress, &isWritable) == noErr && isWritable.boolValue
    }
}

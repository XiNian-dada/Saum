import AudioToolbox
import CoreAudio
import Foundation
import SaumCore

@MainActor
final class NotchAudioRoutingController {
    func refreshSnapshot() -> AudioRoutingSnapshot {
        let defaultOutputID = Self.readDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
        let rawDevices = Self.deviceIDs().compactMap { deviceID -> AudioOutputDeviceInfo? in
            guard Self.readUInt32(deviceID, selector: kAudioDevicePropertyDeviceIsAlive) != 0,
                  Self.readUInt32(deviceID, selector: kAudioDevicePropertyIsHidden) == 0,
                  Self.channelCount(deviceID, scope: kAudioDevicePropertyScopeOutput) > 0,
                  let name = Self.readString(deviceID, selector: kAudioObjectPropertyName) else {
                return nil
            }
            let uid = Self.readString(deviceID, selector: kAudioDevicePropertyDeviceUID) ?? ""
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
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var deviceID = id
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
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

    private static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        var propertyAddress = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &propertyAddress, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioDeviceID>.size) else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObject, &propertyAddress, 0, nil, &size, &ids) == noErr else { return [] }
        let actualCount = min(count, Int(size) / MemoryLayout<AudioDeviceID>.size)
        return Array(ids.prefix(actualCount))
    }

    private static func readDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID {
        readValue(systemObject, selector: selector) ?? kAudioObjectUnknown
    }

    private static func readUInt32(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> UInt32 {
        readValue(objectID, selector: selector) ?? 0
    }

    private static func readValue<T>(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> T? {
        var propertyAddress = address(selector)
        guard AudioObjectHasProperty(objectID, &propertyAddress) else { return nil }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { storage.deallocate() }
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(objectID, &propertyAddress, 0, nil, &size, storage) == noErr else { return nil }
        return storage.load(as: T.self)
    }

    private static func readString(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var propertyAddress = address(selector)
        guard AudioObjectHasProperty(objectID, &propertyAddress) else { return nil }
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(objectID, &propertyAddress, 0, nil, &size, &value) == noErr,
              let string = value?.takeRetainedValue() else { return nil }
        return string as String
    }

    private static func channelCount(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var propertyAddress = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &propertyAddress, 0, nil, &size) == noErr,
              Int(size) >= MemoryLayout<AudioBufferList>.size else { return 0 }
        let allocatedBytes = Int(size)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: allocatedBytes, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &propertyAddress, 0, nil, &size, buffer) == noErr,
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
              let name = readString(inputID, selector: kAudioObjectPropertyName) else { return .unavailable }
        guard let status = inputMuteStatus(inputID) else { return .unsupported(deviceName: name) }
        let isMuted = status.values.allSatisfy { $0 != 0 }
        return isMuted ? .muted(deviceName: name) : .unmuted(deviceName: name)
    }

    private static func readMuteValue(_ deviceID: AudioDeviceID, address propertyAddress: AudioObjectPropertyAddress) -> UInt32? {
        var mutableAddress = propertyAddress
        guard AudioObjectHasProperty(deviceID, &mutableAddress) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &mutableAddress, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func inputMuteStatus(_ deviceID: AudioDeviceID) -> (addresses: [AudioObjectPropertyAddress], values: [UInt32])? {
        let masterAddress = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput)
        if isSettable(deviceID, address: masterAddress),
           let value = readMuteValue(deviceID, address: masterAddress) {
            return ([masterAddress], [value])
        }
        let inputChannels = max(1, channelCount(deviceID, scope: kAudioDevicePropertyScopeInput))
        var addresses: [AudioObjectPropertyAddress] = []
        var values: [UInt32] = []
        for channel in 1...inputChannels {
            let channelAddress = address(
                kAudioDevicePropertyMute,
                scope: kAudioDevicePropertyScopeInput,
                element: AudioObjectPropertyElement(channel)
            )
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

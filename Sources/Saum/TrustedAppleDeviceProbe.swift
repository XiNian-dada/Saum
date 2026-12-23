import CoreFoundation
import Darwin
import Foundation
import IOKit
import SaumCore

enum TrustedAppleDeviceProbe {
    /// Check public USB descriptors first. An empty port should not launch a helper.
    static func hasMobileDevice() -> Bool {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func number(_ key: String) -> UInt16? {
                let value = IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue() as? NSNumber
                return value.flatMap { UInt16(exactly: $0.intValue) }
            }
            if USBConnections.classifyAccessory(vendorID: number("idVendor"), productID: number("idProduct"), productName: "").isAppleMobileDevice {
                return true
            }
        }
        return false
    }

    private typealias Device = UnsafeRawPointer
    private typealias CopyValues = @convention(c) (Device, CFString?, CFString?) -> Unmanaged<CFTypeRef>?

    static func emitJSON() {
        let data = (try? JSONEncoder().encode(devices())) ?? Data("[]".utf8)
        FileHandle.standardOutput.write(data)
    }

    private static func devices() -> [TrustedAppleDeviceTelemetry] {
        guard let library = dlopen(
            "/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice",
            RTLD_LAZY | RTLD_LOCAL
        ) else { return [] }
        defer { dlclose(library) }

        typealias CreateDeviceList = @convention(c) () -> Unmanaged<CFArray>?
        typealias DeviceCall = @convention(c) (Device) -> Int32
        typealias DeviceLocation = @convention(c) (Device) -> UInt32
        typealias DeviceUSBProduct = @convention(c) (Device) -> Int32
        typealias StartDiagnostics = @convention(c) (Device, CFString, CFDictionary?, UnsafeMutablePointer<Device?>) -> Int32
        typealias SendMessage = @convention(c) (Device, CFDictionary, Int) -> Int32
        typealias ReceiveMessage = @convention(c) (Device, UnsafeMutablePointer<Unmanaged<CFTypeRef>?>, UnsafeMutablePointer<Int>?) -> Int32
        typealias InvalidateConnection = @convention(c) (Device) -> Void

        guard let create = symbol(library, "AMDCreateDeviceList", as: CreateDeviceList.self),
              let copyValues = symbol(library, "AMDeviceCopyValue", as: CopyValues.self),
              let getInterface = symbol(library, "AMDeviceGetInterfaceType", as: DeviceCall.self),
              let getLocation = symbol(library, "AMDeviceUSBLocationID", as: DeviceLocation.self),
              let getUSBProduct = symbol(library, "AMDeviceUSBProductID", as: DeviceUSBProduct.self),
              let connect = symbol(library, "AMDeviceConnect", as: DeviceCall.self),
              let disconnect = symbol(library, "AMDeviceDisconnect", as: DeviceCall.self),
              let isPaired = symbol(library, "AMDeviceIsPaired", as: DeviceCall.self),
              let startSession = symbol(library, "AMDeviceStartSession", as: DeviceCall.self),
              let stopSession = symbol(library, "AMDeviceStopSession", as: DeviceCall.self),
              let startDiagnostics = symbol(library, "AMDeviceSecureStartService", as: StartDiagnostics.self),
              let sendMessage = symbol(library, "AMDServiceConnectionSendMessage", as: SendMessage.self),
              let receiveMessage = symbol(library, "AMDServiceConnectionReceiveMessage", as: ReceiveMessage.self),
              let invalidateConnection = symbol(library, "AMDServiceConnectionInvalidate", as: InvalidateConnection.self),
              let list = create()?.takeRetainedValue() else { return [] }

        var output: [TrustedAppleDeviceTelemetry] = []
        for index in 0..<CFArrayGetCount(list) {
            guard let rawDevice = CFArrayGetValueAtIndex(list, index) else { continue }
            let device = rawDevice
            guard getInterface(device) == 1,
                  USBConnections.classifyAccessory(vendorID: 0x05AC, productID: UInt16(exactly: getUSBProduct(device)), productName: "").isAppleMobileDevice,
                  connect(device) == 0 else { continue }
            defer { _ = disconnect(device) }
            guard isPaired(device) == 1, startSession(device) == 0 else { continue }
            defer { _ = stopSession(device) }

            func value(_ domain: String?, _ key: String? = nil) -> Any? {
                copyValues(device, domain as CFString?, key as CFString?)?.takeRetainedValue()
            }

            guard let deviceClass = value(nil, "DeviceClass") as? String,
                  ["iPad", "iPhone"].contains(deviceClass) else { continue }
            let productType = value(nil, "ProductType") as? String ?? deviceClass
            let power = value("com.apple.mobile.battery") as? [String: Any] ?? [:]
            let diagnostics = diagnosticBattery(
                device,
                start: startDiagnostics,
                send: sendMessage,
                receive: receiveMessage,
                invalidate: invalidateConnection
            )
            let usage = value("com.apple.disk_usage") as? [String: Any] ?? [:]
            output.append(TrustedAppleDeviceTelemetry(
                locationID: getLocation(device),
                productType: productType,
                name: value(nil, "MarketingName") as? String ?? productType,
                operatingSystem: value(nil, "ProductVersion") as? String,
                chargePercent: integer(power["BatteryCurrentCapacity"]),
                isCharging: boolean(power["BatteryIsCharging"]),
                isExternallyConnected: boolean(power["ExternalConnected"]),
                rawMaximumCapacityMAh: integer(diagnostics?["AppleRawMaxCapacity"]),
                designCapacityMAh: integer(diagnostics?["DesignCapacity"]),
                nominalCapacityMAh: integer(diagnostics?["NominalChargeCapacity"]),
                cycleCount: integer(diagnostics?["CycleCount"]),
                temperatureC: integer(diagnostics?["Temperature"]).map { Double($0) / 100 },
                storageCapacityBytes: unsigned(usage["TotalDiskCapacity"]),
                storageAvailableBytes: unsigned(usage["TotalDataAvailable"])
            ))
        }
        return output
    }

    private static func diagnosticBattery(
        _ device: Device,
        start: @escaping @convention(c) (Device, CFString, CFDictionary?, UnsafeMutablePointer<Device?>) -> Int32,
        send: @escaping @convention(c) (Device, CFDictionary, Int) -> Int32,
        receive: @escaping @convention(c) (Device, UnsafeMutablePointer<Unmanaged<CFTypeRef>?>, UnsafeMutablePointer<Int>?) -> Int32,
        invalidate: @escaping @convention(c) (Device) -> Void
    ) -> [String: Any]? {
        var connection: Device?
        guard start(device, "com.apple.mobile.diagnostics_relay" as CFString, nil, &connection) == 0,
              let connection else { return nil }
        defer { invalidate(connection) }

        guard send(connection, ["Request": "IORegistry", "EntryClass": "AppleSmartBattery"] as CFDictionary, 100) == 0 else {
            return nil
        }
        var message: Unmanaged<CFTypeRef>?
        var format = 0
        guard receive(connection, &message, &format) == 0,
              let reply = message?.takeRetainedValue() as? [String: Any],
              reply["Status"] as? String == "Success",
              let diagnostics = reply["Diagnostics"] as? [String: Any],
              let registry = diagnostics["IORegistry"] as? [String: Any] else { return nil }
        return registry
    }

    private static func symbol<T>(_ library: UnsafeMutableRawPointer, _ name: String, as type: T.Type) -> T? {
        guard let pointer = dlsym(library, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let value = value as? NSNumber else { return nil }
        return value.intValue
    }

    private static func unsigned(_ value: Any?) -> UInt64? {
        guard let value = value as? NSNumber, value.int64Value >= 0 else { return nil }
        return value.uint64Value
    }

    private static func boolean(_ value: Any?) -> Bool? {
        (value as? NSNumber)?.boolValue
    }
}

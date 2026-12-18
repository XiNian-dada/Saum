import Darwin

/// Root-free AppleSMC reader and privileged AppleSMC fan controller using the 80-byte Apple Silicon/Intel struct ABI.
public struct SMCClient: Sendable {
    public static let structSize = SMCConnection.structSize
    public static let structStride = SMCConnection.structStride

    public init() {}

    static func requirePrivileges() throws {
        guard geteuid() == 0 else { throw SMCError.notPrivileged }
    }

    /// Reads only the requested AppleSMC domains over a single IOKit connection (zero calls when `options.isEmpty`).
    public func readSelectiveSnapshot(options: SMCSampleOptions) -> SMCSelectiveSnapshot {
        guard !options.isEmpty else { return .empty }
        return (try? SMCConnection.withConnection { connection in
            let thermal: SMCThermalPowerSnapshot
            if options.contains(.socTemp) || options.contains(.systemPower) || options.contains(.batteryTempAndPower) {
                thermal = readThermalAndPower(
                    on: connection,
                    includeSOCTemp: options.contains(.socTemp),
                    includeSystemPower: options.contains(.systemPower) || options.contains(.batteryTempAndPower),
                    includeBatteryPowerAndTemp: options.contains(.batteryTempAndPower)
                )
            } else {
                thermal = .empty
            }

            let control = options.contains(.batteryControl) ? readBatteryControlState(on: connection) : nil
            let fans: [FanInfo]?
            if options.contains(.fans) || options.contains(.fanTargets) {
                fans = try? readFans(on: connection, includeTargetRPM: options.contains(.fanTargets))
            } else {
                fans = nil
            }
            return SMCSelectiveSnapshot(thermalPower: thermal, batteryControl: control, fans: fans)
        }) ?? .empty
    }

    /// Reads thermal/power, battery control state, and fans over a single AppleSMC IOKit connection.
    public func readUnifiedSnapshot() -> SMCUnifiedSnapshot {
        let selective = readSelectiveSnapshot(options: .all)
        return SMCUnifiedSnapshot(
            thermalPower: selective.thermalPower,
            batteryControl: selective.batteryControl ?? .unsupported,
            fans: selective.fans
        )
    }
}

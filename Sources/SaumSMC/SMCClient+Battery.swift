extension SMCClient {
    private static let chargingControlKeys = ["CHTE", "CH0B"]
    private static let dischargeControlKeys = ["CHIE", "CH0I"]

    /// Reads battery-control flags and propagates unavailable or malformed SMC data.
    public func readBatteryControlStateStrict() throws -> SMCBatteryControlState {
        try SMCConnection.withConnection { connection in
            try readBatteryControlState(on: connection, strict: true)
        }
    }

    /// Reads hardware charge inhibit (`CHTE`/`CH0B`) and adapter discharge (`CHIE`/`CH0I`) flags without root.
    public func readBatteryControlState() -> SMCBatteryControlState {
        (try? SMCConnection.withConnection { connection in
            readBatteryControlState(on: connection)
        }) ?? .unsupported
    }

    func readBatteryControlState(on connection: SMCConnection) -> SMCBatteryControlState {
        (try? readBatteryControlState(on: connection, strict: false)) ?? .unsupported
    }

    private func readBatteryControlState(on connection: SMCConnection, strict: Bool) throws -> SMCBatteryControlState {
        let charging = try readBatteryControlBytes(Self.chargingControlKeys, strict: strict, on: connection)
        let discharge = try readBatteryControlBytes(Self.dischargeControlKeys, strict: strict, on: connection)
        return try Self.batteryControlState(
            chargingBytes: charging?.bytes,
            dischargeBytes: discharge?.bytes,
            chargingKey: charging?.key,
            strict: strict
        )
    }

    // Prefer modern Apple Silicon keys, then their Intel/older firmware counterparts.
    // Strict reads only fall back on confirmed absence (0x84). Telemetry also tolerates a failed read
    // and tries the next key, but a present empty payload still counts as supported in that tolerant path.
    private func readBatteryControlBytes(
        _ keys: [String], strict: Bool, on connection: SMCConnection
    ) throws -> (key: String, bytes: [UInt8])? {
        for key in keys {
            do {
                if let bytes = try connection.readOptionalKey(key) { return (key, bytes) }
            } catch {
                if strict { throw error }
            }
        }
        return nil
    }

    package static func parseBatteryControlState(
        chargingBytes: [UInt8]?,
        dischargeBytes: [UInt8]?
    ) throws -> SMCBatteryControlState {
        try batteryControlState(chargingBytes: chargingBytes, dischargeBytes: dischargeBytes, chargingKey: nil, strict: true)
    }

    private static func batteryControlState(
        chargingBytes: [UInt8]?, dischargeBytes: [UInt8]?, chargingKey: String?, strict: Bool
    ) throws -> SMCBatteryControlState {
        // CHTE spans four bytes, whereas legacy CH0B and discharge flags use the first byte.
        // Preserve strict parsing's existing any-byte charging check, including for a legacy payload.
        let chargingInhibited = try batteryControlFlag(
            chargingBytes, name: "charging", allBytes: strict || chargingKey == "CHTE", strict: strict
        )
        let dischargeActive = try batteryControlFlag(dischargeBytes, name: "discharge", allBytes: false, strict: strict)
        return SMCBatteryControlState(
            chargingInhibited: chargingInhibited,
            dischargeActive: dischargeActive,
            supportsChargeControl: chargingBytes != nil,
            supportsDischargeControl: dischargeBytes != nil
        )
    }

    private static func batteryControlFlag(_ bytes: [UInt8]?, name: String, allBytes: Bool, strict: Bool) throws -> Bool {
        guard let bytes else { return false }
        if strict && bytes.isEmpty { throw SMCError.unsupportedType("empty \(name) control key") }
        return allBytes ? bytes.contains(where: { $0 != 0 }) : (bytes.first ?? 0) != 0
    }

    /// Enables or pauses battery charging (`CHTE` on modern Apple Silicon, fallback `CH0B`/`CH0C`). Requires root.
    public func setChargingAllowed(_ allowed: Bool) throws {
        try Self.requirePrivileges()
        try SMCConnection.withConnection { connection in
            try writeChargingAllowed(allowed, on: connection)
        }
    }

    /// Enables or disables forced battery discharge while plugged in (`CHIE` or `CH0I`). Requires root.
    public func setDischargeMode(_ enabled: Bool) throws {
        try Self.requirePrivileges()
        try SMCConnection.withConnection { connection in
            guard let dischargeKey = batteryControlKey(Self.dischargeControlKeys, on: connection) else {
                throw SMCError.unsupportedType("CHIE/CH0I")
            }
            let dischargeValue: [UInt8] = dischargeKey == "CHIE" ? [enabled ? 0x08 : 0x00] : [enabled ? 0x01 : 0x00]
            if enabled {
                guard let chargingKey = batteryControlKey(Self.chargingControlKeys, on: connection) else {
                    throw SMCError.unsupportedType("CHTE/CH0B")
                }
                let companionKey = chargingKey == "CH0B" && connection.keyExists("CH0C") ? "CH0C" : nil
                // Keep inhibition and discharge inside one transaction. A failed write can already have taken effect,
                // so recovery must verify discharge is off before restoring charging, never blindly replay old bytes.
                try DischargeControlTransaction.enable(
                    preflight: {
                        guard connection.keyExists(dischargeKey), connection.keyExists(chargingKey) else {
                            throw SMCError.unsupportedType("discharge/charging control keys")
                        }
                    },
                    readOriginalChargingState: {
                        (primary: try connection.readKey(chargingKey).bytes,
                         companion: try companionKey.map { try connection.readKey($0).bytes })
                    },
                    disabledChargingState: (
                        primary: chargingKey == "CHTE" ? [0x01, 0x00, 0x00, 0x00] : [0x02],
                        companion: companionKey == nil ? nil : [0x02]
                    ),
                    writeCharging: { state in
                        try connection.writeKey(chargingKey, bytes: state.primary)
                        if let companionKey, let bytes = state.companion { try connection.writeKey(companionKey, bytes: bytes) }
                    },
                    writeDischarge: { try connection.writeKey(dischargeKey, bytes: dischargeValue) },
                    readbackVerify: { try connection.readKey(dischargeKey).bytes == dischargeValue },
                    disableDischarge: { try connection.writeKey(dischargeKey, bytes: [0x00]) },
                    verifyDischargeDisabled: { try connection.readKey(dischargeKey).bytes == [0x00] },
                    rollbackVerify: { state in
                        guard try connection.readKey(chargingKey).bytes == state.primary else { return false }
                        if let companionKey, let bytes = state.companion { return try connection.readKey(companionKey).bytes == bytes }
                        return true
                    }
                )
            } else {
                try DischargeControlTransaction.disable(
                    writeDischarge: { try connection.writeKey(dischargeKey, bytes: dischargeValue) },
                    readbackVerify: { try connection.readKey(dischargeKey).bytes == dischargeValue }
                )
            }
        }
    }

    private func batteryControlKey(_ keys: [String], on connection: SMCConnection) -> String? {
        keys.first { connection.keyExists($0) }
    }

    private func writeChargingAllowed(_ allowed: Bool, on connection: SMCConnection) throws {
        switch batteryControlKey(Self.chargingControlKeys, on: connection) {
        case "CHTE":
            try connection.writeKey("CHTE", bytes: allowed ? [0x00, 0x00, 0x00, 0x00] : [0x01, 0x00, 0x00, 0x00])
        case "CH0B":
            try connection.writeKey("CH0B", bytes: allowed ? [0x00] : [0x02])
            if connection.keyExists("CH0C") {
                try? connection.writeKey("CH0C", bytes: allowed ? [0x00] : [0x02])
            }
        default:
            throw SMCError.unsupportedType("CHTE/CH0B")
        }
    }
}

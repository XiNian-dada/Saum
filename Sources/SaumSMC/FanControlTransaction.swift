import Foundation

/// Raw control values are read before the first write. Telemetry can substitute a
/// measured RPM when the target is unavailable, which is unsuitable for rollback.
enum FanControlTransaction {
    struct Change {
        let key: String
        let bytes: [UInt8]
    }

    struct UnverifiedRecovery: LocalizedError {
        let keys: [String]
        var errorDescription: String? { "FAN_RECOVERY_UNVERIFIED " + keys.joined(separator: ",") }
    }

    static func autoChanges(
        indices: [Int],
        otherFanModes: [(fanIndex: Int, bytes: [UInt8])],
        hasTestKey: Bool
    ) throws -> [Change] {
        guard !indices.isEmpty else { return [] }
        var changes = indices.map { Change(key: "F\($0)Md", bytes: [0]) }
        if hasTestKey {
            let othersAreAutomatic = try otherFanModes.allSatisfy {
                try SMCClient.parseFanMode($0.bytes, fanIndex: $0.fanIndex) == .auto
            }
            if othersAreAutomatic {
                changes.append(Change(key: "Ftst", bytes: [0]))
            }
        }
        return changes
    }

    private static func isFanModeKey(_ key: String) -> Bool {
        key.count == 4 && key.hasPrefix("F") && key.hasSuffix("Md")
    }

    static func manualChanges(
        targets: [(fanIndex: Int, rpm: Double)], fans: [FanInfo], hasTestKey: Bool
    ) throws -> [Change] {
        guard !targets.isEmpty else { return [] }
        var changes: [Change] = hasTestKey ? [Change(key: "Ftst", bytes: [1])] : []
        for target in targets {
            guard fans.indices.contains(target.fanIndex), fans[target.fanIndex].index == target.fanIndex else {
                throw SMCError.invalidFanIndex(target.fanIndex)
            }
            let fan = fans[target.fanIndex]
            guard target.rpm.isFinite, fan.minRPM.isFinite, fan.maxRPM.isFinite,
                  fan.maxRPM >= max(1, fan.minRPM) else {
                throw SMCError.unsupportedType("RPM range F\(fan.index)")
            }
            let rpm = SMCClient.clampRPM(target.rpm, min: fan.minRPM, max: fan.maxRPM)
            let bytes: [UInt8]
            switch fan.rpmDataType {
            case "flt ": bytes = SMCClient.encodeFloat(Float(rpm))
            case "fpe2": bytes = SMCClient.encodeFPE2(Float(rpm))
            default: throw SMCError.unsupportedType(fan.rpmDataType)
            }
            changes.append(Change(key: "F\(fan.index)Md", bytes: [1]))
            changes.append(Change(key: "F\(fan.index)Tg", bytes: bytes))
        }
        return changes
    }

    static func apply(
        _ changes: [Change],
        read: (String) throws -> [UInt8],
        write: (String, [UInt8]) throws -> Void
    ) throws {
        var original: [String: [UInt8]] = [:]
        for change in changes where original[change.key] == nil {
            let bytes = try read(change.key)
            guard bytes.count == change.bytes.count else {
                throw SMCError.unsupportedType(change.key)
            }
            original[change.key] = bytes
        }

        var attempted: [String] = []
        do {
            for change in changes {
                // Firmware may apply a write before returning an error. Probe live state before recovery;
                // blindly replaying old bytes can undo a later safety transition or be rejected by firmware.
                attempted.append(change.key)
                try write(change.key, change.bytes)
            }
        } catch {
            // Restore each key once, reversing the hardware operation order.
            var restored = Set<String>()
            for key in attempted.reversed() where restored.insert(key).inserted {
                guard let bytes = original[key] else { continue }
                if isFanModeKey(key), SMCClient.isAutomaticFanModeBytes(bytes) {
                    if !SMCClient.isAutomaticFanModeBytes((try? read(key)) ?? []) {
                        try? write(key, bytes)
                        // Apple Silicon firmware can reject writing mode 3 directly; fall back to mode 0.
                        if bytes != [0], !SMCClient.isAutomaticFanModeBytes((try? read(key)) ?? []) {
                            try? write(key, [0])
                        }
                    }
                } else if (try? read(key)) != bytes {
                    try? write(key, bytes)
                }
            }
            // Returning an automatic fan to system control may change its target,
            // and Apple Silicon firmware can settle an automatic fan to 0 or 3.
            // Either automatic mode is authoritative once macOS owns the fan again.
            let unverified = restored.sorted().filter { key in
                if key.hasSuffix("Tg"),
                   let originalMode = original[String(key.dropLast(2)) + "Md"],
                   SMCClient.isAutomaticFanModeBytes(originalMode) {
                    return false
                }
                guard let value = try? read(key) else { return true }
                if isFanModeKey(key),
                   let originalBytes = original[key],
                   SMCClient.isAutomaticFanModeBytes(originalBytes) {
                    return !SMCClient.isAutomaticFanModeBytes(value)
                }
                return value != original[key]
            }
            if !unverified.isEmpty { throw UnverifiedRecovery(keys: unverified) }
            throw error
        }
    }
}

import os

private enum SMCFanSpecsCache {
    static let lock = OSAllocatedUnfairLock(initialState: [SMCFanSpec]?.none)
}

extension SMCClient {
    /// Reads all fans without requiring root privileges.
    public func readFans() throws -> [FanInfo] {
        try SMCConnection.withConnection { connection in
            try readFans(on: connection)
        }
    }

    /// Restores automatic thermal fan control (`F{i}Md = 0`). Requires `geteuid() == 0`.
    public func setFanAuto(fanIndex: Int?) throws {
        try Self.requirePrivileges()
        try SMCConnection.withConnection { connection in
            let fans = try readFans(on: connection)
            let indices = try resolveIndices(fanIndex: fanIndex, fanCount: fans.count)
            guard !indices.isEmpty else { return }
            let hasTestKey = connection.keyExists("Ftst")
            // Consult the raw mode of unaffected fans before clearing the shared test flag.
            let otherFanModes: [(fanIndex: Int, bytes: [UInt8])]
            if hasTestKey {
                let selected = Set(indices)
                otherFanModes = try fans
                    .filter { !selected.contains($0.index) }
                    .map { fan in (fanIndex: fan.index, bytes: try connection.readKey("F\(fan.index)Md").bytes) }
            } else {
                otherFanModes = []
            }
            let changes = try FanControlTransaction.autoChanges(
                indices: indices,
                otherFanModes: otherFanModes,
                hasTestKey: hasTestKey
            )
            try applyFanChanges(changes, on: connection)
        }
    }

    /// Sets manual fan mode (`F{i}Md = 1`) and writes hardware-clamped target RPM (`F{i}Tg`). Requires `geteuid() == 0`.
    @discardableResult
    public func setFanTargetRPM(fanIndex: Int?, rpm: Double, readBack: Bool = true) throws -> [FanInfo] {
        try Self.requirePrivileges()
        return try SMCConnection.withConnection { connection in
            let fans = try readFans(on: connection)
            let indices = try resolveIndices(fanIndex: fanIndex, fanCount: fans.count)
            let targets = indices.map { (fanIndex: $0, rpm: rpm) }
            try writeFanTargets(targets, fans: fans, on: connection)
            return readBack ? (try readFans(on: connection)) : []
        }
    }

    /// Sets manual target RPMs for multiple fans over a single AppleSMC connection and single metadata read. Requires `geteuid() == 0`.
    @discardableResult
    public func setFanTargetsBatch(_ targets: [(fanIndex: Int, rpm: Double)], readBack: Bool = true) throws -> [FanInfo] {
        try Self.requirePrivileges()
        guard !targets.isEmpty else { return [] }
        return try SMCConnection.withConnection { connection in
            let fans = try readFans(on: connection)
            try writeFanTargets(targets, fans: fans, on: connection)
            return readBack ? (try readFans(on: connection)) : []
        }
    }

    private func writeFanTargets(_ targets: [(fanIndex: Int, rpm: Double)], fans: [FanInfo], on connection: SMCConnection) throws {
        let changes = try FanControlTransaction.manualChanges(
            targets: targets, fans: fans, hasTestKey: connection.keyExists("Ftst")
        )
        try applyFanChanges(changes, on: connection)
    }

    private func applyFanChanges(_ changes: [FanControlTransaction.Change], on connection: SMCConnection) throws {
        try FanControlTransaction.apply(changes, read: { key in
            try connection.readKey(key).bytes
        }, write: { key, bytes in
            try connection.writeKey(key, bytes: bytes)
        })
    }

    private func resolveIndices(fanIndex: Int?, fanCount: Int) throws -> [Int] {
        guard fanCount > 0 else { return [] }
        if let fanIndex {
            guard fanIndex >= 0 && fanIndex < fanCount else {
                throw SMCError.invalidFanIndex(fanIndex)
            }
            return [fanIndex]
        }
        return Array(0..<fanCount)
    }

    private func resolveFanSpecs(on connection: SMCConnection) throws -> [SMCFanSpec] {
        if let cached = SMCFanSpecsCache.lock.withLock({ $0 }) {
            return cached
        }
        guard try connection.optionalKeyInfo("FNum") != nil else {
            SMCFanSpecsCache.lock.withLock { $0 = [] }
            return []
        }
        let fanNumber = try connection.readKey("FNum")
        guard let rawFanCount = fanNumber.bytes.first else {
            throw SMCError.unsupportedType("empty FNum")
        }
        let fanCount = Int(rawFanCount)
        guard fanCount > 0 else {
            SMCFanSpecsCache.lock.withLock { $0 = [] }
            return []
        }

        var specs: [SMCFanSpec] = []
        specs.reserveCapacity(fanCount)
        for index in 0..<fanCount {
            let minimum = try readNumericKey("F\(index)Mn", on: connection)
            let maximum = try readNumericKey("F\(index)Mx", on: connection)
            let targetInfo = try connection.getKeyInfo("F\(index)Tg")
            let hasMode = try connection.optionalKeyInfo("F\(index)Md") != nil
            let displayName = (fanCount == 2) ? (index == 0 ? "Left Fan" : "Right Fan") : "Fan #\(index)"
            specs.append(
                SMCFanSpec(
                    index: index,
                    name: displayName,
                    minRPM: Double(minimum.value),
                    maxRPM: Double(maximum.value),
                    rpmDataType: targetInfo.dataType,
                    hasModeKey: hasMode
                )
            )
        }
        let immutableSpecs = specs
        SMCFanSpecsCache.lock.withLock { $0 = immutableSpecs }
        return immutableSpecs
    }

    func readFans(on connection: SMCConnection, includeTargetRPM: Bool = true) throws -> [FanInfo] {
        let specs = try resolveFanSpecs(on: connection)
        guard !specs.isEmpty else { return [] }

        var fans: [FanInfo] = []
        fans.reserveCapacity(specs.count)
        for spec in specs {
            let actual = try readNumericKey("F\(spec.index)Ac", on: connection)
            let mode: FanMode
            if spec.hasModeKey {
                mode = try Self.parseFanMode(connection.readKey("F\(spec.index)Md").bytes, fanIndex: spec.index)
            } else {
                mode = .auto
            }
            let targetRPM: Double
            if includeTargetRPM || mode == .manual {
                targetRPM = Double((try? readNumericKey("F\(spec.index)Tg", on: connection).value) ?? actual.value)
            } else {
                targetRPM = Double(actual.value)
            }
            fans.append(
                FanInfo(
                    index: spec.index,
                    name: spec.name,
                    actualRPM: Double(actual.value),
                    minRPM: spec.minRPM,
                    maxRPM: spec.maxRPM,
                    targetRPM: targetRPM,
                    mode: mode,
                    rpmDataType: spec.rpmDataType
                )
            )
        }
        return fans
    }

    package static func isAutomaticFanModeBytes(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 1, let rawValue = bytes.first else { return false }
        return rawValue == 0 || rawValue == 3
    }

    package static func parseFanMode(_ bytes: [UInt8], fanIndex: Int) throws -> FanMode {
        guard bytes.count == 1, let rawValue = bytes.first else {
            throw SMCError.unsupportedType("invalid F\(fanIndex)Md value")
        }
        switch rawValue {
        // 0 = SMC automatic, 3 = Apple Silicon system / thermalmonitord automatic mode.
        case 0, 3:
            return .auto
        case 1:
            return .manual
        default:
            throw SMCError.unsupportedType("invalid F\(fanIndex)Md value (\(rawValue))")
        }
    }
}

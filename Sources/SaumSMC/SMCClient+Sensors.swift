extension SMCClient {
    /// Reads SoC peak temperature and system/adapter/battery power without root privileges.
    public func readThermalAndPower() -> SMCThermalPowerSnapshot {
        (try? SMCConnection.withConnection { connection in
            readThermalAndPower(
                on: connection,
                includeSOCTemp: true,
                includeSystemPower: true,
                includeBatteryPowerAndTemp: true
            )
        }) ?? .empty
    }

    func readThermalAndPower(
        on connection: SMCConnection,
        includeSOCTemp: Bool,
        includeSystemPower: Bool,
        includeBatteryPowerAndTemp: Bool
    ) -> SMCThermalPowerSnapshot {
        var maximumCPUTemperature: Double?
        if includeSOCTemp {
            let cpuTemperatureKeys = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0T", "Tp0b", "Tc0a", "TC0P"]
            for key in cpuTemperatureKeys {
                if let temperature = readSensor(key, range: 10...130, on: connection) {
                    maximumCPUTemperature = max(maximumCPUTemperature ?? temperature, temperature)
                }
            }
        }

        let batteryTemperature = includeBatteryPowerAndTemp ? readSensor("TB0T", range: 5...90, on: connection) : nil
        let systemPower = includeSystemPower ? readSensor("PSTR", range: 0...300, on: connection) : nil
        let adapterPower = includeBatteryPowerAndTemp ? readSensor("PDTR", range: 0...300, on: connection) : nil
        let batteryPower = includeBatteryPowerAndTemp ? readSensor("PPBR", range: -150...150, on: connection) : nil

        return SMCThermalPowerSnapshot(
            socPeakTempC: maximumCPUTemperature,
            batteryTempC: batteryTemperature,
            systemPowerW: systemPower,
            adapterPowerW: adapterPower,
            batteryPowerW: batteryPower
        )
    }

    private func readSensor(_ key: String, range: ClosedRange<Double>, on connection: SMCConnection) -> Double? {
        guard let raw = try? readNumericKey(key, on: connection).value else { return nil }
        let value = Double(raw)
        return range.contains(value) ? value : nil
    }
}

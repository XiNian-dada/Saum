import Foundation

public struct TrustedAppleDeviceTelemetry: Identifiable, Codable, Hashable, Sendable {
    public let locationID: UInt32
    public let productType: String
    public let name: String
    public let operatingSystem: String?
    public let chargePercent: Int?
    public let isCharging: Bool?
    public let isExternallyConnected: Bool?
    public let rawMaximumCapacityMAh: Int?
    public let designCapacityMAh: Int?
    public let nominalCapacityMAh: Int?
    public let cycleCount: Int?
    public let temperatureC: Double?
    public let storageCapacityBytes: UInt64?
    public let storageAvailableBytes: UInt64?

    public var id: String { "(productType)-(locationID)" }

    public var healthEstimatePercent: Int? {
        guard let rawMaximumCapacityMAh, rawMaximumCapacityMAh > 0,
              let designCapacityMAh, designCapacityMAh > 0 else { return nil }
        return min(100, max(0, Int((Double(rawMaximumCapacityMAh) / Double(designCapacityMAh) * 100).rounded())))
    }

    public init(
        locationID: UInt32,
        productType: String,
        name: String,
        operatingSystem: String? = nil,
        chargePercent: Int? = nil,
        isCharging: Bool? = nil,
        isExternallyConnected: Bool? = nil,
        rawMaximumCapacityMAh: Int? = nil,
        designCapacityMAh: Int? = nil,
        nominalCapacityMAh: Int? = nil,
        cycleCount: Int? = nil,
        temperatureC: Double? = nil,
        storageCapacityBytes: UInt64? = nil,
        storageAvailableBytes: UInt64? = nil
    ) {
        self.locationID = locationID
        self.productType = productType
        self.name = name
        self.operatingSystem = operatingSystem
        self.chargePercent = chargePercent.map { min(100, max(0, $0)) }
        self.isCharging = isCharging
        self.isExternallyConnected = isExternallyConnected
        self.rawMaximumCapacityMAh = rawMaximumCapacityMAh
        self.designCapacityMAh = designCapacityMAh
        self.nominalCapacityMAh = nominalCapacityMAh
        self.cycleCount = cycleCount
        self.temperatureC = temperatureC.flatMap { (-50...100).contains($0) ? $0 : nil }
        self.storageCapacityBytes = storageCapacityBytes
        self.storageAvailableBytes = storageAvailableBytes.map { available in
            storageCapacityBytes.map { min(available, $0) } ?? available
        }
    }
}

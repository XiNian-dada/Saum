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

    public var id: String { "\(productType)-\(locationID)" }

    public var healthEstimatePercent: Int? {
        guard let rawMaximumCapacityMAh, rawMaximumCapacityMAh > 0,
              let designCapacityMAh, designCapacityMAh > 0 else { return nil }
        guard rawMaximumCapacityMAh < designCapacityMAh else { return 100 }
        return Int((Double(rawMaximumCapacityMAh) / Double(designCapacityMAh) * 100).rounded())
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
        self.rawMaximumCapacityMAh = rawMaximumCapacityMAh.flatMap { $0 > 0 ? $0 : nil }
        self.designCapacityMAh = designCapacityMAh.flatMap { $0 > 0 ? $0 : nil }
        self.nominalCapacityMAh = nominalCapacityMAh.flatMap { $0 > 0 ? $0 : nil }
        self.cycleCount = cycleCount.flatMap { $0 >= 0 ? $0 : nil }
        self.temperatureC = temperatureC.flatMap { (-50...100).contains($0) ? $0 : nil }
        self.storageCapacityBytes = storageCapacityBytes
        self.storageAvailableBytes = storageAvailableBytes.map { available in
            storageCapacityBytes.map { min(available, $0) } ?? available
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            locationID: c.decode(UInt32.self, forKey: .locationID),
            productType: c.decode(String.self, forKey: .productType),
            name: c.decode(String.self, forKey: .name),
            operatingSystem: c.decodeIfPresent(String.self, forKey: .operatingSystem),
            chargePercent: c.decodeIfPresent(Int.self, forKey: .chargePercent),
            isCharging: c.decodeIfPresent(Bool.self, forKey: .isCharging),
            isExternallyConnected: c.decodeIfPresent(Bool.self, forKey: .isExternallyConnected),
            rawMaximumCapacityMAh: c.decodeIfPresent(Int.self, forKey: .rawMaximumCapacityMAh),
            designCapacityMAh: c.decodeIfPresent(Int.self, forKey: .designCapacityMAh),
            nominalCapacityMAh: c.decodeIfPresent(Int.self, forKey: .nominalCapacityMAh),
            cycleCount: c.decodeIfPresent(Int.self, forKey: .cycleCount),
            temperatureC: c.decodeIfPresent(Double.self, forKey: .temperatureC),
            storageCapacityBytes: c.decodeIfPresent(UInt64.self, forKey: .storageCapacityBytes),
            storageAvailableBytes: c.decodeIfPresent(UInt64.self, forKey: .storageAvailableBytes)
        )
    }
}

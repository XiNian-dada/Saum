import Foundation

/// Transaction boundary for discharge control; closures keep the sequence unit-testable.
public enum DischargeControlTransaction {
    public static let enableFailedMarker = "SAUM_DISCHARGE_ENABLE_FAILED"
    public static let rollbackFailedMarker = "SAUM_DISCHARGE_ROLLBACK_FAILED"

    public enum Failure: Error, LocalizedError {
        case operation(Error)
        case rollback(operation: Error, rollback: Error)

        public var errorDescription: String? {
            switch self {
            case .operation(let error):
                return "\(DischargeControlTransaction.enableFailedMarker): "
                    + "Discharge operation failed: \(error.localizedDescription)"
            case .rollback(let operation, let rollback):
                return "\(DischargeControlTransaction.rollbackFailedMarker): "
                    + "Discharge operation failed (\(operation.localizedDescription)); "
                    + "charging state rollback could not be verified (\(rollback.localizedDescription)). "
                    + "Battery charging state may be unknown."
            }
        }
    }

    public static func disable(writeDischarge: () throws -> Void, readbackVerify: () throws -> Bool) throws {
        try writeDischarge()
        guard try readbackVerify() else { throw SMCError.unsupportedType("discharge disable readback verification") }
    }

    public static func enable<State>(
        preflight: () throws -> Void,
        readOriginalChargingState: () throws -> State,
        disabledChargingState: State,
        writeCharging: (State) throws -> Void,
        writeDischarge: () throws -> Void,
        readbackVerify: () throws -> Bool,
        rollbackVerify: (State) throws -> Bool
    ) throws {
        try preflight()
        let original = try readOriginalChargingState()
        do {
            try writeCharging(disabledChargingState)
            try writeDischarge()
            guard try readbackVerify() else { throw SMCError.unsupportedType("discharge readback verification") }
        } catch {
            let operationError = error
            do {
                try writeCharging(original)
                guard try rollbackVerify(original) else { throw SMCError.unsupportedType("charging rollback verification") }
            } catch {
                throw Failure.rollback(operation: operationError, rollback: error)
            }
            throw Failure.operation(operationError)
        }
    }
}

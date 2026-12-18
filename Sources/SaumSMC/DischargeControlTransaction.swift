import Foundation

/// Transaction boundary for discharge control. Closures keep the sequence unit-testable.
public enum DischargeControlTransaction {
    public static let enableFailedMarker = "SAUM_DISCHARGE_ENABLE_FAILED"
    public static let rollbackFailedMarker = "SAUM_DISCHARGE_ROLLBACK_FAILED"

    public enum DischargeRollback: Sendable {
        case notNeeded
        case verified
        case failed(Error)
    }

    public enum ChargingRollback: Sendable {
        case restored
        /// Original charging restoration was skipped because discharge could still be active.
        case inhibited
        case failed(Error)
    }

    public enum Failure: Error, LocalizedError {
        case operation(Error)
        case rollback(operation: Error, discharge: DischargeRollback, charging: ChargingRollback)

        public var errorDescription: String? {
            switch self {
            case .operation(let error):
                return "\(DischargeControlTransaction.enableFailedMarker): "
                    + "Discharge operation failed: \(error.localizedDescription)"
            case .rollback(let operation, let discharge, let charging):
                let dischargeDetail: String
                switch discharge {
                case .notNeeded: dischargeDetail = "Discharge write was not attempted."
                case .verified: dischargeDetail = "Discharge rollback was verified."
                case .failed(let error): dischargeDetail = "Discharge rollback failed (\(error.localizedDescription))."
                }
                let chargingDetail: String
                switch charging {
                case .restored: chargingDetail = "Charging rollback was verified."
                case .inhibited: chargingDetail = "Original charging restore was skipped. Charging inhibition was verified."
                case .failed(let error):
                    let skipped = if case .failed = discharge { "Original charging restore was skipped. " } else { "" }
                    chargingDetail = skipped + "Charging rollback failed (\(error.localizedDescription))."
                }
                return "\(DischargeControlTransaction.rollbackFailedMarker): "
                    + "Discharge operation failed (\(operation.localizedDescription)). "
                    + dischargeDetail + " " + chargingDetail + " Battery control state requires inspection."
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
        disableDischarge: () throws -> Void,
        verifyDischargeDisabled: () throws -> Bool,
        rollbackVerify: (State) throws -> Bool
    ) throws {
        try preflight()
        let original = try readOriginalChargingState()
        var dischargeWriteAttempted = false
        do {
            // Inhibit charging (including CH0C) before asserting CH0I/CHIE.
            try writeCharging(disabledChargingState)
            // IOKit can report a write failure after firmware changed the register; a blind retry is unsafe.
            // Read back and verify discharge is disabled before restoring any original charging state.
            dischargeWriteAttempted = true
            try writeDischarge()
            guard try readbackVerify() else { throw SMCError.unsupportedType("discharge readback verification") }
        } catch {
            let operationError = error
            var dischargeRollback: DischargeRollback = .notNeeded
            var mayRestoreCharging = true
            if dischargeWriteAttempted {
                do {
                    try disableDischarge()
                    guard try verifyDischargeDisabled() else { throw SMCError.unsupportedType("discharge rollback verification") }
                    dischargeRollback = .verified
                } catch {
                    dischargeRollback = .failed(error)
                    mayRestoreCharging = false
                }
            }
            // Undo in reverse hardware order. Never restore allowed charging while CH0I/CHIE may remain active.
            // If discharge is unknown, reassert and verify inhibition instead, even when the original state allowed charging.
            let chargingState = mayRestoreCharging ? original : disabledChargingState
            let chargingRollback: ChargingRollback
            do {
                try writeCharging(chargingState)
                guard try rollbackVerify(chargingState) else {
                    throw SMCError.unsupportedType(mayRestoreCharging ? "charging rollback verification" : "charging inhibition verification")
                }
                chargingRollback = mayRestoreCharging ? .restored : .inhibited
            } catch {
                chargingRollback = .failed(error)
            }
            if !mayRestoreCharging {
                throw Failure.rollback(operation: operationError, discharge: dischargeRollback, charging: chargingRollback)
            }
            if case .failed = chargingRollback {
                throw Failure.rollback(operation: operationError, discharge: dischargeRollback, charging: chargingRollback)
            }
            throw Failure.operation(operationError)
        }
    }
}

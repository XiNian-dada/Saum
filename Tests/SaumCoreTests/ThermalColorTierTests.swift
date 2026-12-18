import XCTest
@testable import SaumCore

final class ThermalColorTierTests: XCTestCase {
    func testCanonicalThresholdsAndComparableOrdering() {
        XCTAssertEqual(ThermalSeverityTier.mediumSymbolCelsius, 60)
        XCTAssertEqual(ThermalSeverityTier.warningCelsius, 75)
        XCTAssertEqual(ThermalSeverityTier.highSymbolCelsius, 78)
        XCTAssertEqual(ThermalSeverityTier.criticalCelsius, 92)
        XCTAssertLessThan(ThermalSeverityTier.normal, .warning)
        XCTAssertLessThan(ThermalSeverityTier.warning, .critical)
    }

    func testStatelessEvaluationUnifiesPreviouslyDivergentRange() {
        for temp in [-15.0, 0.0, 42.0, 60.0, 74.99] {
            XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: temp), .normal, "Expected normal at \(temp)°C")
        }

        // Covers 88°C–91.99°C where Menu Bar previously turned red while Overview/Fans stayed orange.
        for temp in [75.0, 78.0, 85.0, 88.0, 90.5, 91.99] {
            XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: temp), .warning, "Expected warning at \(temp)°C")
        }

        for temp in [92.0, 95.0, 104.5] {
            XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: temp), .critical, "Expected critical at \(temp)°C")
        }
    }

    func testNonFiniteReadingsFallbackToNormal() {
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: .nan), .normal)
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: .infinity), .normal)
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: -.infinity), .normal)
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: .nan, previous: .critical), .normal)
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: .infinity, previous: .warning), .normal)
    }

    func testHysteresisEscalatesImmediatelyAndCoolsWithDeadband() {
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 88.0, previous: nil), .warning)

        // Immediate upward escalation from normal or warning.
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 75.0, previous: .normal), .warning)
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 92.0, previous: .normal), .critical)
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 92.0, previous: .warning), .critical)

        // Critical holds down to 90.0°C (92 - 2) and drops to warning below 90.0°C.
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 90.0, previous: .critical), .critical)
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 89.9, previous: .critical), .warning)

        // Warning holds down to 73.0°C (75 - 2) and drops to normal below 73.0°C.
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 73.0, previous: .warning), .warning)
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 72.9, previous: .warning), .normal)

        // Rapid drop from critical well below warning exit settles directly at normal.
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 62.0, previous: .critical), .normal)
    }

    func testHysteresisClampsInvalidOrOversizedBands() {
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 91.9, previous: .critical, hysteresis: 0), .warning)
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 91.9, previous: .critical, hysteresis: -5), .warning)
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 91.9, previous: .critical, hysteresis: .nan), .warning)
        // Oversized band cannot push critical exit below warningCelsius (75°C).
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 76.0, previous: .critical, hysteresis: 30), .critical)
        XCTAssertEqual(ThermalSeverityTier.evaluate(celsius: 74.0, previous: .critical, hysteresis: 30), .warning)
    }
}

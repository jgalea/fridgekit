import XCTest
@testable import FridgeKit

final class PassiveCompartmentTests: XCTestCase {
    func testManualReferencePoints() {
        XCTAssertEqual(PassiveCompartment.estimatedTemperature(forTarget: -20), 4, accuracy: 0.01)
        XCTAssertEqual(PassiveCompartment.estimatedTemperature(forTarget: -18), 5, accuracy: 0.01)
        XCTAssertEqual(PassiveCompartment.estimatedTemperature(forTarget: -8), 10, accuracy: 0.01)
        XCTAssertEqual(PassiveCompartment.estimatedTemperature(forTarget: 5), 15, accuracy: 0.01)
    }

    func testInterpolatedMidpointBetweenMinus18AndMinus8() {
        // Halfway between -18 → 5 °C and -8 → 10 °C is -13 → 7.5 °C.
        XCTAssertEqual(PassiveCompartment.estimatedTemperature(forTarget: -13), 7.5, accuracy: 0.01)
    }

    func testClampsBelowTableMinimum() {
        XCTAssertEqual(PassiveCompartment.estimatedTemperature(forTarget: -30), 4, accuracy: 0.01)
    }

    func testClampsAboveTableMaximum() {
        XCTAssertEqual(PassiveCompartment.estimatedTemperature(forTarget: 20), 15, accuracy: 0.01)
    }

    func testNeverBelowFreezing() {
        XCTAssertGreaterThanOrEqual(PassiveCompartment.estimatedTemperature(forTarget: 0), 0)
    }

    func testFahrenheitTargetConvertsBeforeLookup() {
        // -4 °F == -20 °C → manual table gives ~4 °C passive estimate.
        let estimateCelsius = PassiveCompartment.estimatedTemperature(forTarget: -4, unit: .fahrenheit)
        XCTAssertEqual(estimateCelsius, 4, accuracy: 0.01)

        let estimateFahrenheit = estimateCelsius * 9.0 / 5.0 + 32.0
        XCTAssertEqual(estimateFahrenheit, 39.2, accuracy: 0.5)
    }
}
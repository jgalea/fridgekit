import Foundation
import XCTest
@testable import FridgeKit

final class LocaleDefaultsTests: XCTestCase {
    func testUSLocalePrefersFahrenheit() {
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(LocaleDefaults.preferredUnit(for: locale), .fahrenheit)
    }

    func testSpainLocalePrefersCelsius() {
        let locale = Locale(identifier: "es_ES")
        XCTAssertEqual(LocaleDefaults.preferredUnit(for: locale), .celsius)
    }

    func testGermanyLocalePrefersCelsius() {
        let locale = Locale(identifier: "de_DE")
        XCTAssertEqual(LocaleDefaults.preferredUnit(for: locale), .celsius)
    }

    func testLiberiaLocalePrefersFahrenheit() {
        let locale = Locale(identifier: "en_LR")
        XCTAssertEqual(LocaleDefaults.preferredUnit(for: locale), .fahrenheit)
    }

    func testUKSystemLocalePrefersCelsius() {
        // Myanmar reports uksystem in Foundation — not .us — so it maps to Celsius.
        let locale = Locale(identifier: "my_MM")
        XCTAssertEqual(LocaleDefaults.preferredUnit(for: locale), .celsius)
    }
}
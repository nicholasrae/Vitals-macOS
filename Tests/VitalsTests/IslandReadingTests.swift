@testable import Vitals
import XCTest

final class IslandReadingTests: XCTestCase {
    func testVoiceOverUsesFullNamesAndTemperatureUnits() {
        XCTAssertEqual(IslandReading(.memory, value: "64%").spoken, "Memory, 64%")
        XCTAssertEqual(IslandReading(.battery, value: "54%").spoken, "Battery, 54%")
        let compact = Format.temperature(64)
        let temperature = IslandReading(.sensors, value: compact, temperature: 64)
        XCTAssertEqual(temperature.text, compact)
        XCTAssertEqual(temperature.spoken, "Temperature, \(Format.temperatureWithUnit(64))")
    }

    func testMissingAndStaleReadingsDoNotAnnounceAValue() {
        XCTAssertEqual(IslandReading(.memory, value: "—").spoken, "Memory, no reading")
        let stale = IslandReading(.sensors, value: "64°", temperature: 64, isStale: true)
        XCTAssertEqual(stale.text, "—")
        XCTAssertEqual(stale.spoken, "Temperature, out of date")
    }
}

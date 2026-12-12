@testable import Vitals
import XCTest

final class FormatTests: XCTestCase {
    private var savedUnit: Any?

    override func setUp() {
        savedUnit = UserDefaults.standard.object(forKey: SettingsKey.useFahrenheit)
        UserDefaults.standard.set(false, forKey: SettingsKey.useFahrenheit)
    }

    override func tearDown() {
        UserDefaults.standard.set(savedUnit, forKey: SettingsKey.useFahrenheit)
    }

    func testPercent() {
        XCTAssertEqual(Format.percent(0.5), "50%")
        XCTAssertEqual(Format.percent(0.004), "0%")
        XCTAssertEqual(Format.percent(1), "100%")
    }

    func testNonNumbersDoNotCrash() {
        XCTAssertEqual(Format.percent(.nan), "—")
        XCTAssertEqual(Format.percent(.infinity), "—")
        XCTAssertEqual(Format.temperature(.nan), "—")
        XCTAssertEqual(Format.temperature(nil), "—")
        XCTAssertEqual(Format.temperatureWithUnit(.nan), "—")
    }

    func testTemperatureUnits() {
        XCTAssertEqual(Format.temperature(64.4), "64°")
        XCTAssertEqual(Format.temperatureWithUnit(64.4), "64 °C")
        UserDefaults.standard.set(true, forKey: SettingsKey.useFahrenheit)
        XCTAssertEqual(Format.temperature(100), "212°")
        XCTAssertEqual(Format.temperatureWithUnit(0), "32 °F")
    }

    func testRates() {
        XCTAssertEqual(Format.rate(0), "0 B/s")
        XCTAssertEqual(Format.rate(1_234), "1.2 KB/s")
        XCTAssertEqual(Format.rate(123_456_789), "123 MB/s")
        XCTAssertEqual(Format.compactRate(999), "999B")
        XCTAssertEqual(Format.compactRate(12_400_000), "12.4M")
        XCTAssertEqual(Format.compactRate(-5), "0B")
        // Rounding up to 100 drops the decimal rather than reading "100.0".
        XCTAssertEqual(Format.compactRate(99_960_000), "100M")
        XCTAssertEqual(Format.compactRate(99_940_000), "99.9M")
    }

    func testDurations() {
        XCTAssertEqual(Format.duration(minutes: 45), "45m")
        XCTAssertEqual(Format.duration(minutes: 135), "2h 15m")
        XCTAssertEqual(Format.uptime(90), "1m")
        XCTAssertEqual(Format.uptime(3 * 3600 + 120), "3h 2m")
        XCTAssertEqual(Format.uptime(2 * 86_400 + 5 * 3600), "2d 5h")
    }
}

extension FormatTests {
    func testOutOfRangeReadingsAreUnavailable() {
        XCTAssertEqual(Format.percent(.greatestFiniteMagnitude), "—")
        XCTAssertEqual(Format.temperature(.greatestFiniteMagnitude), "—")
        XCTAssertEqual(Format.temperatureWithUnit(-.greatestFiniteMagnitude), "—")
        XCTAssertEqual(Format.rate(.infinity), "—")
        XCTAssertEqual(Format.compactRate(.nan), "—")
        XCTAssertEqual(Format.uptime(.infinity), "—")
    }
}

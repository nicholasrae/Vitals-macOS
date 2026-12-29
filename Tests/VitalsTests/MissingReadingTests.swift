import Foundation
@testable import Vitals
import XCTest

final class MissingReadingTests: XCTestCase {
    func testLoadAverageRequiresAllThreeFiniteValues() {
        XCTAssertEqual(CPUSample().loadAverageText, "Unavailable")
        for loads: [Double] in [[1, 2], [1, 2, -.infinity], [.nan, 0, 0], [-1, 2, 3]] {
            XCTAssertEqual(CPUSample(loadAverage: loads).loadAverageText, "Unavailable")
        }
        XCTAssertEqual(CPUSample(loadAverage: [0, 0, 0]).loadAverageText, "0.00  0.00  0.00")
    }

    func testBatteryCapacityRequiresAValidRatioIncludingRealZero() {
        XCTAssertNil(BatteryReader.level(current: nil, maximum: 100))
        XCTAssertNil(BatteryReader.level(current: 50, maximum: nil))
        XCTAssertNil(BatteryReader.level(current: 0, maximum: 0))
        XCTAssertNil(BatteryReader.level(current: -1, maximum: 100))
        XCTAssertNil(BatteryReader.level(current: 101, maximum: 100))
        XCTAssertNil(BatteryReader.level(current: .nan, maximum: 100))
        XCTAssertNil(BatteryReader.level(current: 1, maximum: .infinity))
        XCTAssertEqual(BatteryReader.level(current: 0, maximum: 100), 0)
        XCTAssertEqual(BatteryReader.level(current: 50, maximum: 200), 0.25)
    }

    func testUnknownBluetoothControllerDoesNotImplyOff() throws {
        func parse(_ state: String) -> BluetoothSample? {
            let report = """
            {"SPBluetoothDataType":[{"controller_properties":{"controller_state":"\(state)"}}]}
            """
            return BluetoothReader.parse(Data(report.utf8))
        }
        XCTAssertNil(BluetoothReader.parse(Data(#"{"SPBluetoothDataType":[{}]}"#.utf8)))
        XCTAssertNil(parse("unknown"))
        XCTAssertFalse(try XCTUnwrap(parse("attrib_off")).isOn)
        XCTAssertTrue(try XCTUnwrap(parse("attrib_on")).isOn)
    }
}

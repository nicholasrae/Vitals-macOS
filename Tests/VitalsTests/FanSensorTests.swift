@testable import SMCKit
@testable import Vitals
import XCTest

final class FanSensorTests: XCTestCase {
    func testDiscoveryPreservesHardwareIndexAfterMissingSpeedKey() throws {
        let values = ["FNum": 3.0, "F1Ac": 0, "F1Mn": 1200, "F1Mx": 6000, "F2Ac": 2300, "F2Mx": 6500]
        let keys = Dictionary(uniqueKeysWithValues: values.keys.map {
            ($0, SMC.Key(name: $0, code: 0, type: "flt ", size: 4))
        })
        let fans = SensorReader.discoverFans(keys) { values[$0.name] }
        XCTAssertEqual(fans.map(\.index), [1, 2])
        XCTAssertEqual(fans.first?.limits, 1200...6000)
        XCTAssertNil(try XCTUnwrap(fans.last).limits)
    }

    func testFanCountDistinguishesMissingDataFromFanlessHardware() {
        XCTAssertEqual(SMC.fanCount(0), 0)
        XCTAssertEqual(SMC.fanCount(2), 2)
        XCTAssertNil(SMC.fanCount(nil))
        for value: Double in [-1, 1.5, 11, .nan, .infinity, .greatestFiniteMagnitude] {
            XCTAssertNil(SMC.fanCount(value))
        }
    }

    func testFanLimitsRespectFractionalBoundsAndRejectInvalidData() {
        XCTAssertEqual(SMC.fanLimits(minimum: 2000.25, maximum: 8500.75), 2001...8500)
        XCTAssertEqual(SMC.fanLimits(minimum: 0, maximum: 6000), 0...6000)
        XCTAssertNil(SMC.fanLimits(minimum: nil, maximum: 6000))
        XCTAssertNil(SMC.fanLimits(minimum: -1, maximum: 6000))
        XCTAssertNil(SMC.fanLimits(minimum: 6000, maximum: 6000))
        XCTAssertNil(SMC.fanLimits(minimum: 6000, maximum: .infinity))
        XCTAssertNil(SMC.fanLimits(minimum: .nan, maximum: 6000))
    }

    func testFanRangeAndControlCapabilityAreIndependent() {
        let running = FanReading(id: 0, rpm: 3600, minimum: 1200, maximum: 6000)
        let stopped = FanReading(id: 0, rpm: 0, minimum: 1200, maximum: 6000)
        #if MONITORING_ONLY
        XCTAssertFalse(running.canControl)
        XCTAssertFalse(stopped.canControl)
        #else
        XCTAssertTrue(running.canControl)
        XCTAssertTrue(stopped.canControl)
        #endif
        XCTAssertEqual(running.fraction, 0.5)
        XCTAssertEqual(stopped.fraction, 0)
        XCTAssertFalse(FanReading(id: 1, rpm: 2300, minimum: 0, maximum: 0).canControl)
        XCTAssertFalse(FanReading(id: 1, rpm: .nan, minimum: 1200, maximum: 6000).canControl)
        XCTAssertFalse(FanReading(id: 1, rpm: 2300, minimum: 0, maximum: .greatestFiniteMagnitude).canControl)
    }

    func testFloatCodecRejectsNonFiniteReadingsAndOverflow() {
        XCTAssertNil(SMC.decode([0, 0, 0x80, 0x7f], type: "flt "))
        XCTAssertNil(SMC.decode([0, 0, 0xc0, 0x7f], type: "flt "))
        #if !MONITORING_ONLY
        XCTAssertNil(SMC.encode(.greatestFiniteMagnitude, type: "flt "))
        #endif
    }
}

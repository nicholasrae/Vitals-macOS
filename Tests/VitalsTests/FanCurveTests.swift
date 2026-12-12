#if !MONITORING_ONLY
@testable import Vitals
import XCTest

/// Only the controller's static maths: nothing here sends anything to the fans.
final class FanCurveTests: XCTestCase {
    func testFractionAlongTheCurve() {
        XCTAssertEqual(FanController.curveFraction(at: 40, start: 55, full: 85), 0)
        XCTAssertEqual(FanController.curveFraction(at: 55, start: 55, full: 85), 0)
        XCTAssertEqual(FanController.curveFraction(at: 70, start: 55, full: 85), 0.5)
        XCTAssertEqual(FanController.curveFraction(at: 85, start: 55, full: 85), 1)
        XCTAssertEqual(FanController.curveFraction(at: 99, start: 55, full: 85), 1)
    }

    func testDegenerateCurvesStayInRange() {
        XCTAssertEqual(FanController.curveFraction(at: 60, start: 70, full: 70), 0)
        XCTAssertEqual(FanController.curveFraction(at: 80, start: 70, full: 70), 1)
        XCTAssertEqual(FanController.curveFraction(at: .nan, start: 55, full: 85), 0)
    }

    func testSpeedSpansTheFansRange() {
        XCTAssertEqual(FanController.curveSpeed(fraction: 0, minimum: 2000, maximum: 8400), 2000)
        XCTAssertEqual(FanController.curveSpeed(fraction: 0.5, minimum: 2000, maximum: 8400), 5200)
        XCTAssertEqual(FanController.curveSpeed(fraction: 1, minimum: 2000, maximum: 9072), 9072)
    }

    func testSmallChangesAreSkipped() {
        XCTAssertTrue(FanController.shouldSend(3000, current: nil, minimum: 2000, maximum: 8400))
        XCTAssertFalse(FanController.shouldSend(3050, current: 3000, minimum: 2000, maximum: 8400))
        XCTAssertTrue(FanController.shouldSend(3100, current: 3000, minimum: 2000, maximum: 8400))
        XCTAssertFalse(FanController.shouldSend(3000, current: 3000, minimum: 2000, maximum: 8400))
    }

    func testTheEndsOfTheRangeAreAlwaysReached() {
        XCTAssertTrue(FanController.shouldSend(2000, current: 2060, minimum: 2000, maximum: 8400))
        XCTAssertTrue(FanController.shouldSend(8400, current: 8350, minimum: 2000, maximum: 8400))
        XCTAssertFalse(FanController.shouldSend(2000, current: 2000, minimum: 2000, maximum: 8400))
    }
}

final class FanCurveInputTests: XCTestCase {
    let cpu = SensorReading(name: "CPU", value: 70, peak: 88)
    let fan = FanReading(id: 1, rpm: 2400, minimum: 2000, maximum: 8000)

    func testLosingTheSampleOrSwitchingToAnUnavailableSourceReleasesFans() {
        let sample = SensorSample(temperatures: [cpu], fans: [fan])
        for input in [nil, sample, SensorSample(fans: [fan])] {
            XCTAssertNil(FanController.curveReading(input, source: .gpu, requiredFans: [1], previous: 50, full: 85))
        }
    }

    func testMissingFanOrLimitsPausesCurveUntilRecovery() {
        var sample = SensorSample(temperatures: [cpu], fans: [fan])
        func reading() -> Double? {
            FanController.curveReading(sample, source: .cpu, requiredFans: [0, 1], previous: nil, full: 85)
        }
        XCTAssertNil(reading())
        sample.fans.append(.init(id: 0, rpm: 1000, minimum: 0, maximum: 0))
        XCTAssertNil(reading())
        sample.fans[1].maximum = 7800
        XCTAssertEqual(reading(), 70)
    }

    func testFullSpeedIsImmediateEvenAfterACoolSample() {
        let sample = SensorSample(temperatures: [cpu], fans: [fan])
        XCTAssertEqual(FanController.curveReading(sample, source: .hottest, requiredFans: [1],
                                                 previous: 40, full: 85), 88)
        XCTAssertEqual(FanController.curveReading(sample, source: .cpu, requiredFans: [1],
                                                 previous: 40, full: 70), 70)
        XCTAssertEqual(FanController.curveReading(sample, source: .cpu, requiredFans: [1],
                                                 previous: 40, full: 85), 55)
    }

    func testNonFiniteInputAndFanlessSampleCannotDriveCurve() {
        let invalid = SensorSample(temperatures: [.init(name: "CPU", value: .nan)], fans: [fan])
        for sample in [invalid, SensorSample(temperatures: [cpu])] {
            XCTAssertNil(FanController.curveReading(sample, source: .cpu, requiredFans: [], previous: nil, full: 85))
        }
    }
}
#endif

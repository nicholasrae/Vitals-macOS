@testable import Vitals
import Darwin
import XCTest

final class MemorySampleTests: XCTestCase {
    func testShowsADashUntilMemoryHasBeenRead() {
        XCTAssertEqual(MemorySample().reading, "—")
        XCTAssertEqual(MemorySample(total: 100, app: 30, wired: 15, compressed: 5, hasUsage: true).reading, "50%")
    }

    func testReaderMarksARealReading() {
        let sample = MemoryReader().read()
        XCTAssertTrue(sample.hasUsage)
        XCTAssertGreaterThan(sample.used, 0)
    }

    func testFreshPageDataDoesNotImplyNormalPressureOrZeroSwap() {
        var stats = vm_statistics64()
        stats.internal_page_count = 16
        stats.purgeable_count = 2
        let sample = MemoryReader.sample(pageSize: 4096, stats: stats, swap: nil, pressureLevel: nil)
        XCTAssertTrue(sample.hasUsage)
        XCTAssertEqual(sample.app, 14 * 4096)
        XCTAssertNil(sample.pressure)
        XCTAssertNil(sample.swapUsed)
        XCTAssertNil(sample.swapTotal)
    }

    func testValidZeroSwapAndCriticalPressureSurviveMissingPages() {
        for pageSize: UInt64? in [nil, 0, 4096] {
            let sample = MemoryReader.sample(pageSize: pageSize, stats: pageSize == 4096 ? nil : vm_statistics64(),
                                             swap: xsw_usage(), pressureLevel: 4)
            XCTAssertFalse(sample.hasUsage)
            XCTAssertEqual(sample.reading, "—")
            XCTAssertEqual(sample.pressure, .critical)
            XCTAssertEqual(sample.swapUsed, 0)
            XCTAssertEqual(sample.swapTotal, 0)
        }
    }

    func testOnlyKnownPressureFlagsAreRecognized() {
        XCTAssertEqual(MemorySample.Pressure(level: 1), .normal)
        XCTAssertEqual(MemorySample.Pressure(level: 2), .warning)
        XCTAssertEqual(MemorySample.Pressure(level: 4), .critical)
        for level: Int32 in [0, 3, 8, -1] {
            XCTAssertNil(MemorySample.Pressure(level: level))
        }
    }

    func testPressureVoiceOverIndependentOfUsage() {
        let monitor = Monitor()
        monitor.recordMemory(MemorySample(pressure: .warning), at: 10)
        XCTAssertEqual(Module.memory.spokenReading(monitor), "Memory, usage unavailable, pressure Warning")
        XCTAssertNil(Module.memory.history(monitor))
        monitor.recordMemory(MemorySample(total: 100, app: 80, hasUsage: true), at: 11)
        XCTAssertEqual(Module.memory.spokenReading(monitor), "Memory, 80% used, pressure unavailable")
    }
}

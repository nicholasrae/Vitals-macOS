@testable import Vitals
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
}

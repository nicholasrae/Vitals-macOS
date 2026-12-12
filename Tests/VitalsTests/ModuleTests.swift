@testable import Vitals
import XCTest

final class ModuleTests: XCTestCase {
    func testPinnedModulesComeFirst() {
        let order = Module.ordered(first: "sensors", second: "cpu")
        XCTAssertEqual(Array(order.prefix(2)), [.sensors, .cpu])
        XCTAssertEqual(order.count, Module.allCases.count)
        XCTAssertEqual(Set(order), Set(Module.allCases))
    }

    func testRepeatedOrUnknownPinsAreIgnored() {
        XCTAssertEqual(Module.ordered(first: "gpu", second: "gpu").first, .gpu)
        XCTAssertEqual(Module.ordered(first: "gpu", second: "gpu").count, Module.allCases.count)
        XCTAssertEqual(Module.ordered(first: "nope", second: ""), Module.allCases)
    }
}

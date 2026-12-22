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

    func testVersionIncludesTheReleaseStage() {
        XCTAssertEqual(AppIdentity.version(from: ["CFBundleShortVersionString": "1.0.0",
                                                  "VitalsReleaseStage": "beta 3"]), "1.0.0 beta 3")
        XCTAssertEqual(AppIdentity.version(from: ["CFBundleShortVersionString": "1.0.0",
                                                  "VitalsReleaseStage": ""]), "1.0.0")
        XCTAssertEqual(AppIdentity.version(from: [:]), "Development build")
    }
}

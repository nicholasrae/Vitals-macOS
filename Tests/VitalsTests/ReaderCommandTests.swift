@testable import Vitals
import XCTest

final class ReaderCommandTests: XCTestCase {
    func testDrainsMoreThanOnePipeCapacityWithoutLosingTrailingData() {
        let arguments = ["if=/dev/zero", "bs=65536", "count=8"]
        let data = ReaderCommand().output("/bin/dd", arguments: arguments, timeout: 5)
        XCTAssertEqual(data, Data(count: 524_288))
    }

    func testRejectsOversizedReportsAndUnsuccessfulCommands() {
        let command = ReaderCommand()
        XCTAssertNil(command.output("/bin/echo", arguments: ["large"], timeout: 5, byteLimit: 2))
        XCTAssertNil(ReaderCommand().output("/bin/sh", arguments: ["-c", "echo partial; exit 1"],
                                           environment: [:], timeout: 5))
        XCTAssertNil(ReaderCommand().output("/nonexistent/vitals-reader", arguments: [], timeout: 5))
    }

    func testTimeoutWhileWaitingForMoreOutputAndWhileWaitingForExit() {
        for script in ["echo partial; exec /bin/sleep 10", "exec 1>&-; exec /bin/sleep 10"] {
            let start = ProcessInfo.processInfo.systemUptime
            let data = ReaderCommand().output("/bin/sh", arguments: ["-c", script],
                                              environment: [:], timeout: 0.2)
            XCTAssertNil(data)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            XCTAssertGreaterThan(elapsed, 0.1)
            XCTAssertLessThan(elapsed, 3)
        }
    }
}

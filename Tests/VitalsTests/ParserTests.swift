@testable import Vitals
import XCTest

final class ProcessParserTests: XCTestCase {
    func testParsesAndRanksProcesses() {
        let output = """
          101  12.5  204800 Safari
          202   0.0 1048576 WindowServer
          303  45.0   10240 swift-frontend
          404   3.2    2048 Some App With Spaces
        garbage line
        """
        let sample = ProcessReader.parse(output, limit: 2)
        XCTAssertEqual(sample.topCPU.map(\.name), ["swift-frontend", "Safari"])
        XCTAssertEqual(sample.topMemory.map(\.name), ["WindowServer", "Safari"])
        XCTAssertEqual(sample.topMemory.first?.memory, 1_048_576 * 1024)
    }

    func testKeepsSpacesInNames() {
        let sample = ProcessReader.parse("  404   3.2    2048 Some App With Spaces")
        XCTAssertEqual(sample.topCPU.first?.name, "Some App With Spaces")
    }

    func testIgnoresCommaDecimals() {
        // What `ps` prints in a comma-decimal locale; Vitals asks for the C locale instead.
        XCTAssertTrue(ProcessReader.parse("  101  12,5  204800 Safari").topCPU.isEmpty)
    }
}

final class BluetoothParserTests: XCTestCase {
    func testParsesConnectedDevicesAndBatteries() throws {
        let json = """
        {"SPBluetoothDataType": [{
          "controller_properties": {"controller_state": "attrib_on"},
          "device_connected": [
            {"Demo\\u00a0Earbuds": {"device_address": "test-earbuds", "device_minorType": "Headphones",
                                    "device_batteryLevelLeft": "80%", "device_batteryLevelRight": "75 %",
                                    "device_batteryLevelCase": "40%"}},
            {"Keyboard": {"device_minorType": "Keyboard", "device_batteryLevelMain": "12%"}}
          ],
          "device_not_connected": [{"Old Mouse": {}}]
        }]}
        """
        let sample = try XCTUnwrap(BluetoothReader.parse(Data(json.utf8)))
        XCTAssertTrue(sample.isOn)
        XCTAssertEqual(sample.connected.map(\.name), ["Demo Earbuds", "Keyboard"])
        let earbuds = try XCTUnwrap(sample.connected.first)
        XCTAssertEqual(earbuds.id, "test-earbuds")
        XCTAssertEqual(earbuds.batteries.map(\.label), ["Left", "Right", "Case"])
        let right = try XCTUnwrap(earbuds.batteries.first { $0.label == "Right" })
        XCTAssertEqual(right.level, 0.75, accuracy: 0.001)
        XCTAssertEqual(earbuds.symbol, "headphones")
        XCTAssertEqual(sample.lowestBattery ?? 0, 0.12, accuracy: 0.001)
        XCTAssertEqual(sample.paired, ["Old Mouse"])
    }

    func testRejectsOtherJSON() {
        XCTAssertNil(BluetoothReader.parse(Data("{}".utf8)))
        XCTAssertNil(BluetoothReader.parse(Data("not json".utf8)))
    }
}

extension ProcessParserTests {
    func testSkipsNonFiniteCPUAndOverflowingRSS() {
        let output = """
           1    nan  20 Unreadable
           2    inf  10 Invalid
           3   -0.5   2 Negative
           4   12.0  18446744073709551615 Overflow
           5  205.1 100 Multicore
        """
        XCTAssertEqual(ProcessReader.parse(output).topCPU.map(\.pid), [5])
        XCTAssertTrue(ProcessReader.parse(output, limit: -1).topCPU.isEmpty)
    }
}

extension BluetoothParserTests {
    func testUnknownBatteryDoesNotBecomeTheLowestBattery() throws {
        let json = """
        {"SPBluetoothDataType": [{
          "controller_properties": {"controller_state": "attrib_on"},
          "device_connected": [{"Earbuds": {"device_batteryLevelLeft": "-1%",
            "device_batteryLevelCase": "NaN", "device_batteryLevelRight": "45%"}}]
        }]}
        """
        let sample = try XCTUnwrap(BluetoothReader.parse(Data(json.utf8)))
        XCTAssertEqual(sample.lowestBattery, 0.45)
        XCTAssertEqual(sample.connected.first?.batteries.count, 1)
    }
}

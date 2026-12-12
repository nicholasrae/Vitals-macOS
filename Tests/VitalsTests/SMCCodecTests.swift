import SMCKit
import XCTest

final class SMCCodecTests: XCTestCase {
    func testFloatIsLittleEndian() {
        let bits = Float(1.5).bitPattern
        let bytes = [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24)]
        XCTAssertEqual(SMC.decode(bytes, type: "flt "), 1.5)
    }

    func testUnsignedIntegersAreBigEndian() {
        XCTAssertEqual(SMC.decode([7], type: "ui8 "), 7)
        XCTAssertEqual(SMC.decode([0x01, 0x02], type: "ui16"), 258)
        XCTAssertEqual(SMC.decode([0, 0, 0x01, 0x00], type: "ui32"), 256)
    }

    func testIoftIsLittleEndianFixedPoint() {
        // 2000.5 in 48.16 fixed point, least significant byte first.
        let raw = UInt64(2000.5 * 65_536)
        let bytes = (0..<8).map { UInt8(raw >> (8 * UInt64($0)) & 0xFF) }
        XCTAssertEqual(SMC.decode(bytes, type: "ioft"), 2000.5)
    }

    func testSignedAndUnsignedFixedPoint() {
        XCTAssertEqual(SMC.decode([0x28, 0x80], type: "sp78"), 40.5)
        XCTAssertEqual(SMC.decode([0xFF, 0x00], type: "sp78"), -1)
        XCTAssertEqual(SMC.decode([0x1F, 0x40], type: "fpe2"), 2000)
    }

    func testRejectsWrongSizesAndUnknownTypes() {
        XCTAssertNil(SMC.decode([1, 2, 3], type: "flt "))
        XCTAssertNil(SMC.decode([1, 2], type: "ch8*"))
    }

    #if !MONITORING_ONLY
    func testEncodingRoundTrips() throws {
        for (value, type) in [(2400.0, "flt "), (200.0, "ui8 "), (5000.0, "ui16"), (2000.0, "fpe2")] {
            let bytes = try XCTUnwrap(SMC.encode(value, type: type))
            XCTAssertEqual(SMC.decode(bytes, type: type), value, type)
        }
    }

    func testEncodingClampsAndRefusesNonNumbers() {
        XCTAssertEqual(SMC.encode(300, type: "ui8 "), [255])
        XCTAssertEqual(SMC.encode(-5, type: "ui16"), [0, 0])
        XCTAssertNil(SMC.encode(.nan, type: "flt "))
        XCTAssertNil(SMC.encode(.infinity, type: "ui8 "))
        XCTAssertNil(SMC.encode(1, type: "sp78"))
    }
    #endif
}

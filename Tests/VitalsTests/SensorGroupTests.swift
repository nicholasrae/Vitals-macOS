@testable import SMCKit
@testable import Vitals
import XCTest

final class SensorGroupTests: XCTestCase {
    private func groups(_ names: [String]) -> [String: [String]] {
        let keys = names.map { SMC.Key(name: $0, code: 0, type: "flt ", size: 4) }
        return Dictionary(uniqueKeysWithValues: SensorReader.temperatureGroups(in: keys)
            .map { ($0.name, $0.keys.map(\.name)) })
    }

    /// Keys seen on an M5 Pro, where TNLc (4.0) and TNVn (5.0) pulled the average down.
    func testSSDUsesOnlyDriveSensors() {
        let found = groups(["TH0a", "TH0b", "TH0x", "TN00", "TN03", "TNLc", "TNSz", "TNVn"])
        XCTAssertEqual(found, ["SSD": ["TH0a", "TH0b", "TH0x"]])
        XCTAssertNil(groups(["TN0D", "TNLc"])["SSD"])
    }

    /// Key names recorded on M3 Macs by the iSMC project. Under load "Tf" reads well below
    /// the core sensors, so it must not stand in for them.
    func testM3UsesCoreSensorsAndIgnoresFabric() {
        let max = groups(["Te05", "Te0L", "Tf04", "Tf14", "Tf4E", "Tg04", "Tg0C", "Tp04", "Tp0C"])
        XCTAssertEqual(max, ["CPU": ["Te05", "Te0L", "Tp04", "Tp0C"], "GPU": ["Tg04", "Tg0C"]])
        let air = groups(["Te05", "Te0L", "Te0P", "Tg0C", "Tg0D", "Tp00", "Tp01"])
        XCTAssertEqual(air, ["CPU": ["Te05", "Te0L", "Te0P", "Tp00", "Tp01"], "GPU": ["Tg0C", "Tg0D"]])
    }

    func testAppleSiliconPrefixesComeBeforeIntel() {
        let silicon = groups(["Tp00", "Te05", "Tg0U", "TC0P", "TG0B"])
        XCTAssertEqual(silicon, ["CPU": ["Tp00", "Te05"], "GPU": ["Tg0U"]])
        let intel = groups(["TC0P", "TG0P", "TM0P"])
        XCTAssertEqual(intel, ["CPU": ["TC0P"], "GPU": ["TG0P"], "Memory": ["TM0P"]])
    }

    func testDiskImagesAreNotCountedAsDrives() {
        for name in ["AppleDiskImageDevice", "IODiskImageBlockStorageDeviceInKernel",
                     "IODiskImageBlockStorageDeviceOutKernel", "IOHDIXHDDriveOutKernel"] {
            XCTAssertTrue(DiskReader.isDiskImage(deviceClass: name), name)
        }
        for name in ["IOEmbeddedNVMeBlockDevice", "AppleSDXCBlockStorageDevice", "IOSCSIPeripheralDeviceType00", ""] {
            XCTAssertFalse(DiskReader.isDiskImage(deviceClass: name), name)
        }
    }
}

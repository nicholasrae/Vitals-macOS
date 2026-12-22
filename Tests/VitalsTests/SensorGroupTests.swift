@testable import SMCKit
@testable import Vitals
import XCTest

final class SensorGroupTests: XCTestCase {
    private func groups(_ names: [String], chip: String) -> [String: [String]] {
        let keys = names.map { SMC.Key(name: $0, code: 0, type: "flt ", size: 4) }
        return Dictionary(uniqueKeysWithValues: SensorReader.temperatureGroups(in: keys, chip: chip)
            .map { ($0.name, $0.keys.map(\.name)) })
    }

    /// Keys seen on an M5 Pro, where TNLc (4.0) and TNVn (5.0) pulled the average down.
    func testSSDUsesOnlyDriveSensors() {
        let found = groups(["TH0a", "TH0b", "TH0x", "TN00", "TN03", "TNLc", "TNSz", "TNVn"], chip: "Apple M5 Pro")
        XCTAssertEqual(found, ["SSD": ["TH0a", "TH0b", "TH0x"]])
        XCTAssertNil(groups(["TN0D", "TNLc"], chip: "")["SSD"])
    }

    func testM3SplitsSharedPrefixBetweenCPUAndGPU() {
        let names = ["Te05", "Tf04", "Tf4E", "Tf14", "Tf2A", "TfC0"]
        for chip in ["Apple M3", "Apple M3 Max"] {
            let found = groups(names, chip: chip)
            XCTAssertEqual(found["CPU"], ["Te05", "Tf04", "Tf4E"])
            XCTAssertEqual(found["GPU"], ["Tf14", "Tf2A"])
        }
    }

    func testOtherChipsKeepTheirPrefixes() {
        let silicon = groups(["Tp00", "Te05", "Tf04", "Tf14", "Tg0U", "TC0P", "TG0B"], chip: "Apple M5 Pro")
        XCTAssertEqual(silicon["CPU"], ["Tp00", "Te05"])
        XCTAssertEqual(silicon["GPU"], ["Tg0U"])
        let intel = groups(["TC0P", "TG0P", "TM0P"], chip: "Intel(R) Core(TM) i7")
        XCTAssertEqual(intel, ["CPU": ["TC0P"], "GPU": ["TG0P"], "Memory": ["TM0P"]])
        // An M3 without the expected names still falls back to prefixes.
        XCTAssertEqual(groups(["Tp01", "Tg05"], chip: "Apple M3"), ["CPU": ["Tp01"], "GPU": ["Tg05"]])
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

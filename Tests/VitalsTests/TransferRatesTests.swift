@testable import Vitals
import XCTest

final class TransferRatesTests: XCTestCase {
    func testUsesFullCountersAndActualElapsedTime() {
        var rates = TransferRates<Int>()
        let initial = rates.update([1: (20, 50)], at: 100)
        XCTAssertEqual(initial.input, 0)
        XCTAssertEqual(initial.output, 0)
        let next = rates.update([1: (10_000_000_020, 125)], at: 110)
        XCTAssertEqual(next.input, 1_000_000_000)
        XCTAssertEqual(next.output, 7.5)
        XCTAssertEqual(rates.session.input, 10_000_000_000)
        XCTAssertEqual(rates.session.output, 75)
    }

    func testAttachingAndRemovingDisksKeepsOtherDevicesRates() {
        var rates = TransferRates<Int>()
        _ = rates.update([1: (100, 200)], at: 1)
        let attached = rates.update([1: (110, 220), 2: (50_000, 80_000)], at: 2)
        XCTAssertEqual(attached.input, 10)
        XCTAssertEqual(attached.output, 20)
        let both = rates.update([1: (120, 240), 2: (50_010, 80_020)], at: 3)
        XCTAssertEqual(both.input, 20)
        XCTAssertEqual(both.output, 40)
        let removed = rates.update([1: (130, 260)], at: 4)
        XCTAssertEqual(removed.input, 10)
        XCTAssertEqual(removed.output, 20)
    }

    func testDisconnectedInterfaceGetsANewBaseline() {
        var rates = TransferRates<Int>()
        _ = rates.update([1: (100, 200)], at: 1)
        _ = rates.update([1: (150, 225)], at: 2)
        _ = rates.update([:], at: 3)
        let reconnected = rates.update([1: (900, 50)], at: 4)
        XCTAssertEqual(reconnected.input, 0)
        XCTAssertEqual(reconnected.output, 0)
        XCTAssertEqual(rates.session.input, 50)
        XCTAssertEqual(rates.session.output, 25)
    }

    func testCounterResetDoesNotLookLikeTraffic() {
        var rates = TransferRates<Int>()
        _ = rates.update([1: (1_000, 200)], at: 1)
        let reset = rates.update([1: (0, 220)], at: 2)
        XCTAssertEqual(reset.input, 0)
        XCTAssertEqual(reset.output, 20)
        let next = rates.update([1: (80, 240)], at: 3)
        XCTAssertEqual(next.input, 80)
        XCTAssertEqual(rates.session.input, 80)
    }

    func testCoincidentSamplesDoNotProduceInfiniteRates() {
        var rates = TransferRates<Int>()
        _ = rates.update([1: (10, 20)], at: 1)
        let next = rates.update([1: (80, 90)], at: 1)
        XCTAssertEqual(next.input, 0)
        XCTAssertEqual(next.output, 0)
        XCTAssertEqual(rates.session.input, 70)
        XCTAssertEqual(rates.session.output, 70)
    }

    func testSecondaryVolumeCannotStandInForStartupDisk() {
        let external = VolumeInfo(path: "/Volumes/USB", name: "USB", total: 100, available: 20)
        let startup = VolumeInfo(path: "/", name: "System", total: 100, available: 40)
        XCTAssertNil(DiskSample(volumes: [external]).root)
        XCTAssertEqual(DiskSample(volumes: [external, startup]).root?.usedFraction, 0.6)
    }
}

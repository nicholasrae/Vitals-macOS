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

    func testDiskFailureAndZeroAreDifferentAndGapsRequireFreshBaselines() {
        let reader = DiskReader()
        let start = reader.sample(counters: [1: (100, 100)], at: 0)
        XCTAssertTrue(start.hasReport)
        XCTAssertFalse(start.hasRates)
        let idle = reader.sample(counters: [1: (100, 100)], at: 1)
        XCTAssertTrue(idle.hasRates)
        XCTAssertEqual(idle.readRate, 0)
        XCTAssertEqual(idle.writeRate, 0)
        let failed = reader.sample(counters: nil, at: 2)
        XCTAssertFalse(failed.hasRates)
        XCTAssertFalse(failed.hasReport)
        XCTAssertFalse(reader.sample(counters: [:], at: 3).hasReport)
        XCTAssertFalse(reader.sample(counters: [1: (5000, 5000)], at: 4).hasRates)
        let recovered = reader.sample(counters: [1: (5020, 5010)], at: 6)
        XCTAssertTrue(recovered.hasRates)
        XCTAssertEqual(recovered.readRate, 10)
        XCTAssertEqual(recovered.writeRate, 5)
    }

    func testDiskActivityHistoryBreaksOnDiscontinuity() {
        let monitor = Monitor()
        let reader = DiskReader()
        monitor.recordDisk(reader.sample(counters: [1: (0, 0)], at: 1), at: 1)
        monitor.recordDisk(reader.sample(counters: [1: (0, 42)], at: 2), at: 2)
        XCTAssertEqual(monitor.writeHistory, [42])
        monitor.recordDisk(reader.sample(counters: [2: (1000, 1000)], at: 3), at: 3)
        XCTAssertTrue(monitor.writeHistory.isEmpty)
        XCTAssertNil(Module.disk.history(monitor))
    }

    func testCounterResetsChangesAndStaleIntervalsBreakContinuity() {
        var rates = TransferRates<Int>()
        _ = rates.update([1: (30, 10)], at: 1)
        _ = rates.update([1: (29, 20)], at: 2)
        XCTAssertFalse(rates.hasRates)
        _ = rates.update([1: (40, 40), 2: (100, 100)], at: 3)
        XCTAssertFalse(rates.hasRates)
        _ = rates.update([1: (41, 42), 2: (101, 103)], at: 4)
        XCTAssertTrue(rates.hasRates)
        _ = rates.update([1: (42, 43)], at: 5)
        XCTAssertFalse(rates.hasRates)
        _ = rates.update([1: (44, 50)], at: 5 + SamplingState.deadline)
        XCTAssertFalse(rates.hasRates)
    }

    func testNetworkFailureKeepsSessionAndAvoidsReplay() {
        let reader = NetworkReader()
        let wifi = NetworkReader.Link(name: "en0", index: 3)
        let ethernet = NetworkReader.Link(name: "en1", index: 3)
        let baseline = reader.sample(counters: [wifi: (10, 20)], at: 0)
        XCTAssertTrue(baseline.hasReport)
        XCTAssertFalse(baseline.hasRates)
        let transfer = reader.sample(counters: [wifi: (60, 40)], at: 2)
        XCTAssertTrue(transfer.hasRates)
        XCTAssertEqual(transfer.downRate, 25)
        let failed = reader.sample(counters: nil, at: 4)
        XCTAssertFalse(failed.hasRates)
        XCTAssertFalse(failed.hasReport)
        XCTAssertEqual(failed.sessionDown, 50)
        XCTAssertFalse(reader.sample(counters: [wifi: (5000, 1000)], at: 6).hasRates)
        let reused = reader.sample(counters: [ethernet: (10000, 4000)], at: 8)
        XCTAssertFalse(reused.hasRates)
        XCTAssertEqual(reused.sessionDown, 50)
        let idle = reader.sample(counters: [ethernet: (10000, 4000)], at: 10)
        XCTAssertTrue(idle.hasRates)
        XCTAssertEqual(idle.downRate, 0)
        reader.resetBaseline()
        let wake = reader.sample(counters: [ethernet: (20000, 8000)], at: 12)
        XCTAssertFalse(wake.hasRates)
        XCTAssertEqual(wake.sessionDown, 50)
    }
}

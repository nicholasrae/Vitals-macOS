@testable import Vitals
import XCTest

final class SamplingTests: XCTestCase {
    func testHungFirstReadExpiresWithoutStartingMoreWork() {
        var reads = SamplingState()
        XCTAssertTrue(reads.begin(at: 10))
        XCTAssertFalse(reads.begin(at: 24))
        XCTAssertFalse(reads.isStale)
        XCTAssertFalse(reads.begin(at: 25))
        XCTAssertTrue(reads.isStale)
        XCTAssertFalse(reads.begin(at: 100))
        XCTAssertFalse(reads.finish(at: 101), "Discard the overdue sample")
        XCTAssertTrue(reads.begin(at: 102))
        XCTAssertTrue(reads.isStale, "Starting a replacement is not a fresh reading")
        XCTAssertTrue(reads.finish(at: 103))
        XCTAssertFalse(reads.isStale)
    }

    func testAStuckVolumeReadDoesNotExpireFastReadings() {
        var volumes = SamplingState(), fast = SamplingState()
        XCTAssertTrue(volumes.begin(at: 0))
        XCTAssertTrue(volumes.finish(at: 1))
        XCTAssertFalse(volumes.begin(at: 20, minimumInterval: 30))
        XCTAssertFalse(volumes.isStale)
        XCTAssertTrue(volumes.begin(at: 20, minimumInterval: 5))
        XCTAssertTrue(fast.begin(at: 33))
        XCTAssertTrue(fast.finish(at: 34))
        XCTAssertFalse(volumes.begin(at: 35, minimumInterval: 5))
        XCTAssertTrue(volumes.isStale)
        XCTAssertFalse(fast.isStale)
    }

    func testExpiredReadingsAreSuppressedInLabelsAndVoiceOver() {
        var stalled = SamplingState()
        XCTAssertTrue(stalled.begin(at: 0))
        XCTAssertFalse(stalled.begin(at: 20))
        let monitor = Monitor(sampling: stalled)
        for module in [Module.cpu, .gpu, .memory, .network, .battery, .sensors] {
            XCTAssertEqual(monitor.labels[module]?.text, "—")
            XCTAssertEqual(monitor.labels[module]?.spoken, "\(module.title), out of date")
            XCTAssertNil(module.history(monitor))
        }
        XCTAssertNil(monitor.labels[.network]?.stacked)
        XCTAssertFalse(Module.disk.isStale(monitor))
        XCTAssertFalse(Module.bluetooth.isStale(monitor))
        let diskOnly = Monitor(volumes: stalled)
        XCTAssertEqual(diskOnly.labels[.disk]?.spoken, "Disk, out of date")
        XCTAssertFalse(Module.network.isStale(diskOnly))
        XCTAssertNil(diskOnly.labels[.network]?.stacked, "No traffic baseline yet")
    }

    func testLateCompletionBeforeNextTickIsRejected() {
        var reads = SamplingState()
        XCTAssertTrue(reads.begin(at: 0))
        XCTAssertTrue(reads.finish(at: 1))
        XCTAssertTrue(reads.begin(at: 10))
        XCTAssertFalse(reads.finish(at: 26))
        XCTAssertTrue(reads.isStale)
    }
}

final class BluetoothScheduleTests: XCTestCase {
    private var schedule = BluetoothSchedule()
    private let suite = "VitalsTests." + UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func read(_ time: TimeInterval, overview: Bool = false, detail: Bool = false) -> Bool {
        schedule.shouldRead(at: time, defaults: defaults, available: [.cpu, .memory, .network, .disk],
                            overview: overview, detail: detail)
    }

    func testOneDiscoveryThenNoPollingUntilVisible() {
        XCTAssertTrue(read(0))
        XCTAssertFalse(read(30))
        XCTAssertFalse(read(3600))
        XCTAssertTrue(read(3600, overview: true))
        XCTAssertFalse(read(3609, detail: true))
        XCTAssertTrue(read(3610, detail: true))
        XCTAssertFalse(read(3639, overview: true))
        XCTAssertTrue(read(3640, overview: true))
        XCTAssertFalse(read(3670))
    }

    func testOpeningAfterLongIdleDoesNotRenewThePreviousReport() {
        XCTAssertTrue(read(0))
        schedule.receivedReport(at: 1)
        XCTAssertFalse(schedule.isStale(at: 31))
        XCTAssertTrue(read(3600, overview: true))
        XCTAssertTrue(schedule.isStale(at: 3600))
        schedule.receivedReport(at: 3601)
        XCTAssertFalse(schedule.isStale(at: 3601))
    }

    func testDisabledSkipsEvenDiscoveryAndProbesOnReenable() {
        defaults.set(false, forKey: SettingsKey.showBluetooth)
        defaults.set(false, forKey: SettingsKey.combined)
        XCTAssertFalse(read(0))
        XCTAssertFalse(read(300, overview: true))
        defaults.set(true, forKey: SettingsKey.showBluetooth)
        XCTAssertTrue(read(301))
        XCTAssertFalse(read(330))
        XCTAssertTrue(read(331))
        defaults.set(false, forKey: SettingsKey.showBluetooth)
        XCTAssertFalse(read(332, detail: true))
        defaults.set(true, forKey: SettingsKey.showBluetooth)
        XCTAssertTrue(read(333))
    }

    func testSavedAndFallbackPinsRetryAfterMissingReport() {
        XCTAssertTrue(read(0))
        defaults.set("bluetooth", forKey: SettingsKey.pinnedSecond)
        XCTAssertTrue(read(30))
        defaults.set("gpu", forKey: SettingsKey.pinnedSecond)
        XCTAssertFalse(read(60))
        for key in [SettingsKey.showNetwork, SettingsKey.showDisk, SettingsKey.showMemory] {
            defaults.set(false, forKey: key)
        }
        XCTAssertTrue(read(61))
    }
}

import AppKit
import SwiftUI
@testable import Vitals
import XCTest

final class OverviewSummaryTests: XCTestCase {
    private func cpu(_ use: Double) -> CPUSample {
        CPUSample(user: use, perCore: [use, use], hasUsage: true)
    }

    private func memory(_ pressure: MemorySample.Pressure?, swap: UInt64? = 0) -> MemorySample {
        MemorySample(total: 100, app: 91, swapUsed: swap, swapTotal: 2_000_000,
                     pressure: pressure, hasUsage: true)
    }

    func testHighUsageNormalUnknownAndCriticalAreDistinct() {
        let monitor = Monitor()
        func answer() -> OverviewSummary? { OverviewSummary.make(monitor, modules: [.cpu, .memory]) }
        monitor.recordCPU(cpu(0.2), at: 1)
        monitor.recordMemory(memory(.normal), at: 1)
        XCTAssertEqual(answer()?.kind, .memory)
        XCTAssertTrue(answer()?.detail.contains("91%") == true)
        monitor.recordMemory(memory(nil), at: 2)
        XCTAssertEqual(answer()?.kind, .missing)
        monitor.recordMemory(memory(.normal, swap: nil), at: 3)
        XCTAssertEqual(answer()?.kind, .missing)
        monitor.recordMemory(MemorySample(pressure: .critical), at: 4)
        XCTAssertEqual(answer()?.kind, .pressure)
        XCTAssertTrue(answer()?.detail.contains("unavailable") == true)
        XCTAssertEqual(OverviewSummary.make(monitor, modules: [.cpu])?.module, .cpu)
        XCTAssertNil(OverviewSummary.make(monitor, modules: [.battery]))
    }

    func testSwapRequiresFiveMinutesWithoutAnUnknownQuery() {
        let monitor = Monitor()
        for time in stride(from: 0.0, through: 300, by: 2) {
            monitor.recordMemory(memory(.warning, swap: time < 300 ? 0 : 1_048_576), at: time)
        }
        let answer = OverviewSummary.make(monitor, modules: [.memory])
        XCTAssertTrue(answer?.detail.contains("5 min") == true)
        XCTAssertEqual(monitor.memoryHistory.count, Monitor.historyLength)
        monitor.recordMemory(memory(.warning, swap: nil), at: 301)
        monitor.recordMemory(memory(.warning, swap: 2_097_152), at: 302)
        XCTAssertNil(monitor.trends.swap.fiveMinutesAgo)
        XCTAssertFalse(OverviewSummary.make(monitor, modules: [.memory])!.detail.contains("grew"))
    }

    func testSwapChangeUsesTheDifferenceAndExplainsBothReadings() throws {
        let monitor = Monitor()
        let initial: UInt64 = 536_870_912
        let current: UInt64 = 2_147_483_648
        for second in stride(from: 0, through: 300, by: 10) {
            monitor.recordMemory(memory(.warning, swap: second == 300 ? current : initial), at: Double(second))
        }
        let summary = try XCTUnwrap(OverviewSummary.make(monitor, modules: [.memory]))
        XCTAssertTrue(summary.detail.contains(Format.memory(current - initial)), summary.detail)
        XCTAssertTrue(summary.evidence.contains(Format.memory(initial)), summary.evidence)
        XCTAssertTrue(summary.evidence.contains(Format.memory(current)), summary.evidence)
    }

    func testHighCPURequiresDurationAndEarlierPeaksNeverNameAProcess() {
        let monitor = Monitor()
        monitor.recordCPU(cpu(0.9), at: 0)
        XCTAssertNotEqual(OverviewSummary.make(monitor, modules: [.cpu])?.kind, .cpu)
        for time in [2.0, 4, 6, 8, 10] { monitor.recordCPU(cpu(0.8), at: time) }
        XCTAssertEqual(OverviewSummary.make(monitor, modules: [.cpu])?.kind, .cpu)
        monitor.recordCPU(cpu(0.17), at: 12)
        let answer = OverviewSummary.make(monitor, modules: [.cpu])
        XCTAssertEqual(answer?.kind, .peak)
        XCTAssertTrue(answer?.detail.contains("90%") == true)
        XCTAssertTrue(answer?.evidence.contains("cannot identify") == true)
        monitor.recordCPU(CPUSample(), at: 14)
        XCTAssertEqual(OverviewSummary.make(monitor, modules: [.cpu])?.kind, .missing)
        XCTAssertTrue(monitor.cpuHistory.isEmpty)
    }

    func testDiskRateUsesPriorIntervalAndBreaksOnReset() {
        let monitor = Monitor()
        for time in stride(from: 0.0, through: 70, by: 2) {
            monitor.recordDisk(DiskSample(writeRate: time <= 58 ? 1_000_000 : 40_000_000,
                                          hasReport: true, hasRates: true), at: time)
        }
        XCTAssertEqual(OverviewSummary.make(monitor, modules: [.disk])?.kind, .disk)
        monitor.recordDisk(DiskSample(hasReport: true), at: 72)
        XCTAssertNil(monitor.trends.writes.priorWriteRate)
        XCTAssertTrue(monitor.writeHistory.isEmpty)
        XCTAssertEqual(OverviewSummary.make(monitor, modules: [.disk])?.kind, .missing)
    }

    func testTemperatureComparisonRequiresSameGroupAndContributors() {
        let monitor = Monitor()
        func record(_ group: String, _ keys: [String], _ value: Double, _ time: Double) {
            let reading = SensorReading(name: group, value: value, sourceKeys: keys)
            monitor.recordSensors(SensorSample(temperatures: [reading]), at: time)
        }
        for t in stride(from: 0.0, through: 290, by: 10) { record("CPU", ["a","b"], 41, t) }
        XCTAssertNil(monitor.trends.temperature.fiveMinutesAgo)
        record("CPU", ["a","b"], 61, 300)
        XCTAssertEqual(OverviewSummary.make(monitor, modules: [.sensors])?.kind, .temperature)
        record("CPU", ["a"], 75, 310)
        XCTAssertNil(monitor.trends.temperature.fiveMinutesAgo)
        XCTAssertEqual(monitor.temperatureHistory, [75])
        record("GPU", ["g"], 83, 320)
        XCTAssertEqual(monitor.temperatureHistory, [83])
        monitor.recordSensors(nil, at: 330)
        XCTAssertTrue(monitor.temperatureHistory.isEmpty)
    }

    func testWakeAndTimeGapsInvalidateOldComparisons() {
        var history = TrendWindow()
        for i in 0...1000 { history.append(Double(i), at: Double(i)) }
        XCTAssertEqual(history.points.count, 301)
        history.append(9, at: 1020)
        XCTAssertEqual(history.points.count, 1)
        let monitor = Monitor()
        monitor.recordCPU(cpu(0.22), at: 1)
        monitor.restartAfterWake()
        XCTAssertTrue(monitor.trends.cpu.points.isEmpty)
        XCTAssertEqual(OverviewSummary.make(monitor, modules: [.cpu])?.kind, .stale)
        XCTAssertTrue(monitor.volumesAreStale)
    }

    func testOneSlotPerFastReaderAndNoPreWakeRevival() {
        var slots = FastSampling()
        XCTAssertTrue(slots.begin(.sensors, at: 0))
        for time in [2.0, 20, 42, 104] {
            XCTAssertFalse(slots.begin(.sensors, at: time))
            XCTAssertTrue(slots.begin(.network, at: time))
            XCTAssertTrue(slots.finish(.network, at: time + 0.1))
            XCTAssertFalse(slots.isStale(.network))
        }
        XCTAssertTrue(slots.isStale(.sensors))
        XCTAssertFalse(slots.finish(.sensors, at: 106))
        XCTAssertTrue(slots.begin(.sensors, at: 110))
        slots.invalidate()
        XCTAssertFalse(slots.begin(.sensors, at: 111))
        XCTAssertFalse(slots.finish(.sensors, at: 112))
        XCTAssertTrue(slots.begin(.sensors, at: 113))
        XCTAssertTrue(slots.finish(.sensors, at: 114))
    }

    @MainActor func testStalledFakeSensorDoesNotBlockNewCPUOrNetworkRead() async {
        let monitor = Monitor()
        let blocked = DispatchSemaphore(value: 0)
        let entered = expectation(description: "fake sensor entered")
        let released = expectation(description: "fake sensor returned")
        monitor.request(.sensors, read: { _, _ in
            entered.fulfill()
            return blocked.wait(timeout: .now() + 4) == .success
        }) { _, succeeded, _ in
            XCTAssertTrue(succeeded)
            released.fulfill()
        }
        await fulfillment(of: [entered], timeout: 1)
        let updates = expectation(description: "both unrelated readers returned")
        updates.expectedFulfillmentCount = 2
        for module in [Module.cpu, .network] {
            monitor.request(module, read: { _, _ in 1 }) { _, _, _ in updates.fulfill() }
        }
        await fulfillment(of: [updates], timeout: 1)
        blocked.signal()
        await fulfillment(of: [released], timeout: 1)
    }

    func testSlowIntervalExpiresOldReadingBeforeNextRequestTimesOut() {
        var slots = FastSampling()
        XCTAssertTrue(slots.begin(.memory, at: 0))
        XCTAssertTrue(slots.finish(.memory, at: 0.01))
        XCTAssertTrue(slots.begin(.memory, at: 10))
        XCTAssertFalse(slots.begin(.memory, at: 20))
        XCTAssertTrue(slots.isStale(.memory))
        XCTAssertTrue(slots.finish(.memory, at: 20.1))
        XCTAssertFalse(slots.isStale(.memory))
    }

    func testDisconnectedNetworkDoesNotLookLikePendingCounters() {
        let monitor = Monitor()
        monitor.recordNetwork(NetworkSample(hasReport: true))
        monitor.recordCPU(cpu(0.18), at: 0)
        let visible: [Module] = [.cpu, .network]
        XCTAssertEqual(OverviewSummary.make(monitor, modules: visible)?.kind, .current)
        monitor.recordNetwork(NetworkSample(hasReport: true, hasInterfaces: true))
        XCTAssertEqual(OverviewSummary.make(monitor, modules: visible)?.kind, .missing)
        for second in 1...12 { monitor.recordCPU(cpu(0.9), at: Double(second)) }
        XCTAssertEqual(OverviewSummary.make(monitor, modules: visible)?.kind, .cpu)
    }

    @MainActor func testPreSleepReadIsNotReportedAsNewSensorLoss() async {
        let monitor = Monitor()
        let oldRead = expectation(description: "old sensor worker exited")
        let staleUpdate = expectation(description: "no update from the old generation")
        staleUpdate.isInverted = true
        #if !MONITORING_ONLY
        let subscription = monitor.sensorUpdates.sink { _ in staleUpdate.fulfill() }
        defer { subscription.cancel() }
        #endif
        monitor.request(.sensors, read: { _, _ in oldRead.fulfill() }) { _, _, _ in staleUpdate.fulfill() }
        monitor.restartAfterWake()
        await fulfillment(of: [oldRead], timeout: 1)
        await fulfillment(of: [staleUpdate], timeout: 0.1)
        let fresh = expectation(description: "new generation accepted")
        monitor.request(.sensors, read: { _, reset in reset }) { _, reset, _ in
            XCTAssertTrue(reset)
            fresh.fulfill()
        }
        await fulfillment(of: [fresh], timeout: 1)
    }

    func testPressureChangeUpdatesVoiceOverEvenIfUsageStaysAt91Percent() throws {
        let monitor = Monitor()
        monitor.recordMemory(memory(.normal), at: 0)
        monitor.refreshLabels()
        let label = try XCTUnwrap(monitor.labels[.memory])
        var changes = 0
        let subscription = label.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        monitor.recordMemory(memory(.critical), at: 2)
        monitor.refreshLabels()
        monitor.refreshLabels()
        XCTAssertEqual(label.text, "91%")
        XCTAssertTrue(label.spoken.contains("Critical"))
        XCTAssertEqual(changes, 1)
    }

    func testNoProcessScanForOverviewOrHiddenPanels() {
        XCTAssertFalse(Monitor.wantsProcesses([]))
        XCTAssertFalse(Monitor.wantsProcesses([.overview, .detail(.sensors), .sensorSettings]))
        XCTAssertTrue(Monitor.wantsProcesses([.developer]))
        XCTAssertTrue(Monitor.wantsProcesses([.detail(.memory)]))
        XCTAssertTrue(Monitor.wantsProcesses([.detail(.cpu)]))
    }

    @MainActor func testNewOverviewAndDeveloperFitAtNativeWidth() async {
        let monitor = Monitor()
        monitor.recordCPU(cpu(0.15), at: 0)
        monitor.recordMemory(memory(.warning), at: 0)
        func size(_ content: some View) -> CGSize {
            let renderer = ImageRenderer(content: content.environmentObject(monitor).fitsMenuBarWindow())
            renderer.proposedSize = ProposedViewSize(width: 336, height: 780)
            var result = CGSize.zero
            renderer.render { measured, _ in result = measured }
            return result
        }
        let tall = size(CombinedPopover(modules: Module.allCases))
        let short = size(CombinedPopover(modules: [.cpu, .memory]))
        let dev = size(DeveloperView(monitor: monitor))
        for value in [tall, short, dev] {
            XCTAssertEqual(value.width, 336, accuracy: 0.5)
            XCTAssertGreaterThan(value.height, 100)
            XCTAssertLessThan(value.height, 750)
        }
        XCTAssertLessThan(short.height, tall.height)
    }
}

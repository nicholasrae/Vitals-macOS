#if !MONITORING_ONLY
import AppKit
import Combine
@testable import Vitals
import XCTest

private final class RecordingHelper: FanHelperClient {
    private let lock = NSLock()
    private var history: [[String]] = []
    private var resetThreads: [Bool] = []
    var commands: [[String]] { lock.withLock { history } }
    var resetsOnMain: [Bool] { lock.withLock { resetThreads } }
    private(set) var watcherChecks = 0
    var watcherStarts = true
    var watcherExited: (() -> Void)?
    var failFirstReset = false
    var rejectResets = false
    var installationState: HelperInstallation? = .current

    private var versionOnMain: Bool?
    var checkedVersionOnMain: Bool? { lock.withLock { versionOnMain } }

    func installation(expectedHash: String?) -> HelperInstallation? {
        lock.withLock { versionOnMain = Thread.isMainThread }
        return installationState
    }
    func startWatcher(onExit: @escaping () -> Void) -> Bool {
        watcherChecks += 1
        watcherExited = onExit
        return watcherStarts
    }
    func stopWatcher() { watcherExited = nil }

    /// While set, that command blocks: a speed until it is interrupted, a reset until released.
    var blocks: String? {
        get { lock.withLock { blockedCommand } }
        set { lock.withLock { blockedCommand = newValue } }
    }
    private var blockedCommand: String?
    let release = DispatchSemaphore(value: 0)
    func interruptSpeedCommands() {
        if blocks == "set" { release.signal() }
    }

    func run(_ arguments: [String]) -> HelperResult {
        let blocked = lock.withLock {
            history.append(arguments)
            return arguments.first == blockedCommand
        }
        if blocked {
            _ = release.wait(timeout: .now() + 10)
            return (15, "", "")
        }
        return lock.withLock {
            if arguments == ["auto"] { resetThreads.append(Thread.isMainThread) }
            if arguments == ["auto"], failFirstReset || rejectResets {
                failFirstReset = false
                return (3, "", "Reset refused")
            }
            return (0, "", "")
        }
    }
}

final class FanControllerTests: XCTestCase {
    private let helper = RecordingHelper()
    private let suite = "VitalsTests." + UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private lazy var controller = FanController(helper: helper, defaults: defaults)
    private let updates = PassthroughSubject<(sample: SensorSample?, started: DispatchTime), Never>()
    private let sleepCenter = NotificationCenter()
    private let sample = SensorSample(temperatures: [.init(name: "CPU", value: 70)],
                                      fans: [.init(id: 1, rpm: 2200, minimum: 2000, maximum: 8000)])

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    @MainActor private func eventually(_ condition: () -> Bool, file: StaticString = #filePath,
                                       line: UInt = #line) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Fan command did not finish", file: file, line: line)
    }

    @MainActor private func waitForHelper() async throws {
        try await eventually { self.controller.isInstalled && !self.controller.isWorking }
    }

    @MainActor private func drainMainQueue() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @MainActor func testInitialVersionCheckRunsOffMainAndGatesCommands() async throws {
        helper.installationState = .updateAvailable
        XCTAssertTrue(controller.isWorking)
        XCTAssertFalse(controller.isInstalled)
        controller.setMode(.manual, fans: sample.fans)
        XCTAssertEqual(controller.mode, .automatic)
        try await waitForHelper()
        XCTAssertEqual(helper.checkedVersionOnMain, false)
        XCTAssertTrue(controller.updateAvailable)
        XCTAssertTrue(helper.commands.isEmpty)
    }

    @MainActor func testSavedCurveResumesWhenHelperCheckFinishesAfterAttach() async throws {
        defaults.set("curve", forKey: SettingsKey.fanMode)
        controller.attach(to: updates, sleepCenter: sleepCenter)
        XCTAssertTrue(controller.isWorking)
        try await waitForHelper()
        XCTAssertEqual(controller.mode, .curve)
        XCTAssertTrue(helper.commands.isEmpty)
        updates.send((sample, .now()))
        try await eventually { self.helper.commands == [["set", "1", "5000"]] }
    }

    @MainActor func testManualReturnsToAutomaticForSleepThenRestoresTarget() async throws {
        try await waitForHelper()
        controller.attach(to: updates, sleepCenter: sleepCenter)
        updates.send((sample, .now()))
        controller.setMode(.manual, fans: sample.fans)
        try await eventually { self.helper.commands.count == 1 }
        controller.setSpeed(fan: 1, rpm: 3000)
        try await eventually { self.helper.commands.count == 2 }
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(helper.commands.last, ["auto"])
        updates.send((sample, .now()))
        controller.setSpeed(fan: 1, rpm: 3200)
        XCTAssertTrue(controller.targets.isEmpty)
        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertTrue(controller.targets.isEmpty)
        updates.send((sample, .now()))
        try await eventually { self.helper.commands.count == 4 }
        XCTAssertEqual(helper.commands, [["set", "1", "2200"], ["set", "1", "3000"],
                                         ["auto"], ["set", "1", "3000"]])
    }

    @MainActor func testManualDoesNotResumeOnMissingFanAfterWake() async throws {
        try await waitForHelper()
        controller.attach(to: updates, sleepCenter: sleepCenter)
        let old = DispatchTime.now()
        updates.send((sample, old))
        controller.setMode(.manual, fans: sample.fans)
        try await eventually { self.helper.commands.count == 1 }
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        updates.send((sample, old))
        XCTAssertTrue(controller.targets.isEmpty)
        updates.send((nil, .now()))
        XCTAssertEqual(controller.mode, .automatic)
        XCTAssertEqual(helper.commands.compactMap { $0.first }, ["set", "auto"])
    }

    @MainActor func testCurveWaitsForPostWakeSampleAndRejectsLatePreSleepSample() async throws {
        try await waitForHelper()
        controller.attach(to: updates, sleepCenter: sleepCenter)
        let beforeSleep = DispatchTime.now()
        updates.send((sample, beforeSleep))
        controller.setMode(.curve)
        try await eventually { self.helper.commands.count == 1 }
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(helper.commands.last, ["auto"])
        updates.send((sample, .now()))
        XCTAssertTrue(controller.targets.isEmpty)
        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        updates.send((sample, beforeSleep))
        XCTAssertTrue(controller.targets.isEmpty)
        XCTAssertNil(controller.curveTemperature)
        var hotter = sample
        hotter.temperatures[0].value = 85
        updates.send((hotter, .now()))
        try await eventually { self.helper.commands.count == 3 }
        XCTAssertEqual(helper.commands, [["set", "1", "5000"], ["auto"], ["set", "1", "8000"]])
    }

    @MainActor func testSleepResetSupersedesPendingFailedHandback() async throws {
        helper.failFirstReset = true
        try await waitForHelper()
        controller.attach(to: updates, sleepCenter: sleepCenter)
        updates.send((sample, .now()))
        controller.setMode(.curve)
        try await eventually { self.helper.commands.count == 1 }

        // Keep the main actor occupied until the second reset has completed.
        controller.setMode(.automatic)
        XCTAssertTrue(controller.restoring)
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(helper.commands, [["set", "1", "5000"], ["auto"], ["auto"]])
        XCTAssertEqual(helper.resetsOnMain, [false, false])
        await drainMainQueue()
        XCTAssertFalse(controller.restoreFailed)
        XCTAssertFalse(controller.restoring)
        XCTAssertNil(controller.errorMessage)
    }

    @MainActor func testExitResetsOffMainAndIgnoresFurtherUpdatesAndWake() async throws {
        try await waitForHelper()
        controller.attach(to: updates, sleepCenter: sleepCenter)
        updates.send((sample, .now()))
        controller.setMode(.curve)
        try await eventually { self.helper.commands.count == 1 }
        let checksBeforeExit = helper.watcherChecks
        controller.restoreAutomaticBeforeExit()
        XCTAssertEqual(helper.resetsOnMain, [false])

        var hotter = sample
        hotter.temperatures[0].value = 85
        updates.send((hotter, .now()))
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        updates.send((hotter, .now()))
        controller.setMode(.manual, fans: sample.fans)
        await drainMainQueue()
        // Each hold checks the watcher synchronously before queuing any writes.
        XCTAssertEqual(helper.watcherChecks, checksBeforeExit)
        XCTAssertEqual(helper.commands, [["set", "1", "5000"], ["auto"]])
    }

    @MainActor func testSleepStopsASpeedCommandInsteadOfWaitingForIt() async throws {
        try await waitForHelper()
        controller.attach(to: updates, sleepCenter: sleepCenter)
        updates.send((sample, .now()))
        helper.blocks = "set"
        controller.setMode(.manual, fans: sample.fans)
        try await eventually { self.helper.commands.count == 1 }
        // Would wait for the full timeout if the command weren't stopped.
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(helper.commands, [["set", "1", "2200"], ["auto"]])
        XCTAssertFalse(controller.restoreFailed)
        // Stopping the command isn't a fan error, so the speed comes back on wake.
        await drainMainQueue()
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(controller.mode, .manual)
        helper.blocks = nil
        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertTrue(controller.targets.isEmpty)
        updates.send((sample, .now()))
        try await eventually { self.helper.commands.count == 3 }
        XCTAssertEqual(helper.commands.last, ["set", "1", "2200"])
    }

    @MainActor func testSleepRetriesAResetThatIsRefusedAtFirst() async throws {
        try await waitForHelper()
        controller.attach(to: updates, sleepCenter: sleepCenter)
        updates.send((sample, .now()))
        controller.setMode(.curve)
        try await eventually { self.helper.commands.count == 1 }
        helper.failFirstReset = true
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(helper.commands, [["set", "1", "5000"], ["auto"], ["auto"]])
        XCTAssertFalse(controller.restoreFailed)
        XCTAssertEqual(controller.mode, .curve)
    }

    @MainActor func testWakeResetsTheFansAfterSleepGaveUpWaiting() async throws {
        controller = FanController(helper: helper, defaults: defaults, resetTimeout: 0.2)
        try await waitForHelper()
        controller.attach(to: updates, sleepCenter: sleepCenter)
        updates.send((sample, .now()))
        controller.setMode(.curve)
        try await eventually { self.helper.commands.count == 1 }
        helper.blocks = "auto"
        sleepCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertTrue(controller.restoreFailed)
        helper.blocks = nil
        sleepCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertTrue(controller.restoring)
        helper.release.signal()
        try await eventually { !self.controller.restoring }
        XCTAssertFalse(controller.restoreFailed)
        XCTAssertEqual(controller.mode, .automatic)
        XCTAssertEqual(helper.commands.last, ["auto"])
    }

    @MainActor func testExitStopsWaitingForAHungResetAndKeepsTheWatcher() async throws {
        controller = FanController(helper: helper, defaults: defaults, resetTimeout: 0.2)
        try await waitForHelper()
        controller.received(sample)
        controller.setMode(.curve)
        try await eventually { self.helper.commands.count == 1 }
        helper.blocks = "auto"
        let start = Date()
        controller.restoreAutomaticBeforeExit()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertTrue(controller.restoreFailed)
        XCTAssertNotNil(helper.watcherExited, "The watcher must stay to reset the fans after exit")
        helper.release.signal()
    }

    @MainActor func testCurveReleasesOnceOnLossThenResumesOnFreshData() async throws {
        try await waitForHelper()
        controller.received(sample)
        controller.setMode(.curve)
        try await eventually { self.helper.commands.count == 1 }
        controller.received(nil)
        try await eventually { !self.controller.restoring }
        controller.received(nil)
        XCTAssertTrue(controller.targets.isEmpty)
        XCTAssertNil(controller.curveTemperature)
        XCTAssertEqual(controller.mode, .curve)
        controller.received(sample)
        try await eventually { self.helper.commands.count == 3 }
        XCTAssertEqual(helper.commands, [["set", "1", "5000"], ["auto"], ["set", "1", "5000"]])
    }

    @MainActor func testSwitchingFromManualToMissingSourceReleasesFan() async throws {
        try await waitForHelper()
        defaults.set("gpu", forKey: SettingsKey.fanCurveSource)
        controller.received(sample)
        controller.setMode(.manual, fans: sample.fans)
        try await eventually { self.helper.commands.count == 1 }
        controller.setMode(.curve)
        try await eventually { !self.controller.restoring }
        XCTAssertEqual(helper.commands, [["set", "1", "2200"], ["auto"]])
    }

    @MainActor func testChangingSourceCannotLeaveOldTargetHeld() async throws {
        try await waitForHelper()
        controller.received(sample)
        controller.setMode(.curve)
        try await eventually { self.helper.commands.count == 1 }
        defaults.set("gpu", forKey: SettingsKey.fanCurveSource)
        controller.curveSettingsChanged()
        try await eventually { !self.controller.restoring }
        XCTAssertEqual(helper.commands.last, ["auto"])
        XCTAssertNil(controller.curveTemperature)
    }

    @MainActor func testWatcherMustStartBeforeHoldingFan() async throws {
        try await waitForHelper()
        helper.watcherStarts = false
        controller.setMode(.manual, fans: sample.fans)
        XCTAssertEqual(controller.mode, .automatic)
        XCTAssertTrue(controller.targets.isEmpty)
        XCTAssertNotNil(controller.errorMessage)
        XCTAssertTrue(helper.commands.isEmpty)
    }

    @MainActor func testWatcherExitTriggersHandbackAndFailedResetAllowsRetry() async throws {
        try await waitForHelper()
        helper.rejectResets = true
        controller.received(sample)
        controller.setMode(.curve)
        try await eventually { self.helper.commands.count == 1 }
        helper.watcherExited?()
        try await eventually { self.controller.restoreFailed }
        XCTAssertFalse(controller.canManageHelper)
        XCTAssertEqual(controller.errorMessage, "Reset refused")
        controller.setMode(.manual, fans: sample.fans)
        XCTAssertEqual(controller.mode, .automatic)
        XCTAssertEqual(helper.commands.filter { $0 == ["auto"] }.count, 3)
        helper.rejectResets = false
        controller.setMode(.automatic)
        try await eventually { self.controller.canManageHelper }
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(helper.commands.suffix(2), [["auto"], ["auto"]])
    }

    @MainActor func testMissingManualFanHandsBackAllHoldsAndDoesNotRestart() async throws {
        try await waitForHelper()
        var pair = sample
        pair.fans.append(.init(id: 2, rpm: 3300, minimum: 2000, maximum: 8000))
        controller.received(pair)
        controller.setMode(.manual, fans: pair.fans)
        try await eventually { self.helper.commands.count == 2 }
        controller.received(sample)
        try await eventually { self.controller.canManageHelper }
        controller.received(pair)
        XCTAssertEqual(helper.commands.compactMap { $0.first }, ["set", "set", "auto"])
        XCTAssertEqual(controller.mode, .automatic)
        XCTAssertTrue(controller.targets.isEmpty)
        XCTAssertNotNil(controller.errorMessage)
    }

    @MainActor func testOlderHelperAllowsAutomaticButNoManualOrSavedCurve() async throws {
        helper.installationState = .updateAvailable
        defaults.set("curve", forKey: SettingsKey.fanMode)
        controller.attach(to: updates, sleepCenter: sleepCenter)
        try await waitForHelper()
        updates.send((sample, .now()))
        controller.setMode(.manual, fans: sample.fans)
        controller.setMode(.curve)
        XCTAssertEqual(controller.mode, .automatic)
        XCTAssertEqual(helper.watcherChecks, 0)
        controller.setMode(.automatic)
        try await eventually { !self.controller.restoring }
        XCTAssertEqual(helper.commands, [["auto"]])
    }

    @MainActor func testInterruptedSessionRequiresConfirmationBeforeSavedCurveCanResume() async throws {
        try await waitForHelper()
        controller.received(sample)
        controller.setMode(.curve)
        try await eventually { self.helper.commands.count == 1 }

        // A new controller in the same suite simulates an unexpected exit. No
        // previous process can report whether the watcher completed its reset.
        let replacement = RecordingHelper()
        controller = FanController(helper: replacement, defaults: defaults)
        controller.attach(to: updates, sleepCenter: sleepCenter)
        try await waitForHelper()
        updates.send((sample, .now()))
        XCTAssertEqual(controller.mode, .automatic)
        XCTAssertTrue(controller.restoreFailed)
        XCTAssertTrue(replacement.commands.isEmpty)
        controller.setMode(.automatic)
        try await eventually { self.controller.canManageHelper }
        XCTAssertEqual(replacement.commands, [["auto"]])
        XCTAssertNil(controller.errorMessage)
        controller = FanController(helper: replacement, defaults: defaults)
        try await waitForHelper()
        XCTAssertFalse(controller.restoreFailed)
    }

    @MainActor private func verifyInterruptedSpeed(curve: Bool) async throws {
        controller = FanController(helper: helper, defaults: defaults, resetTimeout: 0.2)
        try await waitForHelper()
        controller.received(sample)
        controller.setMode(curve ? .curve : .manual, fans: sample.fans)
        try await eventually { self.helper.commands.count == 1 }
        helper.blocks = "set"
        defer { helper.blocks = nil; helper.release.signal() }
        if curve {
            controller.received(SensorSample(temperatures: [.init(name: "CPU", value: 99)], fans: sample.fans))
        } else {
            controller.setSpeed(fan: 1, rpm: 4000)
        }
        try await eventually { self.helper.commands.count == 2 }
        if curve { controller.received(nil) } else { controller.setMode(.automatic) }
        try await eventually { !self.controller.restoring }
        XCTAssertEqual(helper.commands.compactMap { $0.first }, ["set", "set", "auto"])
        XCTAssertFalse(controller.restoreFailed)
        XCTAssertNil(controller.errorMessage)
        XCTAssertNil(helper.watcherExited)
        XCTAssertTrue(controller.targets.isEmpty)
    }

    @MainActor func testAutomaticInterruptsRunningSet() async throws {
        try await verifyInterruptedSpeed(curve: false)
    }

    @MainActor func testLossOfCurveDataInterruptsRunningSet() async throws {
        try await verifyInterruptedSpeed(curve: true)
    }

    @MainActor func testHungAutomaticExposesFailureAndOnlySerializedRetryCanResume() async throws {
        controller = FanController(helper: helper, defaults: defaults, resetTimeout: 0.2)
        try await waitForHelper()
        controller.received(sample)
        controller.setMode(.manual, fans: sample.fans)
        try await eventually { self.helper.commands.count == 1 }
        helper.blocks = "auto"
        defer { helper.blocks = nil; helper.release.signal() }
        controller.setMode(.automatic)
        try await eventually { self.helper.commands.last == ["auto"] }
        try await eventually { self.controller.restoreFailed && !self.controller.restoring }
        XCTAssertNotNil(helper.watcherExited)
        XCTAssertFalse(controller.targets.isEmpty)
        controller.setMode(.manual, fans: sample.fans)
        XCTAssertEqual(controller.mode, .automatic)
        controller.setMode(.automatic)
        XCTAssertTrue(controller.restoring)
        // A second timeout window and repeated retries must not queue more
        // workers. Only one retry gets a full budget after the child exits.
        try await Task.sleep(nanoseconds: 250_000_000)
        for _ in 0..<3 { controller.setMode(.automatic) }
        XCTAssertTrue(controller.restoring)
        // The delayed command is still running. No second command may race it.
        XCTAssertEqual(helper.commands.count, 2)
        helper.blocks = nil
        helper.release.signal()
        try await eventually { self.controller.canManageHelper }
        XCTAssertEqual(helper.commands.suffix(2), [["auto"], ["auto"]])
        XCTAssertNil(controller.errorMessage)
        XCTAssertNil(helper.watcherExited)
    }

    @MainActor func testTransientResetRefusalOnAutomatic() async throws {
        try await waitForHelper()
        controller.received(sample)
        controller.setMode(.manual, fans: sample.fans)
        try await eventually { self.helper.commands.count == 1 }
        helper.failFirstReset = true
        controller.setMode(.automatic)
        try await eventually { !self.controller.restoring }
        XCTAssertEqual(helper.commands.suffix(2), [["auto"], ["auto"]])
        XCTAssertFalse(controller.restoreFailed)
        XCTAssertNil(controller.errorMessage)
    }
}
#endif

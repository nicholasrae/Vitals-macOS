#if !MONITORING_ONLY
import AppKit
import Combine
import Foundation
import SMCKit

/// Installs and drives the root fan helper. Fans run in one of three modes:
/// automatic (macOS decides), manual (held at fixed speeds) or curve (speed follows
/// a temperature). A separate watcher requests automatic control if Vitals exits.
final class FanController: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case automatic, manual, curve
        var id: String { rawValue }
        var title: String {
            switch self {
            case .automatic: "Automatic"
            case .manual: "Manual"
            case .curve: "Curve"
            }
        }
    }

    /// The temperature a fan curve follows.
    enum CurveSource: String, CaseIterable, Identifiable {
        case cpu, gpu, hottest
        var id: String { rawValue }
        var title: String {
            switch self {
            case .cpu: "CPU"
            case .gpu: "GPU"
            case .hottest: "Hottest sensor"
            }
        }

        func temperature(in sensors: SensorSample) -> Double? {
            switch self {
            case .cpu: sensors.cpuTemperature
            case .gpu: sensors.gpuTemperature
            case .hottest: sensors.temperatures.map { $0.peak ?? $0.value }.max()
            }
        }
    }

    static let shared = FanController(helper: InstalledFanHelper(), defaults: .standard)

    /// Curve limits in °C. Above `maximumFullSpeed` the curve can't hold fans back.
    static let curveRange: ClosedRange<Double> = 40...95
    static let maximumFullSpeed: Double = 95
    static let minimumSpan: Double = 5

    @Published private var installation: HelperInstallation?
    var isInstalled: Bool { installation != nil }
    var updateAvailable: Bool { installation == .updateAvailable }
    @Published private(set) var isWorking = true
    @Published private(set) var mode: Mode = .automatic
    /// Speed most recently sent to each fan, by fan index.
    @Published private(set) var targets: [Int: Double] = [:]
    /// The (smoothed) temperature the curve is following.
    @Published private(set) var curveTemperature: Double?
    @Published private(set) var errorMessage: String?

    @Published private var activeReset: AutomaticReset?
    private var timedOutReset: AutomaticReset?
    @Published private var retryRequested = false
    var restoring: Bool { activeReset != nil || retryRequested }
    @Published private(set) var restoreFailed = false
    var canManageHelper: Bool { mode == .automatic && !isWorking && !restoring && !restoreFailed }

    private let queue = DispatchQueue(label: "vitals.fans")
    private let helper: FanHelperClient
    private let defaults: UserDefaults
    /// Read once at launch, so later changes to the app on disk don't affect it.
    private let helperHash = FanHelperInstaller.embeddedHash
    /// Pending until the app confirms an automatic reset. The watcher cannot
    /// report back to an app that crashed, so treat the next launch conservatively.
    private static let pendingRecoveryKey = "fanRecoveryPending"
    private let resetTimeout: TimeInterval
    /// Ignore errors from interrupted commands, including late completions.
    private var interruptions = 0
    private var pendingSpeeds: [Int: DispatchWorkItem] = [:]
    private var lastSensors: SensorSample?
    private var staleReading: DispatchWorkItem?
    private var requiredFans: Set<Int> = []
    private var sensorSubscription: AnyCancellable?
    private weak var sleepCenter: NotificationCenter?
    private var sleepObservers: [NSObjectProtocol] = []
    /// Manual speeds held before the Mac went to sleep, to restore on wake.
    private var targetsBeforeSleep: [Int: Double] = [:]
    /// Between the sleep and wake notices nothing is sent, so a late sensor reading
    /// can't take the fans back after they were handed to macOS for sleep.
    private var isAsleep = false
    private var lastWake = DispatchTime(uptimeNanoseconds: 0)

    init(helper: FanHelperClient, defaults: UserDefaults, resetTimeout: TimeInterval = 5) {
        self.helper = helper
        self.resetTimeout = resetTimeout
        self.defaults = defaults
        // Process.waitUntilExit can run the main run loop. Running it inline
        // while constructing .shared can re-enter this initializer via SwiftUI.
        queue.async { [weak self, helperHash] in
            let installation = helper.installation(expectedHash: helperHash)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.installation = installation
                self.isWorking = false
                self.checkPendingRecovery()
                self.resumeSavedCurveIfReady()
            }
        }
    }

    // MARK: Curve settings (stored in UserDefaults so Settings can bind to them)

    var curveSource: CurveSource {
        CurveSource(rawValue: defaults.string(forKey: SettingsKey.fanCurveSource) ?? "") ?? .cpu
    }

    /// Fans sit at their minimum up to this temperature (°C)…
    var curveStart: Double {
        defaults.object(forKey: SettingsKey.fanCurveStart) as? Double ?? 55
    }

    /// …and reach their maximum at this one (°C).
    var curveFull: Double {
        let full = defaults.object(forKey: SettingsKey.fanCurveFull) as? Double ?? 85
        return min(Self.maximumFullSpeed, max(curveStart + Self.minimumSpan, full))
    }

    /// Where along each fan's range the curve puts it, 0 = minimum, 1 = maximum.
    func curveFraction(at celsius: Double) -> Double {
        Self.curveFraction(at: celsius, start: curveStart, full: curveFull)
    }

    static func curveFraction(at celsius: Double, start: Double, full: Double) -> Double {
        guard full > start, celsius.isFinite else { return celsius >= full ? 1 : 0 }
        return min(1, max(0, (celsius - start) / (full - start)))
    }

    /// The speed the curve asks of a fan at a point along its range.
    static func curveSpeed(fraction: Double, minimum: Double, maximum: Double) -> Double {
        (minimum + fraction * (maximum - minimum)).rounded()
    }

    /// Whether a new curve speed is worth sending. Small changes are skipped so the
    /// helper isn't called for noise, but the ends of the range are always reached.
    static func shouldSend(_ rpm: Double, current: Double?, minimum: Double, maximum: Double) -> Bool {
        guard let current else { return true }
        if rpm == current { return false }
        if rpm == minimum.rounded() || rpm == maximum.rounded() { return true }
        return abs(current - rpm) >= 100
    }

    // MARK: Lifecycle

    /// Starts following sensor readings, and resumes a saved curve.
    func attach(to monitor: Monitor) {
        attach(to: monitor.sensorUpdates, sleepCenter: NSWorkspace.shared.notificationCenter)
    }

    func attach(to updates: PassthroughSubject<(sample: SensorSample?, started: DispatchTime), Never>,
                sleepCenter: NotificationCenter) {
        guard sensorSubscription == nil else { return }
        sensorSubscription = updates
            .sink { [weak self] update in
                // A pre-sleep sample can finish after wake. It must not drive a new hold.
                guard let self, update.started >= self.lastWake else { return }
                self.received(update.sample)
            }
        observeSleep(in: sleepCenter)
        resumeSavedCurveIfReady()
    }

    private func checkPendingRecovery() {
        guard defaults.bool(forKey: Self.pendingRecoveryKey) else { return }
        defaults.set(Mode.automatic.rawValue, forKey: SettingsKey.fanMode)
        restoreFailed = isInstalled
        errorMessage = isInstalled
            ? "Automatic fan control was not confirmed last time. Retry Automatic before changing speeds."
            : "Automatic fan control was not confirmed last time. The fan helper is unavailable."
    }

    // Discovery and subscription can finish in either order. Viewing Settings
    // alone must never start fan control without an active sensor subscription.
    private func resumeSavedCurveIfReady() {
        guard sensorSubscription != nil, installation == .current, !isWorking, !restoreFailed,
              mode == .automatic,
              defaults.string(forKey: SettingsKey.fanMode) == Mode.curve.rawValue else { return }
        mode = .curve
        followCurve(lastSensors)
    }

    /// Hands the fans back to macOS before the Mac sleeps, and picks up again on wake,
    /// so they are never held at a speed while nothing is watching the temperature.
    private func observeSleep(in center: NotificationCenter) {
        sleepCenter = center
        sleepObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isAsleep = true
            self.lastSensors = nil
            self.staleReading?.cancel()
            guard self.isInstalled, !self.targets.isEmpty || self.restoring || self.restoreFailed else { return }
            self.targetsBeforeSleep = self.mode == .manual ? self.targets : [:]
            self.restoreImmediately()
            if self.restoreFailed {
                self.errorMessage = "Couldn’t confirm automatic fan control before sleep."
            }
        })
        sleepObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.lastWake = .now()
            self.isAsleep = false
            guard self.isInstalled else { return }
            if self.restoreFailed {
                self.targetsBeforeSleep = [:]
                self.setMode(.automatic)
                return
            }
            switch self.mode {
            case .manual:
                // Never issue a hold based only on a pre-sleep fan roster.
                guard !self.targetsBeforeSleep.isEmpty else { self.mode = .automatic; return }
                self.scheduleExpiry()
                return
            case .curve:
                // Start from a fresh reading rather than the one from before sleep.
                self.curveTemperature = nil
                self.targets = [:]
            case .automatic:
                break
            }
            self.targetsBeforeSleep = [:]
        })
    }

    private func stopObservingSleep() {
        for observer in sleepObservers { sleepCenter?.removeObserver(observer) }
        sleepObservers.removeAll()
    }

    deinit { stopObservingSleep() }

    /// The helper that ships next to the Vitals executable.
    private var bundledHelper: URL? {
        guard let url = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("VitalsFanHelper"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    /// Only `bundle.sh` records the helper's hash, so `swift run` can't install it.
    var canInstall: Bool { bundledHelper != nil && helperHash != nil }

    // MARK: Install / remove (macOS asks for an administrator password)

    func install() {
        guard canManageHelper else { return }
        guard let helper = bundledHelper, let hash = helperHash else {
            errorMessage = "The fan helper is missing from this copy of Vitals."
            return
        }
        // Explain a mismatch without asking for a password. The root step checks again.
        guard FanHelperInstaller.matches(helper, hash: hash) else {
            errorMessage = "The fan helper in this copy of Vitals has changed since it was built. Build or install Vitals again."
            return
        }
        runPrivileged(FanHelperInstaller.script(source: helper.path, destination: InstalledFanHelper.installedPath,
                                                hash: hash))
    }

    /// Hands the fans back and removes the helper in one step, so cancelling the
    /// password prompt really does change nothing.
    func uninstall() {
        guard isInstalled, canManageHelper else { return }
        let path = FanHelperInstaller.quoted(InstalledFanHelper.installedPath)
        runPrivileged("\(path) auto && /bin/rm -f \(path)") { [weak self] in
            guard let self else { return }
            self.mode = .automatic
            self.targets = [:]
            self.curveTemperature = nil
            self.defaults.set(Mode.automatic.rawValue, forKey: SettingsKey.fanMode)
        }
    }

    /// Runs a shell script as root after macOS asks for the password. Fan control
    /// pauses meanwhile, so nothing is sent to a helper that is being replaced.
    private func runPrivileged(_ shellScript: String, onSuccess: (() -> Void)? = nil) {
        isWorking = true
        errorMessage = nil
        queue.async {
            let process = FanHelperInstaller.process(running: shellScript, asAdministrator: true)
            let succeeded = (try? process.run()) != nil
            if succeeded { process.waitUntilExit() }
            let installation = self.helper.installation(expectedHash: self.helperHash)
            DispatchQueue.main.async {
                self.installation = installation
                self.isWorking = false
                if !succeeded || process.terminationStatus != 0 {
                    // Status 1 is also what a cancelled password prompt returns.
                    self.errorMessage = "The fan helper change was cancelled or failed."
                } else {
                    // A watcher launched by a previous helper version must not
                    // outlive an upgrade or removal.
                    self.helper.stopWatcher()
                    onSuccess?()
                    self.checkPendingRecovery()
                }
            }
        }
    }

    // MARK: Control

    func setMode(_ newMode: Mode, fans: [FanReading] = []) {
        guard isInstalled, !isWorking, !isAsleep, !restoring,
              newMode == .automatic || (!restoreFailed && !updateAvailable) else { return }
        let controllable = fans.filter(\.canControl)
        if newMode == .manual {
            guard !controllable.isEmpty, Set(targets.keys).isSubset(of: controllable.map(\.id)) else { return }
        }
        defaults.set(newMode == .curve ? Mode.curve.rawValue : Mode.automatic.rawValue,
                                  forKey: SettingsKey.fanMode)
        targetsBeforeSleep = [:]
        mode = newMode
        curveTemperature = nil
        errorMessage = nil
        requiredFans = Set(targets.keys)
        switch newMode {
        case .automatic:
            if !targets.isEmpty || restoreFailed || updateAvailable { handBack() }
        case .manual:
            for fan in controllable {
                send(fan: fan.id, rpm: min(fan.maximum, max(fan.minimum, fan.rpm)))
            }
        case .curve:
            followCurve(lastSensors)
        }
    }

    func setSpeed(fan: Int, rpm: Double) {
        guard mode == .manual, rpm.isFinite,
              let reading = lastSensors?.fans.first(where: { $0.id == fan && $0.canControl }) else { return }
        send(fan: fan, rpm: min(reading.maximum, max(reading.minimum, rpm)))
    }

    func curveSettingsChanged() {
        guard mode == .curve else { return }
        // Never blend temperatures from different sources or discard the record
        // of a held fan before we know the new source is usable.
        curveTemperature = nil
        followCurve(lastSensors)
    }

    func received(_ sensors: SensorSample?) {
        guard !isAsleep else { return }
        lastSensors = sensors
        staleReading?.cancel()
        if sensors != nil { scheduleExpiry() }
        if mode == .manual, !targetsBeforeSleep.isEmpty {
            let saved = targetsBeforeSleep
            targetsBeforeSleep = [:]
            let fans = sensors?.fans.filter(\.canControl) ?? []
            guard Set(saved.keys).isSubset(of: fans.map(\.id)) else {
                controlFailed("A controlled fan is unavailable after wake. Manual control stopped.")
                return
            }
            for fan in fans {
                if let speed = saved[fan.id] {
                    send(fan: fan.id, rpm: min(fan.maximum, max(fan.minimum, speed)))
                }
            }
        }
        if mode == .manual, !targets.isEmpty {
            let available = sensors?.fans.filter(\.canControl).map(\.id) ?? []
            if !Set(targets.keys).isSubset(of: available) {
                controlFailed("A controlled fan is unavailable. Manual control stopped.")
            }
        }
        followCurve(sensors)
    }

    private func scheduleExpiry() {
        // A stalled reader won't deliver a nil sample. Discard the last one
        // after the longest refresh interval (10 s) plus scheduling slack.
        let expiry = DispatchWorkItem { [weak self] in self?.received(nil) }
        staleReading = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: expiry)
    }

    /// A nil result means all held fans must be released. Remember the hardware
    /// IDs across a gap so a partial sample cannot restart half a curve.
    static func curveReading(_ sensors: SensorSample?, source: CurveSource, requiredFans: Set<Int>,
                             previous: Double?, full: Double) -> Double? {
        guard let sensors, let reading = source.temperature(in: sensors), reading.isFinite else { return nil }
        let ids = sensors.fans.filter(\.canControl).map(\.id)
        guard !ids.isEmpty, requiredFans.isSubset(of: ids) else { return nil }
        // Never delay full speed at the user's threshold.
        guard let previous, reading < full else { return reading }
        return previous + (reading - previous) * (reading > previous ? 0.5 : 0.2)
    }

    private func followCurve(_ sensors: SensorSample?) {
        guard mode == .curve, isInstalled, !isWorking, !isAsleep, !restoring, !restoreFailed else { return }
        guard let temperature = Self.curveReading(sensors, source: curveSource, requiredFans: requiredFans,
                                                  previous: curveTemperature, full: curveFull),
              let sensors else {
            curveTemperature = nil
            if !targets.isEmpty { handBack() }
            return
        }
        let justStarted = curveTemperature == nil
        curveTemperature = temperature
        let fraction = curveFraction(at: temperature)
        for fan in sensors.fans where fan.canControl {
            requiredFans.insert(fan.id)
            let rpm = Self.curveSpeed(fraction: fraction, minimum: fan.minimum, maximum: fan.maximum)
            guard justStarted || Self.shouldSend(rpm, current: targets[fan.id],
                                                 minimum: fan.minimum, maximum: fan.maximum) else { continue }
            send(fan: fan.id, rpm: rpm)
        }
    }

    private func send(fan: Int, rpm: Double) {
        guard mode != .automatic, installation == .current, !isWorking, !isAsleep, !restoring, !restoreFailed,
              let speed = UInt16(exactly: rpm.rounded()) else { return }
        guard helper.startWatcher(onExit: { [weak self] in
            guard let self, !self.targets.isEmpty else { return }
            self.controlFailed("Fan recovery stopped unexpectedly.")
        }) else {
            controlFailed("Couldn’t start fan recovery. Manual control is unavailable.")
            return
        }
        if targets.isEmpty {
            defaults.set(true, forKey: Self.pendingRecoveryKey)
            // A manual selection may precede the first delivered sample.
            if mode == .manual && lastSensors == nil { scheduleExpiry() }
        }
        targets[fan] = Double(speed)
        // A slow helper must not queue an entire slider drag ahead of an auto request.
        pendingSpeeds[fan]?.cancel()
        let interruptions = interruptions
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let result = self.helper.run(["set", String(fan), String(speed)])
            guard result.status != 0 else { return }
            DispatchQueue.main.async {
                guard self.interruptions == interruptions else { return }
                self.controlFailed(result.error.isEmpty ? "The fan speed couldn’t be changed." : result.error)
            }
        }
        pendingSpeeds[fan] = work
        queue.async(execute: work)
    }

    private func cancelPendingSpeeds() {
        pendingSpeeds.values.forEach { $0.cancel() }
        pendingSpeeds.removeAll()
    }

    private func controlFailed(_ message: String) {
        errorMessage = message
        mode = .automatic
        curveTemperature = nil
        defaults.set(Mode.automatic.rawValue, forKey: SettingsKey.fanMode)
        if !targets.isEmpty { handBack() }
    }

    /// One worker owns all writes. The main queue independently enforces a
    /// deadline, including time spent waiting for an interrupted speed to exit.
    private final class AutomaticReset {
        let deadline: DispatchTime
        let finished = DispatchGroup()
        // Read only after joining finished, never while the worker is running.
        private(set) var succeeded = false
        private(set) var error = ""

        init(queue: DispatchQueue, helper: FanHelperClient, timeout: TimeInterval) {
            deadline = .now() + timeout
            queue.async(group: finished) {
                self.succeeded = FanRecovery.retry(until: self.deadline) {
                    let result = helper.run(["auto"])
                    self.error = result.error
                    return result.status == 0
                }
            }
        }
    }

    /// Sleep and quit join an existing hand-back instead of racing it. A retry
    /// after a timeout still serializes behind the old worker. Late results
    /// cannot clear the warning or cancel a newer watcher's protection.
    @discardableResult
    private func handBack() -> AutomaticReset {
        if let activeReset { return activeReset }
        if let timedOutReset {
            // At most one deferred retry. Its timeout starts when the previous
            // operation has actually returned, even if the user retries often.
            retryRequested = true
            errorMessage = "Automatic control unconfirmed. Waiting for the previous command to finish."
            return timedOutReset
        }
        cancelPendingSpeeds()
        interruptions += 1
        helper.interruptSpeedCommands()
        let reset = AutomaticReset(queue: queue, helper: helper, timeout: resetTimeout)
        activeReset = reset
        reset.finished.notify(queue: .main) { [weak self, weak reset] in
            if let reset { self?.finish(reset) }
        }
        DispatchQueue.main.asyncAfter(deadline: reset.deadline) { [weak self, weak reset] in
            if let reset { self?.finish(reset) }
        }
        return reset
    }

    private func finish(_ reset: AutomaticReset) {
        let completed = reset.finished.wait(timeout: .now()) == .success
        if timedOutReset === reset, completed {
            timedOutReset = nil
            if retryRequested {
                retryRequested = false
                errorMessage = nil
                handBack()
            }
            return
        }
        guard activeReset === reset else { return }
        if !completed { timedOutReset = reset }
        restoreFailed = !completed || !reset.succeeded
        if restoreFailed {
            mode = .automatic
            curveTemperature = nil
            defaults.set(Mode.automatic.rawValue, forKey: SettingsKey.fanMode)
            errorMessage = completed && !reset.error.isEmpty
                ? reset.error : "Couldn’t confirm automatic fan control. Retry Automatic."
        } else {
            helper.stopWatcher()
            defaults.removeObject(forKey: Self.pendingRecoveryKey)
            targets = [:]
        }
        activeReset = nil
    }

    private func restoreImmediately() {
        curveTemperature = nil
        let reset = handBack()
        _ = reset.finished.wait(timeout: reset.deadline)
        finish(reset)
    }

    func restoreAutomaticBeforeExit() {
        isAsleep = true
        sensorSubscription = nil
        staleReading?.cancel()
        stopObservingSleep()
        guard isInstalled, !targets.isEmpty || restoring || restoreFailed else { return }
        restoreImmediately()
    }
}
#endif

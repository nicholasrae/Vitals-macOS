import Foundation

/// The timer and completion handlers access this only on the main thread.
/// Expiring a read never frees its slot. A blocked system call must not build up
/// more work on the same queue, and its late result must not appear fresh.
struct SamplingState {
    static let deadline: TimeInterval = 15
    private var started: TimeInterval?
    private var lastCompleted: TimeInterval?
    private(set) var isStale = false
    private var discardInFlight = false

    /// A late result from before wake must not revive an old sample. Keep
    /// the slot occupied until the original operation actually returns.
    mutating func invalidate() {
        discardInFlight = started != nil
        isStale = true
        lastCompleted = nil
    }

    mutating func begin(at now: TimeInterval, minimumInterval: TimeInterval = 0,
                        maximumAge: TimeInterval? = nil) -> Bool {
        if let maximumAge, let lastCompleted, now - lastCompleted >= maximumAge {
            isStale = true
        }
        if let started {
            if now - started >= Self.deadline { isStale = true }
            return false
        }
        if let lastCompleted, now - lastCompleted < minimumInterval { return false }
        started = now
        return true
    }

    mutating func finish(at now: TimeInterval) -> Bool {
        guard let started else { return false }
        self.started = nil
        isStale = discardInFlight || now - started >= Self.deadline
        discardInFlight = false
        if !isStale { lastCompleted = now }
        return !isStale
    }
}

/// One slot per reader, all decisions on the main thread. A stalled
/// hardware call can neither stop its neighbors nor create a backlog.
struct FastSampling {
    static let modules: [Module] = [.cpu, .memory, .disk, .network, .battery, .gpu, .sensors]
    private var slots: [Module: SamplingState]

    init(initial: SamplingState = SamplingState()) {
        slots = Dictionary(uniqueKeysWithValues: Self.modules.map { ($0, initial) })
    }

    func isStale(_ module: Module) -> Bool { slots[module]?.isStale == true }

    mutating func begin(_ module: Module, at time: TimeInterval) -> Bool {
        slots[module]?.begin(at: time, maximumAge: SamplingState.deadline) == true
    }

    mutating func finish(_ module: Module, at time: TimeInterval) -> Bool {
        slots[module]?.finish(at: time) == true
    }

    mutating func invalidate() {
        for module in Self.modules { slots[module]?.invalidate() }
    }
}

/// Probe once for Settings, then run system_profiler only for visible readings.
/// Include Bluetooth as a candidate even after a failed report, so a saved pin
/// or fallback can recover without opening Settings.
struct BluetoothSchedule {
    private var lastRead: TimeInterval?
    private var lastReport: TimeInterval?

    mutating func receivedReport(at now: TimeInterval) {
        lastReport = now
    }

    // Resuming after a long idle period can take seconds. Don't present an
    // old device list as live while system_profiler generates the next one.
    func isStale(at now: TimeInterval) -> Bool {
        guard let lastReport else { return false }
        return now - lastReport >= 45
    }

    mutating func shouldRead(at now: TimeInterval, defaults: UserDefaults, available: Set<Module>,
                             overview: Bool, detail: Bool) -> Bool {
        guard defaults.object(forKey: SettingsKey.showBluetooth) as? Bool ?? true else {
            lastRead = nil
            return false
        }
        if let lastRead, now - lastRead < (detail ? 10 : 30) { return false }
        guard lastRead == nil || detail || overview || visibleInMenu(defaults, available) else { return false }
        lastRead = now
        return true
    }

    private func visibleInMenu(_ defaults: UserDefaults, _ available: Set<Module>) -> Bool {
        guard defaults.object(forKey: SettingsKey.combined) as? Bool ?? true else { return true }
        let first = defaults.string(forKey: SettingsKey.pinnedFirst) ?? Module.cpu.rawValue
        let second = defaults.string(forKey: SettingsKey.pinnedSecond) ?? Module.gpu.rawValue
        if [first, second].contains(Module.bluetooth.rawValue) { return true }

        // If other modules are missing or disabled, Bluetooth can fill a vacant slot.
        let candidates: [(Module, String)] = [
            (.cpu, SettingsKey.showCPU), (.gpu, SettingsKey.showGPU), (.memory, SettingsKey.showMemory),
            (.disk, SettingsKey.showDisk), (.network, SettingsKey.showNetwork), (.battery, SettingsKey.showBattery),
            (.sensors, SettingsKey.showSensors), (.bluetooth, SettingsKey.showBluetooth)
        ]
        let shown = candidates.compactMap { module, key in
            (module == .bluetooth || available.contains(module))
                && (defaults.object(forKey: key) as? Bool ?? true) ? module : nil
        }
        return MenuBarLayout(modules: shown, first: first, second: second, combined: true).pins.contains(.bluetooth)
    }
}
